"""std/time (spec/std/time.schema.haus, spec/std/time.md): the rules row by row, as in the Lean model
(spec/lean/Haus/Time/Check.lean) and the TypeScript tests, through the rule engine, which checks the module's
rules as written (rules.md §9.6): a string a rule rejects is `invalid-time` at the string (core §15)."""

from __future__ import annotations

from pathlib import Path

import pytest

import haus
from haus import Record, String, Variant
from haus._std import STD_TIME_TYPES
from haus.schema import HausDecodeError

SUITE = Path(__file__).resolve().parents[2] / "test-suite"
TIME = haus.compile(
    f"import std/time ({', '.join(STD_TIME_TYPES)})\n" + "".join(f"type A{t} = {t}\n" for t in STD_TIME_TYPES)
)


def check(type_name: str, text: str) -> str | None:
    """Why `text` is no value of the std/time type `type_name` (`invalid-time`, at the string), or None."""
    try:
        TIME.decode(f"A{type_name}", Variant(type_name, (String(text),)))
    except HausDecodeError as e:
        assert (e.code, e.path) == ("invalid-time", (0,)), e
        return e.reason
    return None


VALID: list[tuple[str, str]] = [
    # Types
    ("Date", "2026-11-09"),
    ("Time", "14:30:00.250"),
    ("DateTime", "2026-11-09T14:30:00"),
    ("Instant", "2026-11-09T14:30:00Z"),
    ("ZonedDateTime", "2027-03-29T10:00:00+01:00[Europe/Lisbon]"),
    ("Duration", "PT1H30M"),
    ("YearMonth", "2026-11"),
    ("TimeZone", "Europe/Lisbon"),
    ("TimeZone", "+01:00"),
    # Year, day
    ("Date", "0000-01-01"),
    ("Date", "9999-12-31"),
    ("Date", "2024-02-29"),
    ("Date", "2000-02-29"),
    ("Date", "0000-02-29"),
    ("Date", "2026-01-31"),
    ("Date", "2026-04-30"),
    # Times
    ("Time", "00:00:00"),
    ("Time", "23:59:59"),
    ("Time", "23:59:59.999999999"),
    ("Time", "12:00:00.123456789"),
    ("DateTime", "2026-11-09T14:30:00.25"),
    # Offsets
    ("Instant", "2026-11-09T14:30:00+01:00"),
    ("Instant", "2026-11-09T14:30:00+00:00"),
    ("Instant", "2026-11-09T14:30:00-23:59"),
    ("Instant", "2026-11-09T14:30:00.5-23:59"),
    # Zones: syntax only, never looked up; the offset needn't match the zone
    ("ZonedDateTime", "2027-03-29T10:00:00+01:00[Europe/Atlantis]"),
    ("ZonedDateTime", "2027-03-29T10:00:00+05:00[Europe/Lisbon]"),
    ("ZonedDateTime", "2026-11-09T14:30:00Z[+01:00]"),
    ("ZonedDateTime", "2026-11-09T14:30:00-05:00[America/Port-au-Prince]"),
    ("TimeZone", "UTC"),
    ("TimeZone", "Europe/Z"),
    ("TimeZone", "zulu"),
    ("TimeZone", "Zulu"),
    ("ZonedDateTime", "2026-11-09T14:30:00Z[Zulu]"),
    ("TimeZone", "Etc/GMT+1"),
    ("TimeZone", "Etc/GMT+5"),
    ("TimeZone", "-03:30"),
    ("TimeZone", "America/Argentina/Buenos_Aires"),
    ("TimeZone", "a/..."),
    ("TimeZone", "a/.x"),
    ("TimeZone", "a" * 255),
    # Durations
    ("Duration", "PT30S"),
    ("Duration", "P1M"),
    ("Duration", "PT1M"),
    ("Duration", "P1Y2M3W4DT5H6M7.5S"),
    ("Duration", "-P1Y2M3W4DT5H6M7.5S"),
    ("Duration", "-PT1H"),
    ("Duration", "PT0S"),
    ("Duration", "PT0.000S"),
    ("Duration", "P1DT0.5S"),
    ("Duration", "PT0.5S"),
    ("Duration", "PT0.05S"),
    ("Duration", "PT1.5S"),
    ("Duration", "-PT0.001S"),
    ("Duration", "-P10D"),
    ("Duration", "P4294967295Y"),
    ("Duration", "P4294967295M"),
    ("Duration", "P4294967295W"),
    ("Duration", "PT9007199254740991S"),
    ("Duration", "PT9007199254740991.999999999S"),
    ("Duration", "P104249991374D"),
    ("Duration", "P104249991374DT27391S"),
    ("Duration", "P104249991374DT27391.999999999S"),
    ("Duration", "PT150119987579016M"),
    ("Duration", "PT2501999792983H"),
]

INVALID: list[tuple[str, str]] = [
    # Z is the offset letter, not a zone name, in either case
    ("TimeZone", "Z"),
    ("ZonedDateTime", "2026-11-09T14:30:00Z[Z]"),
    ("ZonedDateTime", "2026-11-09T14:30:00+00:00[Z]"),
    ("TimeZone", "z"),
    ("ZonedDateTime", "2026-11-09T14:30:00Z[z]"),
    ("ZonedDateTime", "2026-11-09T14:30:00+01:00[z]"),
    # Year
    ("Date", "+12026-11-09"),
    ("Date", "-0001-01-01"),
    ("Date", "12026-11-09"),
    # Day: the proleptic Gregorian calendar
    ("Date", "2026-02-29"),
    ("Date", "1900-02-29"),
    ("Date", "2100-02-29"),
    ("Date", "2024-02-30"),
    ("Date", "2026-02-30"),
    ("Date", "2026-04-31"),
    ("Date", "2026-06-31"),
    ("Date", "2026-09-31"),
    ("Date", "2026-11-31"),
    ("Date", "2026-01-32"),
    ("Date", "2026-01-00"),
    # Month
    ("Date", "2026-13-01"),
    ("Date", "2026-00-10"),
    ("YearMonth", "2026-13"),
    ("YearMonth", "2026-00"),
    ("YearMonth", "2026-1"),
    ("YearMonth", "2026-11-01"),
    # Hour, minute, second
    ("Time", "14:30"),
    ("Time", "24:00:00"),
    ("Time", "25:00:00"),
    ("Time", "12:60:00"),
    ("Time", "12:00:61"),
    ("Time", "1:00:00"),
    # Leap seconds
    ("Time", "23:59:60"),
    ("Instant", "2016-12-31T23:59:60Z"),
    # Fraction
    ("Time", "12:00:00.1234567890"),
    ("Time", "12:00:00."),
    ("Time", "12:00:00,5"),
    ("Time", "12:00.5:00"),
    ("Duration", "PT1.5H"),
    ("Duration", "PT1.5M"),
    ("Duration", "P1.5D"),
    ("Duration", "PT1.1234567890S"),
    ("Duration", "PT1.S"),
    # Separators
    ("DateTime", "2026-11-09t14:30:00"),
    ("DateTime", "2026-11-09 14:30:00"),
    ("DateTime", "2026-11-09T14:30:00Z"),
    ("Instant", "2026-11-09T14:30:00z"),
    # Offset
    ("Instant", "2026-11-09T14:30:00"),
    ("Instant", "2026-11-09T14:30:00-00:00"),
    ("Instant", "2026-11-09T14:30:00+24:00"),
    ("Instant", "2026-11-09T14:30:00+01:60"),
    ("Instant", "2026-11-09T14:30:00+0100"),
    ("Instant", "2026-11-09T14:30:00+01"),
    # Zone
    ("ZonedDateTime", "2027-03-29T10:00:00+01:00[!Europe/Lisbon]"),
    ("ZonedDateTime", "2027-03-29T10:00:00+01:00[Europe/../etc]"),
    ("ZonedDateTime", "2027-03-29T10:00:00+01:00[Europe//Lisbon]"),
    ("ZonedDateTime", "2027-03-29T10:00:00+01:00[]"),
    ("ZonedDateTime", "2027-03-29T10:00:00+01:00[-00:00]"),
    ("TimeZone", "Europe/../etc"),
    ("TimeZone", "./x"),
    ("TimeZone", "Europe//Lisbon"),
    ("TimeZone", "Europe/"),
    ("TimeZone", "/Lisbon"),
    ("TimeZone", "1Europe"),
    ("TimeZone", "_Europe"),
    ("TimeZone", ""),
    ("TimeZone", "europe lisbon"),
    ("TimeZone", "Europe/Zürich"),
    ("TimeZone", "Europe/Lisbon\n"),
    ("TimeZone", "-00:00"),
    ("TimeZone", "+24:00"),
    ("TimeZone", "+0100"),
    ("TimeZone", "a" * 256),
    # RFC 9557 tags: exactly one zone
    ("ZonedDateTime", "2027-03-29T10:00:00+01:00[Europe/Lisbon][u-ca=iso8601]"),
    ("ZonedDateTime", "2027-03-29T10:00:00+01:00"),
    ("ZonedDateTime", "2027-03-29T10:00:00[Europe/Lisbon]"),
    # Duration
    ("Duration", "P"),
    ("Duration", "PT"),
    ("Duration", "-P"),
    ("Duration", "P1DT"),
    ("Duration", "+PT1H"),
    ("Duration", "p1d"),
    ("Duration", "pt1h"),
    ("Duration", "PT1M1H"),
    ("Duration", "P1D1Y"),
    ("Duration", "P1H"),
    ("Duration", "--P1D"),
    ("Duration", "P01D"),
    ("Duration", "PT00S"),
    ("Duration", "PT01.5S"),
    ("Duration", "P0D"),
    ("Duration", "P1DT0S"),
    ("Duration", "P0Y1D"),
    ("Duration", "P1Y0W"),
    ("Duration", "PT1H0M"),
    ("Duration", "PT0H1S"),
    ("Duration", "PT0M0S"),
    ("Duration", "PT1M0.0S"),
    ("Duration", "P1DT0.00S"),
    ("Duration", "-P0D"),
    ("Duration", "-P0Y0M"),
    ("Duration", "-PT0S"),
    ("Duration", "-PT0.000S"),
    ("Duration", "P4294967296Y"),
    ("Duration", "P4294967296M"),
    ("Duration", "P4294967296W"),
    ("Duration", "PT9007199254740992S"),
    ("Duration", "P104249991375D"),
    ("Duration", "P104249991374DT27392S"),
    ("Duration", "PT150119987579017M"),
    ("Duration", "PT2501999792984H"),
    ("Duration", "P" + "9" * 400 + "Y"),
    ("Duration", "PT" + "9" * 400 + "S"),
    ("Duration", "PT" + "9" * 5000 + "S"),
    # Other ISO 8601 forms
    ("Date", "2026-W45-1"),
    ("Date", "2026-313"),
    ("Date", "20261109"),
    ("Duration", "R5/PT1H"),
    ("Instant", "2026-11-09T14:30:00Z/2026-11-10T14:30:00Z"),
    # Only ASCII digits
    ("Date", "\u0662\u0660\u0662\u0666-11-09"),
    ("Time", "14:30:0\u0660"),
    ("Duration", "PT\u0661S"),
    # The whole string: no trailing newline
    ("Date", "2026-11-09\n"),
    ("Duration", "PT1S\n"),
]


def test_types() -> None:
    assert STD_TIME_TYPES == (
        "Date",
        "Time",
        "DateTime",
        "Instant",
        "ZonedDateTime",
        "Duration",
        "YearMonth",
        "TimeZone",
    )
    with pytest.raises(KeyError):
        TIME["AMoney"]


@pytest.mark.parametrize(("type_name", "text"), VALID)
def test_accepts(type_name: str, text: str) -> None:
    assert check(type_name, text) is None


@pytest.mark.parametrize(("type_name", "text"), INVALID)
def test_rejects(type_name: str, text: str) -> None:
    assert check(type_name, text) is not None


def test_messages() -> None:
    """The text, the type, and the message of the rule that rejects it."""
    assert check("Date", "2026-02-29") == '"2026-02-29" is not a valid Date: the month has no such day'
    assert check("Time", "14:30") == '"14:30" is not a valid Time: not a time hh:mm:ss[.f] (hour 00-23, no leap second)'
    assert check("Instant", "2026-11-09T14:30:00-00:00") == (
        '"2026-11-09T14:30:00-00:00" is not a valid Instant: the offset zero is Z or +00:00, not -00:00'
    )


def test_leap_years() -> None:
    for year in range(10000):
        leap = year % 4 == 0 and (year % 100 != 0 or year % 400 == 0)
        assert (check("Date", f"{year:04}-02-29") is None) == leap


def test_month_lengths() -> None:
    lengths = [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
    for month, days in enumerate(lengths, 1):
        assert check("Date", f"2026-{month:02}-{days:02}") is None
        assert check("Date", f"2026-{month:02}-{days + 1:02}") is not None


# The std/time types of test-suite/schema/builtins.schema.haus.
SUITE_TYPES = {"Day": "Date", "At": "Instant", "Span": "Duration"}


def suite_time_cases() -> list[tuple[str, str, bool]]:
    """The cases of builtins.cases.haus with a std/time type whose input is the
    type's tag around one string: the ones the profile decides."""
    out: list[tuple[str, str, bool]] = []
    for case in haus.parse_all((SUITE / "schema" / "builtins.cases.haus").read_text("utf-8")):
        assert isinstance(case, Variant)
        match case:
            case Variant(outcome, (Record({"type": String(t), "input": Variant(tag, (String(text),))}),)) if (
                SUITE_TYPES.get(t) == tag
            ):
                out.append((tag, text, outcome == "Ok"))
            case _:
                pass
    return out


SUITE_CASES = suite_time_cases()


def test_suite_has_time_cases() -> None:
    assert len(SUITE_CASES) >= 10


@pytest.mark.parametrize(("type_name", "text", "ok"), SUITE_CASES)
def test_suite(type_name: str, text: str, ok: bool) -> None:
    assert (check(type_name, text) is None) == ok
