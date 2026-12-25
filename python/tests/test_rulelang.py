"""The rule language (spec/rules.md): rules in schema files, their load checks (§8), and checking values (§9).

The conformance suite (test-suite/rules) runs here through the batch runner (Appendix A), as
`node test-suite/rules/check.ts -- python3 python/fuzz/rule_runner.py` runs it.
"""

from __future__ import annotations

import random
import sys
import time
from collections.abc import Callable
from dataclasses import dataclass, field
from pathlib import Path

import pytest

from haus import Codec, Limits, String, Variant, canonical
from haus._rule_batch import section
from haus._schema_file import parse_rules_file
from haus.schema import (
    HausDecodeError,
    HausEncodeError,
    HausSchemaFileError,
    Tagged,
    Unknown,
    from_schema_file,
    parse_schema_file,
)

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


# ── rules on the decode paths (rules.md §9.1, §9.5) ────────────

APP = GEO + "\ntype Trip = { from: LatLng, to: LatLng, note?: Secret LatLng, box?: BBox }\n"


def decode_error(run: Callable[[], object]) -> HausDecodeError:
    with pytest.raises(HausDecodeError) as e:
        run()
    return e.value


def test_a_rule_rejects_at_the_value_s_place_with_the_type_and_the_message() -> None:
    s = from_schema_file(parse_schema_file(APP, id="app"))
    trip = s["Trip"]
    assert trip.parse("{ from: LatLng(0, 0), to: LatLng(1, 1) }")["to"] == Tagged("LatLng", (1.0, 1.0))
    e = decode_error(lambda: trip.parse("{ from: LatLng(0, 0), to: LatLng(91, 0) }"))
    assert (e.code, e.path, e.type, e.reason) == (
        "rule-rejected",
        ("to",),
        "app#LatLng",
        "the latitude is out of range",
    )
    assert e.to_json()["type"] == "app#LatLng" and e.to_json()["path"] == "$.to"
    # The parts first (inside out): the box's corner, then the box.
    box = "{ from: LatLng(0, 0), to: LatLng(1, 1), box: BBox(LatLng(0, 0), LatLng(91, 1)) }"
    e = decode_error(lambda: trip.parse(box))
    assert (e.path, e.type) == (("box", 1), "app#LatLng")
    box = "{ from: LatLng(0, 0), to: LatLng(1, 1), box: BBox(LatLng(9, 0), LatLng(1, 1)) }"
    e = decode_error(lambda: trip.parse(box))
    assert (e.path, e.type, e.reason) == (("box",), "app#BBox", "the south edge is north of the north edge")
    # A value whose shape fails is not checked by its rule.
    assert decode_error(lambda: trip.parse('{ from: LatLng(91, "x"), to: LatLng(1, 1) }')).code == "type-mismatch"


def test_inside_a_secret_a_rule_is_invalid_secret() -> None:
    trip = from_schema_file(parse_schema_file(APP))["Trip"]
    e = decode_error(lambda: trip.parse("{ from: LatLng(0, 0), to: LatLng(1, 1), note: LatLng(91, 0) }"))
    assert (e.code, e.path, e.type) == ("invalid-secret", ("note",), None)
    assert "91" not in str(e)


def test_rules_in_schema_based_json() -> None:
    trip = from_schema_file(parse_schema_file(APP))["Trip"]
    ok = '{"from": {"_tag": "LatLng", "values": [0, 0]}, "to": {"_tag": "LatLng", "values": [1, 1]}}'
    assert trip.from_json(ok)["from"] == Tagged("LatLng", (0.0, 0.0))
    bad = ok.replace("[1, 1]", "[1, 181]")
    e = decode_error(lambda: trip.from_json(bad))
    assert (e.code, e.path, e.reason) == ("rule-rejected", ("to",), "the longitude is out of range")
    e = decode_error(lambda: list(trip.from_json_lines(ok + "\n" + bad + "\n")))
    assert (e.code, e.path) == ("rule-rejected", (1, "to"))


def test_encoding_a_value_the_rule_rejects_is_cannot_encode() -> None:
    trip = from_schema_file(parse_schema_file(APP))["Trip"]
    with pytest.raises(HausEncodeError) as e:
        trip.encode({"from": Tagged("LatLng", (0.0, 0.0)), "to": Tagged("LatLng", (99.0, 0.0))})
    assert (e.value.code, e.value.path) == ("cannot-encode", ("to",))


def test_the_rule_runs_before_the_codec_on_the_value_the_shape_decoded() -> None:
    seen: list[object] = []

    def to_pair(x: Tagged) -> tuple[object, ...]:
        seen.append(x)
        assert isinstance(x.payload, tuple)
        return x.payload

    s = from_schema_file(parse_schema_file(APP), codecs=[Codec("LatLng", to_pair, lambda p: Tagged("LatLng", p))])
    box = s["BBox"]
    assert box.parse("BBox(LatLng(0, 0), LatLng(1, 1))") == Tagged("BBox", ((0.0, 0.0), (1.0, 1.0)))
    # The box's rule sees the corners as the shape decoded them, not as the codec made them.
    e = decode_error(lambda: box.parse("BBox(LatLng(5, 0), LatLng(1, 1))"))
    assert (e.code, e.type) == ("rule-rejected", "BBox")
    seen.clear()
    assert decode_error(lambda: s["LatLng"].parse("LatLng(91, 0)")).code == "rule-rejected"
    assert seen == []  # a rejected value never reaches the codec


NODE = """
type Node = closed < Node Int64 (Array Node) >
  by "test"
  where Node(n, _):
    n >= 0                                    otherwise "negative"
  ok  Node(1, [])
  bad Node(-1, [])
"""

DEEP = Limits(max_depth=512)


def same(n: int) -> int:
    """A host value for Int64 without a codec: the number itself."""
    return n


def node_chain(depth: int, leaves: list[int], host: Callable[[int], int] = same) -> Tagged:
    """`depth` Nodes nested in each other, the innermost holding a leaf Node for each of `leaves`; each Int64
    as `host` makes it."""
    x = Tagged("Node", (host(1), tuple(Tagged("Node", (host(n), ())) for n in leaves)))
    for _ in range(depth):
        x = Tagged("Node", (host(0), (x,)))
    return x


def negative(n: int) -> int:
    """A codec's host value for Int64 that a rule must not see: every number negative."""
    return -n - 1


def test_nested_ruled_types_are_decoded_for_their_rules_once() -> None:
    """core §7 "Work": with a codec set, a rule's value is decoded apart from the codecs' (and when encoding,
    the value written is decoded back for it). A ruled type inside another is decoded for its rule once, not
    again for every ruled type around it: a chain of 200 ruled Nodes over 500 more decodes, encodes, reads and
    writes JSON within 16 steps per value, the default decoding budget, as without a codec."""
    file = parse_schema_file(NODE)
    plain = from_schema_file(file)["Node"]
    coded = from_schema_file(file, codecs=[Codec("prelude#Int64", negative, negative)])["Node"]
    x = node_chain(200, [2] * 500)
    text, json = canonical(plain.encode(x, limits=DEEP)), plain.to_json(x, limits=DEEP)
    budget = 16 * 3 * (200 + 501) + 1024  # each Node: itself, its Int64 and its array
    # What each decodes is compared as it is encoded, which takes the codec's numbers back: `==` of nested
    # dataclasses recurses in Python itself, here past 3.11's limit of 1000.
    values = [coded.parse(text, limits=DEEP), coded.from_json(json, limits=DEEP), node_chain(200, [2] * 500, negative)]
    for s, v in ((plain, x), *((coded, y) for y in values)):
        assert canonical(s.encode(v, limits=DEEP, max_steps=budget)) == text
        assert s.to_json(v, limits=DEEP, max_steps=budget) == json


def test_a_rule_deep_inside_rejects_the_same_with_and_without_codecs() -> None:
    """The rules of nested ruled types (rules.md §9.1) reject at the same place, with or without a codec set:
    `rule-rejected` when decoding and reading JSON, `cannot-encode` when encoding and writing JSON."""
    file = parse_schema_file(NODE)
    plain = from_schema_file(file)["Node"]
    coded = from_schema_file(file, codecs=[Codec("prelude#Int64", negative, negative)])["Node"]
    good = node_chain(40, [2, 3])
    text, json = canonical(plain.encode(good, limits=DEEP)), plain.to_json(good, limits=DEEP)
    bad_text, bad_json = text.replace("Node(3,[])", "Node(-1,[])"), json.replace('"3"', '"-1"')
    paths = {"haus": (1, 0) * 40 + (1, 1), "json": ("values", 1, 0) * 40 + ("values", 1, 1)}
    for s in (plain, coded):
        for form, read, text_of in (("haus", s.parse, bad_text), ("json", s.from_json, bad_json)):
            e = decode_error(lambda: read(text_of, limits=DEEP))  # noqa: B023 (called at once)
            assert (e.code, e.path, e.type, e.reason) == ("rule-rejected", paths[form], "Node", "negative")
    # Host values whose second leaf encodes as Node(-1, []).
    for s, host in ((plain, same), (coded, negative)):
        x = node_chain(40, [2, -1], host)
        for form, write in (("haus", s.encode), ("json", s.to_json)):
            with pytest.raises(HausEncodeError) as raised:
                write(x, limits=DEEP)
            assert (raised.value.code, raised.value.path) == ("cannot-encode", paths[form])


def test_examples_are_checked_against_the_shape_not_run() -> None:
    assert parse_schema_file(rule_text('s is "a"').replace('ok  T("a")', 'ok  T("zzz")')).rules
    assert load_error(rule_text('s is "a"').replace('ok  T("a")', "ok  T(1)")).code == "rule-invalid"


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


def test_a_function_s_parameters_take_the_kinds_of_its_first_call() -> None:
    """rules.md §6.4: a later call with other kinds is rule-invalid; integer types are one kind."""
    assert load_error(rule_text('same(len(s), 3) and same(s, "abc")', before="fn same(a, b) = a == b\n")).code == (
        "rule-invalid"
    )
    assert load_error(rule_text("k(len(s)) and k(s)", before="fn k(x) = 1 > 0\n")).code == "rule-invalid"
    assert parse_schema_file(rule_text("same(len(s), 3) or same(len(s), 4)", before="fn same(a, b) = a == b\n")).rules


def test_reordered_arguments_of_three_kinds_load_fast() -> None:
    """rules.md §6.4, clean-rooms.batch [36]: each body is checked for kinds once, not per combination."""
    params = ", ".join(f"a{j}" for j in range(1, 10))
    swapped = ", ".join(["a2", "a1", *(f"a{j}" for j in range(3, 10))])
    rotated = ", ".join([*(f"a{j}" for j in range(2, 10)), "a1"])
    fns = f"fn f1({params}) = 1 > 0\n" + "".join(
        f"fn f{i}({params}) = f{i - 1}({swapped}) and f{i - 1}({rotated})\n" for i in range(2, 41)
    )
    text = (
        f'{fns}type T = closed < T String Float64 >\n  by "test"\n'
        "  where T(s, x): f40(s, len(s), x, s, len(s), x, s, len(s), x)\n"
        '  ok  T("a", 1.0)\n  bad T("", 1.0)\n'
    )
    start = time.perf_counter()
    assert load_error(text).code == "rule-invalid"
    assert time.perf_counter() - start < 2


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
    # No error of core §14 when loading: `closed < >` without a rule loads.
    assert not parse_rules_file("type E = closed < >\n").rules


def test_a_runner_reads_a_shape_naming_an_undefined_type() -> None:
    """Appendix A: `rule-invalid` for a type with a rule; a type without one loads, and its `=` lines can't decode."""
    with pytest.raises(HausSchemaFileError) as e:
        parse_rules_file(
            'type T = closed < T String | U Strig >\n  by "x"\n  where T(s): len(s) > 0\n  ok T("a")\n  bad T("")\n'
        )
    assert e.value.code == "rule-invalid"
    text = "type X = Strig\n" + rule_text("len(s) > 0")
    assert section("00000", text.encode(), "=T 5428226122290a\nT 61\n") == [
        "00000 load ok",
        "00000 0 err unknown-type",
        "00000 1 ok",
    ]


def test_a_runner_counts_a_parameter_the_type_doesn_t_have_as_an_undefined_type() -> None:
    """Appendix A: `closed < T tring >` with a rule, directly or through another type, is rule-invalid; without one
    the file loads and its `=` lines give unknown-parameter."""
    ruled = 'type T = closed < T tring >\n  by "x"\n  where T(s): len(s) > 0\n  ok T("a")\n  bad T("")\n'
    assert section("00000", ruled.encode(), "") == ["00000 load err rule-invalid"]
    through = 'type U = closed < U tring >\ntype T = closed < T U >\n  by "x"\n  where T(_): 1 > 0\n  ok T(U("a"))\n'
    assert section("00000", (through + '  bad T(U(""))\n').encode(), "") == ["00000 load err rule-invalid"]
    unruled = "type U = closed < U tring >\n" + rule_text("len(s) > 0")
    assert section("00000", unruled.encode(), "=T 5428226122290a\nT 61\n") == [
        "00000 load ok",
        "00000 0 err unknown-parameter",
        "00000 1 ok",
    ]


def test_a_runner_reports_no_core_error_and_its_whole_values_give_it() -> None:
    """Appendix A: a file whose types don't resolve loads; its `=` lines give the core error's code."""
    text = "type R = R\n" + rule_text("len(s) > 0")
    assert section("00000", text.encode(), "T 61\n=T 5428226122290a\n") == [
        "00000 load ok",
        "00000 0 ok",
        "00000 1 err unguarded-recursion",
    ]
    # A ruled type reaching an undefined type through the types it names is rule-invalid.
    reached = 'type X = Strig\ntype T = closed < T String | U X >\n  by "x"\n  where T(s): len(s) > 0\n'
    assert section("00000", (reached + '  ok T("a")\n  bad T("")\n').encode(), "") == ["00000 load err rule-invalid"]


def test_a_runner_answers_lines_outside_its_scope_without_crashing() -> None:
    text = 'type T = closed < T String Int8 >\n  by "x"\n  where T(s, n): len(s) > n\n  ok T("a", 0)\n  bad T("", 0)\n'
    assert section("00000", text.encode(), "T 61\n") == ["00000 load ok", "00000 0 err out-of-scope"]


def test_three_quotes_are_an_empty_string_and_a_string() -> None:
    """rules.md §3.2: a string ends at its first unescaped quote."""
    rule = parse_schema_file(rule_text('s is """a"')).rules["T"]
    assert rule.check(Tagged("T", ("a",))) is None and rule.check(Tagged("T", ("b",))) == "does not match"


def test_capture_range_ends_count_as_condition_nodes_before_anything_is_evaluated() -> None:
    """rules.md §5.4, §7.4: `0..f60(0)` would take 2^60 steps to evaluate; it is too large, and said fast."""
    fns = "fn f1(x) = x\n" + "".join(f"fn f{i}(x) = f{i - 1}(x) + f{i - 1}(x)\n" for i in range(2, 61))
    start = time.perf_counter()
    assert load_error(rule_text("s is {d: digit in 0..f60(0)}", before=fns)).code == "rule-too-large"
    assert time.perf_counter() - start < 5
    fns = "fn f1(x) = x\n" + "".join(f"fn f{i}(x) = f{i - 1}(x) + f{i - 1}(x)\n" for i in range(2, 13))
    assert parse_schema_file(rule_text("s is {d: digit in 0..f12(0)}", before=fns)).rules


def test_many_empty_readings_are_ambiguous_at_once() -> None:
    """rules.md §5.5: `({c1: ""} | "") … ({c31: ""} | "") "a"` has 2^31 readings of "a" (P = 1, a load cost of 2).
    A second empty reading of a part is already two readings: the build keeps at most two tag sequences, so the
    load is rejected fast instead of growing 2^n sequences."""
    pattern = " ".join(f'({{c{i}: ""}} | "")' for i in range(1, 32)) + ' "a"'
    start = time.perf_counter()
    assert load_error(rule_text(f"s is {pattern}")).code == "rule-invalid"
    assert time.perf_counter() - start < 2
    # Two readings of the empty text inside a part, then one tag after it: found on the edge, as before.
    assert load_error(rule_text('s is ({c: ""} | "") {d: "a"}')).code == "rule-invalid"
    assert parse_schema_file(rule_text('s is {c: "b"}? {d: "a"}')).rules


# ── the load cost of a schema (rules.md §7.8, §9.6; security round 2, D11/D12) ──

BIG = 'pattern big = "a"*255 "b"*255 "c"*255 "d"*255 "e"*4\n'
"""1024 literal characters: 2054 nodes, each use costs 2054 + 1024 * 2048 = 2,099,206; 7 uses load, 8 don't."""


B = 1 << 24
BIG_USE = 2_099_206


def typed(name: str, conds: list[str]) -> str:
    where = ", ".join(conds)
    head = f'type {name} = closed < {name} String >\n  by "t"\n'
    return head + f'  where {name}(s): {where}\n  ok {name}("a")\n  bad {name}("b")\n'


def uses_of_big(name: str, uses: int) -> str:
    """A type whose clause uses `big` `uses` times (the file's definition of `big` is one more use)."""
    return typed(name, ["s is big"] * uses)


def filler(cost: int) -> str:
    """A type whose uses have no positions and cost `cost` together: `(""*255)*a ""*b` has 3 + 256a + b nodes."""
    whole, rest = divmod(cost, 65_536)
    if 0 < rest < 3:
        whole, rest = whole - 1, rest + 65_536
    a, b = divmod(rest - 3, 256)
    return typed("F", ['s is (""*255)*255 ""*253'] * whole + ([f's is (""*255)*{a} ""*{b}'] if rest else []))


class _Files:
    """A resolver of the files `./name` from texts."""

    def __init__(self, files: dict[str, str]) -> None:
        self.files = files

    def resolve(self, module: str, from_key: str | None) -> object:
        from haus.schema import ResolvedModule

        return ResolvedModule(module, module, self.files[module])


def load_error_with(text: str, files: dict[str, str]) -> HausSchemaFileError:
    with pytest.raises(HausSchemaFileError) as e:
        parse_schema_file(text, resolver=_Files(files))  # type: ignore[arg-type]
    return e.value


def test_the_budget_is_the_schema_s_every_file_together() -> None:
    """D12: one budget of 2^24 for every file a schema loads. Each file alone is under it (5 uses: its definition and 4
    `is`); the entry file and the file it imports together pass it, and an imported file counts once."""
    codes = BIG + uses_of_big("Code", 4)
    assert parse_schema_file(codes).rules
    files = {"./codes": codes, "./other": "import ./codes (Code)\ntype Other = { code: Code }\n"}
    e = load_error_with("import ./codes (Code)\n" + BIG + uses_of_big("Tag", 4), files)
    assert e.code == "rule-too-large" and "load" in e.reason
    # 3 uses here and 5 in ./codes: 8 uses, over.
    e = load_error_with("import ./codes (Code)\nimport ./other (Other)\n" + BIG + uses_of_big("Tag", 2), files)
    assert e.code == "rule-too-large"
    # 2 uses here and 5 there: 7, under: ./codes counts once, though two files import it.
    text = "import ./codes (Code)\nimport ./other (Other)\n" + BIG + uses_of_big("Tag", 1)
    f = parse_schema_file(text, resolver=_Files(files))  # type: ignore[arg-type]
    assert "./codes#Code" in f.rules


def test_std_time_and_std_uuid_count_once_toward_the_budget() -> None:
    """std/time's patterns cost 75,543 and std/uuid's 3,790 (rules.md §7.8): a file whose own uses are within that of
    the budget loads alone and is over it with the import, reported at the import when the module is counted last."""
    from haus._schema_file import std_time_cost

    assert std_time_cost() == 75_543
    own = BIG + uses_of_big("Tag", 6)  # 7 uses: 14,694,442
    text = own + filler(B - 7 * BIG_USE - 75_543)
    assert parse_schema_file(text).rules
    assert parse_schema_file("import std/time (Date)\n" + text).rules  # exactly 2^24
    over = own + filler(B - 7 * BIG_USE - 75_543 + 1)
    assert parse_schema_file(over).rules
    e = load_error("import std/time (Date)\n" + over)
    assert e.code == "rule-too-large"  # std/time is counted before the file's own uses: the last of them passes it
    # A file loaded first fills the budget to 1000 below it: std/time, or std/uuid's use, passes it, at the import.
    files = {"./full": own + filler(B - 7 * BIG_USE - 1000)}
    assert parse_schema_file("import ./full (Tag)\ntype R = { t: Tag }\n", resolver=_Files(files)).rules  # type: ignore[arg-type]
    e = load_error_with("import ./full (Tag)\nimport std/time (Date)\ntype R = { t: Tag, d: Date }\n", files)
    assert (e.code, e.line) == ("rule-too-large", 2) and "std/time" in e.reason
    e = load_error_with("import ./full (Tag)\nimport std/uuid (Uuid)\ntype R = { t: Tag, u: Uuid }\n", files)
    assert (e.code, e.line) == ("rule-too-large", 2) and e.reason.startswith("std/uuid (")


def _grid(k: int) -> str:
    base = 0x20000
    defs = [f'chars a{i} = "{chr(base + i * k)}".."{chr(base + i * k + k - 1)}"' for i in range(k)]
    defs += [f"chars b{j} = " + " | ".join(f'"{chr(base + i * k + j)}"' for i in range(k)) for j in range(k)]
    a = " | ".join(f"a{i}" for i in range(k))
    b = " | ".join(f"b{j}" for j in range(k))
    return "\n".join(defs) + "\n" + rule_text(f's is ({a})* "!" | ({b})* "?"')


def _tries(depth: int, leaves: int) -> str:
    def trie(d: int, z: str, o: str) -> str:
        sub = "" if d == 1 else " " + trie(d - 1, z, o)
        return f"({z}{sub} | {o}{sub})"

    defs = (
        'chars sig = "a".."d"\nchars z1 = "a".."b"\nchars o1 = "c".."d"\nchars z2 = "a" | "c"\nchars o2 = "b" | "d"\n'
    )
    xs = " | ".join(f'"e" "{chr(0x20000 + m)}"' for m in range(leaves))
    ys = " | ".join(f'"e" "{chr(0x20000 + leaves + m)}"' for m in range(leaves))
    return defs + rule_text(f"s is sig* {trie(depth, 'z1', 'o1')} ({xs}) | sig* {trie(depth, 'z2', 'o2')} ({ys})")


@pytest.mark.parametrize(
    ("name", "text"),
    [
        # Every (A_i, B_j) is a pair, each with k² pairs of targets: k⁴ steps for an unmasked search (§9.6).
        ("grid", _grid(100)),
        # Every leaf of one trie meets every leaf of the other: (P/8)⁴ steps for an unmasked search.
        ("tries", _tries(6, 96)),
        # 127 nested stars of 1024 alternatives: last(a) by first(a) at each star is P² per level.
        (
            "nested stars",
            rule_text("s is " + "(" * 127 + " | ".join(f'"{chr(0x20000 + i)}"' for i in range(1024)) + ")*" * 127),
        ),
        # last(A) copied at each of 30,000 sequence nodes: N * P.
        (
            "empty chain",
            rule_text("s is (" + " | ".join(f'"{chr(0x20000 + i)}"' for i in range(1024)) + ")" + ' ""' * 30_000),
        ),
        # 256 uses of 65,536 nodes without positions: 2^24 nodes, all of the budget.
        ("node-heavy uses", rule_text(", ".join(['s is (""*255)*255 ""*253'] * 256))),
    ],
)
def test_the_analysis_families_load_fast(name: str, text: str) -> None:
    """rules.md §9.6: loading a use takes O(N + P² + P * R) row operations: the follow rows top down, one empty reading
    per node, meets rows from classes and the masked pair search. These families (D2 revision proposal) took seconds
    to minutes with the old methods; within the budget, each loads in about a second."""
    start = time.perf_counter()
    assert parse_rules_file(text).rules
    assert time.perf_counter() - start < 3


def test_the_masked_search_keeps_the_verdicts() -> None:
    """The masked pair search gives the plain search's verdict (rules.md §9.6; spec/lean Proofs/MaskedSearch): the
    meeting through a row taken earlier for the same state, both final, and ambiguities two levels down."""
    assert load_error(rule_text('s is ("a" | "a") "b"')).code == "rule-invalid"
    assert load_error(rule_text('s is "a"* ("a" "b" | "b")')).code == "rule-invalid"
    assert load_error(rule_text('s is ("ab" | "a") ("c" | "bc")')).code == "rule-invalid"
    assert load_error(rule_text('s is ("x" | "y")* "!" ("z" | "z")')).code == "rule-invalid"
    assert load_error(rule_text('s is (("a")*)* ("" | {c: ""})')).code == "rule-invalid"
    assert parse_schema_file(rule_text('s is ("a" | "b")* "c" ("a" | "b")*')).rules
    assert parse_schema_file(rule_text('s is (("a")*)* "b" | "a"* "c"')).rules
    e = load_error(_grid(20).replace('"!"', '"!" ("z" | "z")'))
    assert e.code == "rule-invalid" and "two readings" in e.reason


def test_generated_condition_code_holds_only_names_and_integers() -> None:
    """Defence in depth (security round 2, R1-L2): a name that is no name of the rule language is never written
    into the source a condition is compiled to."""
    from haus._rulelang._expr import PUSH, VAR, program

    assert program([(VAR, "len_ok")])({"len_ok": 3}) == 3
    assert program([(PUSH, 7)])({}) == 7
    with pytest.raises(ValueError, match="not a name"):
        program([(VAR, "x'] or __import__('os') or e['x")])


def test_digits_only_is_judged_as_written() -> None:
    """rules.md §5.4: every literal, range and set of an integer capture holds only digits, also under `p*0`."""
    assert load_error(rule_text('s is {d: alpha*0 "1" in 0..9}')).code == "rule-invalid"
    assert parse_schema_file(rule_text('s is {d: ""* "1" in 0..9}')).rules


# ── the matcher's caches (§9.6) ────────────────────────────────


def test_texts_with_the_same_classes_share_a_reading_but_not_their_captures() -> None:
    """A pattern keeps the reading of a short ASCII text by its characters' classes: each text's own
    captures still decide."""
    date = parse_schema_file(DATE).rules["Date"]
    for _ in range(2):
        assert date.check(Tagged("Date", ("2024-02-29",))) is None
        assert date.check(Tagged("Date", ("2025-02-29",))) == "the month has no such day"
        assert date.check(Tagged("Date", ("2025-13-01",))) == "a capture is out of its range"


def test_non_ascii_and_long_texts_are_read_without_the_memo() -> None:
    rule = parse_schema_file(rule_text('s is {w: (alpha | "😀")*} "é" otherwise "m"')).rules["T"]
    assert rule.check(Tagged("T", ("café",))) is None
    assert rule.check(Tagged("T", ("😀" * 300 + "é",))) is None
    assert rule.check(Tagged("T", ("cafe",))) == "m"
    assert rule.check(Tagged("T", ("a" * 1000,))) == "m"


def test_a_pattern_with_a_large_dfa_starts_its_cache_again() -> None:
    """`("a" | "b")* "a" ("a" | "b")*12` has 2^13 rows: more than a matcher keeps, and still right."""
    rule = parse_schema_file(rule_text('s is ("a" | "b")* "a" ("a" | "b")*12 otherwise "m"')).rules["T"]
    rng = random.Random(7)
    for _ in range(3000):
        text = "".join(rng.choice("ab") for _ in range(rng.randrange(10, 300)))
        expected = None if len(text) > 12 and text[-13] == "a" else "m"
        assert rule.check(Tagged("T", (text,))) == expected, text


def test_conditions_run_as_python_functions_or_by_the_loop_alike() -> None:
    """Shallow conditions become Python functions (`program`); deep ones (here a chain of `+ 0`) run by
    `evaluate`: the same results."""
    chain = " + 0" * 50
    cases = [
        ("if len(s) mod 3 == 0 then len(s) div 3 >= 1 else not (len(s) in 1..2)", "len(s)", ["abc", "a", "ab", "abcd"]),
        ("-len(s) < -2 or len(s) in { 1, 4 }", "len(s)", ["a", "ab", "abc", "abcd"]),
        (
            "s is {n: digit*1..3 in 0..500}?, (n ?? 7) * 2 - 1 >= 13 and (has(n) or len(s) == 0)",
            "(n ?? 7)",
            ["7", "", "6"],
        ),
    ]
    results: list[str | None] = []
    for where, term, texts in cases:
        shallow = parse_schema_file(rule_text(where + ' otherwise "m"')).rules["T"]
        deep = parse_schema_file(rule_text(where.replace(term, f"({term}{chain})") + ' otherwise "m"')).rules["T"]
        for text in texts:
            value = Tagged("T", (text,))
            assert shallow.check(value) == deep.check(value), (where, text)
            results.append(shallow.check(value))
    assert results == [None, "m", "m", None, None, "m", None, None, None, None, "m"]
