"""The haus data model, exactly as written in the source (spec §1).

No schema has been applied: numbers keep their exact literal text, and
variants are generic. Equality follows spec §2: field order doesn't matter,
`1.0` and `1` are different numbers, and `Tag { … }` equals `Tag({ … })`.

The constructors build only haus values within the default limits (spec §7,
§11, "Values built in code"): they raise `HausEncodeError` (at the path `$`)
for anything else, so what they build can always be written, compared and
hashed, and those never raise.

    >>> Number("1E+05"), Number("0xFF")
    (Number(text='1e5'), Number(text='255'))
    >>> Number("01")
    Traceback (most recent call last):
    ...
    haus._errors.HausEncodeError: not a number literal: "01" at $

Each container records its depth and its size (spec §7) when it is built,
so building one costs one step per part, and a value whose parts share each
other (a DAG) is refused as soon as it would be written as more than
`DEFAULT_MAX_NODES` values (`too-many-nodes`). Parsed values record them too,
and aren't held to the node limit.

Values are immutable (frozen, with tuples and a read-only mapping inside),
and can't be subclassed. One built or changed past the constructors
(`object.__new__`, `object.__setattr__`) isn't a haus value, a programming
error: the writers, the canonical form, hashing, equality and order then
stop with `value-changed` rather than hang (spec §11), and what else they do
with it is undefined.
"""

from __future__ import annotations

import re
from collections.abc import Callable, Iterable, Mapping, Sequence
from dataclasses import dataclass, field
from decimal import Decimal
from types import MappingProxyType
from typing import Final, Never, TypeAlias, cast, final, overload

from ._error_codes import ErrorCode
from ._errors import HausEncodeError
from ._scan import NORMALIZED_NUMBER, TAG, quote_for_message

DEFAULT_MAX_DEPTH: Final = 256
DEFAULT_MAX_NUMBER_LENGTH: Final = 1000
DEFAULT_MAX_EXPONENT: Final = 6144
DEFAULT_MAX_STRING_LENGTH: Final = 16 * 1024 * 1024
DEFAULT_MAX_NODES: Final = 64 * 1024 * 1024
"""The default limits of spec §7, which the constructors apply (`Limits` has them as its defaults)."""

_SURROGATE: Final = re.compile(r"[\ud800-\udfff]")
_EXPONENT: Final = re.compile(r"e-?([0-9]+)$")


def _fail(code: ErrorCode, reason: str) -> Never:
    raise HausEncodeError(reason, (), code)


def _too_long(s: str, code: ErrorCode, what: str) -> str:
    if len(s) > DEFAULT_MAX_STRING_LENGTH:
        _fail(code, f"{what} longer than {DEFAULT_MAX_STRING_LENGTH} characters, the limit")
    return s


def _sealed(cls: type) -> Never:
    raise TypeError(f"{cls.__mro__[1].__name__} can't be subclassed: a haus value is one of the six classes")


def _str(s: object, what: str) -> str:
    """`s` as Unicode text: an exact `str` without lone surrogates."""
    if type(s) is not str:
        if not isinstance(s, str):
            _fail("cannot-encode", f"{what} that isn't a str: {type(s).__name__}")
        s = str.__str__(s)  # a plain copy of a subclass
    if not s.isascii() and _SURROGATE.search(s):
        _fail("cannot-encode", f"{what} with a lone surrogate (not Unicode text)")
    return s


def _values(values: object, what: str) -> tuple[Value, ...]:
    """The items of an array or the arguments of a variant: a tuple of haus values."""
    if type(values) is not tuple and not isinstance(values, Iterable):
        _fail("cannot-encode", f"{what} that aren't an iterable of values: {type(values).__name__}")
    items = tuple(cast("Iterable[object]", values))  # a tuple itself, not a copy
    if not _VALUE_TYPES.issuperset(map(type, items)):
        odd = next(x for x in items if type(x) not in _VALUE_TYPES)
        _fail("cannot-encode", f"{what} with something that isn't a haus value: {type(odd).__name__}")
    return cast("tuple[Value, ...]", items)


@final
@dataclass(frozen=True, slots=True, init=False)
class Number:
    """An exact number: the normalized literal (spec §2).

    Built from any number literal, normalized as the parser normalizes it: digit separators
    are removed, the exponent is written as its value, and hex and binary literals become
    decimal integers: `"19.90"`, `"-1e10"`, `"255"`. Text that isn't a number literal
    (`"01"`, `"NaN"`, `""`) is `invalid-number`, and anything but a `str` `cannot-encode`.
    The number limits apply to the normalized literal (spec §11): more than 1000 characters
    is `number-too-long`, an exponent beyond 6144 `exponent-too-large`.
    """

    text: str

    def __init__(self, text: str) -> None:
        normalized = text if type(text) is str and NORMALIZED_NUMBER.fullmatch(text) else _normalized(text)
        _set_text(self, _within_number_limits(normalized))

    def __init_subclass__(cls) -> None:
        _sealed(cls)

    def is_integer_literal(self) -> bool:
        """Whether the literal is written as an integer (no fraction, no exponent)."""
        return "." not in self.text and "e" not in self.text

    def to_int(self) -> int:
        """The value as an `int`. Raises `ValueError` unless it is written as an integer."""
        if not self.is_integer_literal():
            raise ValueError(f"not an integer literal: {quote_for_message(self.text)}")
        return int(self.text)

    def to_decimal(self) -> Decimal:
        """The exact value. `Decimal` keeps the scale: `19.90` stays `19.90`."""
        return Decimal(self.text)


def _normalized(text: object) -> str:
    """The normalized text of a literal in another spelling (`1_000` → `1000`), without limits."""
    from ._number import UNLIMITED, normalize_number  # the parser's, which imports the values

    literal = _str(text, "a number")
    if (normalized := normalize_number(literal, UNLIMITED)) is None:
        _fail("invalid-number", f'not a number literal: "{quote_for_message(literal)}"')
    return normalized


def _within_number_limits(text: str) -> str:
    """The normalized literal `text`, if it is within the default number limits (the length first, as a parser
    meets it)."""
    if len(text) > DEFAULT_MAX_NUMBER_LENGTH:
        _fail("number-too-long", f"number literal longer than {DEFAULT_MAX_NUMBER_LENGTH} characters, the limit")
    if (m := _EXPONENT.search(text)) and (len(m[1]) > 15 or int(m[1]) > DEFAULT_MAX_EXPONENT):
        _fail("exponent-too-large", f"exponent larger than {DEFAULT_MAX_EXPONENT}, the limit")
    return text


@final
@dataclass(frozen=True, slots=True, init=False)
class String:
    """A string: Unicode text. One with a lone surrogate, which has no UTF-8 form, is `cannot-encode`;
    one of more than 16 Mi characters `string-too-long`."""

    value: str

    def __init__(self, value: str) -> None:
        s = value if type(value) is str and value.isascii() else _str(value, "a string")
        _set_value(self, _too_long(s, "string-too-long", "a string"))

    def __init_subclass__(cls) -> None:
        _sealed(cls)


@final
@dataclass(frozen=True, slots=True, init=False)
class Bytes:
    """A byte string, written `x"0b34ff"`. A `bytearray` or `memoryview` is copied to `bytes`.
    One of more than 8 Mi bytes (16 Mi hex digits) is `string-too-long`."""

    data: bytes

    def __init__(self, data: bytes | bytearray | memoryview) -> None:
        b = data if type(data) is bytes else _bytes(data)
        if 2 * len(b) > DEFAULT_MAX_STRING_LENGTH:
            _fail("string-too-long", f"a byte string longer than {DEFAULT_MAX_STRING_LENGTH} hex digits, the limit")
        _set_data(self, b)

    def __init_subclass__(cls) -> None:
        _sealed(cls)


def _bytes(data: object) -> bytes:
    if not isinstance(data, bytes | bytearray | memoryview):
        _fail("cannot-encode", f"bytes that aren't bytes: {type(data).__name__}")
    return bytes(cast("bytes", data))


@final
@dataclass(frozen=True, slots=True, init=False)
class Array:
    """Values in order, from any iterable of values."""

    items: tuple[Value, ...]
    _depth: int = field(init=False, repr=False, compare=False, hash=False)
    _size: int = field(init=False, repr=False, compare=False, hash=False)

    def __init__(self, items: Iterable[Value] = ()) -> None:
        values = _values(items, "items")
        _set_items(self, values)
        _checked(self, *_items_shape(values), "an array")

    def __init_subclass__(cls) -> None:
        _sealed(cls)

    def __eq__(self, other: object) -> bool:
        return _equal(self, other) if type(other) is Array else NotImplemented

    def __hash__(self) -> int:
        return _hash(self)

    def __repr__(self) -> str:
        return _repr(self)


@final
@dataclass(frozen=True, slots=True, init=False, repr=False)
class Record:
    """Fields in source order, from a mapping or (key, value) pairs. Keys are data: they never become
    attributes (spec §9.4).

    `fields` is a read-only view of the record's own copy, so a record never changes. A key that
    occurs twice among the pairs is `duplicate-key`; a key with a lone surrogate `cannot-encode`.
    """

    fields: Mapping[str, Value]
    _depth: int = field(init=False, repr=False, compare=False, hash=False)
    _size: int = field(init=False, repr=False, compare=False, hash=False)

    @overload
    def __init__(self, fields: Mapping[str, Value] = ..., /) -> None: ...
    @overload
    def __init__(self, fields: Iterable[tuple[str, Value]], /) -> None: ...
    def __init__(self, fields: Mapping[str, Value] | Iterable[tuple[str, Value]] = (), /) -> None:
        own = _fields(fields)
        _set_fields(self, MappingProxyType(own))
        _checked(self, *_items_shape(own.values()), "a record")

    def __init_subclass__(cls) -> None:
        _sealed(cls)

    def __eq__(self, other: object) -> bool:
        return _equal(self, other) if type(other) is Record else NotImplemented

    def __repr__(self) -> str:
        return _repr(self)

    def __reduce__(self) -> tuple[type[Record], tuple[dict[str, Value]]]:
        return Record, (dict(self.fields),)


def _fields(fields: object) -> dict[str, Value]:
    pairs: Iterable[tuple[object, object]]
    if type(fields) is dict or isinstance(fields, Mapping):
        pairs = cast("Mapping[object, object]", fields).items()
    elif isinstance(fields, Iterable):
        pairs = map(_pair, cast("Iterable[object]", fields))
    else:
        _fail("cannot-encode", f"fields that aren't a mapping or pairs: {type(fields).__name__}")
    out: dict[str, Value] = {}
    for k, v in pairs:
        key = _too_long(k if type(k) is str and k.isascii() else _str(k, "a key"), "key-too-long", "a key")
        if type(v) not in _VALUE_TYPES:
            _fail("cannot-encode", f"a field with something that isn't a haus value: {type(v).__name__}")
        if key in out:
            _fail("duplicate-key", f'the key "{quote_for_message(key)}" twice')
        out[key] = cast("Value", v)
    return out


def _pair(pair: object) -> tuple[object, object]:
    fields = cast("Sequence[object]", pair)
    if isinstance(pair, tuple | list) and len(fields) == 2:
        return fields[0], fields[1]
    _fail("cannot-encode", f"a field that isn't a (key, value) pair: {type(fields).__name__}")


@final
@dataclass(frozen=True, slots=True, init=False)
class Variant:
    """A tag with zero or more arguments, from any iterable of values. `Tag { … }` has one `Record` argument.

    A tag that isn't `[A-Z][A-Za-z0-9_]*` is `invalid-tag`, one with a lone surrogate included: the tag
    is checked before it is encoded (spec §11).
    """

    tag: str
    args: tuple[Value, ...]
    _depth: int = field(init=False, repr=False, compare=False, hash=False)
    _size: int = field(init=False, repr=False, compare=False, hash=False)

    def __init__(self, tag: str, args: Iterable[Value] = ()) -> None:
        if type(tag) is not str or TAG.fullmatch(tag) is None:
            if isinstance(cast("object", tag), str) and TAG.fullmatch(tag) is None:
                _fail("invalid-tag", f'the tag "{quote_for_message(tag)}" isn\'t [A-Z][A-Za-z0-9_]*')
            tag = _str(tag, "a tag")
        _set_tag(self, _too_long(tag, "tag-too-long", "a tag"))
        values = _values(args, "arguments")
        _set_args(self, values)
        _checked(self, *_payload_shape(values), "a variant")

    def __init_subclass__(cls) -> None:
        _sealed(cls)

    def __eq__(self, other: object) -> bool:
        return _equal(self, other) if type(other) is Variant else NotImplemented

    def __hash__(self) -> int:
        return _hash(self)

    def __repr__(self) -> str:
        return _repr(self)


Value: TypeAlias = Number | String | Bytes | Array | Record | Variant

_VALUE_TYPES: Final = frozenset({Number, String, Bytes, Array, Record, Variant})
_CONTAINER_TYPES: Final = frozenset({Array, Record, Variant})


# ── depth and size (spec §7) ──


def depth_of(v: Value) -> int:
    """The depth of a value, counted as for values built in code (spec §7): 0 for a scalar and a tag alone,
    one more than the deepest part for a container, 1 for an empty one; a record payload is one level."""
    return cast("Array", v)._depth if type(v) in _CONTAINER_TYPES else 0  # pyright: ignore[reportPrivateUsage]


def size_of(v: Value) -> int:
    """The size of a value (spec §7): the values it is written as, each part as often as it is written."""
    return cast("Array", v)._size if type(v) in _CONTAINER_TYPES else 1  # pyright: ignore[reportPrivateUsage]


def _items_shape(values: Iterable[Value]) -> tuple[int, int]:
    """The depth and size of an array or record of these values, or of a payload of these arguments."""
    deepest, size = 0, 1
    for v in values:
        if type(v) in _CONTAINER_TYPES:
            c = cast("Array", v)
            size += c._size  # pyright: ignore[reportPrivateUsage]
            deepest = max(deepest, c._depth)  # pyright: ignore[reportPrivateUsage]
        else:
            size += 1
    return deepest + 1, size


def _payload_shape(args: tuple[Value, ...]) -> tuple[int, int]:
    """A variant's depth and size: a tag alone is no level, `Tag { … }` the record's one."""
    if not args:
        return 0, 1
    if len(args) == 1 and isinstance(record := args[0], Record):
        return record._depth, 1 + record._size  # pyright: ignore[reportPrivateUsage]
    return _items_shape(args)


def _checked(v: Array | Record | Variant, depth: int, size: int, what: str) -> None:
    """Records a container's depth and size, built in code: within the default limits (spec §7)."""
    if depth > DEFAULT_MAX_DEPTH:
        _fail("nesting-too-deep", f"{what} nested deeper than the limit of {DEFAULT_MAX_DEPTH} levels")
    if size > DEFAULT_MAX_NODES:
        _fail(
            "too-many-nodes",
            f"{what} written as more than {DEFAULT_MAX_NODES} values, the node limit: its parts share one another",
        )
    _shaped(v, depth, size)


def _shaped(v: Array | Record | Variant, depth: int, size: int) -> None:
    _set_depth[type(v)](v, depth)
    _set_size[type(v)](v, size)


# ── `==` and `hash` without recursion (spec §7: values built in code may be of any depth) ──

_ABSENT: Final = object()


def _equal(a: Value, b: Value) -> bool:
    """`a == b` by spec §2 (fields in any order), with a stack of pairs instead of recursion."""
    pairs: list[tuple[object, object]] = [(a, b)]
    while pairs:
        x, y = pairs.pop()
        if x is y:
            continue
        kind = type(x)
        if kind is not type(y):
            return False
        if kind is Array:
            xs, ys = cast(Array, x).items, cast(Array, y).items
            if len(xs) != len(ys):
                return False
            pairs.extend(zip(xs, ys, strict=True))
        elif kind is Variant:
            vx, vy = cast(Variant, x), cast(Variant, y)
            if vx.tag != vy.tag or len(vx.args) != len(vy.args):
                return False
            pairs.extend(zip(vx.args, vy.args, strict=True))
        elif kind is Record:
            fx, fy = cast(Record, x).fields, cast(Record, y).fields
            if len(fx) != len(fy):
                return False
            for key, value in fx.items():
                if (other := fy.get(key, _ABSENT)) is _ABSENT:
                    return False
                pairs.append((value, other))
        elif x != y:  # Number, String, Bytes: their one field
            return False
    return True


def _hash(v: Array | Variant) -> int:
    """`hash(v)`, from its values in pre-order, with a stack instead of recursion. A record is unhashable."""
    parts: list[object] = []
    todo: list[Value] = [v]
    while todo:
        x = todo.pop()
        match x:
            case Array(items):
                parts += (Array, len(items))
                todo.extend(reversed(items))
            case Variant(tag, args):
                parts += (Variant, tag, len(args))
                todo.extend(reversed(args))
            case Record():
                raise TypeError("unhashable type: 'Record'")
            case _:
                parts.append(x)  # Number, String, Bytes: hashable themselves
    return hash(tuple(parts))


def _repr(v: Array | Record | Variant) -> str:
    """`repr(v)` as a dataclass writes it (`Array(items=(Number(text='1'),))`), with a stack instead of recursion.

    The stack holds values to write and text (a `str`) to write as it is."""
    out: list[str] = []
    todo: list[Value | str] = [v]

    def tuple_of(values: Sequence[Value | str], end: str) -> None:
        """`(a, b)`, `(a,)` or `()`, then `end`, pushed to be written in order."""
        todo.append(("," if len(values) == 1 else "") + ")" + end)
        for i in reversed(range(len(values))):
            todo.append(values[i])
            if i:
                todo.append(", ")

    while todo:
        x = todo.pop()
        match x:
            case str():
                out.append(x)
            case Array(items):
                out.append("Array(items=(")
                tuple_of(items, ")")
            case Variant(tag, args):
                out.append(f"Variant(tag={tag!r}, args=(")
                tuple_of(args, ")")
            case Record(fields):
                out.append("Record(fields={")
                todo.append("})")
                pairs = list(fields.items())
                for i in reversed(range(len(pairs))):
                    key, value = pairs[i]
                    todo += (value, f"{', ' if i else ''}{key!r}: ")
            case _:
                out.append(repr(x))  # Number, String, Bytes: one field
    return "".join(out)


def _setter(cls: type, name: str) -> Callable[[object, object], None]:
    """Sets a field of a value as it is built (the fields are frozen afterwards)."""
    return cast("Callable[[object, object], None]", cls.__dict__[name].__set__)


_set_text: Final = _setter(Number, "text")
_set_value: Final = _setter(String, "value")
_set_data: Final = _setter(Bytes, "data")
_set_items: Final = _setter(Array, "items")
_set_fields: Final = _setter(Record, "fields")
_set_tag: Final = _setter(Variant, "tag")
_set_args: Final = _setter(Variant, "args")
_set_depth: Final = {c: _setter(c, "_depth") for c in (Array, Record, Variant)}
_set_size: Final = {c: _setter(c, "_size") for c in (Array, Record, Variant)}
_new: Final = object.__new__


# ── unchecked: for the parser, the readers and the encoders, whose values are checked already ──
# They record each container's depth and size, and check no limit: the node limit doesn't apply to
# parsed values (spec §7), and the encoders check it with their own limits.


def number_unchecked(text: str) -> Number:
    """A number from a normalized literal."""
    v = _new(Number)
    _set_text(v, text)
    return v


def string_unchecked(value: str) -> String:
    """A string from Unicode text (no lone surrogates)."""
    v = _new(String)
    _set_value(v, value)
    return v


def bytes_unchecked(data: bytes) -> Bytes:
    v = _new(Bytes)
    _set_data(v, data)
    return v


def array_unchecked(items: tuple[Value, ...]) -> Array:
    v = _new(Array)
    _set_items(v, items)
    _shaped(v, *_items_shape(items))
    return v


def record_unchecked(fields: dict[str, Value]) -> Record:
    """A record from fields with Unicode keys, which it keeps: the caller never changes them again."""
    v = _new(Record)
    _set_fields(v, MappingProxyType(fields))
    _shaped(v, *_items_shape(fields.values()))
    return v


def variant_unchecked(tag: str, args: tuple[Value, ...] = ()) -> Variant:
    """A variant from a tag (`[A-Z][A-Za-z0-9_]*`)."""
    v = _new(Variant)
    _set_tag(v, tag)
    _set_args(v, args)
    _shaped(v, *_payload_shape(args))
    return v
