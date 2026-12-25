"""The standard formatter and the value writers (spec §11): a port of go/format.go and go/lines.go.

`format` reformats haus text, keeping comments, blank lines and the spelling of numbers, byte
strings and `"…"` strings. The text is checked by the parser first, so its errors are exactly
the parser's (codes and positions); a second pass over the checked text, walking the parsed
values alongside, finds the comments and line breaks around every entry and builds a syntax
tree (`_Scanner`), which the printer writes in a layout (`_Printer`).

`stringify` and `stringify_all` write values built in code: the same tree, built from the
values (`_Builder`, which checks nothing: a value is within its limits when it exists), through
the same printer.

Both passes and the printer keep the containers they are in on a stack of their own, not on Python's
call stack, so any depth works. A positional payload's width on one line is measured once (`_Node.iw`),
so formatting stays linear in the text.

    >>> import haus
    >>> print(haus.format('{ name: "Ada", // who\\n tags: [0xFF] }'), end="")
    {
      name: "Ada", // who
      tags: [0xFF],
    }
"""

from __future__ import annotations

import re
from collections.abc import Iterable, Iterator, Sequence
from itertools import repeat
from typing import Any, Final, Literal, TypeAlias

from . import _accel
from ._canonical import changed
from ._errors import NO_ROOM, HausSyntaxError, PathKey, needs_room, no_room_to_write
from ._parser import DEFAULT_LIMITS, Limits, Parser, native_limits
from ._scan import (
    BIDI,
    BIN_LITERAL,
    BLOCK_BODY,
    DEC_LITERAL,
    HEX_LITERAL,
    IDENT_CHARS,
    LINE_SEPARATORS,
    key_text,
    match_blanks,
    never_fails,
    quote,
)
from ._value import Array, Bytes, Number, Record, String, Value, Variant, depth_of, size_of

Style = Literal["pretty", "compact", "minimised"]
"""The layouts of spec §11:

- `"pretty"`: indented; short scalar arrays and positional payloads stay inline, comments and blank lines kept.
  For people who edit.
- `"compact"`: every top-level item on one line, `{ a: 1, b: [1, 2] }`. Comments are dropped. For logs.
- `"minimised"`: compact without the whitespace between tokens, `{a:1,b:[1,2]}`. Comments are dropped.
  For the wire and storage.
"""

_STYLES: Final = ("pretty", "compact", "minimised")

# ── the syntax tree ──────────────────────────────────────────

# What a node is.
_STRING, _NUMBER, _BYTES, _ARRAY, _RECORD, _VARIANT = range(6)  # those below `_ARRAY` are scalars
# How a variant's payload is written.
_BARE, _BRACES, _PARENS = range(3)


class _Comment:
    """A comment as written, a CR LF in it read as LF."""

    __slots__ = ("nl", "text")

    def __init__(self, text: str, nl: int) -> None:
        self.text = text
        self.nl = nl
        """The most line breaks in a row (with only blanks between them) since the previous comment or
        item: 0 if the comment is on that line, 2 or more if a blank line comes before it."""


class _Node:
    """One value of the tree."""

    __slots__ = ("close_nl", "dangling", "form", "items", "iw", "kind", "same_line", "string", "sw", "tag", "text")

    def __init__(self, kind: int, text: str | None = None) -> None:
        self.kind = kind
        self.text = text
        """The spelling of a number, byte string or `"…"` string; None for a string written from its value."""
        self.string = ""
        """A string's value."""
        self.tag = ""
        self.form = _BARE
        self.items: list[_Item] = []
        """The fields of a record (also a record payload), elements of an array, arguments of a payload."""
        self.dangling: list[_Comment] = []
        """Comments after the last item, before the closer."""
        self.same_line = False
        """The closer is on the line where the last item ends."""
        self.close_nl = 0
        """Line breaks before the closer, after the last item or comment."""
        self.iw = 0
        """Memo of the width on one line: 0 unknown, -1 never on one line, else the width + 1."""
        self.sw = 0
        """Memo of the scalar width on one line: 0 unknown, -1 not a scalar, else the width + 1."""


class _Item:
    """An entry of a container or of the file: a field, an element or an argument, with its comments."""

    __slots__ = ("blank", "key", "leading", "node", "trailing")

    def __init__(self, blank: bool, leading: list[_Comment]) -> None:
        self.blank = blank
        """A blank line directly before it."""
        self.leading = leading
        """Comments on lines of their own above it."""
        self.key: str | None = None
        """A record field's key: written bare when it can be, else quoted with the fewest escapes."""
        self.node = _NODE_UNSET
        self.trailing: list[_Comment] = []
        """Comments after it on its last line."""


_NODE_UNSET: Final = _Node(_STRING)


class _Gap:
    """The comments and line breaks between two items."""

    __slots__ = ("comments", "nl", "run")

    def __init__(self) -> None:
        self.comments: list[_Comment] = []
        self.nl = 0
        """The most line breaks in a row after the last comment (or since the item)."""
        self.run = 0
        """The line breaks in a row so far: a comment or a comma ends a row."""


def _blank_nl(blank: bool) -> int:
    return 2 if blank else 0


def _trailing_count(g: _Gap) -> int:
    """How many of the comments in `g` start on the line of the previous token: those with no line
    break before them, up to the first that spans lines (a comment after it starts on a later line)."""
    n = 0
    for c in g.comments:
        if c.nl != 0:
            break
        n += 1
        if "\n" in c.text:
            break
    return n


def _new_item(prev: _Item | None, g: _Gap) -> _Item:
    """The item after the gap `g`: its comments on the line of `prev` trail `prev`, the others lead the
    new item. Empties `g`."""
    cs = g.comments
    if prev is not None and cs:
        n = _trailing_count(g)
        prev.trailing += cs[:n]
        cs = cs[n:]
    item = _Item(g.nl >= 2, cs)
    g.comments = []
    g.nl = g.run = 0
    return item


def _close_items(prev: _Item | None, g: _Gap, node: _Node) -> None:
    """End a container whose last item is `prev` (None if it has none), with the gap `g` before the
    closer: the comments that dangle at its end, whether the closer is on the last item's line, and
    the line breaks before it."""
    cs = g.comments
    if prev is not None and cs:
        n = _trailing_count(g)
        prev.trailing += cs[:n]
        cs = cs[n:]
    node.dangling = cs
    node.same_line = prev is not None and not cs and g.nl == 0
    node.close_nl = g.nl


def _ends_multiline(cs: list[_Comment]) -> bool:
    """Whether the last of the comments spans lines."""
    return bool(cs) and "\n" in cs[-1].text


def _merge_record_arg(parens: _Node) -> _Node:
    """`Tag({ … })`, a positional payload whose one argument is a record, as `Tag { … }`. The comments
    inside the parentheses but outside the braces move inside the braces (spec §11)."""
    arg = parens.items[0]
    rec = arg.node
    rec.kind, rec.tag, rec.form, rec.iw, rec.sw = _VARIANT, parens.tag, _BRACES, 0, 0
    # Comments before the record lead its first entry. In an empty record a blank line between them
    # and the record goes to the comment after them (pending, if that comment comes from after the record).
    pending = 0
    if arg.leading:
        if rec.items:
            first = rec.items[0]
            if first.leading:
                first.leading[0].nl = max(first.leading[0].nl, _blank_nl(arg.blank))
            else:
                first.blank = first.blank or arg.blank
            first.leading = arg.leading + first.leading
        else:
            if rec.dangling:
                rec.dangling[0].nl = max(rec.dangling[0].nl, _blank_nl(arg.blank))
            else:
                pending = _blank_nl(arg.blank)
            rec.dangling = arg.leading + rec.dangling
    # Comments after the record: on the line of its last entry they trail that entry (unless a
    # comment over several lines already ends that line), otherwise they dangle at its end, after
    # the line breaks before its closing brace (a blank line there stays).
    moved: list[_Comment] = []
    if (
        arg.trailing
        and rec.items
        and not rec.dangling
        and rec.same_line
        and not _ends_multiline(rec.items[-1].trailing)
    ):
        rec.items[-1].trailing += arg.trailing
    else:
        moved += arg.trailing
    moved += parens.dangling
    if moved:
        moved[0].nl = max(moved[0].nl, rec.close_nl, pending)
        rec.dangling = rec.dangling + moved
    return rec


# ── the tree of a checked text ───────────────────────────────

_match_space: Final = never_fails(re.compile(r"[ \t\r\n]*+"))
"""Whitespace (in a checked text, a carriage return is always part of a CR LF)."""
_COMMENT_DELIMITER: Final = re.compile(r"/\*|\*/")
# Where the scanner reads them, a checked text has them: they don't fail there.
_match_quoted: Final = never_fails(re.compile(r'"(?:[^"\\]++|\\.)*+"'))
"""A whole `"…"` string, escapes skipped."""
_match_word: Final = never_fails(re.compile(f"[{IDENT_CHARS}]*+"))
_match_block_body: Final = never_fails(BLOCK_BODY)


_Values: TypeAlias = Iterator[tuple[str | None, Value]]
"""The values left in a container, each with its key: None for an element, an argument or a top-level item."""


def _unkeyed(values: Iterable[Value]) -> _Values:
    return zip(repeat(None), values, strict=False)


class _Scanner:
    """The tree of a text the parser accepted, read with its values: the values say what comes next,
    the text where it ends and what lies between."""

    __slots__ = ("pos", "spans", "src")

    def __init__(self, src: str) -> None:
        self.src = src
        self.pos: int = 0
        self.spans: list[tuple[int, int]] = []
        """Where each comment is: its start and end."""

    def file(self, values: Sequence[Value]) -> tuple[list[_Item], list[_Comment]]:
        """The top-level items and the comments after the last one."""
        self.pos = 1 if self.src.startswith("\ufeff") else 0
        node, inside, last = _Node(_ARRAY), _unkeyed(values), None
        g = _Gap()
        self.trivia(g)
        open_: list[tuple[_Node, _Values, _Item]] = []
        """The containers around `node`, each with the values left after its last item, which is or holds `node`."""
        while True:
            for key, v in inside:
                item = _new_item(last, g)
                if key is not None:
                    self.key(key, item, g)
                    g = _Gap()
                item.node, content = self.value(v)
                node.items.append(item)
                if content is not None:
                    open_.append((node, inside, item))
                    self.pos += 1  # the opening bracket
                    node, inside, last = item.node, content, None
                    g = _Gap()
                    self.trivia(g)
                    break
                last = item
                self.after_item(g)
            else:
                _close_items(last, g, node)
                if not open_:
                    return node.items, node.dangling
                self.pos += 1  # the closer
                closed = node
                node, inside, last = open_.pop()
                if closed.form == _PARENS and len(closed.items) == 1 and closed.items[0].node.kind == _RECORD:
                    last.node = _merge_record_arg(closed)  # `Tag({ … })`, written `Tag { … }`
                g = _Gap()
                self.after_item(g)

    def key(self, key: str, item: _Item, g: _Gap) -> None:
        """A field's key and colon, and the trivia around them: `g` is spent."""
        item.key = key
        src = self.src
        self.pos = (_match_quoted if src.startswith('"', self.pos) else _match_word)(src, self.pos).end()
        self.trivia(g)
        self.pos += 1  # the colon
        g.run = 0
        self.trivia(g)
        # Comments between the key and the value move above the entry, after its blank line.
        if g.comments:
            g.comments[0].nl = max(g.comments[0].nl, _blank_nl(item.blank))
            item.blank = False
            item.leading = item.leading + g.comments

    def trivia(self, g: _Gap) -> None:
        """Skip whitespace and comments, recording them in `g`."""
        src = self.src
        pos = self.pos
        while True:
            end = _match_space(src, pos).end()
            if end > pos:
                if breaks := src.count("\n", pos, end):
                    g.run += breaks
                    g.nl = max(g.nl, g.run)
                pos = end
            if src.startswith("//", pos):
                newline = src.find("\n", pos)
                end = len(src) if newline < 0 else newline
                text = src[pos:end]
                if text.endswith("\r"):
                    text = text[:-1]
            elif src.startswith("/*", pos):
                depth = 0
                for m in _COMMENT_DELIMITER.finditer(src, pos):
                    depth += 1 if m[0] == "/*" else -1
                    if depth == 0:
                        end = m.end()
                        break
                text = src[pos:end].replace("\r\n", "\n")
            else:
                self.pos = pos
                return
            g.comments.append(_Comment(text, g.nl))
            g.nl = g.run = 0
            self.spans.append((pos, end))
            pos = end

    def after_item(self, g: _Gap) -> None:
        """What follows an item: comments, maybe a comma, comments."""
        self.trivia(g)
        if self.src.startswith(",", self.pos):
            self.pos += 1
            g.run = 0
            self.trivia(g)

    def value(self, v: Value) -> tuple[_Node, _Values | None]:
        """The node of the value at `pos`, and what is inside a container, whose opening bracket is at `pos` then;
        None for a scalar or a tag without a payload, which is read whole."""
        src = self.src
        pos = self.pos
        t = type(v)
        if t is String:
            assert isinstance(v, String)
            if src.startswith('"""', pos):
                self.pos = _match_block_body(src, pos + 3).end() + 3
                node = _Node(_STRING)
            else:
                self.pos = _match_quoted(src, pos).end()
                node = _Node(_STRING, src[pos : self.pos])
            node.string = v.value
            return node, None
        if t is Number:
            m = HEX_LITERAL.match(src, pos) or BIN_LITERAL.match(src, pos) or DEC_LITERAL.match(src, pos)
            assert m is not None
            self.pos = m.end()
            return _Node(_NUMBER, m[0]), None
        if t is Bytes:
            self.pos = src.index('"', pos + 2) + 1
            return _Node(_BYTES, src[pos : self.pos]), None
        if t is Array:
            assert isinstance(v, Array)
            return _Node(_ARRAY), _unkeyed(v.items)
        if t is Record:
            assert isinstance(v, Record)
            return _Node(_RECORD), iter(v.fields.items())
        assert isinstance(v, Variant)
        node = _Node(_VARIANT)
        node.tag = v.tag
        self.pos = pos + len(v.tag)
        if not v.args:
            return node, None
        self.pos = match_blanks(src, self.pos).end()
        if src.startswith("{", self.pos):
            node.form = _BRACES
            assert isinstance(v.args[0], Record)
            return node, iter(v.args[0].fields.items())
        node.form = _PARENS
        return node, _unkeyed(v.args)


# ── the tree of values built in code ─────────────────────────


class _Builder:
    """The tree of values that exist (built in code or parsed): they are within the limits they were built with,
    so nothing is checked (spec §11, "Writers apply no limits"), but for the safety net: a value changed after
    it was built, with more values or more levels than it had then, is `value-changed` at the top-level value."""

    __slots__ = ("max_depth", "max_nodes", "nodes", "root")

    def __init__(self) -> None:
        self.root: tuple[PathKey, ...] = ()
        """The path of the top-level value being written: where `value-changed` is reported."""
        self.nodes = 0
        """The values written so far for the top-level value."""
        self.max_nodes = 0
        self.max_depth = 0
        """The size and depth the top-level value had when it was built."""

    def value(self, v: Value, root: tuple[PathKey, ...]) -> _Node:
        """The tree of one top-level value, at `root`: its nodes are counted on their own."""
        self.root = root
        self.nodes = 0
        self.max_nodes, self.max_depth = size_of(v), depth_of(v)
        self.count(1)
        top, inside = self.node(v)
        # Each container's node is put in its place when it is met, and filled later.
        unfilled = [(top, inside, 0)] if inside is not None else []
        while unfilled:
            node, values, depth = unfilled.pop()
            self.enter(depth)
            for key, x in values:
                item = _Item(False, [])
                item.key = key
                item.node, inside = self.node(x)
                node.items.append(item)
                if inside is not None:
                    unfilled.append((item.node, inside, depth + 1))
        return top

    def count(self, n: int) -> None:
        """`n` more values written (spec §7): counted a container's children at a time, before they are built."""
        self.nodes += n
        if self.nodes > self.max_nodes:
            raise changed(self.root)

    def enter(self, depth: int) -> None:
        """Start a container at `depth`, one level deeper."""
        if depth + 1 > self.max_depth:
            raise changed(self.root)

    def node(self, v: Value) -> tuple[_Node, _Values | None]:
        """The node of `v`, and what is inside a container, counted; None for a scalar or a tag without a payload."""
        if type(v) is String:
            node = _Node(_STRING)
            node.string = v.value
            return node, None
        if type(v) is Number:
            return _Node(_NUMBER, v.text), None
        if type(v) is Record:
            self.count(len(v.fields))
            return _Node(_RECORD), iter(v.fields.items())
        if type(v) is Array:
            self.count(len(v.items))
            return _Node(_ARRAY), _unkeyed(v.items)
        if type(v) is Bytes:
            return _Node(_BYTES, f'x"{v.data.hex()}"'), None
        assert type(v) is Variant
        node = _Node(_VARIANT)
        node.tag = v.tag
        args = v.args
        if not args:
            return node, None
        self.count(len(args))
        if len(args) == 1 and type(record := args[0]) is Record:
            # `Tag { … }`: the record is the payload's one level, and one value written.
            node.form = _BRACES
            self.count(len(record.fields))
            return node, iter(record.fields.items())
        node.form = _PARENS
        return node, _unkeyed(args)


# ── the printer ──────────────────────────────────────────────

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


def _spelling(text: str) -> str:
    """A scalar as written in the source, with raw U+2028 and U+2029 escaped: no layout writes them raw."""
    if "\u2028" in text or "\u2029" in text:
        return text.replace("\u2028", "\\u{2028}").replace("\u2029", "\\u{2029}")
    return text


_Todo: TypeAlias = str | tuple[_Node, int, int, int]
"""What is left to write in the pretty layout: text, or a value, as the arguments of `_Printer.open`."""


class _Printer:
    """Writes a tree in a layout. A container's text and the values in it are put on a stack, to be written in turn."""

    __slots__ = ("indent", "indents", "minimised", "out", "stream", "width")

    def __init__(self, style: Style, indent: int, width: int, stream: bool) -> None:
        self.out: list[str] = []
        self.indent = indent
        self.width = width
        self.stream = stream
        self.minimised = style == "minimised"
        self.indents: list[str] = []

    def lines(self, items: list[_Item]) -> str:
        """Compact and minimised: each top-level item on its line, with a comma after each in a stream."""
        end = ",\n" if self.stream or len(items) > 1 else "\n"
        for item in items:
            self.compact(item.node)
            self.out.append(end)
        return "".join(self.out)

    def pretty(self, items: list[_Item], dangling: list[_Comment]) -> str:
        stream = self.stream or len(items) > 1
        out = self.out
        first = True
        multiline = False
        for i, item in enumerate(items):
            first = self.leading(out, item, 0, first, i > 0 and multiline)
            start = len(out)
            self.value(item, 0, stream)
            multiline = stream and any("\n" in s for s in out[start:])
            self.after(out, item, stream)
        self.comments(out, dangling, 0, first)
        return "".join(out)

    def pad(self, level: int) -> str:
        """The indentation of `level`."""
        indents = self.indents
        while len(indents) <= level:
            indents.append(" " * (len(indents) * self.indent))
        return indents[level]

    def blank_line(self, out: list[Any], blank: bool, first: bool) -> bool:
        """A blank line if one is wanted and this isn't the first thing in its container."""
        if blank and not first:
            out.append("\n")
        return False

    def comments(self, out: list[Any], cs: list[_Comment], level: int, first: bool) -> bool:
        """Comments on lines of their own."""
        for c in cs:
            first = self.blank_line(out, c.nl >= 2, first)
            out += (self.pad(level), c.text, "\n")
        return first

    def leading(self, out: list[Any], item: _Item, level: int, first: bool, force: bool) -> bool:
        """The comments above an item and the blank line before it; `force` asks for a blank line
        before whatever comes first."""
        for i, c in enumerate(item.leading):
            first = self.blank_line(out, c.nl >= 2 or (force and i == 0), first)
            out += (self.pad(level), c.text, "\n")
        return self.blank_line(out, item.blank or (force and not item.leading), first)

    def after(self, out: list[Any], item: _Item, comma: bool) -> None:
        """What follows an item's value in the pretty layout, to the end of its line."""
        if comma:
            out.append(",")
        for c in item.trailing:
            out += (" ", c.text)
        out.append("\n")

    def value(self, item: _Item, level: int, comma: bool) -> None:
        """A top-level item's value in the pretty layout, everything in it included."""
        out = self.out
        todo: list[_Todo] = [(item.node, level, len(self.pad(level)), 1 if comma else 0)]
        out.append(self.pad(level))
        while todo:
            x = todo.pop()
            if type(x) is str:
                out.append(x)
            else:
                assert type(x) is tuple
                todo += reversed(self.open(*x))

    def open(self, n: _Node, level: int, col: int, suffix: int) -> list[_Todo]:
        """A value in the pretty layout, starting at column `col` (in code points), with `suffix`
        characters to follow it on its last line: written, but for the entries of a container, which are returned."""
        kind = n.kind
        if kind == _STRING and "\n" in n.string:
            self.block_string(n.string, level)
        elif kind == _RECORD:
            return self.container("{", "}", n, level)
        elif kind == _ARRAY:
            if n.items and (w := self.inline_width(n)) >= 0 and col + w + suffix <= self.width:
                self.compact(n)
            else:
                return self.container("[", "]", n, level)
        elif kind == _VARIANT:
            if n.form == _BARE:
                self.out.append(n.tag)
            elif n.form == _BRACES:
                self.out.append(n.tag + " ")
                return self.container("{", "}", n, level)
            elif (w := self.inline_width(n)) >= 0 and col + w + suffix <= self.width:
                self.compact(n)
            else:
                self.out.append(n.tag)
                return self.container("(", ")", n, level)
        else:
            self.out.append(self.scalar(n))
        return []

    def container(self, open_: str, close: str, n: _Node, level: int) -> list[_Todo]:
        """A record, array or payload, one entry per line."""
        if not n.items and not n.dangling:
            return [open_ + close]
        out: list[_Todo] = [open_ + "\n"]
        first = True
        pad = self.pad(level + 1)
        for item in n.items:
            if item.blank or item.leading:
                self.leading(out, item, level + 1, first, False)
            first = False
            before = pad if item.key is None else f"{pad}{key_text(item.key)}: "
            node = item.node
            if node.kind < _ARRAY and "\n" not in node.string:
                out.append(before + self.scalar(node))
            else:
                out += (before, (node, level + 1, len(before), 1))
            if item.trailing:
                self.after(out, item, True)
            else:
                out.append(",\n")
        self.comments(out, n.dangling, level + 1, first)
        out += (self.pad(level), close)
        return out

    def inline_width(self, n: _Node) -> int:
        """The width of a value on one line, as compact writes it, or -1 if pretty never writes it on one
        line: it holds a non-empty record, a non-scalar array, a multi-line string or a comment."""
        if n.iw == 0:
            for x in _innermost_first(n):
                x.iw = self.measure(x) + 1 or -1
        return max(n.iw - 1, -1)

    def scalar_width(self, n: _Node) -> int:
        """The width of a scalar value on one line, or -1 if it is not a scalar (any record, any array,
        any record variant, a multi-line string, or holding a comment)."""
        if n.sw == 0:
            for x in _innermost_first(n):
                x.sw = self.measure_scalar(x) + 1 or -1
        return max(n.sw - 1, -1)

    def measure_scalar(self, n: _Node) -> int:
        kind = n.kind
        if kind == _STRING:
            if "\n" in n.string:
                return -1
            return len(quote(n.string) if n.text is None else _spelling(n.text))
        if kind in (_RECORD, _ARRAY):
            return -1
        if kind == _VARIANT:
            if n.form == _BARE:
                return len(n.tag)
            if n.form == _BRACES or n.dangling:
                return -1
            w = len(n.tag) + 2 * len(n.items)
            for item in n.items:
                if item.leading or item.trailing:
                    return -1
                a = self.scalar_width(item.node)
                if a < 0:
                    return -1
                w += a
            return w
        assert n.text is not None
        return len(n.text)

    def measure(self, n: _Node) -> int:
        kind = n.kind
        if kind == _STRING:
            if "\n" in n.string:
                return -1
            return len(quote(n.string) if n.text is None else _spelling(n.text))
        if kind == _RECORD:
            return 2 if not n.items and not n.dangling else -1
        if kind == _ARRAY:
            if n.dangling:
                return -1
            if not n.items:
                return 2
            w = 2 * len(n.items)
            for item in n.items:
                if item.leading or item.trailing:
                    return -1
                a = self.scalar_width(item.node)
                if a < 0:
                    return -1
                w += a
            return w
        if kind == _VARIANT:
            if n.form == _BARE:
                return len(n.tag)
            if n.form == _BRACES:
                return len(n.tag) + 3 if not n.items and not n.dangling else -1
            if n.dangling:
                return -1
            w = len(n.tag) + 2 * len(n.items)
            for item in n.items:
                if item.leading or item.trailing:
                    return -1
                a = self.inline_width(item.node)
                if a < 0:
                    return -1
                w += a
            return w
        assert n.text is not None
        return len(n.text)

    def scalar(self, n: _Node) -> str:
        """A number, byte string or single-line string."""
        return quote(n.string) if n.text is None else _spelling(n.text)

    def compact(self, n: _Node) -> None:
        """A value on one line, with the spacing of the compact layout or of the minimised one."""
        out = self.out
        tight = self.minimised
        comma = "," if tight else ", "
        colon = ":" if tight else ": "
        item = _Item(False, [])
        item.node = n
        items, close, before = iter((item,)), "", ""
        open_: list[tuple[Iterator[_Item], str]] = []
        while True:
            for item in items:
                x = item.node
                if item.key is not None:
                    before += key_text(item.key) + colon
                kind = x.kind
                if kind < _ARRAY:
                    out.append(before + self.scalar(x))
                    before = comma
                    continue
                if kind == _VARIANT:
                    before += x.tag
                    if x.form == _BARE:
                        out.append(before)
                        before = comma
                        continue
                    if x.form == _BRACES and not tight:
                        before += " "
                open_.append((items, close))
                if kind == _RECORD or x.form == _BRACES:
                    opener, close = ("{", "}") if tight or not x.items else ("{ ", " }")
                else:
                    opener, close = "[]" if kind == _ARRAY else "()"
                out.append(before + opener)
                items, before = iter(x.items), ""
                break
            else:
                out.append(close)
                if not open_:
                    return
                items, close = open_.pop()
                before = comma

    def block_string(self, s: str, level: int) -> None:
        """A string with line feeds as a `\"\"\"` block string, its content one level deeper than the entry."""
        out = self.out
        pad = self.pad(level + 1)
        out.append('"""\n')
        for line in s.split("\n"):
            if line:
                out += (pad, _block_line(line))
            out.append("\n")
        out += (pad, '"""')


def _innermost_first(n: _Node) -> list[_Node]:
    """`n` and the positional payloads in it, in payloads alone, each after those in it: the width of a payload
    on one line is that of its arguments (a payload in an array is measured from the array)."""
    nodes = [n]
    for x in nodes:
        if x.kind == _VARIANT and x.form == _PARENS:
            nodes += (item.node for item in x.items if item.node.kind == _VARIANT and item.node.form == _PARENS)
    nodes.reverse()
    return nodes


# ── entry points ─────────────────────────────────────────────


def _no_room() -> HausSyntaxError:
    return HausSyntaxError(NO_ROOM, 0, 1, 1, "nesting-too-deep")


def _options(style: object, indent: object, width: object, stream: object) -> None:
    if style not in _STYLES:
        raise ValueError(f"style must be 'pretty', 'compact' or 'minimised', not {style!r}")
    for name, n in (("indent", indent), ("width", width)):
        if isinstance(n, bool) or not isinstance(n, int) or n < 0:
            raise ValueError(f"{name} must be a whole number of at least 0, not {n!r}")
    if not isinstance(stream, bool):
        raise ValueError(f"stream must be True or False, not {stream!r}")


def _native_options(indent: int, width: int) -> bool:
    """Whether the native core (_accel.py) writes with these options: an indent of at most 65536 spaces (more fails
    for lack of memory, which the pure code reports as a `MemoryError`) and a width of at most 2**62."""
    return indent <= 1 << 16 and width <= 1 << 62


def _text(text: str | bytes) -> str:
    """The text of a file given as a `str` or as UTF-8 bytes."""
    if isinstance(text, str):
        return text
    try:
        return text.decode("utf-8")
    except UnicodeDecodeError as e:
        valid = text[: e.start].decode("utf-8")
        raise HausSyntaxError.at(valid, len(valid), "invalid-utf8", "invalid UTF-8") from None


def _scan(text: str | bytes, limits: Limits) -> tuple[_Scanner, list[_Item], list[_Comment]]:
    src = _text(text)
    values = Parser(src, limits).parse_sequence()
    scanner = _Scanner(src)
    items, dangling = scanner.file(values)
    return scanner, items, dangling


@needs_room(_no_room)
def format(
    text: str | bytes,
    *,
    style: Style = "pretty",
    indent: int = 2,
    width: int = 80,
    stream: bool = False,
    limits: Limits = DEFAULT_LIMITS,
) -> str:
    """Reformat haus text in a standard layout (spec §11): one value, or a stream with a comma after each.

    Numbers, byte strings and `"…"` strings keep their spelling (`0xFF` stays `0xFF`); keys are
    written bare when they can be. The pretty layout keeps comments and blank lines (at most one in
    a row); compact and minimised drop them (see `has_comments` for tools that rewrite files in
    place). Formatting the result again changes nothing, and every layout holds the same values as
    the input. Bytes must be UTF-8.

    `indent` is the number of spaces per level in the pretty layout, and `width` the line width in
    code points (counting the comma after the entry) up to which a scalar array such as `["a", "b"]`
    or a positional payload such as `Money(7.90, EUR)` stays on one line. Both are taken as given:
    an indent of 0 doesn't indent, and with a width of 0 every positional payload and non-empty
    array is broken over lines.

    `stream=True` says the file is a stream, in every layout: every top-level item is followed by a
    comma, a single one too, so a log with one entry so far keeps the comma the next one is appended
    after (in pretty the comma counts toward the width). Without it a single item has no comma;
    a file of several items, or of none, is written the same either way.

        >>> format('{ "a": 0xFF, b: [1, 2] } // ok', style="compact")
        '{ a: 0xFF, b: [1, 2] }\\n'
        >>> format("Entry { at: 1 }", style="compact", stream=True)
        'Entry { at: 1 },\\n'

    Raises `HausSyntaxError` if `text` isn't valid haus within `limits` (the parser's error, with its
    code and position), and `ValueError` for an unknown style or a negative indent or width.
    """
    _options(style, indent, width, stream)
    if (core := _accel.native) is not None and _native_options(indent, width) and (args := native_limits(limits)):
        out = core.format(text, style, indent, width, stream, *args)
        if out is not None:
            return out
    _, items, dangling = _scan(text, limits)
    printer = _Printer(style, indent, width, stream)
    return printer.pretty(items, dangling) if style == "pretty" else printer.lines(items)


@needs_room(_no_room)
def has_comments(text: str | bytes, *, limits: Limits = DEFAULT_LIMITS) -> bool:
    """Whether haus text has comments, which the compact and minimised layouts drop.

    A tool that rewrites a file in place in those layouts must refuse when it has comments, unless
    asked to drop them (spec §11). Raises `HausSyntaxError` if `text` isn't valid haus within `limits`.

        >>> has_comments('{ a: "// not one" }'), has_comments("{ a: 1 } // why")
        (False, True)
    """
    if (core := _accel.native) is not None and (args := native_limits(limits)):
        found = core.has_comments(text, *args)
        if found is not None:
            return found
    return bool(_scan(text, limits)[0].spans)


def stringify_all(
    values: Iterable[Value],
    *,
    style: Style = "pretty",
    indent: int = 2,
    width: int = 80,
    stream: bool = False,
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
    it, spec §7, §11), so writing is total: the only error is an option that isn't one (`ValueError`), and
    the safety net for a value changed after it was built (`haus.HausEncodeError` `value-changed`, at
    `$[i]` for the i-th value, also when there is one value, `$[0]`).
    """
    return _written(values, style, indent, width, stream, indexed=True)


@needs_room(no_room_to_write)
def _written(values: Iterable[Value], style: Style, indent: int, width: int, stream: bool, *, indexed: bool) -> str:
    """`stringify_all`; its errors under `$[i]` if `indexed`, else (one value, `stringify`) under `$`."""
    _options(style, indent, width, stream)
    if (core := _accel.native) is not None and _native_options(indent, width):
        values = tuple(values)
        out = core.stringify(values, style, indent, width, stream)
        if out is not None:
            return out
    builder = _Builder()
    items: list[_Item] = []
    for i, v in enumerate(values):
        item = _Item(False, [])
        item.node = builder.value(v, (i,) if indexed else ())
        items.append(item)
    printer = _Printer(style, indent, width, stream)
    return printer.pretty(items, []) if style == "pretty" else printer.lines(items)


def stringify(
    value: Value,
    *,
    style: Style = "pretty",
    indent: int = 2,
    width: int = 80,
) -> str:
    """Write one value in a layout (spec §11), without a line break after it.

        >>> from haus import Array, Number, Record, String, Variant
        >>> order = Record({"id": Number("7"), "total": Variant("Money", (Number("44.40"), Variant("EUR")))})
        >>> print(stringify(order))
        {
          id: 7,
          total: Money(44.40, EUR),
        }
        >>> stringify(order, style="minimised")
        '{id:7,total:Money(44.40,EUR)}'

    See `stringify_all` for the options and errors.
    """
    return _written((value,), style, indent, width, False, indexed=False)[:-1]
