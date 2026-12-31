# std/time: the reasons for its rules

The types of [`std/time`](time.schema.haus) and their rules are in its
schema, written in the rule language ([`../rules.md`](../rules.md)). Every
schema binding checks them with its rule engine, as it checks every rule
(spec §13.1); a parser does not. The types are built in: a string that a
type's rule rejects is `invalid-time` at the string, not `rule-rejected`
(spec §15).

This document gives the reasons for the rules, what they leave unchecked,
and what std/time adds beyond them: which valid strings denote the same
time, and how values compare.

## The forms

<!-- rule: time.date.form -->
<!-- rule: time.time.form -->
<!-- rule: time.datetime.form -->
<!-- rule: time.instant.form -->
<!-- rule: time.zoned.form -->
<!-- rule: time.duration.form -->
<!-- rule: time.yearmonth.form -->
<!-- rule: time.timezone.form -->
Each type is a tag around one string, and its rule says which strings: a
strict subset of RFC 3339, RFC 9557 and ISO 8601 durations, close to what
date libraries such as JavaScript's Temporal and java.time parse. Each type's `by` names what it is
built on, and its `ok` and `bad` examples show the edges.

| Type | Built on | Example |
|---|---|---|
| `Date` | RFC 3339 full-date | `Date("2026-11-09")` |
| `Time` | RFC 3339 partial-time | `Time("14:30:00.250")` |
| `DateTime` | RFC 3339 date-time without an offset | `DateTime("2026-11-09T14:30:00")` |
| `Instant` | RFC 3339 date-time | `Instant("2026-11-09T14:30:00Z")` |
| `ZonedDateTime` | RFC 9557: an instant and one zone | `ZonedDateTime("2027-03-29T10:00:00+01:00[Europe/Lisbon]")` |
| `Duration` | ISO 8601 durations | `Duration("PT1H30M")` |
| `YearMonth` | RFC 3339 date-fullyear and date-month | `YearMonth("2026-11")` |
| `TimeZone` | an IANA zone name by its syntax, or an offset | `TimeZone("Europe/Lisbon")`, `TimeZone("+01:00")` |

Each value has one spelling, apart from the few listed under "Values"
below, and nothing depends on a registry.

## Why the rules are as they are

<!-- rule: time.rules.year -->
- **Years** are `0000`–`9999`, exactly four digits. ISO 8601 allows more
  only by agreement between the parties, with a sign. `0000` is 1 BC, as in
  ISO 8601.
  <!-- rule: time.rules.day -->
  <!-- rule: time.rules.month -->
- **Days and months** follow the proleptic Gregorian calendar, the one
  RFC 3339 uses. A day that doesn't exist (`2026-02-29`) is no date (spec
  §13.1, requirement 1).
  <!-- rule: time.rules.clock -->
- **Seconds are required**, so a time has one spelling (`14:30` and
  `14:30:00` would be two). `24:00:00` is the next day's `00:00:00`, so it
  is left out.
  <!-- rule: time.rules.leap-seconds -->
- **Leap seconds** (`23:59:60`) are rejected. Only the table of leap
  seconds, a registry, could tell a real one from a second that never
  existed (requirement 2). Leap seconds end by 2035.
  <!-- rule: time.rules.fraction -->
- **Fractions** have 1–9 digits, nanoseconds, as in Temporal and java.time,
  and stand on seconds only. A fraction of an hour or a minute would be
  another spelling of the same time.
  <!-- rule: time.rules.separators -->
- **Separators** are upper-case `T` and `Z`. RFC 3339 also allows `t` and
  `z`; one case gives one spelling.
  <!-- rule: time.rules.offset -->
- **Offsets** are `Z` or `±hh:mm`, up to `±23:59`, with the colon. `-00:00`
  is rejected: RFC 3339 gives it another meaning (the offset is unknown).
  The offset zero is `Z` or `+00:00` (see "Values").
  <!-- rule: time.rules.zone -->
- **Zones** are IANA names checked by their syntax, never looked up
  (requirement 2): the tz database changes several times a year. The syntax
  is that of the database's names, so a valid name can't leave the
  database's directory when it is looked up as a file. `Z` and `z` are not
  zone names: they are the offset letter.
  <!-- rule: time.rules.rfc9557-tags -->
- **RFC 9557 suffixes**: exactly one zone. Other tags, such as calendars
  (`[u-ca=iso8601]`), are outside std/time's model.
  <!-- rule: time.rules.duration -->
- **Durations** have one spelling each. ISO 8601 allows many for one
  duration; the rule allows no leading zeros, no component that is zero,
  and `-` only before a duration that isn't zero. The zero duration is zero
  seconds alone, unsigned: `PT0S`, also written with a fraction of zeros
  (`PT0.0S`), since trailing zeros don't change a fraction ("Values"
  below). `-PT0S`, `-PT0.0S` and `P1DT0.0S` are rejected. The bounds are
  Temporal's: years, months and weeks below 2³², days and time together
  below 2⁵³ seconds, a fraction of a second not counted, weeks counted only
  toward their own bound.
  <!-- rule: time.rules.other-iso-forms -->
- **Other ISO 8601 forms** are rejected: week dates (`2026-W45-1`), ordinal
  dates (`2026-313`), the basic format (`20261109`), intervals and
  repetitions. They are other spellings, or other things.

## What is not checked

Nothing that depends on a registry:

<!-- rule: time.no-registry.zone-names -->
- whether a zone name exists in the tz database (`Europe/Atlantis` is valid);
  <!-- rule: time.no-registry.offset-match -->
- whether the offset of a `ZonedDateTime` matches its zone at that time. When
  the tz database changes, a stored `…+01:00[Europe/Lisbon]` may stop matching;
  it stays valid, and the application decides what to do (like Temporal's
  `offset: "reject" | "prefer" | "use" | "ignore"`);
- leap seconds, which only a registry could tell apart from seconds that never
  existed (and which end by 2035).

## Values

<!-- rule: time.values.haus-equality -->
std/time never changes what a haus value is. `Instant("…T10:00:00.250Z")` is
a tag with a string, and haus equality, the canonical form and `hash` (spec
§2, §12) compare that string as written: `.250` and `.25`, or `Z` and `+00:00`,
give different hashes, as `19.90` and `19.9` do. What std/time adds, for a schema that asks
for its types, is which strings are valid and which valid strings denote the
same time:

<!-- rule: time.values.fraction-zeros -->
- **Fractions of a second:** trailing zeros don't change the value, in every
  type with seconds. `.250` and `.25` are the same fraction, and `.0` or
  `.000` the same as none (`12:00:00.000` is `12:00:00`, `PT1.50S` is
  `PT1.5S`, `PT0.0S` is `PT0S`). They are accepted because common writers
  produce them (such as JavaScript's `toISOString`, which always writes three
  digits).
  <!-- rule: time.values.offset-kept -->
- **Offsets:** `…T14:30:00+01:00` and `…T13:30:00Z` are the same instant.
  The offset also says which local time was meant, so it isn't just a
  spelling: an encoder keeps it.
  <!-- rule: time.values.offset-zero -->
- **Offset zero:** `Z` and `+00:00` are both the offset zero, so
  `…T13:30:00Z` and `…T13:30:00+00:00` are the same std/time value: one
  offset, one instant. As haus values (spec §2) they are different strings,
  with different canonical forms and hashes (above). Both are accepted
  because common writers, such as Python's `isoformat`, produce `+00:00`;
  `-00:00` is not (RFC 3339 gives it another meaning).
- Every other value has exactly one spelling: numbers have no leading zeros,
  letters and separators have one case, a duration leaves out components
  that are zero, and the zero duration is `PT0S`, without a sign.

<!-- rule: time.compare.semantics -->
How values compare:

- `Instant` is a point on the timeline with the offset it was written with:
  two are the same value only when both the instant and the offset are the
  same. `…T10:00:00+01:00` and `…T09:00:00Z` are the same instant but
  different values; `Z` and `+00:00` are one offset (above), and as haus
  values (spec §2) they still differ. Whether two values are the same
  instant is a question an application may ask, as for any other field.
- `ZonedDateTime` is an `Instant` (with its offset) and a zone: two are the
  same when both are.
  The zone decides the local time and the daylight-saving rules, so
  `…T10:00:00Z[Europe/Lisbon]` and `…T11:00:00+01:00[Europe/Paris]` are
  different values (as in Temporal).
- `Duration` compares component by component: `PT90M` and `PT1H30M` are
  different durations. Months have no fixed length, so durations have no total
  order.
- The other types compare by their fields (`Date` by year, month and day).

The rules are also written as an independent Lean specification
([`spec/lean/Haus/Time/Spec.lean`](../lean/Haus/Time/Spec.lean)), whose
proleptic Gregorian calendar is proven to give one spelling per date,
alongside the reference checker running the schema's rules directly
(`haus-ref --time TYPE TEXT`). The rules conformance suite
([`test-suite/rules/cases/std-time.batch`](../../test-suite/rules/cases/std-time.batch))
runs the schema's rules through every binding's engine.

## Host types

<!-- rule: time.host.whole-range -->
<!-- rule: time.host.native-opt-in -->
Every binding accepts the same values: the whole range of the rules, in every
type. How a program holds them is the binding's choice (spec §13.4).
By default it keeps the spelling too, as encoding gives back an equal haus
value (spec §13.4, §15): `.250` and `.25`, or `Z` and `+00:00`, are different
haus values. A native type that drops the difference is an opt-in codec, or is
kept together with the text.
Some native types, such as JavaScript's Temporal, Go's `time.Time` and
`java.time`, hold the whole range. Others, such as Python's `datetime` and
.NET's `DateTime`, start at the year 1, and an offset can move an instant
across the ends of the range (`0001-01-01T00:00:00+01:00` is in the year
`0000` in UTC). A binding for such a language keeps the value
another way by default, such as the checked text, and offers the native type
as an opt-in codec that rejects what it can't hold.
