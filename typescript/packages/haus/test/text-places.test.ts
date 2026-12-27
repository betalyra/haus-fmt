/**
 * The line and column of an error of a value read from text with a schema
 * (spec §8, §17): where the value stands in the text, the place a check
 * reports for the same code and path. Found only after a failure, in one pass.
 */
import { readdirSync, readFileSync } from "node:fs"
import { join } from "node:path"
import { describe, expect, it } from "vitest"
import {
  canonical, checkText, compileSchemaFile, errorJson, formatPath, isValueDecodeError, parseAll, parseWithLocations, stringify, type CompiledSchemaFile, type Value, type ValueDecodeError,
} from "../src/index.js"
import { Codec, Prelude, Result, Schema, Sources, type HausError, type Type } from "../src/haus.js"
import { locate, START } from "../src/errors.js"
import * as h from "../src/schema.js"
import { cpuSeconds } from "./cpu.js"
import { hostText } from "./host-text.js"

const SUITE = join(import.meta.dirname, "../../../../test-suite")

const thrown = (f: () => unknown): ValueDecodeError => {
  try {
    f()
  } catch (e) {
    if (isValueDecodeError(e)) return e
    throw e
  }
  throw new Error("accepted")
}
/** `code path line:column` of an error. */
const shown = (e: unknown): string => {
  const x = e as ValueDecodeError
  return `${x.code} ${formatPath(x.path)} ${x.line}:${x.column}`
}
/** The errors a check of `text` finds, as `shown` writes them. */
const checked = (compiled: CompiledSchemaFile, type: string, text: string): string[] =>
  checkText(compiled.file, type, text).issues.filter((i) => i.severity === "error").map((i) => {
    const at = locate(text, i.start, START)
    return `${i.code} ${formatPath(i.steps ?? [])} ${at.line}:${at.column}`
  })

describe("decoding and checking agree on the place (test-suite/schema)", () => {
  const dir = join(SUITE, "schema")
  const suites = readdirSync(dir).filter((f) => f.endsWith(".cases.haus")).map((f) => f.replace(".cases.haus", ""))
  it.each(suites)("%s", (suite) => {
    const compiled = compileSchemaFile(readFileSync(join(dir, `${suite}.schema.haus`), "utf8"))
    const source = readFileSync(join(dir, `${suite}.cases.haus`), "utf8")
    let errors = 0
    for (const c of parseWithLocations(source)) {
      if (c.kind !== "variant" || c.tag !== "Err") continue
      const fields = (c.args[0] as Extract<Value, { kind: "record" }>).fields
      const type = (fields.get("type") as Extract<Value, { kind: "string" }>).value
      const input = fields.get("input")!
      // As the suite writes it, and as the writers do, after a byte order mark, a comment and a line break.
      const { start, end } = input as unknown as { readonly start: number; readonly end: number }
      for (const written of [source.slice(start, end), stringify(input), stringify(input, { style: "minimised" })]) {
        const text = `\ufeff/* 😀 */ // one\n  ${written} // end`
        const e = thrown(() => h.parse(compiled.schemas[type]!, text))
        expect(checked(compiled, type, text), text).toContain(shown(e))
      }
      errors++
    }
    if (suite === "types") expect(errors).toBeGreaterThan(10)
  })
})

describe("decoding and checking agree on the place (test-suite/check)", () => {
  const cases = parseAll(readFileSync(join(SUITE, "check/cases.haus"), "utf8")).flatMap((v) => (v.kind === "variant" && v.tag === "Data" && v.args[0]?.kind === "record" ? [v.args[0].fields] : []))
  const text = (v: Value | undefined): string => (v?.kind === "string" ? v.value : v?.kind === "bytes" ? hostText(v.bytes) : "")
  it("every one that doesn't decode", async () => {
    let errors = 0
    for (const c of cases) {
      const compiled = compileSchemaFile(text(c.get("schema")))
      const [type, data] = [text(c.get("type")), text(c.get("data"))]
      const schema = compiled.schemas[type]
      if (schema === undefined) continue
      let failure: unknown
      try {
        if (compiled.streams.has(type)) for await (const _ of h.decodeStream(schema, [data]));
        else h.parse(schema, data)
      } catch (e) {
        failure = e
      }
      // Not one value is at the end of the text (spec §8), a check marks the second.
      if (!isValueDecodeError(failure) || failure.code === "not-one-value") continue
      expect(checked(compiled, type, data), canonical(c.get("data")!)).toContain(shown(failure))
      errors++
    }
    expect(errors).toBeGreaterThan(20)
  })
})

const ok = <A>(r: Result<A, HausError>): A => {
  if (r._tag === "Failure") throw r.failure
  return r.success
}
const failure = <A>(r: Result<A, HausError>): HausError => {
  if (r._tag === "Success") throw new Error("accepted")
  return r.failure
}
const compile = (text: string) => ok(Schema.compile(ok(Sources.make("app.schema.haus", { "app.schema.haus": text }))))

const SHOP = compile(`type Order = closed { id: Int, "a key"?: Int, lines: Array Line, by?: < Card { nr: Int32 } | Cash Int32 Int32 >, key?: Secret Int, m?: Map (Maybe Int) }
type Line = { qty: Int8, at?: Int }
type Log = Stream Line`)
const Order = SHOP.types["Order"]!
const Log = SHOP.streams["Log"]!

describe("Schema.decode", () => {
  it.each([
    ["a field", `{\n  id: "7",\n  lines: [] }`, "type-mismatch $.id 2:7"],
    ["an item", `{ id: 7, lines: [{ qty: 1 },\n /* 😀 */ { qty: 300 }] }`, "out-of-range $.lines[1].qty 2:17"],
    ["a missing field, at the record", `{ id: 7, lines: [\n  { at: 1 }] }`, "missing-field $.lines[0] 2:3"],
    ["a missing field of a record case, at its record", `{ id: 7, lines: [], by: Card { x: 1 } }`, "missing-field $.by 1:30"],
    ["the same in parentheses", `{ id: 7, lines: [], by: Card( { x: 1 }) }`, "missing-field $.by 1:31"],
    ["a field a closed record doesn't list, at its key", `{ id: 7, lines: [],\n "x y": 1 }`, `unknown-field $["x y"] 2:2`],
    ["a quoted key", `{ "id": 7, "a key" : 1.5, lines: [] }`, `not-an-integer $["a key"] 1:22`],
    ["a record case's field", `{ id: 7, lines: [], by: Card { nr: 1.5 } }`, "not-an-integer $.by.nr 1:36"],
    ["an argument", `{ id: 7, lines: [], by: Cash(1, 1.5) }`, "not-an-integer $.by[1] 1:33"],
    ["a payload", `{ id: 7, lines: [], by: Cash(1) }`, "wrong-payload $.by 1:25"],
    ["below Some and a map", `{ id: 7, lines: [], m: { "a": None, "b.c": Some("x") } }`, `type-mismatch $.m["b.c"][0] 1:49`],
    ["a secret, at the secret", `{ id: 7, lines: [], key: "hunter2" }`, "invalid-secret $.key 1:26"],
    ["the value itself, after a byte order mark", `\ufeff 7`, "type-mismatch $ 1:3"],
    ["no value: the end of the text", ` // nothing\n `, "not-one-value $ 2:2"],
  ])("%s", (_, text, want) => expect(shown(failure(Schema.decode(SHOP, Order, text)))).toBe(want))

  it("the message has no position, the JSON form has it", () => {
    const e = failure(Schema.decode(SHOP, Order, `{ id: 7.5, lines: [] }`))
    expect(e.message).toBe("expected Int, found number 7.5 at $.id")
    expect(errorJson(e)).toMatchObject({ code: "not-an-integer", message: "expected Int, found number 7.5", line: 1, column: 7, path: "$.id" })
  })

  it("a codec's rejection keeps its cause", () => {
    const cause = { mine: true }
    const small = ok(Schema.withCodec(SHOP, Codec.make(Prelude.Int, { decode: (n) => (n < 10n ? Result.succeed(n) : Result.fail(cause)), encode: Result.succeed })))
    const e = failure(Schema.decode(small, Order as Type, `{ id: 70, lines: [] }`))
    expect(shown(e)).toBe("codec-rejected $.id 1:7")
    expect((e as { readonly cause?: unknown }).cause).toBe(cause)
  })

  it("a value given as a value has no position", () => {
    const e = failure(Schema.decodeValue(SHOP, Order, parseAll(`{ id: "7", lines: [] }`)[0]!))
    expect(shown(e)).toBe("type-mismatch $.id undefined:undefined")
    expect(errorJson(e)).not.toHaveProperty("line")
  })
})

describe("streams: the place in the whole text", () => {
  const text = `\ufeff{ qty: 1 },\n// 😀\n{ qty: 2 }, { at: 1 },\n{ qty: 3 }`
  it("a text given whole", () => {
    expect(shown(failure(Schema.decode(SHOP, Log, text)))).toBe("missing-field $[2] 3:13")
    expect(shown(failure(Schema.decode(SHOP, Log, `{ qty: 1 },\n{ qty: x"00" }`)))).toBe("type-mismatch $[1].qty 2:8")
  })
  it("chunks, cut anywhere: the last item too", async () => {
    for (const [source, want] of [[text, "missing-field $[2] 3:13"], [`{ qty: 1 },\n { qty: 1.5 } `, "not-an-integer $[1].qty 2:9"]] as const) {
      for (const size of [1, 2, 7, 1000]) {
        const chunks = Array.from({ length: Math.ceil(source.length / size) }, (_, i) => source.slice(i * size, (i + 1) * size))
        let last: HausError | undefined
        for await (const r of Schema.decodeStream(SHOP, Log, chunks)) if (r._tag === "Failure") last = r.failure
        expect(shown(last), String(size)).toBe(want)
      }
    }
  })
})

describe("schema-based JSON: the place in the JSON text", () => {
  it.each([
    ["a member", `{"id": "7",\n "lines": [{"qty": 1}, {"qty": 1.5}]}`, "not-an-integer $.lines[1].qty 2:32"],
    ["escaped names", `{"i\\u0064": "7", "a\\u0020key": "😀", "lines": []}`, `invalid-number $["a key"] 1:32`],
    ["a missing field, at the object", `{"id": "7", "lines": [ {"at": "1"}]}`, "missing-field $.lines[0] 1:24"],
    ["a member a closed record doesn't list, at its name", `{"id": "7", "lines": [], "x": 1}`, "unknown-field $.x 1:26"],
    ["a payload's argument", `{"id": "7", "lines": [], "by": {"_tag": "Cash", "values": [1, "x"]}}`, "type-mismatch $.by.values[1] 1:63"],
    ["an unexpected member, at its name", `{"id": "7", "lines": [], "by": {"_tag": "Cash", "values": [1, 2], "y": 1}}`, "unexpected-member $.by.y 1:67"],
    ["after a byte order mark", `\ufeff[]`, "type-mismatch $ 1:2"],
  ])("%s", (_, json, want) => expect(shown(failure(Schema.fromJson(SHOP, Order, json)))).toBe(want))

  it("JSON Lines: the place in the whole text", async () => {
    const Line = h.Record({ qty: h.Int32 })
    const read = async () => {
      for await (const _ of h.decodeJsonLines(Line, [`{"qty": 1}\n{"q`, `ty": 1}\n {"qty": 1.5}\n`]));
    }
    expect(shown(await read().then(() => undefined, (e: unknown) => e))).toBe("not-an-integer $[2].qty 3:10")
  })

  it("JSON given as a value has no position", () => {
    expect(shown(thrown(() => h.fromJsonValue(h.Int32, "x")))).toBe("type-mismatch $ undefined:undefined")
  })
})

describe("hostile texts: one pass, whatever the error", () => {
  const wide = 400_000
  it("JSON: the last of many members", () => {
    const text = `{${Array.from({ length: wide }, (_, i) => `"k${i}":[1]`).join(",")},"z":[1,""]}`
    let e: ValueDecodeError | undefined
    expect(cpuSeconds(() => (e = thrown(() => h.fromJson(h.Map(h.Array(h.Int8)), text))))).toBeLessThan(5)
    expect(shown(e)).toBe(`type-mismatch $.z[1] 1:${text.length - 3}`)
  }, 60_000)
  it.each([
    ["the last of many items", h.Array(h.Int8), `[${"1,".repeat(wide)}x"00"]`, `type-mismatch $[${wide}] 1:${2 * wide + 2}`],
    ["the last of many fields", h.Map(h.Int8), `{${Array.from({ length: wide }, (_, i) => `k${i}:1`).join(",")},z:""}`, undefined],
    ["deep in arrays with many items beside", h.Recursive<unknown>("D", (d) => h.Array(d as never) as never), `${`[${"[],".repeat(2000)}`.repeat(200)}1${"]".repeat(200)}`, undefined],
  ] as const)("%s", (_, schema, text, want) => {
    let e: ValueDecodeError | undefined
    expect(cpuSeconds(() => (e = thrown(() => h.parse(schema as h.Schema<unknown>, text))))).toBeLessThan(5)
    expect(e!.line).toBe(1)
    if (want !== undefined) expect(shown(e)).toBe(want)
    else expect(text.slice(e!.column! - 1)).toMatch(/^(?:""|1)[\]}]/)
  }, 60_000)
})
