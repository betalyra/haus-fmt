---
title: std/time
description: Dates, times, moments and durations, with an example of each and what is rejected.
---

```haus-schema
import std/time (Date, Instant, Duration)

type Root = { day: Date, bookedAt: Instant, length: Duration }
```

```haus
{
  day: Date("2027-03-15"),
  bookedAt: Instant("2027-03-01T08:15:30Z"),
  length: Duration("PT1H30M"),
}
```

## Which one?

| Type | For | Example |
|---|---|---|
| `Date` | a day: birthdays, deadlines | `Date("2027-03-15")` |
| `Time` | a time of day: opening hours | `Time("09:00:00")` |
| `DateTime` | a date and time without a zone | `DateTime("2027-03-29T10:00:00")` |
| `Instant` | a moment: logs, timestamps | `Instant("2027-03-01T08:15:30Z")` |
| `ZonedDateTime` | a time in a place: meetings | `ZonedDateTime("2027-03-29T10:00:00+01:00[Europe/Lisbon]")` |
| `Duration` | a length of time | `Duration("PT1H30M")` |
| `YearMonth` | a month: billing periods | `YearMonth("2027-03")` |
| `TimeZone` | a zone | `TimeZone("Europe/Lisbon")`, `TimeZone("+01:00")` |

See them used together: [Time and money](/docs/tours/time-money).

## Common mistakes

| Rejected | Why | Write |
|---|---|---|
| `Date("2026-02-29")` | 2026 has no February 29 | a day that exists |
| `Time("14:30")` | seconds are missing | `Time("14:30:00")` |
| `Time("24:00:00")` | the day ends at `23:59:59` | `Time("00:00:00")` of the next day |
| `Instant("2026-11-09T14:30:00")` | no offset, so no exact moment | add `Z` or `+01:00` |
| `Duration("P1DT0S")` | zero parts are left out | `Duration("P1D")` |
| `"2026-11-09"` | a string, not a date | `Date("2026-11-09")` |

The error is [`invalid-time`](/docs/errors#invalid-time), or [`type-mismatch`](/docs/errors#type-mismatch) for a plain string.

A duration starts with `P`. Years, months, weeks and days come next, then `T` before hours, minutes and seconds: `P1Y2M`, `P3DT12H`, `PT0.5S`.

## What isn't checked

- **Whether a time zone exists.** The list of zones changes several times a year, so `Europe/Atlantis` passes.
- **Whether the offset fits the zone** in a `ZonedDateTime`. Your date library knows.
- **Your own limits,** such as "not in the past".

Two spellings of the same moment stay two values: `…T14:30:00+01:00` and `…T13:30:00Z` are not equal in haus. Compare them with your date library.

The rules: [`time.schema.haus`](https://github.com/betalyra/haus-fmt/blob/main/spec/std/time.schema.haus). Why they are as they are: [std/time: reasons](/docs/spec/time).
