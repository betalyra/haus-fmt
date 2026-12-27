# pyright: reportPrivateUsage=false
"""Decoding and encoding with a schema (spec §15): host types, secrets, errors and limits."""

from __future__ import annotations

import copy
import dataclasses
import inspect
import io
import json
import logging
import pickle
import pprint
import traceback
from collections.abc import Callable
from decimal import Decimal
from functools import partial
from typing import Any

import pytest

import haus
from haus import Array, Bytes, Limits, Number, Record, String, Value, Variant, _accel, _decode
from haus._json import Json, read_json
from haus._steps import run
from haus.schema import (
    HausDecodeError,
    HausEncodeError,
    Nothing,
    Schema,
    Secret,
    Some,
    Tagged,
    Unknown,
    compile_schema,
    format_path,
)

SCHEMA = compile_schema("""
    import std/time (Date, Instant)
    type User = { id: Int, name: String, nick?: String, note?: Maybe String }
    type Nested = Maybe (Maybe Int)
    type Shape = < Circle { r: Float64 } | Point Float64 Float64 | Empty | Wrap User >
    type Level = closed < Debug | Info >
    type AnyTag = < >
    type Payload = Any
    type Config = closed { name: String, key: Secret String, pins?: Secret (Map Int), raw?: Secret Any }
    type Key = Secret String
    type List = < Nil | Cons Int List >
    type Tree = { children: Array Tree }
    type Day = Date
    type At = Instant
    type Amount = Decimal
    type Small = UInt8
    type F32 = Float32
    type Counts = Map Int
    type Blob = Bytes
    type Flag = Bool
    type Events = Stream Shape
""")


@pytest.mark.parametrize("text", ["", "Empty, Empty", "Empty, Empty,"])
def test_a_single_document_holds_one_value(text: str) -> None:
    with pytest.raises(HausDecodeError) as e:
        SCHEMA["Shape"].parse(text)
    assert (e.value.code, format_path(e.value.path)) == ("not-one-value", "$")


def test_a_number_built_in_code_is_normalized() -> None:
    """Spec §11: a number built from another spelling is normalized; one whose text isn't a literal can't be built."""
    payload = SCHEMA["Payload"]
    assert payload.canonical(Array((Number("1E+05"), Number("0xFF")))) == "[1e5,255]"
    assert haus.to_haus_json(Number("1_000")) == '{"_haus":1,"_value":{"_num":"1000"}}'
    with pytest.raises(HausEncodeError) as e:
        Number("01")
    assert (e.value.code, format_path(e.value.path)) == ("invalid-number", "$")


def roundtrip(type_name: str, text: str, schema: Schema = SCHEMA) -> str:
    t = schema[type_name]
    return haus.canonical(t.encode(t.parse(text)))


# ── host types ───────────────────────────────────────────────


def test_records_keep_missing_optional_fields_missing() -> None:
    user = SCHEMA["User"].parse('{ id: 1, name: "Ada", extra: 3 }')
    assert user == {"id": 1, "name": "Ada"}
    assert "nick" not in user


def test_optional_maybe_has_three_states() -> None:
    t = SCHEMA["User"]
    assert "note" not in t.parse('{ id: 1, name: "Ada" }')
    assert t.parse('{ id: 1, name: "Ada", note: None }')["note"] == Nothing()
    assert t.parse('{ id: 1, name: "Ada", note: Some("x") }')["note"] == Some("x")
    assert t.canonical({"id": 1, "name": "Ada"}) == '{id:1,name:"Ada"}'
    assert t.canonical({"id": 1, "name": "Ada", "note": Nothing()}) == '{id:1,name:"Ada",note:None}'


def test_none_is_not_a_missing_field() -> None:
    with pytest.raises(HausEncodeError, match=r"at \$\.nick"):
        SCHEMA["User"].encode({"id": 1, "name": "Ada", "nick": None})


def test_maybe_nesting_keeps_some_none_apart() -> None:
    t = SCHEMA["Nested"]
    assert t.parse("None") == Nothing()
    assert t.parse("Some(None)") == Some(Nothing())
    assert t.parse("Some(Some(1))") == Some(Some(1))
    assert t.parse("Some(None)") != t.parse("None")
    assert t.canonical(Some(Nothing())) == "Some(None)"
    assert t.canonical(Nothing()) == "None"
    match t.parse("Some(None)"):
        case Some(Nothing()):
            pass
        case _:
            pytest.fail("Some(None) didn't match")
    with pytest.raises(HausEncodeError):
        t.encode(None)


def test_variants_are_tagged() -> None:
    t = SCHEMA["Shape"]
    assert t.parse("Circle { r: 1.5 }") == Tagged("Circle", {"r": 1.5})
    assert t.parse("Circle({ r: 1.5 })") == Tagged("Circle", {"r": 1.5})
    assert t.parse("Point(1, 2)") == Tagged("Point", (1.0, 2.0))
    assert t.parse("Empty") == Tagged("Empty")
    assert t.parse('Wrap { id: 1, name: "a" }') == Tagged("Wrap", {"id": 1, "name": "a"})
    assert t.canonical(Tagged("Point", (1.0, 2.5))) == "Point(1,2.5)"
    assert SCHEMA["Level"].parse("Info") == Tagged("Info")
    with pytest.raises(HausEncodeError):
        t.encode(Tagged("Point", (1.0,)))
    with pytest.raises(HausEncodeError):
        t.encode(Tagged("Empty", (1,)))
    with pytest.raises(HausEncodeError):
        t.encode("Empty")


def test_unknown_values_keep_the_raw_value() -> None:
    t = SCHEMA["Shape"]
    hexagon = t.parse('Hexagon(0x10, { b: 1, a: [x"ff"] })')
    assert isinstance(hexagon, Unknown)
    assert hexagon.tag == "Hexagon"
    assert hexagon.value == Variant(
        "Hexagon", (Number("16"), Record({"b": Number("1"), "a": Array((Bytes(b"\xff"),))}))
    )
    assert t.canonical(hexagon) == 'Hexagon(16,{a:[x"ff"],b:1})'
    assert isinstance(SCHEMA["AnyTag"].parse("EUR"), Unknown)
    match SCHEMA["AnyTag"].parse('Custom("XBT")'):
        case Unknown(Variant("Custom", (String(code),))):
            assert code == "XBT"
        case _:
            pytest.fail("not an Unknown")


def test_unknown_values_are_not_listed_cases() -> None:
    with pytest.raises(HausEncodeError, match="listed tag 'Empty'"):
        SCHEMA["Shape"].encode(Unknown(Variant("Empty")))
    with pytest.raises(HausEncodeError, match="closed"):
        SCHEMA["Level"].encode(Unknown(Variant("Warn")))
    with pytest.raises(HausDecodeError, match="unknown tag 'Warn'"):
        SCHEMA["Level"].parse("Warn")


def test_unknown_values_are_checked_before_writing() -> None:
    t = SCHEMA["Shape"]
    with pytest.raises(HausEncodeError, match="longer than 8 characters when it is written"):
        t.encode(Unknown(Variant("Hexagon")), limits=Limits(max_text_length=8))
    with pytest.raises(HausEncodeError, match="exponent"):
        t.encode(Unknown(Variant("X", (Number("1e9999"),))))
    assert t.canonical(Unknown(Variant("X", (Number("1E+5"),)))) == "X(1e5)"


def test_any_keeps_the_value_tree() -> None:
    t = SCHEMA["Payload"]
    value = haus.parse('Invoice { total: 19.90, lines: [Line(1, "A1")], n: -0 }')
    decoded = t.decode(value)
    assert decoded is value
    assert t.encode(decoded) is value  # unchanged, the same objects
    assert t.canonical(Number("0x10")) == "16"


def test_any_is_checked_before_writing() -> None:
    t = SCHEMA["Payload"]
    with pytest.raises(HausEncodeError, match="haus value"):
        t.encode(42)
    with pytest.raises(HausEncodeError, match="exponent"):
        t.encode(Number("1e9999", limits=Limits(max_exponent=9999)), limits=Limits(max_exponent=9000))
    with pytest.raises(HausEncodeError, match="longer than 7"):
        t.encode(String("abcd"), limits=Limits(max_text_length=7))
    deep = haus.parse("[" * 300 + "1" + "]" * 300, limits=Limits(max_depth=300))
    with pytest.raises(HausEncodeError, match="nesting deeper than 256"):
        t.encode(deep)


def test_scalars() -> None:
    assert SCHEMA["Amount"].parse("19.90") == "19.90"
    assert SCHEMA["Amount"].parse("1.5e3") == "1.5e3"
    assert SCHEMA["Amount"].canonical("1E+05") == "1e5"
    assert SCHEMA["Amount"].canonical(Decimal("19.90")) == "19.90"
    assert SCHEMA["Day"].parse('Date("2024-02-29")') == "2024-02-29"
    assert SCHEMA["Day"].canonical("2024-02-29") == 'Date("2024-02-29")'
    assert SCHEMA["Counts"].parse('{ "__proto__": 1, "pt-BR": 2 }') == {"__proto__": 1, "pt-BR": 2}
    assert SCHEMA["Blob"].parse('x"00ff"') == b"\x00\xff"
    assert SCHEMA["Flag"].parse("True") is True
    assert SCHEMA["F32"].parse("0.1") == 0.100000001490116119384765625
    assert SCHEMA["F32"].canonical(0.1) == "0.1"
    assert roundtrip("F32", "NegInfinity") == "NegInfinity"
    assert SCHEMA["Small"].parse("-0") == 0


def test_a_negative_hex_zero_decodes_as_negative_zero() -> None:
    # -0x0 is -0 (spec §2): an Int 0, a Float64 negative zero.
    import math

    for text in ("-0x0", "-0b0"):
        assert SCHEMA["Small"].parse(text) == 0
        assert SCHEMA["Counts"].parse(f"{{ a: {text} }}") == {"a": 0}
        r = SCHEMA["Shape"].parse(f"Circle {{ r: {text} }}").payload["r"]
        assert r == 0 and math.copysign(1, r) == -1
    assert SCHEMA["Amount"].parse("-0x0") == "-0"
    with pytest.raises(HausDecodeError, match="out of range for UInt8"):
        SCHEMA["Small"].parse("256")
    with pytest.raises(HausEncodeError):
        SCHEMA["Small"].encode(True)
    with pytest.raises(HausEncodeError):
        SCHEMA["Flag"].encode(1)
    with pytest.raises(HausEncodeError, match="not a valid Date"):
        SCHEMA["Day"].encode("2026-02-30")


# ── secrets ──────────────────────────────────────────────────


def test_secret_is_redacted() -> None:
    config = SCHEMA["Config"].parse('{ name: "a", key: "sk-123456" }')
    key: Secret[str] = config["key"]
    assert isinstance(key, Secret)
    assert key.expose() == "sk-123456"
    for shown in (str(key), repr(key), f"{key}", f"{key!r}", "%s" % key, repr(config), str([key])):  # noqa: UP031
        assert "sk-123456" not in shown
        assert "<redacted>" in shown
    assert not hasattr(key, "__dict__")
    assert key != Secret("sk-123456")  # equal only to itself: no comparing secrets by accident


def test_secret_is_redacted_in_logs(caplog: pytest.LogCaptureFixture) -> None:
    key = Secret("sk-123456")
    with caplog.at_level(logging.INFO):
        logging.getLogger("test").info("key %s, %r", key, key)
        logging.getLogger("test").info("config %s", {"key": key})
    assert "sk-123456" not in caplog.text


def test_secret_errors_never_show_the_value() -> None:
    t = SCHEMA["Config"]
    with pytest.raises(HausDecodeError) as e:
        t.parse('{ name: "a", key: 123456789, pins: {} }')
    assert e.value.path == ("key",)
    assert "123456789" not in str(e.value)
    assert e.value.__context__ is None and e.value.__cause__ is None
    # A map key inside a secret would show up in a path into it.
    with pytest.raises(HausDecodeError) as e:
        t.parse('{ name: "a", key: "k", pins: { "sk-hidden-name": "1234" } }')
    assert e.value.path == ("pins",)
    assert "sk-hidden-name" not in str(e.value) and "1234" not in str(e.value)
    with pytest.raises(HausDecodeError) as e:
        SCHEMA["Key"].parse('Secret("sk-123456")')
    assert e.value.path == () and "sk-123456" not in str(e.value)


def test_secret_encode_errors_never_show_the_value() -> None:
    t = SCHEMA["Config"]
    with pytest.raises(HausEncodeError) as e:
        t.encode({"name": "a", "key": Secret(987654321)}, reveal_secrets=True)
    assert e.value.path == ("key",) and "987654321" not in str(e.value)
    assert e.value.__context__ is None
    with pytest.raises(HausEncodeError) as e:
        t.encode({"name": "a", "key": "sk-plain-value"}, reveal_secrets=True)
    assert "sk-plain-value" not in str(e.value)
    with pytest.raises(HausEncodeError) as e:
        t.encode(
            {"name": "a", "key": Secret("k"), "raw": Secret(Number("123456"))},
            limits=Limits(max_number_length=5),
            reveal_secrets=True,
        )
    assert e.value.path == ("raw",) and "123456" not in str(e.value)


def test_a_secret_is_written_only_with_reveal_secrets() -> None:
    """Spec §15: encoding refuses a secret (`cannot-encode`, at the secret) unless `reveal_secrets`."""
    t = SCHEMA["Config"]
    config = {"name": "a", "key": Secret("sk-1"), "pins": Secret({"a": 1})}
    writes: tuple[Callable[[], object], ...] = (
        lambda: t.encode(config),
        lambda: t.canonical(config),
        lambda: t.to_json(config),
        lambda: list(t.encode_all([config])),
        lambda: list(t.to_json_lines([config])),
    )
    for write in writes:
        with pytest.raises(HausEncodeError) as e:
            write()
        assert e.value.code == "cannot-encode" and e.value.path[-1] == "key" and "sk-1" not in str(e.value)
    assert t.canonical(config, reveal_secrets=True) == '{key:"sk-1",name:"a",pins:{a:1}}'
    assert t.to_json(config, reveal_secrets=True) == '{"name":"a","key":"sk-1","pins":{"a":"1"}}'


PLAIN_SECRETS = compile_schema("""
    type Field = { n: Int, k: Secret String }
    type List = Array (Secret String)
    type Keys = Map (Secret String)
    type Perhaps = Maybe (Secret String)
    type Args = < Pair Int (Secret String) | Login { k: Secret String } >
    type Box a = { value: a }
    type Generic = Box (Secret String)
    type Tree = { k?: Secret String, kids: Array Tree }
    type Name = Secret String
    type Named = { k: Name }
    type Twice = Secret Name
    type Open = { inner: Secret { hunter2: Secret String } }
""")


LEAF: dict[str, list[object]] = {"kids": []}
PLAIN_CASES: tuple[tuple[str, object, str], ...] = (
    ("Field", {"n": 1, "k": "hunter2"}, "$.k"),
    ("List", ["hunter2"], "$[0]"),
    ("List", ["hunter2", Secret("hunter2")], "$[0]"),
    ("Keys", {"a": "hunter2"}, "$.a"),
    ("Perhaps", Some("hunter2"), "$[0]"),
    ("Args", Tagged("Pair", (1, "hunter2")), "$[1]"),
    ("Args", Tagged("Login", {"k": "hunter2"}), "$.k"),
    ("Generic", {"value": "hunter2"}, "$.value"),
    ("Tree", {"kids": [LEAF, {"k": "hunter2", **LEAF}]}, "$.kids[1].k"),
    ("Named", {"k": "hunter2"}, "$.k"),
    ("Twice", "hunter2", "$"),
    ("Twice", Secret("hunter2"), "$"),
    ("Open", {"inner": {"hunter2": "hunter2"}}, "$.inner"),
    ("Open", {"inner": {"hunter2": Secret("hunter2")}}, "$.inner"),
    ("Open", {"inner": Secret({"hunter2": "hunter2"})}, "$.inner"),
    # Hidden where the type has no `Secret`.
    ("Field", {"n": Secret("hunter2"), "k": Secret("hunter2")}, "$.n"),
)


@pytest.mark.parametrize(("name", "value", "path"), PLAIN_CASES)
def test_a_plain_value_at_a_secret_is_refused(name: str, value: object, path: str) -> None:
    """Spec §15: what stands where the type has a `Secret` is one, wrapped or not. No writer writes it, and the error,
    at the outermost `Secret`, shows no part of it."""
    t = PLAIN_SECRETS[name]
    written = io.StringIO()
    writes: tuple[tuple[Callable[[], object], str], ...] = (
        (lambda: t.encode(value), path),
        (lambda: t.canonical(value), path),
        (lambda: t.to_json(value), path),
        (lambda: t.write_json(value, written), path),
        (lambda: list(t.encode_all([value])), "$[0]" + path[1:]),
        (lambda: list(t.to_json_lines([value])), "$[0]" + path[1:]),
        (lambda: PLAIN_SECRETS.encode(name, value), path),
    )
    for write, at in writes:
        with pytest.raises(HausEncodeError) as e:
            write()
        assert (e.value.code, format_path(e.value.path)) == ("cannot-encode", at)
        assert "hunter2" not in "".join(traceback.format_exception(e.value, limit=0)) + repr(e.value) + e.value.hint
    assert written.getvalue() == ""


def test_a_copied_secret_is_a_secret() -> None:
    @dataclasses.dataclass
    class Config:
        name: str
        keys: list[Secret[list[str]]]

    key = Secret(["sk-123456"])
    assert copy.copy(key) is key
    deep = copy.deepcopy(key)
    assert isinstance(deep, Secret) and deep.expose() == key.expose() and deep.expose() is not key.expose()
    copied: dict[str, Any] = dataclasses.asdict(Config("a", [key]))
    assert isinstance(copied["keys"][0], Secret) and "sk-123456" not in repr(copied)
    assert isinstance(copy.deepcopy(SCHEMA["Config"].parse('{ name: "a", key: "sk-1" }'))["key"], Secret)


def test_a_secret_is_not_pickled() -> None:
    key = Secret("sk-123456")
    for protocol in range(pickle.HIGHEST_PROTOCOL + 1):
        with pytest.raises(TypeError, match="isn't pickled") as e:
            pickle.dumps({"key": key}, protocol)
        assert "sk-123456" not in str(e.value)
    for hook in (key.__reduce__, key.__getstate__, lambda: key.__reduce_ex__(2)):
        with pytest.raises(TypeError, match="isn't pickled"):
            hook()


def test_a_secret_shows_nothing_to_tools_that_look_inside() -> None:
    key = Secret("sk-123456")
    assert "sk-123456" not in repr([(name, repr(x)) for name, x in inspect.getmembers(key)])
    for write in (lambda: vars(key), lambda: json.dumps(key), lambda: json.dumps(key, default=vars)):
        with pytest.raises(TypeError):
            write()
    assert json.dumps({"key": key}, default=str) == '{"key": "<redacted>"}'
    assert pprint.pformat({"key": key}) == "{'key': Secret(<redacted>)}"
    assert f"{key:>40}" == "<redacted>"
    assert hash(key) != hash(Secret("sk-123456"))  # its identity, not the value

    def fails(secret: Secret[str]) -> None:
        raise ValueError("no")

    with pytest.raises(ValueError, match="no") as e:
        fails(key)
    shown = "".join(traceback.TracebackException.from_exception(e.value, capture_locals=True).format())
    assert "secret = Secret(<redacted>)" in shown


def test_a_secret_without_its_wrapper_is_not_quoted() -> None:
    """`key: "sk-1"` for a `Maybe (Secret String)`, its `Some(…)` forgotten: the value found is the secret itself,
    though the error is outside it. The same for the other types directly around a secret."""
    s = compile_schema("""
        type Config = { key?: Maybe Key, keys?: Array Key, map?: Map Key, plan?: Maybe (Secret < Gold | Free >),
                        nested?: Maybe (Maybe Key), auth?: < Token Key | Basic { password: Key } >,
                        name?: Maybe String, far?: { a: Array { b: Maybe Far } } }
        type Far = < Far { c: Map Key } >
        type Key = Secret String
    """)
    t = s["Config"]
    cases = [
        ('{ key: "sk-1" }', "key", "type-mismatch", "a string"),
        ("{ key: 987 }", "key", "type-mismatch", "a number"),
        ('{ key: { "sk-1": 1 } }', "key", "type-mismatch", "record"),
        ('{ keys: "sk-1" }', "keys", "type-mismatch", "a string"),
        ('{ map: "sk-1" }', "map", "type-mismatch", "a string"),
        ("{ plan: Gold }", "plan", "unknown-tag", "a variant"),
        ('{ nested: "sk-1" }', "nested", "type-mismatch", "a string"),
        ('{ auth: "sk-1" }', "auth", "type-mismatch", "a string"),
        ('{ auth: Basic("sk-1") }', "auth", "wrong-payload", "a variant"),
        ('{ auth: Token("sk-1", 987) }', "auth", "wrong-payload", "a variant"),
        ('{ far: "sk-1" }', "far", "type-mismatch", "a string"),
    ]
    for text, key, code, found in cases:
        with pytest.raises(HausDecodeError) as d:
            t.parse(text)
        assert (d.value.code, d.value.path, d.value.found) == (code, (key,), found), text
        shown = json.dumps(d.value.to_json()) + str(d.value)
        assert "sk-1" not in shown and "987" not in shown and "Gold" not in shown.split("found")[-1]
    for value in ("sk-1", 987, ["sk-1"]):
        for key in ("key", "nested", "map", "auth"):
            with pytest.raises(HausEncodeError) as e:
                t.encode({key: value}, reveal_secrets=True)
            assert "sk-1" not in str(e.value) and "987" not in str(e.value)
    for j in ('{"nested":"sk-1"}', '{"keys":"sk-1"}', '{"map":"sk-1"}', '{"auth":"sk-1"}'):
        with pytest.raises(HausDecodeError) as d:
            t.from_json(j)
        assert d.value.found == "a string" and "sk-1" not in str(d.value)
    # In place of a tag, also of the tagged form of a `Maybe` around one that uses `null`.
    for j in ('{"nested":{"_tag":"sk-1"}}', '{"auth":{"_tag":"sk-1"}}'):
        with pytest.raises(HausDecodeError) as d:
            t.from_json(j)
        assert d.value.code == "invalid-tag" and "sk-1" not in json.dumps(d.value.to_json()) + str(d.value)
    with pytest.raises(HausEncodeError) as e:
        t.encode({"auth": Unknown("sk-1")})  # type: ignore[arg-type]
    assert "sk-1" not in str(e.value)
    # A type without a secret says what it found.
    with pytest.raises(HausDecodeError, match='found string "Ada"'):
        t.parse('{ name: "Ada" }')


# ── errors ───────────────────────────────────────────────────


def test_errors_have_paths() -> None:
    s = compile_schema('type Order = { items: Array { price: Decimal }, "x-y"?: Map Int }')
    with pytest.raises(HausDecodeError) as e:
        s["Order"].parse('{ items: [{ price: 1 }, { price: 2 }, { price: "3" }] }')
    assert e.value.path == ("items", 2, "price")
    assert str(e.value) == 'expected Decimal, found string "3" at $.items[2].price'
    with pytest.raises(HausDecodeError) as e:
        s["Order"].parse('{ items: [], "x-y": { "a b": "1" } }')
    assert str(e.value).endswith('at $["x-y"]["a b"]')
    with pytest.raises(HausEncodeError) as encoding:
        s["Order"].encode({"items": [{"price": 1}]})
    assert encoding.value.path == ("items", 0, "price")


def test_decoding_never_converts_kinds() -> None:
    with pytest.raises(HausDecodeError):
        SCHEMA["User"].parse('{ id: "1", name: "Ada" }')
    with pytest.raises(HausDecodeError):
        SCHEMA["Nested"].parse("1")
    with pytest.raises(HausDecodeError, match="missing field 'name'"):
        SCHEMA["User"].parse("{ id: 1 }")
    with pytest.raises(HausDecodeError, match="exactly one value"):
        SCHEMA["User"].parse("{ id: 1 }, { id: 2 }")


def test_closed_records_reject_other_fields_both_ways() -> None:
    with pytest.raises(HausDecodeError, match="unexpected field 'extra'"):
        SCHEMA["Config"].parse('{ name: "a", key: "k", extra: 1 }')
    with pytest.raises(HausEncodeError, match="unexpected field"):
        SCHEMA["Config"].encode({"name": "a", "key": Secret("k"), "extra": 1}, reveal_secrets=True)


# ── limits ───────────────────────────────────────────────────


def cons(n: int) -> str:
    text = "Nil"
    for i in range(n):
        text = f"Cons({i}, {text})"
    return text


def test_recursion_is_limited_by_the_nesting_depth_only() -> None:
    t = SCHEMA["List"]
    assert haus.canonical(t.encode(t.parse(cons(256)))) == haus.canonical(haus.parse(cons(256)))
    with pytest.raises(HausDecodeError, match="deeper than 10 levels"):
        t.decode(haus.parse(cons(20)), limits=Limits(max_depth=10))


def test_a_value_beyond_the_depth_is_rejected() -> None:
    value = haus.parse("Cons(0, " * 400 + "Nil" + ")" * 400, limits=Limits(max_depth=400))
    with pytest.raises(HausDecodeError, match="deeper than 256"):
        SCHEMA["List"].decode(value)


def test_an_empty_container_counts_as_a_level() -> None:
    """`[[]]` is two levels, as the parser counts it, for values built in code too."""
    nest = compile_schema("type Nest = Array Nest")["Nest"]
    assert nest.decode(Array((Array(()),)), limits=Limits(max_depth=2)) == ((),)
    with pytest.raises(HausDecodeError, match="deeper than 1 levels"):
        nest.decode(Array((Array(()),)), limits=Limits(max_depth=1))
    with pytest.raises(HausEncodeError, match="deeper than 1 levels"):
        empty: list[list[object]] = [[]]
        nest.encode(empty, limits=Limits(max_depth=1))


def test_values_that_contain_themselves_are_detected() -> None:
    tree: dict[str, list[object]] = {"children": []}
    tree["children"].append(tree)
    with pytest.raises(HausEncodeError, match="cyclic"):
        SCHEMA["Tree"].encode(tree)


class _Twice(_decode._Around):
    """A mistake in a binding: it decodes what it holds twice, so its work doubles at every level."""

    __slots__ = ()
    word = "Twice"

    def decode(self, v: Value, at: _decode._At) -> object:
        run(self.item.decode(v, at))
        return self.item.decode(v, at)

    def read_json(self, j: Json, at: _decode._At) -> object:
        run(self.item.read_json(j, at))
        return self.item.read_json(j, at)


def test_the_meter_stops_a_decoder_that_repeats_its_work(monkeypatch: pytest.MonkeyPatch) -> None:
    """Spec §9.8: `step-budget` above 101 steps a value and 65 a character, and 1024 once."""
    monkeypatch.setattr(_accel, "native", None)
    limits = haus.DEFAULT_LIMITS
    array, twice = _decode._Array(), _Twice()
    array.item, twice.item = twice, array
    for levels, fails in ((8, False), (14, True), (100, True)):
        text = "[" * levels + "]" * levels
        calls: list[Callable[[], object]] = [
            partial(_decode.decode, array, haus.parse(text), limits),
            partial(_decode.from_schema_json, array, read_json(text, limits), limits),
        ]
        for call in calls:
            if not fails:
                call()
                continue
            with pytest.raises(HausDecodeError) as e:
                call()
            assert e.value.code == "step-budget"
            assert f"more than {1024 + 101 * levels} steps" in e.value.reason


def test_decoding_a_value_that_contains_itself_ends() -> None:
    """One changed after it was built: its input is counted up to the length that it had."""
    t = compile_schema("type T = Array T")["T"]
    v = Array([Array(()) for _ in range(3)])
    object.__setattr__(v, "items", (v, v, v))
    with pytest.raises(HausDecodeError) as e:
        t.decode(v)
    assert e.value.code in ("step-budget", "nesting-too-deep")


def test_the_costliest_schema_stays_within_the_meter(monkeypatch: pytest.MonkeyPatch) -> None:
    """Spec §15: 4 secrets around each value, and a rule that takes about what one may: 95 operations for a value,
    and steps for each character."""
    contexts: list[_decode._Context] = []
    over_budget = _decode._At.over_budget

    def counting(at: _decode._At) -> None:
        contexts.append(at.ctx)
        over_budget(at)

    monkeypatch.setattr(_accel, "native", None)
    monkeypatch.setattr(_decode._At, "over_budget", counting)
    secrets = "Secret (Secret {})"
    conditions = ", ".join(f"n mod {i + 2} >= 0" for i in range(47))
    schema = compile_schema(f"""
        type T = Array ({secrets.format("S")})
        type S = {secrets.format("V")}
        type V = closed < V Int64 String >
          by "test"
          where V(n, s): {conditions}, s is lower*
          ok  V(1, "a")
          bad V(1, "A")
    """)
    text = "[" + ", ".join(f'V({n}, "{"a" * n}")' for n in range(100)) + "]"
    schema["T"].parse(text)
    values, characters = map(sum, zip(*_decode._count_values(haus.parse(text)), strict=True))
    assert (values, characters) == (1 + 300, sum(1 + len(str(n)) + n for n in range(100)))
    assert 100 * (4 + 95 + 1) < contexts[0].steps <= 101 * values + 65 * characters


def test_a_wide_type_costs_what_is_in_the_data() -> None:
    """Spec §15: a record with thousands of optional fields costs no more to decode than its value, in the order of
    the type; a required field that is missing, or one too many, is still found."""
    fields = ", ".join(f"f{i}?: Int" for i in range(3000))
    s = compile_schema(f"type W = closed {{ a: Int, {fields}, z: Int }}\ntype A = Array W")
    one = s["W"].parse("{ z: 1, f2000: 2, f7: 3, a: 4 }")
    assert list(one) == ["a", "f7", "f2000", "z"]
    assert s["W"].canonical(one) == "{a:4,f2000:2,f7:3,z:1}"
    assert s["W"].from_json(s["W"].to_json(one)) == one
    for text, code, path in (
        ("{ a: 1, f1: 2 }", "missing-field", ()),
        ("{ a: 1, z: 2, y: 3 }", "unknown-field", ("y",)),
        ('{ z: 1, a: 1, f9: "x" }', "type-mismatch", ("f9",)),
    ):
        with pytest.raises(HausDecodeError) as e:
            s["W"].parse(text)
        assert (e.value.code, e.value.path) == (code, path)
    with pytest.raises(HausEncodeError, match="missing field 'z'"):
        s["W"].encode({"a": 1, "f1": 2})
    with pytest.raises(HausEncodeError, match="unexpected field"):
        s["W"].encode({"a": 1, "z": 2, "y": 3})


# ── streams and codecs ───────────────────────────────────────


def test_streams_decode_each_value_with_its_index() -> None:
    t = SCHEMA["Events"]
    assert t.stream
    assert list(t.parse_stream([b"Empty,\nPoint(1, 2),", b"\nHexagon,\n"])) == [
        Tagged("Empty"),
        Tagged("Point", (1.0, 2.0)),
        Unknown(Variant("Hexagon")),
    ]
    with pytest.raises(HausDecodeError) as e:
        list(t.parse_stream(['Empty, Circle { r: "1" },']))
    assert e.value.path == (1, "r")
    assert "".join(t.encode_all([Tagged("Empty"), Tagged("Circle", {"r": 1.0})])) == "Empty,\nCircle{r:1},\n"


def test_an_error_in_stream_item_3_is_at_its_index_then_its_place() -> None:
    """Spec §15: in a stream, the path of an error in an item starts with the item's index."""
    t = compile_schema("type Item = { price: Float64, sizes: Array Int32 }")["Item"]
    items = "{ price: 1, sizes: [] }," * 3 + ' { price: 2, sizes: [1, "x"] },'
    with pytest.raises(HausDecodeError) as e:
        list(t.parse_stream([items]))
    assert (e.value.code, format_path(e.value.path)) == ("type-mismatch", "$[3].sizes[1]")
    with pytest.raises(HausDecodeError) as e:
        list(t.decode_all(haus.parse_all(items)))
    assert (e.value.code, format_path(e.value.path)) == ("type-mismatch", "$[3].sizes[1]")
    lines = '{"price":1,"sizes":[]}\n' * 3 + '{"price":"2","sizes":[]}\n'
    with pytest.raises(HausDecodeError) as e:
        list(t.from_json_lines(lines))
    assert (e.value.code, format_path(e.value.path)) == ("type-mismatch", "$[3].price")
    item: dict[str, object] = {"price": 1.0, "sizes": []}
    with pytest.raises(HausEncodeError) as f:
        list(t.encode_all([item, item, item, {"price": 1.0, "sizes": [0.5]}]))
    assert (f.value.code, format_path(f.value.path)) == ("cannot-encode", "$[3].sizes[0]")


# ── record cases (spec §15, §16.3) ───────────────────────────

_INLINE = "type V = < Box { w: Int32, tags?: Array String } | Pair Int32 Int32 >"
_EXTRACTED = {
    "by name": "type R = { w: Int32, tags?: Array String }\ntype V = < Box R | Pair Int32 Int32 >",
    "in parentheses": "type V = < Box ({ w: Int32, tags?: Array String }) | Pair Int32 Int32 >",
    "through aliases": "type R = { w: Int32, tags?: Array String }\ntype A = R\ntype B = A\n"
    "type V = < Box B | Pair Int32 Int32 >",
    "applied generic": "type Page a = { w: a, tags?: Array String }\ntype V = < Box (Page Int32) | Pair Int32 Int32 >",
    "applied name giving a record": "type Id a = a\ntype R = { w: Int32, tags?: Array String }\n"
    "type V = < Box (Id R) | Pair Int32 Int32 >",
    "generic in a generic": "type Page a = { w: a, tags?: Array String }\ntype G a = < Box (Page a) | Pair a a >\n"
    "type V = G Int32",
}


@pytest.mark.parametrize("schema", _EXTRACTED.values(), ids=list(_EXTRACTED))
def test_naming_a_record_changes_nothing(schema: str) -> None:
    inline, named = compile_schema(_INLINE)["V"], compile_schema(schema)["V"]
    for text in ("Box { w: 1 }", 'Box({ w: 2, tags: ["a"] })', "Box { w: 3, x: 4 }", "Pair(1, 2)"):
        host = inline.parse(text)
        assert named.parse(text) == host
        assert named.to_json(host) == inline.to_json(host)  # byte for byte
        assert named.canonical(host) == inline.canonical(host)
        assert named.from_json(inline.to_json(host)) == host
    assert named.parse("Box { w: 1 }") == Tagged("Box", {"w": 1})
    assert named.to_json(Tagged("Box", {"w": 1})) == '{"_tag":"Box","w":1}'
    for bad, code in (('{"_tag":"Box","value":{"w":1}}', "missing-field"), ('{"_tag":"Box"}', "missing-field")):
        with pytest.raises(HausDecodeError) as e:
            named.from_json(bad)
        assert e.value.code == code


def test_a_type_parameter_is_never_a_record_case() -> None:
    s = compile_schema("""
        type R = { w: Int32 }
        type G a = < Box a >
        type V = G R
        type Out = Result String R
    """)
    assert s["V"].parse("Box { w: 1 }") == Tagged("Box", ({"w": 1},))
    assert s["V"].to_json(Tagged("Box", ({"w": 1},))) == '{"_tag":"Box","value":{"w":1}}'
    assert s["Out"].to_json(Tagged("Ok", ({"w": 1},))) == '{"_tag":"Ok","value":{"w":1}}'
    # Different JSON forms, so `< Box a >` with a := R and `< Box R >` are not one instance.
    s = compile_schema(
        "type R = { w: Int32 }\ntype W x = { v: x }\ntype G a = W < Box a >\ntype A = G R\ntype B = W < Box R >"
    )
    assert s["A"].to_json({"v": Tagged("Box", ({"w": 1},))}) == '{"v":{"_tag":"Box","value":{"w":1}}}'
    assert s["B"].to_json({"v": Tagged("Box", {"w": 1})}) == '{"v":{"_tag":"Box","w":1}}'


def test_record_cases_by_name_in_the_model() -> None:
    from haus.schema import PositionalPayload, VariantType, parse_schema_file

    f = parse_schema_file("type R = { w: Int32 }\ntype A = R\ntype V = < Box A | Sec (Secret R) | Two R R >")
    v = f.instance("V")
    assert v is not None and isinstance(v.body, VariantType)
    box, sec, two = (c.payload for c in v.body.cases)
    assert isinstance(box, PositionalPayload) and box.record is not None and box.record.fields[0].key == "w"
    assert isinstance(sec, PositionalPayload) and sec.record is None
    assert isinstance(two, PositionalPayload) and two.record is None


def test_record_cases_by_name_keep_their_errors_and_recursion() -> None:
    s = compile_schema("""
        type R = { w: Int32, next?: V }
        type V = < Box R | End >
        type Strict = closed { id: Int32 }
        type S = < Box Strict >
    """)
    v = s["V"]
    value = v.parse("Box { w: 1, next: Box { w: 2, next: End } }")
    assert value == Tagged("Box", {"w": 1, "next": Tagged("Box", {"w": 2, "next": Tagged("End")})})
    assert v.to_json(value) == '{"_tag":"Box","w":1,"next":{"_tag":"Box","w":2,"next":{"_tag":"End"}}}'
    assert v.from_json(v.to_json(value)) == value
    for text in ("Box(1)", "Box(1, 2)", "Box", "Box({ w: 1 }, { w: 2 })"):  # as for `Circle { … }`
        with pytest.raises(HausDecodeError) as e:
            v.parse(text)
        assert e.value.code == "wrong-payload" and e.value.path == ()
    with pytest.raises(HausDecodeError) as e:
        v.parse('Box { w: "1" }')
    assert e.value.path == ("w",)
    with pytest.raises(HausDecodeError) as e:
        s["S"].from_json('{"_tag":"Box","id":1,"x":2}')
    assert e.value.code == "unknown-field"
    with pytest.raises(HausDecodeError) as e:
        s["S"].parse("Box { id: 1, x: 2 }")
    assert e.value.code == "unknown-field"


def test_values_built_in_code_count_empty_containers_as_levels() -> None:
    """Spec §7: an empty record, array or record payload is a level, in values built in code as when parsed."""
    one = Limits(max_depth=1)
    s = compile_schema(
        "type A = Array (Array Int32)\ntype R = { a: {} }\ntype W = Array (< T {} >)\n"
        "type M = Map (Map Int32)\ntype X = Any"
    )
    typed: list[tuple[str, object]] = [("A", [[]]), ("R", {"a": {}}), ("W", [Tagged("T", {})]), ("M", {"a": {}})]
    for name, value in typed:
        t = s[name]
        with pytest.raises(HausEncodeError) as e:
            t.encode(value, limits=one)
        assert e.value.code == "nesting-too-deep", name
        with pytest.raises(HausEncodeError) as j:
            t.to_json(value, limits=one)
        assert j.value.code == "nesting-too-deep", name
        # The same value parsed is as deep.
        with pytest.raises(haus.HausSyntaxError) as p:
            t.parse(haus.canonical(t.encode(value)), limits=one)
        assert p.value.code == "nesting-too-deep"
    raw: list[haus.Value] = [Array((Array(()),)), Record({"a": Record({})}), Array((Variant("T", (Record({}),)),))]
    for v in raw:
        with pytest.raises(HausEncodeError, match="nesting"):
            s["X"].encode(v, limits=one)
        with pytest.raises(HausEncodeError, match="nesting"):
            s["X"].to_json(v, limits=one)
        assert s["X"].encode(v, limits=Limits(max_depth=2)) == v


def test_an_unlisted_field_of_a_closed_record_is_not_written() -> None:
    """`unknown-field`, as when it is read (spec §15, "Encoding")."""
    s = compile_schema("""
        type Base = { id: Int }
        type C = closed { ...Base, inner?: closed { a: Int }, k?: Secret (closed { a: Int }) }
        type V = < K closed { a: Int } | O { a: Int } >
        type O = { id: Int }
    """)
    cases: list[tuple[str, object, str, str]] = [
        ("C", {"id": 1, "extra": 2}, "unknown-field", "$.extra"),
        ("C", {"id": 1, "inner": {"a": 1, "extra": 2}}, "unknown-field", "$.inner.extra"),
        ("V", Tagged("K", {"a": 1, "extra": 2}), "unknown-field", "$.extra"),
        ("C", {"id": 1, "k": Secret({"a": 1, "hunter2": 2})}, "invalid-secret", "$.k"),
        # A missing field comes first, as in decoding; a key that is no string is no field.
        ("C", {"extra": 2}, "cannot-encode", "$"),
        ("C", {"id": 1, 2: 3}, "cannot-encode", "$[2]"),
    ]
    for name, value, code, path in cases:
        for write in (s[name].encode, s[name].to_json):
            with pytest.raises(HausEncodeError) as e:
                write(value, reveal_secrets=True)
            assert (e.value.code, format_path(e.value.path)) == (code, path), value
            assert "hunter2" not in str(e.value)
    assert s["O"].encode({"id": 1, "extra": 2}) == Record({"id": Number("1")})
    assert s["V"].to_json(Tagged("O", {"a": 1, "extra": 2})) == '{"_tag":"O","a":"1"}'


def test_a_schema_text_has_at_most_1_mib() -> None:
    """Text given in code has the limit of a file, in UTF-8 bytes (spec §13.3)."""
    text = "type A = Int //"
    rest = haus.schema.MAX_SCHEMA_SIZE - len(text)
    fits, over = text + "x" * rest, text + "é" * (rest // 2) + "xx"
    assert len(over) < haus.schema.MAX_SCHEMA_SIZE
    app = "import ./a (A)\ntype B = A"
    loads: list[Callable[[str], object]] = [
        compile_schema,
        haus.schema.parse_schema_file,
        lambda t: haus.compile(haus.Sources.make(app, {"a.schema.haus": t})),
    ]
    for load in loads:
        load(fits)
        for t in (over, fits + "x"):
            with pytest.raises(haus.schema.HausSchemaFileError) as e:
                load(t)
            assert e.value.code == "file-too-large"
