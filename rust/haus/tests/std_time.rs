//! std/time's rules (spec/std/time.schema.haus, the reasons in
//! spec/std/time.md), checked by the rule engine: the same cases as the
//! TypeScript binding (typescript/packages/haus/test/std-time.test.ts). The
//! messages are the rules'.

use haus::time::check;

const VALID: &[(&str, &str)] = &[
    ("Date", "2026-11-09"),
    ("Date", "2024-02-29"),
    ("Date", "2000-02-29"),
    ("Date", "0000-01-01"),
    ("Date", "9999-12-31"),
    ("Time", "00:00:00"),
    ("Time", "23:59:59.999999999"),
    ("DateTime", "2026-11-09T14:30:00"),
    ("DateTime", "2026-11-09T14:30:00.25"),
    ("Instant", "2026-11-09T14:30:00Z"),
    ("Instant", "2026-11-09T14:30:00+01:00"),
    ("Instant", "2026-11-09T14:30:00.5-23:59"),
    ("ZonedDateTime", "2027-03-29T10:00:00+01:00[Europe/Lisbon]"),
    ("ZonedDateTime", "2027-03-29T10:00:00+01:00[Europe/Atlantis]"), // syntax only: the zone is not looked up
    ("ZonedDateTime", "2027-03-29T10:00:00+05:00[Europe/Lisbon]"),   // an offset that doesn't match the zone is valid
    ("ZonedDateTime", "2026-11-09T14:30:00Z[+01:00]"),
    ("ZonedDateTime", "2026-11-09T14:30:00-05:00[America/Port-au-Prince]"),
    ("ZonedDateTime", "2026-11-09T14:30:00Z[Europe/Z]"),
    ("TimeZone", "Europe/Z"),
    ("Duration", "PT30S"),
    ("Duration", "P1Y2M3W4DT5H6M7.5S"),
    ("Duration", "-PT1H"),
    ("Duration", "PT0S"),
    ("Duration", "PT0.000S"),
    ("Duration", "P1DT0.5S"),
    ("Duration", "PT0.5S"),
    ("Duration", "PT0.05S"),
    ("Duration", "-PT0.001S"),
    ("Duration", "-P10D"),
    ("YearMonth", "2026-11"),
    ("TimeZone", "Europe/Lisbon"),
    ("TimeZone", "UTC"),
    ("TimeZone", "Etc/GMT+1"),
    ("TimeZone", "-03:30"),
];

const INVALID: &[(&str, &str)] = &[
    ("Date", "2026-02-30"),
    ("Date", "2026-02-29"),
    ("Date", "1900-02-29"),
    ("Date", "2026-13-01"),
    ("Date", "2026-00-10"),
    ("Date", "20261109"),
    ("Date", "+12026-11-09"),
    ("Date", "2026-W45-1"),
    ("Date", "2026-313"),
    ("Time", "14:30"),
    ("Time", "24:00:00"),
    ("Time", "23:59:60"),
    ("Time", "12:60:00"),
    ("Time", "12:00:00.1234567890"),
    ("DateTime", "2026-11-09t14:30:00"),
    ("DateTime", "2026-11-09 14:30:00"),
    ("DateTime", "2026-11-09T14:30:00Z"),
    ("Instant", "2026-11-09T14:30:00"),
    ("Instant", "2026-11-09T14:30:00z"),
    ("Instant", "2026-11-09T14:30:00-00:00"),
    ("Instant", "2026-11-09T14:30:00+24:00"),
    ("Instant", "2016-12-31T23:59:60Z"),
    ("ZonedDateTime", "2027-03-29T10:00:00[Europe/Lisbon]"),
    ("ZonedDateTime", "2027-03-29T10:00:00+01:00"),
    ("ZonedDateTime", "2027-03-29T10:00:00+01:00[!Europe/Lisbon]"),
    ("ZonedDateTime", "2027-03-29T10:00:00+01:00[Europe/Lisbon][u-ca=iso8601]"),
    ("ZonedDateTime", "2027-03-29T10:00:00+01:00[Europe/../etc]"),
    // Z is the offset letter, not a zone name.
    ("ZonedDateTime", "2027-03-29T10:00:00Z[Z]"),
    ("ZonedDateTime", "2027-03-29T10:00:00+00:00[Z]"),
    ("TimeZone", "Z"),
    ("Duration", "P"),
    ("Duration", "PT"),
    ("Duration", "P1DT"),
    ("Duration", "+PT1H"),
    ("Duration", "PT1.5H"),
    ("Duration", "p1d"),
    ("Duration", "P4294967296Y"),
    ("Duration", "P104249991375D"),
    ("Duration", "P01D"),
    ("Duration", "PT00S"),
    ("Duration", "PT01.5S"),
    ("Duration", "-P0D"),
    ("Duration", "-PT0S"),
    ("Duration", "-PT0.000S"),
    ("Duration", "-P0Y0M"),
    ("Duration", "P0D"),
    ("Duration", "P1DT0S"),
    ("Duration", "P0Y1D"),
    ("Duration", "PT1H0M"),
    ("Duration", "PT1M0.0S"),
    ("Duration", "P1DT0.00S"),
    ("Duration", "P1Y0W"),
    ("Duration", "PT0H1S"),
    ("Duration", "PT0M0S"),
    ("YearMonth", "2026-13"),
    ("YearMonth", "2026-1"),
    ("TimeZone", "europe lisbon"),
    ("TimeZone", "/Lisbon"),
];

#[test]
fn accepts() {
    for (ty, text) in VALID {
        assert_eq!(check(ty, text), Ok(()), "{ty} {text}");
    }
}

#[test]
fn rejects() {
    for (ty, text) in INVALID {
        let got = check(ty, text).expect_err(&format!("accepted {ty} {text}"));
        assert!(got.contains(&format!(" is not a valid {ty}: ")), "{ty} {text}: {got}");
    }
}

/// The message is the rule's: a condition's own, else its `is`'s.
#[test]
fn the_messages_are_the_rules() {
    let why = |ty: &str, text: &str| check(ty, text).unwrap_err().split_once(": ").unwrap().1.to_owned();
    assert_eq!(why("Date", "2026-02-30"), "the month has no such day");
    assert_eq!(why("Date", "20261109"), "not a date YYYY-MM-DD (month 01-12, day 01-31)");
    assert_eq!(why("Instant", "2026-11-09T14:30:00-00:00"), "the offset zero is Z or +00:00, not -00:00");
    assert_eq!(why("TimeZone", "Z"), "Z is the offset letter, not a zone name");
    assert_eq!(why("Duration", "PT"), "a duration has at least one component");
}

/// The duration bounds are exact, whatever the number of digits.
#[test]
fn bounds() {
    for text in ["P4294967295Y", "PT9007199254740991S", "P104249991374D"] {
        assert_eq!(check("Duration", text), Ok(()), "{text}");
    }
    let nines = "9".repeat(400);
    let rejected = [
        ("Duration", "PT9007199254740992S".to_string()),
        ("Duration", format!("P{nines}Y")),
        ("Duration", format!("PT{nines}S")),
        ("TimeZone", "a".repeat(256)),
        ("TimeZone", "Europe//Lisbon".to_string()),
    ];
    for (ty, text) in rejected {
        assert!(check(ty, &text).is_err(), "accepted {ty} {text}");
    }
}

#[test]
fn decodes_through_the_tag() {
    use haus::{from_str, time::Date};
    assert_eq!(from_str::<Date>(r#"Date("2024-02-29")"#).unwrap().as_str(), "2024-02-29");
    let e = from_str::<Date>(r#"Date("2026-02-30")"#).unwrap_err().to_string();
    assert_eq!(e, r#"(Date)[0]: "2026-02-30" is not a valid Date: the month has no such day"#);
    assert!(from_str::<Date>(r#"Instant("2026-02-03T00:00:00Z")"#).is_err());
}
