/**
 * The API model (packages round): Sources and Package values, Schema.compile,
 * withCodec, typed decoding and encoding with handles, rules always checked,
 * secrets and revealSecrets, Results everywhere.
 */
import { describe, expect, expectTypeOf, it } from "vitest"
import {
  Codec, Decimal, Instant, Package, pipe, Prelude, Result, Schema, Secret, Sources, StdTime, Type, type Const, type HausError, type Host, type TypeLambda,
} from "../src/haus.js"
import * as haus from "../src/haus.js"
import { Currency, money, Money } from "../src/money.js"
import { LatLng } from "../src/geo.js"
import { Uuid } from "../src/uuid.js"
import { checkText, errorJson, HausCodecRejectedError, HausRuleRejectedError, type CheckIssue } from "../src/index.js"

/** The success of a Result, or the test fails with its error. */
const ok = <A>(r: Result<A, HausError>): A => {
  if (r._tag === "Failure") throw new Error(`expected a success: ${r.failure.message}`)
  return r.success
}
const failure = <A, E extends HausError<unknown>>(r: Result<A, E>): E => {
  if (r._tag === "Success") throw new Error("expected a failure")
  return r.failure
}

const ORDER = `
import @haus-fmt/money (Money)
import std/time (Instant)
type Order = { id: Int, total: Money, placed: Instant, key?: Secret String }
type Log = Stream Order
`

/** Hand-written handles, as @haus-fmt/import declares them. */
type Order<H = {}> = {
  readonly id: Host<H, "prelude#Int", bigint>
  readonly total: Host<H, "@haus-fmt/money@1#Money", Money<H>>
  readonly placed: Host<H, "std/time#Instant", string>
  readonly key?: Secret<Host<H, "prelude#String", string>>
}
interface Order$ extends TypeLambda {
  readonly type: Host<this["hosts"], "./order#Order", Order<this["hosts"]>>
}
const Order = Type.make<Order$, "./order#Order">("./order#Order")
const Log = Type.stream<Order$, "./order#Log">("./order#Log")

const sources = (text = ORDER) => ok(Sources.make("order.schema.haus", { "order.schema.haus": text }))
const schema = ok(Schema.compile(sources()))
const text = `{ id: 1, total: Money(19.90, EUR), placed: Instant("2026-11-07T10:00:00+01:00") }`

describe("Schema.compile and typed decoding", () => {
  it("decodes with a handle, data-first and data-last, giving Results", () => {
    const order = ok(Schema.decode(schema, Order)(text))
    expectTypeOf(order).toEqualTypeOf<Order>()
    expect(order).toEqual({ id: 1n, total: { _tag: "Money", values: ["19.90", "EUR"] }, placed: "2026-11-07T10:00:00+01:00" })
    expect(ok(Schema.decode(schema, Order, text))).toEqual(order)
    expect(ok(pipe(text, Schema.decode(schema, Order)))).toEqual(order)
    expect(failure(Schema.decode(schema, Order)(`{ id: "x" }`)).code).toBe("type-mismatch")
    expect(failure(Schema.decode(schema, Order)(`{`)).code).toBe("unclosed-bracket")
  })

  it("decodes with the official packages' handles and the built-in ones", () => {
    expect(ok(Schema.decode(schema, Money)(`Money(1, USD)`))).toEqual({ _tag: "Money", values: ["1", "USD"] })
    expect(ok(Schema.decode(schema, Prelude.Decimal)(`1.50`))).toBe("1.50")
    // A handle the schema doesn't have: a mistake of the configuration, without a code.
    expect(failure(Schema.decode(schema, LatLng)(`LatLng(1, 2)`)).code).toBeUndefined()
  })

  it("stream types: every item, each error at $[i]", () => {
    const items = ok(Schema.decode(schema, Log)(`${text},\n${text},\n`))
    expect(items).toHaveLength(2)
    const e = failure(Schema.decode(schema, Log)(`${text},\n{ id: "x" },\n`))
    expect(e.code).toBe("type-mismatch")
    expect("path" in e && e.path[0]).toBe(1)
    expect(ok(Schema.stringify(schema, Log)(items, { style: "compact" }))).toBe(`${text},\n${text},\n`)
  })

  it("encodes and writes back what it decoded; schema-based JSON both ways", () => {
    const order = ok(Schema.decode(schema, Order)(text))
    expect(ok(Schema.stringify(schema, Order)(order, { style: "compact" }))).toBe(text)
    const json = ok(Schema.toJson(schema, Order)(order))
    // A currency is an open variant's tag (`< >`): `{"_tag": …}` in schema-based JSON (spec §16.3).
    expect(json).toBe(`{"id":"1","total":{"_tag":"Money","values":["19.90",{"_tag":"EUR"}]},"placed":"2026-11-07T10:00:00+01:00"}`)
    expect(ok(Schema.fromJson(schema, Order)(json))).toEqual(order)
    expect(failure(Schema.stringify(schema, Order)(order, { indent: -1 })).code).toBeUndefined()
    expect(failure(Schema.stringify(schema, Order)(order, { indent: 17 })).message).toMatch(/indent must be at most 16, not 17/)
    expect(Schema.stringify(schema, Order)(order, { indent: 16 })._tag).toBe("Success")
  })

  it("is a Standard Schema per type", () => {
    const s = Schema.standard(schema, Order)
    expect(s["~standard"].validate(text)).toEqual({ value: expect.objectContaining({ id: 1n }) })
    expect(s["~standard"].validate(`{ id: "x" }`)).toEqual({ issues: [expect.objectContaining({ path: ["id"] })] })
  })
})

describe("rules, always checked (spec/rules.md, packages.md §6)", () => {
  it("an official package's rule: Money(1, Eur) is rule-rejected, naming the type; encoding, cannot-encode", () => {
    const e = failure(Schema.decode(schema, Order)(text.replace("EUR", "Eur")))
    if (!(e instanceof HausRuleRejectedError)) throw new Error(`expected rule-rejected, got ${e.code}`)
    expect(e.code).toBe("rule-rejected")
    expect(e.path).toEqual(["total", 1])
    expect(e.type).toBe("@haus-fmt/money@1#Currency")
    expect(e.reason).toBe("a currency is three capital letters A-Z, without payload")
    // Its JSON form has the member type (spec §17), and no other.
    expect(errorJson(e)).toEqual({ code: "rule-rejected", message: e.reason, line: expect.any(Number), column: expect.any(Number), path: "$.total[1]", type: "@haus-fmt/money@1#Currency", hint: e.hint, docs: e.docs })
    const order = ok(Schema.decode(schema, Order)(text))
    const bad = { ...order, total: { _tag: "Money" as const, values: [ok(Decimal.make("1")), "Eur"] as const } }
    expect(failure(Schema.encode(schema, Order)(bad)).code).toBe("cannot-encode")
  })

  it("inside a Secret, a rule's rejection is invalid-secret, with nothing of the value and no type", () => {
    const secret = ok(Schema.compile(sources(`import @haus-fmt/money (Currency)\ntype Root = { c: Secret Currency }`)))
    const Root = Type.make<Const<unknown>, "./order#Root">("./order#Root")
    const e = failure(Schema.decode(secret, Root)(`{ c: Eur }`))
    expect(e.code).toBe("invalid-secret")
    expect(e).not.toHaveProperty("type")
    expect(e.message).not.toContain("Eur")
  })

  it("checking only checks the rules by default, as decoding does: a compiled schema's, or a schema file's alone", () => {
    const bad = text.replace("EUR", "Eur")
    const issues = (r: { readonly issues: readonly CheckIssue[] }) => r.issues.filter((i) => i.severity === "error").map((i) => [i.code, i.path, i.type])
    const expected = [["rule-rejected", "$.total[1]", "@haus-fmt/money@1#Currency"]]
    expect(issues(checkText(schema, "Order", bad))).toEqual(expected)
    expect(issues(checkText(schema.file, "Order", bad))).toEqual(expected)
  })

  it("a copy of an official package that differs can't replace it: duplicate-package", () => {
    const copy = ok(Package.make({ manifest: `{ name: "@haus-fmt/money", version: "1.0.0" }`, schema: "type Money = < >" }))
    expect(failure(Schema.compile(Sources.withPackage(sources(), copy))).code).toBe("duplicate-package")
    // The same files are the built-in package.
    expect(ok(Schema.compile(Sources.withPackage(sources(), ok(Package.make({ manifest: money.manifest, schema: money.schema })))))).toBeDefined()
  })

  it("withPackage given anything but a Package (Package.make's Result, say) is a TypeError that says so, at once", () => {
    const made = Package.make({ manifest: money.manifest, schema: money.schema })
    expect(() => Sources.withPackage(sources(), made as never)).toThrow(new TypeError("Sources.withPackage: the package given is a Result (take the Package out of Package.make's Result first)"))
    expect(() => Sources.withPackage(made as never)).toThrow(TypeError)
    expect(() => Sources.withPackage(sources(), undefined as never)).toThrow("Sources.withPackage: the package given is not a Package (undefined)")
    expect(() => Sources.withPackage(sources(), { name: "@acme/x" } as never)).toThrow("not a Package (object)")
  })

  const CODES = `type Code = < >\n  by "three capital letters"\n  where tag is upper*3 otherwise "three capitals"\n  ok  ABC\n  bad Abc\ntype Label = String`
  const codes = (fields = "") => ok(Package.make({ manifest: `{ name: "@acme/codes", version: "1.0.0"${fields} }`, schema: CODES }))
  const app = (pkg: Package, type = "Code") => Sources.withPackage(ok(Sources.make("app.schema.haus", { "app.schema.haus": `import @acme/codes (${type})\ntype Root = { c: ${type} }` })), pkg)
  const Code = Type.make<Const<string>, "@acme/codes@1#Code">("@acme/codes@1#Code")

  it("a package's rules are in its schema.haus and load with it", () => {
    const s = ok(Schema.compile(app(codes())))
    expect(failure(Schema.decode(s, Code)("Abc"))).toMatchObject({ code: "rule-rejected", type: "@acme/codes@1#Code", reason: "three capitals" })
    expect(ok(Schema.decode(s, Code)("ABC"))).toBe("ABC")
  })

  it("a manifest with the field rules of packages draft 0.2: package-manifest, where an import reaches the package", () => {
    for (const rules of [`, rules: { "Code": "iso" }`, `, rules: {}`, `, rules: "iso"`]) {
      const e = failure(Schema.compile(app(codes(rules))))
      expect(e.code).toBe("package-manifest")
      expect(e.message).toContain("@acme/codes")
      expect(e.message).toContain("rules")
    }
    // Given, not reached: no error.
    expect(ok(Schema.compile(Sources.withPackage(sources(), codes(`, rules: {}`))))).toBeDefined()
  })

  it("std/uuid is a standard module, its rule built in; the former package @haus-fmt/uuid says where it went", () => {
    const s = ok(Schema.compile(sources(`import std/uuid (Uuid)\ntype Root = { id: Uuid }`)))
    expect(ok(Schema.decode(s, Uuid)(`Uuid("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57")`))).toBe("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57")
    expect(failure(Schema.decode(s, Uuid)(`Uuid("0190C7A8-5B6E-7D3F-9A41-6C2E8F1B0D57")`))).toMatchObject({ code: "rule-rejected", type: "std/uuid#Uuid" })
    const moved = failure(Schema.compile(sources(`import @haus-fmt/uuid (Uuid)\ntype Root = { id: Uuid }`)))
    expect(moved.code).toBe("import-not-found")
    expect(moved.message).toContain("import std/uuid (Uuid)")
    expect("hint" in moved && moved.hint).toContain("std/uuid")
  })

  it("a file std/uuid.schema.haus has a file's id, ./std/uuid#Uuid: a codec for the standard Uuid never runs on it (packages.identity.file-prefix)", () => {
    const s = ok(Schema.compile(ok(Sources.make("app.schema.haus", {
      "app.schema.haus": "import ./std/uuid (Uuid)\ntype Root = { id: Uuid }",
      "std/uuid.schema.haus": "type Uuid = closed < Uuid Int >",
    }))))
    expect(s.file.definition("Uuid")?.id).toBe("./std/uuid#Uuid")
    expect(s.file.definition("Root")?.id).toBe("./app#Root")
    let ran = false
    const codec = Codec.make(Uuid, { decode: (u) => ((ran = true), Result.succeed(u)), encode: Result.succeed })
    const withCodec = ok(Schema.withCodec(s, codec))
    expect(withCodec.warnings.map((w) => w.code)).toContain("unused-codec")
    const Root = Type.make<Const<unknown>, "./app#Root">("./app#Root")
    expect(ok(Schema.decode(withCodec, Root)("{ id: Uuid(7) }"))).toEqual({ id: { _tag: "Uuid", values: [7n] } })
    expect(ran).toBe(false)
  })

  it("std/time's rules come from its schema; a string they reject is invalid-time at the string", () => {
    const e = failure(Schema.decode(schema, Order)(text.replace("2026-11-07", "2026-02-30")))
    expect(e).toMatchObject({ code: "invalid-time", path: ["placed", 0] })
    expect(e).not.toHaveProperty("type")
    const issues = checkText(schema, "Order", text.replace("2026-11-07", "2026-02-30")).issues.filter((i) => i.severity === "error")
    expect(issues.map((i) => [i.code, i.path])).toEqual([["invalid-time", "$.placed[0]"]])
    expect(issues[0]!.message).toContain("the month has no such day")
  })
})

describe("codecs: typed pairs (spec §13.4, packages.md §7)", () => {
  const instantAsDate = Codec.make(StdTime.Instant, {
    decode: (s) => Result.succeed(new Date(s)),
    encode: (d) => (Number.isNaN(d.getTime()) ? Result.fail("an invalid Date") : Instant.make(d.toISOString())),
  })

  it("change the host type wherever the type is, typed through the schema", () => {
    const withDates = ok(Schema.withCodec(schema, instantAsDate))
    const order = ok(Schema.decode(withDates, Order)(text))
    expectTypeOf(order.placed).toEqualTypeOf<globalThis.Date>()
    expect(order.placed).toBeInstanceOf(Date)
    expect(ok(Schema.stringify(withDates, Order)(order, { style: "compact" }))).toBe(text.replace("10:00:00+01:00", "09:00:00.000Z"))
    expect(failure(Schema.encode(withDates, Order)({ ...order, placed: new Date(Number.NaN) })).code).toBe("cannot-encode")
    // Data-last in a pipe.
    expect(ok(pipe(Result.succeed(schema), Result.flatMap(Schema.withCodec(instantAsDate))))).toBeDefined()
  })

  it("rules run before codecs: a looser Currency codec doesn't let Money(1, Bitcoin) pass", () => {
    const anyCurrency = Codec.make(Currency, { decode: (c) => Result.succeed(c), encode: (c) => Result.succeed(c) })
    const s = ok(Schema.withCodec(schema, anyCurrency))
    expect(failure(Schema.decode(s, Money)(`Money(1, Bitcoin)`))).toMatchObject({ code: "rule-rejected", type: "@haus-fmt/money@1#Currency" })
  })

  class UnsupportedCurrency extends Error {
    constructor(readonly currency: string) {
      super(`${currency} is not sold here`)
    }
  }
  const SHOP = new Set(["EUR", "USD"])
  const shopCurrency = Codec.make(Currency, {
    decode: (c) => (typeof c === "string" && SHOP.has(c) ? Result.succeed(c as "EUR" | "USD") : Result.fail(new UnsupportedCurrency(typeof c === "string" ? c : c.tag))),
    encode: (c) => Result.succeed(c),
  })

  it("a codec's rejection is codec-rejected, with the type's id and the codec's own error as its typed cause", () => {
    const s = ok(Schema.withCodec(schema, shopCurrency))
    const r = Schema.decode(s, Money)(`Money(1, CHF)`)
    const e = failure(r)
    if (!(e instanceof HausCodecRejectedError)) throw new Error(`expected codec-rejected, got ${e.code}`)
    expectTypeOf(e.cause).toEqualTypeOf<UnsupportedCurrency>()
    expect(e.code).toBe("codec-rejected")
    expect(e.type).toBe("@haus-fmt/money@1#Currency")
    expect(e.path).toEqual([1])
    expect(e.cause).toBeInstanceOf(UnsupportedCurrency)
    expect(e.cause.currency).toBe("CHF")
    // The message comes from the cause; the JSON form has no cause (spec §17).
    expect(e.reason).toBe("CHF is not sold here")
    expect(e.toJSON()).toEqual({ code: "codec-rejected", message: "CHF is not sold here", line: 1, column: 10, path: "$[1]", type: "@haus-fmt/money@1#Currency", hint: e.hint, docs: e.docs })
    // A currency the rule rejects is the rule's, never the codec's.
    expect(failure(Schema.decode(s, Money)(`Money(1, Chf)`)).code).toBe("rule-rejected")
    // The steps before it run no codec: chained, only the codec's own error is left.
    const chained = pipe(Schema.compile(sources()), Result.flatMap(Schema.withCodec(shopCurrency)), Result.flatMap((s) => Schema.decode(s, Money)(`Money(1, CHF)`)))
    const rejected = failure(chained)
    if (!(rejected instanceof HausCodecRejectedError)) throw new Error(`expected codec-rejected, got ${rejected.code}`)
    expectTypeOf(rejected.cause).toEqualTypeOf<UnsupportedCurrency>()
    // Without codecs, no codec can reject: the cause is never.
    expectTypeOf(Schema.decode(schema, Money)).returns.toEqualTypeOf<Result<Money, HausError<never>>>()
  })

  it("a codec's rejection inside a Secret is invalid-secret; a codec's encode failing is cannot-encode", () => {
    const secret = ok(Schema.compile(sources(`import @haus-fmt/money (Currency)\ntype Root = { c: Secret Currency }`)))
    const Root = Type.make<Const<unknown>, "./order#Root">("./order#Root")
    const e = failure(Schema.decode(ok(Schema.withCodec(secret, shopCurrency)), Root)(`{ c: CHF }`))
    expect(e.code).toBe("invalid-secret")
    expect(e).not.toHaveProperty("type")
    expect(e.message).not.toContain("CHF")
    const strict = Codec.make(Currency, { decode: (c) => Result.succeed(c), encode: (c) => (typeof c === "string" && SHOP.has(c) ? Result.succeed(c) : Result.fail(new UnsupportedCurrency(String(c)))) })
    const written = failure(Schema.stringify(ok(Schema.withCodec(schema, strict)), Money)({ _tag: "Money", values: [ok(Decimal.make("1")), "CHF"] }))
    expect(written.code).toBe("cannot-encode")
    expect(written.message).toContain("CHF is not sold here")
  })

  it("a codec failing with a string: the string is the cause and the message", () => {
    const s = ok(Schema.withCodec(schema, Codec.make(Currency, { decode: (c) => (c === "EUR" ? Result.succeed(c) : Result.fail(`only EUR, not ${c}`)), encode: Result.succeed })))
    const e = failure(Schema.decode(s, Currency)(`USD`))
    expect(e).toMatchObject({ code: "codec-rejected", cause: "only EUR, not USD", reason: "only EUR, not USD", type: "@haus-fmt/money@1#Currency" })
  })

  it("two for one id, or one for a type that can't have one, are mistakes of the configuration; an id no type has warns", () => {
    const twice = ok(Schema.withCodec(schema, instantAsDate))
    expect(failure(Schema.withCodec(twice, instantAsDate)).message).toContain("two codecs for std/time#Instant")
    const log = Codec.make(Type.make<Const<unknown>, "./order#Log">("./order#Log"), { decode: Result.succeed, encode: Result.succeed })
    expect(failure(Schema.withCodec(schema, log)).message).toContain("Log is a Stream: set the codec for Order")
    const maybe = Codec.make(Type.make<Const<unknown>, "prelude#Maybe">("prelude#Maybe"), { decode: Result.succeed, encode: Result.succeed })
    expect(failure(Schema.withCodec(schema, maybe)).message).toContain("Maybe has type parameters")
    const other = Codec.make(Type.make<Const<unknown>, "@haus-fmt/money@2#Money">("@haus-fmt/money@2#Money"), { decode: Result.succeed, encode: Result.succeed })
    expect(ok(Schema.withCodec(schema, other)).warnings.map((w) => w.code)).toContain("unused-codec")
    // With typed handles, a stream's codec doesn't compile.
    // @ts-expect-error: a StreamType is no Type
    Codec.make(Log, { decode: Result.succeed, encode: Result.succeed })
  })
})

describe("secrets (spec §15)", () => {
  const keyed = `{ id: 1, total: Money(1, EUR), placed: Instant("2026-11-07T10:00:00Z"), key: "sk-1" }`

  it("decode to a Secret; encoding refuses one unless revealSecrets", () => {
    const order = ok(Schema.decode(schema, Order)(keyed))
    expect(String(order.key)).toBe("<redacted>")
    const e = failure(Schema.encode(schema, Order)(order))
    expect(e.code).toBe("cannot-encode")
    expect("path" in e && e.path).toEqual(["key"])
    expect(e.message).not.toContain("sk-1")
    expect(ok(Schema.stringify(schema, Order)(order, { style: "compact", revealSecrets: true }))).toBe(keyed)
    expect(failure(Schema.toJson(schema, Order)(order)).code).toBe("cannot-encode")
    expect(ok(Schema.toJson(schema, Order)(order, { revealSecrets: true }))).toContain(`"key":"sk-1"`)
  })
})

describe("limits of the readers without a schema", () => {
  const anything: haus.StandardSchemaV1<unknown, unknown> = { "~standard": { version: 1, vendor: "test", validate: (value) => ({ value }) } }
  const long = `"${"a".repeat(50)}"`
  const small = { maxTextLength: 20 }

  it("parsePlain, parseWith, parseWithAsync and formatText take them", async () => {
    for (const read of [haus.parsePlain, (t: string, l?: object) => haus.parseWith(anything, t, l), (t: string, l?: object) => haus.formatText(t, undefined, l)]) {
      expect(read(long)._tag).toBe("Success")
      expect(failure(read(long, small) as Result<unknown, HausError>).code).toBe("text-too-long")
    }
    expect((await haus.parseWithAsync(anything, long))._tag).toBe("Success")
    expect(failure((await haus.parseWithAsync(anything, long, small)) as Result<unknown, HausError>).code).toBe("text-too-long")
    expect(failure(haus.parsePlain("[[1]]", { maxDepth: 1 })).code).toBe("nesting-too-deep")
  })
})
