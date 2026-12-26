"""haus: a data format for humans, friendly to write and pleasant to read.

Without a schema, `parse_all` reads any haus text into `Value`s:

    >>> import haus
    >>> haus.parse('{ name: "Ada", born: Date("1815-12-10") }')
    Record(fields={'name': String(value='Ada'), 'born': Variant(tag='Date', args=(String(value='1815-12-10'),))})

This is a parser in the sense of spec §13.1: it reads the syntax and knows no
types. `Date("2026-02-30")` is just a tag with a string.

Values built in code are checked when they are built (spec §7, §11), so writing,
comparing and hashing them never fails:

    >>> haus.canonical(haus.Record({"b": haus.Number("1E+05"), "a": haus.Variant("Ok")}))
    '{a:Ok,b:1e5}'

With a schema: read, then compile (the compile reads nothing), then decode:

    schema = haus.compile(haus.read_sources("order.schema.haus"))
    order = schema.decode("Order", text)
"""

from __future__ import annotations

from typing import Final

from . import _accel
from ._canonical import Writable, canonical, compare, equals, hash, hash_all, write_canonical
from ._error_codes import ERROR_CODES, ErrorCategory, ErrorCode, ErrorInfo
from ._errors import (
    NO_ROOM_TO_PARSE,
    HausEncodeError,
    HausError,
    HausJsonError,
    HausLimitsError,
    HausSyntaxError,
    error_docs,
    is_error_code,
    needs_room,
)
from ._format import format, has_comments, write_formatted
from ._json_api import (
    from_haus_json,
    from_haus_json_lines,
    import_json,
    import_json_lines,
    to_haus_json,
    to_haus_json_lines,
    write_haus_json,
)
from ._limits import DEFAULT_LIMITS, MAX_SUPPORTED_DEPTH, Limits
from ._parser import Parser, decode_utf8
from ._stream import Readable, StreamReader, parse_stream
from ._value import Array, Bytes, Number, Record, String, Value, Variant
from ._writers import Style, stringify, stringify_all, write, write_all
from .schema import Codec, Package, Schema, SchemaType, Sources, compile, read_package, read_sources

__version__ = "0.0.1"

NATIVE: Final[bool] = _accel.native is not None
"""Whether the native core is in use: a native wheel is installed and `HAUS_PURE=1` wasn't set when haus was
imported (README.md, "The native core"). The results are the same either way."""

__all__ = [
    "DEFAULT_LIMITS",
    "ERROR_CODES",
    "MAX_SUPPORTED_DEPTH",
    "NATIVE",
    "Array",
    "Bytes",
    "Codec",
    "ErrorCategory",
    "ErrorCode",
    "ErrorInfo",
    "HausEncodeError",
    "HausError",
    "HausJsonError",
    "HausLimitsError",
    "HausSyntaxError",
    "Limits",
    "Number",
    "Package",
    "Readable",
    "Record",
    "Schema",
    "SchemaType",
    "Sources",
    "StreamReader",
    "String",
    "Style",
    "Value",
    "Variant",
    "Writable",
    "__version__",
    "canonical",
    "compare",
    "compile",
    "equals",
    "error_docs",
    "format",
    "from_haus_json",
    "from_haus_json_lines",
    "has_comments",
    "hash",
    "hash_all",
    "import_json",
    "import_json_lines",
    "is_error_code",
    "parse",
    "parse_all",
    "parse_bytes",
    "parse_stream",
    "read_package",
    "read_sources",
    "stringify",
    "stringify_all",
    "to_haus_json",
    "to_haus_json_lines",
    "write",
    "write_all",
    "write_canonical",
    "write_formatted",
    "write_haus_json",
]


def parse_all(text: str, *, limits: Limits = DEFAULT_LIMITS) -> list[Value]:
    """Parse a file: zero or more top-level values, separated by commas. A text longer than `limits.max_text_length`
    is `text-too-long`: `parse_stream` reads a file of any length, with that limit for each value."""
    return Parser(text, limits).parse_sequence()


@needs_room(NO_ROOM_TO_PARSE)
def parse(text: str, *, limits: Limits = DEFAULT_LIMITS) -> Value:
    """Parse a text that must hold exactly one value (spec §6).

    No value, or two or more, is `not-one-value`, at the end of the input (spec §8).
    """
    values = parse_all(text, limits=limits)
    if len(values) != 1:
        n = len(values)
        raise HausSyntaxError.at(
            text,
            len(text),
            "not-one-value",
            f"expected exactly one value, found {n}",
            expected="one value",
            found=f"{n} values",
        )
    return values[0]


@needs_room(NO_ROOM_TO_PARSE)
def parse_bytes(data: bytes, *, limits: Limits = DEFAULT_LIMITS) -> list[Value]:
    """Parse raw bytes, which must be UTF-8. A leading byte order mark is skipped."""
    return parse_all(decode_utf8(data, limits), limits=limits)
