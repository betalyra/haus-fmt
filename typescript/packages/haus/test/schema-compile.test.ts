import { readFileSync } from "node:fs"
import { join } from "node:path"
import { describe, expect, it } from "vitest"
import { canonical, compileSchemaFile, HausSchemaFileError, parseOptionsOf, parseSchemaFile, schemaDeclarations, schemaFileAt, Sources, type EngineCodec as Codec, type ModuleResolver, type StandardSchemaV1 } from "../src/index.js"
import { nodeFiles } from "../src/node.js"
import * as h from "../src/schema.js"

const examples = join(import.meta.dirname, "../../../../examples")
const read = (name: string) => readFileSync(join(examples, name), "utf8")
const compile = (name: string) => compileSchemaFile(read(name), schemaFileAt(join(examples, name), nodeFiles).options)

/** A resolver with the built-in official packages, for a schema given as text. */
const builtIns = (): ModuleResolver => {
  const sources = Sources.make("x.schema.haus", { "x.schema.haus": "" })
  if (sources._tag === "Failure") throw sources.failure
  return parseOptionsOf(sources.success).options.resolver!
}

describe("schemas from schema files", () => {
  it("compile a record that reaches its own record case by name (found by the schema-file fuzzer)", () => {
    const { schemas } = compileSchemaFile("type C = { s: < S B | N > }\ntype B = C")
    const c = schemas.C!
    const v = h.parse(c, "{ s: S { s: S { s: N } } }")
    expect(canonical(h.encode(c, v))).toBe("{s:S{s:S{s:N}}}")
    expect(() => h.parse(c, "{ s: S { s: 1 } }")).toThrow()
  })

  it("decode data the way the declarations say", () => {
    const { schemas } = compile("thread.schema.haus")
    const thread = h.parse(schemas.Root!, read("thread.haus")) as { author: string; likes: bigint; at: string; replies: unknown[] }
    expect(typeof thread.author).toBe("string")
    expect(typeof thread.likes).toBe("bigint")
    expect(thread.at).toBe("2026-11-01T09:00:00Z") // std/time values keep their text
    expect(Array.isArray(thread.replies)).toBe(true)
  })

  it("resolve imported schema packages", () => {
    const { schemas } = compile("order.schema.haus")
    const order = h.parse(schemas.Root!, read("order.haus")) as { status: unknown }
    expect(order.status).toEqual(expect.objectContaining({ _tag: expect.any(String) }))
  })

  it("know which types are streams", () => {
    const { schemas, streams } = compile("logs.schema.haus")
    const name = [...streams][0]!
    expect(schemas[name]).toBeDefined()
  })

  it("map every kind of type", () => {
    const { schemas } = compileSchemaFile(`
      import std/time (Date, Duration)
      type Level = closed < Debug | Info >
      type Event = < Click { x: Int32, y: Int32 } | Key String | Tick >
      type Root = closed {
        level: Level,
        events: Array Event,
        price: Decimal,
        big: Int64,
        note?: Maybe String,
        tags: Map Bool,
        day: Date,
        wait: Duration,
      }
    `)
    const root = h.parse(schemas.Root!, `{
      level: Info,
      events: [Click { x: 1, y: 2 }, Key("a"), Tick, Scroll(3)],
      price: 19.90,
      big: 9007199254740993,
      note: None,
      tags: { a: True },
      day: Date("2026-11-12"),
      wait: Duration("PT48H"),
    }`) as Record<string, unknown>
    expect(root.level).toBe("Info")
    expect(root.events).toEqual([
      { _tag: "Click", x: 1, y: 2 },
      { _tag: "Key", values: ["a"] },
      { _tag: "Tick" },
      expect.objectContaining({ _tag: "@unknown", tag: "Scroll" }),
    ])
    expect(root.price).toBe("19.90")
    expect(root.big).toBe(9007199254740993n)
    expect(root.note).toEqual({ _tag: "None" })
    expect(root.tags).toEqual(new Map([["a", true]]))
    expect(root.day).toBe("2026-11-12")
    expect(root.wait).toBe("PT48H")
  })

  it("decode Int as a bigint of any size, and write it back unchanged", () => {
    const { schemas } = compileSchemaFile(`type Root = Int`)
    const text = "340282366920938463463374607431768211457" // 2^128 + 1
    expect(h.parse(schemas.Root!, text)).toBe(2n ** 128n + 1n)
    expect(h.stringify(schemas.Root!, h.parse(schemas.Root!, text))).toBe(text)
  })

  it("enforce ranges and closed records", () => {
    const { schemas } = compileSchemaFile(`type Root = closed { n: UInt8 }`)
    expect(() => h.parse(schemas.Root!, `{ n: 300 }`)).toThrow("out of range for UInt8")
    expect(() => h.parse(schemas.Root!, `{ n: 1, extra: 2 }`)).toThrow("unexpected field")
  })

  it("handle recursive and generic types", () => {
    const { schemas } = compileSchemaFile(`
      type List a = < Nil | Cons a (List a) >
      type Root = List Int
    `)
    expect(h.parse(schemas.Root!, "Cons(1, Cons(2, Nil))")).toEqual({
      _tag: "Cons", values: [1n, { _tag: "Cons", values: [2n, { _tag: "Nil" }] }],
    })
  })

  it("treat a case whose one argument names a record as a record case (spec §15)", () => {
    const { schemas, file } = compileSchemaFile(`
      type Rec = { w: Int32, tags?: Array String }
      type Alias = Rec
      type Alias2 = Alias
      type Page a = { w: a, tags?: Array String }
      type Inline = < Box { w: Int32, tags?: Array String } | Empty >
      type Paren = < Box ({ w: Int32, tags?: Array String }) | Empty >
      type Named = < Box Rec | Empty >
      type Chain = < Box Alias2 | Empty >
      type Applied = < Box (Page Int32) | Empty >
      type Id a = a
      type ById = < Box (Id Rec) | Empty >
      type Nat = < Z | S Nat >
      type Spread = < ...Named | Other >
      type GenBox a = < Box a | Empty >
      type Gen = GenBox Rec
    `)
    for (const text of ["Box { w: 1 }", "Box({ w: 1, tags: [\"a\"] })", "Box { w: 1, extra: 2 }", "Empty"]) {
      const value = (name: string) => h.parse(schemas[name]!, text)
      const json = (name: string) => h.toJson(schemas[name]!, value(name))
      for (const name of ["Paren", "Named", "Chain", "Applied", "ById", "Spread"]) {
        expect(value(name), `${name}: ${text}`).toEqual(value("Inline"))
        expect(json(name), `${name}: ${text}`).toBe(json("Inline"))
        expect(h.fromJson(schemas[name]!, json("Inline"))).toEqual(value("Inline"))
      }
    }
    expect(h.toJson(schemas.Named!, h.parse(schemas.Named!, "Box { w: 1 }"))).toBe(`{"_tag":"Box","w":1}`)
    // A recursive case resolves once every type is known.
    expect(h.parse(schemas.Nat!, "S(S(Z))")).toEqual({ _tag: "S", values: [{ _tag: "S", values: [{ _tag: "Z" }] }] })
    // A type parameter is never a record, even where its argument is one.
    expect(h.parse(schemas.Gen!, "Box { w: 1 }")).toEqual({ _tag: "Box", values: [{ w: 1 }] })
    expect(h.toJson(schemas.Gen!, h.parse(schemas.Gen!, "Box { w: 1 }"))).toBe(`{"_tag":"Box","value":{"w":1}}`)
    // The declarations agree: the record's fields beside the tag, by its name where it has one.
    const decl = schemaDeclarations(file)
    const box = `{ readonly _tag: "Box"; readonly w: h$.Host<H$, "prelude#Int32", number>; readonly tags?: ReadonlyArray<h$.Host<H$, "prelude#String", string>> }`
    const named = (type: string) => `{ readonly _tag: "Box" } & ${type}`
    for (const [name, type] of [
      ["Inline", box], ["Paren", box], ["Named", named("Rec<H$>")], ["Chain", named("Alias2<H$>")], ["Applied", named(`Page<H$, h$.Host<H$, "prelude#Int32", number>>`)],
      ["ById", named(`Id<H$, h$.Host<H$, "./schema#Rec", Rec<H$>>>`)],
    ] as const) expect(decl).toContain(`export type ${name}<H$ = {}> = ${type} | { readonly _tag: "Empty" } | h$.Unknown;`)
  })

  it("agree with hand-written schemas where a Recursive record is a case's one argument (spec §15)", () => {
    const { schemas } = compileSchemaFile(`
      type Node = { name: String, next?: Node, then: Maybe Event }
      type Event = < Start Node | Odd Weird | Stop >
      type Weird = { n: Int32 }
    `)
    interface Node { readonly name: string; readonly next?: Node; readonly then: h.Maybe<Event> }
    type Event = ({ readonly _tag: "Start" } & Node) | { readonly _tag: "Odd"; readonly n: number } | { readonly _tag: "Stop" } | h.Unknown
    // Built when first used: Event is defined below, and Node is a record only once it is built.
    const Node = h.Recursive<Node>("Node", (self) => h.Record({ name: h.String, next: h.Optional(self), then: h.Maybe(Event) }))
    const Weird = h.Recursive<{ readonly n: number }>("Weird", () => h.Recursive("Inner", () => h.Record({ n: h.Int32 })))
    const Event: h.Schema<Event> = h.OpenVariant({ Start: Node, Odd: Weird, Stop: h.Unit })
    // The case's type has the record's fields beside the tag.
    const start: h.Infer<typeof Event> = { _tag: "Start", name: "x", then: { _tag: "None" } }
    expect(h.toJson(Event, start)).toBe(`{"_tag":"Start","name":"x","then":null}`)
    for (const text of [
      `Start { name: "a", next: { name: "b", then: None }, then: Some(Stop) }`,
      `Start { name: "a", then: Some(Start { name: "c", then: Some(Odd { n: 3 }) }), extra: 1 }`,
      `Odd { n: 1 }`,
      `Stop`,
      `Later(1)`,
    ]) {
      const written = h.parse(Event, text)
      const fromFile = h.parse(schemas.Event!, text)
      expect(written, text).toEqual(fromFile)
      const json = h.toJson(schemas.Event!, fromFile)
      expect(h.toJson(Event, written), text).toBe(json)
      expect(h.fromJson(Event, json), text).toEqual(written)
      expect(h.stringify(Event, written)).toBe(h.stringify(schemas.Event!, fromFile))
    }
    expect(h.toJson(Event, h.parse(Event, `Odd { n: 1 }`))).toBe(`{"_tag":"Odd","n":1}`)
    // A record case takes a record, as the schema file's does.
    for (const text of [`Start("a")`, `Odd(1)`]) {
      expect(() => h.parse(Event, text)).toThrow(/expects a record payload/)
      expect(() => h.parse(schemas.Event!, text)).toThrow(/expects a record payload/)
    }
    // A Recursive that isn't a record stays a positional case.
    const Ints = h.Recursive<readonly number[]>("Ints", () => h.Array(h.Int32))
    expect(h.parse(h.Variant({ L: Ints }), "L([1])")).toEqual({ _tag: "L", value: [1] })
  })

  it("are Standard Schemas", () => {
    const { schemas } = compileSchemaFile(`type Root = { id: Int }`)
    const s = schemas.Root as StandardSchemaV1<unknown, unknown>
    expect(s["~standard"].validate(`{ id: "x" }`)).toEqual({ issues: [expect.objectContaining({ path: ["id"] })] })
  })
})

describe("codecs", () => {
  // A shop's currencies: a codec narrower than Currency's rule (three capital letters).
  const capitals: Codec = {
    id: "@haus-fmt/money@1#Currency",
    apply: (base) => h.refine(base, (c) => (c === "EUR" || c === "USD" ? undefined : "not a currency of the shop: EUR or USD")),
  }
  const order = (codecs: readonly Codec[]) =>
    compileSchemaFile(`import @haus-fmt/money (Money)\ntype Order = { total: Money, paid: Array Money }`, { resolver: builtIns(), codecs }).schemas.Order!

  it("apply wherever their type occurs, inside imported packages too", () => {
    const text = `{ total: Money(19.90, EUR), paid: [Money(1, USD)] }`
    expect(h.stringify(order([capitals]), h.parse(order([capitals]), text), { style: "compact" })).toBe(text)
    expect(() => h.parse(order([]), text.replace("USD", "CHF"))).not.toThrow()
    expect(() => h.parse(order([capitals]), text.replace("USD", "CHF"))).toThrow(/EUR or USD at \$\.paid\[0\]\[1\]/)
    // The rule runs first, whatever the codecs: a currency it rejects is its own.
    expect(() => h.parse(order([]), text.replace("USD", "Usd"))).toThrow(expect.objectContaining({ code: "rule-rejected", path: ["paid", 0, 1] }))
    // Encoding applies the codec too.
    expect(() => h.stringify(order([capitals]), { total: { _tag: "Money", values: ["1", "CHF"] }, paid: [] })).toThrow(/EUR or USD/)
  })

  it("a value the schema accepts and the codec rejects is codec-rejected; encoding it, cannot-encode", () => {
    const text = `{ total: Money(19.90, EUR), paid: [Money(1, CHF)] }`
    expect(() => h.parse(order([capitals]), text)).toThrow(expect.objectContaining({ code: "codec-rejected", path: ["paid", 0, 1] }))
    expect(() => h.stringify(order([capitals]), { total: { _tag: "Money", values: ["1", "CHF"] }, paid: [] })).toThrow(expect.objectContaining({ code: "cannot-encode" }))
  })

  it("for types the schema doesn't contain never run: the warning unused-codec; two for one type are an error", () => {
    const other: Codec = { id: "@haus-fmt/geo@1#LatLng", apply: (base) => base }
    expect(() => order([capitals, other])).not.toThrow()
    expect(() => order([capitals, capitals])).toThrow("two codecs for @haus-fmt/money@1#Currency")
  })

  it("unused-codec: once per id no type has, not for the prelude, std/time or the imported package's types (spec §13.4)", () => {
    const compiled = (codecs: readonly Codec[]) =>
      compileSchemaFile(`import @haus-fmt/money (Currency)\ntype Order = { shown: Currency }`, { resolver: builtIns(), codecs }).warnings
    const major2: Codec = { id: "@haus-fmt/money@2#Money", apply: (base) => base }
    expect(compiled([capitals, major2])).toEqual([{ code: "unused-codec", id: "@haus-fmt/money@2#Money", message: "a codec is set for @haus-fmt/money@2#Money, but no type has that id: it never runs" }])
    const known = ["@haus-fmt/money@1#Money", "prelude#Decimal", "std/time#Instant", "./schema#Order"].map((id): Codec => ({ id, apply: (base) => base }))
    expect(compiled([capitals, ...known])).toEqual([])
  })

  it("for the prelude and std/time apply wherever their type occurs, in a package's types too (spec §13.4)", () => {
    const tenths: Codec = { id: "prelude#Decimal", apply: (base) => h.refine(base as h.Schema<string>, (d) => (/\.\d{2,}$/.test(d) ? "at most one decimal" : undefined)) }
    const at: Codec = { id: "std/time#Instant", apply: (base) => h.transform(base as h.Schema<string>, (s) => new globalThis.Date(s), (d) => d.toISOString().replace(".000Z", "Z")) }
    const { schemas } = compileSchemaFile(`import @haus-fmt/money (Money)\nimport std/time (Instant)\ntype Order = { total: Money, at: Instant, rate: Decimal }`, { resolver: builtIns(), codecs: [tenths, at] })
    const order = h.parse(schemas.Order!, `{ total: Money(1.5, EUR), at: Instant("2026-11-01T09:00:00Z"), rate: 0.5 }`) as { at: globalThis.Date }
    expect(order.at).toBeInstanceOf(globalThis.Date)
    expect(h.stringify(schemas.Order!, order, { style: "compact" })).toBe(`{ total: Money(1.5, EUR), at: Instant("2026-11-01T09:00:00Z"), rate: 0.5 }`)
    // Inside the package's Money too.
    expect(() => h.parse(schemas.Order!, `{ total: Money(1.55, EUR), at: Instant("2026-11-01T09:00:00Z"), rate: 0.5 }`)).toThrow(expect.objectContaining({ code: "codec-rejected", path: ["total", 0] }))
  })

  it("runs on the type a value is decoded with; inside a Secret its rejection is invalid-secret; encoding, cannot-encode at the codec's place", () => {
    const options = { resolver: builtIns(), codecs: [capitals] }
    const { schemas } = compileSchemaFile(`import @haus-fmt/money (Currency)\ntype Code = Currency\ntype Key = { c: Secret Currency }`, options)
    expect(() => h.parse(schemas.Code!, `CHF`)).toThrow(expect.objectContaining({ code: "codec-rejected", path: [] }))
    expect(() => h.parse(schemas.Key!, `{ c: CHF }`)).toThrow(expect.objectContaining({ code: "invalid-secret", path: ["c"] }))
    expect(() => h.stringify(order([capitals]), { total: { _tag: "Money", values: ["1", "CHF"] }, paid: [] })).toThrow(expect.objectContaining({ code: "cannot-encode", path: ["total", 1] }))
  })

  it("apply to recursive types", () => {
    // A schema from text with no file name has the ids ./schema#… (spec §13.3, packages.identity.text-schema).
    const shallow: Codec = { id: "./schema#Tree", apply: (base) => h.refine(base, (t) => ((t as { kids: unknown[] }).kids.length <= 1 ? undefined : "at most one child")) }
    const { schemas } = compileSchemaFile(`type Tree = { kids: Array Tree }`, { codecs: [shallow] })
    expect(() => h.parse(schemas.Tree!, `{ kids: [{ kids: [] }] }`)).not.toThrow()
    expect(() => h.parse(schemas.Tree!, `{ kids: [{ kids: [{ kids: [] }, { kids: [] }] }] }`)).toThrow(/at most one child at \$\.kids\[0\]/)
  })

  it("can't apply to a record case by name: codec-unreachable", () => {
    const rec: Codec = { id: "./schema#R", apply: (base) => base }
    expect(() => compileSchemaFile(`type R = { w: Int32 }\ntype V = < Box R >`, { codecs: [rec] })).toThrow(expect.objectContaining({ code: "codec-unreachable" }))
  })

  it("can change the host type with h.transform; a decode that throws is codec-rejected at the value's place", () => {
    type Amount = { readonly _tag: "Money"; readonly values: readonly [string, string] }
    const cents: Codec = {
      id: "@haus-fmt/money@1#Money",
      apply: (base) => h.transform(base as h.Schema<Amount>, ({ values: [amount, currency] }) => {
        if (!/^-?\d+\.\d\d$/.test(amount)) throw new Error(`${amount} doesn't have two decimal places`)
        return { cents: BigInt(amount.replace(".", "")), currency }
      }, ({ cents, currency }): Amount => {
        const sign = cents < 0n ? "-" : ""
        const abs = cents < 0n ? -cents : cents
        return { _tag: "Money", values: [`${sign}${abs / 100n}.${String(abs % 100n).padStart(2, "0")}`, currency] }
      }),
    }
    const schema = order([cents])
    const text = `{ total: Money(19.90, EUR), paid: [Money(-0.05, USD)] }`
    const value = h.parse(schema, text)
    expect(value).toEqual({ total: { cents: 1990n, currency: "EUR" }, paid: [{ cents: -5n, currency: "USD" }] })
    expect(h.stringify(schema, value, { style: "compact" })).toBe(text)
    expect(() => h.parse(schema, `{ total: Money(19.9, EUR), paid: [] }`)).toThrow(expect.objectContaining({ code: "codec-rejected", path: ["total"], message: expect.stringContaining("19.9 doesn't have two decimal places") }))
    // It runs after the schema: what the schema rejects stays the schema's error.
    expect(() => h.parse(schema, `{ total: Money("x", EUR), paid: [] }`)).toThrow(expect.objectContaining({ code: "type-mismatch" }))
  })
})

describe("declarations", () => {
  it("declare types, with the codecs' host types, and their handles", () => {
    const decl = schemaDeclarations(parseSchemaFile(`
      import std/time (Date, Instant)
      // a level
      type Level = closed < Debug | Info >
      type List a = < Nil | Cons a (List a) >
      type Root = { level: Level, n: List Int, at: Instant, when?: Maybe Date }
      type Log = Stream Root
    `))
    expect(decl).toContain(`import type * as h$ from "@haus-fmt/haus";`)
    expect(decl).toContain(`export type Level<H$ = {}> = "Debug" | "Info";`)
    expect(decl).toContain(`export type List<H$, A> = { readonly _tag: "Nil" } | { readonly _tag: "Cons"; readonly values: readonly [A, List<H$, A>] } | h$.Unknown;`)
    expect(decl).toContain(
      `export type Root<H$ = {}> = { readonly level: h$.Host<H$, "./schema#Level", Level<H$>>; readonly n: List<H$, h$.Host<H$, "prelude#Int", bigint>>; readonly at: h$.Host<H$, "std/time#Instant", h$.Instant>; readonly when?: h$.Maybe<h$.Host<H$, "std/time#Date", h$.Date>> };`,
    )
    expect(decl).toContain(`export interface Root$ extends h$.TypeLambda { readonly type: h$.Host<this["hosts"], "./schema#Root", Root<this["hosts"]>> }`)
    expect(decl).toContain(`export declare const Root: h$.Type<Root$, "./schema#Root">;`)
    expect(decl).toContain(`export declare const Log: h$.StreamType<Log$, "./schema#Log">;`)
    expect(decl).not.toContain("export declare const List")
  })
})

describe("comments, whitespace and strings are those of data files (spec §14)", () => {
  const codeAt = (text: string): [string, number, number] => {
    try {
      parseSchemaFile(text)
    } catch (e) {
      if (!(e instanceof HausSchemaFileError)) throw e
      return [e.code, e.line, e.column]
    }
    throw new Error("accepted")
  }

  it.each([
    ['type A = { "x: Int }', "unterminated-string", 1, 12],
    ["type A = Int /* never closed", "unterminated-comment", 1, 14],
    // Read left to right (spec §4): a character a comment can't hold comes before its missing `*/`.
    ["type A = Int /* a\rb *", "lone-carriage-return", 1, 18],
    ["type A = Int /* a /* b \x01 */", "control-character", 1, 24],
    ["type A = Int /* \u{202E} y", "bidi-control", 1, 17],
    ["type A = Int\rtype B = Int", "lone-carriage-return", 1, 13],
    ["// a\rb\ntype A = Int", "lone-carriage-return", 1, 5],
    ["// a\x07b\ntype A = Int", "control-character", 1, 5],
    ["/* a\x7fb */ type A = Int", "control-character", 1, 5],
    ["// a\x85b\ntype A = Int", "control-character", 1, 5],
    ["// access\u202e denied\ntype A = Int", "bidi-control", 1, 10],
    ['type A = { "a\u2066b": Int }', "bidi-control", 1, 14],
    ['type A = { "a\x07b": Int }', "control-character", 1, 14],
    ['type A = { "a\nb": Int }', "string-line-break", 1, 14],
    ['type A = { "a\\x41": Int }', "invalid-escape", 1, 14],
    ['type A = { "a\\u{D800}": Int }', "invalid-unicode-escape", 1, 14],
    // A string is read only where one may be (as Lean): a '"' anywhere else is a syntax error, whatever follows it.
    ['type A = { "a: Int, b: "" }\n', "schema-syntax", 1, 25],
    ['type A = { a: "b\n }', "schema-syntax", 1, 15],
  ])("%j: %s", (text, code, line, column) => {
    expect(codeAt(text)).toEqual([code, line, column])
  })

  it("a byte order mark at the start, CRLF line breaks and tabs in comments are fine", () => {
    expect(() => parseSchemaFile("\ufeff// a\tb\r\ntype A = Int\r\n")).not.toThrow()
  })

  it("#haus at the start of a schema file (after an optional BOM) is version-directive (spec §10, §14)", () => {
    expect(codeAt("#haus 2\ntype A = Int")).toEqual(["version-directive", 1, 1])
    expect(codeAt("#haus2\ntype A = Int")).toEqual(["version-directive", 1, 1])
    expect(codeAt("#hausfoo\ntype A = Int")).toEqual(["version-directive", 1, 1])
    expect(codeAt("\ufeff#haus 2\ntype A = Int")).toEqual(["version-directive", 1, 2])
    expect(codeAt("#not-haus\ntype A = Int")).toEqual(["schema-syntax", 1, 1])
    expect(codeAt(" #haus 2\ntype A = Int")).toEqual(["schema-syntax", 1, 2])
    expect(codeAt("// comment\n#haus 2\ntype A = Int")).toEqual(["schema-syntax", 2, 1])
    expect(codeAt("@deprecated(#haus 2)\ntype A = Int")).toEqual(["expected-value", 1, 13])
  })

  it("a file path has no ~ (grammar path); a package's version may (finding #30)", () => {
    const syntax = (code: string, column: number) => expect.objectContaining({ code, line: 1, column })
    expect(() => parseSchemaFile("import ./a~b (A)\ntype T = A")).toThrow(syntax("schema-syntax", 11))
    expect(() => parseSchemaFile("import ../x~y (A)\ntype T = A")).toThrow(syntax("schema-syntax", 12))
    expect(() => parseSchemaFile("import @a/b@1~x (A)\ntype T = A")).toThrow(expect.objectContaining({ code: "import-version" }))
    expect(() => parseSchemaFile("import ./a (A)\ntype T = A")).toThrow(expect.objectContaining({ code: "import-unavailable" }))
  })

  it("a typed single document holds one value: not-one-value at $", () => {
    const { schemas } = compileSchemaFile("type Point = { x: Int32, y: Int32 }")
    for (const text of ["{ x: 1, y: 2 }, { x: 1, y: 2 }", ""]) {
      expect(() => h.parse(schemas.Point!, text)).toThrow(expect.objectContaining({ code: "not-one-value", path: [] }))
    }
  })

  it("quoted keys take every escape of data strings", () => {
    const { schemas } = compileSchemaFile('type A = closed { "tab\\there": Int, "cr\\r": Int, "\\u{1F600}": Int, "q\\"\\\\": Int }')
    expect(h.parse(schemas.A!, '{ "tab\\there": 1, "cr\\r": 2, "😀": 3, "q\\"\\\\": 4 }')).toEqual({ "tab\there": 1n, "cr\r": 2n, "😀": 3n, 'q"\\': 4n })
  })
})
