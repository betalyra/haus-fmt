"""Reading, writing and comparing take time linear in the text however deep it is nested (spec §7, §9.8): the same
payload takes about as long inside 200 levels as inside one or three.

An operation that copies the rest of the value, or of the text, at each level takes many times as long, and only here:
a document of ordinary depth hides it, and nesting without a payload (test_linear.py) has nothing to copy.
"""

from __future__ import annotations

import gc
import time
from collections.abc import Callable
from dataclasses import dataclass
from typing import TypeVar

import pytest

import haus
from haus import StreamReader, Style, Value
from haus.schema import SchemaType, compile_schema

T = TypeVar("T")

RATIO = 8
"""How many times longer the deep value may take. The levels themselves cost a little; copying the payload in each
gives 15 and more."""
TRIES = 8
"""How many times the two are timed; the best of each counts."""
ROUNDS = 3
"""How often that is done again, with values made anew, before it is a failure: a busy machine, or where the values
happen to lie in memory, can slow one of them down each time. Copying at each level does so in every round."""
FLOOR = 500e-6
"""The least time that counts for the shallow value, in seconds: where an operation shares its parts, or is native, the
levels themselves are most of the time."""

SCHEMA = compile_schema("""
type Nested = < L (Array Nested) | R { a: Nested } | Ones (Array Int) | Lines (Array String) >
type Raw = Any
""")

ONES = "[" + "1," * 10_000 + "1]"
LINES = "[" + ('"' + "x" * 10_000 + '",') * 100 + '""]'
"""Long lines, so that the indentation of 200 levels is little beside them. Copying their text costs more than reading
it, as for ones copying the items does."""


@dataclass(frozen=True)
class Nesting:
    """A payload inside levels of records, arrays and variants: `open` is repeated once, or `deep` times."""

    open: str
    close: str
    deep: int
    payload: str
    type: SchemaType

    def text(self, levels: int) -> str:
        return self.open * levels + self.payload + self.close * levels

    def commented(self, levels: int) -> str:
        """The text with a comment at every level and in the payload."""
        opened = f"{self.open.rstrip()} // level\n" * levels
        return opened + self.payload.replace("[", "[ // first\n", 1) + self.close * levels

    def value(self, levels: int) -> Value:
        return haus.parse(self.text(levels))

    def decoded(self, levels: int) -> object:
        return self.type.parse(self.text(levels))


NESTINGS = {
    "ones in arrays": Nesting("[", "]", 199, ONES, SCHEMA["Raw"]),
    "lines in arrays": Nesting("[", "]", 199, LINES, SCHEMA["Raw"]),
    "ones in records": Nesting('{"a": ', "}", 199, ONES, SCHEMA["Raw"]),
    "ones in all kinds": Nesting("L([R { a: ", " }])", 66, f"Ones({ONES})", SCHEMA["Nested"]),
    "lines in all kinds": Nesting("L([R { a: ", " }])", 66, f"Lines({LINES})", SCHEMA["Nested"]),
}


def seconds(f: Callable[[], object]) -> float:
    start = time.perf_counter()
    f()
    return time.perf_counter() - start


def assert_same_time(n: Nesting, make: Callable[[int], T], run: Callable[[T], object]) -> None:
    """`run` on `make(deep)` takes at most `RATIO` times what it takes on `make(1)`."""
    rounds = [timed(make(1), make(n.deep), run)]
    while rounds[-1][0] >= RATIO and len(rounds) < ROUNDS:
        rounds.append(timed(make(1), make(n.deep), run))
    ratio, few, many = rounds[-1]
    if ratio >= RATIO:
        pytest.fail(f"at 200 levels it takes {ratio:.1f} times as long ({few * 1000:.2f} ms, {many * 1000:.2f} ms)")
    print(f"{ratio:.2f} ({few * 1000:.2f}, {many * 1000:.2f})")


def timed(shallow: T, deep: T, run: Callable[[T], object]) -> tuple[float, float, float]:
    """How many times longer `run` takes on `deep`, and the best time of each."""
    few = many = float("inf")
    ratio = 0.0
    collecting = gc.isenabled()
    # A collection costs time for every object alive, not for the work being timed.
    gc.disable()
    try:
        for i in range(TRIES):
            few = min(few, seconds(lambda: run(shallow)))
            many = min(many, seconds(lambda: run(deep)))
            ratio = many / max(few, FLOOR)
            if i > 0 and ratio < RATIO:
                break
    finally:
        if collecting:
            gc.enable()
    return ratio, few, many


def streamed(text: str) -> None:
    reader = StreamReader()
    assert sum(len(reader.push(text[i : i + 64])) for i in range(0, len(text), 64)) == 1


ON_TEXT: dict[str, Callable[[Nesting, str], object]] = {
    "parse": lambda _, text: haus.parse(text),
    "typed parse": lambda n, text: n.type.parse(text),
}

ON_VALUES: dict[str, Callable[[Nesting, Value], object]] = {
    "canonical": lambda _, v: haus.canonical(v),
    "hash": lambda _, v: haus.hash(v),
    "decode": lambda n, v: n.type.decode(v),
    "write self-describing JSON": lambda _, v: haus.to_haus_json(v),
}

ON_DECODED: dict[str, Callable[[Nesting, object], object]] = {
    "encode": lambda n, x: n.type.encode(x),
    "typed canonical": lambda n, x: n.type.canonical(x),
    "write JSON": lambda n, x: n.type.to_json(x),
}


@pytest.fixture(params=NESTINGS)
def nesting(request: pytest.FixtureRequest) -> Nesting:
    return NESTINGS[request.param]


@pytest.mark.parametrize("name", ON_TEXT)
def test_reading(name: str, nesting: Nesting) -> None:
    assert_same_time(nesting, nesting.text, lambda text: ON_TEXT[name](nesting, text))


def test_the_stream_reader(nesting: Nesting) -> None:
    assert_same_time(nesting, lambda levels: nesting.text(levels) + ",", streamed)


@pytest.mark.parametrize("style", ["minimised", "compact", "pretty"])
def test_formatting(style: Style, nesting: Nesting) -> None:
    if style == "pretty" and "1,1" in nesting.payload:
        pytest.skip("the indentation of 200 levels before each one is most of the text")
    assert_same_time(nesting, nesting.commented, lambda text: haus.format(text, style=style))
    assert_same_time(nesting, nesting.value, lambda v: haus.stringify(v, style=style))


@pytest.mark.parametrize("name", ON_VALUES)
def test_values(name: str, nesting: Nesting) -> None:
    assert_same_time(nesting, nesting.value, lambda v: ON_VALUES[name](nesting, v))


@pytest.mark.parametrize("name", ON_DECODED)
def test_typed_values(name: str, nesting: Nesting) -> None:
    assert_same_time(nesting, nesting.decoded, lambda x: ON_DECODED[name](nesting, x))


def test_comparing(nesting: Nesting) -> None:
    def pair(levels: int) -> tuple[Value, Value]:
        """Two values of the same content: one compared with itself may be equal at once."""
        return nesting.value(levels), nesting.value(levels)

    assert_same_time(nesting, pair, lambda values: haus.equals(*values))
    assert_same_time(nesting, pair, lambda values: haus.compare(*values))


def test_reading_json(nesting: Nesting) -> None:
    assert_same_time(nesting, lambda levels: haus.to_haus_json(nesting.value(levels)), haus.from_haus_json)
    assert_same_time(nesting, lambda levels: nesting.type.to_json(nesting.decoded(levels)), nesting.type.from_json)
    if nesting.payload.startswith("["):
        assert_same_time(nesting, nesting.text, haus.import_json)
