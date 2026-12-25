"""Decoding and encoding with a schema (spec §15): the resolved types of a
schema file (`_schema_file`) built into a tree of nodes, each with `decode`
(haus `Value` → Python) and `encode` (Python → `Value`), and the same with the
type's schema-based JSON (spec §16.3): `read_json` and `write_json`.

Linear whatever the schema (spec §9.8): a variant's case is one dict lookup
on its tag, the nesting depth is limited (256 by default), and every call has
a work budget, 16 steps per value of the input when decoding. A secret's
errors never show its value. The host types are described in `haus.schema`.

A value may be nested deeper than Python's call stack has room for: from `_SHALLOW` levels on, every
`_SEGMENT` levels, a container leaves its work to `run` (_steps.py), so what a node returns is the
result or a `Later` of it. The entry points at the end run it.

With the native core (_accel.py), `decode` and `native_parse` (`SchemaType.parse`) run in Rust
(python/native/src/schema.rs), from a plan of a type's nodes made once (`_plan_nodes`): the same
steps, the same limits, the rules checked by the rule engine here, the same host values. It returns
nothing for any value these nodes reject (and for a type with a codec), and these nodes then decode
it and raise their error.
"""

from __future__ import annotations

import math
import re
import struct
import sys
from collections.abc import Callable, Iterable, Iterator, Mapping, Sequence
from dataclasses import dataclass
from decimal import Decimal
from functools import cache, partial
from typing import Any, Final, Generic, Never, TypeAlias, TypeVar, cast
from uuid import UUID

from . import _accel
from ._error_codes import ErrorCode
from ._errors import NO_ROOM, HausDecodeError, HausEncodeError, HausError, HausJsonError, PathKey
from ._float import FloatKind, float_text, to_float32, to_float64
from ._host import Nothing, Secret, Some, Tagged, Unknown
from ._json import (
    Json,
    JsonNumber,
    describe,
    describe_kind,
    from_base64,
    from_self_describing,
    imported,
    json_number,
    self_describing,
    self_describing_arguments,
    to_base64,
)
from ._number import INTEGER, UNLIMITED, int_text, normalize_number, number_limit_issue, to_int
from ._parser import Limits, native_limits
from ._rulelang import CompiledRule
from ._scan import TAG, quote_for_message
from ._schema_file import (
    ArrayType,
    BuiltinType,
    MapType,
    MaybeType,
    NoPayload,
    ParamType,
    PositionalPayload,
    RecordPayload,
    RecordType,
    RefType,
    SecretType,
    StdType,
    Type,
    VariantType,
    parse_schema_file,
)
from ._schema_file import Instance as _Instance
from ._std import STD_TIME, STD_TIME_TYPES, std_schema
from ._steps import Later, Step, call_later, run, then
from ._value import (
    Array,
    Bytes,
    Number,
    Record,
    String,
    Value,
    Variant,
    array_unchecked,
    bytes_unchecked,
    number_unchecked,
    record_unchecked,
    string_unchecked,
    variant_unchecked,
)

_SURROGATE = re.compile(r"[\ud800-\udfff]")

T = TypeVar("T")
V = TypeVar("V")
H = TypeVar("H")

STEPS_PER_VALUE: Final = 16
DEFAULT_ENCODE_STEPS: Final = 16 * 1024 * 1024


@dataclass(frozen=True, slots=True)
class Codec(Generic[H]):
    """A host type chosen by the application for a named type without parameters, by its id (spec §13.4):
    `Codec("std/time#Instant", decode, encode)`.

    A codec chooses a host type and carries no rules (packages.md §7). `decode` runs after the type's schema
    is checked, its rule included, on its default host value, and may reject more values, never fewer: an
    exception it raises (`ValueError`, `TypeError`) is a `HausDecodeError` with the code `codec-rejected`, the
    codec's type id as `type` and the exception as `__cause__`. `encode` gives back a default host value.

    What an outer codec receives for a part that has a codec of its own is that part's host value, as the
    part's codec made it (spec §13.4 leaves this to the binding); a rule never does: it sees the value the
    schema decoded, without codecs (rules.md §9.1).
    """

    type: str
    """The id of the type: `@haus-fmt/money@1#Money`, `prelude#Decimal`, `std/time#Instant`, `app#Order`."""
    decode: Callable[[Any], H]
    encode: Callable[[H], object]


# ── where a node is applied ──────────────────────────────────


class _Context:
    __slots__ = ("ancestors", "checked", "decoding", "json", "limits", "max_steps", "nodes", "reveal_secrets", "steps")

    def __init__(
        self, *, decoding: bool, limits: Limits, max_steps: int, json: bool = False, reveal_secrets: bool = False
    ) -> None:
        self.decoding = decoding
        self.json = json
        self.reveal_secrets = reveal_secrets
        """Encoding: write each secret in full (spec §15, "Encoding a secret"); without it, a secret is refused."""
        """Reading or writing JSON (spec §16): what has no JSON form is `no-json-form`."""
        self.limits = limits
        self.max_steps = max_steps
        self.steps = 0
        self.nodes = 0
        """Encoding: the values of `Value`s written again so far (an `Any`), for the node limit (spec §7)."""
        self.ancestors: set[int] = set()
        """Encoding: the ids of the containers on the current path, to detect values that contain themselves."""
        self.checked: dict[tuple[int, int, int], tuple[object, object]] | None = None
        """The values a rule was handed and accepted (`_Checked`), by the id of the node that decoded them for
        it, the id of the input and its depth: (the input, kept so that its id stays its own, and the value
        decoded). Made only when a rule needs its value decoded apart from the value returned (a codec is set,
        or encoding), so that a ruled type inside another is decoded for its rule once, not once more for every
        ruled type around it (core §7, "Work"). None otherwise."""


_NO_KEY: Final = object()
_NOTHING: Final = object()
"""`Nothing()` where a `Some`'s value is expected."""
_MISS: Final = object()
"""What `_Node.quick` gives for a value it doesn't decode: `decode` then decodes it, or says what is wrong."""
_UNPLANNED: Final = object()
"""A node's `native_plan` before it is made."""
MISS: Final = _MISS
"""What `native_parse` gives where the pure code parses and decodes."""


_SHALLOW: Final = 32
"""The levels decoded or encoded as plain calls, most of them two or three frames each: as deep as most data goes."""
_SEGMENT: Final = 16
"""Below them, the levels until `run` takes over again."""


class _At:
    """The place a node is applied: the path (linked to its parent, built only for errors) and the depth."""

    __slots__ = ("ctx", "depth", "key", "parent")

    def __init__(self, ctx: _Context, parent: _At | None, key: PathKey | None, depth: int) -> None:
        self.ctx = ctx
        self.parent = parent
        self.key = key
        self.depth = depth

    def splits(self) -> bool:
        """Whether a container here leaves its work to `run`: `return at.later(self.decode, v)`."""
        return self.depth % _SEGMENT == 0

    def later(self, f: Callable[[Any, _At], object], x: object) -> Later:
        """`f(x, at)`, called by `run`: at the bottom of Python's stack, not on the frames of the levels above."""
        return call_later(f, x, _Resumed(self.ctx, self.parent, self.key, self.depth))

    def child(self, key: PathKey) -> _At:
        if self.depth >= self.ctx.limits.max_depth:
            self.fail(f"nesting deeper than {self.ctx.limits.max_depth} levels", key, code="nesting-too-deep")
        return _At(self.ctx, self, key, self.depth + 1)

    def deeper(self) -> _At:
        """One level deeper at the same place: `Some(x)` written as `x` in schema-based JSON."""
        if self.depth >= self.ctx.limits.max_depth:
            self.fail(f"nesting deeper than {self.ctx.limits.max_depth} levels", code="nesting-too-deep")
        return _At(self.ctx, self, None, self.depth + 1)

    def member(self, key: str) -> _At:
        """A JSON member at the same level: the `"values"` array of a payload."""
        return _At(self.ctx, self, key, self.depth)

    def container(self) -> None:
        """Encoding a record, array or payload here: it is one more level of nesting when written."""
        if self.depth >= self.ctx.limits.max_depth:
            self.fail(f"nesting deeper than {self.ctx.limits.max_depth} levels", code="nesting-too-deep")

    def step(self) -> None:
        ctx = self.ctx
        ctx.steps += 1
        if ctx.steps > ctx.max_steps:
            mode = "decode" if ctx.decoding else "encode"
            self.fail(
                f"{mode} budget of {ctx.max_steps} steps exceeded (a schema doing more work than the input)",
                code="step-budget",
            )

    def written(self) -> None:
        """Encoding: one more value of a `Value` written again, at most `max_nodes` for the top-level value
        (spec §7), each place a shared part is in counted. Above it, `too-many-nodes` at the top-level value."""
        ctx = self.ctx
        ctx.nodes += 1
        if ctx.nodes > ctx.limits.max_nodes:
            top = self
            while top.parent is not None:
                top = top.parent
            raise HausEncodeError(
                f"more than {ctx.limits.max_nodes} values to write (parts that share each other are written each time)",
                () if top.key is None else (top.key,),
                "too-many-nodes",
            )

    def path(self) -> tuple[PathKey, ...]:
        out: list[PathKey] = []
        at: _At | None = self
        while at is not None:
            if at.key is not None:
                out.append(at.key)
            at = at.parent
        return tuple(reversed(out))

    def fail(
        self,
        reason: str,
        child: object = _NO_KEY,
        *,
        code: ErrorCode | None = None,
        hint: str | None = None,
        expected: str | None = None,
        found: str | None = None,
        type_id: str | None = None,
        cause: BaseException | None = None,
    ) -> Never:
        """Fail here (or at `child`) with `code`; by default `type-mismatch`, or `cannot-encode` when encoding.

        `type_id` is the error's `type` (`codec-rejected`, `rule-rejected`); `cause` becomes its `__cause__`."""
        path = self.path() if child is _NO_KEY else (*self.path(), _path_key(child))
        error = HausDecodeError if self.ctx.decoding else HausEncodeError
        if code is None:
            code = "type-mismatch" if self.ctx.decoding else "cannot-encode"
        e = error(reason, path, code, hint=hint, expected=expected, found=found)
        e.type = type_id
        if cause is None:
            raise e
        raise e from cause

    def enter(self, obj: object) -> None:
        """Encoding: `obj` is being written here; meeting it again further down is a cycle."""
        if id(obj) in self.ctx.ancestors:
            self.fail("cyclic value: an object contains itself", code="cyclic-value")
        self.ctx.ancestors.add(id(obj))

    def leave(self, obj: object) -> None:
        self.ctx.ancestors.discard(id(obj))


class _Resumed(_At):
    """The same place, for the container whose work `run` has taken over."""

    __slots__ = ()

    def splits(self) -> bool:
        return False


def _path_key(k: object) -> PathKey:
    return k if isinstance(k, str | int) and not isinstance(k, bool) else _describe_py(k)


# ── descriptions for errors (bounded, spec §9.8) ─────────────


def _short(text: str, n: int = 30) -> str:
    """Text as a message shows it (spec §9.2): control and bidi characters escaped, then cut to `n`
    characters and `…` (never inside an escape)."""
    return quote_for_message(text, n + 1)


def _describe(v: Value) -> str:
    match v:
        case Number(text):
            return f"number {_short(text)}"
        case String(s):
            return f'string "{_short(s)}"'
        case Bytes(data):
            return f"bytes ({len(data)})"
        case Array():
            return "array"
        case Record():
            return "record"
        case Variant(tag):
            return f"variant {_short(tag)}"


def _describe_kind(v: Value) -> str:
    """What `_describe` says without anything of the value itself."""
    match v:
        case Number():
            return "a number"
        case String():
            return "a string"
        case Bytes():
            return "bytes"
        case Array():
            return "array"
        case Record():
            return "record"
        case Variant():
            return "a variant"


def _describe_py(x: object) -> str:
    """A short description of a Python value. Never calls the value's own methods."""
    match x:
        case None:
            return "None"
        case bool():
            return repr(x)
        case int():
            return int_text(x) if x.bit_length() < 64 else f"an int of {x.bit_length()} bits"
        case float():
            return float.__repr__(x)
        case str():
            return f'"{_short(x)}"'
        case _:
            return f"a {type(x).__name__}"


def _mismatch(expected: str, v: Value, at: _At, code: ErrorCode = "type-mismatch", *, hide: bool = False) -> Never:
    """`hide`: the type is a wrapper around a secret (`_wraps_secret`), so `v` may be the secret itself."""
    found = _describe_kind(v) if hide else _describe(v)
    at.fail(f"expected {expected}, found {found}", code=code, expected=expected, found=found)


def _not_case(
    expected: str, v: Value, at: _At, cases: Mapping[str, _CasePayload], *, hide: Callable[[], bool] = lambda: False
) -> Never:
    """For a closed variant with these cases (`Bool`, `Maybe`): an unknown tag is `unknown-tag`,
    a known one with the wrong payload `wrong-payload`, anything else a mismatch."""
    if not isinstance(v, Variant):
        _mismatch(expected, v, at, hide=hide())
    if v.tag not in cases:
        _mismatch(expected, v, at, "unknown-tag", hide=hide())
    found = _describe(v)
    at.fail(
        f"expected {expected}, found {found}",
        code="wrong-payload",
        hint=_payload_hint(v.tag, cases[v.tag]),
        expected=expected,
        found=found,
    )


def _not_integer(expected: str, v: Value, at: _At) -> Never:
    """For an integer type: a number with a fraction or an exponent is `not-an-integer`, anything else a mismatch."""
    _mismatch(expected, v, at, "not-an-integer" if isinstance(v, Number) else "type-mismatch")


def _invalid(what: str, x: object, at: _At, code: ErrorCode = "cannot-encode", *, hide: bool = False) -> Never:
    """`hide` as in `_mismatch`."""
    found = f"a {type(x).__name__}" if hide else _describe_py(x)
    at.fail(f"expected {what}, got {found}", code=code, expected=what, found=found)


def _json_mismatch(expected: str, j: Json, at: _At, *, hide: bool = False) -> Never:
    """`hide` as in `_mismatch`."""
    found = describe_kind(j) if hide else describe(j)
    at.fail(f"expected {expected}, found {found}", code="type-mismatch", expected=expected, found=found)


def _read_at(at: _At, read: Callable[[], T]) -> T:
    """`read()` at `at`: its JSON errors (paths relative to `at`) as decode errors with the full path."""
    try:
        return read()
    except HausJsonError as e:
        error = e
    raise HausDecodeError(error.reason, (*at.path(), *error.path), error.code)


def _tag_list(tags: Iterable[str]) -> str:
    ts = list(tags)
    shown = " | ".join(map(quote_for_message, ts[:10]))
    return shown if len(ts) <= 10 else f"{shown} | … ({len(ts)} tags)"


# ── values written from Python: within the limits (spec §9.8) ──


def _checked_string(s: object, at: _At, what: str = "a string", kind: str = "string") -> str:
    """A string, key (`kind`) within the string limit (spec §7), and Unicode text."""
    if not isinstance(s, str):
        _invalid(what, s, at)
    limit = at.ctx.limits.max_string_length
    if len(s) > limit:
        at.fail(f"{kind} longer than {limit} characters", code="key-too-long" if kind == "key" else "string-too-long")
    if not s.isascii() and _SURROGATE.search(s):
        at.fail("string with a lone surrogate (not Unicode text)", code="no-json-form" if at.ctx.json else None)
    return s


def _checked_bytes(b: object, at: _At) -> bytes:
    if not isinstance(b, bytes | bytearray):
        _invalid("bytes", b, at)
    if 2 * len(b) > at.ctx.limits.max_string_length:
        at.fail(f"byte string longer than {at.ctx.limits.max_string_length} characters", code="string-too-long")
    return bytes(b)


def _checked_number(text: object, at: _At, what: str, code: ErrorCode = "cannot-encode") -> str:
    if not isinstance(text, str):
        _invalid(what, text, at)
    if (normalized := normalize_number(text, UNLIMITED)) is None:
        _invalid(what, text, at, code)
    if (issue := number_limit_issue(normalized, at.ctx.limits)) is not None:
        at.fail(issue[1], code=issue[0])
    return normalized


def _sequence(x: object, at: _At, what: str, *, node: _Node) -> Sequence[object]:
    """`x` as a list or tuple of anything (each element is checked where it is used), for `node`."""
    if not isinstance(x, (list, tuple)):
        _invalid(what, x, at, hide=_wraps_secret(node))
    return cast("Sequence[object]", x)


def _mapping(x: object, at: _At, what: str, *, node: _Node) -> Mapping[object, object]:
    if type(x) is not dict and not isinstance(x, Mapping):  # the usual type first: `Mapping` is an ABC
        _invalid(what, x, at, hide=_wraps_secret(node))
    return cast("Mapping[object, object]", x)


def _checked_tag(tag: object, at: _At) -> str:
    if not isinstance(tag, str) or not TAG.fullmatch(tag):
        _invalid("a tag name", tag, at, "invalid-tag")
    return _tag_within(tag, at)


def _tag_within(tag: str, at: _At) -> str:
    if len(tag) > at.ctx.limits.max_string_length:
        at.fail(f"tag longer than {at.ctx.limits.max_string_length} characters", code="tag-too-long")
    return tag


_Parts = Iterator[tuple[object, _At]]
"""The values directly inside a container, each with its place, made (its depth and key checked) in turn."""


def checked_value(raw: object, at: _At) -> Value:
    """A `Value` to write again (an `Any`, an unknown value), checked to be within the limits.

    A `Value` is a haus value by construction (spec §11), so only the limits are checked,
    and it comes back as it is: the same object.
    """
    open_: list[_Parts] = [iter(((raw, at),))]
    while open_:
        for x, place in open_[-1]:
            if (parts := _checked_parts(x, place)) is not None:
                open_.append(parts)
                break
        else:
            open_.pop()
    return cast("Value", raw)


def _checked_parts(raw: object, at: _At) -> _Parts | None:
    """Checks one value of `checked_value`'s, but for what is inside it: that is returned, None for a scalar."""
    at.step()
    at.written()
    match raw:
        case Number(text):
            if (issue := number_limit_issue(text, at.ctx.limits)) is not None:
                at.fail(issue[1], code=issue[0])
            return None
        case String(s):
            _checked_string(s, at)
            return None
        case Bytes(data):
            _checked_bytes(data, at)
            return None
        case Array(items):
            at.container()  # an empty array is a level too, as in the parser
            return _item_parts(items, at)
        case Record(fields):
            at.container()
            return _field_parts(fields, at)
        case Variant(tag, (Record(fields),)):
            # `Tag { … }` is one level, as in the parser; the record is one value written.
            _tag_within(tag, at)
            at.written()
            at.container()
            return _field_parts(fields, at)
        case Variant(tag, args):
            _tag_within(tag, at)
            if not args:
                return None
            at.container()
            return _item_parts(args, at)
        case _:
            _invalid("a haus value", raw, at)


def _item_parts(items: tuple[Value, ...], at: _At) -> _Parts:
    return ((x, at.child(i)) for i, x in enumerate(items))


def _field_parts(fields: Mapping[str, Value], at: _At) -> _Parts:
    return ((x, at.child(_checked_string(k, at, "a string key", "key"))) for k, x in fields.items())


# ── nodes ────────────────────────────────────────────────────


class _Node:
    """One type: `decode` a value at a place, `encode` a Python value. Each application is one step.

    `read_json` and `write_json` do the same with the type's schema-based JSON (spec §16.3).
    Each gives its result, or a `Later` of it (deep down, in what is nested).
    """

    __slots__ = ("expected", "native_plan")

    has_quick = False
    """Whether `quick` decodes some values: the loops over a container's children call it first."""

    def __init__(self, expected: str) -> None:
        self.expected = expected
        """What it accepts, for error messages."""
        self.native_plan: object = _UNPLANNED
        """The native core's plan of the type this node is the root of (`_native_plan`), made on first use."""

    def decode(self, v: Value, at: _At) -> object:
        raise NotImplementedError

    def quick(self, v: Value) -> object:
        """A scalar's usual value decoded without its place (one step, which the caller counts), or
        `_MISS`: for anything else, and for every error, `decode` with the place is called."""
        return _MISS

    def encode(self, x: object, at: _At) -> _Encoded:
        raise NotImplementedError

    def read_json(self, j: Json, at: _At) -> object:
        raise NotImplementedError

    def write_json(self, x: object, at: _At) -> _Written:
        raise NotImplementedError


_Encoded: TypeAlias = Value | Later
_Written: TypeAlias = "Json | Later"


def _go_on(part: Later, add: Callable[[Any], object], f: Callable[..., Any], *args: object) -> Later:
    """The rest of a loop whose `part` is left for `run`: once it is there, `add` it, and `f(*args)` goes on."""

    def step() -> Step[Any]:
        add((yield part))
        return f(*args)

    return Later(step())


class _String(_Node):
    __slots__ = ()
    has_quick = True

    def quick(self, v: Value) -> object:
        return v.value if type(v) is String else _MISS

    def decode(self, v: Value, at: _At) -> object:
        at.step()
        if isinstance(v, String):
            return v.value
        _mismatch("String", v, at)

    def encode(self, x: object, at: _At) -> Value:
        return string_unchecked(self.write_json(x, at))

    def read_json(self, j: Json, at: _At) -> object:
        at.step()
        if isinstance(j, str):
            return _checked_string(j, at)
        _json_mismatch("String (a string)", j, at)

    def write_json(self, x: object, at: _At) -> str:
        at.step()
        return _checked_string(x, at)


class _Bytes(_Node):
    __slots__ = ()

    def decode(self, v: Value, at: _At) -> object:
        at.step()
        if isinstance(v, Bytes):
            return v.data
        _mismatch("Bytes", v, at)

    def encode(self, x: object, at: _At) -> Value:
        at.step()
        return bytes_unchecked(_checked_bytes(x, at))

    def read_json(self, j: Json, at: _At) -> object:
        at.step()
        if not isinstance(j, str):
            _json_mismatch("Bytes (a string in base64 with padding)", j, at)
        if (data := from_base64(j)) is None:
            at.fail("expected base64 with padding (RFC 4648 §4)", code="invalid-base64")
        return _checked_bytes(data, at)

    def write_json(self, x: object, at: _At) -> Json:
        at.step()
        return to_base64(_checked_bytes(x, at))


_TRUE, _FALSE = Variant("True"), Variant("False")
_BOOLS: Final[Mapping[str, object]] = {"True": True, "False": False}


class _Bool(_Node):
    __slots__ = ()
    has_quick = True

    def quick(self, v: Value) -> object:
        if type(v) is Variant and not v.args:
            return _BOOLS.get(v.tag, _MISS)
        return _MISS

    def decode(self, v: Value, at: _At) -> object:
        at.step()
        match v:
            case Variant("True", ()):
                return True
            case Variant("False", ()):
                return False
            case _:
                _not_case("Bool (True | False)", v, at, {"True": None, "False": None})

    def encode(self, x: object, at: _At) -> Value:
        return _TRUE if self.write_json(x, at) else _FALSE

    def read_json(self, j: Json, at: _At) -> object:
        at.step()
        if isinstance(j, bool):
            return j
        _json_mismatch("Bool (true or false)", j, at)

    def write_json(self, x: object, at: _At) -> bool:
        at.step()
        if not isinstance(x, bool):
            _invalid("a bool", x, at)
        return x


_DECIMAL_INTEGER = re.compile(r"-?(?:0|[1-9][0-9]*+)")
_JSON_STRING_INTEGERS = frozenset({"Int", "Int64", "UInt64"})
"""Integer types whose schema-based JSON is a string: many JSON parsers round integers beyond 2^53 (spec §16.3)."""


class _Int(_Node):
    """`Int` (any size) and the sized integers, as `int`. Out of range is an error, never clamped."""

    __slots__ = ("high", "low")
    has_quick = True

    def quick(self, v: Value) -> object:
        if type(v) is not Number or not INTEGER.fullmatch(text := v.text):
            return _MISS
        if self.low is None or self.high is None:
            return to_int(text)
        # A literal longer than the bounds' can't be in range.
        return n if len(text) <= 21 and self.low <= (n := int(text)) <= self.high else _MISS

    def __init__(self, name: str, low: int | None = None, high: int | None = None) -> None:
        super().__init__(name)
        self.low = low
        self.high = high

    def _range(self) -> str:
        return f"{self.expected} ({self.low} to {self.high})"

    def _whole(self, text: str, at: _At) -> int | None:
        """The integer of a normalized literal; None if it isn't a whole number. Out of range fails."""
        if not INTEGER.fullmatch(text):
            return None
        if self.low is not None and self.high is not None:
            # A literal longer than the bounds' can't be in range: no need to convert it.
            n = to_int(text) if len(text) <= 21 else None
            if n is None or not self.low <= n <= self.high:
                expected, found = self._range(), _short(text)
                at.fail(f"{found} is out of range for {expected}", code="out-of-range", expected=expected, found=found)
            return n
        return to_int(text)

    def _text(self, x: object, at: _At) -> str:
        if not isinstance(x, int) or isinstance(x, bool):
            _invalid("an int", x, at)
        if self.low is not None and self.high is not None and not self.low <= x <= self.high:
            _invalid(f"an int from {self.low} to {self.high}", x, at)
        text = int_text(x)
        if (issue := number_limit_issue(text, at.ctx.limits)) is not None:
            at.fail(issue[1], code=issue[0])
        return text

    def decode(self, v: Value, at: _At) -> object:
        at.step()
        if not isinstance(v, Number) or (n := self._whole(v.text, at)) is None:
            _not_integer(self.expected, v, at)
        return n

    def encode(self, x: object, at: _At) -> Value:
        at.step()
        return number_unchecked(self._text(x, at))

    def read_json(self, j: Json, at: _At) -> object:
        at.step()
        if self.expected in _JSON_STRING_INTEGERS:
            expected = f"{self.expected} (a string of a decimal integer)"
            if not isinstance(j, str):
                _json_mismatch(expected, j, at)
            if not _DECIMAL_INTEGER.fullmatch(j):
                # A number with a fraction or an exponent isn't an integer; anything else isn't a number.
                found = describe(j)
                at.fail(
                    f"expected {expected}, found {found}",
                    code="not-an-integer" if json_number(j) is not None else "invalid-number",
                    expected=expected,
                    found=found,
                )
            # A bounded type checks its range first (`_whole`): a number too long for the limit is out of range.
            if self.low is None and (issue := number_limit_issue(j, at.ctx.limits)) is not None:
                at.fail(issue[1], code=issue[0])
            text = j
        elif isinstance(j, JsonNumber):
            text = j.text
        else:
            _json_mismatch(f"{self.expected} (a number)", j, at)
        if (n := self._whole(text, at)) is None:
            expected, found = f"{self.expected} (a whole number, without fraction or exponent)", describe(j)
            at.fail(f"expected {expected}, found {found}", code="not-an-integer", expected=expected, found=found)
        return n

    def write_json(self, x: object, at: _At) -> Json:
        at.step()
        text = self._text(x, at)
        return text if self.expected in _JSON_STRING_INTEGERS else JsonNumber(text)


_SPECIAL_FLOATS: Final = {"NaN": math.nan, "Infinity": math.inf, "NegInfinity": -math.inf}
_JSON_SPECIAL_FLOATS: Final = {"NaN": math.nan, "Infinity": math.inf, "-Infinity": -math.inf}
_NAN, _INFINITY, _NEG_INFINITY = Variant("NaN"), Variant("Infinity"), Variant("NegInfinity")
_FLOAT32 = struct.Struct("<f")


class _Float(_Node):
    """`Float64`, `Float32` as `float`: the nearest value; too large is an error (spec §15)."""

    __slots__ = ("kind",)
    has_quick = True

    def quick(self, v: Value) -> object:
        if type(v) is not Number:
            return _MISS
        x = to_float32(v.text) if self.kind == "Float32" else to_float64(v.text)
        return _MISS if x is None else x

    def __init__(self, kind: FloatKind) -> None:
        super().__init__(kind)
        self.kind: FloatKind = kind

    def _from_text(self, text: str, at: _At) -> float:
        x = to_float32(text) if self.kind == "Float32" else to_float64(text)
        if x is None:
            found = _short(text)
            at.fail(f"{found} is too large for {self.kind}", code="out-of-range", expected=self.kind, found=found)
        return x

    def _rounded(self, x: object, at: _At) -> float:
        """A Python number as a float of the type (binary32 for `Float32`)."""
        if not isinstance(x, float | int) or isinstance(x, bool):
            _invalid("a float", x, at)
        try:
            f = float(x)
            if self.kind == "Float32" and math.isfinite(f):
                (f,) = _FLOAT32.unpack(_FLOAT32.pack(f))
        except OverflowError:
            _invalid(f"a float within the range of {self.kind}", x, at)
        return f

    def decode(self, v: Value, at: _At) -> object:
        at.step()
        match v:
            case Number(text):
                return self._from_text(text, at)
            case Variant(tag, ()) if tag in _SPECIAL_FLOATS:
                return _SPECIAL_FLOATS[tag]
            case _:
                _mismatch(f"{self.kind} (a number, NaN, Infinity or NegInfinity)", v, at)

    def encode(self, x: object, at: _At) -> Value:
        at.step()
        f = self._rounded(x, at)
        if math.isnan(f):
            return _NAN
        if math.isinf(f):
            return _INFINITY if f > 0 else _NEG_INFINITY
        return number_unchecked(float_text(f, self.kind))

    def read_json(self, j: Json, at: _At) -> object:
        at.step()
        match j:
            case JsonNumber(text):
                return self._from_text(text, at)
            case str() if j in _JSON_SPECIAL_FLOATS:
                return _JSON_SPECIAL_FLOATS[j]
            case _:
                _json_mismatch(f'{self.kind} (a number, "NaN", "Infinity" or "-Infinity")', j, at)

    def write_json(self, x: object, at: _At) -> Json:
        at.step()
        f = self._rounded(x, at)
        if math.isnan(f):
            return "NaN"
        if math.isinf(f):
            return "Infinity" if f > 0 else "-Infinity"
        return JsonNumber(float_text(f, self.kind))


class _Decimal(_Node):
    """`Decimal` as the normalized literal text: `"19.90"`, `"1.5e3"` (spec §15)."""

    __slots__ = ()
    has_quick = True

    def quick(self, v: Value) -> object:
        return v.text if type(v) is Number else _MISS

    def decode(self, v: Value, at: _At) -> object:
        at.step()
        if isinstance(v, Number):
            return v.text
        _mismatch("Decimal", v, at)

    def encode(self, x: object, at: _At) -> Value:
        return number_unchecked(self.write_json(x, at))

    def read_json(self, j: Json, at: _At) -> object:
        at.step()
        expected = "Decimal (a string of a JSON number)"
        if not isinstance(j, str):
            _json_mismatch(expected, j, at)
        if (text := json_number(j)) is None:
            found = describe(j)
            at.fail(f"expected {expected}, found {found}", code="invalid-number", expected=expected, found=found)
        if (issue := number_limit_issue(text, at.ctx.limits)) is not None:
            at.fail(issue[1], code=issue[0])
        return text

    def write_json(self, x: object, at: _At) -> str:
        at.step()
        if isinstance(x, Decimal):
            x = str(x)
        if not isinstance(x, str):
            _invalid('a decimal literal like "19.90"', x, at)
        return _checked_number(x, at, 'a decimal literal like "19.90"')


@cache
def _time_rules() -> Mapping[str, CompiledRule]:
    """The rules of std/time's types, from the module's schema, by the rule engine (rules.md §9.6)."""
    rules = parse_schema_file(std_schema(STD_TIME), id=STD_TIME).rules
    return {name: rules[f"{STD_TIME}#{name}"] for name in STD_TIME_TYPES}


class _StdTime(_Node):
    """A std/time type as its checked text: `Date("2026-11-13")` → `"2026-11-13"`. Built in (spec §15): any
    other value is `type-mismatch`, and a string the type's rule (spec/std/time.schema.haus) rejects is
    `invalid-time` at the string."""

    __slots__ = ("rule",)
    has_quick = True

    def __init__(self, name: str) -> None:
        super().__init__(name)
        self.rule = _time_rules()[name]

    def quick(self, v: Value) -> object:
        if type(v) is Variant and v.tag == self.expected and len(args := v.args) == 1 and type(args[0]) is String:
            text = args[0].value
            if self.rule.check(Tagged(self.expected, (text,))) is None:
                return text
        return _MISS

    def _checked(self, text: str, at: _At, child: PathKey | None = None) -> str:
        if (message := self.rule.check(Tagged(self.expected, (text,)))) is not None:
            # Decoding: text its rule rejects. Encoding: a Python value the type can't write.
            code: ErrorCode = "invalid-time" if at.ctx.decoding else "cannot-encode"
            reason = f'"{quote_for_message(text)}" is not a valid {self.expected}: {message}'
            at.fail(_short(reason, 200), _NO_KEY if child is None else child, code=code)
        return text

    def decode(self, v: Value, at: _At) -> object:
        at.step()
        match v:
            case Variant(tag, (String(text),)) if tag == self.expected:
                return self._checked(text, at, 0)
            case _:
                _mismatch(f'{self.expected}("…")', v, at)

    def encode(self, x: object, at: _At) -> Value:
        return variant_unchecked(self.expected, (string_unchecked(self.write_json(x, at)),))

    def read_json(self, j: Json, at: _At) -> object:
        at.step()
        if isinstance(j, str):
            return self._checked(_checked_string(j, at), at)
        _json_mismatch(f"{self.expected} (a string)", j, at)

    def write_json(self, x: object, at: _At) -> str:
        at.step()
        return self._checked(_checked_string(x, at), at)


class _Any(_Node):
    """`Any`: the parsed value, unchanged, in JSON its self-describing form without the envelope (spec §16.2).

    Encoding checks it is a value within the limits.
    """

    __slots__ = ()
    has_quick = True

    def quick(self, v: Value) -> object:
        return v

    def decode(self, v: Value, at: _At) -> object:
        at.step()
        return v

    def encode(self, x: object, at: _At) -> Value:
        return checked_value(x, at)

    def read_json(self, j: Json, at: _At) -> object:
        at.step()
        return _read_at(at, lambda: from_self_describing(j, at.ctx.limits, at.depth))

    def write_json(self, x: object, at: _At) -> Json:
        return self_describing(checked_value(x, at))


_Write = Callable[[object, _At], Any]
"""A node's `encode` or `write_json`, for one part of a container."""


def _each_item(x: object, at: _At, node: _Node, write: _Write) -> list[Any] | Later:
    """`write` applied to each element of a list or tuple, for `node`."""
    xs = _sequence(x, at, "a list or tuple", node=node)
    at.container()
    at.enter(x)
    return _write_items(enumerate(xs), [], x, at, write)


def _write_items(
    rest: Iterator[tuple[int, object]], out: list[Any], x: object, at: _At, write: _Write
) -> list[Any] | Later:
    for i, y in rest:
        z = write(y, at.child(i))
        if type(z) is Later:
            return _go_on(z, out.append, _write_items, rest, out, x, at, write)
        out.append(z)
    at.leave(x)
    return out


def _array_of(items: list[Any]) -> Value:
    return array_unchecked(tuple(items))


class _Array(_Node):
    __slots__ = ("item",)

    def __init__(self, item: _Node) -> None:
        super().__init__(f"Array {_short(item.expected, 40)}")
        self.item = item

    def decode(self, v: Value, at: _At) -> object:
        if at.depth >= _SHALLOW and at.splits():
            return at.later(self.decode, v)
        at.step()
        if not isinstance(v, Array):
            _mismatch(self.expected, v, at, hide=_wraps_secret(self))
        return self._decode_items(enumerate(v.items), [], at)

    def _decode_items(self, rest: Iterator[tuple[int, Value]], out: list[object], at: _At) -> object:
        item, ctx, child = self.item, at.ctx, at.child
        quick = item.quick if item.has_quick else None
        for i, x in rest:
            if quick is None or (y := quick(x)) is _MISS or ctx.steps >= ctx.max_steps:
                y = item.decode(x, child(i))
                if type(y) is Later:
                    return _go_on(y, out.append, self._decode_items, rest, out, at)
            else:
                ctx.steps += 1
            out.append(y)
        return tuple(out)

    def encode(self, x: object, at: _At) -> _Encoded:
        if at.depth >= _SHALLOW and at.splits():
            return at.later(self.encode, x)
        at.step()
        items = _each_item(x, at, self, self.item.encode)
        return _array_of(items) if type(items) is list else then(items, _array_of)

    def read_json(self, j: Json, at: _At) -> object:
        if at.depth >= _SHALLOW and at.splits():
            return at.later(self.read_json, j)
        at.step()
        if not isinstance(j, list):
            _json_mismatch(f"{self.expected} (an array)", j, at, hide=_wraps_secret(self))
        return self._read_items(enumerate(j), [], at)

    def _read_items(self, rest: Iterator[tuple[int, Json]], out: list[object], at: _At) -> object:
        for i, x in rest:
            y = self.item.read_json(x, at.child(i))
            if type(y) is Later:
                return _go_on(y, out.append, self._read_items, rest, out, at)
            out.append(y)
        return tuple(out)

    def write_json(self, x: object, at: _At) -> _Written:
        if at.depth >= _SHALLOW and at.splits():
            return at.later(self.write_json, x)
        at.step()
        return _each_item(x, at, self, self.item.write_json)


def _each_entry(x: object, at: _At, node: _Node, write: _Write) -> dict[str, Any] | Later:
    """`write` applied to each value of a mapping with string keys, for `node`."""
    entries = _mapping(x, at, "a mapping", node=node)
    at.container()
    at.enter(x)
    return _write_entries(iter(entries.items()), {}, x, at, write)


def _write_entries(
    rest: Iterator[tuple[object, object]], out: dict[str, Any], x: object, at: _At, write: _Write
) -> dict[str, Any] | Later:
    for k, y in rest:
        key = _checked_string(k, at, "string keys", "key")
        z = write(y, at.child(key))
        if type(z) is Later:
            return _go_on(z, partial(out.__setitem__, key), _write_entries, rest, out, x, at, write)
        out[key] = z
    at.leave(x)
    return out


class _Map(_Node):
    """`Map v` as a dict with any string keys."""

    __slots__ = ("value",)

    def __init__(self, value: _Node) -> None:
        super().__init__(f"Map {_short(value.expected, 40)}")
        self.value = value

    def decode(self, v: Value, at: _At) -> object:
        if at.depth >= _SHALLOW and at.splits():
            return at.later(self.decode, v)
        at.step()
        if not isinstance(v, Record):
            _mismatch(f"{self.expected} (a record)", v, at, hide=_wraps_secret(self))
        return self._decode_entries(iter(v.fields.items()), {}, at)

    def _decode_entries(self, rest: Iterator[tuple[str, Value]], out: dict[str, object], at: _At) -> object:
        value, ctx, child = self.value, at.ctx, at.child
        quick = value.quick if value.has_quick else None
        for k, x in rest:
            if quick is None or (y := quick(x)) is _MISS or ctx.steps >= ctx.max_steps:
                y = value.decode(x, child(k))
                if type(y) is Later:
                    return _go_on(y, partial(out.__setitem__, k), self._decode_entries, rest, out, at)
            else:
                ctx.steps += 1
            out[k] = y
        return out

    def encode(self, x: object, at: _At) -> _Encoded:
        if at.depth >= _SHALLOW and at.splits():
            return at.later(self.encode, x)
        at.step()
        return then(_each_entry(x, at, self, self.value.encode), record_unchecked)

    def read_json(self, j: Json, at: _At) -> object:
        if at.depth >= _SHALLOW and at.splits():
            return at.later(self.read_json, j)
        at.step()
        if not isinstance(j, dict):
            _json_mismatch(f"{self.expected} (an object)", j, at, hide=_wraps_secret(self))
        return self._read_entries(iter(j.items()), {}, at)

    def _read_entries(self, rest: Iterator[tuple[str, Json]], out: dict[str, object], at: _At) -> object:
        for k, x in rest:
            _checked_string(k, at, kind="key")
            y = self.value.read_json(x, at.child(k))
            if type(y) is Later:
                return _go_on(y, partial(out.__setitem__, k), self._read_entries, rest, out, at)
            out[k] = y
        return out

    def write_json(self, x: object, at: _At) -> _Written:
        if at.depth >= _SHALLOW and at.splits():
            return at.later(self.write_json, x)
        at.step()
        return _each_entry(x, at, self, self.value.write_json)


_NONE = Variant("None")


class _Maybe(_Node):
    """`Maybe a`: `Nothing()` or `Some(value)`.

    In schema-based JSON (spec §16.3) `null` and the value when `a`'s JSON can't be `null`,
    `{"_tag": "None"}` and `{"_tag": "Some", "value": …}` otherwise.
    """

    __slots__ = ("_uses_null", "item")

    def __init__(self, item: _Node) -> None:
        super().__init__(f"Maybe {_short(item.expected, 40)}")
        self.item = item
        self._uses_null: bool | None = None
        """Computed on first use, once the back references of recursive types are set."""

    def uses_null(self) -> bool:
        if self._uses_null is None:
            self._uses_null = not _on_null_cycle(self) and not _json_nullable(self.item)
        return self._uses_null

    def decode(self, v: Value, at: _At) -> object:
        if at.depth >= _SHALLOW and at.splits():
            return at.later(self.decode, v)
        at.step()
        match v:
            case Variant("None", ()):
                return Nothing()
            case Variant("Some", (x,)):
                y = self.item.decode(x, at.child(0))
                return Some(y) if type(y) is not Later else then(y, Some)
            case _:
                expected = f"None | Some({_short(self.item.expected, 40)})"
                cases = {"None": None, "Some": (self.item,)}
                _not_case(expected, v, at, cases, hide=lambda: _wraps_secret(self))

    def _some(self, x: object, at: _At) -> object:
        match x:
            case Nothing():
                return _NOTHING
            case Some():
                at.container()
                return cast("Some[object]", x).value
            case _:
                _invalid("a Maybe (Some(value) or Nothing())", x, at, hide=_wraps_secret(self))

    def encode(self, x: object, at: _At) -> _Encoded:
        if at.depth >= _SHALLOW and at.splits():
            return at.later(self.encode, x)
        at.step()
        if (value := self._some(x, at)) is _NOTHING:
            return _NONE
        y = self.item.encode(value, at.child(0))
        return _some_of(y) if type(y) is not Later else then(y, _some_of)

    def read_json(self, j: Json, at: _At) -> object:
        if at.depth >= _SHALLOW and at.splits():
            return at.later(self.read_json, j)
        at.step()
        if self.uses_null():
            return Nothing() if j is None else then(self.item.read_json(j, at.deeper()), Some)
        if not isinstance(j, dict):
            expected = f'{self.expected} ({{"_tag": "None"}} or {{"_tag": "Some", "value": …}})'
            _json_mismatch(expected, j, at, hide=_wraps_secret(self))
        match _read_tag(j, '"None" or "Some"', at):
            case "None":
                _only(j, (), "None", at)
                return Nothing()
            case "Some":
                _only(j, ("value",), "Some", at)
                return then(self.item.read_json(_member(j, "value", "Some", at), at.child("value")), Some)
            case _:
                at.fail('expected "_tag": "None" or "Some"', code="unknown-tag")

    def write_json(self, x: object, at: _At) -> _Written:
        if at.depth >= _SHALLOW and at.splits():
            return at.later(self.write_json, x)
        at.step()
        null = self.uses_null()
        if (value := self._some(x, at)) is _NOTHING:
            return None if null else {"_tag": "None"}
        if null:
            return self.item.write_json(value, at.deeper())
        return then(self.item.write_json(value, at.child("value")), lambda j: {"_tag": "Some", "value": j})


def _some_of(v: Any) -> Value:
    return variant_unchecked("Some", (v,))


class _Secret(_Node):
    """`Secret a`: decoded into a `Secret`; errors inside give its place and type, never the value."""

    __slots__ = ("item",)

    def __init__(self, item: _Node) -> None:
        super().__init__(f"Secret {_short(item.expected, 40)}")
        self.item = item

    def _concealed(self, at: _At) -> Never:
        """Any error inside a secret, as `invalid-secret` at its place: its type, never its value (spec §15)."""
        expected = _short(self.item.expected, 40)
        at.fail(f"expected {expected} (a Secret: the value is not shown)", code="invalid-secret", expected=expected)

    def _exposed(self, x: object, at: _At) -> object:
        if not isinstance(x, Secret):
            # Not even a short description of what was given instead: it may be the secret itself.
            at.fail(f"expected a Secret, got a {type(x).__name__}")
        if not at.ctx.reveal_secrets:
            at.fail("a secret is written only with reveal_secrets=True (spec §15)", code="cannot-encode")
        return x.expose()  # pyright: ignore[reportUnknownMemberType, reportUnknownVariableType]

    def _read(self, read: Callable[[Any, _At], object], x: object, at: _At) -> object:
        at.step()
        try:
            y = read(x, at)
        except HausDecodeError:
            pass
        else:
            return Secret(y) if type(y) is not Later else self._hidden(y, HausDecodeError, Secret, at)
        # Raised after the `except`, so the inner error (which may show the value) isn't its context.
        self._concealed(at)

    def _write(self, write: _Write, x: object, at: _At) -> object:
        at.step()
        value = self._exposed(x, at)
        try:
            y = write(value, at)
        except HausEncodeError:
            pass
        else:
            return y if type(y) is not Later else self._hidden(y, HausEncodeError, _same, at)
        self._concealed(at)

    def _hidden(self, inner: Later, error: type[HausError], wrap: Callable[[Any], object], at: _At) -> Later:
        """`inner`'s result in `wrap`, its errors concealed as `_read` and `_write` conceal those raised at once."""

        def step() -> Step[object]:
            try:
                y = yield inner
            except error:
                pass
            else:
                return wrap(y)
            self._concealed(at)

        return Later(step())

    def decode(self, v: Value, at: _At) -> object:
        return self._read(self.item.decode, v, at)

    def encode(self, x: object, at: _At) -> _Encoded:
        return cast("_Encoded", self._write(self.item.encode, x, at))

    def read_json(self, j: Json, at: _At) -> object:
        return self._read(self.item.read_json, j, at)

    def write_json(self, x: object, at: _At) -> _Written:
        return cast("_Written", self._write(self.item.write_json, x, at))


def _same(x: object) -> object:
    return x


def _wraps_secret(root: _Node) -> bool:
    """Whether a part of the type directly inside `root` is a `Secret`, also through `Maybe`, `Array`, `Map` and names.

    Then a value in its place that isn't one of its own may be the secret with its wrapper forgotten (`key: "sk-1"`
    for a `Maybe (Secret String)`, without its `Some(…)`): an error says what kind of value it is, never the value.
    """
    todo: list[_Node] = [root]
    seen: set[int] = set()
    while todo:
        node = todo.pop()
        if id(node) in seen:
            continue
        seen.add(id(node))
        match node:
            case _Secret():
                return True
            case _Array() | _Maybe():
                todo.append(node.item)
            case _Map():
                todo.append(node.value)
            case _Coded() | _Checked() | _StdUuid():
                todo.append(node.inner)
            case _BackRef():
                todo.append(node.resolved())
            case _Record() if node is root:
                todo += (f.node for f in node.fields)
            case _Variant() if node is root:
                for payload in node.cases.values():
                    if isinstance(payload, _RecordCase):
                        todo += (f.node for f in payload.record.fields)
                    else:
                        todo += payload or ()
            case _:
                pass
    return False


class _Field:
    __slots__ = ("key", "node", "optional")

    def __init__(self, key: str, node: _Node, optional: bool) -> None:
        self.key = key
        self.node = node
        self.optional = optional


_Entries = tuple[tuple[str, Callable[[Any], object] | None, Callable[[Any, "_At"], Any], bool], ...]
"""A record's fields for one direction: each key, the field's node's `quick` when decoding (else
None), its method for the direction (both bound), and whether the field is optional."""
_Fields = Iterator[tuple[str, Callable[[Any], object] | None, Callable[[Any, "_At"], Any], bool]]
"""Those of `_Entries` still to read or write."""


class _Record(_Node):
    """`{ … }` as a dict. A missing optional field stays missing: never `None` (spec §1)."""

    __slots__ = ("closed", "decoders", "encoders", "fields", "json_readers", "json_writers", "keys")

    def __init__(self, fields: tuple[_Field, ...], closed: bool) -> None:
        super().__init__("closed record" if closed else "record")
        self.fields = fields
        self.keys = frozenset(f.key for f in fields)
        self.closed = closed

        def entries(method: str, quick: bool = False) -> _Entries:
            return tuple(
                (f.key, f.node.quick if quick and f.node.has_quick else None, getattr(f.node, method), f.optional)
                for f in fields
            )

        # The loops call the fields' methods directly, bound once here.
        self.decoders = entries("decode", quick=True)
        self.encoders = entries("encode")
        self.json_readers = entries("read_json")
        self.json_writers = entries("write_json")

    def decode(self, v: Value, at: _At) -> object:
        if at.depth >= _SHALLOW and at.splits():
            return at.later(self.decode, v)
        at.step()
        if not isinstance(v, Record):
            _mismatch("a record", v, at, hide=_wraps_secret(self))
        return self.read_fields(v.fields, at, iter(self.decoders), {})

    def read_fields(self, fields: Mapping[str, object], at: _At, rest: _Fields, out: dict[str, object]) -> object:
        """The listed fields of `fields` (haus values or JSON members), each read with its type, into `out`."""
        ctx, child = at.ctx, at.child
        for key, quick, read, optional in rest:
            if key in fields:
                if ctx.json:
                    # A listed member's name is a key of the value read (spec §16, "Limits").
                    _checked_string(key, at, kind="key")
                x = fields[key]
                if quick is None or (y := quick(x)) is _MISS or ctx.steps >= ctx.max_steps:
                    y = read(x, child(key))
                    if type(y) is Later:
                        return _go_on(y, partial(out.__setitem__, key), self.read_fields, fields, at, rest, out)
                else:
                    ctx.steps += 1
                out[key] = y
            elif not optional:
                shown = quote_for_message(key)
                at.fail(f"missing field '{shown}'", code="missing-field", expected=f"the field '{shown}'")
        if self.closed:
            for k in fields:
                if k not in self.keys:
                    at.fail(f"unexpected field '{_short(k)}' (the record is closed)", k, code="unknown-field")
        return out

    def encode(self, x: object, at: _At) -> _Encoded:
        if at.depth >= _SHALLOW and at.splits():
            return at.later(self.encode, x)
        at.step()
        fields = self.write_fields(x, at, self.encoders)
        return record_unchecked(fields) if type(fields) is dict else then(fields, record_unchecked)

    def write_fields(self, x: object, at: _At, writers: _Entries) -> dict[str, Any] | Later:
        """The fields of a Python mapping, each written with its type: haus values or JSON."""
        given = _mapping(x, at, "a mapping of fields", node=self)
        at.container()
        at.enter(x)
        return self._write_fields(x, given, at, iter(writers), {})

    def _write_fields(
        self, x: object, given: Mapping[object, object], at: _At, rest: _Fields, out: dict[str, Any]
    ) -> dict[str, Any] | Later:
        child = at.child
        for key, _, write, optional in rest:
            if key in given:
                y = write(given[key], child(key))
                if type(y) is Later:
                    return _go_on(y, partial(out.__setitem__, key), self._write_fields, x, given, at, rest, out)
                out[key] = y
            elif not optional:
                at.fail(f"missing field '{quote_for_message(key)}'")
        if self.closed:
            for k in given:
                if k not in self.keys:
                    at.fail("unexpected field (the record is closed)", k)
        at.leave(x)
        return out

    def read_json(self, j: Json, at: _At) -> object:
        if at.depth >= _SHALLOW and at.splits():
            return at.later(self.read_json, j)
        at.step()
        if not isinstance(j, dict):
            _json_mismatch("a record (an object)", j, at, hide=_wraps_secret(self))
        return self.read_fields(j, at, iter(self.json_readers), {})

    def write_json(self, x: object, at: _At) -> _Written:
        if at.depth >= _SHALLOW and at.splits():
            return at.later(self.write_json, x)
        at.step()
        return self.write_fields(x, at, self.json_writers)


class _RecordCase:
    """The payload of a record case (spec §15): a record, inline or by name.

    By name (`Circle Disc`), `node` is the named type's node: codecs and back references around
    the record, applied here, so the case's data is that of `Circle { … }` whatever the host type.
    The direction (decoding, JSON, …) is given as the record's entries for it: `_Record.decoders`.
    """

    __slots__ = ("_chain", "node")

    def __init__(self, node: _Node) -> None:
        self.node = node
        self._chain: tuple[tuple[_Coded, ...], _Record] | None = None

    def chain(self) -> tuple[tuple[_Coded, ...], _Record]:
        """The codecs around the record, outermost first, and the record (once back references are set)."""
        if self._chain is None:
            coded: list[_Coded] = []
            node = self.node
            while not isinstance(node, _Record):
                if isinstance(node, _Coded):
                    coded.append(node)
                    node = node.inner
                elif isinstance(node, _BackRef):
                    node = node.resolved()
                else:
                    raise AssertionError(f"a record case of {node.expected}")
            self._chain = (tuple(coded), node)
        return self._chain

    @property
    def record(self) -> _Record:
        return self.chain()[1]

    def read_fields(self, fields: Mapping[str, object], at: _At, readers: Callable[[_Record], _Entries]) -> object:
        coded, record = self.chain()
        x = record.read_fields(fields, at, iter(readers(record)), {})
        for c in reversed(coded):
            x = then(x, partial(c.decoded, at=at))
        return x

    def write_fields(self, x: object, at: _At, writers: Callable[[_Record], _Entries]) -> dict[str, Any] | Later:
        coded, record = self.chain()
        for c in coded:
            x = c.encoded(x, at)
        return record.write_fields(x, at, writers(record))


def _decoders(r: _Record) -> _Entries:
    return r.decoders


def _encoders(r: _Record) -> _Entries:
    return r.encoders


def _json_readers(r: _Record) -> _Entries:
    return r.json_readers


def _json_writers(r: _Record) -> _Entries:
    return r.json_writers


_CasePayload = _RecordCase | tuple[_Node, ...] | None


class _Variant(_Node):
    """`< … >`: a listed case is a `Tagged`; another tag is an `Unknown` in an open variant.

    In schema-based JSON (spec §16.3) a closed variant whose cases have no payload is the tag as a
    string; any other is an object with the tag as `"_tag"`.
    """

    __slots__ = ("as_string", "cases", "open", "tags")

    def __init__(self, cases: dict[str, _CasePayload], open: bool) -> None:
        self.tags = _tag_list(cases)
        super().__init__(f"< {self.tags}{' | _' if open and cases else ''} >")
        # Dispatch is one lookup on the tag: never "try each case" (spec §9.8).
        self.cases = cases
        self.open = open
        self.as_string = not open and all(p is None for p in cases.values())

    def decode(self, v: Value, at: _At) -> object:
        if at.depth >= _SHALLOW and at.splits():
            return at.later(self.decode, v)
        at.step()
        if not isinstance(v, Variant):
            _mismatch("a variant" if not self.cases else self.expected, v, at, hide=_wraps_secret(self))
        tag, args = v.tag, v.args
        if tag not in self.cases:
            if self.open:
                return Unknown(v)
            expected = f"one of {self.tags}"
            at.fail(
                f"unknown tag '{_short(tag)}', {expected}", code="unknown-tag", expected=expected, found=_short(tag)
            )
        payload = self.cases[tag]
        if payload is None:
            if args:
                _wrong_payload(tag, payload, "no payload", f"{len(args)} argument(s)", at)
            return Tagged(tag)
        if isinstance(payload, _RecordCase):
            # One argument that is a record, inline or by name; `Circle(1.5)` and `Wrap(1)` are the
            # wrong payload, at the variant (spec §15).
            if len(args) != 1:
                _wrong_payload(tag, payload, "one argument, a record", f"{len(args)} argument(s)", at)
            if not isinstance(args[0], Record):
                found = _describe_kind(args[0]) if _wraps_secret(payload.record) else _describe(args[0])
                _wrong_payload(tag, payload, "one argument, a record", found, at)
            return _tagged_record(tag, payload.read_fields(args[0].fields, at, _decoders))
        if len(args) != len(payload):
            _wrong_payload(tag, payload, f"{len(payload)} argument(s)", f"{len(args)} argument(s)", at)
        arguments = zip(range(len(args)), args, [node.decode for node in payload], strict=True)
        return then(_each_argument(arguments, [], at), partial(_tagged, tag))

    def _unknown(self, raw: object, at: _At) -> Variant:
        """The raw value of an `Unknown` to write: a variant this type doesn't list, within the limits."""
        if not self.open:
            at.fail(f"an unknown value, but the variant is closed (one of {self.tags})")
        if not isinstance(raw, Variant):
            _invalid("a Variant in the Unknown", raw, at)
        if raw.tag in self.cases:
            at.fail(f"an Unknown with the listed tag '{_short(raw.tag)}': write it as Tagged")
        checked_value(raw, at)
        return raw

    def _tagged(self, x: object, at: _At) -> tuple[str, object, _CasePayload]:
        """A `Tagged` to write: its tag, payload and case."""
        if not isinstance(x, Tagged):
            _invalid("a Tagged" + (" or an Unknown" if self.open else ""), x, at, hide=_wraps_secret(self))
        tag, given = x.tag, cast("object", x.payload)
        if tag not in self.cases:
            _invalid(f"one of {self.tags}", tag, at)
        case = self.cases[tag]
        if case is None and given != ():
            _invalid(f"no payload for {quote_for_message(tag)}", given, at)
        return tag, given, case

    def _arguments(self, tag: str, given: object, case: tuple[_Node, ...], at: _At) -> Sequence[object]:
        expected = f"a tuple of {len(case)} argument(s) for {quote_for_message(tag)}"
        args = _sequence(given, at, expected, node=self)
        if len(args) != len(case):
            _invalid(expected, given, at)
        return args

    def encode(self, x: object, at: _At) -> _Encoded:
        if at.depth >= _SHALLOW and at.splits():
            return at.later(self.encode, x)
        at.step()
        if isinstance(x, Unknown):
            return self._unknown(cast("object", x.value), at)
        tag, given, case = self._tagged(x, at)
        if case is None:
            return variant_unchecked(tag)
        if isinstance(case, _RecordCase):
            fields = case.write_fields(given, at, _encoders)
            return then(fields, lambda out: variant_unchecked(tag, (record_unchecked(out),)))
        args = self._arguments(tag, given, case, at)
        at.container()
        at.enter(given)

        def written(out: list[Value]) -> Value:
            at.leave(given)
            return variant_unchecked(tag, tuple(out))

        arguments = zip(range(len(args)), args, [node.encode for node in case], strict=True)
        return then(_each_argument(arguments, [], at), written)

    def read_json(self, j: Json, at: _At) -> object:
        if at.depth >= _SHALLOW and at.splits():
            return at.later(self.read_json, j)
        at.step()
        expected = f"one of {self.tags}"
        if self.as_string:
            if not isinstance(j, str):
                _json_mismatch(f"one of the strings {self.tags}", j, at)  # no payload, so no secret
            if not TAG.fullmatch(j):
                found = describe(j)
                reason = f"expected a tag ([A-Z][A-Za-z0-9_]*), {expected}, found {found}"
                at.fail(reason, code="invalid-tag", expected=expected, found=found)
            if j not in self.cases:
                found = describe(j)
                at.fail(f"unknown tag {found}, {expected}", code="unknown-tag", expected=expected, found=found)
            return Tagged(_checked_tag(j, at))
        if not isinstance(j, dict):
            _json_mismatch(f'an object with "_tag" ({self.tags})', j, at, hide=_wraps_secret(self))
        tag = _read_tag(j, self.tags, at)
        if tag not in self.cases and not self.open:
            found = _short(tag)
            at.fail(f"unknown tag '{found}', {expected}", code="unknown-tag", expected=expected, found=found)
        # A tag of the value read, listed or not (spec §16, "Limits").
        _checked_tag(tag, at)
        if tag not in self.cases:
            return Unknown(self._read_unknown(tag, j, at))
        case = self.cases[tag]
        if case is None:
            _only(j, (), tag, at)
            return Tagged(tag)
        if isinstance(case, _RecordCase):
            _check_payload_keys(case, at)
            fields = {k: x for k, x in j.items() if k != "_tag"}
            return _tagged_record(tag, case.read_fields(fields, at, _json_readers))
        if len(case) == 1:
            _only(j, ("value",), tag, at)
            value = case[0].read_json(_member(j, "value", tag, at), at.child("value"))
            return then(value, lambda x: Tagged(tag, (x,)))
        _only(j, ("values",), tag, at)
        values = _member(j, "values", tag, at)
        if not isinstance(values, list) or len(values) != len(case):
            shown = quote_for_message(tag)
            at.fail(f"'{shown}' takes {len(case)} arguments, as \"values\": an array", code="wrong-payload")
        arguments = zip(range(len(values)), values, [node.read_json for node in case], strict=True)
        return then(_each_argument(arguments, [], at.member("values")), partial(_tagged, tag))

    def _read_unknown(self, tag: str, j: dict[str, Json], at: _At) -> Variant:
        """A tag this open variant doesn't list (spec §16.3).

        `{"_tag": "<Tag>", "_args": [<self-describing>, …]}` is the form written; any other members are
        a newer writer's case, read as a record payload by the import (§16.1):
        `{"_tag": "Hexagon", "sides": 6}` is `Hexagon { sides: 6 }`.
        """
        if len(j) == 1:
            return variant_unchecked(tag)
        if len(j) == 2 and "_args" in j:
            args = j["_args"]
            return _read_at(at, lambda: self_describing_arguments(tag, args, at.ctx.limits, at.depth))
        members: dict[str, Json] = {k: x for k, x in j.items() if k != "_tag"}
        # `Tag { … }` is one level, as in the parser.
        payload = _read_at(at, lambda: imported(members, at.ctx.limits, at.depth))
        return variant_unchecked(tag, (payload,))

    def write_json(self, x: object, at: _At) -> _Written:
        if at.depth >= _SHALLOW and at.splits():
            return at.later(self.write_json, x)
        at.step()
        if isinstance(x, Unknown):
            raw = self._unknown(cast("object", x.value), at)
            if not raw.args:
                return {"_tag": raw.tag}
            return {"_tag": raw.tag, "_args": [self_describing(a) for a in raw.args]}
        tag, given, case = self._tagged(x, at)
        if case is None:
            return tag if self.as_string else {"_tag": tag}
        if isinstance(case, _RecordCase):
            _check_payload_keys(case, at)
            return then(case.write_fields(given, at, _json_writers), lambda out: {"_tag": tag, **out})
        args = self._arguments(tag, given, case, at)
        at.container()
        at.enter(given)

        def written(name: str, j: Json) -> Json:
            at.leave(given)
            return {"_tag": tag, name: j}

        if len(case) == 1:
            return then(case[0].write_json(args[0], at.child("value")), partial(written, "value"))
        arguments = zip(range(len(args)), args, [node.write_json for node in case], strict=True)
        return then(_each_argument(arguments, [], at.member("values")), partial(written, "values"))


_Arguments = Iterator[tuple[int, Any, Callable[[Any, _At], Any]]]
"""A payload's arguments still to read or write: the index, the argument, and its node's method for the direction."""


def _each_argument(rest: _Arguments, out: list[Any], at: _At) -> list[Any] | Later:
    for i, x, apply in rest:
        y = apply(x, at.child(i))
        if type(y) is Later:
            return _go_on(y, out.append, _each_argument, rest, out, at)
        out.append(y)
    return out


def _tagged_record(tag: str, fields: Any) -> object:
    if type(fields) is Later:
        return then(fields, partial(_tagged_record, tag))
    return Tagged(tag, fields)


def _tagged(tag: str, arguments: list[object]) -> Tagged:
    return Tagged(tag, tuple(arguments))


def _check_payload_keys(case: _RecordCase, at: _At) -> None:
    for key in ("_tag", "_args"):
        if key in case.record.keys:
            reason = f'a record payload with a field named "{key}" has no schema-based JSON form (spec §16.3)'
            at.fail(reason, code="no-json-form")


def _read_tag(j: dict[str, Json], expected: str, at: _At) -> str:
    """The `"_tag"` of a tagged object (spec §16.3): a string that is a tag (§4), else `invalid-tag`, at the object."""
    if "_tag" not in j:
        at.fail(f'expected a member "_tag" ({expected})', code="missing-member", expected='"_tag"')
    tag = j["_tag"]
    if not isinstance(tag, str) or not TAG.fullmatch(tag):
        found = describe(tag)
        reason = f'expected a tag ([A-Z][A-Za-z0-9_]*) in "_tag", found {found}'
        at.fail(reason, code="invalid-tag", expected=expected, found=found)
    return tag


def _only(j: dict[str, Json], allowed: tuple[str, ...], tag: str, at: _At) -> None:
    """A tagged object (spec §16.3) has `_tag` and the members of its form, no others: an other is an error at it."""
    for k in j:
        if k != "_tag" and k not in allowed:
            shown = quote_for_message(tag)
            at.member(k).fail(f"unexpected member {describe(k)} for '{shown}'", code="unexpected-member")


def _member(j: dict[str, Json], name: str, tag: str, at: _At) -> Json:
    if name not in j:
        shown = quote_for_message(tag)
        at.fail(f"'{shown}' needs a member \"{name}\"", code="missing-member", expected=f'"{name}"')
    return j[name]


def _wrong_payload(tag: str, payload: _CasePayload, shape: str, found: str, at: _At) -> Never:
    at.fail(
        f"'{quote_for_message(tag)}' takes {shape}, found {found}",
        code="wrong-payload",
        hint=_payload_hint(tag, payload),
        expected=shape,
        found=found,
    )


def _types(nodes: Iterable[str]) -> str:
    """Up to ten type descriptions, each shortened (spec §9.8)."""
    ts = list(nodes)
    shown = ", ".join(quote_for_message(t) for t in ts[:10])
    return shown if len(ts) <= 10 else f"{shown}, … ({len(ts)})"


def _payload_hint(tag: str, payload: _CasePayload) -> str:
    """The hint of a `wrong-payload`: what the case of `tag` takes, and how to write it."""
    t = _short(tag)
    if payload is None:
        return f"{t} takes no payload: write `{t}`."
    if isinstance(payload, _RecordCase):
        fields = _types(f"{f.key}{'?' if f.optional else ''}: {f.node.expected}" for f in payload.record.fields)
        return (
            f"{t} takes one argument, a record {{ {fields} }}: write `{t} {{ … }}`."
            if fields
            else (f"{t} takes one argument, a record: write `{t} {{ … }}`.")
        )
    n = len(payload)
    holes = ", ".join("…" for _ in payload) if n <= 10 else "…"
    return (
        f"{t} takes {n} argument{'' if n == 1 else 's'} ({_types(p.expected for p in payload)}): write `{t}({holes})`."
    )


class _BackRef(_Node):
    """A back edge of a recursive type (guarded: the checker made sure), set once its type is built."""

    __slots__ = ("target",)

    def __init__(self, name: str) -> None:
        super().__init__(name)
        self.target: _Node | None = None

    def resolved(self) -> _Node:
        assert self.target is not None
        return self.target

    def decode(self, v: Value, at: _At) -> object:
        return self.resolved().decode(v, at)

    def encode(self, x: object, at: _At) -> _Encoded:
        return self.resolved().encode(x, at)

    def read_json(self, j: Json, at: _At) -> object:
        return self.resolved().read_json(j, at)

    def write_json(self, x: object, at: _At) -> _Written:
        return self.resolved().write_json(x, at)


class _Coded(_Node):
    """A codec around a named type's own node (spec §13.4): after it when decoding, before it when encoding."""

    __slots__ = ("codec", "id", "inner")

    def __init__(self, inner: _Node, codec: Codec[Any], id: str) -> None:
        super().__init__(inner.expected)
        self.inner = inner
        self.codec = codec
        self.id = id

    def decoded(self, x: object, at: _At) -> object:
        """The codec's host value; anything it raises is `codec-rejected`, with the codec's type id and its
        exception as `__cause__` (spec §13.4)."""
        try:
            return self.codec.decode(x)
        except (ValueError, TypeError, OverflowError, ArithmeticError) as e:
            error = e
        at.fail(
            f"the codec for {self.id} rejects it: {_short(str(error), 100)}",
            code="codec-rejected",
            type_id=self.id,
            cause=error,
        )

    def encoded(self, x: object, at: _At) -> object:
        at.step()
        try:
            return self.codec.encode(x)
        except (ValueError, TypeError, OverflowError, ArithmeticError) as e:
            reason = _short(str(e), 100)
        at.fail(f"the codec for {self.id} can't encode it: {reason}")

    def decode(self, v: Value, at: _At) -> object:
        return then(self.inner.decode(v, at), partial(self.decoded, at=at))

    def encode(self, x: object, at: _At) -> _Encoded:
        return self.inner.encode(self.encoded(x, at), at)

    def read_json(self, j: Json, at: _At) -> object:
        return then(self.inner.read_json(j, at), partial(self.decoded, at=at))

    def write_json(self, x: object, at: _At) -> _Written:
        return self.inner.write_json(self.encoded(x, at), at)


class _Checked(_Node):
    """A type's rule in the rule language (rules.md §9) on its named type's node, checked on the value the shape
    decoded, after its parts and before the type's codec: `inner`'s own value when no codec is set (`plain`
    None), else what `plain`, the type's node without any codec, decodes, so that no codec inside can change
    what the rule sees.

    Rejected: `rule-rejected` at the type's place, with the type's id and the failure's message; `cannot-encode`
    when encoding; inside a `Secret`, `invalid-secret` (§9.5).

    Where the value a rule is handed is decoded apart (with a codec set, and when encoding: the value written,
    decoded back), a ruled type inside another would be decoded again for every ruled type around it, O(n·depth)
    for a recursive one. So each node without a codec keeps what it decoded and checked (`_Context.checked`),
    and the rules around it take it from there: each value is decoded for the rules once (core §7, "Work")."""

    __slots__ = ("id", "inner", "plain", "rule")

    def __init__(self, inner: _Node, id: str, rule: CompiledRule, plain: _Node | None) -> None:
        super().__init__(inner.expected)
        self.inner = inner
        self.id = id
        self.rule = rule
        self.plain = plain

    def checked(self, x: object, at: _At) -> None:
        if (message := self.rule.check(x)) is None:
            return
        if at.ctx.decoding:
            at.fail(message, code="rule-rejected", type_id=self.id)
        at.fail(f"{self.id} rejects it: {message}", code="cannot-encode")

    def own(self, v: object, at: _At, read: _Read) -> object:
        """What `inner` (no codec inside) reads from `v`, checked by the rule. Kept when a rule around may ask
        for it again (`ctx.checked` is made), and then taken from there: the same node, input and depth read
        the same value, and the rule accepted it."""
        memo = at.ctx.checked
        if memo is not None and (hit := memo.get((id(self), id(v), at.depth))) is not None and hit[0] is v:
            return hit[1]
        x = read(self.inner, v, at)
        if type(x) is Later:
            return then(x, partial(self.kept, v, at))
        return self.kept(v, at, x)

    def kept(self, v: object, at: _At, x: object) -> object:
        """`x`, what `v` was read as, once the rule accepts it."""
        self.checked(x, at)
        if (memo := at.ctx.checked) is not None:
            memo[(id(self), id(v), at.depth)] = (v, x)
        return x

    def plain_checked(self, v: object, at: _At, read: _Read) -> Later | None:
        """With a codec set: `v` read by `plain`, the type's node without any codec, and checked by the rule,
        unless `plain` read and checked it before (inside a ruled type around this one)."""
        assert self.plain is not None
        ctx = at.ctx
        if ctx.checked is None:
            ctx.checked = {}
        hit = ctx.checked.get((id(self.plain), id(v), at.depth))
        if hit is None or hit[0] is not v:
            return then(read(self.plain, v, at), partial(self.checked, at=at))
        return None

    def decode(self, v: Value, at: _At) -> object:
        if self.plain is None:
            return self.own(v, at, _decode_with)
        return then(self.plain_checked(v, at, _decode_with), lambda _: self.inner.decode(v, at))

    def read_json(self, j: Json, at: _At) -> object:
        if self.plain is None:
            return self.own(j, at, _read_json_with)
        return then(self.plain_checked(j, at, _read_json_with), lambda _: self.inner.read_json(j, at))

    def written(self, at: _At, read: _Read, v: T) -> T | Later:
        """Encoding: the value written (`v`), once it is read back and checked by the rule."""
        if self.plain is not None:
            return then(self.plain_checked(v, at, read), lambda _: v)
        if at.ctx.checked is None:
            at.ctx.checked = {}
        return then(self.own(v, at, read), lambda _: v)

    def encode(self, x: object, at: _At) -> _Encoded:
        return then(self.inner.encode(x, at), partial(self.written, at, _decode_with))

    def write_json(self, x: object, at: _At) -> _Written:
        return then(self.inner.write_json(x, at), partial(self.written, at, _read_json_with))


_Read = Callable[[_Node, Any, _At], object]
"""How a rule's value is read: `_Node.decode` or `_Node.read_json`."""


def _decode_with(node: _Node, v: Value, at: _At) -> object:
    return node.decode(v, at)


def _read_json_with(node: _Node, j: Json, at: _At) -> object:
    return node.read_json(j, at)


class _StdUuidJson(_Checked):
    """`std/uuid#Uuid` with its rule and bare-string schema-based JSON (spec §16.3).

    Only `std/uuid#Uuid` uses this node: in schema-based JSON it is a bare string (`"0190c7a8-…"`)
    rather than `{"_tag": "Uuid", "value": "…"}`; a schema's own `closed < Uuid String >` stays an
    ordinary `_Variant`."""

    __slots__ = ()

    def read_json(self, j: Json, at: _At) -> object:
        at.step()
        if not isinstance(j, str):
            _json_mismatch("Uuid (a string)", j, at)
        tagged = Tagged("Uuid", (_checked_string(j, at),))
        self.checked(tagged, at)
        return tagged

    def write_json(self, x: object, at: _At) -> _Written:
        at.step()
        match x:
            case Tagged("Uuid", (str() as text,)):
                _checked_string(text, at)
                self.checked(x, at)
                return text
            case _:
                _invalid('Tagged("Uuid", (str,))', x, at)


class _StdUuid(_Node):
    """`std/uuid#Uuid` as stdlib `uuid.UUID` (spec §13.4): lossless, lowercase on encode."""

    __slots__ = ("inner",)

    def __init__(self, inner: _Node) -> None:
        super().__init__(inner.expected)
        self.inner = inner

    @staticmethod
    def _from_tagged(tagged: object) -> UUID:
        assert isinstance(tagged, Tagged) and isinstance(tagged.payload, tuple) and len(tagged.payload) == 1
        text = tagged.payload[0]
        assert isinstance(text, str)
        return UUID(text)

    @staticmethod
    def _to_tagged(x: object, at: _At) -> Tagged:
        if not isinstance(x, UUID):
            at.step()
            _invalid("a uuid.UUID", x, at)
        return Tagged("Uuid", (UUID.__str__(x),))

    def decode(self, v: Value, at: _At) -> object:
        return then(self.inner.decode(v, at), self._from_tagged)

    def encode(self, x: object, at: _At) -> _Encoded:
        return self.inner.encode(self._to_tagged(x, at), at)

    def read_json(self, j: Json, at: _At) -> object:
        return then(self.inner.read_json(j, at), self._from_tagged)

    def write_json(self, x: object, at: _At) -> _Written:
        return self.inner.write_json(self._to_tagged(x, at), at)


def _null_step(node: _Node) -> _Node | None:
    """The node whose JSON `node` writes in place, if any: through a `Maybe` (its `Some`), `Secret`, codec or name."""
    match node:
        case _Maybe() | _Secret():
            return node.item
        case _Coded() | _Checked() | _StdUuid():
            return node.inner
        case _BackRef():
            return node.resolved()
        case _:
            return None


def _json_nullable(node: _Node) -> bool:
    """Whether a type's schema-based JSON can be `null`.

    That is a `Maybe` that uses `null`, directly or through `Secret` or a name.
    """
    while not isinstance(node, _Maybe):
        if (inner := _null_step(node)) is None:
            return False
        node = inner
    return node.uses_null()


def _on_null_cycle(maybe: _Maybe) -> bool:
    """Whether `maybe` writes its own JSON in place, through Maybes, Secrets and names only (`type T = Maybe T`).

    Such a `Maybe` can't decide on `null` from its content (spec §16.3 leaves it open), so it uses `_tag`.
    """
    seen: set[int] = set()
    node: _Node | None = maybe.item
    while node is not None and id(node) not in seen:
        if node is maybe:
            return True
        seen.add(id(node))
        node = _null_step(node)
    return False


# ── building nodes from resolved types ───────────────────────


def _integer(name: str, bits: int, *, signed: bool) -> _Int:
    return _Int(name, -(2 ** (bits - 1)), 2 ** (bits - 1) - 1) if signed else _Int(name, 0, 2**bits - 1)


_BUILTINS: Final[Mapping[str, _Node]] = {
    "String": _String("String"),
    "Bytes": _Bytes("Bytes"),
    "Bool": _Bool("Bool"),
    "Decimal": _Decimal("Decimal"),
    "Int": _Int("Int"),
    "Int8": _integer("Int8", 8, signed=True),
    "Int16": _integer("Int16", 16, signed=True),
    "Int32": _integer("Int32", 32, signed=True),
    "Int64": _integer("Int64", 64, signed=True),
    "UInt8": _integer("UInt8", 8, signed=False),
    "UInt16": _integer("UInt16", 16, signed=False),
    "UInt32": _integer("UInt32", 32, signed=False),
    "UInt64": _integer("UInt64", 64, signed=False),
    "Float32": _Float("Float32"),
    "Float64": _Float("Float64"),
    "Any": _Any("Any"),
}


class Builder:
    """Builds the nodes of resolved types, once per instance; recursion becomes back references."""

    def __init__(
        self,
        codecs: Mapping[str, Codec[Any]],
        rules: Mapping[str, CompiledRule] | None = None,
        *,
        _for_rules: bool = False,
    ) -> None:
        self.codecs = codecs
        self.rules: Mapping[str, CompiledRule] = rules or {}
        """The rules of the schema's types (rules.md), by type id."""
        self._for_rules = _for_rules
        self._plain: Builder | None = None
        self.built: dict[_Instance, _Node] = {}
        self.building: set[_Instance] = set()
        self.back: dict[_Instance, list[_BackRef]] = {}
        self.used: set[str] = set()
        """The ids of the codecs applied."""
        self.nodes: dict[int, tuple[Type, _Node]] = {}
        """The node of each type object, by its id (the object kept, so the id stays its own). Arguments are
        shared, not copied: a type written once can be reached along exponentially many paths (`P a a` inside
        `P a a` …) and is built once."""

    def coded(self, node: _Node, id: str) -> _Node:
        """`node` with the codec for `id`, if one is set."""
        if (codec := self.codecs.get(id)) is None:
            return node
        self.used.add(id)
        return _Coded(node, codec, id)

    def plain(self) -> Builder:
        """The builder of the nodes without any codec, with the same rules: what a rule is handed."""
        if not self.codecs and self._for_rules:
            return self
        if self._plain is None:
            self._plain = Builder({}, self.rules, _for_rules=True)
        return self._plain

    def ruled(self, node: _Node, inst: _Instance) -> _Node:
        """`node` with its type's rule, if it has one: before the type's codec (rules.md §9.1)."""
        id = inst.definition.id
        if (rule := self.rules.get(id)) is None:
            return node
        plain = None if not self.codecs else self.plain().ref(inst)
        if id == "std/uuid#Uuid":
            return _StdUuidJson(node, id, rule, plain)
        return _Checked(node, id, rule, plain)

    def ref(self, inst: _Instance) -> _Node:
        if (done := self.built.get(inst)) is not None:
            return done
        if inst in self.building:
            back = _BackRef(inst.key)
            self.back.setdefault(inst, []).append(back)
            return back
        self.building.add(inst)
        node = self.build(inst.body)
        if not inst.args:
            node = self.ruled(node, inst)
            if inst.definition.id == "std/uuid#Uuid" and inst.definition.id in self.rules and not self._for_rules:
                node = _StdUuid(node)
            node = self.coded(node, inst.definition.id)
        self.building.discard(inst)
        self.built[inst] = node
        for back in self.back.pop(inst, []):
            back.target = node
        return node

    def build(self, t: Type) -> _Node:
        if isinstance(t, RefType):
            return self.ref(t.instance)
        if (known := self.nodes.get(id(t))) is not None:
            return known[1]
        node = self.build_new(t)
        self.nodes[id(t)] = (t, node)
        return node

    def build_new(self, t: Type) -> _Node:
        match t:
            case BuiltinType(name):
                return self.coded(_BUILTINS[name], f"prelude#{name}")
            case StdType(name):
                return self.coded(_StdTime(name), f"{STD_TIME}#{name}")
            case ArrayType(item):
                return _Array(self.build(item))
            case MapType(value):
                return _Map(self.build(value))
            case MaybeType(item):
                return _Maybe(self.build(item))
            case SecretType(item):
                return _Secret(self.build(item))
            case RecordType():
                return self.record(t)
            case VariantType(cases, open_):
                payloads: dict[str, _CasePayload] = {}
                for c in cases:
                    match c.payload:
                        case NoPayload():
                            payloads[c.tag] = None
                        case RecordPayload(record):
                            payloads[c.tag] = _RecordCase(self.record(record))
                        case PositionalPayload(items) as p if p.record is not None:
                            # A record case by name: the named type's node, with its codecs (spec §15).
                            payloads[c.tag] = _RecordCase(self.build(items[0]))
                        case PositionalPayload(items):
                            payloads[c.tag] = tuple(self.build(x) for x in items)
                return _Variant(payloads, open_)
            case RefType(inst):
                return self.ref(inst)
            case ParamType(name):
                raise ValueError(f"type parameter {name} in a concrete type")

    def record(self, t: RecordType) -> _Record:
        return _Record(tuple(_Field(f.key, self.build(f.type), f.optional) for f in t.fields), t.closed)


# ── the native core's plan (python/native/src/schema.rs) ─────


def _resolved(n: _Node) -> _Node:
    """The node a back reference stands for (through back references to back references)."""
    seen: set[int] = set()
    while type(n) is _BackRef:
        if n.target is None:
            raise _Unplanned(final=False)  # its type is still being built (a rule's examples are checked then)
        if id(n) in seen:
            raise _Unplanned(final=True)  # a name that is only itself: the pure code says what is wrong
        seen.add(id(n))
        n = n.target
    return n


def _plan_nodes(root: _Node) -> list[tuple[object, ...]]:
    """The nodes a type reaches, as the native core takes them: one tuple per node, the root's first,
    children by index (a back reference is its type's node). Raises `_Unplanned` if one of them is a
    codec (an application's code, which only the pure code runs) or a node the native core doesn't know."""
    index: dict[int, int] = {}
    order: list[_Node] = []

    def at(n: _Node) -> int:
        n = _resolved(n)
        if (i := index.get(id(n))) is None:
            i = index[id(n)] = len(order)
            order.append(n)
        return i

    def case(tag: str, payload: _CasePayload) -> tuple[object, ...]:
        if payload is None:
            return (tag, 0, None)
        if isinstance(payload, _RecordCase):
            node = _resolved(payload.node)
            if type(node) is not _Record:
                raise _Unplanned(final=True)  # a codec around the record: `chain` applies it
            return (tag, 1, at(node))
        return (tag, 2, tuple(at(x) for x in payload))

    out: list[tuple[object, ...]] = []
    at(root)
    while len(out) < len(order):
        n = order[len(out)]
        kind = type(n)
        if kind is _String or kind is _Bytes or kind is _Bool or kind is _Decimal or kind is _Any:
            out.append((kind.__name__[1:].lower(),))
        elif kind is _Int:
            n = cast("_Int", n)
            out.append(("int", n.low, n.high))
        elif kind is _Float:
            n = cast("_Float", n)
            special = _SPECIAL_FLOATS
            out.append((n.kind.lower(), special["NaN"], special["Infinity"], special["NegInfinity"]))
        elif kind is _StdTime:
            n = cast("_StdTime", n)
            out.append(("time", n.expected, n.rule.check))
        elif kind is _Array or kind is _Maybe or kind is _Secret:
            n = cast("_Array | _Maybe | _Secret", n)
            out.append((kind.__name__[1:].lower(), at(n.item)))
        elif kind is _Map:
            out.append(("map", at(cast("_Map", n).value)))
        elif kind is _Record:
            n = cast("_Record", n)
            out.append(("record", n.closed, tuple((f.key, at(f.node), f.optional) for f in n.fields)))
        elif kind is _Variant:
            n = cast("_Variant", n)
            out.append(("variant", n.open, tuple(case(t, p) for t, p in n.cases.items())))
        elif kind in (_Checked, _StdUuidJson) and cast("_Checked", n).plain is None:
            n = cast("_Checked", n)
            out.append(("checked", at(n.inner), n.rule.check))
        elif kind is _StdUuid:
            n = cast("_StdUuid", n)
            out.append(("uuid", at(n.inner)))
        else:
            raise _Unplanned(final=True)  # a codec (`_Coded`, and a rule's `plain` node beside one)
    return out


class _Unplanned(Exception):
    """A type the native core doesn't decode: for good (`final`), or not until all of its types are built."""

    def __init__(self, *, final: bool) -> None:
        super().__init__()
        self.final = final


def _native_plan(node: _Node, core: _accel.NativeCore) -> object | None:
    """The native core's plan of the type `node` is the root of, made once; None if it has none (yet)."""
    plan = node.native_plan
    if plan is _UNPLANNED:
        try:
            plan = core.schema_plan(_plan_nodes(node))
        except _Unplanned as e:
            if not e.final:
                return None
            plan = None
        node.native_plan = plan
    return plan


def _native_budget(limits: Limits, max_steps: int | None) -> tuple[int, int | None] | None:
    """`max_nodes` and `max_steps` as the native core takes them, or None for ones only the pure code reads."""
    nodes = limits.max_nodes
    if type(nodes) is not int or nodes < 0:
        return None
    if max_steps is not None and (type(max_steps) is not int or max_steps < 0):
        return None
    return min(nodes, _U64), None if max_steps is None else min(max_steps, _U64)


_U64: Final = (1 << 64) - 1


def native_parse(node: _Node, text: str, limits: Limits, max_steps: int | None) -> object:
    """`SchemaType.parse` by the native core: the decoded value, or `_MISS` where the pure code parses and
    decodes (and raises its error)."""
    if (
        (core := _accel.native) is None
        or type(text) is not str
        or (args := native_limits(limits)) is None
        or (budget := _native_budget(limits, max_steps)) is None
        or (plan := _native_plan(node, core)) is None
    ):
        return _MISS
    try:
        result = core.schema_parse(plan, text, *args, *budget)
    except RecursionError:  # in a rule's check, which is Python: the pure code says what is wrong
        return _MISS
    return _MISS if result is None else result


# ── entry points ─────────────────────────────────────────────


def _is_container(v: Value) -> bool:
    """A record, an array or a variant with a payload: one level of nesting, as the parser counts it."""
    return isinstance(v, Array | Record) or (isinstance(v, Variant) and bool(v.args))


def _count_values(root: Value, limits: Limits, at: _At) -> int:
    """The values in a tree, level by level, each place a shared part is in counted: failing beyond
    `max_depth` (a Value built in code may be deeper than parsed ones) and `max_nodes` (spec §7)."""
    max_depth, max_nodes = limits.max_depth, limits.max_nodes
    count = 0
    level: list[Value] = [root]
    depth = 0
    while level:
        count += len(level)
        if count > max_nodes:
            at.fail(f"value has more than {max_nodes} nodes", code="too-many-nodes")
        # A container here is one level more (empty or not), as the parser counts it.
        if depth >= max_depth and any(_is_container(v) for v in level):
            at.fail(f"value nested deeper than {max_depth} levels", code="nesting-too-deep")
        below: list[Value] = []
        for v in level:
            if type(v) is String or type(v) is Number:
                continue
            if isinstance(v, Record):
                below += v.fields.values()
            elif isinstance(v, Array):
                below += v.items
            elif isinstance(v, Variant):
                match v.args:
                    case (Record(fields),):
                        count += 1  # `Tag { … }` is one level, as in the parser
                        below += fields.values()
                    case args:
                        below += args
        level = below
        depth += 1
    return count


def _no_room(limits: Limits, key: PathKey | None, *, decoding: bool) -> Never:
    """Python's recursion limit reached: the program's own calls left no room (nesting takes none of it)."""
    ctx = _Context(decoding=decoding, limits=limits, max_steps=0)
    _At(ctx, None, key, 0).fail(NO_ROOM, code="nesting-too-deep")


def decode(node: _Node, value: Value, limits: Limits, max_steps: int | None, key: PathKey | None = None) -> object:
    try:
        if (
            (core := _accel.native) is not None
            and native_limits(limits) is not None
            and (budget := _native_budget(limits, max_steps)) is not None
            and (plan := _native_plan(node, core)) is not None
            and (result := core.schema_decode(plan, value, limits.max_depth, *budget)) is not None
        ):
            return result
        probe = _At(_Context(decoding=True, limits=limits, max_steps=limits.max_nodes), None, key, 0)
        steps = max_steps if max_steps is not None else STEPS_PER_VALUE * _count_values(value, limits, probe) + 1024
        at = _At(_Context(decoding=True, limits=limits, max_steps=steps), None, key, 0)
        return run(node.decode(value, at))
    except RecursionError:
        pass
    _no_room(limits, key, decoding=True)


def encode(
    node: _Node,
    x: object,
    limits: Limits,
    max_steps: int | None,
    key: PathKey | None = None,
    *,
    json: bool = False,
    reveal_secrets: bool = False,
) -> Value:
    steps = DEFAULT_ENCODE_STEPS if max_steps is None else max_steps
    ctx = _Context(decoding=False, limits=limits, max_steps=steps, json=json, reveal_secrets=reveal_secrets)
    try:
        value: Value = run(node.encode(x, _At(ctx, None, key, 0)))
        return value
    except RecursionError:
        pass
    _no_room(limits, key, decoding=False)


def _count_json(root: Json) -> int:
    """The values in a JSON tree (its depth is limited by the reader)."""
    count = 0
    stack: list[Json] = [root]
    while stack:
        j = stack.pop()
        count += 1
        if isinstance(j, list):
            stack += j
        elif isinstance(j, dict):
            stack += j.values()
    return count


def from_schema_json(node: _Node, j: Json, limits: Limits, max_steps: int | None, key: PathKey | None = None) -> object:
    """A type's schema-based JSON (spec §16.3) as its Python value; the budget is 16 steps per JSON value by default."""
    try:
        steps = max_steps if max_steps is not None else STEPS_PER_VALUE * _count_json(j) + 1024
        ctx = _Context(decoding=True, limits=limits, max_steps=steps, json=True)
        return run(node.read_json(j, _At(ctx, None, key, 0)))
    except RecursionError:
        pass
    _no_room(limits, key, decoding=True)


def to_schema_json(
    node: _Node,
    x: object,
    limits: Limits,
    max_steps: int | None,
    key: PathKey | None = None,
    *,
    reveal_secrets: bool = False,
) -> Json:
    """A Python value of a type as its schema-based JSON (spec §16.3)."""
    steps = DEFAULT_ENCODE_STEPS if max_steps is None else max_steps
    ctx = _Context(decoding=False, limits=limits, max_steps=steps, json=True, reveal_secrets=reveal_secrets)
    try:
        j: Json = run(node.write_json(x, _At(ctx, None, key, 0)))
        return j
    except RecursionError:
        pass
    _no_room(limits, key, decoding=False)


def checked(value: object, limits: Limits, key: PathKey | None = None, *, json: bool = False) -> Value:
    """A `Value`, checked to be within `limits` (as `Any` encodes it); anything else is `cannot-encode`.

    With `json`, for its self-describing JSON: what has no JSON form is `no-json-form`. The work is
    bounded by the node limit (`too-many-nodes`), not by a step budget: one step per value written.
    """
    return encode(_BUILTINS["Any"], value, limits, sys.maxsize, key, json=json)
