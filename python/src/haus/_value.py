"""The haus data model, exactly as written in the source (spec §1).

No schema has been applied: numbers keep their exact literal text, and
variants are generic. Equality follows spec §2: field order doesn't matter,
`1.0` and `1` are different numbers, and `Tag { … }` equals `Tag({ … })`.

The constructors build only haus values within the limits of spec §7 (§11,
"Values built in code"), the default ones or those given (`limits=`): they
raise `HausEncodeError` (at the path `$`) for anything else, so what they
build can always be written, compared and hashed, and those never raise.

    >>> Number("1E+05"), Number("0xFF")
    (Number(text='1e5'), Number(text='255'))
    >>> Number("01")
    Traceback (most recent call last):
    ...
    haus._errors.HausEncodeError: not a number literal: "01" at $

Each container built in code records its depth and its length as it is
written (spec §7.2) when it is built, so building one costs one step per
part, and a value whose parts share each other (a DAG) is refused as soon as
it would be written longer than the text limit (`text-too-long`). A parsed
one records only what they are at most: they are worked out when it becomes
a part of a value built in code.

Values are immutable (frozen, with tuples and a read-only mapping inside),
and can't be subclassed. One built or changed past the constructors
(`object.__new__`, `object.__setattr__`) isn't a haus value, a programming
error: the writers, the canonical form, hashing, equality and order then
stop with `value-changed` rather than hang (spec §11), and what else they do
with it is undefined.
"""

from __future__ import annotations

import re
from collections.abc import Callable, Collection, Iterable, Mapping, Sequence
from dataclasses import dataclass, field
from decimal import Decimal
from types import MappingProxyType
from typing import Final, Never, TypeAlias, cast, final, overload

from ._error_codes import ErrorCode
from ._errors import HausEncodeError, PathKey
from ._limits import DEFAULT_LIMITS, Limits
from ._scan import TAG, key_length, quote_for_message, quoted_length

_SURROGATE: Final = re.compile(r"[\ud800-\udfff]")


def _fail(code: ErrorCode, reason: str) -> Never:
    raise HausEncodeError(reason, (), code)


def _check_length(length: int, limits: Limits, what: str) -> None:
    """Whether a value of this length, with the comma and the line break after it, is within the text limit (§7.2)."""
    if length + 2 > limits.max_text_length:
        _fail("text-too-long", f"{what} longer than {limits.max_text_length} characters when it is written, the limit")


def changed(path: tuple[PathKey, ...], operand: str = "") -> HausEncodeError:
    """`value-changed` (spec §11): the value contains itself, or isn't as long as when it was built."""
    return HausEncodeError(
        f"{operand}the value was changed after it was built: it contains itself, or has another length than then",
        path,
        "value-changed",
    )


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

    def __init__(self, text: str, *, limits: Limits = DEFAULT_LIMITS) -> None:
        if type(text) is str and len(text) <= 100 and _SHORT_NUMBER.fullmatch(text) and limits is DEFAULT_LIMITS:
            _set_text(self, text)
            return
        normalized = _normalized(text, limits)
        _check_length(len(normalized), limits, "a number")
        _set_text(self, normalized)

    def __init_subclass__(cls) -> None:
        _sealed(cls)

    def is_integer_literal(self) -> bool:
        """Whether the literal is written as an integer (no fraction, no exponent)."""
        return "." not in self.text and "e" not in self.text

    def to_int(self) -> int:
        """The value as an `int`. Raises `ValueError` unless it is written as an integer."""
        if not self.is_integer_literal():
            raise ValueError(f"not an integer literal: {quote_for_message(self.text)}")
        from ._number import to_int  # it imports the values

        return to_int(self.text)

    def to_decimal(self) -> Decimal:
        """The exact value. `Decimal` keeps the scale: `19.90` stays `19.90`."""
        return Decimal(self.text)


_SHORT_NUMBER: Final = re.compile(r"-?(?:0|[1-9][0-9]*+)(?:\.[0-9]++)?")
"""A normalized literal without an exponent: a short one is within the default limits."""


def _normalized(text: object, limits: Limits) -> str:
    """The normalized text of a literal in any spelling (`1_000` → `1000`), within the number limits."""
    from ._number import built_number  # the parser's, which imports the values

    literal = _str(text, "a number")
    match built_number(literal, limits):
        case None:
            _fail("invalid-number", f'not a number literal: "{quote_for_message(literal)}"')
        case str() as normalized:
            return normalized
        case code, reason:
            _fail(code, f"{reason}, the limit")


@final
@dataclass(frozen=True, slots=True, init=False)
class String:
    """A string: Unicode text. One with a lone surrogate, which has no UTF-8 form, is `cannot-encode`;
    one longer than the text limit when it is written `text-too-long`."""

    value: str

    def __init__(self, value: str, *, limits: Limits = DEFAULT_LIMITS) -> None:
        s = value if type(value) is str and value.isascii() else _str(value, "a string")
        if _MOST_WRITTEN * len(s) + 4 > limits.max_text_length:
            _check_length(quoted_length(s), limits, "a string")
        _set_value(self, s)

    def __init_subclass__(cls) -> None:
        _sealed(cls)


@final
@dataclass(frozen=True, slots=True, init=False)
class Bytes:
    """A byte string, written `x"0b34ff"`. A `bytearray` or `memoryview` is copied to `bytes`.
    One longer than the text limit when it is written is `text-too-long`."""

    data: bytes

    def __init__(self, data: bytes | bytearray | memoryview, *, limits: Limits = DEFAULT_LIMITS) -> None:
        b = data if type(data) is bytes else _bytes(data)
        _check_length(2 * len(b) + 3, limits, "a byte string")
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
    _shape: Shape = field(init=False, repr=False, compare=False, hash=False)

    def __init__(self, items: Iterable[Value] = (), *, limits: Limits = DEFAULT_LIMITS) -> None:
        values = _values(items, "items")
        _set_items(self, values)
        _set_shape[Array](self, _within(_items_shape(values), limits, "an array"))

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
    _shape: Shape = field(init=False, repr=False, compare=False, hash=False)

    @overload
    def __init__(self, fields: Mapping[str, Value] = ..., /, *, limits: Limits = ...) -> None: ...
    @overload
    def __init__(self, fields: Iterable[tuple[str, Value]], /, *, limits: Limits = ...) -> None: ...
    def __init__(
        self, fields: Mapping[str, Value] | Iterable[tuple[str, Value]] = (), /, *, limits: Limits = DEFAULT_LIMITS
    ) -> None:
        own = _fields(fields)
        _set_fields(self, MappingProxyType(own))
        _set_shape[Record](self, _within(_fields_shape(own), limits, "a record"))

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
        key = k if type(k) is str and k.isascii() else _str(k, "a key")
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
    _shape: Shape = field(init=False, repr=False, compare=False, hash=False)

    def __init__(self, tag: str, args: Iterable[Value] = (), *, limits: Limits = DEFAULT_LIMITS) -> None:
        if type(tag) is not str or TAG.fullmatch(tag) is None:
            if isinstance(cast("object", tag), str) and TAG.fullmatch(tag) is None:
                _fail("invalid-tag", f'the tag "{quote_for_message(tag)}" isn\'t [A-Z][A-Za-z0-9_]*')
            tag = _str(tag, "a tag")
        _set_tag(self, tag)
        values = _values(args, "arguments")
        _set_args(self, values)
        _set_shape[Variant](self, _within(_variant_shape(tag, values), limits, "a variant"))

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


# ── depth and length (spec §7) ──

Shape: TypeAlias = tuple[int, int]
"""What a container records: its depth and its length.

The depth is counted as for values built in code (spec §7.3): 0 for a tag alone, one more than the deepest part for
a container, 1 for an empty one; a record payload is one level. The length is the number of characters of the
canonical form (§7.2), each part as often as it is written.

Where nobody has worked them out, for a value just parsed, the depth is `~d` (a negative number), and `d` and the
length are only the most they can be."""

_MOST_WRITTEN: Final = 8
"""The most characters that one character of a text can take when its value is written: `\\u{2028}`."""


def parsed_shape(max_depth: int, text_length: int) -> Shape:
    """The shape of every container in a text of `text_length` characters, read with `max_depth`: a bound."""
    return ~max_depth, _MOST_WRITTEN * (text_length + 1)


def recorded(v: Value) -> Shape:
    """The depth and length a value recorded when it was built, or bounds of them (see `Shape`)."""
    return cast("Array", v)._shape if type(v) in _CONTAINER_TYPES else (0, _scalar_length(v))  # pyright: ignore[reportPrivateUsage]


def depth_at_most(v: Value) -> int:
    """The depth of a value, or a bound of it: without work."""
    if type(v) not in _CONTAINER_TYPES:
        return 0
    depth = recorded(v)[0]
    return ~depth if depth < 0 else depth


def measured(v: Value) -> Shape:
    """The depth and length of a value, worked out and recorded if they aren't yet, once for each container in it."""
    return _measure(v) if _unmeasured(v) else recorded(v)


def _unmeasured(v: Value) -> bool:
    return type(v) in _CONTAINER_TYPES and recorded(v)[0] < 0


def _measure(root: Value) -> Shape:
    todo: list[Value] = [root]
    entered: set[int] = set()
    """The containers whose parts are being worked out: those around the next one."""
    while todo:
        v = todo[-1]
        if id(v) in entered:
            entered.discard(id(v))
            _set_shape[type(v)](v, _shape_of(v))
            todo.pop()
        elif not _unmeasured(v):  # in several places, and worked out in one before
            todo.pop()
        else:
            entered.add(id(v))
            inside = list(filter(_unmeasured, _parts(v)))
            if not entered.isdisjoint(map(id, inside)):
                raise changed(())
            todo += inside
    return recorded(root)


def _parts(v: Value) -> Iterable[Value]:
    if type(v) is Array:
        return v.items
    if type(v) is Record:
        return v.fields.values()
    return v.args if type(v) is Variant else ()


def _shape_of(v: Value) -> Shape:
    if type(v) is Array:
        return _items_shape(v.items)
    if type(v) is Record:
        return _fields_shape(v.fields)
    assert type(v) is Variant
    return _variant_shape(v.tag, v.args)


def _scalar_length(v: Value) -> int:
    """The characters a number, string or byte string is written as."""
    if type(v) is String:
        return quoted_length(v.value)
    if type(v) is Number:
        return len(v.text)
    assert type(v) is Bytes
    return 2 * len(v.data) + 3


def _items_shape(values: Collection[Value]) -> Shape:
    """The depth and length of an array of these values, or of a payload of these arguments."""
    deepest, length = 0, len(values) + 1 if values else 2  # the brackets, and the commas between them
    for v in values:
        if type(v) in _CONTAINER_TYPES:
            depth, n = measured(v)
            length += n
            if depth > deepest:
                deepest = depth
        else:
            length += _scalar_length(v)
    return deepest + 1, length


def _fields_shape(fields: Mapping[str, Value]) -> Shape:
    """The depth and length of a record with these fields."""
    depth, length = _items_shape(fields.values())
    return depth, length + len(fields) + sum(map(key_length, fields))


def _variant_shape(tag: str, args: tuple[Value, ...]) -> Shape:
    """A variant's depth and length: a tag alone is no level, `Tag { … }` the record's one."""
    if not args:
        return 0, len(tag)
    depth, length = measured(args[0]) if len(args) == 1 and type(args[0]) is Record else _items_shape(args)
    return depth, len(tag) + length


def check_unchanged(root: Value, path: tuple[PathKey, ...]) -> None:
    """`value-changed` at `path` for a value that isn't as long as when it was built: for writers that don't count what
    they write, and could follow a value that contains itself without end (spec §11)."""
    depth, most = recorded(root)
    count = 0
    todo: list[Value] = [root]
    while todo:
        v = todo.pop()
        if type(v) is Array:
            count += len(v.items) + 1 if v.items else 2
            todo += v.items
        elif type(v) is Record:
            fields = v.fields
            count += 2 * len(fields) + 1 + sum(map(key_length, fields)) if fields else 2
            todo += fields.values()
        elif type(v) is Variant:
            args = v.args
            count += len(v.tag) + (0 if not args or (len(args) == 1 and type(args[0]) is Record) else len(args) + 1)
            todo += args
        else:
            count += _scalar_length(v)
        if count > most:
            raise changed(path)
    if depth >= 0 and count != most:
        raise changed(path)


def _within(shape: Shape, limits: Limits, what: str) -> Shape:
    """`shape`, of a container built in code, if it is within the limits (spec §7)."""
    if shape[0] > limits.max_depth:
        _fail("nesting-too-deep", f"{what} nested deeper than the limit of {limits.max_depth} levels")
    _check_length(shape[1], limits, what)
    return shape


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
_set_shape: Final[dict[type, Callable[[object, object], None]]] = {
    c: _setter(c, "_shape") for c in (Array, Record, Variant)
}
_set_array_shape: Final = _set_shape[Array]
_set_record_shape: Final = _set_shape[Record]
_set_variant_shape: Final = _set_shape[Variant]
_new: Final = object.__new__


# ── unchecked: for the parser, the readers and the encoders, whose values are checked already ──
# They check no limit. A caller that knows a container's shape, or a bound of it, gives it.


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


def array_unchecked(items: tuple[Value, ...], shape: Shape | None = None) -> Array:
    v = _new(Array)
    _set_items(v, items)
    _set_array_shape(v, shape or _items_shape(items))
    return v


def record_unchecked(fields: dict[str, Value], shape: Shape | None = None) -> Record:
    """A record from fields with Unicode keys, which it keeps: the caller never changes them again."""
    v = _new(Record)
    _set_fields(v, MappingProxyType(fields))
    _set_record_shape(v, shape or _fields_shape(fields))
    return v


def tag_unchecked(tag: str) -> Variant:
    """A variant without a payload, from a tag (`[A-Z][A-Za-z0-9_]*`)."""
    return variant_unchecked(tag, (), (0, len(tag)))


def variant_unchecked(tag: str, args: tuple[Value, ...], shape: Shape | None = None) -> Variant:
    """A variant from a tag (`[A-Z][A-Za-z0-9_]*`)."""
    v = _new(Variant)
    _set_tag(v, tag)
    _set_args(v, args)
    _set_variant_shape(v, shape or _variant_shape(tag, args))
    return v
