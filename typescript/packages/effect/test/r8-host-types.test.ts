/**
 * R8: distinct zero-cost `Schema.brand` default host types for `Decimal`,
 * all 8 `std/time` types, and `std/uuid#Uuid`; strict `.make()` constructors;
 * opt-in lossless Temporal codecs; and opt-in lossy codecs preserved.
 */
import { describe, expect, expectTypeOf, it } from "@effect/vitest"
import { Effect, Schema } from "effect"
import * as Haus from "../src/index.js"
import { Uuid } from "../src/uuid.js"
import { compileText, failureOf } from "./support.js"

describe("R8: Effect branded default host types", () => {
  it("brands Decimal, std/time, and Uuid distinctly while keeping plain strings at runtime", () => {
    const dec = Haus.Decimal.make("19.90")
    const date = Haus.Date.make("2026-11-07")
    const time = Haus.Time.make("14:30:00.250")
    const dt = Haus.DateTime.make("2026-11-07T14:30:00")
    const inst = Haus.Instant.make("2026-11-07T10:00:00.250+01:00")
    const zdt = Haus.ZonedDateTime.make("2027-03-29T10:00:00+01:00[Europe/Lisbon]")
    const dur = Haus.Duration.make("PT1H30M")
    const ym = Haus.YearMonth.make("2026-11")
    const tz = Haus.TimeZone.make("Europe/Lisbon")
    const uuid = Uuid.make("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57")

    for (const v of [dec, date, time, dt, inst, zdt, dur, ym, tz, uuid]) {
      expect(typeof v).toBe("string")
    }
    const asStrings: readonly string[] = [dec, date, time, dt, inst, zdt, dur, ym, tz, uuid]
    expect(asStrings).toHaveLength(10)

    // @ts-expect-error plain string is not Haus.Decimal
    const _d1: Haus.Decimal = "19.90"
    // @ts-expect-error plain string is not Haus.Date
    const _d2: Haus.Date = "2026-11-07"
    // @ts-expect-error plain string is not Haus.Uuid
    const _d3: Haus.Uuid = "0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57"
    // @ts-expect-error Haus.Decimal is not Haus.Date
    const _c1: Haus.Date = dec
    // @ts-expect-error Haus.Uuid is not Haus.Instant
    const _c2: Haus.Instant = uuid
    expect([_d1, _d2, _d3, _c1, _c2]).toBeDefined()
  })

  it("strict make() constructors reject non-normalized decimals, invalid times, and non-lowercase UUIDs", () => {
    expect(Haus.Decimal.make("-0")).toBe("-0")
    expect(Haus.Decimal.make("1e5")).toBe("1e5")
    expect(() => Haus.Decimal.make("1E+05")).toThrow()
    expect(() => Haus.Decimal.make("1_000")).toThrow()
    expect(() => Haus.Decimal.make("0xFF")).toThrow()
    expect(() => Haus.Decimal.make("01")).toThrow()

    expect(Haus.Date.make("0000-02-29")).toBe("0000-02-29")
    expect(() => Haus.Date.make("2026-02-29")).toThrow()
    expect(() => Haus.Time.make("24:00:00")).toThrow()
    expect(() => Haus.Instant.make("2026-11-09T14:30:00-00:00")).toThrow()
    expect(() => Haus.TimeZone.make("Z")).toThrow()
    expect(() => Haus.Duration.make("-PT0S")).toThrow()

    expect(Haus.Uuid.make("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57")).toBe("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57")
    expect(() => Haus.Uuid.make("0190C7A8-5B6E-7D3F-9A41-6C2E8F1B0D57")).toThrow()
    expect(() => Haus.Uuid.make("not-a-uuid")).toThrow()
  })

  it.effect("Haus.Uuid decodes and encodes as a branded string standalone and in schema files", () =>
    Effect.gen(function* () {
      const S = Schema.Struct({ id: Haus.Uuid })
      const text = `{ id: Uuid("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57") }`
      const v = yield* Haus.decode(S)(text)
      expectTypeOf(v.id).toEqualTypeOf<Haus.Uuid>()
      expect(v.id).toBe("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57")
      expect(yield* Haus.encode(S, { style: "compact" })(v)).toBe(text)
      expect(failureOf(Haus.decode(S)(text.replace("0190c7a8", "0190C7A8")))).toMatchObject({ _tag: "HausRuleRejected", code: "rule-rejected", type: "std/uuid#Uuid", place: "$.id" })

      const { schemas } = compileText(`import std/uuid (Uuid)\ntype User = { id: Uuid }`)
      const User = schemas.User!
      const fromFile = yield* Haus.decode(User)(text)
      expect(fromFile).toEqual({ id: "0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57" })
      expect(yield* Haus.encode(User, { style: "compact" })(fromFile)).toBe(text)
      expect(failureOf(Haus.decode(User)(text.replace("0190c7a8", "0190C7A8")))).toMatchObject({ _tag: "HausRuleRejected", code: "rule-rejected", type: "std/uuid#Uuid", place: "$.id" })
      expect(failureOf(Haus.encode(User)({ id: "0190C7A8-5B6E-7D3F-9A41-6C2E8F1B0D57" }))).toMatchObject({ code: "cannot-encode" })
    }))

  it("schemaDeclarations emits branded Haus$ types for Decimal, std/time, and Uuid", () => {
    const { file } = compileText(`
      import std/time (Date, Time, DateTime, Instant, ZonedDateTime, Duration, YearMonth, TimeZone)
      import std/uuid (Uuid)
      type All = { dec: Decimal, d: Date, t: Time, dt: DateTime, i: Instant, z: ZonedDateTime, dur: Duration, ym: YearMonth, tz: TimeZone, u: Uuid }
    `)
    const d = Haus.schemaDeclarations(file)
    expect(d).toContain(`Haus$.Lookup<C$, "prelude#Decimal", Haus$.Decimal>`)
    for (const k of ["Date", "Time", "DateTime", "Instant", "ZonedDateTime", "Duration", "YearMonth", "TimeZone"]) {
      expect(d).toContain(`Haus$.Lookup<C$, "std/time#${k}", Haus$.${k}>`)
    }
    expect(d).toContain(`type Uuid<C$ = {}> = Haus$.Lookup<C$, "std/uuid#Uuid", Haus$.Uuid>;`)
  })
})

describe("R8: Effect opt-in lossless Temporal codecs", () => {
  const hasTemporal = typeof (globalThis as { Temporal?: unknown }).Temporal === "object"

  it.skipIf(!hasTemporal)("DateAsPlainDate / YearMonthAsPlainYearMonth and schema-file codecs round-trip losslessly", () =>
    Effect.gen(function* () {
      const S = Schema.Struct({ d: Haus.DateAsPlainDate, ym: Haus.YearMonthAsPlainYearMonth })
      for (const [d, ym] of [["2026-11-07", "2026-11"], ["0000-02-29", "0000-01"]] as const) {
        const text = `{ d: Date("${d}"), ym: YearMonth("${ym}") }`
        const v = yield* Haus.decode(S)(text)
        expectTypeOf(v.d).toEqualTypeOf<Haus.PlainDate>()
        expectTypeOf(v.ym).toEqualTypeOf<Haus.PlainYearMonth>()
        expect(v.d.toString()).toBe(d)
        expect(v.ym.toString()).toBe(ym)
        expect(yield* Haus.encode(S, { style: "compact" })(v)).toBe(text)
      }

      const { schemas } = compileText(`import std/time (Date, YearMonth)\ntype Cal = { d: Date, ym: YearMonth }`)
      const Cal = schemas.Cal as Haus.Named<Schema.Codec<unknown>, "./cal#Cal", never, "std/time#Date" | "std/time#YearMonth">
      const text = `{ d: Date("0000-02-29"), ym: YearMonth("0000-01") }`
      const v = (yield* Haus.decode(Cal, Haus.dateAsPlainDate, Haus.yearMonthAsPlainYearMonth)(text)) as { readonly d: Haus.PlainDate; readonly ym: Haus.PlainYearMonth }
      expect(v.d.toString()).toBe("0000-02-29")
      expect(v.ym.toString()).toBe("0000-01")
      expect(yield* Haus.encode(Cal, Haus.dateAsPlainDate, Haus.yearMonthAsPlainYearMonth)(v, { style: "compact" })).toBe(text)

      // Out-of-range years and non-ISO calendars fail on encode.
      const T = (globalThis as unknown as { Temporal: { PlainDate: { from(s: string): Haus.PlainDate }; PlainYearMonth: { from(s: string): Haus.PlainYearMonth } } }).Temporal
      expect(failureOf(Haus.encode(S)({ d: T.PlainDate.from("+010000-01-01"), ym: T.PlainYearMonth.from("2026-11") })).code).toBe("cannot-encode")
      expect(failureOf(Haus.encode(S)({ d: T.PlainDate.from("2026-11-07[u-ca=hebrew]"), ym: T.PlainYearMonth.from("2026-11") })).code).toBe("cannot-encode")
    }).pipe(Effect.runSync))

  it("fails cleanly with codec-rejected when globalThis.Temporal is absent", () => {
    const S = Schema.Struct({ d: Haus.DateAsPlainDate })
    const saved = Object.getOwnPropertyDescriptor(globalThis, "Temporal")
    Object.defineProperty(globalThis, "Temporal", { value: undefined, configurable: true, writable: true })
    try {
      const err = failureOf(Haus.decode(S)(`{ d: Date("2026-11-07") }`))
      expect(err).toMatchObject({ _tag: "HausSchemaError", code: "codec-rejected" })
      const { schemas } = compileText(`import std/time (Date)\ntype Cal = { d: Date }`)
      const Cal = schemas.Cal as Haus.Named<Schema.Codec<unknown>, "./cal#Cal", never, "std/time#Date">
      const codecErr = failureOf(Haus.decode(Cal, Haus.dateAsPlainDate)(`{ d: Date("2026-11-07") }`))
      expect(codecErr).toMatchObject({ _tag: "HausCodecRejected", code: "codec-rejected" })
    } finally {
      if (saved !== undefined) Object.defineProperty(globalThis, "Temporal", saved)
      else delete (globalThis as { Temporal?: unknown }).Temporal
    }
  })
})
