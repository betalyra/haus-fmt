"""The memory that values and schemas hold (spec §7, "Memory"), as `tracemalloc` counts it: what Python allocated and
still holds, whoever asked for it. The shapes are those of fuzz/src/plain/worst-cells.ts.

The native core's results are Python objects too, which `tracemalloc` sees. What Rust allocates for itself it doesn't:
what is left of that once a call returns is a table of at most 4096 names, and a plan of each type decoded with.
The limits hold both ways.

The limits are at most twice what was measured, of the two ways the larger; those of load-ranges and load-calls, which
hold next to nothing, are some 400 KB in all. To measure again:

    HAUS_PURE=1 uv run pytest tests/test_memory.py -s      (and without HAUS_PURE, with the native core)
"""

from __future__ import annotations

import gc
import tracemalloc
from collections.abc import Callable

import pytest

import haus
from haus.schema import compile_schema

TEXT = 1 << 15
"""The characters of a text: enough for numbers that don't change with it, and few, as tracing makes Python slow."""


def judge(what: str, make: Callable[[], object], size: int, unit: str, limit: float) -> None:
    """Fails if what `make` gives holds more than `limit` bytes for each of `size` units."""
    gc.collect()
    tracemalloc.start()
    try:
        result = make()
        gc.collect()
        held, peak = (n / size for n in tracemalloc.get_traced_memory())
        del result
    finally:
        tracemalloc.stop()
    print(f"\n{what}: {held:.3f} bytes held for each {unit}, at most {limit}; {peak:.3f} at the peak", end="")
    assert held <= limit, f"{what}: {held:.3f} bytes held for each {unit}, at most {limit}"


def joined(n: int, by: str, part: Callable[[int], str]) -> str:
    return by.join(map(part, range(n)))


@pytest.mark.parametrize(
    ("name", "schema", "piece", "parsed", "decoded"),  # the piece is repeated in an array
    [
        ("ints", "type Root = Array Int", "1", 40, 7),
        ("any", "type Root = Array Any", "1", 40, 40),
        ("records", "type Root = Array { a: Int }", "{a:1}", 90, 60),
        ("absent", f"type Root = Array {{ {joined(1000, ', ', lambda i: f'f{i}?: Int')} }}", "{}", 90, 40),
        ("variants", "type Root = Array < A | B >", "A", 100, 50),
        ("strings", "type Root = Array String", '"a"', 20, 4),
        ("string", "type Root = Array String", f'"{"a" * (TEXT - 16)}"', 2, 2),
        ("secrets", "type S = Secret (Secret (Secret (Secret Int)))\ntype Root = Array S", "1", 40, 150),
        (
            "operations",
            'type T = closed < T Int32 >\n  by "worst"\n'
            f"  where T(a): {joined(48, ', ', lambda i: f'a + {i} < 1000')}\n"
            "  ok T(1)\n  bad T(2000)\ntype Root = Array T",
            "T(1)",
            50,
            40,
        ),
    ],
    ids=["ints", "any", "records", "absent", "variants", "strings", "string", "secrets", "operations"],
)
def test_a_value_holds_little_for_each_character(
    name: str, schema: str, piece: str, parsed: float, decoded: float
) -> None:
    """The value of a text, and what decoding the text gives. The text itself isn't counted."""
    root = compile_schema(schema)["Root"]
    text = f"[{f'{piece},' * ((TEXT - 2) // (len(piece) + 1))}]"
    root.parse(f"[{piece}]")  # what a first call leaves in caches isn't the result's
    judge(f"{name}, parsed", lambda: haus.parse(text), len(text), "character", parsed)
    judge(f"{name}, decoded", lambda: root.parse(text), len(text), "character", decoded)


@pytest.mark.parametrize(
    ("name", "cost", "limit", "schema"),
    [
        (
            "load-spreads",
            4_202_432,
            1,
            "type R0 = { f0: Int }\n"
            + joined(509, "", lambda i: f"type R{i + 1} = {{ ...R{i}, f{i + 1}: Int }}\n")
            + "type Root = R509",
        ),
        (
            "load-instances",
            4_064_064,
            4,
            f"type G a = {{ {joined(500, ', ', lambda i: f'f{i}: a')} }}\n"
            + joined(125, "", lambda i: f"type A{i} = {{ x{i}: Int }}\ntype U{i} = G A{i}\n")
            + f"type Root = {{ {joined(125, ', ', lambda i: f'u{i}: U{i}')} }}",
        ),
        (
            "load-ranges",
            4_516_757,
            0.1,
            "chars c = "
            + joined(9000, " | ", lambda i: f'"{chr(0x4E00 + 2 * i)}"')
            + "\n"
            + joined(
                15,
                "",
                lambda k: (
                    f"pattern p{k} = "
                    + joined(30, " ", lambda i: f'"{chr(0x3000 + i)}".."{chr(0x9FFF0 + i)}"')
                    + " c\n"
                ),
            )
            + "type Root = Int",
        ),
        (
            "load-calls",
            3_328_256,
            0.1,
            f"fn f(x) = x{' + 1' * 50}\nfn pick(a, b) = a\n"
            'type Root = closed < T String >\n  by "worst"\n'
            f"  where T(s): pick(len(s), {joined(1000, ' + ', lambda i: f'f({i})')}) < 9\n"
            f'  ok T("a")\n  bad T("{"a" * 20}")',
        ),
    ],
    ids=["spreads", "instances", "ranges", "calls"],
)
def test_a_schema_holds_little_for_each_point_of_its_load_cost(name: str, cost: int, limit: float, schema: str) -> None:
    """The cost of spec §14, about a quarter of the budget."""
    judge(name, lambda: compile_schema(schema), cost, "point of load cost", limit)
