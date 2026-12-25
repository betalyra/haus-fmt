"""The compiled schema and its cost (spec §14): what counts, the budget, what is refused, and that no schema that loads
takes the caller's stack, whatever its chains."""

from __future__ import annotations

import sys
from collections.abc import Callable
from typing import TypeVar

import pytest

import haus
from haus import Sources
from haus._schema_file import compile_report
from haus.schema import (
    HausSchemaFileError,
    RecordPayload,
    RecordType,
    ResolvedModule,
    VariantType,
    compile_schema,
    parse_schema_file,
)

T = TypeVar("T")


def refused(text: str) -> HausSchemaFileError:
    with pytest.raises(HausSchemaFileError) as e:
        compile_schema(text)
    return e.value


# ── the load cost ─────────────────────────────────────────────


@pytest.mark.parametrize(
    ("text", "entries"),
    [
        ("type P = { x: Int, y: Int }", {"P": 5}),
        ("type P = { x: Int, y: Int }\ntype Q = { ...P }", {"P": 5, "Q": 3}),
        ("type A = (Array (Int))", {"A": 2}),
        ("type V = < A Int (Map Int) | B { x: Int } | C >", {"V": 1 + 3 + 3 + 3}),
        # A generic definition once by itself, and once for each instance: `G Int` is one, wherever it is written.
        ("type G a = { x: a }\ntype R = { p: G Int, q: G Int, r: G Bool }", {"G": 3, "R": 1 + 3 + 6, "": 2 * 3}),
        # Two records written alike are two arguments, and one written once is one.
        ("type G a = { x: a }\ntype R = { p: G { }, q: G { } }", {"G": 3, "R": 1 + 2 + 4, "": 2 * 3}),
        ("type G a = { x: a }\ntype H a = G { y: a }\ntype R = { p: H Int, q: H Int }", dict(G=3, H=4, R=7) | {"": 7}),
        # Instances are reached from definitions without parameters only.
        ("type G a = { x: a }\ntype H a = G (G a)", {"G": 3, "H": 3}),
    ],
)  # fmt: skip
def test_what_a_type_costs(text: str, entries: dict[str, int]) -> None:
    report = compile_report(text)
    total = sum(entries.values())
    types = [f"type ./schema#{name} {n} 0" for name, n in entries.items() if name]
    assert report == sorted([f"cost {32 * total} {total} 0", *types])


def test_the_budget() -> None:
    """spec §14: a chain of records that each copy the one before loads up to R1020."""

    def chain(n: int) -> str:
        records = "".join(f"type R{i} = {{ ...R{i - 1}, f{i}: Int }}\n" for i in range(1, n + 1))
        return "type R0 = { f0: Int }\n" + records

    assert compile_report(chain(1020))[0] == f"cost {523_773 * 32} 523773 0"
    e = refused(chain(1021))
    assert e.code == "schema-too-large" and "R1021" in e.reason
    # Counted before the work: these would copy 2^16000 members, and 2^40 types.
    double = "".join(f"type D{i} = {{ ...D{i - 1}, ...D{i - 1} }}\n" for i in range(1, 16_000))
    assert refused("type D0 = { x: Int }\n" + double).code == "schema-too-large"
    swap = " ".join("abcdefghijklm")
    grows = f"type G {swap} = < X (G b a {swap[4:]}) | Y (G {swap[2:]} a) >\ntype R = G " + " ".join(
        f"{{ x{i}: Int }}" for i in range(13)
    )
    assert refused(grows).code == "schema-too-large"


def test_the_standard_modules_and_official_packages() -> None:
    packages = "import @haus-fmt/net (Url)\nimport @haus-fmt/geo (BBox)\nimport std/time (Date)\ntype R = { u: Url }"
    from haus._packages import Resolver

    report = compile_report(packages, resolver=Resolver(Sources.make(packages)))
    # rules.md §7.3: @haus-fmt/net has 3,944 entries, @haus-fmt/geo 19; R has 3, std/time none that count.
    assert f"cost {1_865_817 + 32 * (19 + 3)} {3_944 + 19 + 3} 1739609" in report
    assert not any("std/" in line for line in report)


# ── what is shared ────────────────────────────────────────────


def test_members_and_instances_are_shared() -> None:
    f = parse_schema_file(
        "type P = { x: Int, y: { z: Int } }\ntype Q = { ...P }\ntype L a = < N | C a (L a) >\n"
        "type R = { p: L Int, q: L Int }\ntype S = R\ntype V = < T { ...P } >\n"
    )
    p, q, r, s, v = (f.instances[n].body for n in "PQRSV")
    assert isinstance(p, RecordType) and isinstance(q, RecordType) and isinstance(r, RecordType)
    assert q.fields[0] is p.fields[0] and q.fields[1] is p.fields[1]
    assert r.fields[0].type is r.fields[1].type
    assert s is f.instances["R"].ref and f.instances["S"].resolved is r
    assert isinstance(v, VariantType) and isinstance(v.cases[0].payload, RecordPayload)
    assert v.cases[0].payload.record.fields[1] is p.fields[1]


# ── chains, from a caller with little stack left ──────────────


def with_room(free: int, f: Callable[[], T]) -> T:
    """`f()`, called where `free` more frames fit."""

    def used() -> int:
        try:
            return 1 + used()
        except RecursionError:
            return 0

    def down(n: int) -> T:
        return f() if n <= 1 else down(n - 1)

    return down(used() - free)


CHAINS: dict[str, Callable[[int], str]] = {
    "names": lambda n: "".join(f"type A{i} = A{i + 1}\n" for i in range(n)) + f"type A{n} = Int",
    "generic names": lambda n: (
        "type A0 a = { x: a }\n"
        + "".join(f"type A{i} a = A{i - 1} a\n" for i in range(1, n))
        + f"type R = A{n - 1} Int"
    ),
    "records": lambda n: "".join(f"type A{i} = {{ x?: A{i + 1} }}\n" for i in range(n)) + f"type A{n} = Int",
    "secret records": lambda n: (
        "".join(f"type A{i} = {{ x: Secret A{i + 1} }}\n" for i in range(n)) + f"type A{n} = Int"
    ),
    "record cases": lambda n: (
        "".join(f"type A{i} = {{ x: < X A{i + 1} > }}\n" for i in range(n)) + f"type A{n} = {{ }}"
    ),
    "spreads": lambda n: (
        "".join(f"type A{i} = {{ x: {{ ...A{i + 1} }} }}\n" for i in range(n)) + f"type A{n} = {{ y: Int }}"
    ),
    "arguments": lambda n: (
        "type P a = { x: Array a }\ntype A0 a = < X a >\n"
        + "".join(f"type A{i} a = A{i - 1} (P a)\n" for i in range(1, n))
        + f"type R = A{n - 1} Int"
    ),
    "arguments of prelude types": lambda n: (
        "type A0 a = < X a >\n"
        + "".join(f"type A{i} a = A{i - 1} (Map (Array a))\n" for i in range(1, n))
        + f"type R = A{n - 1} Int"
    ),
    "functions": lambda n: (
        "fn f0(x) = x\n"
        + "".join(f"fn f{i}(x) = f{i - 1}(x)\n" for i in range(1, n))
        + f'type T = closed < T String >\n  by "x"\n  where T(s): f{n - 1}(len(s)) > 0\n  ok T("a")\n  bad T("")'
    ),
    "patterns": lambda n: (
        'pattern p0 = "a"\n'
        + "".join(f"pattern p{i} = p{i - 1}\n" for i in range(1, n))
        + f'type T = closed < T String >\n  by "x"\n  where T(s): s is p{n - 1}\n  ok T("a")\n  bad T("")'
    ),
}


@pytest.mark.parametrize("name", CHAINS)
def test_a_chain_of_any_length_loads_from_a_deep_caller(name: str) -> None:
    before = sys.getrecursionlimit()
    s = with_room(60, lambda: compile_schema(CHAINS[name](3000)))
    assert s.types and sys.getrecursionlimit() == before


def test_types_nested_as_deep_as_they_may_load_from_a_deep_caller() -> None:
    text = "type T = " + "{ x: " * 128 + "Int" + " }" * 128
    assert with_room(60, lambda: compile_schema(text)).types


def test_a_chain_of_imports_and_an_error_at_its_end() -> None:
    def files(last: str) -> dict[str, str]:
        chain = {f"f{i}.schema.haus": f"import ./f{i + 1} (T)\ntype U{i} = T\n" for i in range(1, 254)}
        # Each file defines `T` for the one before it.
        chain = {name: text.replace("(T)", f"(T{i + 1})").replace("= T", f"= T{i + 1}\ntype T{i} = T{i + 1}")
                 for i, (name, text) in enumerate(chain.items(), 1)}  # fmt: skip
        return {**chain, "f254.schema.haus": last}

    root = "import ./f1 (T1)\ntype R = { t: T1 }"
    s = with_room(80, lambda: haus.compile(Sources.make(root, files("type T254 = Int"))))
    assert s.decode("R", "{ t: 1 }") == {"t": 1}
    with pytest.raises(HausSchemaFileError) as e:
        with_room(80, lambda: haus.compile(Sources.make(root, files("type T254 = Nope"))))
    assert (e.value.code, e.value.line, e.value.column) == ("unknown-type", 1, 1)
    assert e.value.reason.startswith("./f1 (1:1): ./f2 (1:1): ") and e.value.reason.endswith("unknown type Nope")


# ── what is refused ───────────────────────────────────────────


@pytest.mark.parametrize(
    ("text", "code"),
    [
        ("type Q a = Q a", "unguarded-recursion"),
        ("type I a = a\ntype A = I A", "unguarded-recursion"),
        ("type I a = Secret a\ntype A = I (I A)", "unguarded-recursion"),
        ("type K a b = a\ntype A = K B A\ntype B = K A B", "unguarded-recursion"),
        ("type S = Q\ntype Q = { x: < Y { ...S } > }", "spread-cycle"),
        ("type P = { x: { ...R } }\ntype R = { y: { ...P } }", "spread-cycle"),
        ("type I a = a\ntype C = I R\ntype R = { ...C }", "spread-cycle"),
        ("type S = Secret R\ntype R = { }\ntype T = { ...S }", "invalid-spread"),
        ("type E = Result Int Int\ntype T = < ...E >", "invalid-spread"),
    ],
)
def test_recursion_and_spreads_through_names(text: str, code: str) -> None:
    assert refused(text).code == code


def test_recursion_that_is_guarded() -> None:
    s = compile_schema(
        "type K a b = a\ntype A = K { x?: A } B\ntype B = K Int A\ntype P a = { x: Array a }\ntype C = P R\n"
        "type R = { ...C, y?: B }\ntype L a = < C a (L { y: Int }) | N >\ntype M = L Int"
    )
    assert s.decode("A", "{ x: { } }") == {"x": {}}
    assert s.decode("R", "{ x: [{ x: [], y: 1 }] }") == {"x": ({"x": (), "y": 1},)}
    s.decode("M", "C(1, C({ y: 1 }, C({ y: 2 }, N)))")


# ── warnings ──────────────────────────────────────────────────


def test_warnings_are_cut_at_200_and_counted() -> None:
    s = compile_schema("".join(f"@w{i} type T{i} = Int\n" for i in range(230)))
    assert len(s.warnings) == 200 and s.file.warnings_left_out == 30
    assert [w.line for w in s.warnings] == list(range(1, 201))


def test_deprecated_advice_is_shown_whole() -> None:
    advice = "use New, " * 50
    (w,) = compile_schema(f'@deprecated("{advice}") type Old = Int\ntype A = Old').warnings
    assert w.message == f"Old is deprecated: {advice}"


def test_a_resolver_s_long_names_are_cut() -> None:
    class Resolver:
        def resolve(self, module: str, from_key: str | None) -> ResolvedModule:
            raise LookupError("x" * 100_000)

    long = "./" + "a" * 5000
    with pytest.raises(HausSchemaFileError) as e:
        parse_schema_file(f"import {long} (T)", resolver=Resolver())
    assert len(e.value.reason) < 5000 and long[:200] in e.value.reason and long[:300] not in e.value.reason
