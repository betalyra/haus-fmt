// The standard modules (spec §13.2): std/time and std/uuid, schema files
// whose rules are written in the rule language and checked by the rule
// engine, like any schema's. Their texts are byte for byte the files of the
// repository's spec/std/ (the tests check it).
//
// std/uuid is an ordinary module: `import std/uuid (Uuid)` loads its schema.
// std/time's types are built in (spec §15): a value is the type's own tag
// with one string, anything else is `type-mismatch` at the value, and a
// string the type's rule rejects is `invalid-time` at the string.

/// The types of std/time (spec §13.2).
public let timeTypes = ["Date", "Time", "DateTime", "Instant", "ZonedDateTime", "Duration", "YearMonth", "TimeZone"]

/// The text of the standard module `std/<name>`, if there is one.
func standardModule(_ name: Substring) -> String? {
    switch name {
    case "time": timeSchema
    case "uuid": uuidSchema
    default: nil
    }
}

/// Checks that `text` is a valid value of the std/time type `type`
/// (`"Date"`, `"Instant"`, …) with the type's rule, as decoding with a
/// schema does. It fails with `invalid-time` and why, or with
/// `unknown-type` if `type` isn't one of ``timeTypes``.
///
/// ```swift
/// try checkTime("Date", "2026-11-13")  // fine
/// try checkTime("Date", "2026-02-30")  // invalid-time: the month has no such day
/// ```
public func checkTime(_ type: String, _ text: String) throws(HausError) {
    guard timeTypes.contains(type) else {
        throw HausError(.unknownType, "\(quoteForMessage(type)) is not a std/time type")
    }
    if let why = timeError(type, text) { throw HausError(.invalidTime, why) }
}

/// Why `text` isn't a valid value of the std/time type `type` (its rule's
/// message), or nil if it is.
func timeError(_ type: String, _ text: String) -> String? {
    let time = standardTime
    guard let clause = time.clauses.first(where: { $0.name == type })?.clause else {
        return "\(type) is not a std/time type"
    }
    do throws(RuleRejection) {
        try time.rules.checkString(clause, text)
        return nil
    } catch {
        return "\(quoteForMessage(text)) is not a valid \(type): \(error.message)"
    }
}

/// The load cost of std/time's patterns (spec/rules.md §7.8; 75,543): a
/// schema that imports std/time counts it once.
var standardTimeCost: Int { standardTime.cost }

/// std/time's rules, compiled once, the clause of each type, and the load cost of its patterns.
private struct StandardTime: Sendable {
    let rules: CompiledRules
    let clauses: [(name: String, clause: CompiledClause)]
    let cost: Int
}

private let standardTime: StandardTime = {
    let text = Array(timeSchema.utf8)
    do throws(HausError) {
        let loader = SchemaLoader(
            options: HausSchema.Options(), sources: HausSources(bytes: text),
            registry: try PackageRegistry(given: [], files: SchemaFiles(root: "/")))
        try loader.load(text, path: nil, id: "std/time", isPackage: true, origin: nil)
        try loader.evaluateAll()
        try loader.compileRules()
        let unit = loader.units[0]
        guard let rules = unit.rules else { fatalError("std/time has no rules") }
        let clauses = timeTypes.map { name in
            guard let d = unit.own[name], let clause = rules.types[d]?.clauses[name] else {
                fatalError("std/time has no rule for \(name)")
            }
            return (name, clause)
        }
        return StandardTime(rules: rules, clauses: clauses, cost: loader.loadCost)
    } catch {
        fatalError("std/time doesn't compile: \(error)")
    }
}()

// ── the texts (spec/std/*.schema.haus) ──────────────────────────

private let timeSchema = #"""
    // std/time: dates, times and durations.
    //
    //   import std/time (Date, Instant, Duration)
    //
    // The same model as JavaScript's Temporal and java.time, and no more than
    // that. Payloads are RFC 3339 / RFC 9557 strings in the ISO (Gregorian)
    // calendar; each type's rule below fixes exactly which strings are valid
    // (spec/rules.md; spec/std/time.md gives the reasons). Bindings
    // map them to native types (Temporal.PlainDate, LocalDate, …); a parser, which
    // knows no schema, reads them as ordinary tagged strings.

    // ── The calendar ─────────────────────────────────────────────────────────────

    fn leap(y)       = y mod 4 == 0 and (y mod 100 != 0 or y mod 400 == 0)
    fn days_in(y, m) = if m == 2 then (if leap(y) then 29 else 28)
                       else if m in { 4, 6, 9, 11 } then 30 else 31

    // YYYY-MM-DD, years 0000-9999 (0000 is 1 BC), a day that exists in the
    // proleptic Gregorian calendar.
    pattern date = {year: digit*4 in 0..9999} "-" {month: digit*2 in 1..12} "-" {day: digit*2 in 1..31}
      where day in 1..days_in(year, month)                otherwise "the month has no such day"

    // ── Times of day and offsets ─────────────────────────────────────────────────

    // A fraction of a second: 1-9 digits (nanoseconds). Trailing zeros are
    // allowed, and don't change the value (.250 is .25).
    pattern frac = "." digit*1..9

    // hh:mm:ss, seconds required: no 24:00:00, no leap second (:60).
    pattern clock = {hour: digit*2 in 0..23} ":" {minute: digit*2 in 0..59} ":" {second: digit*2 in 0..59} frac?

    // ±hh:mm up to ±23:59. The offset zero is Z or +00:00; -00:00 means something
    // else in RFC 3339, and is not accepted.
    pattern num_offset = {sign: "+" | "-"} {hours: digit*2 in 0..23} ":" {minutes: digit*2 in 0..59}
      where sign == "+" or hours + minutes > 0            otherwise "the offset zero is Z or +00:00, not -00:00"
    pattern offset = "Z" | num_offset

    // ── Zones ────────────────────────────────────────────────────────────────────

    // An IANA zone name by its syntax, never looked up: at most 255 characters,
    // parts of A-Z a-z 0-9 . _ + - separated by /, the first starting with a
    // letter, no part empty, "." or "..". Not Z or z: that is the offset letter.
    chars zone_char  = alnum | "." | "_" | "+" | "-"
    chars zone_nodot = alnum | "_" | "+" | "-"
    pattern zone_part = zone_nodot zone_char* | "." (zone_nodot zone_char* | "." zone_char zone_char*)
    pattern zone_name = {name: alpha zone_char* ("/" zone_part)*}
      where len(name) <= 255                              otherwise "a zone name has at most 255 characters",
            name != "Z"                                   otherwise "Z is the offset letter, not a zone name",
            name != "z"                                   otherwise "Z is the offset letter, not a zone name"
    pattern zone = zone_name | num_offset

    // ── The types ────────────────────────────────────────────────────────────────

    type Date = closed < Date String >                   // Date("2026-11-07")
      by "RFC 3339 full-date, years 0000-9999, proleptic Gregorian calendar"
      where Date(s): s is date                            otherwise "not a date YYYY-MM-DD (month 01-12, day 01-31)"
      ok  Date("2026-11-09"), Date("2024-02-29"), Date("0000-02-29")
      bad Date("2026-02-29"), Date("1900-02-29"), Date("2026-13-01"), Date("20261109")

    type Time = closed < Time String >                   // Time("14:30:00.250")
      by "RFC 3339 partial-time, seconds required, no leap second"
      where Time(s): s is clock                           otherwise "not a time hh:mm:ss[.f] (hour 00-23, no leap second)"
      ok  Time("14:30:00.250"), Time("23:59:59.999999999")
      bad Time("24:00:00"), Time("23:59:60"), Time("14:30")

    type DateTime = closed < DateTime String >           // DateTime("2026-11-07T14:30:00"), no zone
      by "RFC 3339 date-time without an offset"
      where DateTime(s): s is date "T" clock              otherwise "not a date-time YYYY-MM-DDThh:mm:ss[.f] without an offset"
      ok  DateTime("2026-11-09T14:30:00")
      bad DateTime("2026-11-09t14:30:00"), DateTime("2026-11-09T14:30:00Z")

    type Instant = closed < Instant String >             // Instant("2026-11-07T14:30:00Z")
      by "RFC 3339 date-time"
      where Instant(s): s is date "T" clock offset        otherwise "not an instant YYYY-MM-DDThh:mm:ss[.f] and Z or ±hh:mm"
      ok  Instant("2026-11-09T14:30:00Z"), Instant("2026-11-09T14:30:00.5-23:59")
      ok  Instant("2026-11-09T13:30:00+00:00")
      bad Instant("2026-11-09T14:30:00-00:00"), Instant("2026-11-09T14:30:00")
      bad Instant("2026-11-09T14:30:00+24:00")

    type ZonedDateTime = closed < ZonedDateTime String > // ZonedDateTime("2027-03-29T10:00:00+01:00[Europe/Lisbon]")
      by "RFC 9557: an RFC 3339 date-time and exactly one zone, an IANA name by its syntax or an offset"
      where ZonedDateTime(s): s is date "T" clock offset "[" zone "]"
                                                          otherwise "not a zoned date-time: an instant and one [zone]"
      ok  ZonedDateTime("2027-03-29T10:00:00+01:00[Europe/Lisbon]")
      ok  ZonedDateTime("2026-11-09T14:30:00Z[+01:00]"), ZonedDateTime("2026-11-09T14:30:00Z[Zulu]")
      bad ZonedDateTime("2024-01-01T00:00:00Z[Z]")
      bad ZonedDateTime("2027-03-29T10:00:00+01:00[Europe/../etc]")
      bad ZonedDateTime("2027-03-29T10:00:00+01:00[Europe/Lisbon][u-ca=iso8601]")

    // ISO 8601 durations, one spelling per value: -?P[nY][nM][nW][nD][T[nH][nM][n[.f]S]].
    // Numbers have no leading zero and no component is zero; the zero duration is
    // zero seconds alone, unsigned, with or without a fraction of zeros (PT0S,
    // PT0.000S). Zero whole seconds with a fraction that isn't zero (PT0.5S) are
    // not zero. Years, months and weeks are below 2^32; days and time together
    // below 2^53 seconds, the fraction not counted, and weeks counted only toward
    // their own bound.
    pattern count = "1".."9" digit*0..15                  // a whole number above zero, no leading zero
    pattern subsecond = "0." {digits: "0"*0..8 "1".."9" digit*0..8}   // 0.f, f not all zeros
      where len(digits) <= 9                              otherwise "a fraction has at most 9 digits"

    type Duration = closed < Duration String >           // Duration("PT1H30M"), ISO 8601
      by "ISO 8601 durations, one spelling per value"
      where Duration(s):
        s is {zero: "PT0" ("." "0"*1..9)? "S"}
           | "-"? "P" ({years:  count in 1..4294967295} "Y")?
                      ({months: count in 1..4294967295} "M")?
                      ({weeks:  count in 1..4294967295} "W")?
                      ({days:   count in 1..9007199254740991 div 86400} "D")?
                      ({t: "T"} ({hours:   count in 1..9007199254740991 div 3600} "H")?
                                ({minutes: count in 1..9007199254740991 div 60} "M")?
                                (({seconds: count in 1..9007199254740991} frac? | {subsec: subsecond}) "S")?)?
                                                          otherwise "not a duration in its one spelling: no leading zeros, no zero components",
        has(zero) or has(years) or has(months) or has(weeks) or has(days)
          or has(hours) or has(minutes) or has(seconds) or has(subsec)
                                                          otherwise "a duration has at least one component",
        not has(t) or has(hours) or has(minutes) or has(seconds) or has(subsec)
                                                          otherwise "T is followed by hours, minutes or seconds",
        (days ?? 0) * 86400 + (hours ?? 0) * 3600 + (minutes ?? 0) * 60 + (seconds ?? 0) <= 9007199254740991
                                                          otherwise "days and time together are 2^53 seconds or more"
      ok  Duration("PT1H30M"), Duration("P1Y2M3W4DT5H6M7.5S"), Duration("PT0S"), Duration("PT0.0S")
      ok  Duration("-PT0.001S"), Duration("PT9007199254740991.999999999S")
      bad Duration("P"), Duration("PT"), Duration("P01D"), Duration("P1DT0S"), Duration("-PT0S")
      bad Duration("-PT0.0S"), Duration("P1DT0.0S"), Duration("P104249991375D")

    type YearMonth = closed < YearMonth String >         // YearMonth("2026-11")
      by "RFC 3339 date-fullyear and date-month"
      where YearMonth(s): s is digit*4 "-" {month: digit*2 in 1..12}
                                                          otherwise "not a year and month YYYY-MM (month 01-12)"
      ok  YearMonth("2026-11"), YearMonth("0000-01")
      bad YearMonth("2026-13"), YearMonth("2026-11-01")

    type TimeZone = closed < TimeZone String >           // TimeZone("Europe/Lisbon"), IANA
      by "an IANA zone name by its syntax, or an offset ±hh:mm"
      where TimeZone(s): s is zone                        otherwise "not a zone name or an offset ±hh:mm"
      ok  TimeZone("Europe/Lisbon"), TimeZone("+01:00"), TimeZone("Etc/GMT+1")
      bad TimeZone("Z"), TimeZone("-00:00"), TimeZone("Europe//Lisbon")

    """#

private let uuidSchema = #"""
    // std/uuid: universally unique identifiers.
    //
    //   import std/uuid (Uuid)
    //
    // RFC 9562's text form, in lowercase only: 32 hexadecimal digits in groups of
    // 8, 4, 4, 4 and 12. One spelling per value (RFC 9562 asks for lowercase
    // output), so haus equality, the canonical form and the hash agree with UUID
    // equality. The version and the variant are not checked, so a new UUID
    // version never changes the type; the nil and max UUIDs are valid. An
    // application that takes version 7 only checks that itself.

    chars hex_lower = digit | "a".."f"

    // A UUID: Uuid("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57").
    type Uuid = closed < Uuid String >
      by "RFC 9562, section 4: the text form, in lowercase"
      where Uuid(s): s is hex_lower*8 "-" hex_lower*4 "-" hex_lower*4 "-" hex_lower*4 "-" hex_lower*12
                                                          otherwise "not a UUID: 8-4-4-4-12 lowercase hexadecimal digits"
      ok  Uuid("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57"), Uuid("00000000-0000-0000-0000-000000000000")
      ok  Uuid("ffffffff-ffff-ffff-ffff-ffffffffffff"), Uuid("0190c7a8-5b6e-fd3f-ea41-6c2e8f1b0d57")
      bad Uuid("0190C7A8-5B6E-7D3F-9A41-6C2E8F1B0D57"), Uuid("{0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57}")
      bad Uuid("0190c7a85b6e7d3f9a416c2e8f1b0d57"), Uuid("")

    """#
