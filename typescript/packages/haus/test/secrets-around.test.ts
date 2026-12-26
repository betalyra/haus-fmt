/**
 * Errors around a secret (spec §15, "Secrets"): where a type holds a `Secret`, a value it doesn't accept may be that
 * secret, its wrapper forgotten. Every reader, checker and encoder names the kind of the value only.
 */
import { describe, expect, it } from "vitest"
import { inspect } from "node:util"
import { withCodec } from "../src/codegen.js"
import { checkText, compileSchemaFile, errorCode, errorJson, formatPath, h, type HausEncodeError, parse, pipe, Result, Schema, Secret, Sources, TypeHandle, type Const } from "../src/index.js"

const TYPES = [
  "Secret String", "Maybe (Secret String)", "Array (Secret Int)", "Map (Array (Secret Int))", "{ k: Secret String }", "closed { k: Secret Int }",
  "Result (Secret Int) (Secret Int)", "closed < A (Secret String) | B >", "< A (Secret String) | B { k: Secret Int } >", "Secret (Map Int)", "Maybe (Maybe (Secret Int))", "P (Secret Int)",
]
const TEXTS = [
  `"SKX"`, `Skx`, `Skx(1)`, `Some(Skx("SKX"))`, `Some("SKX", 1)`, `None("SKX")`, `A("SKX", 1)`, `B("SKX")`, `B { k: "SKX" }`, `["SKX"]`, `[Skx]`, `{ k: Skx }`,
  `Ok("SKX")`, `Err(Skx)`, `987123`, `Some(987123)`, `x"beef"`, `Some(["SKX"])`,
]
const JSON_TEXTS = [
  `"SKX"`, `987123`, `["SKX"]`, `{"k":"SKX"}`, `{"k":["SKX"]}`, `{"_tag":"SKX"}`, `{"_tag":"A","value":["SKX"]}`, `{"_tag":"A","values":["SKX","SKX"]}`,
  `{"_tag":"B","k":"SKX"}`, `{"_tag":"Some","value":"SKX"}`, `{"_tag":"Err","value":"SKX"}`, `{"v":"SKX"}`, `[["SKX"]]`, `{"x":"SKX"}`,
]
const HOSTS = [
  "SKX", 987123, 987123n, ["SKX"], { k: "SKX" }, { _tag: "SKX" }, { _tag: "A", values: ["SKX"] }, { _tag: "Some", value: "SKX" }, new Map([["x", "SKX"]]),
  new Map([["x", ["SKX"]]]), { v: "SKX" }, { _tag: "B", k: "SKX" },
]

/** What an error of `f` says, in its message and in its JSON form; nothing when it succeeds. */
const said = (f: () => unknown): string => {
  try {
    f()
    return ""
  } catch (e) {
    return `${(e as Error).message} ${JSON.stringify(errorJson(e))}`
  }
}

describe("an error around a secret shows nothing of the value", () => {
  it.each(TYPES)("%s", (type) => {
    const { file, schemas } = compileSchemaFile(`type P a = { v: a, w?: Array a }\ntype T = ${type}\n`)
    const T = schemas["T"]!
    const shows = (what: string, input: unknown, text: string) => expect(text, `${what} ${String(input)}`).not.toMatch(/skx|987123|beef/i)
    for (const text of TEXTS) {
      shows("parse", text, said(() => h.parse(T, text)))
      shows("decode", text, said(() => h.decode(T, parse(text))))
      shows("check", text, JSON.stringify(checkText(file, "T", text).issues))
    }
    for (const json of JSON_TEXTS) shows("JSON", json, said(() => h.fromJson(T, json)))
    for (const host of HOSTS) {
      for (const limits of [{}, { revealSecrets: true }]) {
        shows("encode", host, said(() => h.encode(T, host, limits)))
        shows("stringify", host, said(() => h.stringify(T, host, limits)))
        shows("toJson", host, said(() => h.toJson(T, host, limits)))
      }
    }
  })

  it("the kind of the value is named", () => {
    const { schemas } = compileSchemaFile("type T = Maybe (Secret String)\n")
    expect(said(() => h.parse(schemas["T"]!, `"SKX"`))).toContain("found a string (the type holds a Secret: the value is not shown)")
    expect(said(() => h.encode(schemas["T"]!, "SKX"))).toContain("got a string (the type holds a Secret: the value is not shown)")
  })
})

/** A `Secret`'s place in each kind of type, a plain value there, and the place of the outermost `Secret`. */
const PLAIN: ReadonlyArray<readonly [type: string, value: unknown, path: string]> = [
  ["{ n: Int, k: Secret String }", { n: 1n, k: "SKX" }, "$.k"],
  ["Array (Secret String)", ["SKX"], "$[0]"],
  ["Array (Secret String)", ["SKX", Secret.make("SKX")], "$[0]"],
  ["Map (Secret String)", new Map([["a", "SKX"]]), "$.a"],
  ["Maybe (Secret String)", { _tag: "Some", value: "SKX" }, "$[0]"],
  ["< Pair Int (Secret String) >", { _tag: "Pair", values: [1n, "SKX"] }, "$[1]"],
  ["< Login { k: Secret String } >", { _tag: "Login", k: "SKX" }, "$.k"],
  ["P (Secret String)", { v: "SKX" }, "$.v"],
  ["Tree", { kids: [{ kids: [] }, { k: "SKX", kids: [] }] }, "$.kids[1].k"],
  ["{ k: Name }", { k: "SKX" }, "$.k"],
  ["Secret Name", "SKX", "$"],
  ["Secret Name", Secret.make("SKX"), "$"],
  ["{ i: Secret (Map (Secret String)) }", { i: new Map<string, unknown>([["SKX", "SKX"]]) }, "$.i"],
  ["{ i: Secret (Map (Secret String)) }", { i: new Map<string, unknown>([["SKX", Secret.make("SKX")]]) }, "$.i"],
  ["{ i: Secret (Map (Secret String)) }", { i: Secret.make(new Map([["SKX", "SKX"]])) }, "$.i"],
  ["{ i: Any }", { i: Secret.make("SKX") }, "$.i"],
]

describe("a plain value where the type has a Secret is refused as a secret is, by every writer", () => {
  const text = (type: string) => `type P a = { v: a }\ntype Tree = { k?: Secret String, kids: Array Tree }\ntype Name = Secret String\ntype T = ${type}\n`
  const errorOf = async (f: () => unknown): Promise<unknown> => {
    try {
      const out = f()
      for await (const x of typeof out === "string" ? [] : (out as AsyncIterable<unknown>)) void x
    } catch (e) {
      return e
    }
    return undefined
  }
  const refused = async (what: string, f: () => unknown, path: string) => {
    const e = await errorOf(f)
    expect(errorCode(e), what).toBe("cannot-encode")
    expect(formatPath((e as HausEncodeError).path), what).toBe(path)
    expect(`${String(e)} ${inspect(e, { depth: 9 })} ${JSON.stringify(errorJson(e))}`, what).not.toContain("SKX")
  }

  it.each(PLAIN)("%s", async (type, value, path) => {
    const T = compileSchemaFile(text(type)).schemas["T"]!
    const item = `$[0]${path.slice(1)}`
    await refused("encode", () => h.encode(T, value), path)
    await refused("toJson", () => h.toJson(T, value), path)
    await refused("toJsonValue", () => h.toJsonValue(T, value), path)
    await refused("encodeJsonLines", () => h.encodeJsonLines(T, [value]), item)
    for (const choice of ["generic", "closures", "generated"] as const) {
      for (const style of ["pretty", "compact", "minimised"] as const) {
        const options = withCodec({ style }, choice)
        await refused(`stringify ${choice} ${style}`, () => h.stringify(T, value, options), path)
        await refused(`formatAll ${choice} ${style}`, () => h.formatAll(T, [value], options), item)
        await refused(`encodeStream ${choice} ${style}`, () => h.encodeStream(T, [value], options), item)
      }
    }
    const schema = pipe(Sources.make("main.schema.haus", { "main.schema.haus": text(type) }), Result.flatMap((s) => Schema.compile(s)))
    if (schema._tag === "Failure") throw schema.failure
    const Type = TypeHandle.make<Const<unknown>, "./main#T">("./main#T")
    for (const write of [Schema.encode, Schema.stringify, Schema.toJson] as ReadonlyArray<(...args: never[]) => unknown>) {
      await refused("Schema", () => {
        const out = write(schema.success as never, Type as never, value as never) as Result<unknown, Error>
        if (out._tag === "Failure") throw out.failure
        return ""
      }, path)
    }
  })
})
