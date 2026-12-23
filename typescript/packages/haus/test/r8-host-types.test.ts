/**
 * R8: distinct zero-cost branded string default host types for `Decimal`,
 * all 8 `std/time` types, and `std/uuid#Uuid`; strict `make()` constructors
 * (no normalizing); and opt-in lossless Temporal codecs.
 */
import { describe, expect, expectTypeOf, it } from "vitest"
import {
  Codec, Date as HausDate, DateTime, dateAsPlainDate, Decimal, Duration, HausCodecRejectedError, HausConfigError, Instant, pipe, Result, Schema, Sources,
  Time, TimeZone, Type, Uuid, YearMonth, yearMonthAsPlainYearMonth, ZonedDateTime,
  type Const, type HausError, type Host, type PlainDate, type PlainYearMonth, type TypeLambda,
} from "../src/haus.js"
import { parseSchemaFile, schemaDeclarations } from "../src/index.js"

const ok = <A>(r: Result<A, HausError<unknown>>): A => {
  if (r._tag === "Failure") throw new Error(`expected a success: ${r.failure.message}`)
  return r.success
}
const fail = <A, E>(r: Result<A, E>): E => {
  if (r._tag === "Success") throw new Error("expected a failure")
  return r.failure
}

describe("R8: branded string default host types", () => {
  it("are distinct at compile time and plain strings at runtime", () => {
    const dec = ok(Decimal.make("19.90"))
    const date = ok(HausDate.make("2026-11-07"))
    const time = ok(Time.make("14:30:00.250"))
    const dt = ok(DateTime.make("2026-11-07T14:30:00"))
    const inst = ok(Instant.make("2026-11-07T10:00:00.250+01:00"))
    const zdt = ok(ZonedDateTime.make("2027-03-29T10:00:00+01:00[Europe/Lisbon]"))
    const dur = ok(Duration.make("PT1H30M"))
    const ym = ok(YearMonth.make("2026-11"))
    const tz = ok(TimeZone.make("Europe/Lisbon"))
    const uuid = ok(Uuid.make("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57"))

    // Runtime: zero-cost plain strings.
    for (const v of [dec, date, time, dt, inst, zdt, dur, ym, tz, uuid]) {
      expect(typeof v).toBe("string")
    }
    // Assignable to string.
    const asStrings: readonly string[] = [dec, date, time, dt, inst, zdt, dur, ym, tz, uuid]
    expect(asStrings).toHaveLength(10)

    // Plain string is not assignable to any branded type, and brands are mutually distinct.
    // @ts-expect-error plain string is not Decimal
    const _d1: Decimal = "19.90"
    // @ts-expect-error plain string is not Date
    const _d2: HausDate = "2026-11-07"
    // @ts-expect-error plain string is not Instant
    const _d3: Instant = "2026-11-07T10:00:00Z"
    // @ts-expect-error plain string is not Uuid
    const _d4: Uuid = "0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57"
    // @ts-expect-error Decimal is not Date
    const _c1: HausDate = dec
    // @ts-expect-error Date is not Instant
    const _c2: Instant = date
    // @ts-expect-error Uuid is not Decimal
    const _c3: Decimal = uuid
    expect([_d1, _d2, _d3, _d4, _c1, _c2, _c3]).toBeDefined()
  })

  it("Decimal.make accepts exact normalized haus spellings only (no normalizing)", () => {
    for (const valid of ["0", "-0", "19.90", "19.9", "1e5", "1e0", "1e-5", "-123.456e-78", "15e2", "0.0000001"]) {
      expect(ok(Decimal.make(valid))).toBe(valid)
      expect(Decimal.is(valid)).toBe(true)
    }
    for (const bad of ["1E+05", "1E5", "1e+5", "1e05", "1e-0", "1_000", "0xFF", "0b10", "01", ".5", "1.", "", " 1", "1 ", "NaN", "Infinity", "+1"]) {
      expect(fail(Decimal.make(bad)).code).toBe("invalid-number")
      expect(Decimal.is(bad)).toBe(false)
    }
    expect(fail(Decimal.make(123 as unknown as string)).code).toBe("cannot-encode")
    expect(Decimal.is(123)).toBe(false)
  })

  it("std/time companions validate against exact std/time rules", () => {
    expect(ok(HausDate.make("0000-02-29"))).toBe("0000-02-29")
    expect(fail(HausDate.make("2026-02-29")).code).toBe("invalid-time")
    expect(fail(HausDate.make("2026-13-01")).code).toBe("invalid-time")
    expect(HausDate.is("2026-11-07")).toBe(true)
    expect(HausDate.is("20261107")).toBe(false)

    expect(ok(Time.make("23:59:59.999999999"))).toBe("23:59:59.999999999")
    expect(fail(Time.make("24:00:00")).code).toBe("invalid-time")
    expect(fail(Time.make("23:59:60")).code).toBe("invalid-time")
    expect(fail(Time.make("14:30")).code).toBe("invalid-time")

    expect(ok(DateTime.make("2026-11-09T14:30:00"))).toBe("2026-11-09T14:30:00")
    expect(fail(DateTime.make("2026-11-09T14:30:00Z")).code).toBe("invalid-time")

    expect(ok(Instant.make("2026-11-09T13:30:00+00:00"))).toBe("2026-11-09T13:30:00+00:00")
    expect(fail(Instant.make("2026-11-09T14:30:00-00:00")).code).toBe("invalid-time")

    expect(ok(ZonedDateTime.make("2026-11-09T14:30:00Z[Foo/Bar]"))).toBe("2026-11-09T14:30:00Z[Foo/Bar]")
    expect(fail(ZonedDateTime.make("2024-01-01T00:00:00Z[Z]")).code).toBe("invalid-time")

    expect(ok(Duration.make("PT0.000S"))).toBe("PT0.000S")
    expect(fail(Duration.make("-PT0S")).code).toBe("invalid-time")
    expect(fail(Duration.make("P01D")).code).toBe("invalid-time")

    expect(ok(YearMonth.make("0000-01"))).toBe("0000-01")
    expect(fail(YearMonth.make("2026-13")).code).toBe("invalid-time")

    expect(ok(TimeZone.make("Foo/Bar"))).toBe("Foo/Bar")
    expect(ok(TimeZone.make("+01:00"))).toBe("+01:00")
    expect(fail(TimeZone.make("Z")).code).toBe("invalid-time")
    expect(fail(TimeZone.make("-00:00")).code).toBe("invalid-time")
  })

  it("Uuid.make accepts exact RFC 9562 lowercase UUIDs only", () => {
    for (const valid of [
      "0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57",
      "00000000-0000-0000-0000-000000000000",
      "ffffffff-ffff-ffff-ffff-ffffffffffff",
    ]) {
      expect(ok(Uuid.make(valid))).toBe(valid)
      expect(Uuid.is(valid)).toBe(true)
    }
    for (const bad of [
      "0190C7A8-5B6E-7D3F-9A41-6C2E8F1B0D57",
      "{0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57}",
      "0190c7a85b6e7d3f9a416c2e8f1b0d57",
      "",
    ]) {
      expect(fail(Uuid.make(bad)).code).toBe("rule-rejected")
      expect(Uuid.is(bad)).toBe(false)
    }
    expect(fail(Uuid.make(null as unknown as string)).code).toBe("cannot-encode")
  })

  it("std/uuid#Uuid decodes and encodes as a branded string by default, and accepts custom codecs", () => {
    const src = ok(Sources.make("user.schema.haus", {
      "user.schema.haus": `import std/uuid (Uuid)\ntype User = { id: Uuid }`,
    }))
    const schema = ok(Schema.compile(src))
    type User<H = {}> = { readonly id: Host<H, "std/uuid#Uuid", Uuid> }
    interface User$ extends TypeLambda { readonly type: Host<this["hosts"], "./user#User", User<this["hosts"]>> }
    const User = Type.make<User$, "./user#User">("./user#User")

    const text = `{ id: Uuid("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57") }`
    const user = ok(Schema.decode(schema, User)(text))
    expectTypeOf(user.id).toEqualTypeOf<Uuid>()
    expect(user.id).toBe("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57")
    expect(ok(Schema.stringify(schema, User)(user, { style: "compact" }))).toBe(text)

    // Rule still runs on decode and encode.
    expect(fail(Schema.decode(schema, User)(text.replace("0190c7a8", "0190C7A8")))).toMatchObject({ code: "rule-rejected", type: "std/uuid#Uuid", path: ["id"] })
    expect(fail(Schema.encode(schema, User)({ id: "0190C7A8-5B6E-7D3F-9A41-6C2E8F1B0D57" as Uuid }))).toMatchObject({ code: "cannot-encode", path: ["id"] })

    // Custom codec on Uuid receives the branded Uuid string.
    const upper = Codec.make(Uuid, {
      decode: (u) => Result.succeed(u.toUpperCase()),
      encode: (s) => Uuid.make(s.toLowerCase()),
    })
    const withUpper = ok(Schema.withCodec(schema, upper))
    const decoded = ok(Schema.decode(withUpper, User)(text))
    expectTypeOf(decoded.id).toEqualTypeOf<string>()
    expect(decoded.id).toBe("0190C7A8-5B6E-7D3F-9A41-6C2E8F1B0D57")
    expect(ok(Schema.stringify(withUpper, User)(decoded, { style: "compact" }))).toBe(text)
  })

  it("schemaDeclarations emits branded host types for Decimal, std/time, and Uuid", () => {
    const decl = schemaDeclarations(parseSchemaFile(`
      import std/time (Date, Time, DateTime, Instant, ZonedDateTime, Duration, YearMonth, TimeZone)
      import std/uuid (Uuid)
      type All = {
        dec: Decimal,
        d: Date, t: Time, dt: DateTime, i: Instant, z: ZonedDateTime, dur: Duration, ym: YearMonth, tz: TimeZone,
        u: Uuid,
      }
    `))
    expect(decl).toContain(`h$.Host<H$, "prelude#Decimal", h$.Decimal>`)
    for (const k of ["Date", "Time", "DateTime", "Instant", "ZonedDateTime", "Duration", "YearMonth", "TimeZone"]) {
      expect(decl).toContain(`h$.Host<H$, "std/time#${k}", h$.${k}>`)
    }
    expect(decl).toContain(`type Uuid<H$ = {}> = h$.Uuid;`)
  })
})

describe("R8: opt-in lossless Temporal codecs", () => {
  const src = ok(Sources.make("cal.schema.haus", {
    "cal.schema.haus": `import std/time (Date, YearMonth)\ntype Cal = { d: Date, ym: YearMonth }`,
  }))
  const baseSchema = ok(Schema.compile(src))
  type Cal<H = {}> = {
    readonly d: Host<H, "std/time#Date", HausDate>
    readonly ym: Host<H, "std/time#YearMonth", YearMonth>
  }
  interface Cal$ extends TypeLambda { readonly type: Host<this["hosts"], "./cal#Cal", Cal<this["hosts"]>> }
  const Cal = Type.make<Cal$, "./cal#Cal">("./cal#Cal")
  const hasTemporal = typeof (globalThis as { Temporal?: unknown }).Temporal === "object"

  it.skipIf(!hasTemporal)("round-trips Temporal.PlainDate and Temporal.PlainYearMonth losslessly, including year 0000", () => {
    const schema = ok(pipe(
      Schema.withCodec(baseSchema, dateAsPlainDate),
      Result.flatMap(Schema.withCodec(yearMonthAsPlainYearMonth)),
    ))
    for (const [d, ym] of [["2026-11-07", "2026-11"], ["0000-02-29", "0000-01"], ["9999-12-31", "9999-12"]] as const) {
      const text = `{ d: Date("${d}"), ym: YearMonth("${ym}") }`
      const v = ok(Schema.decode(schema, Cal)(text))
      expectTypeOf(v.d).toEqualTypeOf<PlainDate>()
      expectTypeOf(v.ym).toEqualTypeOf<PlainYearMonth>()
      expect(v.d.toString()).toBe(d)
      expect(v.ym.toString()).toBe(ym)
      expect(ok(Schema.stringify(schema, Cal)(v, { style: "compact" }))).toBe(text)
    }

    // Rejects years outside 0000-9999 and non-ISO calendars on encode.
    const T = (globalThis as unknown as { Temporal: { PlainDate: { from(s: string): PlainDate }; PlainYearMonth: { from(s: string): PlainYearMonth } } }).Temporal
    const goodYm = T.PlainYearMonth.from("2026-11")
    const goodD = T.PlainDate.from("2026-11-07")
    expect(fail(Schema.encode(schema, Cal)({ d: T.PlainDate.from("+010000-01-01"), ym: goodYm })).code).toBe("cannot-encode")
    expect(fail(Schema.encode(schema, Cal)({ d: T.PlainDate.from("-000001-01-01"), ym: goodYm })).code).toBe("cannot-encode")
    expect(fail(Schema.encode(schema, Cal)({ d: T.PlainDate.from("2026-11-07[u-ca=hebrew]"), ym: goodYm })).code).toBe("cannot-encode")
    expect(fail(Schema.encode(schema, Cal)({ d: goodD, ym: T.PlainYearMonth.from("+010000-01") })).code).toBe("cannot-encode")
    expect(fail(Schema.encode(schema, Cal)({ d: goodD, ym: T.PlainYearMonth.from("2026-11-01[u-ca=hebrew]") })).code).toBe("cannot-encode")
  })

  it("fails cleanly with codec-rejected / HausConfigError when globalThis.Temporal is absent", () => {
    const schema = ok(pipe(
      Schema.withCodec(baseSchema, dateAsPlainDate),
      Result.flatMap(Schema.withCodec(yearMonthAsPlainYearMonth)),
    ))
    const saved = Object.getOwnPropertyDescriptor(globalThis, "Temporal")
    Object.defineProperty(globalThis, "Temporal", { value: undefined, configurable: true, writable: true })
    try {
      const err = fail(Schema.decode(schema, Cal)(`{ d: Date("2026-11-07"), ym: YearMonth("2026-11") }`))
      expect(err).toBeInstanceOf(HausCodecRejectedError)
      expect(err.code).toBe("codec-rejected")
      if (err instanceof HausCodecRejectedError) expect(err.cause).toBeInstanceOf(HausConfigError)
    } finally {
      if (saved !== undefined) Object.defineProperty(globalThis, "Temporal", saved)
      else delete (globalThis as { Temporal?: unknown }).Temporal
    }
  })
})
