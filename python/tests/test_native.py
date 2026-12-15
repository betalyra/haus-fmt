"""The native core (haus._native, _accel.py) against the pure Python code, on the conformance suites.

Every text of test-suite/ (each `.haus` file, and each string in the suites' case files, most of them
inputs) is read, formatted and written both ways in one process: with the native core, and with it
switched off (`_accel.native` set to None). The results must be the same: the values (with their key
order, the spelling of their numbers and the depth and size each container records), the errors
(class, code, message, hint, expected, found, offset, line and column), and the text written, byte for
byte. The whole test suite also runs both ways (`HAUS_PURE=1`, README.md).

Skipped without the native core. `HAUS_EXPECT_NATIVE=1` (CI's native run) makes its absence a failure.
"""

from __future__ import annotations

import os
from collections.abc import Callable, Generator, Iterator
from contextlib import contextmanager
from pathlib import Path

import pytest

import haus
from haus import (
    Array,
    Bytes,
    Limits,
    Number,
    Record,
    String,
    Value,
    Variant,
    _accel,  # pyright: ignore[reportPrivateUsage]
)
from haus._parser import native_limits
from haus._value import array_unchecked, depth_of, size_of, variant_unchecked

SUITE = Path(__file__).resolve().parents[2] / "test-suite"


def test_native_core_is_loaded_when_expected() -> None:
    """`haus.NATIVE` says whether the native core is in use: `HAUS_PURE=1` switches it off, and CI's native run
    (`HAUS_EXPECT_NATIVE=1`) must have it."""
    assert isinstance(haus.NATIVE, bool)
    assert (_accel.native is not None) is haus.NATIVE
    if os.environ.get("HAUS_EXPECT_NATIVE", "") not in ("", "0"):
        assert haus.NATIVE, "HAUS_EXPECT_NATIVE is set, but haus._native isn't loaded"
    if os.environ.get("HAUS_PURE", "") not in ("", "0"):
        assert not haus.NATIVE


needs_native = pytest.mark.skipif(_accel.native is None, reason="no native core (pure wheel, or HAUS_PURE=1)")


@contextmanager
def pure() -> Generator[None]:
    """The pure Python code only, while in the block."""
    saved = _accel.native
    _accel.native = None
    try:
        yield
    finally:
        _accel.native = saved


def shape(v: Value) -> object:
    """Everything about a value: its class, parts in order, and the depth and size it records."""
    match v:
        case Number(text):
            return ("Number", text)
        case String(s):
            return ("String", s)
        case Bytes(data):
            return ("Bytes", data)
        case Array(items):
            return ("Array", depth_of(v), size_of(v), tuple(shape(x) for x in items))
        case Record(fields):
            return ("Record", depth_of(v), size_of(v), tuple((k, shape(x)) for k, x in fields.items()))
        case Variant(tag, args):
            return ("Variant", tag, depth_of(v), size_of(v), tuple(shape(x) for x in args))


def outcome(f: Callable[..., object], args: tuple[object, ...], kwargs: dict[str, object]) -> object:
    """What `f(*args, **kwargs)` returns, or everything about the error it raises."""
    try:
        result = f(*args, **kwargs)
    except haus.HausError as e:
        place = (e.offset, e.line, e.column) if isinstance(e, haus.HausSyntaxError) else None
        return ("error", type(e).__name__, str(e), e.to_json(), place)
    if isinstance(result, list):
        return [shape(v) for v in result]  # pyright: ignore[reportUnknownVariableType, reportUnknownArgumentType]
    if isinstance(result, (Number, String, Bytes, Array, Record, Variant)):
        return shape(result)
    return result


def same(f: Callable[..., object], /, *args: object, **kwargs: object) -> object:
    """The outcome of `f(*args, **kwargs)`, the same with and without the native core."""
    fast = outcome(f, args, kwargs)
    with pure():
        slow = outcome(f, args, kwargs)
    assert fast == slow
    return fast


def stream_values(chunks: list[str] | list[bytes], max_value_length: int = haus.DEFAULT_MAX_VALUE_LENGTH) -> object:
    return list(haus.parse_stream(chunks, max_value_length=max_value_length))


# ── the texts ──

LIMITS = (
    haus.DEFAULT_LIMITS,
    Limits(max_depth=3, max_number_length=8, max_exponent=20, max_string_length=6),
    Limits(max_depth=0),
    Limits(max_depth=256, max_number_length=0, max_exponent=0, max_string_length=0),
)


def strings(v: Value) -> Iterator[str]:
    """Every string in a value."""
    match v:
        case String(s):
            yield s
        case Array(items) | Variant(_, items):
            for x in items:
                yield from strings(x)
        case Record(fields):
            for x in fields.values():
                yield from strings(x)
        case _:
            pass


RAW: dict[str, bytes] = {}
"""The files of the suites that aren't UTF-8."""


def suite_texts() -> dict[str, list[str]]:
    """The texts of each file of the suites: the file, and the strings in it."""
    out: dict[str, list[str]] = {}
    for path in sorted(SUITE.rglob("*.haus")):
        try:
            text = path.read_bytes().decode("utf-8")
        except UnicodeDecodeError:
            RAW[str(path.relative_to(SUITE))] = path.read_bytes()
            continue
        texts = [text]
        try:
            with pure():
                values = haus.parse_all(text)
        except haus.HausError:
            values = []
        texts += sorted({s for v in values for s in strings(v)})
        out[str(path.relative_to(SUITE))] = texts
    return out


EXTRA = [
    # Raw U+2028 / U+2029 in strings, keys and comments; escapes of every kind.
    '{ "a\u2028b": "c\u2029d", e: "\\u{2028}" } // \u2028',
    '"\\u{7F} \\u{9F} \\u{202E} \\u{2066} \\" \\\\ \\t \\r \\n \\u{0}"',
    '"""\n  a "" """ \\u{202A}\n  b\\r\\t \n  """',
    'T("line\\nbreak", [1, 2], { a: "x\\ny" })',
    # Numbers in every spelling.
    "[0x_1, 0xFF, -0x0, 0b101, -0b0, 1_000, 1E+05, 1e-0, -0.0e-000, 12.50e+1_0]",
    "0x" + "F" * 829,
    "0x" + "F" * 830,
    "1e6144",
    "1e6145",
    "-" + "9" * 999,
    "9" * 1001,
    # Nesting at and beyond the Rust parser's depth limit.
    "[" * 256 + "]" * 256,
    "[" * 257 + "]" * 257,
    "Some(" * 200 + "1" + ")" * 200,
    "A { a: " * 120 + "1" + " }" * 120,
    # A byte order mark, directives, lone surrogates, lone CRs.
    "\ufeff{ a: 1 }",
    "\ufeff",
    "#haus 2\n1",
    '"\ud800"',
    '{ a: "x" } \udfff',
    "1,\r2",
    "",
    "1, 2, 3,",
    'x"00 ff 0A"',
    "{ a: 1, a: 2 }",
    "Tag\n{ a: 1 }",
    "[1 2]",
]

TEXTS = suite_texts()


def texts_of(name: str) -> list[str]:
    return EXTRA if name == "extra" else TEXTS[name]


FILES = ["extra", *TEXTS]


@needs_native
@pytest.mark.parametrize("name", FILES)
def test_parse(name: str) -> None:
    for text in texts_of(name):
        for limits in LIMITS:
            same(haus.parse_all, text, limits=limits)
        same(haus.parse, text)
        same(haus.parse_bytes, text.encode("utf-8", "surrogatepass"))


@needs_native
@pytest.mark.parametrize("name", sorted(RAW))
def test_bytes_that_are_not_utf8(name: str) -> None:
    data = RAW[name]
    same(haus.parse_bytes, data)
    same(haus.has_comments, data)
    for style in ("pretty", "compact", "minimised"):
        same(haus.format, data, style=style)
    same(stream_values, [data[:3], data[3:]])


@needs_native
@pytest.mark.parametrize("name", FILES)
def test_format(name: str) -> None:
    for text in texts_of(name):
        same(haus.has_comments, text)
        for style in ("pretty", "compact", "minimised"):
            for stream in (False, True):
                same(haus.format, text, style=style, stream=stream)
            same(haus.format, text.encode("utf-8", "surrogatepass"), style=style)
            same(haus.format, text, style=style, limits=LIMITS[1])
        for indent, width in ((0, 0), (4, 20), (1, 1000)):
            same(haus.format, text, indent=indent, width=width)


@needs_native
@pytest.mark.parametrize("name", FILES)
def test_write(name: str) -> None:
    for text in texts_of(name):
        try:
            with pure():
                values = haus.parse_all(text)
        except haus.HausError:
            continue
        same(haus.hash_all, values)
        for v in values:
            same(haus.canonical, v)
            same(haus.stringify, v)
        for style in ("pretty", "compact", "minimised"):
            for stream in (False, True):
                same(haus.stringify_all, values, style=style, stream=stream)
            for indent, width in ((0, 0), (4, 20), (1, 1000)):
                same(haus.stringify_all, values, style=style, indent=indent, width=width)


@needs_native
@pytest.mark.parametrize("name", FILES)
def test_stream(name: str) -> None:
    """Streams parse their values with the parser: whole, and split into pieces of 7 characters."""
    for text in texts_of(name):
        same(stream_values, [text])
        same(stream_values, [text[i : i + 7] for i in range(0, len(text), 7)], max_value_length=50)


@needs_native
def test_the_native_core_does_the_work() -> None:
    """It parses, formats and writes every valid file of the suites itself, without the pure code."""
    core = _accel.native
    assert core is not None
    args = native_limits(haus.DEFAULT_LIMITS)
    assert args is not None
    paths = sorted((SUITE / "valid").glob("*.haus")) + sorted((SUITE / "format").rglob("*.haus"))
    assert len(paths) > 80
    for path in paths:
        text = path.read_bytes().decode("utf-8")
        values = core.parse(text, *args)
        assert values is not None, path
        for style in ("pretty", "compact", "minimised"):
            assert core.format(text, style, 2, 80, False, *args) is not None, path
            assert core.stringify(tuple(values), style, 2, 80, False) is not None, path
        assert core.has_comments(text, *args) is not None, path
        assert all(core.canonical(v) is not None for v in values), path


@needs_native
def test_values_built_in_code() -> None:
    """Values as the constructors build them, and the deepest a parser makes."""
    deep: Value = Number("1")
    for i in range(300):
        deep = variant_unchecked("Some", (array_unchecked((deep,)),)) if i < 200 else variant_unchecked("T", (deep,))
    values: list[Value] = [
        Record({"b": Number("1E+05"), "a": Variant("Ok"), "x-y": String("\u2028\t\x7f"), "": Bytes(b"\x00\xff")}),
        Variant("Money", (Number("7.90"), Variant("EUR"))),
        Variant("T", (Record({}),)),
        Variant("T", (Record({"a": String("multi\nline  ")}),)),
        Array([String('a """ b\n\\ \r'), String("x\u202e\n\t")]),
        deep,
    ]
    for v in values:
        same(haus.canonical, v)
        same(haus.hash, v)
        for style in ("pretty", "compact", "minimised"):
            same(haus.stringify, v, style=style, width=30)
    same(haus.equals, values[0], values[1])
    same(haus.compare, values[0], values[1])


@needs_native
def test_changed_values_fall_back() -> None:
    """A value changed after it was built: the native core leaves it to the pure code, which says so."""
    a = Array([Number("1")])
    object.__setattr__(a, "items", (a, a))
    for style in ("pretty", "minimised"):
        with pytest.raises(haus.HausEncodeError) as e:
            haus.stringify(a, style=style)
        assert e.value.code == "value-changed"
    with pytest.raises(haus.HausEncodeError) as e:
        haus.canonical(a)
    assert e.value.code == "value-changed"
    r = Record({"a": Number("1")})
    object.__setattr__(r, "fields", {"a": Number("1")})  # a dict, not the read-only view
    same(haus.canonical, r)
