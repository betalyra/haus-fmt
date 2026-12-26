/**
 * Errors around a secret (spec §15): where a type holds a `Secret`, a value it doesn't accept may be that secret, its
 * wrapper forgotten. The error names the kind of the value only.
 */
import { describe, expect, it } from "@effect/vitest"
import { inspect } from "node:util"
import { Effect, Option, Redacted, type Schema, Stream } from "effect"
import * as Haus from "../src/index.js"
import { compileText } from "./support.js"

const TYPES = [
  "Secret String", "Maybe (Secret String)", "Array (Secret Int)", "Map (Secret String)", "{ k: Secret String }", "Result (Secret Int) (Secret Int)",
  "closed < A (Secret String) | B >", "< A (Secret String) | B { k: Secret Int } >", "Secret (Map Int)", "Maybe (Maybe (Secret Int))", "P (Secret Int)",
]
const VALUES = [
  `"SKX"`, `Skx`, `Skx(1)`, `Some(Skx("SKX"))`, `Some("SKX", 1)`, `None("SKX")`, `A("SKX", 1)`, `B("SKX")`, `B { k: "SKX" }`, `["SKX"]`, `[Skx]`, `{ k: Skx }`,
  `Ok("SKX")`, `Err(Skx)`, `987123`, `Some(987123)`, `x"beef"`, `Some(["SKX"])`,
]
const JSON_TEXTS = [`"SKX"`, `987123`, `["SKX"]`, `{"k":"SKX"}`, `{"_tag":"SKX"}`, `{"_tag":"A","values":["SKX","SKX"]}`, `{"_tag":"Some","value":"SKX"}`, `{"v":"SKX"}`]
const HOSTS = ["SKX", 987123, 987123n, ["SKX"], { k: "SKX" }, { _tag: "SKX" }, { _tag: "A", values: ["SKX"] }, Option.some("SKX"), { x: "SKX" }, { v: "SKX" }, { _tag: "B", k: "SKX" }]

describe("an error around a secret shows nothing of the value", () => {
  it.each(TYPES)("%s", (type) => {
    const { schemas } = compileText(`type P a = { v: a, w?: Array a }\ntype T = ${type}\n`)
    const T = schemas["T"]! as Schema.Codec<never>
    const shows = (input: unknown, run: Effect.Effect<unknown, { readonly message: string }>) => {
      const e = Effect.runSync(Effect.exit(run))
      if (e._tag === "Success") return
      const error = Effect.runSync(Effect.flip(run))
      expect(`${error.message} ${JSON.stringify(error)}`, `${type} given ${String(input)}`).not.toMatch(/skx|987123|beef/i)
    }
    for (const text of VALUES) shows(text, Haus.decode(T)(text))
    for (const json of JSON_TEXTS) shows(json, Haus.fromJson(T)(json))
    for (const host of HOSTS) {
      shows(host, Haus.encode(T)(host as never))
      shows(host, Haus.encode(T)(host as never, { revealSecrets: true }))
      shows(host, Haus.toJson(T)(host as never))
    }
  })
})

/** A `Secret`'s place in each kind of type, a plain value there, and the place of the outermost `Secret`. */
const PLAIN: ReadonlyArray<readonly [type: string, value: unknown, path: string]> = [
  ["{ n: Int, k: Secret String }", { n: 1n, k: "SKX" }, "$.k"],
  ["Array (Secret String)", ["SKX"], "$[0]"],
  ["Array (Secret String)", ["SKX", Redacted.make("SKX")], "$[0]"],
  ["Map (Secret String)", { a: "SKX" }, "$.a"],
  ["Maybe (Secret String)", Option.some("SKX"), "$[0]"],
  ["< Pair Int (Secret String) >", { _tag: "Pair", values: [1n, "SKX"] }, "$[1]"],
  ["< Login { k: Secret String } >", { _tag: "Login", k: "SKX" }, "$.k"],
  ["P (Secret String)", { v: "SKX" }, "$.v"],
  ["Tree", { kids: [{ kids: [] }, { k: "SKX", kids: [] }] }, "$.kids[1].k"],
  ["{ k: Name }", { k: "SKX" }, "$.k"],
  ["Secret Name", "SKX", "$"],
  ["Secret Name", Redacted.make("SKX"), "$"],
  ["{ i: Secret (Map (Secret String)) }", { i: { SKX: "SKX" } }, "$.i"],
  ["{ i: Secret (Map (Secret String)) }", { i: { SKX: Redacted.make("SKX") } }, "$.i"],
  ["{ i: Secret (Map (Secret String)) }", { i: Redacted.make({ SKX: "SKX" }) }, "$.i"],
  ["{ i: Any }", { i: Redacted.make("SKX") }, "$.i"],
]

describe("a plain value where the type has a Secret is refused as a secret is, by every writer", () => {
  it.each(PLAIN)("%s", (type, value, path) => {
    const { schemas } = compileText(`type P a = { v: a }\ntype Tree = { k?: Secret String, kids: Array Tree }\ntype Name = Secret String\ntype T = ${type}\n`)
    const T = schemas["T"]! as Schema.Codec<never>
    const v = value as never
    const item = `$[0]${path.slice(1)}`
    const refused = (what: string, run: Effect.Effect<unknown, Haus.HausError>, at: string) => {
      const error = Effect.runSync(Effect.flip(run))
      const json = Haus.errorJson(error)!
      expect([json.code, json.path], what).toEqual(["cannot-encode", at])
      expect(`${String(error)} ${inspect(error, { depth: 9 })} ${JSON.stringify(json)} ${JSON.stringify(error)}`, what).not.toContain("SKX")
    }
    refused("encodeValue", Haus.encodeValue(T)(v), path)
    refused("toJsonValue", Haus.toJsonValue(T)(v), path)
    refused("toJson", Haus.toJson(T)(v), path)
    refused("encodeJsonLines", Stream.runDrain(Haus.encodeJsonLines(T)(Stream.make(v))), item)
    for (const style of ["pretty", "compact", "minimised"] as const) {
      refused(`encode ${style}`, Haus.encode(T)(v, { style }), path)
      refused(`encodeStream ${style}`, Stream.runDrain(Haus.encodeStream(T)(Stream.make(v), { style })), item)
    }
  })
})

/** Core §15, "The cost of decoding": no schema that loads fails its step budget, with a `Secret` 128 deep (the most) and a rule at every value. */
describe("secrets directly around one another", () => {
  const schema = `type H a = ${"Secret (".repeat(64)}a${")".repeat(64)}
type Named = closed < Named String >
  by "test"
  where Named(s): len(s) in 1..3
  ok  Named("a")
  bad Named("")
type Items = Array (H (H Named))
type Tree = H (H (Array Tree))
`
  const content = (js: unknown, count: number): unknown => {
    let x = js
    for (let i = 0; i < count; i++) x = Redacted.value(x as Redacted.Redacted<unknown>)
    return x
  }

  it("many values", () => {
    const { schemas } = compileText(schema)
    const text = `[${'Named("abc"),'.repeat(500)}]`
    const items = Effect.runSync(Haus.decode(schemas["Items"]! as unknown as Schema.Codec<ReadonlyArray<unknown>>)(text))
    expect(items).toHaveLength(500)
    expect(content(items[499], 128)).toEqual({ _tag: "Named", values: ["abc"] })
    const encoded = Haus.encode(schemas["Items"]! as unknown as Schema.Codec<ReadonlyArray<unknown>>)(items, { style: "minimised", revealSecrets: true })
    expect(Effect.runSync(encoded)).toBe(`[${Array(500).fill('Named("abc")').join(",")}]`)
  })

  it("many levels", () => {
    const { schemas } = compileText(schema)
    const Tree = schemas["Tree"]! as unknown as Schema.Codec<unknown>
    const text = "[".repeat(10) + "]".repeat(10)
    const tree = Effect.runSync(Haus.decode(Tree)(text))
    expect(content(tree, 128)).toHaveLength(1)
    expect(Effect.runSync(Haus.encode(Tree)(tree, { style: "minimised", revealSecrets: true }))).toBe(text)
  })

  it("a value that isn't in all of them is refused", () => {
    const { schemas } = compileText(`type T = { k: Secret (Secret String) }`)
    const e = Effect.runSync(Effect.flip(Haus.encode(schemas["T"]! as unknown as Schema.Codec<never>)({ k: Redacted.make("SKX") } as never, { revealSecrets: true })))
    expect(Haus.errorJson(e)).toMatchObject({ code: "invalid-secret", path: "$.k" })
    expect(String(e)).not.toContain("SKX")
  })
})
