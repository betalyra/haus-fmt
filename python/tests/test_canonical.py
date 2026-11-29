"""The canonical form, equality, hashing and order (spec §12)."""

from __future__ import annotations

import hashlib
import subprocess
import sys
from collections.abc import Callable
from functools import cmp_to_key
from typing import cast

import pytest

import haus
from haus import Array, Bytes, HausEncodeError, Limits, Number, Record, String, Value, Variant
from haus._value import array_unchecked, record_unchecked, string_unchecked, variant_unchecked
from haus.schema import compile_schema


def c(text: str) -> str:
    return haus.canonical(haus.parse(text))


def test_writes_the_spec_example() -> None:
    assert c('Order { total: 19.90, id: 0xFF, "x-y": 1e+5, p: Point(1, 2) }') == (
        'Order{id:255,p:Point(1,2),total:19.90,"x-y":1e5}'
    )


def test_ignores_layout_comments_key_order_and_spelling() -> None:
    a = haus.parse('{ b: [1_000, 0b11], /* c */ a: Tag({ x: x"0B 34" }) }')
    b = haus.parse('{a:Tag{x:x"0b34"},b:[1000,3]}')
    assert haus.canonical(a) == '{a:Tag{x:x"0b34"},b:[1000,3]}'
    assert haus.equals(a, b)


def test_keeps_what_section_2_tells_apart() -> None:
    assert not haus.equals(haus.parse("1.0"), haus.parse("1"))
    assert not haus.equals(haus.parse("{}"), haus.parse("{ x: None }"))
    assert not haus.equals(haus.parse('"caf\\u{E9}"'), haus.parse('"cafe\\u{301}"'))
    assert not haus.equals(haus.parse("-0"), haus.parse("0"))


def test_keeps_the_sign_of_a_hex_or_binary_zero() -> None:
    # -0x0 is -0, as -0 is (spec §2).
    assert [v.text for v in haus.parse_all("-0x0, -0b0, -0x0_0, 0x0, -0") if isinstance(v, Number)] == [
        "-0",
        "-0",
        "-0",
        "0",
        "-0",
    ]
    assert haus.equals(haus.parse("-0x0"), haus.parse("-0"))
    assert not haus.equals(haus.parse("-0x0"), haus.parse("0"))
    assert c("[-0x0, -0b0, 0x0]") == "[-0,-0,0]"
    assert haus.hash(haus.parse("-0x0")) == haus.hash(haus.parse("-0"))


def test_escapes_only_what_it_must() -> None:
    assert c('"tab\\tquote\\" \\u{41} \\u{1b} \\u{202e} café 😀"') == '"tab\\tquote\\" A \\u{1B} \\u{202E} café 😀"'
    assert c('"""\n  two\n  lines\n  """') == '"two\\nlines"'
    assert c('"\\u{7f}\\u{9f}\\u{a0}\\r\\\\"') == '"\\u{7F}\\u{9F}\xa0\\r\\\\"'


def test_escapes_the_line_and_paragraph_separators() -> None:
    # U+2028 and U+2029 are escaped, as some software splits lines at them; their neighbours are not.
    assert c('"a\u2028b\u2029c"') == '"a\\u{2028}b\\u{2029}c"'
    assert c('"\\u{2027}\\u{2028}\\u{2029}\\u{202F}"') == '"\u2027\\u{2028}\\u{2029}\u202f"'
    assert c('{ "\u2028": 1 }') == '{"\\u{2028}":1}'
    assert haus.parse(c('"\u2028\u2029"')) == String("\u2028\u2029")


def test_sorts_keys_by_code_point() -> None:
    # U+FFFD sorts before U+1F600 by code point (as UTF-16 units it's the other way round).
    assert c('{ "😀": 1, "�": 2, a: 3, "Z": 4 }') == '{"Z":4,a:3,"�":2,"😀":1}'


def test_quotes_keys_that_are_not_identifiers() -> None:
    assert c('{ "a-b": 1, "": 2, "_x9": 3, "9": 4 }') == '{"":2,"9":4,_x9:3,"a-b":1}'


def test_writes_a_single_record_payload_as_tag_braces() -> None:
    assert c("[None, Some(1), Circle({ r: 1 }), Pair({ a: 1 }, 2)]") == "[None,Some(1),Circle{r:1},Pair({a:1},2)]"


def test_writes_a_huge_hex_integer_in_decimal() -> None:
    big = "0x" + "f" * 829  # the most hex digits the default number limit takes
    assert c(big) == str(16**829 - 1)
    assert c("-" + big) == str(1 - 16**829)
    assert len(c("-" + big)) <= 1000


def test_writes_every_integer_in_decimal_whatever_its_length() -> None:
    # Every value has a canonical form (spec §12): an integer of any size is written with all its digits.
    loose = haus.Limits(max_number_length=6000)
    assert haus.canonical(haus.parse("1" + "0" * 1000, limits=loose)) == "1" + "0" * 1000
    assert haus.canonical(haus.parse("1." + "0" * 1000, limits=loose)) == "1." + "0" * 1000
    huge = "-" + "9" * 5000  # past int's str limit
    assert haus.canonical(haus.parse(huge, limits=loose)) == huge


def test_a_1300_digit_integer_has_a_decimal_canonical_form_and_hash() -> None:
    # Only a parser with a raised number limit makes one; a container built from it keeps it (spec §7).
    digits = "1" + "0" * 1299
    parsed = haus.parse(digits, limits=haus.Limits(max_number_length=2000))
    built = Record({"a": parsed})
    assert haus.canonical(parsed) == digits
    assert haus.canonical(built) == "{a:" + digits + "}"
    want = hashlib.sha256(digits.encode()).hexdigest()
    hashers: list[Callable[[haus.Value], str]] = [
        haus.hash,
        lambda v: haus.hash_all([v]),
    ]
    for h in hashers:
        assert h(parsed) == want
    assert haus.equals(parsed, haus.parse(digits, limits=haus.Limits(max_number_length=2000)))
    assert not haus.equals(parsed, Number("0"))
    assert haus.compare(parsed, Number("2")) == -1


def test_parses_back_to_the_same_value() -> None:
    v = Record({"s": String('"\n\u202e'), "n": Number("19.90")})
    assert haus.parse(haus.canonical(v)) == v


def test_compare_orders_by_the_bytes_of_the_canonical_forms() -> None:
    vs = haus.parse_all('9, 10, [], "�", "😀", { b: 1, a: 2 }, { a: 2, b: 1 }, Some(1), -1')
    assert [haus.canonical(v) for v in sorted(vs, key=cmp_to_key(haus.compare))] == [
        '"�"',
        '"😀"',
        "-1",
        "10",
        "9",
        "Some(1)",
        "[]",
        "{a:2,b:1}",
        "{a:2,b:1}",
    ]
    assert haus.compare(vs[5], vs[6]) == 0
    assert haus.compare(haus.parse("1.0"), haus.parse("1")) == 1
    assert haus.compare(haus.parse("1"), haus.parse("1.0")) == -1


def test_hash_is_sha256_of_the_canonical_form() -> None:
    assert haus.hash(haus.parse("{ a: 1 }")) == "f09a9231c12685ac5f0b6f0b06c9154f13dc3a5b3548db5142c19bde1383f261"
    assert (
        haus.hash(haus.parse('Order { total: 19.90, id: 0xFF, "x-y": 1e+5, p: Point(1, 2) }'))
        == "d324549b0e26394cc4f2a1fc7ac2647179da2d244c66763381c9cb63dbf8a104"
    )


def test_hash_is_the_same_for_equal_values() -> None:
    a, b = haus.parse_all("{ x: 1, y: [2] }, { y: [ 2, ], x: 1 }")
    assert haus.hash(a) == haus.hash(b)


# ── values built in code: normalized and checked by the constructors (spec §11), so nothing here fails ──


@pytest.mark.parametrize(
    ("value", "text"),
    [
        (Number("1e+05"), "1e5"),
        (Number("1E5"), "1e5"),
        (Number("0xFF"), "255"),
        (Number("-0x0"), "-0"),
        (Number("1_000"), "1000"),
        (Array((Number("1"), Number("1e+05"))), "[1,1e5]"),
        (Number("1e6144"), "1e6144"),
        (Number("1" + "_0" * 600), "1" + "0" * 600),  # 1201 characters, 601 normalized
    ],
)
def test_numbers_built_in_code_are_normalized(value: Value, text: str) -> None:
    parsed = haus.parse(text)
    assert haus.canonical(value) == text
    assert value == parsed
    assert haus.equals(value, parsed)
    assert haus.hash(value) == haus.hash(parsed)


@pytest.mark.parametrize(
    ("literal", "code"),
    [
        ("3E70955681357760880162", "exponent-too-large"),
        ("1e+99999999999999999999", "exponent-too-large"),
        ("1_0e-0099999999999999999999", "exponent-too-large"),
        ("1e6145", "exponent-too-large"),
        ("1" * 1001, "number-too-long"),
        ("0x" + "f" * 840, "number-too-long"),  # its decimal form is longer than 1000
    ],
)
def test_numbers_built_in_code_are_within_the_number_limits(literal: str, code: str) -> None:
    # Spec §11: a literal past the limits is a number, refused for its length when it is built (fuzz round C, F3).
    with pytest.raises(HausEncodeError) as e:
        Number(literal)
    assert e.value.code == code
    # A parser with the default limits refuses it with the same code.
    with pytest.raises(haus.HausSyntaxError) as p:
        haus.parse(literal)
    assert p.value.code == code


def test_built_values_have_a_canonical_form_hash_and_order() -> None:
    v = Record(
        [
            ("b", Array([Number("1"), String("x\u2028y"), Bytes(bytearray(b"\x0b"))])),
            ("a", Variant("Tag", [Record({"z": Number("0b11")})])),
        ]
    )
    assert haus.canonical(v) == '{a:Tag{z:3},b:[1,"x\\u{2028}y",x"0b"]}'
    assert haus.equals(v, haus.parse(haus.canonical(v)))
    assert haus.hash(v) == haus.hash_all([v])
    assert haus.compare(v, v) == 0


@pytest.mark.parametrize(
    ("build", "code"),
    [
        (lambda: Number("01"), "invalid-number"),
        (lambda: Number("NaN"), "invalid-number"),
        (lambda: Number(""), "invalid-number"),
        (lambda: Number("1\x002"), "invalid-number"),
        (lambda: Number(cast("str", 5)), "cannot-encode"),
        (lambda: Number(cast("str", 1.5)), "cannot-encode"),
        (lambda: Number("1\ud800"), "cannot-encode"),
        (lambda: Variant("lower"), "invalid-tag"),
        (lambda: Variant(""), "invalid-tag"),
        (lambda: Variant("A-B"), "invalid-tag"),
        (lambda: Variant("A\ud800"), "invalid-tag"),  # a tag is checked before it is encoded (spec §11)
        (lambda: Variant("\ud800"), "invalid-tag"),
        (lambda: Variant(type("Tag", (str,), {})("\udc00")), "invalid-tag"),
        (lambda: Variant(cast("str", None)), "cannot-encode"),
        (lambda: Variant("A", cast("tuple[Value, ...]", (1,))), "cannot-encode"),
        (lambda: Record([("a", Number("1")), ("a", Number("2"))]), "duplicate-key"),
        (lambda: Record({"a\ud800": Number("1")}), "cannot-encode"),
        (lambda: Record([("\udc00", Number("1"))]), "cannot-encode"),
        (lambda: Record(cast("dict[str, Value]", {1: Number("1")})), "cannot-encode"),
        (lambda: Record(cast("dict[str, Value]", {"a": 1})), "cannot-encode"),
        (lambda: Record(cast("list[tuple[str, Value]]", [("a", Number("1"), Number("2"))])), "cannot-encode"),
        (lambda: Record(cast("dict[str, Value]", 5)), "cannot-encode"),
        (lambda: String("x\ud800y"), "cannot-encode"),
        (lambda: String("\udc00"), "cannot-encode"),
        (lambda: String(cast("str", b"x")), "cannot-encode"),
        (lambda: Bytes(cast("bytes", "x")), "cannot-encode"),
        (lambda: Array(cast("tuple[Value, ...]", (object(),))), "cannot-encode"),
        (lambda: Array(cast("tuple[Value, ...]", (Number("1"), "2"))), "cannot-encode"),
        (lambda: Array(cast("tuple[Value, ...]", 5)), "cannot-encode"),
    ],
)
def test_a_constructor_rejects_what_is_no_haus_value(build: Callable[[], Value], code: str) -> None:
    with pytest.raises(HausEncodeError) as e:
        build()
    assert (e.value.code, e.value.path) == (code, ())


def test_constructors_take_any_iterable_and_keep_their_own_copy() -> None:
    items = [Number("1")]
    fields = {"a": Number("1")}
    a, r, v = Array(items), Record(fields), Variant("T", iter(items))
    items.append(Number("2"))
    fields["b"] = Number("2")
    assert (a.items, v.args, dict(r.fields)) == ((Number("1"),), (Number("1"),), {"a": Number("1")})
    assert Record([("a", Number("1"))]) == r == Record({"a": Number("1")})
    assert Bytes(memoryview(b"ab")).data == b"ab"
    assert type(Bytes(bytearray(b"ab")).data) is bytes


def test_a_value_never_changes() -> None:
    r = Record({"a": Number("1")})
    with pytest.raises(TypeError):
        cast("dict[str, Value]", r.fields)["a"] = r  # a read-only view: no record can contain itself
    with pytest.raises(AttributeError):
        r.fields = {}  # type: ignore[misc]
    with pytest.raises(AttributeError):
        Number("1").text = "01"  # type: ignore[misc]
    with pytest.raises(TypeError):

        class _Mine(Number):  # type: ignore[misc]
            pass


def test_a_lone_surrogate_never_hashes_like_its_replacement() -> None:
    with pytest.raises(HausEncodeError):
        String("x\ud800y")
    assert haus.hash(String("x�y")) == hashlib.sha256('"x�y"'.encode()).hexdigest()


def nested(levels: int, wrap: Callable[[Value], Value]) -> Value:
    v: Value = Number("1")
    for _ in range(levels):
        v = wrap(v)
    return v


WRAPS: list[tuple[Callable[[Value], Value], int]] = [
    (lambda v: Array((v,)), 256),
    (lambda v: Record({"a": v}), 256),
    (lambda v: Variant("T", (v,)), 256),
    (lambda v: Variant("T", (Record({"a": v}),)), 256),  # a record payload is one level (spec §7)
    (lambda v: Variant("T", (v, Variant("U"))), 256),  # a tag alone is none
]


@pytest.mark.parametrize(("wrap", "levels"), WRAPS)
def test_a_value_built_in_code_is_at_most_256_deep(wrap: Callable[[Value], Value], levels: int) -> None:
    """Spec §7, §11: the constructors check the default depth limit, counted as for values built in code."""
    v = nested(levels, wrap)
    assert haus.equals(haus.parse(haus.canonical(v)), v)
    with pytest.raises(HausEncodeError) as e:
        wrap(v)
    assert (e.value.code, e.value.path) == ("nesting-too-deep", ())
    assert Array(()) == haus.parse("[]") and Record({}) == haus.parse("{}")


@pytest.mark.parametrize(
    ("build", "code"),
    [
        (lambda: String("x" * (16 * 1024 * 1024 + 1)), "string-too-long"),
        (lambda: Bytes(bytes(8 * 1024 * 1024 + 1)), "string-too-long"),
        (lambda: Record({"k" * (16 * 1024 * 1024 + 1): Number("1")}), "key-too-long"),
        (lambda: Variant("T" * (16 * 1024 * 1024 + 1)), "tag-too-long"),
    ],
)
def test_a_constructor_applies_the_default_string_limit(build: Callable[[], Value], code: str) -> None:
    with pytest.raises(HausEncodeError) as e:
        build()
    assert (e.value.code, e.value.path) == (code, ())


def test_writers_apply_no_limits() -> None:
    """Spec §11, §12: a value parsed with larger limits is written whole, by every writer and the canonical form."""
    loose = Limits(max_depth=512, max_number_length=4000, max_exponent=1 << 20)
    text = "[" * 300 + "1" + "0" * 2000 + "e99999" + "]" * 300
    v = haus.parse(text, limits=loose)
    assert haus.canonical(v) == text
    assert haus.stringify(v, style="minimised") == text
    assert haus.hash(v) == haus.hash_all([v])
    assert haus.equals(haus.from_haus_json(haus.to_haus_json(v), limits=loose), v)
    # A container built from it keeps its depth: 301 levels are more than a constructor's limit.
    with pytest.raises(HausEncodeError) as e:
        Array((v,))
    assert e.value.code == "nesting-too-deep"


def shared(levels: int) -> Value:
    """An array holding the same array twice, `levels` deep: small in memory, 2**(levels + 1) - 1 values written."""
    v: Value = Array(())
    for _ in range(levels):
        v = Array((v, v))
    return v


def deep(levels: int, innermost: str) -> Value:
    """A value `levels` deep, arrays and variants with record payloads in turn: deeper than any value that exists
    can be (spec §7), so made as the encoders and readers make values, without the constructors' checks."""
    v: Value = string_unchecked(innermost)
    for i in range(levels):
        v = array_unchecked((v,)) if i % 2 == 0 else variant_unchecked("T", (record_unchecked({"a": v}),))
    return v


def test_any_depth_has_a_canonical_form_a_hash_and_an_order() -> None:
    """Spec §12: canonical, hash, hash_all, equals and compare work at any depth (no maximum)."""
    a, b, c = deep(100_000, "x"), deep(100_000, "x"), deep(100_000, "y")
    text = haus.canonical(a)
    assert text == "T{a:[" * 50_000 + '"x"' + "]}" * 50_000
    assert haus.hash(a) == haus.hash(b) == haus.hash_all([a])
    assert haus.equals(a, b)
    assert not haus.equals(a, c)
    assert haus.compare(a, b) == 0
    assert haus.compare(a, c) == -1
    assert haus.compare(c, a) == 1


def test_any_depth_has_python_equality_hash_and_repr() -> None:
    """Spec §7: `==`, `hash` and `repr` of a value built in code don't recurse, and freeing it doesn't either."""
    a, b, c = deep(100_000, "x"), deep(100_000, "x"), deep(100_000, "y")
    assert a == b and a != c and b != c
    x: Value = Number("1")
    y: Value = Number("1")
    for i in range(100_000):
        x, y = (
            (array_unchecked((x,)), array_unchecked((y,)))
            if i % 2
            else (variant_unchecked("T", (x,)), variant_unchecked("T", (y,)))
        )
    assert hash(x) == hash(y)
    with pytest.raises(TypeError, match="unhashable"):
        hash(a)  # it holds records
    text = repr(a)
    assert text.startswith("Variant(tag='T', args=(Record(fields={'a': Array(items=(Variant(")
    assert text.endswith("String(value='x')" + ",))}),))" * 50_000)
    del a, b, c, x, y  # freed without recursion (CPython's trashcan)


def test_equality_hash_and_repr_are_the_dataclass_ones() -> None:
    v = haus.parse('[1, { a: "x", b: [T, U(1, x"00")], c: {} }, [], [[]], V { k: 1 }]')
    assert repr(v) == (
        "Array(items=(Number(text='1'), Record(fields={'a': String(value='x'), 'b': Array(items=(Variant(tag='T',"
        " args=()), Variant(tag='U', args=(Number(text='1'), Bytes(data=b'\\x00'))))), 'c': Record(fields={})}),"
        " Array(items=()), Array(items=(Array(items=()),)), Variant(tag='V', args=(Record(fields={'k':"
        " Number(text='1')}),))))"
    )
    assert Record({"a": Number("1"), "b": String("x")}) == Record({"b": String("x"), "a": Number("1")})
    assert Record({"a": Number("1")}) != Record({"b": Number("1")})
    assert Record({"a": Number("1")}) != Record({"a": Number("1.0")})
    assert Array(()) != Variant("T") and Array((Number("1"),)) != (Number("1"),)
    assert Variant("T", (Number("1"),)) != Variant("U", (Number("1"),))
    assert Variant("T", (Number("1"),)) != Variant("T", (Number("1"), Number("1")))
    assert len({Array((String("x"),)), Array((String("x"),)), Variant("T"), Variant("T")}) == 2


SMALL_STACK = """
import sys, threading
import haus
from haus import Number
from haus._value import array_unchecked as array, variant_unchecked as variant

MAX = haus.Limits(max_depth=haus.MAX_SUPPORTED_DEPTH)
done = []

def run():
    text = "[" * 512 + "]" * 512
    haus.stringify(haus.parse(text, limits=MAX))
    haus.format(text, limits=MAX)
    try:  # read by recursive descent, which raises the recursion limit
        haus.parse("[" * 511 + "x" + "]" * 511, limits=MAX)
    except haus.HausSyntaxError:
        pass
    haus.from_haus_json(haus.to_haus_json(haus.parse(text, limits=MAX)), limits=MAX)
    a, b = Number("1"), Number("1")
    for i in range(100_000):  # deeper than any value that exists, as the encoders make values
        a, b = (array((a,)), array((b,))) if i % 2 else (variant("T", (a,)), variant("T", (b,)))
    assert a == b and hash(a) == hash(b) and repr(a).endswith("))")
    haus.canonical(a)
    del a, b
    done.append(sys.getrecursionlimit())

threading.stack_size(512 * 1024)
t = threading.Thread(target=run)
t.start()
t.join()
assert done and done[0] > 1000, done
"""


def test_the_supported_depth_on_a_small_stack() -> None:
    """Spec §7: the parser, the writers, the formatter and the JSON mappings at the maximum depth, and `==`, `hash`
    and `repr` of a deep value built in code, on a thread with a 512 KiB stack, after the recursion limit was raised
    for the maximum depth. In a process of its own: a stack overflow kills it."""
    run = subprocess.run([sys.executable, "-c", SMALL_STACK], capture_output=True, text=True, timeout=300)
    assert run.returncode == 0, run.stderr[-2000:]


def node_error(f: Callable[[], object]) -> tuple[str, tuple[str | int, ...]]:
    with pytest.raises(HausEncodeError) as e:
        f()
    return e.value.code, e.value.path


def test_the_node_limit_counts_each_place_a_shared_part_is_in() -> None:
    """Spec §7, "Size": a constructor refuses a container written as more than 64 Mi values (`too-many-nodes`)."""
    assert haus.canonical(shared(2)) == "[[[],[]],[[],[]]]"
    biggest = shared(25)  # 2**26 - 1 values written: built, as it is within the limit
    with pytest.raises(HausEncodeError) as e:
        Array((biggest, biggest))
    assert (e.value.code, e.value.path) == ("too-many-nodes", ())
    with pytest.raises(HausEncodeError) as e:  # a record payload is one value, its field values more
        Variant("T", (Record({"a": biggest, "b": Number("1")}),))
    assert e.value.code == "too-many-nodes"
    assert haus.DEFAULT_LIMITS.max_nodes == 64 * 1024 * 1024


def changed_value() -> Value:
    """An array that contains itself, made past the constructors: a programming error, which spec §11's safety
    net stops."""
    a = Array((Number("1"),))
    object.__setattr__(a, "items", (a,))
    return a


def test_a_value_changed_after_it_was_built_is_value_changed() -> None:
    """Spec §11: the writers, canonical form, hash, equality and order count what they visit, and stop."""
    v = changed_value()
    for write in (haus.canonical, haus.hash, haus.stringify, haus.to_haus_json):
        assert node_error(lambda write=write: write(v)) == ("value-changed", ())  # type: ignore[misc]
    assert node_error(lambda: haus.hash_all([Number("1"), v])) == ("value-changed", (1,))
    assert node_error(lambda: haus.stringify_all([Number("1"), v])) == ("value-changed", (1,))
    with pytest.raises(HausEncodeError, match="second"):  # the message says which operand (spec §12)
        haus.equals(Number("1"), v)
    with pytest.raises(HausEncodeError, match="first"):
        haus.compare(v, Number("1"))


def test_encoders_with_a_schema_have_the_node_limit_too() -> None:
    t = compile_schema("type T = Any")["T"]
    assert t.canonical(shared(2), limits=Limits(max_nodes=7)) == "[[[],[]],[[],[]]]"
    assert node_error(lambda: t.canonical(shared(2), limits=Limits(max_nodes=6))) == ("too-many-nodes", ())
    items = t.encode_all([shared(1), shared(2)], limits=Limits(max_nodes=6))
    assert node_error(lambda: list(items)) == ("too-many-nodes", (1,))


def test_the_json_writer_writes_shared_parts_each_time() -> None:
    assert haus.to_haus_json(shared(1)) == '{"_haus":1,"_value":[[],[]]}'
    assert list(haus.to_haus_json_lines([shared(1)])) == ['{"_haus":1,"_value":[[],[]]}\n']
    assert node_error(lambda: list(haus.to_haus_json_lines([shared(1), changed_value()]))) == ("value-changed", (1,))
