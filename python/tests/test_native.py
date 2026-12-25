"""The native core (haus._native, _accel.py) against the pure Python code, on the conformance suites.

Every text of test-suite/ (each `.haus` file, and each string in the suites' case files, most of them
inputs) is read, formatted and written both ways in one process: with the native core, and with it
switched off (`_accel.native` set to None). The results must be the same: the values (with their key
order, the spelling of their numbers and the depth and size each container records), the errors
(class, code, message, hint, expected, found, offset, line and column), and the text written, byte for
byte. The whole test suite also runs both ways (`HAUS_PURE=1`, README.md).

Decoding with a schema (`SchemaType.parse` and `decode`) is compared the same way on the schema suite
(every input with every type of its schema, with several limits and step budgets) and the examples:
the host values (their classes, dict key order, a secret's value, a float's bits) or the errors.

Skipped without the native core. `HAUS_EXPECT_NATIVE=1` (CI's native run) makes its absence a failure.
"""

from __future__ import annotations

import os
import struct
import threading
from collections.abc import Callable, Generator, Iterator, Sequence
from contextlib import contextmanager
from pathlib import Path
from typing import Any, cast
from uuid import UUID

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
    _decode,  # pyright: ignore[reportPrivateUsage]
)
from haus._parser import native_limits
from haus._value import array_unchecked, depth_of, size_of, variant_unchecked
from haus.schema import (
    Nothing,
    Schema,
    SchemaType,
    Secret,
    Some,
    Tagged,
    Unknown,
    compile_schema,
    date_as_date,
    decimal_as_decimal,
)

SUITE = Path(__file__).resolve().parents[2] / "test-suite"
EXAMPLES = Path(__file__).resolve().parents[2] / "examples"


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


# ── decoding with a schema ──

SPECIAL_FLOATS = tuple(_decode._SPECIAL_FLOATS.values())  # pyright: ignore[reportPrivateUsage]
"""The pure code's NaN and infinities: a decoded NaN is this very object."""


def host(x: object) -> tuple[object, ...]:
    """Everything about a decoded value: each part's class exactly, a dict's key order, a secret's value, a
    float's bits and whether it is the pure code's own NaN or infinity object. In pre-order, each container with
    its number of parts, so that comparing two takes no recursion however deep the value is."""
    out: list[object] = []
    todo = [x]
    while todo:
        x = todo.pop()
        t = type(x)
        parts: Sequence[object] = ()
        if t is Secret:
            out.append("Secret")
            parts = (cast("Secret[object]", x).expose(),)
        elif t is Some:
            out.append("Some")
            parts = (cast("Some[object]", x).value,)
        elif t is Nothing:
            out.append("Nothing")
        elif t is Tagged:
            tagged = cast("Tagged", x)
            out += ("Tagged", type(tagged.tag), tagged.tag)
            parts = (tagged.payload,)
        elif t is Unknown:
            out += ("Unknown", shape(cast("Unknown", x).value))
        elif t is dict:
            fields = cast("dict[object, object]", x)
            out += ("dict", tuple((type(k), k) for k in fields))
            parts = tuple(fields.values())
        elif t is tuple or t is list:  # a list: the values of a stream
            parts = cast("Sequence[object]", x)
            out += (t.__name__, len(parts))
        elif t is float:
            f = cast("float", x)
            out += ("float", struct.pack(">d", f), tuple(f is s for s in SPECIAL_FLOATS))
        elif t in (Number, String, Bytes, Array, Record, Variant):
            out.append(shape(cast("Value", x)))
        elif t in (str, int, bool, bytes):
            out += (t.__name__, x)
        elif t is UUID:
            out += ("UUID", x)
        else:
            out += ("codec", t.__name__, repr(x))  # a codec's host value (`datetime.date`, `decimal.Decimal`)
        todo += reversed(parts)
    return tuple(out)


def decoded(f: Callable[..., object], args: tuple[object, ...], kwargs: dict[str, object]) -> object:
    """What `f(*args, **kwargs)` decodes, or everything about the error it raises."""
    try:
        result = f(*args, **kwargs)
    except haus.HausError as e:
        place = (e.offset, e.line, e.column) if isinstance(e, haus.HausSyntaxError) else None
        cause = e.__cause__
        return ("error", type(e).__name__, str(e), e.to_json(), place, None if cause is None else repr(cause))
    except Exception as e:  # the pure code's own failures (a codec's or rule's), the same either way
        return ("exception", type(e).__name__, str(e))
    return host(result)


def same_decoded(f: Callable[..., object], /, *args: object, **kwargs: object) -> object:
    """What `f(*args, **kwargs)` decodes, the same with and without the native core."""
    fast = decoded(f, args, kwargs)
    with pure():
        slow = decoded(f, args, kwargs)
    assert fast == slow
    return fast


SCHEMA_SUITE = SUITE / "schema"
SCHEMAS = sorted(p.name.removesuffix(".schema.haus") for p in SCHEMA_SUITE.glob("*.schema.haus"))

DECODE_LIMITS = (
    Limits(max_depth=2, max_number_length=8, max_exponent=20, max_string_length=6),
    Limits(max_depth=0),
    Limits(max_depth=1),
    Limits(max_nodes=0),
    Limits(max_nodes=3),
    Limits(max_depth=300),
)
STEPS = (0, 1, 2, 3, 5, 8, 13, 40)


def schema_inputs(name: str) -> list[tuple[str, bool, Value]]:
    """The type, whether it is an `Ok` case, and the input of each case of a schema suite file."""
    with pure():
        values = haus.parse_all((SCHEMA_SUITE / f"{name}.cases.haus").read_text("utf-8"))
    out: list[tuple[str, bool, Value]] = []
    for v in values:
        match v:
            case Variant(tag, (Record(fields),)):
                t = fields["type"]
                assert isinstance(t, String)
                out.append((t.value, tag == "Ok", fields["input"]))
            case _:
                raise AssertionError("not a case")
    return out


def compare_type(t: SchemaType, value: Value, *, thorough: bool) -> None:
    """`t.decode` and `t.parse` of a value, both ways, with the default limits; `thorough`: with other limits and
    step budgets too."""
    with pure():
        texts = [haus.stringify(value), haus.stringify(value, style="pretty")]
    same_decoded(t.decode, value)
    for text in texts:
        same_decoded(t.parse, text)
    if not thorough:
        return
    for limits in DECODE_LIMITS:
        same_decoded(t.decode, value, limits=limits)
        same_decoded(t.parse, texts[0], limits=limits)
    for steps in STEPS:
        same_decoded(t.decode, value, max_steps=steps)
        same_decoded(t.parse, texts[0], max_steps=steps)


@needs_native
@pytest.mark.parametrize("name", SCHEMAS)
def test_schema_decoding(name: str) -> None:
    """Each input of the schema suite with its case's type, with several limits and step budgets, and with every
    other type of its schema (but in many-types, which has 10,001)."""
    s = compile_schema((SCHEMA_SUITE / f"{name}.schema.haus").read_text("utf-8"))
    for type_name, _, value in schema_inputs(name):
        compare_type(s[type_name], value, thorough=True)
        if name != "many-types":
            for other in s.types.values():
                compare_type(other, value, thorough=False)


def native_decodes(t: SchemaType, value: Value) -> bool:
    """Whether the native core decodes `value` itself, from the value and from its text."""
    core = _accel.native
    assert core is not None
    plan = _decode._native_plan(t._node, core)  # pyright: ignore[reportPrivateUsage]
    if plan is None:
        return False
    limits = haus.DEFAULT_LIMITS
    from_value = core.schema_decode(plan, value, limits.max_depth, limits.max_nodes, None)
    args = native_limits(limits)
    assert args is not None
    from_text = core.schema_parse(plan, haus.stringify(value), *args, limits.max_nodes, None)
    return from_value is not None and from_text is not None


@needs_native
@pytest.mark.parametrize("name", SCHEMAS)
def test_the_native_core_does_the_decoding(name: str) -> None:
    """It decodes every value the schema suite accepts itself, without the pure code."""
    s = compile_schema((SCHEMA_SUITE / f"{name}.schema.haus").read_text("utf-8"))
    cases = [(t, v) for t, ok, v in schema_inputs(name) if ok]
    assert cases
    for type_name, value in cases:
        assert native_decodes(s[type_name], value), (type_name, haus.canonical(value))


EXAMPLE_SCHEMAS = sorted(EXAMPLES.glob("*.schema.haus"))


def stream_decoded(t: SchemaType, text: str) -> list[object]:
    """Each value of a stream, decoded as it arrives."""
    return list(cast("Iterator[object]", t.parse_stream([text])))


@needs_native
@pytest.mark.parametrize("path", EXAMPLE_SCHEMAS, ids=lambda p: p.name)
def test_examples(path: Path) -> None:
    """The examples' data with every type of their schema, without codecs and with the built-in ones (which
    are an application's code: the types that reach one are decoded by the pure code)."""
    s = haus.compile(haus.read_sources(path))
    text = path.with_name(path.name.replace(".schema.haus", ".haus")).read_text("utf-8")
    with pure():
        values = haus.parse_all(text)
    coded = s.with_codec(date_as_date, decimal_as_decimal) if "order" in path.name else s
    for schema in (s, coded):
        for t in schema.types.values():
            for v in values:
                compare_type(t, v, thorough=False)
            same_decoded(stream_decoded, t, text)
    for v in values:
        if (root := s.types.get("Root")) is not None and not root.stream:
            assert native_decodes(root, v)
    if coded is not s:
        assert not native_decodes(coded["Root"], values[0])


RULED = """
import @haus-fmt/money@1 (Money)
import @haus-fmt/geo@1 (LatLng)
import std/uuid (Uuid)
import std/time (Instant, Date, Duration, ZonedDateTime)

type Code = < >
  by "three capital letters"
  where tag is upper*3
  ok  ABC
  bad Abc

type Small = < Small Int32 >
  by "below ten"
  where Small(n): n < 10 otherwise "too large"
  ok  Small(9)
  bad Small(10)

type Root = {
  money: Money, at: LatLng, id: Uuid, code: Code, when: Instant, day: Date, took: Duration,
  zoned: ZonedDateTime, small?: Small, key?: Secret Code, keys?: Array (Secret Small),
}
"""


@needs_native
def test_rules() -> None:
    """Rules (the official packages', std/time's and std/uuid's, a schema's own) are checked by the rule engine
    on the same values, also inside a secret."""
    t = compile_schema(RULED)["Root"]
    good = (
        '{ money: Money(44.40, EUR), at: LatLng(38.7223, -9.1393), id: Uuid("0190a3c4-7e5b-7c3a-9f1e-2b4d6c8a0e1f"),'
        ' code: ABC, when: Instant("2026-11-09T14:30:00.5-23:59"), day: Date("2024-02-29"), took: Duration("PT1H30M"),'
        ' zoned: ZonedDateTime("2027-03-29T10:00:00+01:00[Europe/Lisbon]"), small: Small(9), key: XYZ,'
        " keys: [Small(1), Small(2)] }"
    )
    assert native_decodes(t, haus.parse(good))
    changes = [
        ("44.40", "44.405"),
        ("EUR", "Eur"),
        ("38.7223", "91"),
        ("0190a3c4", "0190A3C4"),
        ("code: ABC", "code: AB"),
        ("14:30:00.5-23:59", "14:30:00-00:00"),
        ("2024-02-29", "2026-02-29"),
        ("PT1H30M", "PT0H30M"),
        ("Europe/Lisbon", "Europe/../etc"),
        ("Small(9)", "Small(10)"),
        ("key: XYZ", "key: Xyz"),
        ("Small(2)", "Small(12)"),
        ("Small(2)", "Small(2147483648)"),
    ]
    for old, new in [("", ""), *changes]:
        text = good.replace(old, new) if old else good
        same_decoded(t.parse, text)
        same_decoded(t.decode, haus.parse(text))


NUMBERS = """
type Root = { i: Int, i8: Int8, u8: UInt8, i64: Int64, u64: UInt64, f32: Float32, f64: Float64, d: Decimal }
"""


@needs_native
def test_numbers() -> None:
    """Integers at and beyond their ranges, floats rounded to binary32 and binary64 at the edges (subnormals,
    ties, overflow), the special floats as the pure code's own objects."""
    t = compile_schema(NUMBERS)["Root"]
    ints = [
        "0",
        "-0",
        "1",
        "-1",
        "127",
        "-128",
        "128",
        "255",
        "256",
        "9223372036854775807",
        "-9223372036854775808",
        "9223372036854775808",
        "18446744073709551615",
        "18446744073709551616",
        "1e2",
        "1.5",
        "0x10",
        "1_000",
        "9" * 18,
        "9" * 19,
        "-" + "9" * 21,
        "9" * 22,
        "9" * 999,
    ]
    floats = [
        "0",
        "-0",
        "0.1",
        "1e-46",
        "-1e-46",
        "1.4e-45",
        "7e-46",
        "7.1e-46",
        "1e-45",
        "3.4028235e38",
        "3.4028236e38",
        "3.40282356e38",
        "3.40282357e38",
        "16777217",
        "16777219",
        "1e308",
        "1.8e308",
        "2.2250738585072011e-308",
        "4.9e-324",
        "2e-324",
        "2.4703282292062328e-324",
        "1e-400",
        "-1e-400",
        "0.30000000000000004",
        "123456789012345678901234567890e-20",
        "1" + "0" * 400 + "e-400",
        "1e6144",
    ]
    for i in ints:
        for key in ("i", "i8", "u8", "i64", "u64"):
            same_decoded(
                t.parse,
                f"{{ i: 0, i8: 0, u8: 0, i64: 0, u64: 0, f32: 0, f64: 0, d: 0, {key}: {i} }}".replace(
                    f"{key}: 0, ", "", 1
                ),
            )
    for f in [*floats, *("-" + x for x in floats if not x.startswith("-"))]:
        for key in ("f32", "f64", "d"):
            same_decoded(
                t.parse,
                f"{{ i: 0, i8: 0, u8: 0, i64: 0, u64: 0, f32: 0, f64: 0, d: 0, {key}: {f} }}".replace(
                    f"{key}: 0, ", "", 1
                ),
            )
    for special in ("NaN", "Infinity", "NegInfinity", "Nan", "NaN(1)"):
        text = f"{{ i: 0, i8: 0, u8: 0, i64: 0, u64: 0, f32: {special}, f64: {special}, d: 0 }}"
        assert same_decoded(t.parse, text) == same_decoded(t.decode, haus.parse(text))
    big = Limits(max_number_length=5000)
    same_decoded(t.parse, "{ i: " + "9" * 4500 + ", i8: 0, u8: 0, i64: 0, u64: 0, f32: 0, f64: 0, d: 0 }", limits=big)


@needs_native
def test_step_budget_and_limits_at_their_edges() -> None:
    """The step budget and the node and depth limits, one below, at and one above what a value needs."""
    s = compile_schema("type T = { a: Array (Maybe (Secret Int)), m: Map T, v?: < A T | B { x: T } | C > }")
    t = s["T"]
    text = (
        "{ a: [Some(1), None, Some(2)], m: { x: { a: [], m: {}, v: A { a: [], m: {} } } },"
        " v: B { x: { a: [], m: {} } } }"
    )
    value = haus.parse(text)
    for n in range(0, 60):
        same_decoded(t.parse, text, max_steps=n)
        same_decoded(t.decode, value, max_steps=n)
    for n in range(0, 30):
        same_decoded(t.parse, text, limits=Limits(max_nodes=n))
        same_decoded(t.decode, value, limits=Limits(max_nodes=n))
    for d in range(0, 8):
        same_decoded(t.parse, text, limits=Limits(max_depth=d))
        same_decoded(t.decode, value, limits=Limits(max_depth=d))
    # `T {}` at the deepest level is counted after the last check of the node limit (as the pure code counts).
    e = compile_schema("type E = < T { } >")["E"]
    for n in range(0, 3):
        same_decoded(e.parse, "T {}", limits=Limits(max_nodes=n))
        same_decoded(e.decode, haus.parse("T {}"), limits=Limits(max_nodes=n))


@needs_native
def test_string_limit_at_its_edges() -> None:
    """The limit of each string, key, tag and byte string (native/src/string_limit.rs), one below, at and one above
    their length, in a text longer than it: the Rust parser has a limit for a whole text only."""
    texts = (
        '["abcd", "ab"]',
        r'["a\u{1F600}cd", "ab"]',
        '{ héé1: 1, b: "é😀é😀" }',
        "[Abcd, B { Abcd: 1 }, Efgh(1)]",
        '[x"0a 0b", x"0a0b", x"0a \t"]',
        '["x\\"0a0b0c0d", x""]',
        "[1234567, 1.5e3] // abcdefgh",
        '{ s: "abcd" }, "abcdef"',
    )
    for text in texts:
        for n in range(0, 9):
            limits = Limits(max_string_length=n)
            same(haus.parse_all, text, limits=limits)
            same(haus.has_comments, text, limits=limits)
            for style in ("pretty", "compact", "minimised"):
                same(haus.format, text, style=style, limits=limits)
            same_decoded(compile_schema("type T = Any")["T"].parse, text, limits=limits)
    # A text longer than the Rust parser's own default, whose strings are within the limit, is read natively.
    long = "[" + f'"{"a" * 1023}",' * (17 * 1024) + "]"
    assert _accel.native is not None
    native = _accel.native.parse(long, 256, 1000, 6144, haus.DEFAULT_LIMITS.max_string_length)
    assert native is not None and len(native) == 1


@needs_native
def test_open_variants_any_and_unknown_keep_the_values() -> None:
    """`Any` and an unknown case are the parsed values, with the depth and size they record; from a value object,
    the very object."""
    t = compile_schema("type T = { a: Any, u: < Known >, m: Map Any }")["T"]
    text = '{ a: [1, { b: x"00ff" }, T { c: "d" }], u: Other(1, [2]), m: { k: X {} } }'
    same_decoded(t.parse, text)
    value = haus.parse(text)
    decoded_value = cast("dict[str, Any]", t.decode(value))
    assert isinstance(value, Record)
    assert decoded_value["a"] is value.fields["a"]
    assert cast("Unknown", decoded_value["u"]).value is value.fields["u"]


@needs_native
def test_values_the_native_core_leaves_to_the_pure_code() -> None:
    """A value changed after it was built, a subclass, nesting above 256 levels: decoded by the pure code."""
    t = compile_schema("type T = { a: Array T }")["T"]
    r = Record({"a": Array([])})
    object.__setattr__(r, "fields", {"a": Array([])})  # a dict, not the read-only view
    same_decoded(t.decode, r)
    deep = "{ a: [" * 200 + "{ a: [] }" + "] }" * 200
    for limits in (haus.DEFAULT_LIMITS, Limits(max_depth=512), Limits(max_depth=400)):
        same_decoded(t.parse, deep, limits=limits)
    same_decoded(t.decode, "not a value")  # pyright: ignore[reportArgumentType]


@needs_native
def test_types_that_only_name_themselves() -> None:
    """A rules file whose types don't resolve (`type R = R`, rules.md Appendix A) loads: the ruled type's examples
    are decoded while its types are built, and a type reaching `R` is left to the pure code."""
    from haus._rule_batch import section  # pyright: ignore[reportPrivateUsage]

    rules = b'type R = R\ntype T = closed < T String | U R >\n  by "test"\n  where T(s): len(s) > 0\n  ok  T("a")\n'
    assert section("00000", rules + b'  bad T("")\n', "T 61\n") == ["00000 load ok", "00000 0 ok"]


@needs_native
def test_deep_values_on_a_small_stack() -> None:
    """The deepest value the native core decodes (256 levels, secrets and rules at each) on a thread with a
    512 KiB stack."""
    s: Schema = compile_schema(
        'type Small = < Small T Int32 > by "below ten" where Small(_, n): n < 10 otherwise "too large"'
        " ok Small(Leaf, 1) bad Small(Leaf, 10)\n"
        "type T = < Leaf | Node (Secret (Maybe Small)) >"
    )
    t = s["T"]
    text = "Node(Some(Small(" * 85 + "Leaf" + ", 1)))" * 85
    results: list[object] = []

    def run() -> None:
        results.append(same_decoded(t.parse, text))
        results.append(same_decoded(t.decode, haus.parse(text)))

    old = threading.stack_size(512 * 1024)
    try:
        thread = threading.Thread(target=run)
        thread.start()
        thread.join()
    finally:
        threading.stack_size(old)
    assert len(results) == 2 and results[0] == results[1]
    assert native_decodes(t, haus.parse(text))
