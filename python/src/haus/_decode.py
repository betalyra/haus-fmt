"""Decoding and encoding with a schema (spec §15): the resolved types of a
schema file (`_schema_file`) built into a tree of nodes, each with `decode`
(haus `Value` → Python) and `encode` (Python → `Value`), and the same with the
type's schema-based JSON (spec §16.3): `read_json` and `write_json`.

Linear whatever the schema (spec §9.8, §15): a variant's case is one dict
lookup on its tag, a record takes the fields that are there, and the nesting
depth is limited (256 by default). Decoding counts its steps (`_At.step`):
more than any schema can need for the input is `step-budget`. Encoding counts
the characters it writes against the text limit (`_At.wrote`), since objects
shared many times are written many times. A secret's errors never show its
value. The host types are described in `haus.schema`.

A value may be nested deeper than Python's call stack has room for: every `_SEGMENT` levels, a
container leaves its work to `run` (_steps.py), so what a node returns is the result or a `Later`
of it. The entry points at the end run it.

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
from functools import cache, cached_property, partial
from itertools import islice
from typing import Any, Final, Generic, Never, TypeAlias, TypeVar, cast
from uuid import UUID

from . import _accel
from ._error_codes import ErrorCode
from ._errors import (
    NO_ROOM_TO_DECODE,
    NO_ROOM_TO_WRITE,
    HausDecodeError,
    HausEncodeError,
    HausJsonError,
    PathKey,
    needs_room,
)
from ._float import MAX_FLOAT_EXPONENT, MAX_FLOAT_TEXT, FloatKind, float_text, to_float32, to_float64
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
from ._limits import Limits
from ._number import INTEGER, built_number, int_text, number_limit_issue, to_int
from ._parser import native_limits
from ._rulelang import CompiledRule
from ._scan import TAG, is_plain, key_length, quote_for_message, quoted_length
from ._schema_file import (
    ArrayType,
    BuiltinType,
    Field,
    MapType,
    MaybeType,
    NoPayload,
    Payload,
    PositionalPayload,
    RecordPayload,
    RecordType,
    RefType,
    SecretType,
    StdType,
    Type,
    VariantType,
    parse_std_module,
)
from ._schema_file import Instance as _Instance
from ._std import STD_TIME, STD_TIME_TYPES
from ._steps import Later, Step, call_later, run, then
from ._value import (
    Array,
    Bytes,
    Number,
    Record,
    Shape,
    String,
    Value,
    Variant,
    array_unchecked,
    bytes_unchecked,
    depth_at_most,
    measured,
    number_unchecked,
    record_unchecked,
    recorded,
    string_unchecked,
    tag_unchecked,
    variant_unchecked,
)

_SURROGATE = re.compile(r"[\ud800-\udfff]")

T = TypeVar("T")
V = TypeVar("V")
H = TypeVar("H")

STEPS_PER_VALUE: Final = 101
STEPS_PER_CHARACTER: Final = 65
STEPS_ONCE: Final = 1024
"""The most steps a decode may take (spec §9.8, §15): for each value of the input (itself, 4 `Secret`s and the 96
operations of a rule), for each character of it (itself and 64 steps of rules), and once."""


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
    __slots__ = (
        "ancestors",
        "any_float",
        "checked",
        "count",
        "decoding",
        "json",
        "limits",
        "max_steps",
        "max_written",
        "reveal_secrets",
        "steps",
        "written",
    )

    def __init__(
        self,
        limits: Limits,
        *,
        count: Iterator[tuple[int, int]] | None = None,
        json: bool = False,
        reveal_secrets: bool = False,
    ) -> None:
        """`count` gives the values and characters of the input to decode, some at a time; None when encoding."""
        self.decoding = count is not None
        self.json = json
        """Reading or writing JSON (spec §16): what has no JSON form is `no-json-form`."""
        self.reveal_secrets = reveal_secrets
        """Encoding: write each secret in full (spec §15, "Encoding a secret"); without it, a secret is refused."""
        self.limits = limits
        self.steps = 0
        """Decoding: the steps taken so far (spec §15, "The cost of decoding")."""
        self.max_steps = STEPS_ONCE if count is not None else sys.maxsize
        self.count = count or iter(())
        """Read on when the steps allowed so far are used up. Most decoding takes far fewer steps than are allowed for
        its input, so only a small part of it is counted."""
        self.written = 0
        """Encoding: the characters of the canonical form of what is written so far (spec §7.2)."""
        self.max_written = limits.max_text_length - 2
        """The most of them, with room for the comma and the line break after a value of a stream."""
        self.any_float = limits.max_number_length >= MAX_FLOAT_TEXT and limits.max_exponent >= MAX_FLOAT_EXPONENT
        """Encoding: whether the number limits allow every float."""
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


_SEGMENT: Final = 16
"""The levels decoded or encoded as plain calls before `run` takes over: most take two or three frames each, one
through a secret, a rule and a codec ten."""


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

    def argument(self, key: PathKey | None) -> _Argument:
        """The place of a payload's only argument. Without a key it is at the same place: `Some(x)` written as `x` in
        schema-based JSON."""
        if self.depth >= self.ctx.limits.max_depth:
            place = _NO_KEY if key is None else key
            self.fail(f"nesting deeper than {self.ctx.limits.max_depth} levels", place, code="nesting-too-deep")
        return _Argument(self.ctx, self, key, self.depth + 1)

    def record(self) -> _At:
        """The place of the record that is here."""
        return self

    def member(self, key: str) -> _At:
        """A JSON member at the same level: the `"values"` array of a payload."""
        return _At(self.ctx, self, key, self.depth)

    def container(self) -> None:
        """A record, array or payload is written here, or read from JSON: a level of nesting, also when it is empty."""
        if self.depth >= self.ctx.limits.max_depth:
            self.fail(f"nesting deeper than {self.ctx.limits.max_depth} levels", code="nesting-too-deep")

    def step(self, characters: int = 0) -> None:
        """Decoding: a value is read, with this many characters of its own (its text, its tag or its keys)."""
        ctx = self.ctx
        ctx.steps += 1 + characters
        if ctx.steps > ctx.max_steps:
            self.over_budget()

    def took(self, steps: int) -> None:
        """Decoding: a rule took these steps to accept the value here."""
        ctx = self.ctx
        ctx.steps += steps
        if ctx.steps > ctx.max_steps:
            self.over_budget()

    def over_budget(self) -> None:
        """The steps allowed so far are used up: counts more of the input, and fails if all of it doesn't allow them."""
        ctx = self.ctx
        for values, characters in ctx.count:
            ctx.max_steps += STEPS_PER_VALUE * values + STEPS_PER_CHARACTER * characters
            if ctx.steps <= ctx.max_steps:
                return
        self.fail(
            f"decoding takes more than {ctx.max_steps} steps, more than any schema needs for this input",
            code="step-budget",
        )

    def wrote(self, characters: int) -> None:
        """Encoding: so many more characters of the canonical form are written, each place that a shared object is in
        counted. Above the text limit, `text-too-long` at the value given (spec §7.2)."""
        ctx = self.ctx
        ctx.written += characters
        if ctx.written > ctx.max_written:
            top = self
            while top.parent is not None:
                top = top.parent
            top.fail(f"longer than {ctx.limits.max_text_length} characters when it is written", code="text-too-long")

    def shape(self, start: int) -> Shape:
        """Encoding: the shape of the container written since `ctx.written` was `start`."""
        ctx = self.ctx
        return ~ctx.limits.max_depth, ctx.written - start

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


class _Argument(_At):
    """The place of a payload's only argument. A record there is written `Tag { … }`: it is the payload's one level of
    nesting, and has no parentheses around it (spec §7.3, §12)."""

    __slots__ = ("is_record",)

    def __init__(self, ctx: _Context, parent: _At, key: PathKey | None, depth: int) -> None:
        super().__init__(ctx, parent, key, depth)
        self.is_record = False

    def record(self) -> _At:
        self.is_record = True
        return _At(self.ctx, self.parent, self.key, self.depth - 1)

    def written(self) -> None:
        """Encoding: the argument is written; its parentheses are too, unless it is a record."""
        if not self.is_record:
            self.wrote(2)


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
    """`hide`: the type holds a secret, so `v` may be the secret itself, a forgotten wrapper around it (spec §15)."""
    found = _describe_kind(v) if hide else _describe(v)
    at.fail(f"expected {expected}, found {found}", code=code, expected=expected, found=found)


def _not_case(expected: str, v: Value, at: _At, cases: Mapping[str, _CasePayload], *, hide: bool = False) -> Never:
    """For a closed variant with these cases (`Bool`, `Maybe`): an unknown tag is `unknown-tag`,
    a known one with the wrong payload `wrong-payload`, anything else a mismatch. `hide` as in `_mismatch`."""
    if not isinstance(v, Variant):
        _mismatch(expected, v, at, hide=hide)
    if v.tag not in cases:
        _mismatch(expected, v, at, "unknown-tag", hide=hide)
    found = _describe_kind(v) if hide else _describe(v)
    at.fail(
        f"expected {expected}, found {found}",
        code="wrong-payload",
        hint=None if hide else _payload_hint(v.tag, cases[v.tag]),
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


def _tag_list(tags: Sequence[str]) -> str:
    shown = " | ".join(map(quote_for_message, tags[:10]))
    return shown if len(tags) <= 10 else f"{shown} | … ({len(tags)} tags)"


# ── values written from Python: within the limits (spec §9.8) ──


def _checked_string(s: object, at: _At, what: str = "a string") -> str:
    """A string or key to write: Unicode text."""
    if not isinstance(s, str):
        _invalid(what, s, at)
    if not s.isascii() and _SURROGATE.search(s):
        at.fail("string with a lone surrogate (not Unicode text)", code="no-json-form" if at.ctx.json else None)
    return s


def _checked_bytes(b: object, at: _At) -> bytes:
    if not isinstance(b, bytes | bytearray):
        _invalid("bytes", b, at)
    at.wrote(2 * len(b) + 3)
    return bytes(b)


def _checked_number(text: object, at: _At, what: str) -> str:
    if not isinstance(text, str):
        _invalid(what, text, at)
    match built_number(text, at.ctx.limits):
        case None:
            _invalid(what, text, at)
        case str() as normalized:
            return normalized
        case code, reason:
            at.fail(reason, code=code)


def _sequence(x: object, at: _At, what: str, *, node: _Node) -> Sequence[object]:
    """`x` as a list or tuple of anything (each element is checked where it is used), for `node`."""
    if not isinstance(x, (list, tuple)):
        _invalid(what, x, at, hide=node.holds_secret)
    return cast("Sequence[object]", x)


def _mapping(x: object, at: _At, what: str, *, node: _Node) -> Mapping[object, object]:
    if type(x) is not dict and not isinstance(x, Mapping):  # the usual type first: `Mapping` is an ABC
        _invalid(what, x, at, hide=node.holds_secret)
    return cast("Mapping[object, object]", x)


_Parts = Iterator[tuple[object, _At]]
"""The values directly inside a container, each with its place, made (its depth checked) in turn."""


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
    match raw:
        case Number(text):
            if (issue := number_limit_issue(text, at.ctx.limits)) is not None:
                at.fail(issue[1], code=issue[0])
            at.wrote(len(text))
            return None
        case String(s):
            at.wrote(quoted_length(s))
            return None
        case Bytes(data):
            at.wrote(2 * len(data) + 3)
            return None
        case Array(items):
            at.container()  # an empty array is a level too, as in the parser
            return _item_parts(items, at)
        case Record(fields):
            at = at.record()
            at.container()
            return _field_parts(fields, at)
        case Variant(tag, args):
            at.wrote(len(tag))
            if not args:
                return None
            at.container()
            if len(args) == 1 and isinstance(record := args[0], Record):
                return _field_parts(record.fields, at)  # `Tag { … }` is one level, as in the parser
            return _item_parts(args, at)
        case _:
            _invalid("a haus value", raw, at)


def _item_parts(items: tuple[Value, ...], at: _At) -> _Parts:
    at.wrote(len(items) + 1 if items else 2)
    return ((x, at.child(i)) for i, x in enumerate(items))


def _field_parts(fields: Mapping[str, Value], at: _At) -> _Parts:
    at.wrote(2 * len(fields) + 1 + sum(map(key_length, fields)) if fields else 2)
    return ((x, at.child(k)) for k, x in fields.items())


# ── nodes ────────────────────────────────────────────────────


class _Node:
    """One type: `decode` a value at a place, `encode` a Python value.

    `read_json` and `write_json` do the same with the type's schema-based JSON (spec §16.3). Reading it, places are
    those in the JSON; writing it, those in the value, as for `encode`, which counts the same characters.
    Each gives its result, or a `Later` of it (deep down, in what is nested).
    """

    __slots__ = ("expected", "holds_secret", "native_plan")

    has_quick = False
    """Whether `quick` decodes some values: the loops over a container's children call it first."""

    def __init__(self, expected: str) -> None:
        self.expected = expected
        """What it accepts, for error messages."""
        self.holds_secret = False
        """A `Secret` stands in the type, at any depth and through names (`Builder.finish` finds it): a value that
        doesn't fit may be that secret, with its wrapper forgotten, so an error says only what kind of value it is
        (spec §15)."""
        self.native_plan: object = _UNPLANNED
        """The native core's plan of the type this node is the root of (`_native_plan`), made on first use."""

    def decode(self, v: Value, at: _At) -> object:
        raise NotImplementedError

    def quick(self, v: Value, ctx: _Context) -> object:
        """A scalar's usual value decoded without its place, its steps counted (the caller checks the budget), or
        `_MISS`: for anything else, and for every error, `decode` with the place is called."""
        return _MISS

    has_quick_encode = False
    """The same for `quick_encode`."""

    def quick_encode(self, x: object, ctx: _Context) -> object:
        """A scalar's usual value encoded without its place, its characters counted (the caller checks the text limit),
        or `_MISS`, nothing counted: `encode` with the place is called."""
        return _MISS

    def parts(self) -> Iterable[_Node | tuple[_Node, ...]]:
        """The nodes of the types directly in it; the arguments of a case as the one tuple that its copies share."""
        return ()

    def encode(self, x: object, at: _At) -> _Encoded:
        raise NotImplementedError

    def read_json(self, j: Json, at: _At) -> object:
        raise NotImplementedError

    def write_json(self, x: object, at: _At) -> _Written:
        raise NotImplementedError


class _Around(_Node):
    """The type of one other: `Array a`, `Map a`, `Maybe a`, `Secret a`. Its item is set once every node is made, as
    a type can lead back to itself."""

    __slots__ = ("item",)

    word: str

    def __init__(self) -> None:
        self.holds_secret = False
        self.native_plan = _UNPLANNED
        self.item: _Node

    def parts(self) -> Iterable[_Node]:
        return (self.item,)

    @property
    def expected(self) -> str:  # type: ignore[override]
        return _expected(self)


class _Named(_Node):
    """What a named type adds to the node it stands for: its rule, or a codec."""

    __slots__ = ("inner",)

    def __init__(self, inner: _Node) -> None:
        self.holds_secret = False
        self.native_plan = _UNPLANNED
        self.inner = inner

    def parts(self) -> Iterable[_Node]:
        return (self.inner,)

    @property
    def expected(self) -> str:  # type: ignore[override]
        return _expected(self)


def _expected(node: _Node) -> str:
    """`Array Maybe record`: what a type takes, as far as a message shows it."""
    words: list[str] = []
    while isinstance(node, _Around | _Named):
        if isinstance(node, _Named):
            node = node.inner
        elif len(words) == 10:
            return " ".join((*words, "…"))
        else:
            words.append(node.word)
            node = node.item
    return " ".join((*words, _short(node.expected, 40)) if words else (node.expected,))


_QuickEncode = Callable[[object, _Context], object]
"""A node's `quick_encode`."""


def _quick_encode(node: _Node) -> _QuickEncode | None:
    return node.quick_encode if node.has_quick_encode else None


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
    has_quick_encode = True

    def quick(self, v: Value, ctx: _Context) -> object:
        if type(v) is not String:
            return _MISS
        text = v.value
        ctx.steps += 1 + len(text)
        return text

    def quick_encode(self, x: object, ctx: _Context) -> object:
        if type(x) is not str or not is_plain(x):
            return _MISS
        ctx.written += len(x) + 2
        return string_unchecked(x)

    def decode(self, v: Value, at: _At) -> object:
        if isinstance(v, String):
            at.step(len(v.value))
            return v.value
        _mismatch("String", v, at)

    def encode(self, x: object, at: _At) -> Value:
        return string_unchecked(self.write_json(x, at))

    def read_json(self, j: Json, at: _At) -> object:
        if isinstance(j, str):
            at.step(len(j))
            return j
        _json_mismatch("String (a string)", j, at)

    def write_json(self, x: object, at: _At) -> str:
        s = _checked_string(x, at)
        at.wrote(quoted_length(s))
        return s


class _Bytes(_Node):
    __slots__ = ()

    def decode(self, v: Value, at: _At) -> object:
        if isinstance(v, Bytes):
            at.step(2 * len(v.data))
            return v.data
        _mismatch("Bytes", v, at)

    def encode(self, x: object, at: _At) -> Value:
        return bytes_unchecked(_checked_bytes(x, at))

    def read_json(self, j: Json, at: _At) -> object:
        if not isinstance(j, str):
            _json_mismatch("Bytes (a string in base64 with padding)", j, at)
        at.step(len(j))
        if (data := from_base64(j)) is None:
            at.fail("expected base64 with padding (RFC 4648 §4)", code="invalid-base64")
        return data

    def write_json(self, x: object, at: _At) -> Json:
        return to_base64(_checked_bytes(x, at))


_TRUE, _FALSE = Variant("True"), Variant("False")
_BOOLS: Final[Mapping[str, object]] = {"True": True, "False": False}


class _Bool(_Node):
    __slots__ = ()
    has_quick = True
    has_quick_encode = True

    def quick(self, v: Value, ctx: _Context) -> object:
        if type(v) is Variant and not v.args:
            ctx.steps += 5
            return _BOOLS.get(v.tag, _MISS)
        return _MISS

    def quick_encode(self, x: object, ctx: _Context) -> object:
        if type(x) is not bool:
            return _MISS
        ctx.written += 4 if x else 5
        return _TRUE if x else _FALSE

    def decode(self, v: Value, at: _At) -> object:
        at.step(4)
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
        if not isinstance(x, bool):
            _invalid("a bool", x, at)
        at.wrote(4 if x else 5)
        return x


_DECIMAL_INTEGER = re.compile(r"-?(?:0|[1-9][0-9]*+)")
_JSON_STRING_INTEGERS = frozenset({"Int", "Int64", "UInt64"})
"""Integer types whose schema-based JSON is a string: many JSON parsers round integers beyond 2^53 (spec §16.3)."""


class _Int(_Node):
    """`Int` (any size) and the sized integers, as `int`. Out of range is an error, never clamped."""

    __slots__ = ("high", "low")
    has_quick = True
    has_quick_encode = True

    def quick(self, v: Value, ctx: _Context) -> object:
        if type(v) is not Number or not INTEGER.fullmatch(text := v.text):
            return _MISS
        ctx.steps += 1 + len(text)
        if self.low is None or self.high is None:
            return to_int(text)
        # A literal longer than the bounds' can't be in range.
        return n if len(text) <= 21 and self.low <= (n := int(text)) <= self.high else _MISS

    def quick_encode(self, x: object, ctx: _Context) -> object:
        if type(x) is not int or x.bit_length() > 64:
            return _MISS
        if self.low is not None and self.high is not None and not self.low <= x <= self.high:
            return _MISS
        text = str(x)
        if len(text) > ctx.limits.max_number_length:
            return _MISS
        ctx.written += len(text)
        return number_unchecked(text)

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
        at.wrote(len(text))
        return text

    def decode(self, v: Value, at: _At) -> object:
        if isinstance(v, Number):
            at.step(len(v.text))
            if (n := self._whole(v.text, at)) is not None:
                return n
        _not_integer(self.expected, v, at)

    def encode(self, x: object, at: _At) -> Value:
        return number_unchecked(self._text(x, at))

    def read_json(self, j: Json, at: _At) -> object:
        at.step(json_characters(j))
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
    has_quick_encode = True

    def quick(self, v: Value, ctx: _Context) -> object:
        if type(v) is not Number:
            return _MISS
        ctx.steps += 1 + len(v.text)
        x = to_float32(v.text) if self.kind == "Float32" else to_float64(v.text)
        return _MISS if x is None else x

    def quick_encode(self, x: object, ctx: _Context) -> object:
        if type(x) is not float or self.kind != "Float64" or not math.isfinite(x) or not ctx.any_float:
            return _MISS
        text = float_text(x, "Float64")
        ctx.written += len(text)
        return number_unchecked(text)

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
        match v:
            case Number(text):
                at.step(len(text))
                return self._from_text(text, at)
            case Variant(tag, ()) if tag in _SPECIAL_FLOATS:
                at.step(len(tag))
                return _SPECIAL_FLOATS[tag]
            case _:
                _mismatch(f"{self.kind} (a number, NaN, Infinity or NegInfinity)", v, at)

    def encode(self, x: object, at: _At) -> Value:
        f = self._rounded(x, at)
        if math.isfinite(f):
            text = float_text(f, self.kind)
            if (issue := number_limit_issue(text, at.ctx.limits)) is not None:
                at.fail(issue[1], code=issue[0])
            at.wrote(len(text))
            return number_unchecked(text)
        special = _NAN if math.isnan(f) else _INFINITY if f > 0 else _NEG_INFINITY
        at.wrote(len(special.tag))
        return special

    def read_json(self, j: Json, at: _At) -> object:
        at.step(json_characters(j))
        match j:
            case JsonNumber(text):
                return self._from_text(text, at)
            case str() if j in _JSON_SPECIAL_FLOATS:
                return _JSON_SPECIAL_FLOATS[j]
            case _:
                _json_mismatch(f'{self.kind} (a number, "NaN", "Infinity" or "-Infinity")', j, at)

    def write_json(self, x: object, at: _At) -> Json:
        v = self.encode(x, at)
        if isinstance(v, Number):
            return JsonNumber(v.text)
        return "NaN" if v is _NAN else "Infinity" if v is _INFINITY else "-Infinity"


class _Decimal(_Node):
    """`Decimal` as the normalized literal text: `"19.90"`, `"1.5e3"` (spec §15)."""

    __slots__ = ()
    has_quick = True

    def quick(self, v: Value, ctx: _Context) -> object:
        if type(v) is not Number:
            return _MISS
        ctx.steps += 1 + len(v.text)
        return v.text

    def decode(self, v: Value, at: _At) -> object:
        if isinstance(v, Number):
            at.step(len(v.text))
            return v.text
        _mismatch("Decimal", v, at)

    def encode(self, x: object, at: _At) -> Value:
        return number_unchecked(self.write_json(x, at))

    def read_json(self, j: Json, at: _At) -> object:
        at.step(json_characters(j))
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
        text = _checked_number(str(x) if isinstance(x, Decimal) else x, at, 'a decimal literal like "19.90"')
        at.wrote(len(text))
        return text


@cache
def _time_rules() -> Mapping[str, CompiledRule]:
    """The rules of std/time's types, from the module's schema, by the rule engine (rules.md §9.6)."""
    rules = parse_std_module(STD_TIME).rules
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

    def quick(self, v: Value, ctx: _Context) -> object:
        if type(v) is Variant and v.tag == self.expected and len(args := v.args) == 1 and type(args[0]) is String:
            text = args[0].value
            steps = self.rule.run(Tagged(self.expected, (text,)))
            if type(steps) is int:
                ctx.steps += 2 + len(self.expected) + len(text) + steps
                return text
        return _MISS

    def _checked(self, text: str, at: _At, child: PathKey | None = None) -> str:
        steps = self.rule.run(Tagged(self.expected, (text,)))
        if isinstance(steps, str):
            # Decoding: text its rule rejects. Encoding: a Python value the type can't write.
            code: ErrorCode = "invalid-time" if at.ctx.decoding else "cannot-encode"
            reason = f'"{quote_for_message(text)}" is not a valid {self.expected}: {steps}'
            at.fail(reason, _NO_KEY if child is None else child, code=code)
        at.step(len(text) + steps)
        return text

    def decode(self, v: Value, at: _At) -> object:
        match v:
            case Variant(tag, (String(text),)) if tag == self.expected:
                at.step(len(tag))
                return self._checked(text, at, 0)
            case _:
                _mismatch(f'{self.expected}("…")', v, at)

    def encode(self, x: object, at: _At) -> Value:
        return variant_unchecked(self.expected, (string_unchecked(self.write_json(x, at)),))

    def read_json(self, j: Json, at: _At) -> object:
        if not isinstance(j, str):
            _json_mismatch(f"{self.expected} (a string)", j, at)
        at.container()  # Date("…")
        return self._checked(j, at)

    def write_json(self, x: object, at: _At) -> str:
        text = self._checked(_checked_string(x, at), at)
        at.container()
        at.wrote(len(self.expected) + 2 + quoted_length(text))
        return text


class _Any(_Node):
    """`Any`: the parsed value, unchanged, in JSON its self-describing form without the envelope (spec §16.2).

    Encoding checks it is a value within the limits.
    """

    __slots__ = ()
    has_quick = True

    # A haus value is given as it is: what is inside it takes no work.

    def quick(self, v: Value, ctx: _Context) -> object:
        ctx.steps += 1
        return v

    def decode(self, v: Value, at: _At) -> object:
        at.step()
        return v

    def encode(self, x: object, at: _At) -> Value:
        return checked_value(x, at)

    def read_json(self, j: Json, at: _At) -> object:
        at.step(sum(map(sum, _count_json(j))))
        depth = (at.record() if isinstance(j, dict) and "_rec" in j else at).depth
        return _read_at(at, lambda: from_self_describing(j, at.ctx.limits, depth))

    def write_json(self, x: object, at: _At) -> Json:
        return self_describing(checked_value(x, at))


_Write = Callable[[object, _At], Any]
"""A node's `encode` or `write_json`, for one part of a container."""


def _each_item(x: object, at: _At, node: _Node, write: _Write, quick: _QuickEncode | None = None) -> list[Any] | Later:
    """`write` applied to each element of a list or tuple, for `node`: after `quick`, if there is one."""
    xs = _sequence(x, at, "a list or tuple", node=node)
    at.container()
    at.wrote(len(xs) + 1 if xs else 2)
    at.enter(x)
    return _write_items(enumerate(xs), [], x, at, write, quick)


def _write_items(
    rest: Iterator[tuple[int, object]],
    out: list[Any],
    x: object,
    at: _At,
    write: _Write,
    quick: _QuickEncode | None,
) -> list[Any] | Later:
    ctx = at.ctx
    for i, y in rest:
        if quick is None or (z := quick(y, ctx)) is _MISS:
            z = write(y, at.child(i))
            if type(z) is Later:
                return _go_on(z, out.append, _write_items, rest, out, x, at, write, quick)
        elif ctx.written > ctx.max_written:
            at.wrote(0)
        out.append(z)
    at.leave(x)
    return out


class _Array(_Around):
    __slots__ = ()
    word = "Array"

    def decode(self, v: Value, at: _At) -> object:
        if at.depth >= _SEGMENT and at.splits():
            return at.later(self.decode, v)
        at.step()
        if not isinstance(v, Array):
            _mismatch(self.expected, v, at, hide=self.holds_secret)
        return self._decode_items(enumerate(v.items), [], at)

    def _decode_items(self, rest: Iterator[tuple[int, Value]], out: list[object], at: _At) -> object:
        item, ctx, child = self.item, at.ctx, at.child
        quick = item.quick if item.has_quick else None
        for i, x in rest:
            if quick is None or (y := quick(x, ctx)) is _MISS:
                y = item.decode(x, child(i))
                if type(y) is Later:
                    return _go_on(y, out.append, self._decode_items, rest, out, at)
            out.append(y)
        if ctx.steps > ctx.max_steps:
            at.over_budget()
        return tuple(out)

    def encode(self, x: object, at: _At) -> _Encoded:
        if at.depth >= _SEGMENT and at.splits():
            return at.later(self.encode, x)
        start = at.ctx.written
        items = _each_item(x, at, self, self.item.encode, _quick_encode(self.item))
        return then(items, lambda items: array_unchecked(tuple(items), at.shape(start)))

    def read_json(self, j: Json, at: _At) -> object:
        if at.depth >= _SEGMENT and at.splits():
            return at.later(self.read_json, j)
        at.step()
        if not isinstance(j, list):
            _json_mismatch(f"{self.expected} (an array)", j, at, hide=self.holds_secret)
        at.container()
        return self._read_items(enumerate(j), [], at)

    def _read_items(self, rest: Iterator[tuple[int, Json]], out: list[object], at: _At) -> object:
        for i, x in rest:
            y = self.item.read_json(x, at.child(i))
            if type(y) is Later:
                return _go_on(y, out.append, self._read_items, rest, out, at)
            out.append(y)
        return tuple(out)

    def write_json(self, x: object, at: _At) -> _Written:
        if at.depth >= _SEGMENT and at.splits():
            return at.later(self.write_json, x)
        return _each_item(x, at, self, self.item.write_json)


def _each_entry(
    x: object, at: _At, node: _Node, write: _Write, quick: _QuickEncode | None = None
) -> dict[str, Any] | Later:
    """`write` applied to each value of a mapping with string keys, for `node`: after `quick`, if there is one."""
    entries = _mapping(x, at, "a mapping", node=node)
    at.container()
    at.wrote(2)
    at.enter(x)
    return _write_entries(iter(entries.items()), {}, x, at, write, quick)


def _write_entries(
    rest: Iterator[tuple[object, object]],
    out: dict[str, Any],
    x: object,
    at: _At,
    write: _Write,
    quick: _QuickEncode | None,
) -> dict[str, Any] | Later:
    ctx = at.ctx
    for k, y in rest:
        key = _checked_string(k, at, "string keys")
        at.wrote(key_length(key) + (2 if out else 1))  # with its colon, and the comma before it
        if quick is None or (z := quick(y, ctx)) is _MISS:
            z = write(y, at.child(key))
            if type(z) is Later:
                return _go_on(z, partial(out.__setitem__, key), _write_entries, rest, out, x, at, write, quick)
        elif ctx.written > ctx.max_written:
            at.wrote(0)
        out[key] = z
    at.leave(x)
    return out


class _Map(_Around):
    """`Map v` as a dict with any string keys."""

    __slots__ = ()
    word = "Map"

    def decode(self, v: Value, at: _At) -> object:
        at = at.record()
        if at.depth >= _SEGMENT and at.splits():
            return at.later(self.decode, v)
        if not isinstance(v, Record):
            _mismatch(f"{self.expected} (a record)", v, at, hide=self.holds_secret)
        at.step(sum(map(len, v.fields)))
        return self._decode_entries(iter(v.fields.items()), {}, at)

    def _decode_entries(self, rest: Iterator[tuple[str, Value]], out: dict[str, object], at: _At) -> object:
        value, ctx, child = self.item, at.ctx, at.child
        quick = value.quick if value.has_quick else None
        for k, x in rest:
            if quick is None or (y := quick(x, ctx)) is _MISS:
                y = value.decode(x, child(k))
                if type(y) is Later:
                    return _go_on(y, partial(out.__setitem__, k), self._decode_entries, rest, out, at)
            out[k] = y
        if ctx.steps > ctx.max_steps:
            at.over_budget()
        return out

    def encode(self, x: object, at: _At) -> _Encoded:
        at = at.record()
        if at.depth >= _SEGMENT and at.splits():
            return at.later(self.encode, x)
        start = at.ctx.written
        entries = _each_entry(x, at, self, self.item.encode, _quick_encode(self.item))
        return then(entries, lambda out: record_unchecked(out, at.shape(start)))

    def read_json(self, j: Json, at: _At) -> object:
        at = at.record()
        if at.depth >= _SEGMENT and at.splits():
            return at.later(self.read_json, j)
        if not isinstance(j, dict):
            _json_mismatch(f"{self.expected} (an object)", j, at, hide=self.holds_secret)
        at.container()
        at.step(json_characters(j))
        return self._read_entries(iter(j.items()), {}, at)

    def _read_entries(self, rest: Iterator[tuple[str, Json]], out: dict[str, object], at: _At) -> object:
        for k, x in rest:
            y = self.item.read_json(x, at.child(k))
            if type(y) is Later:
                return _go_on(y, partial(out.__setitem__, k), self._read_entries, rest, out, at)
            out[k] = y
        return out

    def write_json(self, x: object, at: _At) -> _Written:
        at = at.record()
        if at.depth >= _SEGMENT and at.splits():
            return at.later(self.write_json, x)
        return _each_entry(x, at, self, self.item.write_json)


_NONE = Variant("None")


class _Maybe(_Around):
    """`Maybe a`: `Nothing()` or `Some(value)`.

    In schema-based JSON (spec §16.3) `null` and the value when `a`'s JSON can't be `null`,
    `{"_tag": "None"}` and `{"_tag": "Some", "value": …}` otherwise.
    """

    __slots__ = ("_uses_null",)
    word = "Maybe"

    def __init__(self) -> None:
        super().__init__()
        self._uses_null: bool | None = None
        """Worked out on first use, once every node is made."""

    def uses_null(self) -> bool:
        """Whether its JSON uses `null` (spec §16.3): when its item's can't be `null`, which is so but for a `Maybe`
        that uses it, directly or through `Secret` and names. One that writes its own JSON in place, through Maybes,
        Secrets and names only (`type T = Maybe T`), can't decide on that, and uses `_tag`."""
        # The Maybes that write in each other's place, from this one on.
        chain: list[_Maybe] = []
        numbers: dict[int, int] = {}
        maybe: _Maybe | None = self
        while maybe is not None and maybe._uses_null is None:
            if (first := numbers.get(id(maybe))) is not None:  # those from there on lead back to themselves
                for x in chain[first:]:
                    x._uses_null = False
                del chain[first:]
                break
            numbers[id(maybe)] = len(chain)
            chain.append(maybe)
            node: _Node | None = _null_step(maybe)
            while node is not None and not isinstance(node, _Maybe):
                node = _null_step(node)
            maybe = node
        nullable = maybe is not None and bool(maybe._uses_null)
        for x in reversed(chain):
            nullable = x._uses_null = not nullable
        return bool(self._uses_null)

    def decode(self, v: Value, at: _At) -> object:
        if at.depth >= _SEGMENT and at.splits():
            return at.later(self.decode, v)
        at.step(4)
        match v:
            case Variant("None", ()):
                return Nothing()
            case Variant("Some", (x,)):
                y = self.item.decode(x, at.argument(0))
                return Some(y) if type(y) is not Later else then(y, Some)
            case _:
                expected = f"None | Some({_short(self.item.expected, 40)})"
                cases = {"None": None, "Some": (self.item,)}
                _not_case(expected, v, at, cases, hide=self.holds_secret)

    def _some(self, x: object, at: _At) -> object:
        match x:
            case Nothing():
                at.wrote(4)
                return _NOTHING
            case Some():
                at.wrote(4)
                return cast("Some[object]", x).value
            case _:
                _invalid("a Maybe (Some(value) or Nothing())", x, at, hide=self.holds_secret)

    def encode(self, x: object, at: _At) -> _Encoded:
        if at.depth >= _SEGMENT and at.splits():
            return at.later(self.encode, x)
        start = at.ctx.written
        if (value := self._some(x, at)) is _NOTHING:
            return _NONE
        place = at.argument(0)

        def some(y: Any) -> Value:
            place.written()
            return variant_unchecked("Some", (y,), at.shape(start))

        return then(self.item.encode(value, place), some)

    def read_json(self, j: Json, at: _At) -> object:
        if at.depth >= _SEGMENT and at.splits():
            return at.later(self.read_json, j)
        if self.uses_null():
            if j is None:
                at.step()
                return Nothing()
            return then(self.item.read_json(j, at.argument(None)), Some)
        at.step(json_characters(j))
        if not isinstance(j, dict):
            expected = f'{self.expected} ({{"_tag": "None"}} or {{"_tag": "Some", "value": …}})'
            _json_mismatch(expected, j, at, hide=self.holds_secret)
        match _read_tag(j, '"None" or "Some"', at, hide=self.holds_secret):
            case "None":
                _only(j, (), "None", at)
                return Nothing()
            case "Some":
                _only(j, ("value",), "Some", at)
                return then(self.item.read_json(_member(j, "value", "Some", at), at.argument("value")), Some)
            case _:
                at.fail('expected "_tag": "None" or "Some"', code="unknown-tag")

    def write_json(self, x: object, at: _At) -> _Written:
        if at.depth >= _SEGMENT and at.splits():
            return at.later(self.write_json, x)
        null = self.uses_null()
        if (value := self._some(x, at)) is _NOTHING:
            return None if null else {"_tag": "None"}
        place = at.argument(0)

        def some(j: Json) -> Json:
            place.written()
            return j if null else {"_tag": "Some", "value": j}

        return then(self.item.write_json(value, place), some)


class _Secret(_Around):
    """`Secret a`: decoded into a `Secret`; errors inside give its place and type, never the value. Secrets directly
    inside each other are read and written at once, as they are no levels of nesting."""

    __slots__ = ("_layers",)
    word = "Secret"

    def __init__(self) -> None:
        super().__init__()
        self._layers: tuple[int, _Node] | None = None

    def layers(self) -> tuple[int, _Node]:
        """How many secrets are directly inside each other from this one on (at most 4, spec §14), and the node of
        what the innermost holds."""
        if self._layers is None:
            count, node = 1, self.item
            while isinstance(node, _Secret):
                count, node = count + 1, node.item
            self._layers = count, node
        return self._layers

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

    def _read(self, read: Callable[[Any, _At], object], x: object, at: _At, wrap: Callable[[Any], object]) -> object:
        try:
            y = read(x, at)
        except HausDecodeError:
            pass
        else:
            return wrap(y) if type(y) is not Later else self._hidden(y, wrap, at)
        # Raised after the `except`, so the inner error (which may show the value) isn't its context.
        self._concealed(at)

    def _write(self, write: _Write, x: object, at: _At) -> object:
        try:
            y = write(x, at)
        except HausEncodeError as e:
            if e.code == "text-too-long":  # of the whole value, at its place
                raise
        else:
            return y if type(y) is not Later else self._hidden(y, _same, at)
        self._concealed(at)

    def _hidden(self, inner: Later, wrap: Callable[[Any], object], at: _At) -> Later:
        """`inner`'s result in `wrap`, its errors concealed as `_read` and `_write` conceal those raised at once."""

        def step() -> Step[object]:
            try:
                y = yield inner
            except (HausDecodeError, HausEncodeError) as e:
                if e.code == "text-too-long":
                    raise
            else:
                return wrap(y)
            self._concealed(at)

        return Later(step())

    def _wrapped(self, layers: int) -> Callable[[object], object]:
        def wrap(x: object) -> object:
            for _ in range(layers):
                x = Secret(x)
            return x

        return wrap

    def _opened(self, x: object, at: _At, layers: int) -> object:
        for _ in range(layers):
            x = self._exposed(x, at)
        return x

    def decode(self, v: Value, at: _At) -> object:
        layers, node = self.layers()
        at.step(layers - 1)
        return self._read(node.decode, v, at, self._wrapped(layers))

    def encode(self, x: object, at: _At) -> _Encoded:
        layers, node = self.layers()
        return cast("_Encoded", self._write(node.encode, self._opened(x, at, layers), at))

    def read_json(self, j: Json, at: _At) -> object:
        layers, node = self.layers()
        at.step(layers - 1)
        return self._read(node.read_json, j, at, self._wrapped(layers))

    def write_json(self, x: object, at: _At) -> _Written:
        layers, node = self.layers()
        return cast("_Written", self._write(node.write_json, self._opened(x, at, layers), at))


def _same(x: object) -> object:
    return x


class _Field:
    __slots__ = ("key", "node", "optional", "written")

    def __init__(self, key: str, node: _Node, optional: bool) -> None:
        self.key = key
        self.node = node
        self.optional = optional
        self.written = key_length(key) + 2
        """The characters written for the key, its colon and a comma."""


_Reader = tuple[str, bool, Callable[[Any, "_At"], Any], Callable[[Any, _Context], object] | None]
"""How a record's field is read: its key, whether it is optional, its node's method for the direction, and the node's
`quick` when decoding (both bound)."""
_FieldWriter = tuple[str, bool, Callable[[Any, "_At"], Any], _QuickEncode | None, int]
"""How a record's field is written: its key, whether it is optional, its node's method for the direction, the node's
`quick_encode` when encoding (both bound), and `_Field.written`."""
_E = TypeVar("_E", _Reader, _FieldWriter)


class _Record(_Node):
    """`{ … }` as a dict. A missing optional field stays missing: never `None` (spec §1)."""

    __slots__ = ("__dict__", "closed", "fields")

    def __init__(self, closed: bool) -> None:
        super().__init__("closed record" if closed else "record")
        self.closed = closed

    def fill(self, fields: tuple[_Field, ...]) -> None:
        """Sets its fields, once every node is made."""
        self.fields = fields

    def parts(self) -> Iterable[_Node]:
        return (f.node for f in self.fields)

    @cached_property
    def numbers(self) -> Mapping[str, int]:
        """The place of each field in the type, by its key."""
        return {f.key: i for i, f in enumerate(self.fields)}

    @cached_property
    def required(self) -> int:
        return sum(not f.optional for f in self.fields)

    # The loops call the fields' methods directly, bound once for each direction when it is first used.

    @cached_property
    def decoders(self) -> Sequence[_Reader]:
        return [(f.key, f.optional, f.node.decode, f.node.quick if f.node.has_quick else None) for f in self.fields]

    @cached_property
    def encoders(self) -> Sequence[_FieldWriter]:
        return [(f.key, f.optional, f.node.encode, _quick_encode(f.node), f.written) for f in self.fields]

    @cached_property
    def json_readers(self) -> Sequence[_Reader]:
        return [(f.key, f.optional, f.node.read_json, None) for f in self.fields]

    @cached_property
    def json_writers(self) -> Sequence[_FieldWriter]:
        return [(f.key, f.optional, f.node.write_json, None, f.written) for f in self.fields]

    def looked_at(self, given: Mapping[Any, object], fields: Sequence[_E]) -> Sequence[_E]:
        """The fields of the type to look at for a record with the keys of `given`, in the type's order: all of them,
        or, where the type lists many more than there are, those that are there. So a record costs what is in it,
        not what its type lists (spec §15). All too where a required one is missing, for the loop to say which."""
        if len(fields) <= 2 * len(given) + 16:
            return fields
        numbers = self.numbers
        found = [fields[i] for i in sorted(numbers[k] for k in given if k in numbers)]
        return found if sum(not f[1] for f in found) == self.required else fields

    def decode(self, v: Value, at: _At) -> object:
        at = at.record()
        if at.depth >= _SEGMENT and at.splits():
            return at.later(self.decode, v)
        if not isinstance(v, Record):
            _mismatch("a record", v, at, hide=self.holds_secret)
        fields = v.fields
        at.step(sum(map(len, fields)))
        return self.read_fields(fields, at, iter(self.looked_at(fields, self.decoders)), {})

    def read_fields(
        self, fields: Mapping[str, object], at: _At, rest: Iterator[_Reader], out: dict[str, object]
    ) -> object:
        """The listed fields of `fields` (haus values or JSON members), each read with its type, into `out`."""
        ctx, child = at.ctx, at.child
        for key, optional, read, quick in rest:
            if key in fields:
                x = fields[key]
                if quick is None or (y := quick(x, ctx)) is _MISS:
                    y = read(x, child(key))
                    if type(y) is Later:
                        return _go_on(y, partial(out.__setitem__, key), self.read_fields, fields, at, rest, out)
                out[key] = y
            elif not optional:
                shown = quote_for_message(key)
                at.fail(f"missing field '{shown}'", code="missing-field", expected=f"the field '{shown}'")
        if ctx.steps > ctx.max_steps:
            at.over_budget()
        if self.closed and len(out) < len(fields):
            for k in fields:
                if k not in self.numbers:
                    at.fail(f"unexpected field '{_short(k)}' (the record is closed)", k, code="unknown-field")
        return out

    def encode(self, x: object, at: _At) -> _Encoded:
        at = at.record()
        if at.depth >= _SEGMENT and at.splits():
            return at.later(self.encode, x)
        start = at.ctx.written
        fields = self.write_fields(x, at, self.encoders)
        return then(fields, lambda out: record_unchecked(out, at.shape(start)))

    def write_fields(self, x: object, at: _At, writers: Sequence[_FieldWriter]) -> dict[str, Any] | Later:
        """The fields of a Python mapping, each written with its type: haus values or JSON."""
        given = _mapping(x, at, "a mapping of fields", node=self)
        at.container()
        at.wrote(2)
        at.enter(x)
        return self._write_fields(x, given, at, iter(self.looked_at(given, writers)), {})

    def _write_fields(
        self, x: object, given: Mapping[object, object], at: _At, rest: Iterator[_FieldWriter], out: dict[str, Any]
    ) -> dict[str, Any] | Later:
        ctx, child = at.ctx, at.child
        for key, optional, write, quick, written in rest:
            if key in given:
                ctx.written += written if out else written - 1
                y = _MISS if quick is None else quick(given[key], ctx)
                if ctx.written > ctx.max_written:
                    at.wrote(0)
                if y is _MISS:
                    y = write(given[key], child(key))
                    if type(y) is Later:
                        return _go_on(y, partial(out.__setitem__, key), self._write_fields, x, given, at, rest, out)
                out[key] = y
            elif not optional:
                at.fail(f"missing field '{quote_for_message(key)}'")
        if self.closed and len(out) < len(given):
            for k in given:
                if k not in self.numbers:
                    # A key that is no string is no field.
                    code: ErrorCode = "unknown-field" if isinstance(k, str) else "cannot-encode"
                    at.fail(f"unexpected field '{_short(str(k))}' (the record is closed)", k, code=code)
        at.leave(x)
        return out

    def read_json(self, j: Json, at: _At) -> object:
        at = at.record()
        if at.depth >= _SEGMENT and at.splits():
            return at.later(self.read_json, j)
        if not isinstance(j, dict):
            _json_mismatch("a record (an object)", j, at, hide=self.holds_secret)
        at.container()
        at.step(json_characters(j))
        return self.read_fields(j, at, iter(self.looked_at(j, self.json_readers)), {})

    def write_json(self, x: object, at: _At) -> _Written:
        at = at.record()
        if at.depth >= _SEGMENT and at.splits():
            return at.later(self.write_json, x)
        return self.write_fields(x, at, self.json_writers)


class _RecordCase:
    """The payload of a record case (spec §15): a record, inline or by name.

    By name (`Circle Disc`), `node` is the named type's node: the codecs around the record are
    applied here, so the case's data is that of `Circle { … }` whatever the host type.
    The direction (decoding, JSON, …) is given as the record's entries for it: `_Record.decoders`.
    """

    __slots__ = ("_chain", "node")

    def __init__(self, node: _Node) -> None:
        self.node = node
        self._chain: tuple[tuple[_Coded, ...], _Record] | None = None

    def chain(self) -> tuple[tuple[_Coded, ...], _Record]:
        """The codecs around the record, outermost first, and the record (once every node is made)."""
        if self._chain is None:
            coded: list[_Coded] = []
            node = self.node
            while not isinstance(node, _Record):
                if isinstance(node, _Coded):
                    coded.append(node)
                    node = node.inner
                else:
                    raise AssertionError(f"a record case of {node.expected}")
            self._chain = (tuple(coded), node)
        return self._chain

    @property
    def record(self) -> _Record:
        return self.chain()[1]

    def read_fields(
        self, fields: Mapping[str, object], at: _At, readers: Callable[[_Record], Sequence[_Reader]]
    ) -> object:
        coded, record = self.chain()
        x = record.read_fields(fields, at, iter(record.looked_at(fields, readers(record))), {})
        return then(x, lambda x: _decoded(reversed(coded), x, at)) if coded else x

    def write_fields(
        self, x: object, at: _At, writers: Callable[[_Record], Sequence[_FieldWriter]]
    ) -> dict[str, Any] | Later:
        coded, record = self.chain()
        for c in coded:
            x = c.encoded(x, at)
        return record.write_fields(x, at, writers(record))


def _decoders(r: _Record) -> Sequence[_Reader]:
    return r.decoders


def _encoders(r: _Record) -> Sequence[_FieldWriter]:
    return r.encoders


def _json_readers(r: _Record) -> Sequence[_Reader]:
    return r.json_readers


def _json_writers(r: _Record) -> Sequence[_FieldWriter]:
    return r.json_writers


_CasePayload = _RecordCase | tuple[_Node, ...] | None


class _Variant(_Node):
    """`< … >`: a listed case is a `Tagged`; another tag is an `Unknown` in an open variant.

    In schema-based JSON (spec §16.3) a closed variant whose cases have no payload is the tag as a
    string; any other is an object with the tag as `"_tag"`.
    """

    __slots__ = ("as_string", "cases", "open", "tags")

    def __init__(self, tags: Sequence[str], open: bool) -> None:
        self.tags = _tag_list(tags)
        super().__init__(f"< {self.tags}{' | _' if open and tags else ''} >")
        self.open = open

    def fill(self, cases: dict[str, _CasePayload]) -> None:
        """Sets its cases, once every node is made."""
        # Dispatch is one lookup on the tag: never "try each case" (spec §9.8).
        self.cases = cases
        self.as_string = not self.open and all(p is None for p in cases.values())

    def parts(self) -> Iterable[_Node | tuple[_Node, ...]]:
        for payload in self.cases.values():
            if payload:
                yield payload.node if isinstance(payload, _RecordCase) else payload

    def _unknown_tag(self, tag: str, at: _At) -> Never:
        expected = f"one of {self.tags}"
        if self.holds_secret:
            at.fail(f"expected {expected}, found a variant", code="unknown-tag", expected=expected, found="a variant")
        found = _short(tag)
        at.fail(f"unknown tag '{found}', {expected}", code="unknown-tag", expected=expected, found=found)

    def _wrong_payload(self, tag: str, shape: str, found: str, at: _At) -> Never:
        """A listed tag with another payload than its case takes. Where the type holds a secret, only that is said: a
        tag can be a secret whose wrapper is forgotten."""
        if self.holds_secret:
            at.fail("a variant with the wrong payload for its tag", code="wrong-payload", found="a variant")
        at.fail(
            f"'{quote_for_message(tag)}' takes {shape}, found {found}",
            code="wrong-payload",
            hint=_payload_hint(tag, self.cases[tag]),
            expected=shape,
            found=found,
        )

    def decode(self, v: Value, at: _At) -> object:
        if at.depth >= _SEGMENT and at.splits():
            return at.later(self.decode, v)
        if not isinstance(v, Variant):
            _mismatch("a variant" if not self.cases else self.expected, v, at, hide=self.holds_secret)
        tag, args = v.tag, v.args
        at.step(len(tag))
        if tag not in self.cases:
            if self.open:
                return Unknown(v)
            self._unknown_tag(tag, at)
        payload = self.cases[tag]
        if payload is None:
            if args:
                self._wrong_payload(tag, "no payload", f"{len(args)} argument(s)", at)
            return Tagged(tag)
        if isinstance(payload, _RecordCase):
            # One argument that is a record, inline or by name; `Circle(1.5)` and `Wrap(1)` are the
            # wrong payload, at the variant (spec §15).
            if len(args) != 1:
                self._wrong_payload(tag, "one argument, a record", f"{len(args)} argument(s)", at)
            if not isinstance(args[0], Record):
                self._wrong_payload(tag, "one argument, a record", _describe(args[0]), at)
            at.step(sum(map(len, args[0].fields)))
            return _tagged_record(tag, payload.read_fields(args[0].fields, at, _decoders))
        if len(args) != len(payload):
            self._wrong_payload(tag, f"{len(payload)} argument(s)", f"{len(args)} argument(s)", at)
        if len(args) == 1:
            return then(payload[0].decode(args[0], at.argument(0)), lambda x: Tagged(tag, (x,)))
        arguments = zip(range(len(args)), args, [node.decode for node in payload], strict=True)
        return then(_each_argument(arguments, [], at), partial(_tagged, tag))

    def _unknown(self, raw: object, at: _At) -> Variant:
        """The raw value of an `Unknown` to write: a variant this type doesn't list, within the limits."""
        if not self.open:
            at.fail(f"an unknown value, but the variant is closed (one of {self.tags})")
        if not isinstance(raw, Variant):
            _invalid("a Variant in the Unknown", raw, at, hide=self.holds_secret)
        if raw.tag in self.cases:
            at.fail(f"an Unknown with the listed tag '{_short(raw.tag)}': write it as Tagged")
        checked_value(raw, at)
        return raw

    def _tagged(self, x: object, at: _At) -> tuple[str, object, _CasePayload]:
        """A `Tagged` to write: its tag, payload and case."""
        if not isinstance(x, Tagged):
            _invalid("a Tagged" + (" or an Unknown" if self.open else ""), x, at, hide=self.holds_secret)
        tag, given = x.tag, cast("object", x.payload)
        if tag not in self.cases:
            _invalid(f"one of {self.tags}", tag, at, hide=self.holds_secret)
        case = self.cases[tag]
        if case is None and given != ():
            _invalid(f"no payload for {quote_for_message(tag)}", given, at, hide=self.holds_secret)
        at.wrote(len(tag))
        return tag, given, case

    def _arguments(self, tag: str, given: object, case: tuple[_Node, ...], at: _At) -> Sequence[object]:
        expected = f"a tuple of {len(case)} argument(s) for {quote_for_message(tag)}"
        args = _sequence(given, at, expected, node=self)
        if len(args) != len(case):
            _invalid(expected, given, at, hide=self.holds_secret)
        at.container()
        if len(args) > 1:
            at.wrote(len(args) + 1)
        return args

    def encode(self, x: object, at: _At) -> _Encoded:
        if at.depth >= _SEGMENT and at.splits():
            return at.later(self.encode, x)
        if isinstance(x, Unknown):
            return self._unknown(cast("object", x.value), at)
        start = at.ctx.written
        tag, given, case = self._tagged(x, at)
        if case is None:
            return tag_unchecked(tag)
        if isinstance(case, _RecordCase):
            fields = case.write_fields(given, at, _encoders)

            def record(out: dict[str, Value]) -> Value:
                shape = at.shape(start)
                return variant_unchecked(tag, (record_unchecked(out, shape),), shape)

            return then(fields, record)
        args = self._arguments(tag, given, case, at)
        at.enter(given)

        def written(out: Iterable[Value]) -> Value:
            at.leave(given)
            return variant_unchecked(tag, tuple(out), at.shape(start))

        if len(case) == 1:
            place = at.argument(0)

            def only(y: Any) -> Value:
                place.written()
                return written((y,))

            return then(case[0].encode(args[0], place), only)
        arguments = zip(range(len(args)), args, [node.encode for node in case], strict=True)
        return then(_each_argument(arguments, [], at), written)

    def read_json(self, j: Json, at: _At) -> object:
        if at.depth >= _SEGMENT and at.splits():
            return at.later(self.read_json, j)
        at.step(json_characters(j))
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
            return Tagged(j)
        if not isinstance(j, dict):
            _json_mismatch(f'an object with "_tag" ({self.tags})', j, at, hide=self.holds_secret)
        tag = _read_tag(j, self.tags, at, hide=self.holds_secret)
        if tag not in self.cases:
            if not self.open:
                self._unknown_tag(tag, at)
            at.step(sum(map(sum, _count_json(j))))
            return Unknown(self._read_unknown(tag, j, at))
        case = self.cases[tag]
        if case is None:
            _only(j, (), tag, at)
            return Tagged(tag)
        if isinstance(case, _RecordCase):
            _check_payload_keys(case, at)
            at.container()
            fields = {k: x for k, x in j.items() if k != "_tag"}
            return _tagged_record(tag, case.read_fields(fields, at, _json_readers))
        if len(case) == 1:
            _only(j, ("value",), tag, at)
            value = case[0].read_json(_member(j, "value", tag, at), at.argument("value"))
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
            return tag_unchecked(tag)
        if len(j) == 2 and "_args" in j:
            args = j["_args"]
            return _read_at(at, lambda: self_describing_arguments(tag, args, at.ctx.limits, at.depth))
        members: dict[str, Json] = {k: x for k, x in j.items() if k != "_tag"}
        # `Tag { … }` is one level, as in the parser.
        payload = _read_at(at, lambda: imported(members, at.ctx.limits, at.depth))
        return variant_unchecked(tag, (payload,))

    def write_json(self, x: object, at: _At) -> _Written:
        if at.depth >= _SEGMENT and at.splits():
            return at.later(self.write_json, x)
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
        at.enter(given)

        def written(name: str, j: Json) -> Json:
            at.leave(given)
            return {"_tag": tag, name: j}

        if len(case) == 1:
            place = at.argument(0)

            def only(j: Json) -> Json:
                place.written()
                return written("value", j)

            return then(case[0].write_json(args[0], place), only)
        arguments = zip(range(len(args)), args, [node.write_json for node in case], strict=True)
        return then(_each_argument(arguments, [], at), partial(written, "values"))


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
        if key in case.record.numbers:
            reason = f'a record payload with a field named "{key}" has no schema-based JSON form (spec §16.3)'
            at.fail(reason, code="no-json-form")


def _read_tag(j: dict[str, Json], expected: str, at: _At, *, hide: bool = False) -> str:
    """The `"_tag"` of a tagged object (spec §16.3): a string that is a tag (§4), else `invalid-tag`, at the object.
    `hide` as in `_mismatch`."""
    if "_tag" not in j:
        at.fail(f'expected a member "_tag" ({expected})', code="missing-member", expected='"_tag"')
    tag = j["_tag"]
    if not isinstance(tag, str) or not TAG.fullmatch(tag):
        found = describe_kind(tag) if hide else describe(tag)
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


def _types(types: Iterable[str], count: int) -> str:
    """The first ten of `count` type descriptions, each shortened (spec §9.8)."""
    shown = ", ".join(map(quote_for_message, islice(types, 10)))
    return shown if count <= 10 else f"{shown}, … ({count})"


def _payload_hint(tag: str, payload: _CasePayload) -> str:
    """The hint of a `wrong-payload`: what the case of `tag` takes, and how to write it."""
    t = _short(tag)
    if payload is None:
        return f"{t} takes no payload: write `{t}`."
    if isinstance(payload, _RecordCase):
        listed = payload.record.fields
        fields = _types((f"{f.key}{'?' if f.optional else ''}: {f.node.expected}" for f in listed), len(listed))
        return (
            f"{t} takes one argument, a record {{ {fields} }}: write `{t} {{ … }}`."
            if fields
            else (f"{t} takes one argument, a record: write `{t} {{ … }}`.")
        )
    n = len(payload)
    holes = ", ".join("…" for _ in payload) if n <= 10 else "…"
    return (
        f"{t} takes {n} argument{'' if n == 1 else 's'} ({_types((p.expected for p in payload), n)}):"
        f" write `{t}({holes})`."
    )


class _Coded(_Named):
    """A codec around a named type's own node (spec §13.4): after it when decoding, before it when encoding."""

    __slots__ = ("codec", "id")

    def __init__(self, inner: _Node, codec: Codec[Any], id: str) -> None:
        super().__init__(inner)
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
        try:
            return self.codec.encode(x)
        except (ValueError, TypeError, OverflowError, ArithmeticError) as e:
            reason = _short(str(e), 100)
        at.fail(f"the codec for {self.id} can't encode it: {reason}")

    def coded(self) -> tuple[list[_Coded], _Node]:
        """The codecs directly around each other from this one on (one for each of a chain of names), and the node
        inside them all."""
        chain: list[_Coded] = []
        node: _Node = self
        while isinstance(node, _Coded):
            chain.append(node)
            node = node.inner
        return chain, node

    def decode(self, v: Value, at: _At) -> object:
        chain, node = self.coded()
        return then(node.decode(v, at), lambda x: _decoded(reversed(chain), x, at))

    def encode(self, x: object, at: _At) -> _Encoded:
        chain, node = self.coded()
        for c in chain:
            x = c.encoded(x, at)
        return node.encode(x, at)

    def read_json(self, j: Json, at: _At) -> object:
        chain, node = self.coded()
        return then(node.read_json(j, at), lambda x: _decoded(reversed(chain), x, at))

    def write_json(self, x: object, at: _At) -> _Written:
        chain, node = self.coded()
        for c in chain:
            x = c.encoded(x, at)
        return node.write_json(x, at)


def _decoded(codecs: Iterable[_Coded], x: object, at: _At) -> object:
    for c in codecs:
        x = c.decoded(x, at)
    return x


class _Checked(_Named):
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

    __slots__ = ("id", "plain", "rule")

    def __init__(self, inner: _Node, id: str, rule: CompiledRule, plain: _Node | None) -> None:
        super().__init__(inner)
        self.id = id
        self.rule = rule
        self.plain = plain

    def checked(self, x: object, at: _At) -> None:
        result = self.rule.run(x)
        if isinstance(result, int):
            at.took(result)
        elif at.ctx.decoding:
            at.fail(result, code="rule-rejected", type_id=self.id)
        else:
            at.fail(f"{self.id} rejects it: {result}", code="cannot-encode")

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
        if not isinstance(j, str):
            _json_mismatch("Uuid (a string)", j, at)
        at.container()  # Uuid("…")
        at.step(len(j))
        tagged = Tagged("Uuid", (j,))
        self.checked(tagged, at)
        return tagged

    def write_json(self, x: object, at: _At) -> _Written:
        match x:
            case Tagged("Uuid", (str() as text,)):
                _checked_string(text, at)
                self.checked(x, at)
                at.container()
                at.wrote(6 + quoted_length(text))  # Uuid("…")
                return text
            case _:
                _invalid('Tagged("Uuid", (str,))', x, at)


class _StdUuid(_Named):
    """`std/uuid#Uuid` as stdlib `uuid.UUID` (spec §13.4): lossless, lowercase on encode."""

    __slots__ = ()

    @staticmethod
    def _from_tagged(tagged: object) -> UUID:
        assert isinstance(tagged, Tagged) and isinstance(tagged.payload, tuple) and len(tagged.payload) == 1
        text = tagged.payload[0]
        assert isinstance(text, str)
        return UUID(text)

    @staticmethod
    def _to_tagged(x: object, at: _At) -> Tagged:
        if not isinstance(x, UUID):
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
        case _Named():
            return node.inner
        case _:
            return None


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
    """Builds the nodes of resolved types, each once. Every node is made before what is inside it (`todo`), so a type
    may lead back to itself, and a chain of types of any length takes none of Python's stack."""

    def __init__(
        self,
        codecs: Mapping[str, Codec[Any]],
        rules: Mapping[str, CompiledRule] | None,
        step: Callable[[int], object],
        *,
        _for_rules: bool = False,
    ) -> None:
        self.codecs = codecs
        self.rules: Mapping[str, CompiledRule] = rules or {}
        """The rules of the schema's types (rules.md), by type id."""
        self.step = step
        """Counts the work (spec §14, "A meter for loading")."""
        self._for_rules = _for_rules
        self._plain: Builder | None = None
        self.named: dict[_Instance, _Node] = {}
        self.used: set[str] = set()
        """The ids of the codecs applied."""
        self.nodes: dict[int, tuple[Type, _Node]] = {}
        """The node of each type object, by its id (the object kept, so the id stays its own)."""
        self.fields: dict[int, _Field] = {}
        """The field of each field of a record type, by its id."""
        self.arguments: dict[int, tuple[_Node, ...]] = {}
        """The nodes of each case's arguments, by the id of the payload: the copies of a case share them."""
        self.todo: list[tuple[Type, _Node]] = []
        """The nodes whose parts aren't set yet."""
        self.secrets = False
        """A `Secret` is among the nodes."""

    def finish(self) -> None:
        """Once every type is built: finds the types that hold a secret, from the secrets outwards."""
        if self._plain is not None:
            self._plain.finish()
        if not self.secrets:
            return
        around: dict[int, list[_Node | tuple[_Node, ...]]] = {}
        todo: list[_Node | tuple[_Node, ...]] = []
        every = {id(n): n for n in (*(node for _, node in self.nodes.values()), *self.named.values())}
        for node in every.values():
            if isinstance(node, _Secret):
                todo.append(node)
            # Between two names there can be nodes that neither table has: a rule in a codec.
            while True:
                self.step(1)
                for part in node.parts():
                    self.step(1)
                    # The arguments of a case, which its copies share, are gone through for the first that has them.
                    if isinstance(part, tuple) and id(part) not in around:
                        for x in part:
                            around.setdefault(id(x), []).append(part)
                    around.setdefault(id(part), []).append(node)
                if not isinstance(node, _Named) or id(node.inner) in every:
                    break
                node = node.inner
        while todo:
            part = todo.pop()
            if not isinstance(part, tuple):
                part.holds_secret = True
            todo += around.pop(id(part), ())

    def build(self, inst: _Instance) -> _Node:
        """The node of a named type, whole."""
        node = self.ref(inst)
        while self.todo:
            self.fill(*self.todo.pop())
        return node

    def ref(self, inst: _Instance) -> _Node:
        """The node of a named type: that of the type it stands for, in the rules and codecs of the names on the
        way."""
        chain: list[_Instance] = []
        while (node := self.named.get(inst)) is None:
            chain.append(inst)
            if not isinstance(inst.body, RefType):
                node = self.node(inst.body)
                break
            inst = inst.body.instance
        for x in reversed(chain):
            if not x.args:
                node = self.ruled(node, x)
                if x.definition.id == "std/uuid#Uuid" and x.definition.id in self.rules and not self._for_rules:
                    node = _StdUuid(node)
                node = self.coded(node, x.definition.id)
            self.named[x] = node
        return node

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
            self._plain = Builder({}, self.rules, self.step, _for_rules=True)
        return self._plain

    def ruled(self, node: _Node, inst: _Instance) -> _Node:
        """`node` with its type's rule, if it has one: before the type's codec (rules.md §9.1)."""
        id = inst.definition.id
        if (rule := self.rules.get(id)) is None:
            return node
        plain = None if not self.codecs else self.plain().build(inst)
        if id == "std/uuid#Uuid":
            return _StdUuidJson(node, id, rule, plain)
        return _Checked(node, id, rule, plain)

    def node(self, t: Type) -> _Node:
        """The node of a type, its parts set later if it has some."""
        if isinstance(t, RefType):
            return self.ref(t.instance)
        if (known := self.nodes.get(id(t))) is None:
            known = self.nodes[id(t)] = t, self.make(t)
        return known[1]

    def make(self, t: Type) -> _Node:
        node: _Node
        match t:
            case BuiltinType(name):
                return self.coded(_BUILTINS[name], f"prelude#{name}")
            case StdType(name):
                return self.coded(_StdTime(name), f"{STD_TIME}#{name}")
            case ArrayType():
                node = _Array()
            case MapType():
                node = _Map()
            case MaybeType():
                node = _Maybe()
            case SecretType():
                node = _Secret()
                self.secrets = True
            case RecordType(closed=closed):
                node = _Record(closed)
            case VariantType(cases, open_):
                node = _Variant([c.tag for c in cases], open_)
            case RefType(inst):
                return self.ref(inst)
        self.todo.append((t, node))
        return node

    def fill(self, t: Type, node: _Node) -> None:
        self.step(1)
        match t:
            case ArrayType(item) | MapType(item) | MaybeType(item) | SecretType(item):
                assert isinstance(node, _Around)
                node.item = self.node(item)
            case RecordType(fields):
                assert isinstance(node, _Record)
                self.step(len(fields))
                node.fill(tuple(map(self.field, fields)))
            case VariantType(cases):
                assert isinstance(node, _Variant)
                self.step(len(cases))
                node.fill({c.tag: self.payload(c.payload) for c in cases})
            case _:
                pass

    def field(self, f: Field) -> _Field:
        """A field, one for all the records that spreads copy it to."""
        if (known := self.fields.get(id(f))) is None:
            known = self.fields[id(f)] = _Field(f.key, self.node(f.type), f.optional)
        return known

    def payload(self, p: Payload) -> _CasePayload:
        match p:
            case NoPayload():
                return None
            case RecordPayload(record):
                return _RecordCase(self.node(record))
            case PositionalPayload(items):
                if p.record is not None:  # a record case by name: the named type's node, with its codecs (spec §15)
                    return _RecordCase(self.node(items[0]))
                if (known := self.arguments.get(id(p))) is None:
                    self.step(len(items))
                    known = self.arguments[id(p)] = tuple(map(self.node, items))
                return known


# ── the native core's plan (python/native/src/schema.rs) ─────


def _plan_nodes(root: _Node) -> list[tuple[object, ...]]:
    """The nodes a type reaches, as the native core takes them: one tuple per node, the root's first,
    children by index. Raises `_Unplanned` if one of them is a
    codec (an application's code, which only the pure code runs) or a node the native core doesn't know."""
    index: dict[int, int] = {}
    order: list[_Node] = []
    # The arguments of a case, one tuple for all its copies: the native core reads it once, too.
    arguments: dict[int, tuple[int, ...]] = {}

    def at(n: _Node) -> int:
        if (i := index.get(id(n))) is None:
            i = index[id(n)] = len(order)
            order.append(n)
        return i

    def case(tag: str, payload: _CasePayload) -> tuple[object, ...]:
        if payload is None:
            return (tag, 0, None)
        if isinstance(payload, _RecordCase):
            node = payload.node
            if type(node) is not _Record:
                raise _Unplanned  # a codec around the record: `chain` applies it
            return (tag, 1, at(node))
        if (known := arguments.get(id(payload))) is None:
            known = arguments[id(payload)] = tuple(at(x) for x in payload)
        return (tag, 2, known)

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
            out.append(("time", n.expected, n.rule.run))
        elif kind is _Array or kind is _Maybe or kind is _Secret:
            n = cast("_Array | _Maybe | _Secret", n)
            out.append((kind.__name__[1:].lower(), at(n.item)))
        elif kind is _Map:
            out.append(("map", at(cast("_Map", n).item)))
        elif kind is _Record:
            n = cast("_Record", n)
            out.append(("record", n.closed, tuple((f.key, at(f.node), f.optional) for f in n.fields)))
        elif kind is _Variant:
            n = cast("_Variant", n)
            out.append(("variant", n.open, tuple(case(t, p) for t, p in n.cases.items())))
        elif kind in (_Checked, _StdUuidJson) and cast("_Checked", n).plain is None:
            n = cast("_Checked", n)
            out.append(("checked", at(n.inner), n.rule.run))
        elif kind is _StdUuid:
            n = cast("_StdUuid", n)
            out.append(("uuid", at(n.inner)))
        else:
            raise _Unplanned  # a codec (`_Coded`, and a rule's `plain` node beside one)
    return out


class _Unplanned(Exception):
    """A type the native core doesn't decode."""


def _native_plan(node: _Node, core: _accel.NativeCore) -> object | None:
    """The native core's plan of the type `node` is the root of, made once; None if it has none."""
    plan = node.native_plan
    if plan is _UNPLANNED:
        try:
            plan = core.schema_plan(_plan_nodes(node))
        except _Unplanned:
            plan = None
        node.native_plan = plan
    return plan


def native_parse(node: _Node, text: str, limits: Limits) -> object:
    """`SchemaType.parse` by the native core: the decoded value, or `_MISS` where the pure code parses and
    decodes (and raises its error)."""
    if (
        (core := _accel.native) is None
        or type(text) is not str
        or (args := native_limits(limits)) is None
        or (plan := _native_plan(node, core)) is None
    ):
        return _MISS
    try:
        result = core.schema_parse(plan, text, *args)
    except RecursionError:  # in a rule's check, which is Python: the pure code says what is wrong
        return _MISS
    return _MISS if result is None else result


# ── entry points ─────────────────────────────────────────────


_COUNTED: Final = 64
"""The values that `_count_values` and `_count_json` count at a time."""


def _count_values(root: Value) -> Iterator[tuple[int, int]]:
    """The values in a tree, each place a shared part is in counted, and their characters: those of strings, numbers,
    tags and keys, and the hex digits of bytes (spec §15, "The cost of decoding"). Some at a time, for their sum."""
    room = recorded(root)[1]
    """The most parts there can be, as each takes a character at least when it is written: the count of a value that was
    changed to contain itself ends there."""
    todo: list[Value] = [root]
    while todo and room >= 0:
        block = todo[-_COUNTED:]
        del todo[-_COUNTED:]
        before, characters = len(todo), 0
        for v in block:
            if type(v) is String:
                characters += len(v.value)
            elif type(v) is Number:
                characters += len(v.text)
            elif type(v) is Record:
                characters += sum(map(len, v.fields))
                todo += v.fields.values()
            elif type(v) is Array:
                todo += v.items
            elif type(v) is Variant:
                characters += len(v.tag)
                todo += v.args
            elif type(v) is Bytes:
                characters += 2 * len(v.data)
        room -= len(todo) - before
        yield len(block), characters


@needs_room(NO_ROOM_TO_DECODE)
def decode(node: _Node, value: Value, limits: Limits, key: PathKey | None = None) -> object:
    if (
        (core := _accel.native) is not None
        and native_limits(limits) is not None
        and (plan := _native_plan(node, core)) is not None
        and (result := core.schema_decode(plan, value, limits.max_depth)) is not None
    ):
        return result
    at = _At(_Context(limits, count=_count_values(value)), None, key, 0)
    # A value may be deeper than these limits allow: built or read with others.
    if depth_at_most(value) > limits.max_depth and measured(value)[0] > limits.max_depth:
        at.fail(f"value nested deeper than {limits.max_depth} levels", code="nesting-too-deep")
    return run(node.decode(value, at))


@needs_room(NO_ROOM_TO_WRITE)
def encode(
    node: _Node, x: object, limits: Limits, key: PathKey | None = None, *, reveal_secrets: bool = False
) -> Value:
    ctx = _Context(limits, reveal_secrets=reveal_secrets)
    value: Value = run(node.encode(x, _At(ctx, None, key, 0)))
    return value


def json_characters(j: Json) -> int:
    """The characters of a JSON value's own, without those of its parts: of a string, a number or member names."""
    if isinstance(j, str):
        return len(j)
    if isinstance(j, JsonNumber):
        return len(j.text)
    return sum(map(len, j)) if isinstance(j, dict) else 0


def _count_json(root: Json) -> Iterator[tuple[int, int]]:
    """The values in a JSON tree, and their characters: some at a time, for their sum."""
    todo: list[Json] = [root]
    while todo:
        block = todo[-_COUNTED:]
        del todo[-_COUNTED:]
        for j in block:
            if isinstance(j, list):
                todo += j
            elif isinstance(j, dict):
                todo += j.values()
        yield len(block), sum(map(json_characters, block))


@needs_room(NO_ROOM_TO_DECODE)
def from_schema_json(node: _Node, j: Json, limits: Limits, key: PathKey | None = None) -> object:
    """A type's schema-based JSON (spec §16.3) as its Python value."""
    ctx = _Context(limits, count=_count_json(j), json=True)
    return run(node.read_json(j, _At(ctx, None, key, 0)))


@needs_room(NO_ROOM_TO_WRITE)
def to_schema_json(
    node: _Node, x: object, limits: Limits, key: PathKey | None = None, *, reveal_secrets: bool = False
) -> Json:
    """A Python value of a type as its schema-based JSON (spec §16.3)."""
    ctx = _Context(limits, json=True, reveal_secrets=reveal_secrets)
    j: Json = run(node.write_json(x, _At(ctx, None, key, 0)))
    return j
