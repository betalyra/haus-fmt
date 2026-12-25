"""The JSON forms that need no schema: the JSON import (spec §16.1) and self-describing
JSON (§16.2), and JSON Lines of them.

Schema-based JSON (§16.3) is `haus.schema.SchemaType.to_json` and `from_json`.
"""

from __future__ import annotations

from collections.abc import Iterable, Iterator

from ._canonical import Writable
from ._errors import NO_ROOM_FOR_JSON, NO_ROOM_TO_WRITE, PathKey, needs_room
from ._json import Json, from_envelope, haus_json_depth, imported, read_json, read_lines, write_haus_json_to
from ._limits import DEFAULT_LIMITS, Limits
from ._stream import Readable
from ._value import Value, check_unchanged

# ── the JSON import (§16.1) ──────────────────────────────────


@needs_room(NO_ROOM_FOR_JSON)
def import_json(text: str | bytes, *, limits: Limits = DEFAULT_LIMITS) -> Value:
    """Any JSON text as a haus value (spec §16.1), read strictly as I-JSON within `limits`.

    Objects are records, `true`/`false`/`null` are `True`/`False`/`None`, and numbers keep
    their text (normalized): `19.90` stays `19.90`, never a float. Nothing in the data is
    special: `{"_tag": "A"}` is a record.

        >>> import_json('{"price": 19.90, "ok": true}')
        Record(fields={'price': Number(text='19.90'), 'ok': Variant(tag='True', args=())})

    Raises `HausJsonError`, with a line and column, for text that isn't I-JSON or longer than
    `limits.max_text_length` characters.
    """
    return imported(read_json(text, limits), limits)


def import_json_lines(
    source: str | bytes | Readable | Iterable[str | bytes],
    *,
    limits: Limits = DEFAULT_LIMITS,
) -> Iterator[Value]:
    """Each line of JSON Lines as a haus value (spec §16.1), from a text, a file or chunks split anywhere. The text
    limit is that of each line."""

    def convert(j: Json, i: int) -> Value:
        return imported(j, limits, path=(i,))

    return read_lines(source, limits, limits.max_depth, convert)


# ── self-describing JSON (§16.2) ─────────────────────────────


def to_haus_json(value: Value) -> str:
    """The self-describing JSON of a haus value (spec §16.2), on one line: every value has exactly one.

        >>> import haus
        >>> haus.to_haus_json(haus.parse('Circle { r: 1.50 }'))
        '{"_haus":1,"_value":{"_tag":"Circle","_args":[{"_rec":{"r":{"_num":"1.50"}}}]}}'

    Total, as the other writers (spec §11): it applies no limits, and raises only `haus.HausEncodeError`
    `value-changed` for a value changed after it was built.
    """
    return _written(value, ())


@needs_room(NO_ROOM_TO_WRITE)
def write_haus_json(value: Value, file: Writable) -> None:
    """`to_haus_json`, written to a file (or anything with a `write` of text) in pieces: it is never held whole."""
    check_unchanged(value, ())
    write_haus_json_to(value, file.write)


@needs_room(NO_ROOM_TO_WRITE)
def _written(value: Value, path: tuple[PathKey, ...]) -> str:
    check_unchanged(value, path)
    pieces: list[str] = []
    write_haus_json_to(value, pieces.append)
    return "".join(pieces)


@needs_room(NO_ROOM_FOR_JSON)
def from_haus_json(text: str | bytes, *, limits: Limits = DEFAULT_LIMITS) -> Value:
    """The haus value of a self-describing JSON text (spec §16.2). Every other JSON is rejected.

    The text must be the envelope `{"_haus": 1, "_value": …}`. Raises `HausJsonError`: with a
    line and column for text that isn't I-JSON (or holds raw DEL, C1 or bidi controls), with a
    path for JSON that isn't a self-describing form (no envelope, a bare number, `{"_num": "01"}`).
    """
    return from_envelope(read_json(text, limits, haus_json_depth(limits), strict=True), limits)


def to_haus_json_lines(values: Iterable[Value]) -> Iterator[str]:
    """Each value's self-describing JSON (its own envelope) followed by a line feed: JSON Lines. Total, as
    `to_haus_json` (`value-changed` at the value's index)."""
    for i, v in enumerate(values):
        yield _written(v, (i,)) + "\n"


def from_haus_json_lines(
    source: str | bytes | Readable | Iterable[str | bytes],
    *,
    limits: Limits = DEFAULT_LIMITS,
) -> Iterator[Value]:
    """Each line of self-describing JSON Lines (an envelope each) as a haus value. The text limit is that of
    each line.

    Errors in a line's form carry its index first in their path.
    """

    def convert(j: Json, i: int) -> Value:
        return from_envelope(j, limits, (i,))

    return read_lines(source, limits, haus_json_depth(limits), convert, strict=True)
