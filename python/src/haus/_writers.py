"""The writers of values built in code or parsed (spec §11, "Values built in code"), in the layouts that the
formatter (`_format`) gives texts, and what both write to: an `Output`.

    >>> from haus import Array, Number, Record, String, Variant
    >>> order = Record({"id": Number("7"), "total": Variant("Money", (Number("44.40"), Variant("EUR")))})
    >>> print(stringify(order))
    {
      id: 7,
      total: Money(44.40, EUR),
    }

A value is written as it is walked, with a stack of the open containers, not Python's: any depth works, and a
writer holds no more than those and the line it writes. A value is within the limits it was built with, so nothing
is checked but the length of pretty text (spec §11, "Sizes") and the safety net: a value changed after it was built
is `value-changed`.
"""

from __future__ import annotations

import re
from collections.abc import Callable, Iterable, Iterator, Mapping
from itertools import chain, repeat
from typing import Final, Literal, TypeAlias

from . import _accel
from ._canonical import PIECE, Writable
from ._errors import NO_ROOM_TO_WRITE, HausEncodeError, PathKey, needs_room
from ._limits import DEFAULT_LIMITS, Limits
from ._parser import native_length
from ._scan import BIDI, LINE_SEPARATORS, key_text, quote, quoted_length
from ._value import Array, Number, Record, String, Value, Variant, changed, recorded

Style = Literal["pretty", "compact", "minimised"]
"""The layouts of spec §11:

- `"pretty"`: indented; short scalar arrays and positional payloads stay inline, comments and blank lines kept.
  For people who edit.
- `"compact"`: every top-level item on one line, `{ a: 1, b: [1, 2] }`. Comments are dropped. For logs.
- `"minimised"`: compact without the whitespace between tokens, `{a:1,b:[1,2]}`. Comments are dropped.
  For the wire and storage.
"""

_STYLES: Final = ("pretty", "compact", "minimised")
MAX_INDENT: Final = 16


def check_options(style: object, indent: object, width: object, stream: object) -> None:
    if style not in _STYLES:
        raise ValueError(f"style must be 'pretty', 'compact' or 'minimised', not {style!r}")
    for name, n in (("indent", indent), ("width", width)):
        if isinstance(n, bool) or not isinstance(n, int) or n < 0:
            raise ValueError(f"{name} must be a whole number of at least 0, not {n!r}")
        if name == "indent" and n > MAX_INDENT:
            raise ValueError(f"indent must be at most {MAX_INDENT}, not {n}")
    if not isinstance(stream, bool):
        raise ValueError(f"stream must be True or False, not {stream!r}")


# ── where text goes ──────────────────────────────────────────


class Output:
    """Text on its way to a sink. Writers append it to `pending`, and hand it on in pieces, when it is long
    (`PIECE`) and at the end, so that a text over the limit is found before it is made.

    The limit is that of spec §11, "Sizes": for the whole text or, in a stream, for each item, from the comma
    before it to its own."""

    __slots__ = ("item", "left", "limit", "multiline", "pending", "sink", "stream")

    def __init__(self, sink: Callable[[str], object], limit: int | None, stream: bool) -> None:
        self.sink = sink
        self.limit = limit
        self.left = limit
        self.stream = stream
        self.pending: list[str] = []
        """Always the same list."""
        self.item = 0
        """The item being written."""
        self.multiline = False
        """A line break was handed on since this was last cleared."""

    def hand_on(self) -> None:
        text = "".join(self.pending)
        self.pending.clear()
        if self.left is not None:
            self.left -= len(text)
            if self.left < 0:
                raise HausEncodeError(
                    f"the formatted text is longer than {self.limit} characters",
                    (self.item,) if self.stream else (),
                    "text-too-long",
                )
        self.multiline = self.multiline or "\n" in text
        self.sink(text)

    def item_end(self) -> None:
        """The comma after an item: the next one starts after it."""
        self.hand_on()
        self.item += 1
        if self.stream:
            self.left = self.limit
            self.sink(",")
        else:
            self.pending.append(",")


# ── block strings ────────────────────────────────────────────

_BLOCK_ESCAPED: Final = re.compile(f'[\\\\\r\\x00-\\x08\\x0a-\\x1f\\x7f-\\x9f{BIDI}{LINE_SEPARATORS}]|"(?="")')
"""What a block string line can't hold raw: a backslash, a carriage return, controls but the tab,
bidi controls, the line separators, and a quote followed by two more."""
_BLOCK_SHORT: Final = {"\\": "\\\\", "\r": "\\r", '"': '\\"'}


def _block_escape(m: re.Match[str]) -> str:
    c = m[0]
    return _BLOCK_SHORT.get(c) or f"\\u{{{ord(c):X}}}"


def _block_line(line: str) -> str:
    """One content line of a block string: escaped, and its last character too if it is a space or tab,
    so that no line ends in one (spec §11)."""
    line = _BLOCK_ESCAPED.sub(_block_escape, line)
    if line.endswith(" "):
        return line[:-1] + "\\u{20}"
    if line.endswith("\t"):
        return line[:-1] + "\\t"
    return line


def block_string(output: Output, s: str, pad: str) -> None:
    """A string with line feeds as a `\"\"\"` block string, its lines after `pad`."""
    out = output.pending
    out.append('"""\n')
    for line in s.split("\n"):
        out.append(f"{pad}{_block_line(line)}\n" if line else "\n")
        if len(out) >= PIECE:
            output.hand_on()
    out += (pad, '"""')


# ── values ───────────────────────────────────────────────────

_Entries: TypeAlias = Iterator[tuple[str, Value]]
"""What is left to write of a container: each value with the text before it."""


class _Writer:
    """Writes values in a layout, one after another."""

    __slots__ = (
        "colon",
        "comma",
        "count",
        "indent",
        "minimised",
        "most",
        "output",
        "pads",
        "path",
        "pretty",
        "width",
        "widths",
    )

    def __init__(self, output: Output, style: Style, indent: int, width: int) -> None:
        self.output = output
        self.pretty = style == "pretty"
        self.minimised = style == "minimised"
        self.comma, self.colon = (",", ":") if self.minimised else (", ", ": ")
        self.indent = indent
        self.width = width
        self.pads: list[str] = []
        self.count = 0
        """The length of the canonical form of what is written of the value so far."""
        self.most = 0
        """The length of the value when it was built, or a bound of it."""
        self.path: tuple[PathKey, ...] = ()
        """Where the value is: the place of `value-changed`."""
        self.widths: dict[tuple[int, bool], int] = {}
        """The width of each positional payload measured, by its id and as what (`one_line`)."""

    def value(self, v: Value, path: tuple[PathKey, ...], suffix: int) -> None:
        """A whole value, with `suffix` characters to follow it on its last line."""
        depth, self.most = recorded(v)
        self.path, self.count = path, 0
        if self.pretty:
            self.widths.clear()
            self.lines(v, suffix)
        else:
            self.line(v)
        # A bound of the length says nothing about a value that got shorter.
        if self.count > self.most or (depth >= 0 and self.count != self.most):
            raise changed(path)

    def scalar(self, v: Value) -> str | None:
        """A value that is no container, or a variant without a payload, on one line; None for any other."""
        if type(v) is String:
            text = quote(v.value)
        elif type(v) is Number:
            text = v.text
        elif type(v) is Variant and not v.args:
            text = v.tag
        elif type(v) in (Array, Record, Variant):
            return None
        else:
            text = f'x"{v.data.hex()}"'  # type: ignore[union-attr]
        self.count += len(text)
        return text

    def opened(self, v: Value) -> tuple[str, str, str, Mapping[str, Value] | tuple[Value, ...]]:
        """A container's tag, its brackets, and what is in it: counted, but for its keys."""
        tag = ""
        if type(v) is Variant:
            tag, args = v.tag, v.args
            v = args[0] if len(args) == 1 else v
            if type(v) is not Record:
                self.counted(len(tag) + len(args) + 1)
                return tag, "(", ")", args
        if type(v) is Record:
            self.counted(len(tag) + (2 * len(v.fields) + 1 if v.fields else 2))
            return tag, "{", "}", v.fields
        assert type(v) is Array
        self.counted(len(v.items) + 1 if v.items else 2)
        return tag, "[", "]", v.items

    def counted(self, n: int) -> None:
        self.count += n
        if self.count > self.most:
            raise changed(self.path)

    def keyed(self, fields: Mapping[str, Value], first: str, next_: str) -> _Entries:
        """The fields of a record: each key after `first` or `next_`, and its colon."""
        before = first
        for key, v in fields.items():
            text = key_text(key)
            self.count += len(text)
            yield f"{before}{text}{self.colon}", v
            before = next_

    # ── on one line ──

    def line(self, v: Value) -> None:
        """A value on one line, with the spacing of the compact layout or of the minimised one."""
        output, comma = self.output, self.comma
        out = output.pending
        entries: _Entries = iter((("", v),))
        closer = ""
        open_: list[tuple[_Entries, str]] = []
        while True:
            for before, x in entries:
                if len(out) >= PIECE:
                    output.hand_on()
                if (text := self.scalar(x)) is not None:
                    out.append(before + text)
                    continue
                open_.append((entries, closer))
                tag, opener, closer, inside = self.opened(x)
                if isinstance(inside, tuple):
                    out.append(before + tag + opener)
                    entries = zip(chain(("",), repeat(comma)), inside, strict=False)
                elif self.minimised:
                    out.append(before + tag + opener)
                    entries = self.keyed(inside, "", comma)
                else:
                    out.append(before + tag + (" {" if tag else "{"))
                    entries = self.keyed(inside, " ", comma)
                    closer = " }" if inside else "}"
                break
            else:
                out.append(closer)
                if not open_:
                    return
                entries, closer = open_.pop()

    # ── pretty ──

    def pad(self, level: int) -> str:
        """The indentation of `level`."""
        while len(self.pads) <= level:
            self.pads.append(" " * (len(self.pads) * self.indent))
        return self.pads[level]

    def lines(self, v: Value, suffix: int) -> None:
        """A value in the pretty layout."""
        output = self.output
        out = output.pending
        entries: _Entries = iter((("", v),))
        closer = ""
        open_: list[tuple[_Entries, str]] = []
        while True:
            for before, x in entries:
                if len(out) >= PIECE:
                    output.hand_on()
                out.append(before)
                if type(x) is String and "\n" in x.value:
                    self.count += quoted_length(x.value)
                    block_string(output, x.value, self.pad(len(open_) + 1))
                elif (text := self.scalar(x)) is not None:
                    out.append(text)
                elif self.fits(x, len(before) + (1 if open_ else suffix)):
                    self.line(x)
                else:
                    tag, opener, close, inside = self.opened(x)
                    out.append(f"{tag} {opener}" if tag and opener == "{" else tag + opener)
                    if inside:
                        out.append("\n")
                        open_.append((entries, closer))
                        pad, closer = self.pad(len(open_)), close
                        entries = (
                            zip(repeat(pad), inside, strict=False)
                            if isinstance(inside, tuple)
                            else self.keyed(inside, pad, pad)
                        )
                        break
                    out.append(close)
                if open_:
                    out.append(",\n")
            else:
                if not open_:
                    return
                entries, close = open_.pop()
                out += (self.pad(len(open_)), closer)
                closer = close
                if open_:
                    out.append(",\n")

    def fits(self, v: Value, around: int) -> bool:
        """Whether an array or positional payload is written on one line, with `around` characters beside it: it is
        short enough, and holds no non-empty record, no array in an array and no string with a line break."""
        if type(v) is Array:
            width = self.array_width(v.items) if v.items else -1
        elif type(v) is Variant and not (len(v.args) == 1 and type(v.args[0]) is Record):
            width = self.payload_width(v, scalar=False)
        else:
            return False
        return width >= 0 and around + width <= self.width

    def one_line(self, v: Value, *, scalar: bool) -> int:
        """The width on one line of an argument of a payload or, with `scalar`, of an element of an array, which holds
        scalars and payloads of scalars alone: -1 if it isn't written on one line, or is wider than any line."""
        if type(v) is String:
            s = v.value
            return -1 if len(s) > self.width or "\n" in s else quoted_length(s)
        if type(v) is Number:
            return len(v.text)
        if type(v) is Variant:
            if not v.args:
                return len(v.tag)
            if len(v.args) == 1 and type(record := v.args[0]) is Record:
                return -1 if scalar or record.fields else len(v.tag) + 3
            return self.payload_width(v, scalar=scalar)
        if type(v) is Record:
            return -1 if scalar or v.fields else 2
        if type(v) is Array:
            return -1 if scalar else self.array_width(v.items)
        return 2 * len(v.data) + 3

    def array_width(self, items: tuple[Value, ...]) -> int:
        width = 2 * len(items) or 2
        for x in items:
            if width > self.width or (w := self.one_line(x, scalar=True)) < 0:
                return -1
            width += w
        return width

    def payload_width(self, v: Variant, *, scalar: bool) -> int:
        """`one_line` of a positional payload. Those of the payloads inside it are worked out with it, innermost
        first, so each is measured once."""
        if (known := self.widths.get((id(v), scalar))) is not None:
            return known
        inside: list[Variant] = [v]
        for x in inside:
            inside += (
                a for a in x.args if type(a) is Variant and _positional(a) and (id(a), scalar) not in self.widths
            )
            if len(inside) > self.most:  # each is written with a character at least
                raise changed(self.path)
        for x in reversed(inside):
            self.widths[id(x), scalar] = self.arguments_width(x, scalar=scalar)
        return self.widths[id(v), scalar]

    def arguments_width(self, v: Variant, *, scalar: bool) -> int:
        width = len(v.tag) + 2 * len(v.args)
        for x in v.args:
            if width > self.width or (w := self.one_line(x, scalar=scalar)) < 0:
                return -1
            width += w
        return width


def _positional(v: Variant) -> bool:
    return bool(v.args) and not (len(v.args) == 1 and type(v.args[0]) is Record)


# ── entry points ─────────────────────────────────────────────


def _native(
    values: tuple[Value, ...], style: Style, indent: int, width: int, stream: bool, limits: Limits, file: bool
) -> str | None:
    """The text by the native core (_accel.py), or None where the pure code writes it. `file`: line breaks and commas
    after the values."""
    if (core := _accel.native) is None or width > 1 << 62 or (limit := native_length(limits.max_text_length)) is None:
        return None
    return core.stringify(values, style, indent, width, stream, limit, file)


def _write_file(
    values: Iterable[Value],
    sink: Callable[[str], object],
    style: Style,
    indent: int,
    width: int,
    stream: bool,
    limits: Limits,
) -> None:
    output = Output(sink, limits.max_text_length if style == "pretty" else None, stream)
    out = output.pending
    writer = _Writer(output, style, indent, width)
    rest = iter(values)
    # A comma after every value, but for a single one that isn't in a stream.
    first = [v for _, v in zip(range(2), rest, strict=False)]
    commas = stream or len(first) == 2
    after_lines = False
    """The value before took more than one line: a blank line follows it."""
    for i, v in enumerate(chain(first, rest)):
        if style == "pretty" and commas:
            if after_lines:
                out.append("\n")
            output.hand_on()
            output.multiline = False
        writer.value(v, (i,), 1 if commas else 0)
        if commas:
            output.item_end()
            after_lines = output.multiline
        out.append("\n")
    output.hand_on()


@needs_room(NO_ROOM_TO_WRITE)
def stringify_all(
    values: Iterable[Value],
    *,
    style: Style = "pretty",
    indent: int = 2,
    width: int = 80,
    stream: bool = False,
    limits: Limits = DEFAULT_LIMITS,
) -> str:
    """Write values as a file (spec §6, §11): one value alone, two or more as a stream with a comma after
    each, and a line break after each; no values, an empty file. With `stream=True`, a single value
    has a comma after it too.

    With no source text, numbers are written normalized and in decimal, byte strings in lowercase hex
    without spaces, and strings with the fewest escapes (in pretty, a string with a line feed as a
    block string). The options are those of `format`.

        >>> from haus import Number, Variant
        >>> stringify_all([Variant("Ping"), Number("1E+05")], style="compact")
        'Ping,\\n1e5,\\n'
        >>> stringify_all([Variant("Ping")], style="compact", stream=True)
        'Ping,\\n'

    Every value is a haus value within the limits it was built with (its constructors and the parser check
    it, spec §7, §11), so compact and minimised can't fail. Pretty text, which indentation can make much longer than
    the value, is `text-too-long` over `limits.max_text_length` (at `$`; with `stream=True` the limit is that of each
    value, and the place `$[i]`). Besides, there are only an option that isn't one (`ValueError`) and
    the safety net for a value changed after it was built (`haus.HausEncodeError` `value-changed`, at
    `$[i]` for the i-th value, also when there is one value, `$[0]`).
    """
    check_options(style, indent, width, stream)
    if _accel.native is not None:
        values = tuple(values)
        if (out := _native(values, style, indent, width, stream, limits, file=True)) is not None:
            return out
    pieces: list[str] = []
    _write_file(values, pieces.append, style, indent, width, stream, limits)
    return "".join(pieces)


@needs_room(NO_ROOM_TO_WRITE)
def write_all(
    values: Iterable[Value],
    file: Writable,
    *,
    style: Style = "pretty",
    indent: int = 2,
    width: int = 80,
    stream: bool = False,
    limits: Limits = DEFAULT_LIMITS,
) -> None:
    """`stringify_all`, written to a file (or anything with a `write` of text) in pieces: the text is never held
    whole, and the values are taken one by one. After an error, `file` has the values before it, and maybe a part of
    the one that failed.

        with open("events.haus", "w", encoding="utf-8", newline="") as f:
            haus.write_all(events, f, style="compact", stream=True)
    """
    check_options(style, indent, width, stream)
    _write_file(values, file.write, style, indent, width, stream, limits)


@needs_room(NO_ROOM_TO_WRITE)
def stringify(
    value: Value, *, style: Style = "pretty", indent: int = 2, width: int = 80, limits: Limits = DEFAULT_LIMITS
) -> str:
    """Write one value in a layout (spec §11), without a line break after it.

        >>> from haus import Number, Record, Variant
        >>> order = Record({"id": Number("7"), "total": Variant("Money", (Number("44.40"), Variant("EUR")))})
        >>> stringify(order, style="minimised")
        '{id:7,total:Money(44.40,EUR)}'

    See `stringify_all` for the options and errors.
    """
    check_options(style, indent, width, False)
    if (out := _native((value,), style, indent, width, False, limits, file=False)) is not None:
        return out
    pieces: list[str] = []
    _write_one(value, pieces.append, style, indent, width, limits)
    return "".join(pieces)


@needs_room(NO_ROOM_TO_WRITE)
def write(
    value: Value,
    file: Writable,
    *,
    style: Style = "pretty",
    indent: int = 2,
    width: int = 80,
    limits: Limits = DEFAULT_LIMITS,
) -> None:
    """`stringify`, written to a file (or anything with a `write` of text) in pieces: the text is never held whole."""
    check_options(style, indent, width, False)
    _write_one(value, file.write, style, indent, width, limits)


def _write_one(
    value: Value, sink: Callable[[str], object], style: Style, indent: int, width: int, limits: Limits
) -> None:
    output = Output(sink, limits.max_text_length if style == "pretty" else None, stream=False)
    _Writer(output, style, indent, width).value(value, (), 0)
    output.hand_on()
