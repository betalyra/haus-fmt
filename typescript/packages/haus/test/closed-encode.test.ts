/**
 * Encoding a closed record (spec §15, "Encoding"): a field it doesn't list is
 * `unknown-field` at the field, on every path that writes with a schema, as
 * when decoding; an open record leaves it out.
 */
import { describe, expect, it } from "vitest"
import { errorCode, formatPath, HausEncodeError, rec, num, toSchemaBasedJson } from "../src/index.js"
import { withCodec, writerFor, type CodecChoice } from "../src/codegen.js"
import { Codec, Result, Schema, Sources, type HausError, type Type } from "../src/haus.js"
import * as h from "../src/schema.js"

const ok = <A>(r: Result<A, HausError>): A => {
  if (r._tag === "Failure") throw r.failure
  return r.success
}
const compile = (text: string) => ok(Schema.compile(ok(Sources.make("app.schema.haus", { "app.schema.haus": text }))))
const outcome = (e: unknown): string => {
  if (!(e instanceof HausEncodeError)) throw e
  return `${e.code} ${formatPath(e.path)}`
}
const caught = async (f: () => unknown): Promise<string> => {
  try {
    return `ok ${String(await f())}`
  } catch (e) {
    return outcome(e)
  }
}
const collect = async (xs: AsyncIterable<string>): Promise<string> => {
  let out = ""
  for await (const x of xs) out += x
  return out
}

const { schemaOf, ...shop } = (() => {
  const schema = compile(`type Root = closed { a: Int32, b?: Int32 }
type Many = closed { ${Array.from({ length: 40 }, (_, i) => `f${i}?: Int32`).join(", ")} }
type Empty = closed {}
type Open = { a: Int32 }
type Base = { x: Int32 }
type Spread = closed { ...Base, y: Int32 }
type Odd = closed { "_tag": Int32, a?: Int32 }
type Case = < Box closed { w: Int32 } | Named Root | Odd closed { "_tag": Int32 } | Pair Root Int32 | Free { w: Int32 } | None2 >
type Nested = { list: Array Root, m: Map Root, o: Maybe Root, s?: Secret Root }
type Tree = closed { v: Int32, kids: Array Tree }
type Ruled = closed < Ruled Root Int32 > by "t" where Ruled(_, n): n > 0 ok Ruled({ a: 1 }, 1) bad Ruled({ a: 1 }, 0)`)
  return { schema, schemaOf: (name: string) => ({ type: schema.types[name]! as Type }) }
})()

/** What every path that writes gives for `value`: all the same outcome (`ok` with the compact text's length for one that writes). */
const everyPath = async (name: string, value: unknown): Promise<string> => {
  const engine = shop.schema.engine().schemas[name]!
  const { type } = schemaOf(name)
  const reveal = { revealSecrets: true }
  const results = new Set<string>()
  const note = (s: string) => results.add(s.startsWith("ok") ? "ok" : s)
  for (const choice of ["auto", "generic", "closures", "generated"] satisfies CodecChoice[]) {
    for (const style of ["pretty", "compact", "minimised"] as const) {
      const options = withCodec({ ...reveal, style }, choice)
      note(await caught(() => h.stringify(engine, value, options)))
      note((await caught(() => h.formatAll(engine, [value], options))).replace("$[0]", "$"))
      note((await caught(() => collect(h.encodeStream(engine, [value], options)))).replace("$[0]", "$"))
    }
  }
  note(await caught(() => h.encode(engine, value, reveal)))
  note(await caught(() => h.toJson(engine, value, reveal)))
  note((await caught(() => collect(h.encodeJsonLines(engine, [value], reveal)))).replace("$[0]", "$"))
  for (const r of [Schema.encode(shop.schema, type, value as never, reveal), Schema.stringify(shop.schema, type, value as never, reveal), Schema.toJson(shop.schema, type, value as never, reveal)] as Result<unknown, HausError>[]) {
    note(r._tag === "Failure" ? outcome(r.failure) : "ok")
  }
  return [...results].join(" | ")
}

describe("a field a closed record doesn't list", () => {
  it.each<[string, string, unknown, string]>([
    ["after its fields", "Root", { a: 1, b: 2, extra: 3 }, "unknown-field $.extra"],
    ["before them", "Root", { extra: 3, a: 1 }, "unknown-field $.extra"],
    ["between them", "Root", { a: 1, "x y": 3, b: 1 }, `unknown-field $["x y"]`],
    ["fields out of order", "Root", { b: 1, a: 1, extra: 3 }, "unknown-field $.extra"],
    ["the first of several", "Root", { z: 1, a: 1, y: 1 }, "unknown-field $.z"],
    ["one that is undefined counts as missing", "Root", { a: 1, extra: undefined }, "ok"],
    ["null is a value", "Root", { a: 1, extra: null }, "unknown-field $.extra"],
    ["`_tag` is a field like any other", "Root", { _tag: "Root", a: 1 }, "unknown-field $._tag"],
    ["`__proto__` of its own", "Root", JSON.parse(`{ "a": 1, "__proto__": 1 }`), "unknown-field $.__proto__"],
    ["a name every object has", "Root", { a: 1, toString: 1 }, "unknown-field $.toString"],
    ["few of many fields", "Many", { f3: 1, extra: 1 }, "unknown-field $.extra"],
    ["few of many fields, before them", "Many", { extra: 1, f3: 1, f9: 2 }, "unknown-field $.extra"],
    ["many fields, none more", "Many", { f3: 1, f9: 2 }, "ok"],
    ["no field at all", "Empty", { x: 1 }, "unknown-field $.x"],
    ["no field at all, none given", "Empty", {}, "ok"],
    ["a closed record that spreads an open one", "Spread", { x: 1, y: 2, z: 3 }, "unknown-field $.z"],
    ["a record with a field `_tag`", "Odd", { _tag: 1, x: 3 }, "unknown-field $.x"],
    ["a record case", "Case", { _tag: "Box", w: 1, h: 2 }, "unknown-field $.h"],
    ["a record case, its tag last", "Case", { w: 1, h: 2, _tag: "Box" }, "unknown-field $.h"],
    ["a record case, its tag last, none more", "Case", { w: 1, _tag: "Box" }, "ok"],
    ["a record case by name", "Case", { _tag: "Named", a: 1, c: 2 }, "unknown-field $.c"],
    ["an argument", "Case", { _tag: "Pair", values: [{ a: 1, c: 2 }, 1] }, "unknown-field $[0].c"],
    ["an item", "Nested", { list: [{ a: 1 }, { a: 1, c: 1 }], m: new Map(), o: h.Maybe.none }, "unknown-field $.list[1].c"],
    ["a map's value", "Nested", { list: [], m: new Map([["k", { a: 1, c: 1 }]]), o: h.Maybe.none }, "unknown-field $.m.k.c"],
    ["Some's value", "Nested", { list: [], m: new Map(), o: h.Maybe.some({ a: 1, c: 1 }) }, "unknown-field $.o[0].c"],
    ["inside a Secret: at the secret", "Nested", { list: [], m: new Map(), o: h.Maybe.none, s: h.Secret.make({ a: 1, hunter2: 1 }) }, "invalid-secret $.s"],
    ["a recursive type", "Tree", { v: 1, kids: [{ v: 1, kids: [], up: 1 }] }, "unknown-field $.kids[0].up"],
    ["an open record leaves it out", "Open", { a: 1, extra: 3 }, "ok"],
    ["an open record case leaves it out", "Case", { _tag: "Free", w: 1, extra: 3 }, "ok"],
    // Which comes first, as decoding: the fields the type lists, then the others; the shape, then the rule.
    ["a listed field's error first", "Root", { extra: 3, a: "x" }, "cannot-encode $.a"],
    ["before the type's rule", "Ruled", { _tag: "Ruled", values: [{ a: 1, extra: 3 }, 0] }, "unknown-field $[0].extra"],
  ])("%s: %s", async (_, name, value, want) => expect(await everyPath(name, value)).toBe(want))

  it("closures and generated code write these types (so the paths above are not all the generic one)", () => {
    for (const name of ["Root", "Many", "Empty", "Case", "Nested", "Tree"]) {
      const engine = shop.schema.engine().schemas[name]!
      expect([name, writerFor(engine, "closures") !== undefined, writerFor(engine, "generated") !== undefined]).toEqual([name, true, true])
    }
  })

  it("a payload nested beside its tag (a field `_tag`)", async () => {
    // It has no schema-based JSON form, so only the texts.
    const engine = shop.schema.engine().schemas["Case"]!
    for (const style of ["pretty", "compact"] as const) expect(await caught(() => h.stringify(engine, { _tag: "Odd", value: { _tag: 1, x: 2 } }, { style }))).toBe("unknown-field $.x")
  })

  it("the error's words, and nothing of a secret's fields", () => {
    const failure = (value: unknown) => {
      const r = Schema.stringify(shop.schema, schemaOf("Nested").type, value as never, { revealSecrets: true })
      if (r._tag === "Success") throw new Error("written")
      return r.failure
    }
    const value = { list: [], m: new Map(), o: h.Maybe.none }
    expect(failure({ ...value, list: [{ a: 1, extra: 1 }] }).message).toBe("unexpected field 'extra' (record is closed) at $.list[0].extra")
    expect(JSON.stringify(failure({ ...value, s: h.Secret.make({ a: 1, hunter2: 1 }) }))).not.toContain("hunter2")
  })

  it("properties that aren't own and enumerable aren't fields", async () => {
    class Order {
      a = 1
      get total() { return 2 }
    }
    const hidden = Object.defineProperty({ a: 1 }, "cache", { value: 1, enumerable: false })
    expect(await everyPath("Root", new Order())).toBe("ok")
    expect(await everyPath("Root", hidden)).toBe("ok")
    expect(await everyPath("Root", { a: 1, [Symbol("s")]: 1 })).toBe("ok")
  })

  it("what a codec's encode gives is held to it too", () => {
    const schema = compile("type Root = closed { a: Int32 }")
    const type = schema.types["Root"]! as Type
    const s = ok(Schema.withCodec(schema, Codec.make(type, { decode: Result.succeed, encode: (a: unknown) => Result.succeed({ ...(a as object), extra: 1 } as never) })))
    const r = Schema.stringify(s, type, { a: 1 } as never, { style: "compact" })
    expect(r._tag === "Failure" && outcome(r.failure)).toBe("unknown-field $.extra")
  })

  it("a value tree written as schema-based JSON", () => {
    const value = rec({ a: num("1"), extra: num("2") })
    const type = (closed: boolean) => h.jsonType(h.Record({ a: h.Int32 }, { closed }))
    expect(() => toSchemaBasedJson(type(true), value)).toThrow("unexpected field 'extra' (record is closed) at $.extra")
    expect(Object.keys(toSchemaBasedJson(type(false), value) as object)).toEqual(["a"])
  })

  it("what decoding gives is written again", () => {
    const { type } = schemaOf("Tree")
    const text = "{ v: 1, kids: [{ v: 2, kids: [] }] }"
    expect(ok(Schema.stringify(shop.schema, type, ok(Schema.decode(shop.schema, type, text)), { style: "compact" }))).toBe(text)
  })

  it("the code is the one decoding gives", () => {
    expect(errorCode((Schema.decode(shop.schema, schemaOf("Root").type, "{ a: 1, extra: 3 }") as { readonly failure: HausError }).failure)).toBe("unknown-field")
  })
})
