/**
 * Opt-in lossless codecs for `Temporal.PlainDate` and `Temporal.PlainYearMonth`
 * (spec §13.4): `std/time#Date` and `std/time#YearMonth` each have one
 * spelling per value and match the ISO 8601 proleptic Gregorian calendar
 * (years 0000–9999), so round-tripping through `Temporal` loses nothing.
 *
 * `globalThis.Temporal` is probed lazily at runtime so this module loads
 * cleanly in runtimes without `Temporal` (failing with a `HausConfigError`
 * only if a codec is actually invoked there). At the type level, `PlainDate`
 * and `PlainYearMonth` resolve to the global `Temporal.PlainDate` /
 * `Temporal.PlainYearMonth` when present in the project's TypeScript lib, and
 * fall back to structural interfaces otherwise.
 */
import { Codec } from "./compile.js"
import { HausConfigError } from "./errors.js"
import { Date as HausDate, YearMonth as HausYearMonth } from "./host.js"
import { Result } from "./result.js"
import { StdTime } from "./types.js"

/** Structural view of `Temporal.PlainDate` for TypeScript configs without `lib.esnext.temporal`. */
export interface TemporalPlainDate {
  readonly calendarId: string
  readonly year: number
  readonly month: number
  readonly day: number
  toString(): string
  equals(other: TemporalPlainDate | string): boolean
}

/** Structural view of `Temporal.PlainYearMonth` for TypeScript configs without `lib.esnext.temporal`. */
export interface TemporalPlainYearMonth {
  readonly calendarId: string
  readonly year: number
  readonly month: number
  toString(): string
  equals(other: TemporalPlainYearMonth | string): boolean
}

/** `Temporal.PlainDate` when available in the project's TS lib, else `TemporalPlainDate`. */
export type PlainDate = typeof globalThis extends { readonly Temporal: { readonly PlainDate: { readonly prototype: infer P } } } ? P : TemporalPlainDate

/** `Temporal.PlainYearMonth` when available in the project's TS lib, else `TemporalPlainYearMonth`. */
export type PlainYearMonth = typeof globalThis extends { readonly Temporal: { readonly PlainYearMonth: { readonly prototype: infer P } } } ? P : TemporalPlainYearMonth

interface TemporalGlobal {
  readonly PlainDate?: { from(item: string): PlainDate; readonly prototype: unknown }
  readonly PlainYearMonth?: { from(item: string): PlainYearMonth; readonly prototype: unknown }
}

/** @internal Lazily read `globalThis.Temporal`, or undefined if the runtime doesn't have it. */
export const globalTemporal = (): TemporalGlobal | undefined =>
  (globalThis as { readonly Temporal?: TemporalGlobal }).Temporal

/** @internal Validate and format a `Temporal.PlainDate` as a haus `Date` (`0000-01-01` .. `9999-12-31`, ISO calendar). */
export const plainDateToHaus = (d: PlainDate): Result<HausDate, Error> => {
  const T = globalTemporal()?.PlainDate
  if (T === undefined) return Result.fail(new HausConfigError("Temporal.PlainDate is not available in this JavaScript runtime"))
  if (typeof d !== "object" || d === null || !(d instanceof (T as unknown as new (...args: never[]) => object))) {
    return Result.fail(new Error("expected a Temporal.PlainDate"))
  }
  const pd = d as unknown as TemporalPlainDate
  if (pd.calendarId !== "iso8601") return Result.fail(new Error(`std/time Date requires the iso8601 calendar, got "${pd.calendarId}"`))
  const text = pd.toString()
  const checked = HausDate.make(text)
  return checked._tag === "Success" ? checked : Result.fail(new Error(`Temporal.PlainDate "${text}" is outside std/time Date (years 0000-9999)`))
}

/** @internal Validate and format a `Temporal.PlainYearMonth` as a haus `YearMonth` (`0000-01` .. `9999-12`, ISO calendar). */
export const plainYearMonthToHaus = (ym: PlainYearMonth): Result<HausYearMonth, Error> => {
  const T = globalTemporal()?.PlainYearMonth
  if (T === undefined) return Result.fail(new HausConfigError("Temporal.PlainYearMonth is not available in this JavaScript runtime"))
  if (typeof ym !== "object" || ym === null || !(ym instanceof (T as unknown as new (...args: never[]) => object))) {
    return Result.fail(new Error("expected a Temporal.PlainYearMonth"))
  }
  const pym = ym as unknown as TemporalPlainYearMonth
  if (pym.calendarId !== "iso8601") return Result.fail(new Error(`std/time YearMonth requires the iso8601 calendar, got "${pym.calendarId}"`))
  const text = pym.toString()
  const checked = HausYearMonth.make(text)
  return checked._tag === "Success" ? checked : Result.fail(new Error(`Temporal.PlainYearMonth "${text}" is outside std/time YearMonth (years 0000-9999)`))
}

/**
 * Lossless opt-in codec: `std/time#Date` ↔ `Temporal.PlainDate` (years
 * 0000–9999, ISO 8601 calendar). Fails with `HausConfigError` if the runtime
 * does not provide `globalThis.Temporal.PlainDate`.
 */
export const dateAsPlainDate = Codec.make(StdTime.Date, {
  decode: (text): Result<PlainDate, HausConfigError> => {
    const T = globalTemporal()?.PlainDate
    if (T === undefined) return Result.fail(new HausConfigError("Temporal.PlainDate is not available in this JavaScript runtime"))
    return Result.succeed(T.from(text))
  },
  encode: plainDateToHaus,
})

/**
 * Lossless opt-in codec: `std/time#YearMonth` ↔ `Temporal.PlainYearMonth`
 * (years 0000–9999, ISO 8601 calendar). Fails with `HausConfigError` if the
 * runtime does not provide `globalThis.Temporal.PlainYearMonth`.
 */
export const yearMonthAsPlainYearMonth = Codec.make(StdTime.YearMonth, {
  decode: (text): Result<PlainYearMonth, HausConfigError> => {
    const T = globalTemporal()?.PlainYearMonth
    if (T === undefined) return Result.fail(new HausConfigError("Temporal.PlainYearMonth is not available in this JavaScript runtime"))
    return Result.succeed(T.from(text))
  },
  encode: plainYearMonthToHaus,
})
