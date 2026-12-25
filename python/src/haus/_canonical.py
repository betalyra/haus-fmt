"""The canonical form, equality and hashing (spec §12): one exact text per
value, the same in every binding. Equal values (§2) have identical canonical
forms, so `hash` is the same whatever the layout, comments, key order or
spelling of the document the value came from.

    >>> import haus
    >>> haus.canonical(haus.parse('Order { total: 19.90, id: 0xFF, "x-y": 1e+5 }'))
    'Order{id:255,total:19.90,"x-y":1e5}'

Every value has a canonical form: the constructors build only haus values (spec §11, §12),
with their numbers normalized.

    >>> haus.canonical(haus.Number("1E+05")) == haus.canonical(haus.parse("1e5"))
    True

They are total (spec §11, §12): a value is within the limits when it is built, so they apply
none and never raise for a value used as it was built. There is no maximum depth: `canonical`,
`hash`, `hash_all`, `equals` and `compare` walk a value with a stack of their own, not Python's
call stack, so any depth works (spec §7, §12). Their one error is the safety net of spec §11:
a value changed after it was built (with `object.__setattr__`, a programming error), which
contains itself or has another length than when it was built, stops them with `HausEncodeError`
`value-changed` rather than hang.
"""

from __future__ import annotations

import hashlib
from collections.abc import Callable, Iterable, Iterator, Mapping
from itertools import chain, repeat
from typing import Final, Protocol

from . import _accel
from ._errors import NO_ROOM_TO_WRITE, PathKey, needs_room
from ._scan import ESCAPED, key_text, quote
from ._value import Array, Number, Record, String, Value, Variant, changed, recorded

_Children = Iterator[tuple[str, Value]]
"""What is left to write of a container: each child with the text before it (`,`, `key:`, `,key:`)."""

_FIRST_KEYS: dict[str, str] = {}
"""`key:` of keys written before: field names repeat, from record to record and value to value."""
_NEXT_KEYS: dict[str, str] = {}
"""`,key:` the same way."""
_KEYS_KEPT: Final = 4096
"""At most this many keys in each of them (they start over when full), each at most `_KEY_KEPT` long."""
_KEY_KEPT: Final = 64


def _key_prefix(key: str, keys: dict[str, str], comma: str) -> str:
    text = keys.get(key)
    if text is None:
        text = f"{comma}{key_text(key)}:"
        if len(key) <= _KEY_KEPT:
            if len(keys) >= _KEYS_KEPT:
                keys.clear()
            keys[key] = text
    return text


def _fields(fields: Mapping[str, Value]) -> _Children:
    # `str` order is code point order, which is the order of the UTF-8 bytes.
    keys = sorted(fields)
    texts = [_NEXT_KEYS.get(k) or _key_prefix(k, _NEXT_KEYS, ",") for k in keys]
    if keys:
        texts[0] = _FIRST_KEYS.get(keys[0]) or _key_prefix(keys[0], _FIRST_KEYS, "")
    return zip(texts, map(fields.__getitem__, keys), strict=True)


def _items(values: tuple[Value, ...]) -> _Children:
    return zip(chain(("",), repeat(",")), values, strict=False)


def _numbers(values: tuple[Value, ...]) -> list[str] | None:
    """The texts of an array of numbers (a vector, coordinates), written at once; None for any other."""
    if not values or type(values[0]) is not Number:
        return None
    texts = [x.text for x in values if type(x) is Number]
    return texts if len(texts) == len(values) else None


class Writable(Protocol):
    """What the writers write to: a file opened for writing text, or anything with such a `write`."""

    def write(self, text: str, /) -> object: ...


PIECE: Final = 1024
"""A writer hands its text on after about this many tokens."""


def canonical(value: Value) -> str:
    """The canonical form of a value (spec §12): integers are written in decimal, however long.

    Total: never raises for a value used as it was built (see the module's documentation).
    """
    return canonical_at(value, ())


@needs_room(NO_ROOM_TO_WRITE)
def write_canonical(value: Value, file: Writable) -> None:
    """`canonical`, written to a file (or anything with a `write` of text) in pieces: it is never held whole."""
    _write(value, (), "", file.write)


@needs_room(NO_ROOM_TO_WRITE)
def canonical_at(value: Value, path: tuple[PathKey, ...], operand: str = "") -> str:
    """`canonical`, failing at `path` for a changed value.

    `operand` starts the error's message: which value of `equals` or `compare` it is.

    With the native core (_accel.py), it writes the form first; for a changed value, or anything but a value, it
    gives none, and the code here runs."""
    if (core := _accel.native) is not None and (text := core.canonical(value)) is not None:
        return text
    pieces: list[str] = []
    _write(value, path, operand, pieces.append)
    return "".join(pieces)


def _write(value: Value, path: tuple[PathKey, ...], operand: str, sink: Callable[[str], object]) -> None:
    """Iterative, with a stack of the open containers, so any depth works. Scalars are written where
    they are met; a container is opened, and its children are written before the rest of its parent's.

    The text may be as long as the value was when it was built, and no longer: `value-changed`, before the piece that
    is too long is handed on (spec §11)."""
    depth, left = recorded(value)
    room = left
    """How many more fields can be written, each a character at least: a record sorts its fields before it writes them,
    so one that contains itself would hold them again at each level."""
    out: list[str] = []
    write = out.append
    escaped = ESCAPED.search
    stack: list[tuple[_Children, str]] = []
    children: _Children = iter((("", value),))
    closer = ""

    def hand_on() -> None:
        nonlocal left
        text = "".join(out)
        out.clear()
        left -= len(text)
        if left < 0:
            raise changed(path, operand)
        sink(text)

    while True:
        for prefix, v in children:
            if len(out) >= PIECE:
                hand_on()
            write(prefix)
            # The most common first.
            if type(v) is String:
                s = v.value
                write(f'"{s}"' if escaped(s) is None else quote(s))
                continue
            if type(v) is Number:
                write(v.text)
                continue
            if type(v) is Record:
                write("{")
                if (room := room - len(v.fields)) < 0:
                    raise changed(path, operand)
                inner, inner_closer = _fields(v.fields), "}"
            elif type(v) is Array:
                items = v.items
                if (texts := _numbers(items)) is not None:
                    write("[" + ",".join(texts) + "]")
                    continue
                write("[")
                inner, inner_closer = _items(items), "]"
            elif type(v) is Variant:
                match v.args:
                    case ():
                        write(v.tag)
                        continue
                    case (Record(fields),):
                        write(v.tag + "{")
                        if (room := room - len(fields)) < 0:
                            raise changed(path, operand)
                        inner, inner_closer = _fields(fields), "}"
                    case args:
                        write(v.tag + "(")
                        inner, inner_closer = _items(args), ")"
            else:
                write(f'x"{v.data.hex()}"')
                continue
            stack.append((children, closer))
            children, closer = inner, inner_closer
            break
        else:
            write(closer)
            if not stack:
                hand_on()
                if left > 0 and depth >= 0:  # shorter than it was
                    raise changed(path, operand)
                return
            children, closer = stack.pop()


def equals(a: Value, b: Value) -> bool:
    """Whether two values are equal (spec §2): the same normalized literals, and so the same canonical form.

    Total, as `canonical` (`value-changed` at `$` for a changed value, its message saying which one).
    """
    return canonical_at(a, (), "the first value: ") == canonical_at(b, (), "the second value: ")


def compare(a: Value, b: Value) -> int:
    """Orders values by the bytes of their canonical forms (spec §12): -1, 0 or 1.

    A total order consistent with `equals`, for sorting
    (`sorted(values, key=functools.cmp_to_key(compare))`) and ordered maps.
    Not numeric order: `10` sorts before `9`. Total, as `equals`.
    """
    x, y = canonical_at(a, (), "the first value: "), canonical_at(b, (), "the second value: ")
    return (x > y) - (x < y)


def hash(value: Value) -> str:
    """The SHA-256 digest of the canonical form, as 64 lowercase hex digits (spec §12). Total, as `canonical`."""
    return hashlib.sha256(canonical(value).encode("utf-8")).hexdigest()


def hash_all(values: Iterable[Value]) -> str:
    """The hash of a list of values, such as a whole file (spec §12).

    The SHA-256 digest of their canonical forms joined by `,`. A list of one
    value hashes like the value: `hash_all([v]) == hash(v)`. The items of a
    stream are hashed one by one with `hash`. Total, as `canonical` (a changed
    value is `value-changed` at its index).
    """
    digest = hashlib.sha256()
    for i, v in enumerate(values):
        text = canonical_at(v, (i,))
        digest.update((f",{text}" if i else text).encode("utf-8"))
    return digest.hexdigest()
