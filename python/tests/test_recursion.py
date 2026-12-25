"""Python's call stack (spec §7): every path over a value reaches the supported depth wherever it is called from, and
leaves the recursion limit alone, which belongs to the application. A caller with no stack left gets a haus error."""

from __future__ import annotations

import sys
from collections.abc import Callable, Iterator
from typing import TypeVar

import pytest

import haus
from haus import Limits
from haus._steps import Later, Step, call_later, run, then
from haus.schema import compile_schema

T = TypeVar("T")

DEEP = Limits(max_depth=haus.MAX_SUPPORTED_DEPTH)
WORKS = 178
"""Free frames that are enough for any value here at the supported depth, as the README says: 174 measured on 3.11,
whose limit counts some C calls too, 172 on 3.12 and 3.15, and up to four for the tests' own functions. A rule in a
secret, with a codec, at every level takes the most."""
HAUS_ERROR = 10
"""Free frames from which a call that needs more gives a haus error: 7 measured on 3.11, 4 on 3.12 and 3.15, and the
tests' own."""
SCHEMA = compile_schema("""
type Tree = { x?: Tree, y?: Array Tree, z?: Ruled, m?: Map Tree, s?: Secret Tree, o?: Maybe Tree, a?: Any }
type Ruled = closed < Ruled String Tree | Deeper { r: Secret Ruled } >
  by "test"
  where Ruled(s, _): len(s) < 4
  ok  Ruled("a", {})
  bad Ruled("aaaa", {})
""")
CODED = SCHEMA.with_codec(
    haus.Codec(SCHEMA["Tree"].id, lambda x: ("tree", x), lambda x: x[1]),
    haus.Codec(SCHEMA["Ruled"].id, lambda x: ("ruled", x), lambda x: x[1]),
)


@pytest.fixture(autouse=True)
def the_recursion_limit_stays() -> Iterator[None]:
    before = sys.getrecursionlimit()
    yield
    assert sys.getrecursionlimit() == before


def free_frames() -> int:
    """How many more frames fit above the caller's. Found by using them up: before 3.12 the limit counts C calls too,
    such as pytest's, which the frames on the stack don't show."""
    try:
        return 1 + free_frames()
    except RecursionError:
        return 0


def with_room(free: int, f: Callable[[], T]) -> T:
    """`f()`, called where `free` more Python frames fit, `f`'s own included."""

    def down(n: int) -> T:
        return f() if n <= 1 else down(n - 1)

    return down(free_frames() - free)


def nested(levels: int) -> dict[str, str]:
    """Trees `levels` deep, each through other types."""
    n = levels // 2
    return {
        "records": "{ x: " * levels + "{}" + " }" * levels,
        "arrays": "{ y: [" * n + "{}" + "] }" * n,
        "rules": '{ z: Ruled("a", ' * n + "{}" + ") }" * n,
        "maps": '{ m: { "a b": ' * n + "{}" + " } }" * n,
        "secrets": "{ s: " * levels + "{}" + " }" * levels,
        "maybes": "{ o: Some(" * n + "{}" + ") }" * n,
        "rules in secrets": "{ z: " + "Deeper { r: " * (levels - 2) + 'Ruled("a", {})' + " }" * (levels - 2) + " }",
        "any": "{ a: " + "T { a: " * (levels - 1) + "1" + " }" * (levels - 1) + " }",
    }


def round_trips(text: str, limits: Limits, *, coded: bool) -> dict[str, Callable[[], object]]:
    """Every public path over a value nested as `text`, and what it gives."""
    value = haus.parse(text, limits=limits)
    canonical = haus.canonical(value)
    self_describing = haus.to_haus_json(value)
    t = (CODED if coded else SCHEMA)["Tree"]
    host = t.decode(value, limits=limits)
    json = t.to_json(host, limits=limits, reveal_secrets=True)

    def same(f: Callable[[], object]) -> Callable[[], object]:
        return lambda: f() == canonical

    def written(host: object) -> str:
        return t.canonical(host, limits=limits, reveal_secrets=True)

    return {
        "parse": same(lambda: haus.canonical(haus.parse(text, limits=limits))),
        "stream": same(lambda: haus.canonical(next(haus.parse_stream([text + ","], limits=limits)))),
        "format": same(lambda: haus.canonical(haus.parse(haus.format(text, limits=limits), limits=limits))),
        "minimised": lambda: haus.format(text, style="minimised", limits=limits) == canonical + "\n",
        "stringify": same(lambda: haus.canonical(haus.parse(haus.stringify(value, indent=0), limits=limits))),
        "to_haus_json": lambda: haus.to_haus_json(value) == self_describing,
        "from_haus_json": same(lambda: haus.canonical(haus.from_haus_json(self_describing, limits=limits))),
        "decode": same(lambda: written(t.decode(value, limits=limits))),
        "typed parse": same(lambda: written(t.parse(text, limits=limits))),
        "to_json": lambda: t.to_json(host, limits=limits, reveal_secrets=True) == json,
        "from_json": same(lambda: written(t.from_json(json, limits=limits))),
    }


@pytest.mark.parametrize("coded", [False, True], ids=["plain", "codec"])
@pytest.mark.parametrize("name", nested(2))
def test_every_path_reaches_the_supported_depth_from_a_deep_caller(name: str, coded: bool) -> None:
    text = nested(haus.MAX_SUPPORTED_DEPTH - 2)[name]
    for path, works in round_trips(text, DEEP, coded=coded).items():
        assert with_room(WORKS, works), path


@pytest.mark.parametrize("name", nested(2))
def test_errors_deep_down_have_their_place(name: str) -> None:
    text = nested(400)[name]
    inner = "{}" if "{}" in text else "1"
    with pytest.raises(haus.HausSyntaxError) as syntax:
        with_room(WORKS, lambda: haus.parse(text.replace(inner, "[1 2]"), limits=DEEP))
    assert (syntax.value.code, syntax.value.offset) == ("missing-comma", text.index(inner) + 3)
    if name == "any":
        return
    with pytest.raises(haus.schema.HausDecodeError) as e:
        with_room(WORKS, lambda: SCHEMA["Tree"].parse(text.replace(inner, "{ y: 1 }"), limits=DEEP))
    if "secrets" in name:  # at the outermost secret, saying nothing of what is in it
        assert e.value.code == "invalid-secret" and e.value.path in (("s",), ("z", "r"))
    else:
        assert e.value.code == "type-mismatch" and len(e.value.path) >= 400 and e.value.path[-1] == "y"
    assert e.value.__context__ is None and e.value.__cause__ is None


def test_a_secret_deep_down_hides_its_errors() -> None:
    """An error found on the stack `run` keeps is concealed as one raised at once, with no trace of it left."""
    text = "{ x: " * 60 + '{ s: { x: { x: { y: "sk-1" } } } }' + " }" * 60
    with pytest.raises(haus.schema.HausDecodeError) as e:
        SCHEMA["Tree"].parse(text)
    assert (e.value.code, e.value.path) == ("invalid-secret", ("x",) * 60 + ("s",))
    assert "sk-1" not in str(e.value) and e.value.__context__ is None and e.value.__cause__ is None


@pytest.mark.parametrize("free", [HAUS_ERROR, 11, 12, 13, 14, 15, 16, 18, 20, 24, 30, 50, 80])
def test_a_caller_without_room_gets_a_haus_error(free: int) -> None:
    """Never a `RecursionError`, which would say nothing of haus, but for the last few frames of the stack."""
    for text in nested(60).values():
        for path, works in round_trips(text, DEEP, coded=False).items():
            try:
                assert with_room(free, works), path
            except haus.HausError as e:
                assert e.code == "nesting-too-deep" and "recursion limit" in e.reason, path
                assert e.to_json()["code"] == e.code and e.hint and str(e)  # as whole as one built as usual


# ── _steps ───────────────────────────────────────────────────


def test_steps_pass_results_and_errors_as_calls_do() -> None:
    def fails(n: int) -> Step[int]:
        if n == 0:
            raise KeyError("inner")
        x: int = yield Later(fails(n - 1))
        return x

    def recovers() -> Step[str]:
        try:
            yield Later(fails(10_000))
        except KeyError:
            pass
        else:
            return "no error"
        # Raised after the `except`: the error caught isn't its context.
        raise ValueError("outer")

    with pytest.raises(ValueError, match="outer") as e:
        run(Later(recovers()))
    assert e.value.__context__ is None

    def countdown(n: int) -> int | Later:
        """A result that is a `Later` itself, over and over: no stack grows."""
        return call_later(countdown, n - 1) if n else 0

    assert run(countdown(50_000)) == 0
    assert run(then(countdown(3), str)) == "0" and then(7, str) == "7" and run(7) == 7
