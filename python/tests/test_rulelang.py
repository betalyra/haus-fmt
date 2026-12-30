"""The rule language (spec/rules.md): rules in schema files, their load checks (§8), and checking values (§9).

The conformance suite (test-suite/rules) runs here through the batch runner (Appendix A), as
`node test-suite/rules/check.ts -- python3 python/fuzz/rule_runner.py` runs it.
"""

from __future__ import annotations

import itertools
import operator
import random
import sys
import time
from collections.abc import Callable, Container
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

import pytest

from haus import Codec, Limits, String, Variant, _accel, canonical
from haus._decode import _Context  # pyright: ignore[reportPrivateUsage]
from haus._rule_batch import section
from haus._rulelang import _expr
from haus._rulelang._runtime import CompiledClause
from haus._schema_file import compile_report, parse_rules_file
from haus.schema import (
    HausDecodeError,
    HausEncodeError,
    HausSchemaFileError,
    Tagged,
    Unknown,
    compile_schema,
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
    e = load_error(rule_text("s is {d: digit*19 in 0..9}"))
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
    text = 'import std/time (Date)\ntype D = Date\nchars hex = digit | "a".."f"\ntype H = closed < H String >\n'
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


def test_nested_ruled_types_are_decoded_for_their_rules_once(monkeypatch: pytest.MonkeyPatch) -> None:
    """core §7 "Work": with a codec set, a rule's value is decoded apart from the codecs' (and when encoding,
    the value written is decoded back for it). A ruled type inside another is decoded for its rule once, not
    again for every ruled type around it: for a chain of 200 ruled Nodes over 500 more, decoding, encoding and
    reading and writing JSON take a few steps for each value, as without a codec."""
    contexts: list[_Context] = []
    init = _Context.__init__

    def kept(ctx: _Context, *args: Any, **kwargs: Any) -> None:
        contexts.append(ctx)
        init(ctx, *args, **kwargs)

    monkeypatch.setattr(_accel, "native", None)
    monkeypatch.setattr(_Context, "__init__", kept)
    file = parse_schema_file(NODE)
    plain = from_schema_file(file)["Node"]
    coded = from_schema_file(file, codecs=[Codec("prelude#Int64", negative, negative)])["Node"]
    x = node_chain(200, [2] * 500)
    text, json = canonical(plain.encode(x, limits=DEEP)), plain.to_json(x, limits=DEEP)
    # What each decodes is compared as it is encoded, which takes the codec's numbers back: `==` of nested
    # dataclasses recurses in Python itself, here past 3.11's limit of 1000.
    values = [coded.parse(text, limits=DEEP), coded.from_json(json, limits=DEEP), node_chain(200, [2] * 500, negative)]
    for s, v in ((plain, x), *((coded, y) for y in values)):
        assert canonical(s.encode(v, limits=DEEP)) == text
        assert s.to_json(v, limits=DEEP) == json
    values_read = 3 * (200 + 501)  # each Node: itself, its Int64 and its array
    assert values_read < max(ctx.steps for ctx in contexts) < 16 * values_read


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
        for write in (s.encode, s.to_json):  # writing JSON too, the place is that in the value
            with pytest.raises(HausEncodeError) as raised:
                write(x, limits=DEEP)
            assert (raised.value.code, raised.value.path) == ("cannot-encode", paths["haus"])


def test_examples_are_checked_against_the_shape_not_run() -> None:
    assert parse_schema_file(rule_text('s is "a"').replace('ok  T("a")', 'ok  T("zzz")')).rules
    assert load_error(rule_text('s is "a"').replace('ok  T("a")', "ok  T(1)")).code == "rule-invalid"


# ── stack safety (rules.md §7.6) ───────────────────────────────


NESTED: dict[str, tuple[Callable[[int], str], bool]] = {
    "parentheses": (lambda n: "len(s) > " + "(" * n + "5" + ")" * n, True),
    "groups": (lambda n: "s is " + "(" * n + '"a"' + ")" * n, True),
    "a capture": (lambda n: "s is " + "(" * (n - 1) + "{d: digit in 0..9}" + ")" * (n - 1), True),
    "not": (lambda n: "not " * (n - 1) + "len(s) == 1", False),
    "unary minus": (lambda n: "len(s) > " + "-" * n + "5", False),
}
"""Text nested so many levels deep, and whether 128 load: a `not` and a minus are operations, over that limit first."""


@pytest.mark.parametrize("name", NESTED)
def test_text_nests_128_levels_and_reads_without_the_call_stack(name: str) -> None:
    deep, loads = NESTED[name]
    limit = sys.getrecursionlimit()
    if loads:
        assert parse_schema_file(rule_text(deep(128))).rules
    else:
        assert "operations" in load_error(rule_text(deep(128))).reason
    for n in (130, 100_000):
        e = load_error(rule_text(deep(n)))
        assert (e.code, e.reason) == ("rule-too-large", "nested deeper than 128 levels")
    assert sys.getrecursionlimit() == limit


def test_operator_chains_of_any_length() -> None:
    """A chain is read and compiled in loops; its operations are limited, not its nodes (rules.md §7.4)."""
    rule = parse_schema_file(rule_text("len(s)" + " + -1" * 94 + ' > 0 otherwise "m"')).rules["T"]
    assert rule.check(Tagged("T", ("a" * 95,))) is None
    assert rule.check(Tagged("T", ("a" * 94,))) == "m"
    assert load_error(rule_text("len(s)" + "+1" * 95 + " > 0")).code == "rule-too-large"
    assert load_error(rule_text("len(s)" + "+1" * 20_000 + " > 0")).code == "rule-too-large"
    assert load_error(rule_text("len(s) > 0" + " or 1 > 0" * 100_000)).code == "rule-too-large"


def test_functions_are_checked_once_per_kind_never_inlined_naively() -> None:
    """rules.md §6.4: `f_i(x) = f_(i-1)(x) + f_(i-1)(x)` up to 2^40 copies is checked in 40 steps."""
    fns = "fn f1(x) = x\n" + "".join(f"fn f{i}(x) = f{i - 1}(x) + f{i - 1}(x)\n" for i in range(2, 41))
    e = load_error(rule_text("f40(len(s)) > 0", before=fns))
    assert e.code == "rule-invalid" and "64 bits" in e.reason  # up to 2^24 characters, doubled 39 times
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


def test_a_case_line_s_hex_is_pairs_of_lowercase_digits() -> None:
    lines = section("00000", rule_text("len(s) > 0").encode(), "T 61\nT 6\nT 6A\nT 6g\nT 616\nT \n")
    assert [line.split(" ", 2)[2] for line in lines[1:-1]] == ["ok", *["err bad-hex"] * 4]
    assert lines[-1].startswith("00000 5 no ")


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
    """rules.md §3.2: a string ends at its first unescaped quote, and a blank stands between two parts."""
    e = load_error(rule_text('s is """a"'))
    assert e.code == "schema-syntax" and "a blank stands between the parts of a pattern" in e.reason
    rule = parse_schema_file(rule_text('s is "" "a"')).rules["T"]
    assert rule.check(Tagged("T", ("a",))) is None and rule.check(Tagged("T", ("b",))) == "does not match"


@pytest.mark.parametrize("pattern", ['"""a"', 'digit"b"', '"a" (digit)("b")', '"a"*2"b"'])
def test_the_error_of_a_missing_blank_is_at_the_second_part(pattern: str) -> None:
    text = rule_text(f"s is {pattern}")
    e = load_error(text)
    second = {'"""a"': 2, 'digit"b"': 5, '"a" (digit)("b")': 11, '"a"*2"b"': 5}[pattern]
    assert (e.code, e.offset) == ("schema-syntax", text.index(pattern) + second)


def test_a_capture_range_s_ends_are_programs_worked_out_once() -> None:
    """rules.md §5.4, §7.2: `0..f60(0)` is 59 additions of 0 to 0, each once."""
    fns = "fn f1(x) = x\n" + "".join(f"fn f{i}(x) = f{i - 1}(x) + f{i - 1}(x)\n" for i in range(2, 61))
    start = time.perf_counter()
    assert parse_schema_file(rule_text("s is {d: digit in 0..f60(0)}", before=fns)).rules
    # 2^59 fits 64 bits, but one more doubling of 5 doesn't.
    e = load_error(rule_text("s is {d: digit in 0..f60(5) * 4}", before=fns))
    assert e.code == "rule-invalid" and "64 bits" in e.reason
    assert time.perf_counter() - start < 5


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


# ── the load cost of a schema (core §14, rules.md §7.3) ──

BIG = 'pattern big = "a"*255 "b"*255 "c"*255 "d"*255 "e"*4\n'
"""1024 literal characters: each use costs 32 * 2054 + 1024 * 2048 = 2,162,880; 7 uses load, 8 don't."""


def uses_of_big(name: str, uses: int) -> str:
    """A type whose clause uses `big` `uses` times (the file's definition of `big` is one more use)."""
    where = ", ".join(["s is big"] * uses)
    head = f'type {name} = closed < {name} String >\n  by "t"\n'
    return head + f'  where {name}(s): {where}\n  ok {name}("a")\n  bad {name}("b")\n'


class _Files:
    """A resolver of the files `./name` from texts."""

    def __init__(self, files: dict[str, str]) -> None:
        self.files = files

    def resolve(self, module: str, from_key: str | None) -> object:
        from haus.schema import ResolvedModule

        return ResolvedModule(module, module, self.files[module])


def test_the_messages_of_a_clause_that_takes_too_much() -> None:
    """rules.md §7.4, §7.5: whose clause, how much and the limit."""
    e = load_error(rule_text("len(s)" + " + 1" * 110 + " > 0"))
    assert e.reason == "the clause of T takes 112 operations for one value, at most 96 (rules.md §7.4)"
    # Counting stops far over the limit.
    e = load_error(rule_text("len(s)" + " + 1" * 1000 + " > 0"))
    assert e.reason == "the clause of T takes more than 96 operations for one value (rules.md §7.4)"
    letters = 'chars c = "a" | "b"\n'
    e = load_error(rule_text('s is c* "a" c*31', before=letters))
    assert e.reason == "the clause of T takes 66 steps for each character of an argument, at most 64 (rules.md §7.5)"

    def tag_rule(pattern: str) -> str:
        return f"""\
chars c = "A" | "B"
type T = < A | B >
  by "t"
  where tag is {pattern}
  ok A
  bad B
"""

    e = load_error(tag_rule(" ".join(f'{{c{i}: "A"}}' for i in range(39))))
    assert e.reason == "the tag clause of T takes 40 operations for one value, at most 32 (rules.md §7.4)"
    e = load_error(tag_rule('c* "A" c*31'))
    assert e.reason == "the tag clause of T takes 66 steps for each character of the tag, at most 64 (rules.md §7.5)"

    nested = f"""\
type O = closed < O I >
  by "o"
  where O(I(s)): {", ".join(['s is "a"'] * 17)}
  ok O(I("a"))
  bad O(I("b"))
type I = closed < I String >
  by "i"
  where I(s): {", ".join(['s is "a"'] * 16)}
  ok I("a")
  bad I("b")
"""
    assert load_error(nested).reason == (
        "the clause of O and those of the types inside take 66 steps for each character of an argument,"
        " at most 64 (rules.md §7.5)"
    )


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
    assert e.code == "schema-too-large"
    # 3 uses here and 5 in ./codes: 8 uses, over.
    e = load_error_with("import ./codes (Code)\nimport ./other (Other)\n" + BIG + uses_of_big("Tag", 2), files)
    assert e.code == "schema-too-large"
    # 2 uses here and 5 there: 7, under: ./codes counts once, though two files import it.
    text = "import ./codes (Code)\nimport ./other (Other)\n" + BIG + uses_of_big("Tag", 1)
    f = parse_schema_file(text, resolver=_Files(files))  # type: ignore[arg-type]
    assert "./codes#Code" in f.rules


def test_the_standard_modules_cost_a_schema_nothing() -> None:
    """core §14: every binding has them compiled, and a type added to one must not make a schema cost more."""
    own = "type R = { x: Int }\n"
    imports = "import std/time (Date)\nimport std/uuid (Uuid)\n"
    assert compile_report(own) == compile_report(imports + own)


def _grid(k: int) -> str:
    base = 0x20000
    defs = [f'chars a{i} = "{chr(base + i * k)}".."{chr(base + i * k + k - 1)}"' for i in range(k)]
    defs += [f"chars b{j} = " + " | ".join(f'"{chr(base + i * k + j)}"' for i in range(k)) for j in range(k)]
    a = " | ".join(f"a{i}" for i in range(k))
    b = " | ".join(f"b{j}" for j in range(k))
    return "\n".join(defs) + f'\npattern p = ({a})* "!" | ({b})* "?"\n'


def _tries(depth: int, leaves: int) -> str:
    def trie(d: int, z: str, o: str) -> str:
        sub = "" if d == 1 else " " + trie(d - 1, z, o)
        return f"({z}{sub} | {o}{sub})"

    defs = (
        'chars sig = "a".."d"\nchars z1 = "a".."b"\nchars o1 = "c".."d"\nchars z2 = "a" | "c"\nchars o2 = "b" | "d"\n'
    )
    xs = " | ".join(f'"e" "{chr(0x20000 + m)}"' for m in range(leaves))
    ys = " | ".join(f'"e" "{chr(0x20000 + leaves + m)}"' for m in range(leaves))
    return defs + f"pattern p = sig* {trie(depth, 'z1', 'o1')} ({xs}) | sig* {trie(depth, 'z2', 'o2')} ({ys})\n"


@pytest.mark.parametrize(
    ("name", "text"),
    [
        # Every (A_i, B_j) is a pair, each with k² pairs of targets: k⁴ steps for an unmasked search (§9.6).
        ("grid", _grid(60)),
        # Every leaf of one trie meets every leaf of the other: (P/8)⁴ steps for an unmasked search.
        ("tries", _tries(5, 48)),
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
        # 7 uses of 65,536 nodes without positions: 458,752 of the 524,288 entries of the budget.
        ("node-heavy uses", rule_text(", ".join(['s is (""*255)*255 ""*253'] * 7))),
    ],
)
def test_the_analysis_families_load_fast(name: str, text: str) -> None:
    """rules.md §9.6: loading a use takes O(N + P² + P * R) row operations: the follow rows top down, one empty reading
    per node, meets rows from classes and the masked pair search. These families (D2 revision proposal) took seconds
    to minutes with other methods; within the budget, each loads in about a second."""
    start = time.perf_counter()
    parse_rules_file(text)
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


def test_generated_condition_code_holds_no_text_of_the_schema() -> None:
    """Defence in depth: names and literals of a schema are passed to the source a condition is compiled to, never
    written into it."""
    hostile = "'); __import__('os'); ('"
    where = f's in {{"{hostile}", "b"}} and s != "{hostile}!" and len(__builtins__) == 0'
    head = 'type T = closed < T String String >\n  by "x"\n  where T(s, __builtins__): '
    rule = parse_schema_file(head + where + '\n  ok T("b", "")\n  bad T("", "")\n').rules["T"]
    assert rule.check(Tagged("T", (hostile, ""))) is None and rule.check(Tagged("T", ("c", ""))) is not None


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


def test_operations_shared_by_conditions() -> None:
    """rules.md §7.2: what several conditions take is worked out once, by whichever needs it first."""
    fns = "fn odd(n) = n mod 2 == 1\nfn size(n) = if odd(n) then n * 3 else n - 1\n"
    where = """size(len(s)) > 2 otherwise "small",
    s is {n: digit*0..3} lower* otherwise "form",
    odd(len(s)) or size(len(s)) in {5, 7} otherwise "size",
    len(n) < size(len(s)) - 2 and (n == "12" or not odd(len(s))) otherwise "n"
"""
    rule = parse_schema_file(rule_text(where, before=fns)).rules["T"]
    texts = {"ab": "small", "A": "form", "abcd": "size", "abcdef": None, "123": "n", "12a": None, "12abcdef": None}
    assert {text: rule.check(Tagged("T", (text,))) for text in texts} == texts


def test_two_texts_of_the_schema_are_compared_when_it_is_loaded(monkeypatch: pytest.MonkeyPatch) -> None:
    """rules.md §7.2, "Literals of the schema": a check never compares the characters of two of them, which can be
    long; and a comparison gives what it gives for any texts."""
    compared: list[set[object]] = []

    def noted(op: Callable[[object, object], bool]) -> Callable[[object, object], bool]:
        def noting(a: object, b: object) -> bool:
            compared.append({a, b})
            return op(a, b)

        return noting

    monkeypatch.setattr(_expr, "_COMPARE", {"==": noted(operator.eq), "!=": noted(operator.ne)})
    one, two = "x" * 1000 + "a", "x" * 1000 + "b"
    operands = [(name, text) for name in ("c", "d", "") for text in (one, two)]
    """A capture and its default, or a text alone."""
    for left, right in itertools.product(operands, repeat=2):
        for op, test in (("==", operator.eq), ("!=", operator.ne)):
            a, b = (f'({name} ?? "{text}")' if name else f'"{text}"' for name, text in (left, right))
            where = f's is {{c: lower*3}}? "-" {{d: lower*3}}?, {a} {op} {b}'
            rule = parse_schema_file(rule_text(where)).rules["T"]
            rule.check(Tagged("T", ("-",)))  # what a check needs is made at the first
            compared.clear()
            for text in ("-", "abc-", "-abc", "abc-abc", "abc-abd"):
                c, _, d = text.partition("-")
                captures = {"c": c, "d": d, "": ""}
                expected = test(captures[left[0]] or left[1], captures[right[0]] or right[1])
                assert (rule.check(Tagged("T", (text,))) is None) == expected, (where, text)
            assert not [pair for pair in compared if pair <= {one, two}]


def test_the_first_condition_that_does_not_hold_gives_the_message() -> None:
    text = """type T = closed < T Int32 Float64 >
  by "x"
  where T(a, f): a > 0 otherwise "a", f < 9 or a > 0 otherwise "f", a < 9 otherwise "a again"
  ok T(1, 1)
  bad T(0, 1)
"""
    rule = parse_schema_file(text).rules["T"]
    nan = float("nan")
    cases = {(1, 1.0): None, (0, nan): "a", (1, nan): "f", (9, nan): "f", (9, 1.0): "a again"}
    assert {payload: rule.check(Tagged("T", payload)) for payload in cases} == cases


def test_a_clause_s_programs_have_each_operation_once() -> None:
    where = "len(s) * 2 + 1 > 0, len(s) * 2 + 1 < 90 or not len(s) * 2 == 4, 3 < 4"
    clause = parse_schema_file(rule_text(where)).rules["T"].clauses["T"]
    assert isinstance(clause, CompiledClause)
    _, (program,) = clause.expressions.ready()
    # len, *, + and >; then <, ==, not and or; the last is a constant.
    assert len(program.code) == 4 + 4
    assert len(program.checks) == 3
    assert [clause.run(Tagged("T", (t,))) for t in ("ab", "a" * 90)] == [clause.operations + 2, clause.operations + 90]


def test_the_largest_clause_is_checked_in_a_loop() -> None:
    """96 operations nested in each other, checked with few frames free."""
    where = "(" * 94 + "len(s)" + "".join(f" + {i})" for i in range(1, 95)) + " > 1"
    rule = parse_schema_file(rule_text(where)).rules["T"]

    def down(n: int) -> str | None:
        return rule.check(Tagged("T", ("ab",))) if n == 0 else down(n - 1)

    def free() -> int:
        try:
            return 1 + free()
        except RecursionError:
            return 0

    assert down(free() - 20) is None


def test_a_large_set_of_captures_and_texts() -> None:
    """Captures nobody reads, a set looked up by hash, a default, a range: each kind of operand."""
    codes = ", ".join(f'"c{i}"' for i in range(500))
    where = (
        f's is {{a: "c"}} {{n: digit*1..3 in 0..600}} {{rest: lower lower*}}?, s in {{{codes}}} or (rest ?? "") == "x"'
    )
    rule = parse_schema_file(rule_text(where + ' otherwise "m"')).rules["T"]
    assert [rule.check(Tagged("T", (t,))) for t in ("c7", "c499", "c500", "c500x", "c500xy", "c700")] == [
        None, None, "m", None, "m", "a capture is out of its range",
    ]  # fmt: skip


def test_a_payload_read_through_nested_binders() -> None:
    """Only the payloads that hold an argument read are reached; the others may be of any shape."""
    text = """
type P = closed < P Decimal { x: Int } >
type Q = closed < Q P (Array Int) P >
type T = closed < T Q >
  by "x"
  where T(Q(_, xs, P(d, _))): d >= 0.5 otherwise "d", len(xs) in 1..2 otherwise "xs"
  ok  T(Q(P(1, { x: 1 }), [1], P(0.5, { x: 1 })))
  bad T(Q(P(1, { x: 1 }), [], P(1, { x: 1 })))
"""
    t = compile_schema(text)["T"]
    first = "P(0.1, { x: 1 })"
    t.parse(f"T(Q({first}, [1], P(0.500, {{ x: 1 }})))")
    for value, message in ((f"[1], {first}", "d"), ("[1, 2, 3], P(5e-1, { x: 1 })", "xs")):
        assert decode_error(lambda: t.parse(f"T(Q({first}, {value}))")).reason == message  # noqa: B023


def test_literals_with_a_fraction() -> None:
    """rules.md §6.6, §7.2: `1.0` and `1` are one number in a program, and each keeps the kind it is written in."""
    head = 'type T = closed < T Decimal String >\n  by "x"\n  where T(d, s): '
    tail = '\n  ok T(2, "ab")\n  bad T(1, "")\n'
    for where in ("d > 1.0, len(s) > 1", "len(s) > 1, d > 1.0"):
        rule = parse_schema_file(head + where + tail).rules["T"]
        assert rule.check(Tagged("T", ("1.01", "ab"))) is None
        assert rule.check(Tagged("T", ("1.01", "a"))) is not None and rule.check(Tagged("T", ("1.0", "ab"))) is not None
    long = "0." + "1" * 60
    rule = parse_schema_file(head + f"d == -{long}, d in {{-{long}}}" + tail).rules["T"]
    assert rule.check(Tagged("T", (f"-{long}", ""))) is None  # more digits than a decimal context keeps
    for where in ("len(s) > 0.5", "len(s) + 1.0 > 0", "len(s) div 2.0 > 0", "len(s) in {1.0}", "0.5 < 0.7"):
        assert load_error(head + where + tail).code == "rule-invalid", where


def test_integers_have_any_size_for_a_longer_text() -> None:
    """rules.md §6.5: with a larger text limit, a length can be above the interval it is given when loading."""
    most = 2**63 - 1
    where = f"""((len(s) div 16777217) * {most}) * {most} * {most} > 0 otherwise "wide",
    (len(s) * 536870911) mod 2 == 1 otherwise "odd"
"""
    rule = parse_schema_file(rule_text(where)).rules["T"]
    lengths = {16_777_217: None, 16_777_216: "wide", 16_777_218: "odd"}
    assert {n: rule.check(Tagged("T", ("a" * n,))) for n in lengths} == lengths


def test_default_text_in_set_is_checked_when_loaded(monkeypatch: pytest.MonkeyPatch) -> None:
    """rules.md §7.2: membership of a long `??` text default in a literal set is precomputed at compile time."""
    checked: list[object] = []
    real_contains = operator.contains

    def noting(container: Container[object], item: object) -> bool:
        checked.append(item)
        return real_contains(container, item)

    monkeypatch.setattr(operator, "contains", noting)
    one, two, three = "x" * 1000 + "a", "x" * 1000 + "b", "x" * 1000 + "c"
    for default, want_absent in ((one, True), (three, False)):
        where = f's is {{c: lower*3}}? "-", (c ?? "{default}") in {{"{one}", "{two}", "abc"}}'
        rule = parse_schema_file(rule_text(where)).rules["T"]
        rule.check(Tagged("T", ("-",)))
        checked.clear()
        assert (rule.check(Tagged("T", ("-",))) is None) == want_absent
        assert rule.check(Tagged("T", ("abc-",))) is None
        assert rule.check(Tagged("T", ("abd-",))) is not None
        assert default not in checked
