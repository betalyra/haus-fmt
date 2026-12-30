import { describe, expect, expectTypeOf, it } from "@effect/vitest"
import { BigDecimal, Data, Effect, Exit, Result, Schema, SchemaIssue, SchemaTransformation } from "effect"
import { geo } from "../src/geo.js"
import * as Haus from "../src/index.js"
import { money } from "../src/money.js"
import { compileText } from "./support.js"

// The schemas, typed as the content mapper declares them (see schemaDeclarations).
type Currency<C = {}> = Haus.Lookup<C, "@haus-fmt/money@1#Currency", string | Haus.Unknown>
type Decimal<C = {}> = Haus.Lookup<C, "prelude#Decimal", string>
type Money<C = {}> = Haus.Lookup<C, "@haus-fmt/money@1#Money", { readonly _tag: "Money"; readonly values: readonly [Decimal<C>, Currency<C>] }>
type LatLng<C = {}> = Haus.Lookup<C, "@haus-fmt/geo@1#LatLng", { readonly _tag: "LatLng"; readonly values: readonly [number, number] }>
type Order<C = {}> = Haus.Lookup<C, "app/order#Order", { readonly total: Money<C>; readonly to: LatLng<C>; readonly day: Haus.Lookup<C, "std/time#Date", string> }>
interface OrderF extends Haus.TypeLambda {
  readonly type: Order<this["C"]>
}
type OrderIds = "app/order#Order" | "@haus-fmt/money@1#Money" | "@haus-fmt/money@1#Currency" | "@haus-fmt/geo@1#LatLng" | "std/time#Date" | "prelude#Decimal"

const orderText = `import std/time (Date)
   import @haus-fmt/money (Money)
   import @haus-fmt/geo (LatLng)
   type Order = { total: Money, to: LatLng, day: Date }`
const order = compileText(orderText, { id: "app/order" }).schemas
const Order = order.Order as unknown as Haus.Named<Schema.Codec<Order>, "app/order#Order", OrderF, OrderIds>

// The packages' own schemas, compiled as their entry files (their ids are the packages').
const moneyModule = compileText(money.schema, { id: "@haus-fmt/money@1" }).schemas
const geoModule = compileText(geo.schema, { id: "@haus-fmt/geo@1" }).schemas
const MoneySchema = moneyModule.Money as unknown as Haus.Named<Schema.Codec<Money>, "@haus-fmt/money@1#Money">
const CurrencySchema = moneyModule.Currency as unknown as Haus.Named<Schema.Codec<Currency>, "@haus-fmt/money@1#Currency">
const LatLngSchema = geoModule.LatLng as unknown as Haus.Named<Schema.Codec<LatLng>, "@haus-fmt/geo@1#LatLng">

// ── codecs ──

/** 1990n → "19.90". */
const minorText = (minor: bigint) => {
  const digits = (minor < 0n ? -minor : minor).toString().padStart(3, "0")
  return `${minor < 0n ? "-" : ""}${digits.slice(0, -2)}.${digits.slice(-2)}`
}

/** Integer minor units, failing on more than 2 decimal places. */
const Cents = Schema.Struct({ minor: Schema.BigInt, currency: Schema.String })
const cents = Haus.codec(MoneySchema, (base) =>
  base.pipe(Schema.decodeTo(Cents, SchemaTransformation.transformEffect({
    decode: ({ values: [text, currency] }) => {
      const amount = BigDecimal.fromStringUnsafe(text)
      return BigDecimal.normalize(amount).scale > 2 || typeof currency !== "string"
        ? Effect.fail(new SchemaIssue.InvalidValue({ message: `${text} has more than 2 decimal places` }))
        : Effect.succeed({ minor: BigDecimal.scale(amount, 2).value, currency })
    },
    encode: ({ minor, currency }) => Effect.succeed({ _tag: "Money" as const, values: [minorText(minor), currency] as const }),
  }))))

/** Euros only: narrower than Currency's rule (three capital letters). */
const euros = Haus.codec(CurrencySchema, (base) =>
  base.pipe(Schema.check(Schema.makeFilter((c: string | Haus.Unknown) => c === "EUR" || "only euros"))))

/** GeoJSON order: [lng, lat]. */
const geojson = Haus.codec(LatLngSchema, (base) =>
  base.pipe(Schema.decodeTo(Schema.Tuple([Schema.Number, Schema.Number]), SchemaTransformation.transform({
    decode: ({ values: [lat, lng] }) => [lng, lat] as const,
    encode: ([lng, lat]) => ({ _tag: "LatLng" as const, values: [lat, lng] as const }),
  }))))

/** std/time types take codecs too. */
const jsDate = Haus.codec(Haus.Date, (base) =>
  base.pipe(Schema.decodeTo(Schema.instanceOf(globalThis.Date), SchemaTransformation.transform({
    decode: (s) => new globalThis.Date(`${s}T00:00:00Z`),
    encode: (d) => Haus.Date.make(d.toISOString().slice(0, 10)),
  }))))

const text = `{ total: Money(19.90, EUR), to: LatLng(38.7223, -9.1393), day: Date("2026-11-09") }`

describe("codecs", () => {
  it("without codecs: the generic types", () => {
    const v = Effect.runSync(Haus.decode(Order)(text))
    expectTypeOf(v.total).toEqualTypeOf<{ readonly _tag: "Money"; readonly values: readonly [string, string | Haus.Unknown] }>()
    expect(v.total.values).toEqual(["19.90", "EUR"])
    expect(v.to).toEqual({ _tag: "LatLng", values: [38.7223, -9.1393] })
    expect(v.day).toBe("2026-11-09")
  })

  it("with codecs: their types, in any order", () => {
    const v = Effect.runSync(Haus.decode(Order, geojson, cents, jsDate)(text))
    expectTypeOf(v.total).toEqualTypeOf<{ readonly minor: bigint; readonly currency: string }>()
    expectTypeOf(v.to).toEqualTypeOf<readonly [number, number]>()
    expectTypeOf(v.day).toEqualTypeOf<globalThis.Date>()
    expect(v.total).toEqual({ minor: 1990n, currency: "EUR" })
    expect(v.to).toEqual([-9.1393, 38.7223])
    expect(v.day.toISOString()).toBe("2026-11-09T00:00:00.000Z")
  })

  it("encodes back to the same text with the same codecs", () => {
    const v = Effect.runSync(Haus.decode(Order, cents, geojson)(text))
    expect(Effect.runSync(Haus.encode(Order, cents, geojson)(v, { style: "compact" }))).toBe(text)
  })

  it("codecs add rules; the schema's rules and the packages' stay", () => {
    // The rule of @haus-fmt/money's Currency is always checked (packages.md §6), whatever the codecs.
    expect(Effect.runSync(Effect.flip(Haus.decode(Order)(text.replace("EUR", "Eur"))))).toMatchObject({
      _tag: "HausRuleRejected", code: "rule-rejected", place: "$.total[1]", path: ["total", "values", 1], type: "@haus-fmt/money@1#Currency",
    })
    expect(Exit.isFailure(Effect.runSyncExit(Haus.decode(Order, cents)(text.replace("EUR", "Eur"))))).toBe(true)
    // A codec's own rejection of a value the rule accepts: codec-rejected, with the codec's type id, at its type's place.
    expect(Effect.runSync(Effect.flip(Haus.decode(Order, euros)(text.replace("EUR", "USD"))))).toMatchObject({
      _tag: "HausCodecRejected", code: "codec-rejected", place: "$.total[1]", type: "@haus-fmt/money@1#Currency",
    })
    expect(Exit.isSuccess(Effect.runSyncExit(Haus.decode(Order)(text.replace("EUR", "USD"))))).toBe(true)
    expect(Exit.isFailure(Effect.runSyncExit(Haus.decode(Order, cents)(text.replace("19.90", "19.999"))))).toBe(true)
    expect(Exit.isFailure(Effect.runSyncExit(Haus.decode(Order, cents)(text.replace("Money(19.90, EUR)", "Money(19.90)"))))).toBe(true)
    expect(Exit.isFailure(Effect.runSyncExit(Haus.decode(Order, jsDate)(text.replace("2026-11-09", "2026-02-30"))))).toBe(true)
  })

  it("groups: several codecs as one; members may target types the schema doesn't use", () => {
    const all = Haus.codecs(cents, geojson, Haus.codec(Haus.Time, (b) => b))
    const v = Effect.runSync(Haus.decode(Order, all)(text))
    expectTypeOf(v.total).toEqualTypeOf<{ readonly minor: bigint; readonly currency: string }>()
    expect(v.to).toEqual([-9.1393, 38.7223])
  })

  it("a single codec must target a type of the schema; two codecs for one type are an error", () => {
    const time = Haus.codec(Haus.Time, (b) => b)
    // @ts-expect-error the schema contains no std/time#Time
    void (() => Haus.decode(Order, time))
    expect(() => Haus.decode(Order, cents, cents)).toThrow("two codecs for @haus-fmt/money@1#Money")
    expect(() => Haus.decode(Order, cents, cents)).toThrow(Haus.HausConfigError)
    expect(() => Haus.codec(Schema.String, (base) => base)).toThrow(Haus.HausConfigError)
    expect(() => Haus.decode(Schema.String as Schema.Top, cents as never)).toThrow(Haus.HausConfigError)
  })

  it("a codec for a schema whose types are known at run time only needs no cast", () => {
    // As the README writes it: the target and the schema from `schemas`, of `Haus.compile`.
    const upper = Haus.codec(moneyModule.Currency!, (base) => base.pipe(Schema.check(Schema.makeFilter(() => true))))
    expect(Effect.runSync(Haus.decode(order.Order!, upper)(text))).toBeDefined()
    const typed = Haus.codec(moneyModule.Currency!, { decode: () => Result.succeed("x"), encode: () => Result.succeed("EUR") })
    expect(Effect.runSync(Haus.decode(order.Order!, typed)(text))).toMatchObject({ total: { values: ["19.90", "x"] } })
  })

  it("the lossy Effect types are codecs: Decimal as BigDecimal", () => {
    const v = Effect.runSync(Haus.decode(Order, Haus.decimalAsBigDecimal)(text))
    expectTypeOf(v.total).toEqualTypeOf<{ readonly _tag: "Money"; readonly values: readonly [BigDecimal.BigDecimal, string | Haus.Unknown] }>()
    expect(BigDecimal.equals(v.total.values[0], BigDecimal.fromStringUnsafe("19.9"))).toBe(true)
    expect(v.total.values[0].scale).toBe(2)
    expect(Effect.runSync(Haus.encode(Order, Haus.decimalAsBigDecimal)(v, { style: "compact" }))).toBe(text)
    // What it drops: -0 and exponent notation.
    const lossy = (amount: string) =>
      Effect.runSync(Effect.flatMap(Haus.decode(Order, Haus.decimalAsBigDecimal)(text.replace("19.90", amount)), Haus.encode(Order, Haus.decimalAsBigDecimal)))
    expect(lossy("-0")).toContain("Money(0, EUR)")
    expect(lossy("15e2")).toContain("Money(1.5e3, EUR)")
    expect(lossy("1.5e-3")).toContain("Money(0.0015, EUR)")
    expect(lossy("1e-40")).toContain("Money(1e-40, EUR)")
  })

  it("convert: codecs for values already decoded without them", () => {
    const plain = Effect.runSync(Haus.decode(Order)(text))
    const v = Effect.runSync(Haus.convert(Order, cents)(plain))
    expectTypeOf(v.total).toEqualTypeOf<{ readonly minor: bigint; readonly currency: string }>()
    expect(v.total).toEqual({ minor: 1990n, currency: "EUR" })
  })

  it("streams take codecs", () =>
    Effect.gen(function* () {
      const { Stream } = yield* Effect.promise(() => import("effect"))
      const items = yield* Stream.runCollect(Haus.decodeStream(Order, cents)(Stream.make(`${text},\n${text},\n`)))
      expect([...items].map((o) => o.total.minor)).toEqual([1990n, 1990n])
    }).pipe(Effect.runPromise))

  it("every type of the prelude takes a codec, in a package's types too (spec §13.4)", () => {
    expect(Haus.idOf(Haus.prelude("Int"))).toBe("prelude#Int")
    expect(Haus.prelude("Decimal")).toBe(Haus.Decimal)
    const small = Haus.codec(Haus.prelude("Int"), (base) => base.pipe(Schema.check(Schema.makeFilter((n) => (n as bigint) <= 10n || "at most 10"))))
    type Counts = { readonly n: bigint; readonly all: ReadonlyArray<bigint> }
    const counts = compileText(`type Counts = { n: Int, all: Array Int }`, { id: "app/counts" }).schemas.Counts as unknown as Haus.Named<
      Schema.Codec<Counts>,
      "app/counts#Counts",
      never,
      "app/counts#Counts" | "prelude#Int"
    >
    expect(Exit.isSuccess(Effect.runSyncExit(Haus.decode(counts, small)(`{ n: 1, all: [2, 3] }`)))).toBe(true)
    const rejected = Effect.runSync(Effect.flip(Haus.decode(counts, small)(`{ n: 1, all: [2, 30] }`)))
    expect(rejected).toMatchObject({ path: ["all", 1] })
    // Decimal inside the package's Money: a string of digits, here at most 2 decimals.
    const twoDecimals = Haus.codec(Haus.prelude("Decimal"), (base) => base.pipe(Schema.check(Schema.makeFilter((d) => !/\.\d{3,}$/.test(String(d)) || "at most 2 decimals"))))
    expect(Exit.isFailure(Effect.runSyncExit(Haus.decode(Order, twoDecimals)(text.replace("19.90", "19.999"))))).toBe(true)
  })

  it("a codec rejecting while encoding is cannot-encode at its type's place, with or without CODEC_REJECTED (spec §13.4)", () => {
    const plain = Effect.runSync(Haus.decode(Order)(text))
    const bad = { ...plain, total: { _tag: "Money" as const, values: ["1", "USD"] as const } }
    const error = Effect.runSync(Effect.flip(Haus.encode(Order, euros)(bad)))
    // At the currency (encoding names the place in the host value: the payload's `values`).
    expect(error).toMatchObject({ code: "cannot-encode", path: ["total", "values", 1] })
  })

  it("ids: named types know theirs", () => {
    expect(Haus.idOf(MoneySchema)).toBe("@haus-fmt/money@1#Money")
    expect(Haus.idOf(Haus.Date)).toBe("std/time#Date")
    expect(Haus.idOf(Order)).toBe("app/order#Order")
    expect(() => Haus.codec(Schema.String, (b) => b)).toThrow("named type")
  })
})

describe("a codec as a typed pair: its error, typed, in the error channel (D15)", () => {
  class UnsupportedCurrency extends Data.TaggedError("UnsupportedCurrency")<{ readonly currency: string }> {}
  const SHOP = new Set(["EUR", "USD"])
  const shopCurrency = Haus.codec(CurrencySchema, {
    decode: (c) => (typeof c === "string" && SHOP.has(c) ? Result.succeed(c as "EUR" | "USD") : Result.fail(new UnsupportedCurrency({ currency: typeof c === "string" ? c : c.tag }))),
    encode: Result.succeed,
  })
  const secret = compileText(`import @haus-fmt/money (Currency)\ntype Root = { c: Secret Currency }`).schemas.Root as unknown as Haus.Named<Schema.Codec<{ readonly c: unknown }>, "app#Root", never, "app#Root" | "@haus-fmt/money@1#Currency">

  it("decodes to the host type; the error channel has the codec's error next to the rule's", () => {
    const decode = Haus.decode(Order, shopCurrency)
    expectTypeOf(decode).returns.toEqualTypeOf<Effect.Effect<Order<{ readonly "@haus-fmt/money@1#Currency": "EUR" | "USD" }>, Haus.HausParseError | Haus.DecodeError<[typeof shopCurrency]>>>()
    expectTypeOf<Haus.DecodeError<[typeof shopCurrency]>>().toEqualTypeOf<Haus.HausSchemaError | Haus.HausLimitsError | Haus.HausRuleRejected | Haus.HausCodecRejected<UnsupportedCurrency>>()
    expect(Effect.runSync(decode(text)).total.values[1]).toBe("EUR")
  })

  it("a codec's rejection: HausCodecRejected with the type's id and the application's error as its cause; catchTags tells it from a rule's", () => {
    const e = Effect.runSync(Effect.flip(Haus.decode(Order, shopCurrency)(text.replace("EUR", "CHF"))))
    if (!(e instanceof Haus.HausCodecRejected)) throw new Error(`expected a HausCodecRejected, got ${String(e)}`)
    expectTypeOf(e.cause).toEqualTypeOf<UnsupportedCurrency>()
    expect(e).toMatchObject({ _tag: "HausCodecRejected", code: "codec-rejected", type: "@haus-fmt/money@1#Currency", place: "$.total[1]" })
    expect(e.cause).toBeInstanceOf(UnsupportedCurrency)
    expect(e.cause.currency).toBe("CHF")
    expect([e.line, e.column]).toEqual([1, text.indexOf("EUR") + 1])
    // The JSON form has the type and no cause (spec §17).
    expect(Haus.errorJson(e)).toEqual({ code: "codec-rejected", message: e.message, line: e.line, column: e.column, path: "$.total[1]", type: "@haus-fmt/money@1#Currency", hint: e.hint, docs: e.docs })
    const told = (input: string) =>
      Effect.runSync(Haus.decode(Order, shopCurrency)(input).pipe(
        Effect.as("ok"),
        Effect.catchTags({
          HausRuleRejected: (r) => Effect.succeed(`rule of ${r.type}`),
          HausCodecRejected: (c) => Effect.succeed(`codec: ${c.cause.currency}`),
          HausSchemaError: (s) => Effect.succeed(`schema ${s.code}`),
          HausParseError: (p) => Effect.succeed(`parse ${p.code}`),
          HausLimitsError: (l) => Effect.succeed(`limits ${l.code}`),
        }),
      ))
    expect(told(text.replace("EUR", "CHF"))).toBe("codec: CHF")
    expect(told(text.replace("EUR", "Chf"))).toBe("rule of @haus-fmt/money@1#Currency")
    expect(told(text.replace("EUR", "1"))).toBe("schema type-mismatch")
  })

  it("inside a Secret either is invalid-secret, with nothing of the value; encoding, cannot-encode", () => {
    for (const value of ["CHF", "Chf"]) {
      const e = Effect.runSync(Effect.flip(Haus.decode(secret, shopCurrency)(`{ c: ${value} }`)))
      expect(e).toMatchObject({ _tag: "HausSchemaError", code: "invalid-secret", place: "$.c" })
      expect(e.message).not.toContain(value)
      expect(e).not.toHaveProperty("rule")
    }
    const strict = Haus.codec(CurrencySchema, {
      decode: Result.succeed,
      encode: (c) => (typeof c === "string" && SHOP.has(c) ? Result.succeed(c) : Result.fail(new UnsupportedCurrency({ currency: String(c) }))),
    })
    const v = Effect.runSync(Haus.decode(Order, strict)(text))
    expect(Effect.runSync(Effect.flip(Haus.encode(Order, strict)({ ...v, total: { ...v.total, values: ["1", "CHF"] } })))).toMatchObject({ _tag: "HausSchemaError", code: "cannot-encode" })
  })

  it("today's form, built from the base schema, keeps an untyped cause", () => {
    const e = Effect.runSync(Effect.flip(Haus.decode(Order, euros)(text.replace("EUR", "USD"))))
    expectTypeOf<Extract<typeof e, { readonly _tag: "HausCodecRejected" }>>().toEqualTypeOf<Haus.HausCodecRejected<unknown>>()
    expect(e).toMatchObject({ _tag: "HausCodecRejected", type: "@haus-fmt/money@1#Currency" })
  })
})
