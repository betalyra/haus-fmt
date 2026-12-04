/**
 * std/time's rules (spec/std/time.schema.haus, built in): which strings each
 * type accepts, checked by the rule engine, with the rules' messages.
 */
import { describe, expect, it } from "vitest"
import { checkStdTime, type StdTimeType } from "../src/index.js"

const valid: ReadonlyArray<readonly [StdTimeType, string]> = [
  ["Date", "2026-11-09"],
  ["Date", "2024-02-29"],
  ["Date", "2000-02-29"],
  ["Date", "0000-01-01"],
  ["Date", "9999-12-31"],
  ["Time", "00:00:00"],
  ["Time", "23:59:59.999999999"],
  ["DateTime", "2026-11-09T14:30:00"],
  ["DateTime", "2026-11-09T14:30:00.25"],
  ["Instant", "2026-11-09T14:30:00Z"],
  ["Instant", "2026-11-09T14:30:00+01:00"],
  ["Instant", "2026-11-09T14:30:00.5-23:59"],
  ["ZonedDateTime", "2027-03-29T10:00:00+01:00[Europe/Lisbon]"],
  ["ZonedDateTime", "2027-03-29T10:00:00+01:00[Europe/Atlantis]"], // syntax only: the zone is not looked up
  ["ZonedDateTime", "2027-03-29T10:00:00+05:00[Europe/Lisbon]"], // an offset that doesn't match the zone is valid
  ["ZonedDateTime", "2026-11-09T14:30:00Z[+01:00]"],
  ["ZonedDateTime", "2026-11-09T14:30:00-05:00[America/Port-au-Prince]"],
  ["Duration", "PT30S"],
  ["Duration", "P1Y2M3W4DT5H6M7.5S"],
  ["Duration", "-PT1H"],
  ["Duration", "PT0S"],
  ["Duration", "PT0.000S"],
  ["Duration", "P1DT0.5S"],
  ["Duration", "PT0.5S"],
  ["Duration", "PT0.05S"],
  ["Duration", "-PT0.001S"],
  ["Duration", "-P10D"],
  ["YearMonth", "2026-11"],
  ["TimeZone", "Europe/Lisbon"],
  ["TimeZone", "UTC"],
  ["TimeZone", "Etc/GMT+1"],
  ["TimeZone", "-03:30"],
  ["TimeZone", "Europe/Z"],
]

const invalid: ReadonlyArray<readonly [StdTimeType, string, string]> = [
  ["Date", "2026-02-30", "the month has no such day"],
  ["Date", "2026-02-29", "the month has no such day"],
  ["Date", "1900-02-29", "the month has no such day"],
  ["Date", "2026-13-01", "not a date YYYY-MM-DD"],
  ["Date", "2026-00-10", "not a date YYYY-MM-DD"],
  ["Date", "20261109", "not a date YYYY-MM-DD"],
  ["Date", "+12026-11-09", "longer than 10 characters"],
  ["Date", "2026-W45-1", "not a date YYYY-MM-DD"],
  ["Date", "2026-313", "not a date YYYY-MM-DD"],
  ["Time", "14:30", "not a time hh:mm:ss[.f]"],
  ["Time", "24:00:00", "not a time hh:mm:ss[.f]"],
  ["Time", "23:59:60", "not a time hh:mm:ss[.f]"],
  ["Time", "12:60:00", "not a time hh:mm:ss[.f]"],
  ["Time", "12:00:00.1234567890", "longer than 18 characters"],
  ["DateTime", "2026-11-09t14:30:00", "not a date-time YYYY-MM-DDThh:mm:ss[.f]"],
  ["DateTime", "2026-11-09 14:30:00", "not a date-time YYYY-MM-DDThh:mm:ss[.f]"],
  ["DateTime", "2026-11-09T14:30:00Z", "not a date-time YYYY-MM-DDThh:mm:ss[.f]"],
  ["Instant", "2026-11-09T14:30:00", "not an instant YYYY-MM-DDThh:mm:ss[.f] and Z or ±hh:mm"],
  ["Instant", "2026-11-09T14:30:00z", "not an instant YYYY-MM-DDThh:mm:ss[.f] and Z or ±hh:mm"],
  ["Instant", "2026-11-09T14:30:00-00:00", "the offset zero is Z or +00:00, not -00:00"],
  ["Instant", "2026-11-09T14:30:00+24:00", "not an instant YYYY-MM-DDThh:mm:ss[.f] and Z or ±hh:mm"],
  ["Instant", "2016-12-31T23:59:60Z", "not an instant YYYY-MM-DDThh:mm:ss[.f] and Z or ±hh:mm"],
  ["ZonedDateTime", "2027-03-29T10:00:00[Europe/Lisbon]", "not a zoned date-time: an instant and one [zone]"],
  ["ZonedDateTime", "2027-03-29T10:00:00+01:00", "not a zoned date-time: an instant and one [zone]"],
  ["ZonedDateTime", "2027-03-29T10:00:00+01:00[!Europe/Lisbon]", "not a zoned date-time: an instant and one [zone]"],
  ["ZonedDateTime", "2027-03-29T10:00:00+01:00[Europe/Lisbon][u-ca=iso8601]", "not a zoned date-time: an instant and one [zone]"],
  ["ZonedDateTime", "2027-03-29T10:00:00+01:00[Europe/../etc]", "not a zoned date-time: an instant and one [zone]"],
  ["Duration", "P", "a duration has at least one component"],
  ["Duration", "PT", "a duration has at least one component"],
  ["Duration", "P1DT", "T is followed by hours, minutes or seconds"],
  ["Duration", "+PT1H", "not a duration in its one spelling"],
  ["Duration", "PT1.5H", "not a duration in its one spelling"],
  ["Duration", "p1d", "not a duration in its one spelling"],
  ["Duration", "P4294967296Y", "not a duration in its one spelling"],
  ["Duration", "P104249991375D", "not a duration in its one spelling"],
  ["Duration", "P01D", "not a duration in its one spelling"],
  ["Duration", "PT00S", "not a duration in its one spelling"],
  ["Duration", "PT01.5S", "not a duration in its one spelling"],
  ["Duration", "-P0D", "not a duration in its one spelling"],
  ["Duration", "-PT0S", "not a duration in its one spelling"],
  ["Duration", "-PT0.000S", "not a duration in its one spelling"],
  ["Duration", "-P0Y0M", "not a duration in its one spelling"],
  ["Duration", "P0D", "not a duration in its one spelling"],
  ["Duration", "P1DT0S", "not a duration in its one spelling"],
  ["Duration", "P0Y1D", "not a duration in its one spelling"],
  ["Duration", "PT1H0M", "not a duration in its one spelling"],
  ["Duration", "PT1M0.0S", "not a duration in its one spelling"],
  ["Duration", "P1DT0.00S", "not a duration in its one spelling"],
  ["Duration", "P1Y0W", "not a duration in its one spelling"],
  ["Duration", "PT0H1S", "not a duration in its one spelling"],
  ["Duration", "PT0M0S", "not a duration in its one spelling"],
  ["YearMonth", "2026-13", "not a year and month YYYY-MM"],
  ["YearMonth", "2026-1", "not a year and month YYYY-MM"],
  ["TimeZone", "europe lisbon", "not a zone name or an offset ±hh:mm"],
  ["TimeZone", "/Lisbon", "not a zone name or an offset ±hh:mm"],
  // Z is the offset letter, not a zone name.
  ["TimeZone", "Z", "Z is the offset letter, not a zone name"],
  ["ZonedDateTime", "2024-01-01T00:00:00Z[Z]", "Z is the offset letter, not a zone name"],
  ["ZonedDateTime", "2024-01-01T00:00:00+00:00[Z]", "Z is the offset letter, not a zone name"],
]

describe("std/time rules", () => {
  it.each(valid)("accepts %s %s", (type, text) => {
    expect(checkStdTime(type, text)).toBeUndefined()
  })

  it.each(invalid)("rejects %s %s", (type, text, reason) => {
    expect(checkStdTime(type, text)).toContain(reason)
  })

  it("keeps the duration bounds exact, whatever the number of digits", () => {
    for (const text of ["P4294967295Y", "PT9007199254740991S", "P104249991374D"]) {
      expect(checkStdTime("Duration", text)).toBeUndefined()
    }
    const nines = "9".repeat(400)
    expect(checkStdTime("Duration", "PT9007199254740992S")).toContain("not a duration in its one spelling")
    expect(checkStdTime("Duration", "P104249991374DT28000S")).toContain("days and time together are 2^53 seconds or more")
    expect(checkStdTime("Duration", `P${nines}Y`)).toBeDefined()
    expect(checkStdTime("Duration", `PT${nines}S`)).toBeDefined()
    expect(checkStdTime("TimeZone", "a".repeat(256))).toBeDefined()
    expect(checkStdTime("TimeZone", "Europe//Lisbon")).toContain("not a zone name or an offset")
  })
})
