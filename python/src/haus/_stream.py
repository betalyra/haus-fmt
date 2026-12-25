"""Streams (spec §6): a file of values, each followed by a comma, read as the
values arrive.

A small scanner finds the commas between top-level values. It tracks only
what decides that: bracket depth, strings, block strings and comments.
Everything else is left to the parser, which parses each piece before such a
comma as exactly one value, and what is left at the end as zero or one value.
What is common is skipped whole, by one regular expression: strings, comments
and brackets a few levels deep. Elsewhere the scanner looks at most three
characters ahead (`\"\"\"`, `//`, `*/`, `\\"`); when a chunk ends before it can
decide, it waits for the next one. This is the design modelled and proven correct in spec/lean/Haus/Stream.lean.

Memory is bounded by the largest single value, not by the stream.
"""

from __future__ import annotations

import codecs
import io
import re
from collections.abc import Iterable, Iterator
from enum import Enum, auto
from typing import NamedTuple, Never, Protocol, cast, runtime_checkable

from ._error_codes import ErrorCode
from ._errors import NO_ROOM_TO_PARSE, HausSyntaxError, needs_room
from ._parser import DEFAULT_LIMITS, Limits, Parser
from ._value import Value

DEFAULT_MAX_VALUE_LENGTH = 64 * 1024 * 1024
"""The most characters in one top-level value of a stream (spec §7)."""

_CHUNK_SIZE = 64 * 1024

# Runs the scanner can skip in each mode: everything but the characters that matter there.
_COMMENT_RUN = re.compile(r"[^/*]*+")
_STRING_RUN = re.compile(r'[^\\"\n]*+')
_BLOCK_RUN = re.compile(r'[^\\"]*+')
_OPENERS = re.compile(r"[{\[(]++")
_CLOSERS = re.compile(r"[}\])]++")
_CLOSE = frozenset("}])")

# What a run between brackets can skip besides, each whole as the modes below read it: a string (an empty one only
# if a character follows, which could make it the start of a block string), a comment with none inside, and brackets
# around such runs, three levels of them. The scanner knows only opening and closing brackets, not their kinds.
# Every quantifier is possessive: where a unit doesn't end as expected, the run ends before it, the scanner reads its
# first bracket itself, and what is inside is read once more for each level at most: linear.
_STRING_UNIT = r'"(?:(?:[^\\"\n]|\\.)(?:[^\\"\n]++|\\.)*+"|"(?=[^"]))'
_COMMENT_UNIT = r"//[^\n]*+\n|/\*[^*/]*+\*/"


def _skipping(plain: str) -> re.Pattern[str]:
    """A run of the characters `plain` and of units."""
    if not _POSSESSIVE:
        return re.compile(f"{plain}*+")
    unit = ""
    for _ in range(4):
        brackets = rf"|[{{\[(](?:[^/\"{{}}\[\]()]++|{unit})*+[}}\])]" if unit else ""
        unit = f"{_STRING_UNIT}|{_COMMENT_UNIT}{brackets}"
    return re.compile(f"(?:{plain}++|{unit})*+", re.DOTALL)


_POSSESSIVE = (m := re.match("(?:ab?c)*+", "aca")) is not None and m.end() == 2
"""False in CPython before 3.11.5 (gh-106052), which takes the last round of a possessive quantifier as matched
where it failed midway."""
_TOP_RUN = _skipping(r'[^/"{}\[\](),]')
"""Between values: up to the comma, where all of a value can be skipped."""
_INSIDE_RUN = _skipping(r'[^/"{}\[\]()]')
"""Inside brackets, where commas don't matter."""


def _run(pattern: re.Pattern[str], text: str, pos: int, end: int) -> int:
    """Where a run of `pattern` starting at `pos` ends. The patterns match the empty string too."""
    m = pattern.match(text, pos, end)
    assert m is not None
    return m.end()


class _Mode(Enum):
    NORMAL = auto()
    STRING = auto()
    """In a basic string `"…"` or a byte string `x"…"`."""
    BLOCK = auto()
    LINE_COMMENT = auto()
    COMMENT = auto()
    """In a block comment, nested `comment_depth` levels."""


class _Position(NamedTuple):
    """Where a text starts in the whole input: offset in code points, 1-based line and column."""

    offset: int
    line: int
    column: int

    def after(self, text: str) -> _Position:
        """Where the text after `text` starts."""
        newlines = text.count("\n")
        column = len(text) - text.rfind("\n") if newlines else self.column + len(text)
        return _Position(self.offset + len(text), self.line + newlines, column)

    def error(
        self, code: ErrorCode, reason: str, *, expected: str | None = None, found: str | None = None
    ) -> HausSyntaxError:
        return HausSyntaxError(reason, self.offset, self.line, self.column, code, expected=expected, found=found)

    def shift(self, e: HausSyntaxError) -> HausSyntaxError:
        """An error in a text that starts here, as an error in the whole input."""
        column = e.column + self.column - 1 if e.line == 1 else e.column
        return e.moved(self.offset + e.offset, self.line + e.line - 1, column)


_START = _Position(0, 1, 1)


class StreamReader:
    """Reads a stream from chunks of text or UTF-8 bytes, split anywhere.

    `push` returns the values each chunk completed (a value is complete when
    the comma after it arrives); `finish` returns the last value if it had no
    comma after it. An error comes after the values before it, however the input
    is cut into chunks: when a chunk completes values and then has an error, `push`
    returns the values, and the next `push` or `finish` raises the error. Errors
    carry positions in the whole input. After a `HausSyntaxError` the reader must
    not be used again.
    """

    __slots__ = (
        "_buf",
        "_comment_depth",
        "_decoder",
        "_depth",
        "_done",
        "_done_length",
        "_error",
        "_finished",
        "_first",
        "_limits",
        "_max_value_length",
        "_mode",
        "_origin",
        "_require_terminator",
    )

    def __init__(
        self,
        *,
        limits: Limits = DEFAULT_LIMITS,
        max_value_length: int = DEFAULT_MAX_VALUE_LENGTH,
        require_terminator: bool = False,
    ) -> None:
        """`require_terminator` asks for a comma after every value, the last one too: a stream
        that ends without one is reported as cut off. Recommended for network streams."""
        self._limits = limits
        self._max_value_length = max_value_length
        self._require_terminator = require_terminator
        self._decoder = codecs.getincrementaldecoder("utf-8")()
        self._done: list[str] = []
        """The current value's text already scanned, in pieces (joined once, when it is complete)."""
        self._done_length: int = 0
        self._buf = ""
        """Text not scanned yet: at most a few characters of lookahead between chunks."""
        self._mode = _Mode.NORMAL
        self._depth = 0
        self._comment_depth = 0
        self._origin = _START
        """Where the current value starts in the whole input."""
        self._first = True
        """No value has been cut yet: only the first piece may start with a byte order mark."""
        self._finished = False
        self._error: HausSyntaxError | None = None
        """Found in the last chunk after values that `push` returned: raised by the next call."""

    def push(self, chunk: str | bytes) -> list[Value]:
        """Add a chunk; returns the values it completed."""
        out: list[Value] = []
        try:
            out.extend(_values(self._read(chunk)))
        except HausSyntaxError as e:
            return self._until(e, out)
        return out

    def finish(self) -> list[Value]:
        """The input is complete: returns the last value, if it had no comma after it."""
        if self._finished:
            raise RuntimeError("StreamReader: finish() called twice")
        return list(_values(self._read_end()))

    def _until(self, error: HausSyntaxError, out: list[Value]) -> list[Value]:
        """The values before `error`, which is kept for the next call; raised at once if there are none."""
        if not out:
            raise error
        self._error = error
        return out

    def _read(self, chunk: str | bytes) -> Iterator[Value]:
        """`push`, each value as it is found."""
        if self._finished:
            raise RuntimeError("StreamReader: push() after finish()")
        if self._error is not None:
            raise self._error
        if isinstance(chunk, str):
            self._flush_decoder()
            yield from self._scan(chunk, final=False)
            return
        text, valid = "", True
        try:
            text = self._decoder.decode(chunk)
        except UnicodeDecodeError as e:
            text, valid = e.object[: e.start].decode("utf-8"), False
        yield from self._scan(text, final=False)
        if not valid:  # after the values and the errors before it
            raise self._end().error("invalid-utf8", "invalid UTF-8")

    def _read_end(self) -> Iterator[Value]:
        """`finish`, for `parse_stream`."""
        if self._error is not None:
            raise self._error
        self._flush_decoder()
        self._finished = True
        yield from self._scan("", final=True)
        # Whatever is left has no top-level comma: zero or one value.
        text = "".join(self._done) + self._buf
        # The scan checks a value's length before each character, so the last value,
        # with no comma after it, is checked here, after its last character (§7).
        bom = self._first and text.startswith("\ufeff")
        if len(text) - bom > self._max_value_length:
            raise self._too_long(bom)
        rest = self._parse(text)
        if rest and self._require_terminator:
            raise self._origin.after(text).error(
                "stream-truncated", "stream ended without ',' after the last value (truncated?)", expected="','"
            )
        self._done, self._done_length, self._buf = [], 0, ""
        yield from rest

    def _flush_decoder(self) -> None:
        """Bytes of an unfinished UTF-8 sequence can't be followed by text, or by the end."""
        try:
            self._decoder.decode(b"", final=True)
        except UnicodeDecodeError:
            raise self._end().error("invalid-utf8", "invalid UTF-8") from None

    def _too_long(self, bom: bool) -> HausSyntaxError:
        """`value-too-long`, at the first character counted: after the previous top-level comma, or the
        start of the stream after a byte order mark (column 2, spec §7)."""
        start = self._origin.after(chr(0xFEFF)) if bom else self._origin
        return start.error("value-too-long", f"value longer than {self._max_value_length} characters")

    def _end(self) -> _Position:
        """Where the text received so far ends."""
        return self._origin.after("".join(self._done) + self._buf)

    # ── the scanner ────────────────────────────────────────────

    def _scan(self, chunk: str, *, final: bool) -> Iterator[Value]:
        """Finds the commas between values in the text received, and parses what is before them.

        The current value starts at `start` in `buf`. The text of values already returned
        is dropped once per chunk, not after each value: that would make a chunk holding
        many values take quadratic time.
        """
        buf = self._buf + chunk
        n = len(buf)
        start = i = 0

        def has(k: int) -> bool:
            """Is the character `k` places ahead there (or will it never come)?"""
            return final or i + k < n

        while i < n:
            # The current value may grow up to here; one more character is an error.
            # A byte order mark at the start of the stream isn't part of the first value.
            bom = self._first and (self._done[0] if self._done else buf[start:])[:1] == "\ufeff"
            limit = start + self._max_value_length + bom - self._done_length
            if i > limit:
                raise self._too_long(bom)
            end = min(n, limit + 1)
            match self._mode:
                case _Mode.NORMAL:
                    i = _run(_INSIDE_RUN if self._depth else _TOP_RUN, buf, i, end)
                    if i >= end:
                        continue
                    c = buf[i]
                    if c == "/":
                        if not has(1):
                            break
                        match buf[i + 1 : i + 2]:
                            case "/":
                                self._mode = _Mode.LINE_COMMENT
                                i += 2
                            case "*":
                                self._mode, self._comment_depth = _Mode.COMMENT, 1
                                i += 2
                            case _:
                                i += 1
                    elif c == '"':
                        if not has(2):
                            break
                        block = buf.startswith('"""', i)
                        self._mode = _Mode.BLOCK if block else _Mode.STRING
                        i += 3 if block else 1
                    elif c == ",":  # between values
                        yield self._cut(buf[start:i])
                        start = i = i + 1
                    elif c in _CLOSE:
                        closed = _run(_CLOSERS, buf, i, end) - i
                        if closed > self._depth:
                            self._unbalanced(buf[start : i + self._depth + 1])
                        self._depth -= closed
                        i += closed
                    else:
                        opened = _run(_OPENERS, buf, i, end) - i
                        self._depth += opened
                        i += opened
                case _Mode.LINE_COMMENT:
                    newline = buf.find("\n", i, end)
                    if newline < 0:
                        i = end
                    else:
                        self._mode = _Mode.NORMAL
                        i = newline + 1
                case _Mode.COMMENT:
                    i = _run(_COMMENT_RUN, buf, i, end)
                    if i >= end:
                        continue
                    if not has(1):
                        break
                    if buf.startswith("/*", i):
                        self._comment_depth += 1
                        i += 2
                    elif buf.startswith("*/", i):
                        self._comment_depth -= 1
                        if self._comment_depth == 0:
                            self._mode = _Mode.NORMAL
                        i += 2
                    else:
                        i += 1
                case _Mode.STRING:
                    i = _run(_STRING_RUN, buf, i, end)
                    if i >= end:
                        continue
                    if buf[i] == "\\":
                        if not has(1):
                            break
                        i = min(n, i + 2)
                    else:
                        # A line break can't be in a string: back to normal, the parser reports it.
                        self._mode = _Mode.NORMAL
                        i += 1
                case _Mode.BLOCK:
                    i = _run(_BLOCK_RUN, buf, i, end)
                    if i >= end:
                        continue
                    if buf[i] == "\\":
                        if not has(1):
                            break
                        i = min(n, i + 2)
                    else:
                        if not has(2):
                            break
                        if buf.startswith('"""', i):
                            self._mode = _Mode.NORMAL
                            i += 3
                        else:
                            i += 1
        # Only text: the first piece is where a byte order mark would be.
        if i > start:
            self._done.append(buf[start:i])
            self._done_length += i - start
        self._buf = buf[i:]

    # ── parsing the pieces ─────────────────────────────────────

    def _cut(self, tail: str) -> Value:
        """Parse the current value, whose text ends with `tail`; the next one starts after the comma."""
        text = "".join(self._done) + tail
        values = self._parse(text)
        if len(values) != 1:
            raise self._origin.after(text).error(
                "expected-value", "expected a value, found ','", expected="a value", found="','"
            )
        self._origin = self._origin.after(text).after(",")
        self._done, self._done_length = [], 0
        self._first = False
        return values[0]

    def _parse(self, text: str) -> list[Value]:
        """The values of one piece. Only the first may start with a byte order mark."""
        if not self._first and text.startswith("\ufeff"):
            found = "'\ufeff'"
            raise self._origin.error(
                "expected-value", "byte order mark after the start of the stream", expected="a value", found=found
            )
        try:
            # Only the first piece starts the input: `#haus` is a version directive only there (spec §10).
            return Parser(text, self._limits, directive=self._first).parse_sequence()
        except HausSyntaxError as e:
            raise self._origin.shift(e) from None

    def _unbalanced(self, tail: str) -> Never:
        """A closing bracket that closes nothing, at the end of `tail`: the parser says what's wrong."""
        text = "".join(self._done) + tail
        self._parse(text)
        closer = f"'{text[-1]}'"
        raise self._origin.after(text[:-1]).error("unexpected-closer", f"unexpected {closer}", found=closer)


@runtime_checkable
class Readable(Protocol):
    """A file opened for reading, in binary or text mode."""

    def read(self, size: int, /) -> str | bytes: ...


def parse_stream(
    source: Readable | Iterable[str | bytes],
    *,
    limits: Limits = DEFAULT_LIMITS,
    max_value_length: int = DEFAULT_MAX_VALUE_LENGTH,
    require_terminator: bool = False,
) -> Iterator[Value]:
    """The values of a stream, as they arrive: from a file, or any iterable of text or UTF-8 byte chunks.

    with open("events.haus", "rb") as f:
        for event in haus.parse_stream(f):
            ...

    An error comes after all the values before it. A binary source is read as its data arrives; a pipe or
    terminal opened in text mode a line at a time.
    """
    reader = _reader(limits, max_value_length, require_terminator)
    for chunk in chunks_of(source):
        yield from _values(reader._read(chunk))  # pyright: ignore[reportPrivateUsage]
    yield from _values(reader._read_end())  # pyright: ignore[reportPrivateUsage]


@needs_room(NO_ROOM_TO_PARSE)
def _reader(limits: Limits, max_value_length: int, require_terminator: bool) -> StreamReader:
    return StreamReader(limits=limits, max_value_length=max_value_length, require_terminator=require_terminator)


def _values(values: Iterator[Value]) -> Iterator[Value]:
    """`values`, for a caller that may have no stack left."""
    while (value := _next(values)) is not None:
        yield value


@needs_room(NO_ROOM_TO_PARSE)
def _next(values: Iterator[Value]) -> Value | None:
    return next(values, None)


def chunks_of(source: Readable | Iterable[str | bytes]) -> Iterator[str | bytes]:
    """The chunks of a source, each as soon as it is there: a buffered file's `read(n)` waits for all `n`, while
    what has arrived may hold a finished value."""
    # Not `isinstance(source, Readable)`: Python looks a protocol up with a dozen frames of its own.
    read = getattr(source, "read", None)
    if read is None:
        yield from cast("Iterable[str | bytes]", source)
        return
    if isinstance(source, io.BufferedIOBase):
        read = source.read1
    elif isinstance(source, io.TextIOBase) and not source.seekable():
        read = source.readline
    while chunk := read(_CHUNK_SIZE):
        yield chunk
