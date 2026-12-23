"""R8: distinct default host types (`NewType` over `str` with strict constructors, and `uuid.UUID` for `std/uuid`)."""

from __future__ import annotations

from collections.abc import Callable
from typing import cast
from uuid import UUID

import pytest

import haus
from haus import Codec
from haus.schema import (
    Date,
    DateTime,
    Decimal,
    Duration,
    HausDecodeError,
    HausEncodeError,
    Instant,
    Nothing,
    Secret,
    Some,
    Tagged,
    Time,
    TimeZone,
    YearMonth,
    ZonedDateTime,
    compile_schema,
    make_date,
    make_date_time,
    make_decimal,
    make_duration,
    make_instant,
    make_time,
    make_time_zone,
    make_year_month,
    make_zoned_date_time,
)

# ── Decimal NewType & make_decimal ───────────────────────────


@pytest.mark.parametrize(
    "text",
    [
        "0",
        "-0",
        "0.0",
        "-0.0",
        "19.90",
        "19.9",
        "15e2",
        "1.5e3",
        "1e0",
        "1e-7",
        "0.0000001",
        "-1234567890.0987654321e-42",
    ],
)
def test_make_decimal_accepts_exact_normalized_spellings(text: str) -> None:
    d: Decimal = make_decimal(text)
    assert d == text
    assert type(d) is str


@pytest.mark.parametrize(
    "text",
    [
        "1E+05",
        "1E5",
        "1e+5",
        "1e05",
        "1e-0",
        "1_000",
        "0xFF",
        "0b101",
        "01",
        "-01",
        ".5",
        "1.",
        "+1",
        "",
        "NaN",
        "Infinity",
        " 1",
        "1 ",
        "1\n",
        "\u0661",
    ],
)
def test_make_decimal_rejects_non_normalized_or_invalid_spellings(text: str) -> None:
    with pytest.raises(ValueError, match="not a normalized haus Decimal literal"):
        make_decimal(text)


def test_make_decimal_rejects_non_str() -> None:
    for bad in (19.9, 1, None, b"1"):
        with pytest.raises(TypeError, match="expected a str"):
            make_decimal(cast("str", bad))


# ── std/time NewTypes & make_* constructors ──────────────────

TIME_VALID: list[tuple[Callable[[str], str], str]] = [
    (make_date, "2026-11-13"),
    (make_date, "0000-02-29"),
    (make_time, "14:30:00.250"),
    (make_time, "00:00:00"),
    (make_date_time, "2026-11-09T14:30:00"),
    (make_date_time, "2026-11-09T14:30:00.25"),
    (make_instant, "2026-11-09T14:30:00Z"),
    (make_instant, "2026-11-09T14:30:00+00:00"),
    (make_instant, "2026-11-09T14:30:00.5-23:59"),
    (make_zoned_date_time, "2027-03-29T10:00:00+01:00[Europe/Lisbon]"),
    (make_zoned_date_time, "2026-11-09T14:30:00Z[+01:00]"),
    (make_duration, "PT1H30M"),
    (make_duration, "PT0.000S"),
    (make_duration, "-P1Y2M3W4DT5H6M7.5S"),
    (make_year_month, "2026-11"),
    (make_year_month, "0000-01"),
    (make_time_zone, "Europe/Lisbon"),
    (make_time_zone, "+01:00"),
]

TIME_INVALID: list[tuple[Callable[[str], str], str]] = [
    (make_date, "2026-02-29"),
    (make_date, "2026-11-13\n"),
    (make_time, "14:30"),
    (make_time, "23:59:60"),
    (make_date_time, "2026-11-09 14:30:00"),
    (make_date_time, "2026-11-09T14:30:00Z"),
    (make_instant, "2026-11-09T14:30:00z"),
    (make_instant, "2026-11-09T14:30:00-00:00"),
    (make_zoned_date_time, "2027-03-29T10:00:00+01:00"),
    (make_zoned_date_time, "2027-03-29T10:00:00+01:00[Z]"),
    (make_duration, "PT"),
    (make_duration, "-PT0S"),
    (make_year_month, "2026-13"),
    (make_year_month, "2026-11-01"),
    (make_time_zone, "Z"),
    (make_time_zone, "-00:00"),
]


@pytest.mark.parametrize(("make", "text"), TIME_VALID)
def test_make_time_accepts_exact_spellings(make: Callable[[str], str], text: str) -> None:
    value = make(text)
    assert value == text
    assert type(value) is str


@pytest.mark.parametrize(("make", "text"), TIME_INVALID)
def test_make_time_rejects_invalid_spellings(make: Callable[[str], str], text: str) -> None:
    with pytest.raises(ValueError, match="is not a valid"):
        make(text)


def test_make_time_rejects_non_str() -> None:
    for make in (
        make_date,
        make_time,
        make_date_time,
        make_instant,
        make_zoned_date_time,
        make_duration,
        make_year_month,
        make_time_zone,
    ):
        with pytest.raises(TypeError, match="expected a str"):
            make(cast("str", 123))


def test_all_newtype_host_types_roundtrip_through_schema() -> None:
    s = compile_schema("""
        import std/time (Date, Time, DateTime, Instant, ZonedDateTime, Duration, YearMonth, TimeZone)
        type All = {
            dec: Decimal,
            d: Date,
            t: Time,
            dt: DateTime,
            inst: Instant,
            zdt: ZonedDateTime,
            dur: Duration,
            ym: YearMonth,
            tz: TimeZone,
        }
    """)
    dec: Decimal = make_decimal("19.90")
    d: Date = make_date("2026-11-13")
    t: Time = make_time("14:30:00.250")
    dt_: DateTime = make_date_time("2026-11-13T14:30:00")
    inst: Instant = make_instant("2026-11-13T14:30:00+00:00")
    zdt: ZonedDateTime = make_zoned_date_time("2027-03-29T10:00:00+01:00[Europe/Lisbon]")
    dur: Duration = make_duration("PT1H30M")
    ym: YearMonth = make_year_month("2026-11")
    tz: TimeZone = make_time_zone("Europe/Lisbon")
    record = {"dec": dec, "d": d, "t": t, "dt": dt_, "inst": inst, "zdt": zdt, "dur": dur, "ym": ym, "tz": tz}
    encoded = s.encode("All", record)
    assert s.decode("All", encoded) == record
    assert s["All"].from_json(s["All"].to_json(record)) == record


# ── std/uuid#Uuid as uuid.UUID ───────────────────────────────


def test_std_uuid_decodes_and_encodes_as_stdlib_uuid() -> None:
    s = haus.compile("""
        import std/uuid (Uuid)
        type Envelope = { id: Uuid, opt?: Maybe Uuid, secret?: Secret Uuid }
    """)
    raw = "0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57"
    u = UUID(raw)
    decoded = s.decode("Envelope", f'{{ id: Uuid("{raw}"), opt: Some(Uuid("{raw}")), secret: Uuid("{raw}") }}')
    assert type(decoded["id"]) is UUID and decoded["id"] == u
    assert decoded["opt"] == Some(u)
    assert isinstance(decoded["secret"], Secret) and decoded["secret"].expose() == u

    # Uppercase UUID input to Python's uuid.UUID still encodes to lowercase RFC 9562 text.
    upper = UUID(raw.upper())
    assert s["Envelope"].canonical({"id": upper, "opt": Nothing()}) == f'{{id:Uuid("{raw}"),opt:None}}'

    # Schema-based JSON: std/uuid#Uuid is a bare JSON string (§16.3), and Maybe Uuid uses null.
    json_text = s["Envelope"].to_json({"id": upper, "opt": Nothing()})
    assert json_text == f'{{"id":"{raw}","opt":null}}'
    assert s["Envelope"].from_json(json_text) == {"id": u, "opt": Nothing()}

    # Non-UUID values are rejected on encode.
    for bad in (raw, Tagged("Uuid", (raw,)), 42):
        with pytest.raises(HausEncodeError) as e:
            s.encode("Envelope", {"id": bad})
        assert (e.value.code, e.value.path) == ("cannot-encode", ("id",))


def test_std_uuid_codec_receives_uuid_and_rules_still_run() -> None:
    s = haus.compile("import std/uuid (Uuid)\ntype T = { id: Uuid }")
    as_hex = Codec("std/uuid#Uuid", lambda u: cast("UUID", u).hex, lambda h: UUID(hex=h))
    coded = s.with_codec(as_hex)
    raw = "0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57"
    assert coded.decode("T", f'{{ id: Uuid("{raw}") }}') == {"id": raw.replace("-", "")}
    assert coded["T"].canonical({"id": raw.replace("-", "")}) == f'{{id:Uuid("{raw}")}}'
    # Uppercase in haus input is still rejected by std/uuid#Uuid's rule before the codec runs.
    with pytest.raises(HausDecodeError) as e:
        coded.decode("T", f'{{ id: Uuid("{raw.upper()}") }}')
    assert (e.value.code, e.value.path, e.value.type) == ("rule-rejected", ("id",), "std/uuid#Uuid")


def test_outer_rule_destructuring_std_uuid() -> None:
    """An outer rule that destructures `Uuid(s)` sees the UUID text even though `Uuid` decodes to `uuid.UUID`."""
    s = haus.compile("""
        import std/uuid (Uuid)
        chars hex = digit | "a".."f" | "-"
        type V7 = closed < V7 Uuid >
          by "version 7 UUID"
          where V7(Uuid(s)): s is hex*14 "7" hex*21 otherwise "not a v7 UUID"
          ok  V7(Uuid("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57"))
          bad V7(Uuid("0190c7a8-5b6e-4d3f-9a41-6c2e8f1b0d57"))
    """)
    v7 = "0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57"
    v4 = "0190c7a8-5b6e-4d3f-9a41-6c2e8f1b0d57"
    assert s.decode("V7", f'V7(Uuid("{v7}"))') == Tagged("V7", (UUID(v7),))
    assert s["V7"].to_json(Tagged("V7", (UUID(v7),))) == f'{{"_tag":"V7","value":"{v7}"}}'
    assert s["V7"].from_json(f'{{"_tag":"V7","value":"{v7}"}}') == Tagged("V7", (UUID(v7),))
    with pytest.raises(HausDecodeError) as e:
        s.decode("V7", f'V7(Uuid("{v4}"))')
    assert (e.value.code, e.value.reason) == ("rule-rejected", "not a v7 UUID")
    with pytest.raises(HausDecodeError) as e:
        s["V7"].from_json(f'{{"_tag":"V7","value":"{v4}"}}')
    assert (e.value.code, e.value.reason) == ("rule-rejected", "not a v7 UUID")
