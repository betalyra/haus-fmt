"""The JSON forms that need no schema: the JSON import (spec §16.1) and self-describing
JSON (§16.2), and JSON Lines of them.

Schema-based JSON (§16.3) is `haus.schema.SchemaType.to_json` and `from_json`.
"""

from __future__ import annotations

from collections.abc import Iterable, Iterator

from ._canonical import unchanged
from ._json import (
    Json,
    envelope,
    from_envelope,
    haus_json_depth,
    imported,
    read_json,
    read_lines,
    self_describing,
    write_json,
)
from ._parser import DEFAULT_LIMITS, Limits, make_room
from ._stream import Readable
from ._value import Value, depth_of

# ── the JSON import (§16.1) ──────────────────────────────────


def import_json(text: str | bytes, *, limits: Limits = DEFAULT_LIMITS) -> Value:
    """Any JSON text as a haus value (spec §16.1), read strictly as I-JSON within `limits`.

    Objects are records, `true`/`false`/`null` are `True`/`False`/`None`, and numbers keep
    their text (normalized): `19.90` stays `19.90`, never a float. Nothing in the data is
    special: `{"_tag": "A"}` is a record.

        >>> import_json('{"price": 19.90, "ok": true}')
        Record(fields={'price': Number(text='19.90'), 'ok': Variant(tag='True', args=())})

    Raises `HausJsonError`: with a line and column for text that isn't I-JSON, with a path for a
    string or key beyond the string limit (counted on the haus value: after escapes are read).
    """
    make_room(limits.max_depth)
    return imported(read_json(text, limits), limits)


def import_json_lines(
    source: str | bytes | Readable | Iterable[str | bytes],
    *,
    limits: Limits = DEFAULT_LIMITS,
) -> Iterator[Value]:
    """Each line of JSON Lines as a haus value (spec §16.1), from a text, a file or chunks split anywhere."""

    def convert(j: Json, i: int) -> Value:
        make_room(limits.max_depth)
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
    make_room(depth_of(value))
    return write_json(envelope(self_describing(unchanged(value, ()))))


def from_haus_json(text: str | bytes, *, limits: Limits = DEFAULT_LIMITS) -> Value:
    """The haus value of a self-describing JSON text (spec §16.2). Every other JSON is rejected.

    The text must be the envelope `{"_haus": 1, "_value": …}`. Raises `HausJsonError`: with a
    line and column for text that isn't I-JSON (or holds raw DEL, C1 or bidi controls), with a
    path for JSON that isn't a self-describing form (no envelope, a bare number, `{"_num": "01"}`).
    """
    make_room(limits.max_depth)
    return from_envelope(read_json(text, limits, haus_json_depth(limits), strict=True), limits)


def to_haus_json_lines(values: Iterable[Value]) -> Iterator[str]:
    """Each value's self-describing JSON (its own envelope) followed by a line feed: JSON Lines. Total, as
    `to_haus_json` (`value-changed` at the value's index)."""
    for i, v in enumerate(values):
        make_room(depth_of(v))
        yield write_json(envelope(self_describing(unchanged(v, (i,))))) + "\n"


def from_haus_json_lines(
    source: str | bytes | Readable | Iterable[str | bytes],
    *,
    limits: Limits = DEFAULT_LIMITS,
) -> Iterator[Value]:
    """Each line of self-describing JSON Lines (an envelope each) as a haus value.

    Errors in a line's form carry its index first in their path.
    """

    def convert(j: Json, i: int) -> Value:
        make_room(limits.max_depth)
        return from_envelope(j, limits, (i,))

    return read_lines(source, limits, haus_json_depth(limits), convert, strict=True)
