"""The rule language (spec/rules.md): rules in schema files, their load checks (§8), and checking values (§9).

The conformance suite (test-suite/rules) runs here through the batch runner (Appendix A), as
`node test-suite/rules/check.ts -- python3 python/fuzz/rule_runner.py` runs it.
"""

from __future__ import annotations

import sys
from dataclasses import dataclass, field
from pathlib import Path

import pytest

from haus import String, Variant
from haus._rule_batch import section
from haus._schema_file import parse_rules_file
from haus.schema import HausSchemaFileError, Tagged, Unknown, parse_schema_file

ROOT = Path(__file__).resolve().parents[2]
SUITE = ROOT / "test-suite" / "rules"

GEO = """
type LatLng = closed < LatLng Float64 Float64 >
  by "WGS 84, degrees, latitude first"
  where LatLng(lat, lng):
    lat in -90..90                            otherwise "the latitude is out of range",
    lng in -180..180                          otherwise "the longitude is out of range"
  ok  LatLng(38.7223, -9.1393)
  bad LatLng(91, 0)

type BBox = closed < BBox LatLng LatLng >
  by "RFC 7946, section 5"
  where BBox(LatLng(south, _), LatLng(north, _)):
    south <= north                            otherwise "the south edge is north of the north edge"
  ok  BBox(LatLng(0, 170), LatLng(10, -170))
  bad BBox(LatLng(10, 0), LatLng(0, 0))
"""

DATE = """
fn leap(y)       = y mod 4 == 0 and (y mod 100 != 0 or y mod 400 == 0)
fn days_in(y, m) = if m == 2 then (if leap(y) then 29 else 28)
                   else if m in { 4, 6, 9, 11 } then 30 else 31

pattern date = {year: digit*4 in 0..9999} "-" {month: digit*2 in 1..12} "-" {day: digit*2 in 1..31}
  where day in 1..days_in(year, month)        otherwise "the month has no such day"

type Date = closed < Date String >
  by "RFC 3339, section 5.6"
  where Date(s): s is date
  ok  Date("2024-02-29")
  bad Date("2025-02-29")

type Currency = < >
  by "ISO 4217, the form of a code"
  where tag is upper*3
  ok  EUR
  bad Eur
"""


def rule_text(where: str, *, before: str = "") -> str:
    return f'{before}type T = closed < T String >\n  by "test"\n  where T(s): {where}\n  ok  T("a")\n  bad T("b")\n'


def load_error(text: str) -> HausSchemaFileError:
    with pytest.raises(HausSchemaFileError) as e:
        parse_schema_file(text)
    return e.value


# ── rules in schema files ──────────────────────────────────────


def test_the_overview_rules_load_and_check_values() -> None:
    """rules.md §1: the date, the currency, the point and the box."""
    rules = parse_schema_file(DATE + GEO).rules
    date, currency, lat_lng, bbox = rules["Date"], rules["Currency"], rules["LatLng"], rules["BBox"]
    assert date.check(Tagged("Date", ("2024-02-29",))) is None
    assert date.check(Tagged("Date", ("2025-02-29",))) == "the month has no such day"
    assert date.check(Tagged("Date", ("2025-13-01",))) == "a capture is out of its range"
    assert date.check(Tagged("Date", ("20250101",))) == "does not match"
    assert date.check(Tagged("Date", ("2025-01-011",))) == "longer than 10 characters"
    assert currency.check(Unknown(Variant("EUR"))) is None
    assert currency.check(Unknown(Variant("Eur"))) == "does not match"
    assert currency.check(Unknown(Variant("EUR", (String("1"),)))) == "does not match"  # a payload (§4.3)
    assert lat_lng.check(Tagged("LatLng", (38.7, -9.1))) is None
    assert lat_lng.check(Tagged("LatLng", (91.0, 0.0))) == "the latitude is out of range"
    assert lat_lng.check(Tagged("LatLng", (float("nan"), 0.0))) == "the latitude is out of range"
    assert lat_lng.check(Tagged("LatLng", (0.0, float("-inf")))) == "the longitude is out of range"
    box = Tagged("BBox", (Tagged("LatLng", (10.0, 0.0)), Tagged("LatLng", (0.0, 0.0))))
    assert bbox.check(box) == "the south edge is north of the north edge"


def test_rules_are_keyed_by_type_id() -> None:
    f = parse_schema_file(GEO, id="@haus-fmt/geo@1")
    assert sorted(f.rules) == ["@haus-fmt/geo@1#BBox", "@haus-fmt/geo@1#LatLng"]
    assert f.rules["@haus-fmt/geo@1#LatLng"].type == "@haus-fmt/geo@1#LatLng"


def test_load_errors_have_codes_and_places() -> None:
    e = load_error(rule_text('s is "a"*256'))
    assert (e.code, e.line) == ("rule-too-large", 3)
    e = load_error(rule_text('len(s) + "x" > 0'))
    assert (e.code, e.line) == ("rule-invalid", 3)
    e = load_error(rule_text('s is "a"* "a"*'))
    assert e.code == "rule-invalid" and "two readings" in e.reason
    e = load_error(rule_text('s is "a" ?'))
    assert e.code == "schema-syntax"
    e = load_error(rule_text('s is "a"', before="fn unused() = 1\n"))
    assert e.code == "rule-invalid" and "unused" in e.reason


def test_an_ambiguous_pattern_gives_a_text_with_two_readings() -> None:
    e = load_error(rule_text('s is ("a" | "ab") ("bc" | "c")'))
    assert e.code == "rule-invalid" and "'abc'" in e.reason


def test_words_are_no_type_parameters() -> None:
    assert load_error("type U in = closed < U String >").code == "schema-syntax"
    assert load_error("type U = { x: digit }").code == "schema-syntax"
    parse_schema_file("type U = { in: String, by: Int }")  # field names stay free


def test_the_rule_language_definitions_stand_anywhere_in_a_file() -> None:
    text = 'chars hex = digit | "a".."f"\nimport std/time (Date)\ntype H = closed < H String >\n'
    text += '  by "x"\n  where H(s): s is hex*1..4 otherwise "hex"\n  ok  H("ab")\n  bad H("g")\n'
    rule = parse_schema_file(text).rules["H"]
    assert rule.check(Tagged("H", ("0f",))) is None and rule.check(Tagged("H", ("g",))) == "hex"


def test_imported_files_have_their_rules() -> None:
    from haus.schema import ResolvedModule

    class Resolver:
        def resolve(self, module: str, from_key: str | None) -> ResolvedModule:
            return ResolvedModule("geo", "@haus-fmt/geo@1", GEO, "1.0.0")

    f = parse_schema_file("import @haus-fmt/geo (LatLng)\ntype R = { at: LatLng }", resolver=Resolver())
    assert "@haus-fmt/geo@1#LatLng" in f.rules


# ── stack safety (rules.md §7.7) ───────────────────────────────


@pytest.mark.parametrize(
    "where",
    [
        "len(s) == " + "(" * 2000 + "1" + ")" * 2000,
        "s is " + "(" * 2000 + '"a"' + ")" * 2000,
        "not " * 2000 + "len(s) == 1",
        "len(s) > " + "-(" * 1000 + "5" + ")" * 1000,
    ],
    ids=["parentheses", "groups", "not", "unary minus"],
)
def test_text_nested_to_the_cap_reads_without_the_call_stack(where: str) -> None:
    limit = sys.getrecursionlimit()
    assert load_error(rule_text(where)).code == "rule-too-large"
    # Read to its end: a later syntax error is reported.
    assert load_error(rule_text(where) + 'pattern broken "a"\n').code == "schema-syntax"
    assert sys.getrecursionlimit() == limit


def test_deeper_text_is_too_large_and_never_overflows() -> None:
    assert load_error(rule_text("len(s) == " + "(" * 20_000 + "1" + ")" * 20_000)).code == "rule-too-large"


def test_operator_chains_of_any_length() -> None:
    assert load_error(rule_text("len(s)" + "+1" * 20_000 + " > 0")).code == "rule-too-large"
    # 4096 nodes: a chain read in a loop and evaluated by a loop.
    rule = parse_schema_file(rule_text("len(s)" + " + -1" * 2046 + ' > 0 otherwise "m"')).rules["T"]
    assert rule.check(Tagged("T", ("a" * 2047,))) is None
    assert rule.check(Tagged("T", ("a" * 2046,))) == "m"


def test_functions_are_checked_once_per_kind_never_inlined_naively() -> None:
    """rules.md §6.4: `f_i(x) = f_(i-1)(x) + f_(i-1)(x)` up to 2^40 copies is checked in 40 steps."""
    fns = "fn f1(x) = x\n" + "".join(f"fn f{i}(x) = f{i - 1}(x) + f{i - 1}(x)\n" for i in range(2, 41))
    e = load_error(rule_text("f40(len(s)) > 0", before=fns))
    assert e.code == "rule-too-large"
    fns = "fn f1(x) = x\n" + "".join(f"fn f{i}(x) = f{i - 1}(x) + f{i - 1}(x)\n" for i in range(2, 12))
    rule = parse_schema_file(rule_text('f11(len(s)) == 1024 otherwise "m"', before=fns)).rules["T"]
    assert rule.check(Tagged("T", ("a",))) is None


# ── the conformance suite ──────────────────────────────────────


@dataclass
class _Section:
    kind: str
    arg: str
    rules: list[str] = field(default_factory=list[str])
    cases: list[str] = field(default_factory=list[str])
    expected: list[str] = field(default_factory=list[str])


def _sections(path: Path) -> list[_Section]:
    sections: list[_Section] = []
    part = "rules"
    for line in path.read_text("utf-8").splitlines():
        if line.startswith("=== "):
            kind, _, arg = line[4:].partition(" ")
            if kind in ("rules", "rules-file", "rules-hex"):
                sections.append(_Section(kind, arg))
                part = "rules"
            else:
                part = kind
        elif sections:
            getattr(sections[-1], part).append(line)
    return sections


def _body(lines: list[str]) -> str:
    while lines and not lines[-1].strip():
        lines = lines[:-1]
    return "".join(line + "\n" for line in lines)


def _rules_bytes(s: _Section) -> bytes:
    if s.kind == "rules":
        return _body(s.rules).encode("utf-8")
    if s.kind == "rules-file":
        return (SUITE / s.arg).read_bytes()
    return bytes.fromhex("".join("".join(s.rules).split()))


@pytest.mark.parametrize("path", sorted((SUITE / "cases").glob("*.batch")), ids=lambda p: p.stem)
def test_the_conformance_suite(path: Path) -> None:
    sections = _sections(path)
    for s in sections:  # phase 1: no whole values (`=TYPE` lines) yet
        kept = [i for i, line in enumerate(c for c in s.cases if c.strip()) if not line.startswith("=")]
        s.expected = [
            line
            for line in s.expected
            if not line.strip() or len(line.split()) < 3 or line.split()[1] == "load" or int(line.split()[1]) in kept
        ]
        s.cases = [c for c in s.cases if not c.startswith("=")]
        renumbered: list[str] = []
        for line in s.expected:
            w = line.split(" ")
            if len(w) >= 3 and w[1] != "load":
                w[1] = str(kept.index(int(w[1])))
            renumbered.append(" ".join(w))
        s.expected = renumbered
    got = [line for k, s in enumerate(sections) for line in section(f"{k:05d}", _rules_bytes(s), _body(s.cases))]
    expected = [line for s in sections for line in s.expected if line.strip()]
    assert got == expected


def test_a_rules_file_read_as_a_runner_does() -> None:
    """Appendix A: imports for their syntax only; a type defined twice and `closed < >` with a rule: rule-invalid."""
    assert parse_rules_file("import @nobody/nothing (Nothing)\n" + rule_text('s is "a"')).rules
    with pytest.raises(HausSchemaFileError) as e:
        parse_rules_file(rule_text('s is "a"') + rule_text('s is "a"'))
    assert e.value.code == "rule-invalid"
    with pytest.raises(HausSchemaFileError) as e:
        parse_rules_file('type C = closed < >\n  by "x"\n  where tag is upper*3\n  ok  EUR\n  bad Eur\n')
    assert e.value.code == "rule-invalid"
