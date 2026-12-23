/**
 * Default host types for `Decimal`, `std/time` and `std/uuid`: zero-cost
 * branded strings (a plain string at runtime, distinct at compile time) that
 * keep the exact haus text (spec §13.4).
 *
 * Each companion object provides a strict `make(text)` constructor that
 * accepts exact haus spellings only (no normalizing: `Decimal.make("1E+05")`
 * fails) and a type guard `is(u)`.
 */
import { quoteText } from "./chars.js"
import { HausEncodeError } from "./errors.js"
import { isNormalizedNumber } from "./number.js"
import { Result } from "./result.js"
import { checkStdTime, type StdTimeType } from "./std-time.js"

declare const Brand: unique symbol

/** A zero-cost branded string: a plain string at runtime, distinct at compile time. */
export type Branded<Id extends string> = string & { readonly [Brand]: Id }

/** Exact haus decimal literal text (`"19.90"`, `"1.5e3"`, `"-0"`). */
export type Decimal = Branded<"prelude#Decimal">

/** `std/time#Date`: RFC 3339 full-date (`"2026-11-07"`), years 0000–9999. */
export type Date = Branded<"std/time#Date">
/** `std/time#Time`: RFC 3339 partial-time (`"14:30:00.250"`). */
export type Time = Branded<"std/time#Time">
/** `std/time#DateTime`: RFC 3339 date-time without offset (`"2026-11-07T14:30:00"`). */
export type DateTime = Branded<"std/time#DateTime">
/** `std/time#Instant`: RFC 3339 date-time with offset (`"2026-11-07T10:00:00.250+01:00"`). */
export type Instant = Branded<"std/time#Instant">
/** `std/time#ZonedDateTime`: RFC 9557 zoned date-time (`"2027-03-29T10:00:00+01:00[Europe/Lisbon]"`). */
export type ZonedDateTime = Branded<"std/time#ZonedDateTime">
/** `std/time#Duration`: ISO 8601 duration (`"PT1H30M"`). */
export type Duration = Branded<"std/time#Duration">
/** `std/time#YearMonth`: RFC 3339 year-month (`"2026-11"`), years 0000–9999. */
export type YearMonth = Branded<"std/time#YearMonth">
/** `std/time#TimeZone`: IANA zone name or offset ±hh:mm (`"Europe/Lisbon"`, `"+01:00"`). */
export type TimeZone = Branded<"std/time#TimeZone">

/** `std/uuid#Uuid`: RFC 9562 lowercase UUID (`"0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57"`). */
export type Uuid = Branded<"std/uuid#Uuid">

/** Maps each `std/time` type name to its default branded string type. */
export interface StdTimeHost {
  readonly Date: Date
  readonly Time: Time
  readonly DateTime: DateTime
  readonly Instant: Instant
  readonly ZonedDateTime: ZonedDateTime
  readonly Duration: Duration
  readonly YearMonth: YearMonth
  readonly TimeZone: TimeZone
}

/** A companion object for a branded string host type: strict `make` and `is`. */
export interface BrandedCompanion<T extends string> {
  /** Validate an exact haus spelling (no normalizing) and return it as the branded type. */
  readonly make: (text: string) => Result<T, HausEncodeError>
  /** Whether `u` is a string in an exact haus spelling for this type. */
  readonly is: (u: unknown) => u is T
}

const notString = (name: string, u: unknown): Result<never, HausEncodeError> =>
  Result.fail(new HausEncodeError(`${name} must be a string, not ${u === null ? "null" : typeof u}`, [], "cannot-encode"))

/**
 * Exact haus `Decimal` companion: `Decimal.make(text)` accepts only
 * normalized haus decimal spellings (`"19.90"`, `"1e5"`, `"-0"`), never
 * non-normalized spellings (`"1E+05"`, `"1_000"`, `"0xFF"`).
 */
export const Decimal: BrandedCompanion<Decimal> = Object.freeze({
  make: (text: string): Result<Decimal, HausEncodeError> => {
    if (typeof text !== "string") return notString("Decimal", text)
    if (!isNormalizedNumber(text)) {
      return Result.fail(new HausEncodeError(`'${quoteText(text)}' is not a normalized haus Decimal literal`, [], "invalid-number"))
    }
    return Result.succeed(text as Decimal)
  },
  is: (u: unknown): u is Decimal => typeof u === "string" && isNormalizedNumber(u),
})

const timeCompanion = <K extends StdTimeType>(kind: K): BrandedCompanion<StdTimeHost[K]> =>
  Object.freeze({
    make: (text: string): Result<StdTimeHost[K], HausEncodeError> => {
      if (typeof text !== "string") return notString(kind, text)
      const why = checkStdTime(kind, text)
      if (why !== undefined) return Result.fail(new HausEncodeError(why, [], "invalid-time"))
      return Result.succeed(text as StdTimeHost[K])
    },
    is: (u: unknown): u is StdTimeHost[K] => typeof u === "string" && checkStdTime(kind, u) === undefined,
  })

/** `std/time#Date` companion: strict `Date.make("2026-11-07")` and `Date.is`. */
export const Date: BrandedCompanion<Date> = timeCompanion("Date")
/** `std/time#Time` companion: strict `Time.make("14:30:00.250")` and `Time.is`. */
export const Time: BrandedCompanion<Time> = timeCompanion("Time")
/** `std/time#DateTime` companion: strict `DateTime.make("2026-11-07T14:30:00")` and `DateTime.is`. */
export const DateTime: BrandedCompanion<DateTime> = timeCompanion("DateTime")
/** `std/time#Instant` companion: strict `Instant.make("2026-11-07T10:00:00Z")` and `Instant.is`. */
export const Instant: BrandedCompanion<Instant> = timeCompanion("Instant")
/** `std/time#ZonedDateTime` companion: strict `ZonedDateTime.make("2027-03-29T10:00:00+01:00[Europe/Lisbon]")` and `ZonedDateTime.is`. */
export const ZonedDateTime: BrandedCompanion<ZonedDateTime> = timeCompanion("ZonedDateTime")
/** `std/time#Duration` companion: strict `Duration.make("PT1H30M")` and `Duration.is`. */
export const Duration: BrandedCompanion<Duration> = timeCompanion("Duration")
/** `std/time#YearMonth` companion: strict `YearMonth.make("2026-11")` and `YearMonth.is`. */
export const YearMonth: BrandedCompanion<YearMonth> = timeCompanion("YearMonth")
/** `std/time#TimeZone` companion: strict `TimeZone.make("Europe/Lisbon")` and `TimeZone.is`. */
export const TimeZone: BrandedCompanion<TimeZone> = timeCompanion("TimeZone")

const UUID_PATTERN = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/

/** Why `text` is not a valid `std/uuid#Uuid` (RFC 9562 lowercase 8-4-4-4-12), or undefined if it is. */
export const checkUuid = (text: string): string | undefined =>
  UUID_PATTERN.test(text) ? undefined : `"${quoteText(text)}" is not a valid Uuid: 8-4-4-4-12 lowercase hexadecimal digits`

/** Validate an exact RFC 9562 lowercase UUID string and return it as `Uuid`. */
export const makeUuid = (text: string): Result<Uuid, HausEncodeError> => {
  if (typeof text !== "string") return notString("Uuid", text)
  const why = checkUuid(text)
  if (why !== undefined) return Result.fail(new HausEncodeError(why, [], "rule-rejected"))
  return Result.succeed(text as Uuid)
}

/** Whether `u` is a valid lowercase `Uuid` string. */
export const isUuid = (u: unknown): u is Uuid => typeof u === "string" && UUID_PATTERN.test(u)
