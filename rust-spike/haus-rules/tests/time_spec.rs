//! Every row of spec/std/time.md's tables, through rust-spike/time.rules.

use haus_rules::Rules;

fn rules() -> Rules {
    Rules::compile(include_str!("../../time.rules")).expect("time.rules compiles")
}

fn accepts(ty: &str, texts: &[&str]) {
    let r = rules();
    for t in texts {
        assert!(r.check(ty, t).is_ok(), "{ty}({t:?}) should be accepted: {:?}", r.check(ty, t));
    }
}

fn rejects(ty: &str, texts: &[&str]) {
    let r = rules();
    for t in texts {
        assert!(r.check(ty, t).is_err(), "{ty}({t:?}) should be rejected");
    }
}

#[test]
fn types_table_examples() {
    accepts("Date", &["2026-11-09"]);
    accepts("Time", &["14:30:00.250"]);
    accepts("DateTime", &["2026-11-09T14:30:00"]);
    accepts("Instant", &["2026-11-09T14:30:00Z"]);
    accepts("ZonedDateTime", &["2027-03-29T10:00:00+01:00[Europe/Lisbon]"]);
    accepts("Duration", &["PT1H30M"]);
    accepts("YearMonth", &["2026-11"]);
    accepts("TimeZone", &["Europe/Lisbon", "+01:00"]);
}

#[test]
fn year() {
    accepts("Date", &["0000-01-01", "9999-12-31", "0001-02-28"]);
    rejects("Date", &["+12026-11-09", "-0001-01-01", "12026-11-09", "026-11-09"]);
    accepts("YearMonth", &["0000-01", "9999-12"]);
}

#[test]
fn day() {
    rejects("Date", &["2026-02-29", "1900-02-29", "2026-04-31", "2026-01-00", "2026-01-32", "2100-02-29"]);
    accepts("Date", &["2024-02-29", "2000-02-29", "0000-02-29", "2026-01-31", "2026-04-30", "2026-12-31"]);
}

#[test]
fn month() {
    rejects("Date", &["2026-13-01", "2026-00-10"]);
    rejects("YearMonth", &["2026-13", "2026-00", "2026-1"]);
    accepts("Date", &["2026-01-10", "2026-12-10"]);
}

#[test]
fn hour_minute_second() {
    accepts("Time", &["00:00:00", "23:59:59", "12:30:45"]);
    rejects("Time", &["14:30", "24:00:00", "12:60:00", "12:00:60", "1:00:00"]);
}

#[test]
fn leap_seconds() {
    rejects("Time", &["23:59:60"]);
    rejects("Instant", &["2016-12-31T23:59:60Z"]);
}

#[test]
fn fraction() {
    accepts("Time", &["12:00:00.1", "12:00:00.123456789"]);
    rejects("Time", &["12:00:00.1234567890", "12:00:00.", "12:00.5:00"]);
    rejects("Duration", &["PT1.5H", "PT1.5M", "P1.5D"]);
    accepts("Duration", &["PT1.5S"]);
}

#[test]
fn separators() {
    rejects("DateTime", &["2026-11-09t14:30:00", "2026-11-09 14:30:00"]);
    rejects("Instant", &["2026-11-09T14:30:00z"]);
    accepts("Instant", &["2026-11-09T14:30:00Z"]);
}

#[test]
fn offset() {
    accepts("Instant", &["2026-11-09T14:30:00+23:59", "2026-11-09T14:30:00-23:59", "2026-11-09T14:30:00+00:00"]);
    rejects(
        "Instant",
        &[
            "2026-11-09T14:30:00-00:00",
            "2026-11-09T14:30:00+24:00",
            "2026-11-09T14:30:00+0100",
            "2026-11-09T14:30:00+01:60",
            "2026-11-09T14:30:00",
        ],
    );
}

#[test]
fn zone() {
    let base = "2026-11-09T14:30:00Z";
    let zoned = |z: &str| format!("{base}[{z}]");
    accepts(
        "ZonedDateTime",
        &[&zoned("Europe/Lisbon"), &zoned("+01:00"), &zoned("Etc/GMT+5"), &zoned("a/.x"), &zoned("a/...")],
    );
    rejects(
        "ZonedDateTime",
        &[
            &zoned("!Europe/Lisbon"),
            &zoned("Europe/../etc"),
            &zoned("Europe//Lisbon"),
            &zoned("Europe/."),
            &zoned("Europe/"),
            &zoned("Z"),
            &zoned("z"),
            &zoned("-00:00"),
            &zoned("1abc"),
        ],
    );
    rejects("TimeZone", &["Z", "z", "", "/Europe", "Europe/Lisbon/", "-00:00", "+24:00", "é"]);
    accepts("TimeZone", &["Zulu", "zz", "UTC", "America/Argentina/Buenos_Aires", "Port-au-Prince", "-01:00"]);
    let longest = "a".repeat(255);
    accepts("TimeZone", &[&longest, &format!("{}/b", "a".repeat(253))]);
    rejects("TimeZone", &[&"a".repeat(256), &format!("{}/b", "a".repeat(254))]);
}

#[test]
fn rfc9557_tags() {
    rejects(
        "ZonedDateTime",
        &[
            "2026-11-09T14:30:00Z[Europe/Lisbon][u-ca=iso8601]",
            "2026-11-09T14:30:00Z[u-ca=iso8601]",
            "2026-11-09T14:30:00Z",
        ],
    );
}

#[test]
fn duration() {
    rejects("Duration", &["P", "PT", "P1DT", "+PT1H", "p1d", "P01D", "P0D", "P1DT0S", "-PT0S", "PT00S", "P1Y0M", "-P"]);
    accepts(
        "Duration",
        &[
            "PT0S",
            "PT0.000S",
            "PT9007199254740991.999999999S",
            "P4294967295Y",
            "P4294967295M",
            "P4294967295W",
            "P104249991374D",
            "P104249991374DT7H36M31S",
            "P4294967295WT9007199254740991S",
            "-P1Y2M3W4DT5H6M7.5S",
            "PT0.5S",
            "-PT0.5S",
            "P1DT0.5S",
            "PT1.000S",
        ],
    );
    rejects(
        "Duration",
        &[
            "P4294967296Y",
            "P4294967296W",
            "P104249991375D",
            "P104249991374DT7H36M32S",
            "PT9007199254740992S",
            "P1DT0.0S",
            "PT0.0000000000S",
            "PT0.1234567890S",
            "PT1H0.0S",
            "P99999999999999999999D",
        ],
    );
}

#[test]
fn other_iso_forms() {
    rejects("Date", &["2026-W45-1", "2026-313", "20261109", "2026-11-09/2026-11-10"]);
    rejects("Duration", &["R5/P1D", "P1D/P2D"]);
}

#[test]
fn values_accepted_spellings() {
    accepts("Time", &["10:00:00.250", "10:00:00.25", "12:00:00.000", "12:00:00.0"]);
    accepts("Duration", &["PT1.50S", "PT1.5S"]);
    accepts("Instant", &["2026-11-09T13:30:00Z", "2026-11-09T13:30:00+00:00", "2026-11-09T14:30:00+01:00"]);
}

#[test]
fn no_registry() {
    accepts("TimeZone", &["Europe/Atlantis"]);
    accepts("ZonedDateTime", &["2026-11-09T14:30:00+01:00[Europe/Lisbon]", "2026-07-09T14:30:00+05:00[Europe/Lisbon]"]);
}

#[test]
fn messages() {
    let r = rules();
    let msg = |ty: &str, t: &str| r.check(ty, t).unwrap_err().message;
    assert_eq!(msg("Date", "2026-02-29"), "the month has no such day");
    assert_eq!(msg("Date", "2026-13-01"), "a Date is YYYY-MM-DD");
    assert_eq!(msg("Instant", "2026-11-09T14:30:00-00:00"), "the offset zero is Z or +00:00, never -00:00");
    assert_eq!(msg("TimeZone", "Z"), "Z is the offset letter, not a zone name");
    assert_eq!(msg("Duration", "P"), "a duration has at least one part");
    assert_eq!(msg("Duration", "P1DT"), "T is followed by a time part");
    assert_eq!(msg("Duration", "PT0.1234567890S"), "a fraction has at most 9 digits");
    assert_eq!(msg("Duration", "P104249991375D"), "not a duration"); // the range of days
    // Length first, with the fixed message: a zone name is at most 255 characters.
    assert_eq!(msg("TimeZone", &"a".repeat(256)), "longer than 255 characters");
    assert_eq!(msg("TimeZone", &"a".repeat(16 * 1024 * 1024)), "longer than 255 characters");
    assert_eq!(msg("Date", "2026-11-09T"), "longer than 10 characters");
}

/// The examples in time.rules, run as `haus package check` would (never at runtime).
#[test]
fn examples_in_the_file() {
    let r = rules();
    let src = include_str!("../../time.rules");
    let mut n = 0;
    for line in src.lines().map(str::trim) {
        let (ok, rest) = match line.split_once(' ') {
            Some(("ok", rest)) => (true, rest),
            Some(("bad", rest)) => (false, rest),
            _ => continue,
        };
        let rest = rest.trim();
        let (ty, text) = rest.split_once("(\"").unwrap();
        let text = text.strip_suffix("\")").unwrap();
        assert_eq!(r.check(ty, text).is_ok(), ok, "{line}");
        n += 1;
    }
    assert_eq!(n, 16);
}
