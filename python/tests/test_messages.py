"""Text that messages quote from their input (spec §9, item 2): escaped, and at most 40 characters as shown."""

from __future__ import annotations

import json
import re
from collections.abc import Callable

import pytest

import haus
from haus import Array, Number, Record, String, Variant
from haus._scan import MAX_QUOTED, quote_for_message
from haus.schema import HausDecodeError, HausEncodeError, Tagged, Unknown, compile_schema

RAW = re.compile("[\x00-\x1f\x7f-\x9f\u061c\u200e\u200f\u2028-\u202e\u2066-\u2069]")
"""What no message shows raw."""
ODD = "\x1b[2J\u202e\u2028\x9b"
"""As it stands in a value or a JSON text's string."""
WRITTEN = "\\u{1b}[2J\\u{202e}\\u{2028}\\u{9b}"
"""The same, written in haus."""
LONG = "x" * 200


@pytest.mark.parametrize(
    ("text", "shown"),
    [
        ("", ""),
        ("x" * 40, "x" * 40),
        ("x" * 41, "x" * 39 + "…"),
        ("\x07" * 8, "\\u{7}" * 8),
        ("\x07" * 9, "\\u{7}" * 7 + "…"),  # 8 would be 40 characters, and no room for the mark
        ("x" * 38 + "\x07", "x" * 38 + "…"),  # an escape is never split
        ("x" * 35 + "\u202e", "x" * 35 + "…"),
        ("x" * 32 + "\u202e", "x" * 32 + "\\u{202E}"),
    ],
)
def test_quoted_text_is_escaped_then_cut(text: str, shown: str) -> None:
    assert quote_for_message(text) == shown
    assert len(shown) <= MAX_QUOTED


def checked(e: haus.HausError, name: str, most: int = MAX_QUOTED) -> None:
    members = [e.reason, e.hint, e.expected or "", e.found or ""]
    for text in members:
        assert not RAW.search(text), (name, text)
        assert "x" * (most + 1) not in text, (name, text)
    assert any("x" * 20 in text or "\\u{" in text for text in members), (name, "quotes nothing", members)


SCHEMAS = {
    "duplicate field": f'type T = {{ "{WRITTEN}": Int, "{WRITTEN}": Int }}',
    "long duplicate field": f'type T = {{ "{LONG}": Int, "{LONG}": Int }}',
    "duplicate tag": f"type T = < X{LONG} | X{LONG} >",
    "spread duplicate": f"type A{LONG} = {{ a: Int }}\ntype T = {{ ...A{LONG}, ...A{LONG} }}",
    "duplicate type": f"type T{LONG} = Int\ntype T{LONG} = Int",
    "unknown type": f"type T = T{LONG}",
    "unknown parameter": f"type T = Array p{LONG}",
    "parameter twice": f"type T p{LONG} p{LONG} = Int",
    "arity": f"type A{LONG} p{LONG} = Array p{LONG}\ntype T = A{LONG}",
    "applied arity": f"type A{LONG} p = Array p\ntype T = A{LONG} Int Int",
    "no arguments": f"type A{LONG} = Int\ntype T = A{LONG} Int",
    "itself": f"type T{LONG} = T{LONG}",
    "spreads itself": f"type T{LONG} = {{ ...T{LONG} }}",
    "spreads no record": f"type A{LONG} = Int\ntype T = {{ ...A{LONG} }}",
    "spreads a generic": f"type A{LONG} p = {{ a: p }}\ntype T = {{ ...A{LONG} }}",
    "growing": f"type T{LONG} p{LONG} = < X (T{LONG} (Array p{LONG})) >",
    "growing together": f"type A{LONG} p = < X (B{LONG} (Array p)) >\ntype B{LONG} p = < Y (A{LONG} p) >",
    "a stream inside": f"type S{LONG} = Stream Int\ntype T = Array S{LONG}",
    "module": f"import std/x{LONG * 2} (A)\ntype T = Int",
    "path": f"import ./x{LONG * 2}/../x (A)\ntype T = Int",
    "import": f"import ./x{LONG * 2} (A)\ntype T = Int",
    "std name": f"import std/time (X{LONG})\ntype T = Int",
    "std uuid name": f"import std/uuid (X{LONG})\ntype T = Int",
    "row": f"type T = {{ ...x{LONG} }}",
    "attribute space": f"@x{LONG} (1) type T = Int",
    "token": f'type "{WRITTEN}{LONG}" = Int',
    "character set": f'chars c{LONG} = "{WRITTEN}"\ntype T = Int',
    "rule name": f"chars c = c{LONG}\ntype T = Int",
    "defined twice": f'chars c{LONG} = "a"\nchars c{LONG} = "b"\ntype T = Int',
    "rule token": f'type T = closed < T String > by "x" where T(s): x{LONG} y{LONG} ok T("a") bad T("b")',
    "rule binder": f'type T = closed < T String > by "x" where T(s): len(x{LONG}) > 1 ok T("a") bad T("b")',
    "rule case": f'type T = closed < T String > by "x" where X{LONG}(s): len(s) > 1 ok T("a") bad T("b")',
}


@pytest.mark.parametrize("name", SCHEMAS)
def test_schema_errors(name: str) -> None:
    with pytest.raises(haus.HausSyntaxError) as e:
        compile_schema(SCHEMAS[name])
    checked(e.value, name, 256 if name in ("module", "path", "import") else MAX_QUOTED)


def test_schema_warnings() -> None:
    schema = compile_schema(f"""
        @deprecated("use New") type Old{LONG} = Int
        @since{LONG} type T = < A{LONG} {{ _tag: Old{LONG} }} >
    """)
    kinds = {w.kind for w in schema.warnings}
    assert kinds == {"deprecated", "unknown-attribute", "no-json-form"}
    for w in schema.warnings:
        assert not RAW.search(w.message) and LONG[:41] not in w.message, w


TYPES = compile_schema(f"""
    type Missing = {{ "{WRITTEN}{LONG}": Int }}
    type Closed = closed {{ a?: Int }}
    type V = closed < X{LONG} Int | Y{LONG} {{ x{LONG}: Int }} | Z{LONG} | Two{LONG} Int Int >
    type Plain = closed < X{LONG} >
    type Pair = closed < One Int >
    type Nested = Maybe (Maybe Int)
    type N = Int
    type I8 = Int8
    type F = Float64
    type S = String
    type A = Any
    type Open = < A{LONG} >
""")
KEY = ODD + LONG
DECODES: dict[str, tuple[str, haus.Value]] = {
    "missing field": ("Missing", Record({})),
    "unknown field": ("Closed", Record({KEY: Number("1")})),
    "string": ("N", String(KEY)),
    "range": ("I8", Number("1" + "0" * 200)),
    "tag": ("Pair", Variant("X" + LONG)),
    "tags": ("V", Variant("Q")),
    "variant": ("N", Variant("X" + LONG)),
    "no payload": ("V", Variant("Z" + LONG, (Number("1"),))),
    "record case": ("V", Variant("Y" + LONG, (Number("1"),))),
    "arguments": ("V", Variant("Two" + LONG, (Number("1"),))),
}


@pytest.mark.parametrize("name", DECODES)
def test_decode_errors(name: str) -> None:
    type_, value = DECODES[name]
    if name == "range":
        value = Number("1" * 200)
    with pytest.raises(HausDecodeError) as e:
        TYPES[type_].decode(value)
    if name != "range":
        checked(e.value, name)
    assert "1" * 41 not in str(e.value)


JSONS: dict[str, tuple[str, object]] = {
    "string": ("I8", KEY),
    "integer": ("N", KEY),
    "no tag": ("V", {"_tag": KEY}),
    "tag": ("V", {"_tag": "Q"}),
    "tag as a string": ("Plain", "Q" + LONG),
    "member": ("V", {"_tag": "X" + LONG, KEY: 1}),
    "no member": ("V", {"_tag": "X" + LONG}),
    "values": ("V", {"_tag": "Two" + LONG, "values": 1}),
    "maybe": ("Nested", KEY),
    "any": ("A", {KEY: 1, "b": 2}),
    "unknown": ("Open", {"_tag": "Q", "_args": [{KEY: 1}]}),
}


@pytest.mark.parametrize("name", JSONS)
def test_json_errors(name: str) -> None:
    type_, j = JSONS[name]
    with pytest.raises(HausDecodeError) as e:
        TYPES[type_].from_json(json.dumps(j))
    checked(e.value, name)


def test_the_text_readers_errors() -> None:
    texts: dict[str, Callable[[], object]] = {
        "duplicate key": lambda: haus.parse(f'{{ "{WRITTEN}{LONG}": 1, "{WRITTEN}{LONG}": 2 }}'),
        "no colon": lambda: haus.parse(f'{{ "{WRITTEN}{LONG}" 1 }}'),
        "identifier": lambda: haus.parse(f"x{LONG}"),
        "key": lambda: haus.parse(f"{{ X{LONG}: 1 }}"),
        "number": lambda: haus.parse(f"1x{LONG}"),
        "newline": lambda: haus.parse(f"[X{LONG}\n(1)]"),
        "empty payload": lambda: haus.parse(f"X{LONG}()"),
        "JSON member twice": lambda: haus.import_json(json.dumps({KEY: 1})[:-1] + ", " + json.dumps({KEY: 1})[1:]),
        "self-describing": lambda: haus.from_haus_json(json.dumps({KEY: 1})),
        "constructors": lambda: Variant(KEY),
        "constructed key": lambda: Record([(KEY, Number("1")), (KEY, Number("1"))]),
        "constructed number": lambda: Number(KEY),
    }
    for name, read in texts.items():
        with pytest.raises(haus.HausError) as e:
            read()
        checked(e.value, name)


def test_encode_errors() -> None:
    cases: dict[str, tuple[str, object]] = {
        "missing field": ("Missing", {}),
        "tag": ("V", Tagged(KEY)),
        "payload": ("V", Tagged("Z" + LONG, (1,))),
        "arguments": ("V", Tagged("Two" + LONG, (1,))),
        "string": ("N", KEY),
        "unknown": ("Open", Unknown(Variant("A" + LONG))),
        "any": ("A", [KEY]),
    }
    for name, (type_, x) in cases.items():
        with pytest.raises(HausEncodeError) as e:
            TYPES[type_].encode(x)
        if name != "any":  # names the Python type only
            checked(e.value, name)
    assert TYPES["A"].encode(Array((String(KEY),)))  # and what is quoted nowhere is written as it is
