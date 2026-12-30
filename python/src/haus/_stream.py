"""Streams (spec §6): a file of values, each followed by a comma, read as the
values arrive.

A small scanner finds the items: the text between top-level commas. It tracks
only what decides that: the open brackets, strings, byte strings, block
strings and comments. Everything else is left to the parser, which parses each
item as exactly one value, and what is left at the end as zero or one value.
Where the scan can't go on (a line break in a string, a closing bracket that
doesn't fit, text after an opening `\"\"\"`, a `#haus` that starts the stream), the
item ends early, and the parser says what is wrong with it.

What is common is skipped whole, by one regular expression: strings, comments
and brackets a few levels deep. Elsewhere the scanner looks at most three
characters ahead (`\"\"\"`, `//`, `*/`, `\\"`); when a chunk ends before it can
decide, it waits for the next one.

Memory is bounded by the text limit (`Limits.max_text_length`), not by the
stream: the characters of an item are counted as they arrive.
"""

from __future__ import annotations

import codecs
import io
import os
import re
import stat
from collections.abc import Iterable, Iterator
from enum import Enum, auto
from typing import Final, NamedTuple, Never, Protocol, cast, runtime_checkable

from ._error_codes import ErrorCode
from ._errors import NO_ROOM_TO_PARSE, HausSyntaxError, needs_room, unpaired_surrogate
from ._limits import DEFAULT_LIMITS, Limits
from ._parser import Parser
from ._scan import IDENT_REST
from ._value import Value

_CHUNK_SIZE = 64 * 1024

# Runs the scanner can skip in each mode: everything but the characters that matter there.
_COMMENT_RUN = re.compile(r"[^/*]*+")
_STRING_RUN = re.compile(r'[^\\"\n]*+')
_BYTES_RUN = re.compile(r'[^"\n]*+')
_BLOCK_RUN = re.compile(r'[^\\"]*+')
_BLANK_RUN = re.compile(r"[ \t]*+")
_OPENERS = re.compile(r"[{\[(]++")
_CLOSERS = re.compile(r"[}\])]++")
_CLOSE = frozenset("}])")
_CLOSER_OF: Final = str.maketrans("{[(", "}])")

# What a run between brackets can skip besides, each whole as the modes below read it: a string (an empty one only
# if a character follows, which could make it the start of a block string; none after an `x`, which may start a byte
# string), a comment with none inside, and brackets that fit around such runs, two levels of them.
# Every quantifier is possessive: where a unit doesn't end as expected, the run ends before it, the scanner reads its
# first bracket itself, and what is inside is read once more for each level at most: linear.
_STRING_UNIT = r'(?<!x)"(?:(?:[^\\"\n]|\\[^\n])(?:[^\\"\n]++|\\[^\n])*+"|"(?=[^"]))'
_COMMENT_UNIT = r"//[^\n]*+\n|/\*[^*/]*+\*/"


def _skipping(plain: str) -> re.Pattern[str]:
    """A run of the characters `plain` and of units."""
    if not _POSSESSIVE:
        return re.compile(f"{plain}*+")
    unit = f"{_STRING_UNIT}|{_COMMENT_UNIT}"
    for _ in range(2):
        run = rf"(?:[^/\"{{}}\[\]()]++|{unit})*+"
        unit = rf"{_STRING_UNIT}|{_COMMENT_UNIT}|\{{{run}\}}|\[{run}\]|\({run}\)"
    return re.compile(f"(?:{plain}++|{unit})*+")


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
    BYTES = auto()
    OPENING = auto()
    """After an opening `\"\"\"`, to the end of its line."""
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
_PIECE: Final = 1024
"""The characters that a reader gathers before it puts them away with those of the item before them."""


class StreamReader:
    """Reads a stream from chunks of text or UTF-8 bytes, split anywhere.

    `push` returns the values each chunk completed (a value is complete when
    the comma after it arrives); `finish` returns the last value if it had no
    comma after it. An error comes after the values before it, however the input
    is cut into chunks: when a chunk completes values and then has an error, `push`
    returns the values, and the next `push` or `finish` raises the error. Errors
    carry positions in the whole input. An error ends the stream: every call after
    it raises it again.
    """

    __slots__ = (
        "_bom",
        "_buf",
        "_comment_depth",
        "_decoder",
        "_done",
        "_done_length",
        "_error",
        "_finished",
        "_first",
        "_limits",
        "_mode",
        "_open",
        "_origin",
        "_require_terminator",
        "_scanned",
    )

    def __init__(self, *, limits: Limits = DEFAULT_LIMITS, require_terminator: bool = False) -> None:
        """`limits` are the parser's; the text limit is that of each value, its characters from the comma before it
        to the one after it (spec §7.2).

        `require_terminator` asks for a comma after every value, the last one too: a stream
        that ends without one is reported as cut off. Recommended for network streams."""
        self._limits = limits
        self._require_terminator = require_terminator
        self._decoder = codecs.getincrementaldecoder("utf-8")()
        self._done = io.StringIO(newline="")
        """The current item's text that `_buf` no longer holds."""
        self._done_length = 0
        self._buf = ""
        """The end of the item's text so far: what is scanned of it, to look back at, and what isn't yet. At
        most about `_PIECE` characters, between chunks."""
        self._scanned = 0
        """How far `_buf` is scanned."""
        self._mode = _Mode.NORMAL
        self._open: list[str] = []
        """The closing brackets of those open in the current item."""
        self._comment_depth = 0
        self._origin = _START
        """Where the current item starts in the whole input."""
        self._first = True
        """No item has been cut yet: only the first may start with a byte order mark."""
        self._bom = False
        """The current item starts with one."""
        self._finished = False
        self._error: HausSyntaxError | None = None
        """What the stream ended with."""

    def push(self, chunk: str | bytes) -> list[Value]:
        """Add a chunk; returns the values it completed."""
        out: list[Value] = []
        try:
            out.extend(_values(self._read(chunk)))
        except HausSyntaxError:
            if not out:
                raise
        return out

    def finish(self) -> list[Value]:
        """The input is complete: returns the last value, if it had no comma after it."""
        if self._finished:
            raise RuntimeError("StreamReader: finish() called twice")
        return list(_values(self._read_end()))

    def _read(self, chunk: str | bytes) -> Iterator[Value]:
        """`push`, each value as it is found."""
        if self._finished:
            raise RuntimeError("StreamReader: push() after finish()")
        if self._error is not None:
            raise self._error
        try:
            text, valid = self._received(chunk)
            if self._first and text and not self._buf and not self._done_length:
                self._bom = text.startswith("\ufeff")
            yield from self._scan(text, final=False)
            if not valid:  # after the values and the errors before it
                self._invalid_utf8()
        except HausSyntaxError as e:
            self._error = e
            raise

    def _received(self, chunk: str | bytes) -> tuple[str, bool]:
        """The text of a chunk up to the first byte that isn't UTF-8 (in a `str`, a lone surrogate), and whether
        it has none."""
        if isinstance(chunk, str):
            self._flush_decoder()
            surrogate = unpaired_surrogate(chunk)
            return chunk[:surrogate], surrogate is None
        try:
            return self._decoder.decode(chunk), True
        except UnicodeDecodeError as e:
            return e.object[: e.start].decode("utf-8"), False

    def _read_end(self) -> Iterator[Value]:
        """`finish`, for `parse_stream`."""
        if self._error is not None:
            raise self._error
        self._finished = True
        self._flush_decoder()
        yield from self._scan("", final=True)
        # Whatever is left has no top-level comma: zero or one value.
        text = self._text(self._buf)
        self._check_length(len(text))
        rest = self._parse(text)
        if rest and self._require_terminator:
            raise self._origin.after(text).error(
                "stream-truncated", "stream ended without ',' after the last value (truncated?)", expected="','"
            )
        yield from rest

    def _flush_decoder(self) -> None:
        """Bytes of an unfinished UTF-8 sequence can't be followed by text, or by the end."""
        try:
            self._decoder.decode(b"", final=True)
        except UnicodeDecodeError:
            self._invalid_utf8()

    def _invalid_utf8(self) -> Never:
        """`invalid-utf8` after the text received, unless the item has an error before: it is too long (spec §7.2),
        or a carriage return after an opening `\"\"\"` ended it, since no line feed follows."""
        if self._mode is _Mode.OPENING and self._buf.endswith("\r"):
            self._ends_early(self._buf)
        text = self._text(self._buf)
        self._check_length(len(text))
        raise self._origin.after(text).error("invalid-utf8", "invalid UTF-8")

    def _check_length(self, n: int) -> None:
        """Whether an item may have its first `n` characters (a byte order mark isn't counted): `text-too-long` is at
        the first character counted, after the previous top-level comma or the byte order mark (spec §7.2)."""
        limit = self._limits.max_text_length
        if n - self._bom > limit:
            start = self._origin.after("\ufeff") if self._bom else self._origin
            raise start.error("text-too-long", f"value longer than {limit} characters")

    def _text(self, tail: str) -> str:
        """The current item's text, which ends with `tail`."""
        return self._done.getvalue() + tail if self._done_length else tail

    # ── the scanner ────────────────────────────────────────────

    def _scan(self, chunk: str, *, final: bool) -> Iterator[Value]:
        """Finds the commas between values in the text received, and parses what is before them.

        The current item starts at `start` in `buf`. The text of values already returned
        is dropped once per chunk, not after each value: that would make a chunk holding
        many values take quadratic time.
        """
        buf = self._buf + chunk
        n = len(buf)
        start = 0
        i = self._scanned
        # A stream of a later version (spec §6, §10): nothing after its `#haus` is looked at.
        if self._first and not self._done_length and buf.startswith("#haus", self._bom):
            self._ends_early(buf[: self._bom + 5])

        def has(k: int) -> bool:
            """Is the character `k` places ahead there (or will it never come)?"""
            return final or i + k < n

        while i < n:
            # The current item may grow up to here; one more character is an error.
            limit = start + self._limits.max_text_length + self._bom - self._done_length
            if i > limit:
                self._check_length(self._done_length + i - start)
            end = min(n, limit + 1)
            match self._mode:
                case _Mode.NORMAL:
                    i = _run(_INSIDE_RUN if self._open else _TOP_RUN, buf, i, end)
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
                        if _starts_bytes(buf, start, i):
                            self._mode = _Mode.BYTES
                            i += 1
                            continue
                        # Two more characters, or one that isn't a quote, say which string it opens.
                        if not has(2) and buf[i + 1 : i + 2] in ("", '"'):
                            break
                        block = buf.startswith('"""', i)
                        self._mode = _Mode.OPENING if block else _Mode.STRING
                        i += 3 if block else 1
                    elif c == ",":  # between values
                        yield self._cut(buf[start:i])
                        start = i = i + 1
                    elif c in _CLOSE:
                        closed = buf[i : _run(_CLOSERS, buf, i, end)]
                        for closer in closed:
                            if not self._open or self._open.pop() != closer:
                                self._ends_early(buf[start : i + 1])
                            i += 1
                    else:
                        opened = buf[i : _run(_OPENERS, buf, i, end)]
                        self._open += opened.translate(_CLOSER_OF)
                        i += len(opened)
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
                case _Mode.STRING | _Mode.BYTES:
                    i = _run(_STRING_RUN if self._mode is _Mode.STRING else _BYTES_RUN, buf, i, end)
                    if i >= end:
                        continue
                    if buf[i] == "\\":
                        if not has(1):
                            break
                        i += 1 if buf.startswith("\n", i + 1) else 2
                    elif buf[i] == "\n":
                        self._ends_early(buf[start : i + 1])
                    else:
                        self._mode = _Mode.NORMAL
                        i += 1
                case _Mode.OPENING:
                    i = _run(_BLANK_RUN, buf, i, end)
                    if i >= end:
                        continue
                    if buf[i] == "\r" and not has(1):
                        break
                    if not buf.startswith(("\n", "\r\n"), i):
                        self._ends_early(buf[start : i + 1])
                    self._mode = _Mode.BLOCK
                    i += 1 if buf[i] == "\n" else 2
                case _Mode.BLOCK:
                    i = _run(_BLOCK_RUN, buf, i, end)
                    if i >= end:
                        continue
                    if buf[i] == "\\":
                        if not has(1):
                            break
                        i += 2
                    else:
                        if not has(2):
                            break
                        if buf.startswith('"""', i):
                            self._mode = _Mode.NORMAL
                            i += 3
                        else:
                            i += 1
        i = min(i, n)
        # The last two characters stay, for `_starts_bytes`. Little text stays whole: a `StringIO` may keep each piece
        # it is given as an object of its own, which takes far more than its characters if they come one by one.
        keep = i - 2 if i - start >= _PIECE else start
        if keep > start:
            self._done.write(buf[start:keep])
            self._done_length += keep - start
        self._buf = buf[keep:]
        self._scanned = i - keep

    # ── parsing the items ──────────────────────────────────────

    def _cut(self, tail: str) -> Value:
        """Parse the current item, whose text ends with `tail`; the next one starts after the comma."""
        text = self._text(tail)
        values = self._parse(text)
        if len(values) != 1:
            raise self._origin.after(text).error(
                "expected-value", "expected a value, found ','", expected="a value", found="','"
            )
        self._origin = self._origin.after(text).after(",")
        if self._done_length:
            self._done, self._done_length = io.StringIO(newline=""), 0
        self._first = self._bom = False
        return values[0]

    def _parse(self, text: str) -> list[Value]:
        """The values of one item. Only the first may start with a byte order mark."""
        if not self._first and text.startswith("\ufeff"):
            found = "'\ufeff'"
            raise self._origin.error(
                "expected-value", "byte order mark after the start of the stream", expected="a value", found=found
            )
        try:
            # Only the first item starts the input: `#haus` is a version directive only there (spec §10).
            return Parser(text, self._limits, directive=self._first, counted=True).parse_sequence()
        except HausSyntaxError as e:
            raise self._origin.shift(e) from None

    def _ends_early(self, tail: str) -> Never:
        """The error of an item that can't go on after the last character of `tail` (spec §6): the parser finds it."""
        text = self._text(tail)
        self._check_length(len(text) - 1)
        self._parse(text)
        # The parser finds a mistake at every such character.
        closer = f"'{text[-1]}'"
        raise self._origin.after(text[:-1]).error("unexpected-closer", f"unexpected {closer}", found=closer)


def _starts_bytes(buf: str, start: int, i: int) -> bool:
    """Whether the quote at `i` starts a byte string: after an `x` that doesn't end a longer word."""
    return i > start and buf[i - 1] == "x" and (i - 1 == start or not _is_word(buf[i - 2]))


def _is_word(c: str) -> bool:
    return IDENT_REST.fullmatch(c) is not None


@runtime_checkable
class Readable(Protocol):
    """A file opened for reading, in binary or text mode."""

    def read(self, size: int, /) -> str | bytes: ...


def parse_stream(
    source: Readable | Iterable[str | bytes],
    *,
    limits: Limits = DEFAULT_LIMITS,
    require_terminator: bool = False,
) -> Iterator[Value]:
    """The values of a stream, as they arrive: from a file, or any iterable of text or UTF-8 byte chunks.

    with open("events.haus", "rb") as f:
        for event in haus.parse_stream(f):
            ...

    `limits.max_text_length` is the limit of each value, from comma to comma: a stream may have any length.
    An error comes after all the values before it. A binary source is read as its data arrives; a pipe or
    terminal opened in text mode a line at a time.
    """
    reader = _reader(limits, require_terminator)
    for chunk in chunks_of(source):
        yield from _values(reader._read(chunk))  # pyright: ignore[reportPrivateUsage]
    yield from _values(reader._read_end())  # pyright: ignore[reportPrivateUsage]


@needs_room(NO_ROOM_TO_PARSE)
def _reader(limits: Limits, require_terminator: bool) -> StreamReader:
    return StreamReader(limits=limits, require_terminator=require_terminator)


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
    elif isinstance(source, io.TextIOBase) and not _at_hand(source):
        read = source.readline
    while chunk := read(_CHUNK_SIZE):
        yield chunk


def _at_hand(source: io.TextIOBase) -> bool:
    """Whether a text source has all its text already: a file or memory, not a pipe, a terminal or a socket. Its
    `seekable()` doesn't tell: Windows says yes for a pipe."""
    try:
        return stat.S_ISREG(os.fstat(source.fileno()).st_mode)
    except (OSError, ValueError):  # no file descriptor
        return source.seekable()
