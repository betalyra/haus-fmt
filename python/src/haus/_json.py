"""JSON (spec §16): a strict I-JSON reader that keeps numbers exact, a writer,
and the forms that need no schema: the JSON import (§16.1) and self-describing
JSON (§16.2). Schema-based JSON (§16.3) is in `_decode`.

    >>> read_json('{"price": 19.90, "tags": ["a"]}', Limits())
    {'price': JsonNumber(text='19.90'), 'tags': ['a']}
    >>> write_json(envelope(self_describing(Number("19.90"))))
    '{"_haus":1,"_value":{"_num":"19.90"}}'
"""

from __future__ import annotations

import base64
import binascii
import codecs
import json
import re
from collections.abc import Callable, Iterable, Iterator, Mapping
from dataclasses import dataclass
from itertools import islice
from typing import Any, Final, Never, TypeAlias, TypeVar, cast

from ._error_codes import ErrorCode
from ._errors import NO_ROOM_FOR_JSON, UNPAIRED_SURROGATE, HausJsonError, PathKey, needs_room, unpaired_surrogate
from ._number import number_limit_issue
from ._parser import Limits
from ._scan import NORMALIZED_NUMBER, TAG, quote_for_message
from ._stream import Readable, chunks_of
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

R = TypeVar("R")


@dataclass(frozen=True, slots=True)
class JsonNumber:
    """A JSON number as its normalized literal (spec §2): never rounded through a float."""

    text: str


Json: TypeAlias = "bool | str | JsonNumber | list[Json] | dict[str, Json] | None"
"""A JSON value as read: objects are dicts (no duplicate names), numbers are `JsonNumber`s."""

# ── reading JSON text ────────────────────────────────────────

_WHITESPACE = re.compile(r"[ \t\n\r]*+")
_NUMBER = re.compile(r"-?(?:0|[1-9][0-9]*+)(?:\.[0-9]++)?(?:[eE][+-]?[0-9]++)?")
_NUMBER_EXPONENT = re.compile(r"[eE]([+-]?)0*([0-9]+)$")
_PLAIN_RUN = re.compile(r'[^"\\\x00-\x1f\ud800-\udfff]*+')
_STRICT_RUN = re.compile(r'[^"\\\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069\ud800-\udfff]*+')
"""A run of characters self-describing JSON allows raw: no DEL, C1 or bidi controls either (spec §16)."""
_BIDI = re.compile(r"[\u202a-\u202e\u2066-\u2069]")
_HEX4 = re.compile(r"[0-9A-Fa-f]{4}")
_SURROGATE = re.compile(r"[\ud800-\udfff]")
_ESCAPES: Final = {'"': '"', "\\": "\\", "/": "/", "b": "\b", "f": "\f", "n": "\n", "r": "\r", "t": "\t"}


def json_number(text: str) -> str | None:
    """The normalized literal (spec §2) of a JSON number `text` (`1E+05` → `1e5`), or None if it isn't one."""
    if not _NUMBER.fullmatch(text):
        return None
    if (m := _NUMBER_EXPONENT.search(text)) is None:
        return text
    sign = "-" if m[1] == "-" and m[2] != "0" else ""
    return f"{text[: m.start()]}e{sign}{m[2]}"


def json_number_issue(text: str, limits: Limits) -> tuple[ErrorCode, str] | None:
    """Why the JSON number literal `text` is beyond the limits of spec §7 (its length, its exponent), or None."""
    if len(text) > limits.max_number_length:
        return "number-too-long", f"number literal longer than {limits.max_number_length} characters"
    if (m := _NUMBER_EXPONENT.search(text)) and (len(m[2]) > 15 or int(m[2]) > limits.max_exponent):
        return "exponent-too-large", f"exponent larger than {limits.max_exponent}"
    return None


def string_length_issue(s: str, limits: Limits) -> tuple[ErrorCode, str] | None:
    """Why the haus string `s` is beyond the string limit (spec §7), counted after escapes are read (§16)."""
    if len(s) > limits.max_string_length:
        return "string-too-long", f"string longer than {limits.max_string_length} characters"
    return None


def key_length_issue(k: str, limits: Limits) -> tuple[ErrorCode, str] | None:
    """Why the record key `k` is beyond the string limit (spec §7), counted after escapes are read (§16)."""
    if len(k) > limits.max_string_length:
        return "key-too-long", f"key longer than {limits.max_string_length} characters"
    return None


class _Container:
    """An object or array being read, with the member name whose value comes next."""

    __slots__ = ("close", "items", "key")

    def __init__(self, items: list[Json] | dict[str, Json]) -> None:
        self.items = items
        self.close = "]" if isinstance(items, list) else "}"
        self.key = ""

    def add(self, value: Json) -> None:
        if isinstance(self.items, list):
            self.items.append(value)
        else:
            self.items[self.key] = value


class _Reader:
    """A reader of one JSON text (RFC 8259, restricted to I-JSON, RFC 7493).

    Iterative, with a stack of open containers: the nesting depth is limited only by `max_depth`.
    """

    __slots__ = ("limits", "max_depth", "pos", "run", "text")

    def __init__(self, text: str, limits: Limits, max_depth: int, bom: bool, strict: bool) -> None:
        self.text: str = text
        self.limits: Limits = limits
        self.max_depth: int = max_depth
        self.pos: int = 1 if bom and text.startswith("\ufeff") else 0
        """A leading byte order mark is ignored, as in haus (spec §16), where `bom` allows one."""
        self.run: re.Pattern[str] = _STRICT_RUN if strict else _PLAIN_RUN
        """What a string may hold raw: with `strict`, no DEL, C1 or bidi controls (self-describing JSON)."""

    def fail(
        self,
        code: ErrorCode,
        reason: str,
        pos: int | None = None,
        *,
        expected: str | None = None,
        found: str | None = None,
    ) -> Never:
        at = self.pos if pos is None else pos
        raise HausJsonError.at(self.text, at, code, reason, expected=expected, found=found)

    def syntax(self, expected: str, reason: str, pos: int | None = None) -> Never:
        """Text that isn't JSON: `expected` should be at `pos` (here by default)."""
        at = self.pos if pos is None else pos
        c = self.text[at : at + 1]
        found = "end of input" if c == "" else f"U+{ord(c):04X}" if c < " " else f"'{quote_for_message(c)}'"
        self.fail("json-syntax", reason, at, expected=expected, found=found)

    def skip(self) -> None:
        m = _WHITESPACE.match(self.text, self.pos)
        assert m is not None
        self.pos = m.end()

    def document(self) -> Json:
        text = self.text
        open_: list[_Container] = []
        self.skip()
        while True:
            # A value starts here: a scalar, or a container that may be empty.
            c = text[self.pos : self.pos + 1]
            value: Json
            if c in ("{", "["):
                if len(open_) >= self.max_depth:
                    self.fail("nesting-too-deep", f"nesting deeper than {self.max_depth} levels")
                self.pos += 1
                self.skip()
                container = _Container({} if c == "{" else [])
                if text.startswith(container.close, self.pos):
                    self.pos += 1
                    value = container.items
                else:
                    open_.append(container)
                    if c == "{":
                        self.member_name(container)
                    continue
            else:
                value = self.scalar(c)
            # The value is complete: add it to its container, closing the containers it completes.
            while True:
                if not open_:
                    self.skip()
                    if self.pos < len(text):
                        self.syntax("the end of the JSON text", "unexpected text after the JSON value")
                    return value
                top = open_[-1]
                top.add(value)
                self.skip()
                c = text[self.pos : self.pos + 1]
                self.pos += 1
                if c == ",":
                    self.skip()
                    if isinstance(top.items, dict):
                        self.member_name(top)
                    break
                if c != top.close:
                    self.syntax(f"',' or '{top.close}'", f"expected ',' or '{top.close}'", self.pos - 1)
                value = open_.pop().items

    def member_name(self, container: _Container) -> None:
        """`"name":` in an object; the name must be new."""
        start = self.pos
        if not self.text.startswith('"', start):
            self.syntax("a member name", "expected a member name (a string)")
        key = self.string()
        if key in container.items:
            self.fail("duplicate-key", f'duplicate member name "{quote_for_message(key)}"', start)
        self.skip()
        if not self.text.startswith(":", self.pos):
            self.syntax("':'", "expected ':' after the member name")
        self.pos += 1
        self.skip()
        container.key = key

    def scalar(self, c: str) -> Json:
        text, pos = self.text, self.pos
        match c:
            case '"':
                return self.string()
            case "t" if text.startswith("true", pos):
                self.pos += 4
                return True
            case "f" if text.startswith("false", pos):
                self.pos += 5
                return False
            case "n" if text.startswith("null", pos):
                self.pos += 4
                return None
            case "-" | "0" | "1" | "2" | "3" | "4" | "5" | "6" | "7" | "8" | "9":
                return self.number()
            case "":
                self.syntax("a JSON value", "unexpected end of the JSON text, expected a value")
            case _:
                self.syntax("a JSON value", f"unexpected {json.dumps(c)}, expected a JSON value")

    def number(self) -> JsonNumber:
        m = _NUMBER.match(self.text, self.pos)
        if m is None:
            self.syntax("a JSON value", "invalid number")
        if (issue := json_number_issue(m[0], self.limits)) is not None:
            self.fail(*issue)
        normalized = json_number(m[0])
        assert normalized is not None
        self.pos = m.end()
        return JsonNumber(normalized)

    def string(self) -> str:
        """A string token. Its length isn't checked here: limits count the haus value (§16), and a
        JSON string can be a member name of the form (`"_value"`), a number (`"_num"`) or base64."""
        text = self.text
        start = self.pos
        self.pos += 1
        parts: list[str] = []
        while True:
            m = self.run.match(text, self.pos)
            assert m is not None
            if m.end() > m.start():
                parts.append(m[0])
            self.pos = m.end()
            c = text[self.pos] if self.pos < len(text) else ""
            if c == '"':
                self.pos += 1
                break
            if c == "\\":
                parts.append(self.escape())
            elif c == "":
                self.fail("unterminated-string", "unterminated string", start)
            elif _SURROGATE.match(c):
                self.fail("unpaired-surrogate", "a lone surrogate (not Unicode text)")
            elif _BIDI.match(c):
                self.fail(
                    "bidi-control", f"raw bidirectional control U+{ord(c):04X} in a string (write it as an escape)"
                )
            else:
                self.fail(
                    "control-character", f"raw control character U+{ord(c):04X} in a string (write it as an escape)"
                )
        return "".join(parts)

    def escape(self) -> str:
        text, at = self.text, self.pos
        c = text[at + 1 : at + 2]
        if c != "u":
            if c not in _ESCAPES:
                self.fail("invalid-escape", "invalid escape")
            self.pos += 2
            return _ESCAPES[c]
        unit = self.hex4(at + 2)
        if 0xDC00 <= unit <= 0xDFFF:
            self.fail("unpaired-surrogate", "an unpaired surrogate in a \\u escape")
        if 0xD800 <= unit <= 0xDBFF:
            low = self.hex4(at + 8) if text.startswith("\\u", at + 6) else -1
            if not 0xDC00 <= low <= 0xDFFF:
                self.fail("unpaired-surrogate", "an unpaired surrogate in a \\u escape")
            self.pos = at + 12
            return chr(0x10000 + ((unit - 0xD800) << 10) + (low - 0xDC00))
        self.pos = at + 6
        return chr(unit)

    def hex4(self, pos: int) -> int:
        if not _HEX4.match(self.text, pos):
            self.fail("invalid-unicode-escape", "expected four hex digits after \\u", pos)
        return int(self.text[pos : pos + 4], 16)


def json_text(data: str | bytes) -> str:
    """The text of JSON input: bytes must be UTF-8, and a `str` Unicode text (no lone surrogate)."""
    if isinstance(data, str):
        if (at := unpaired_surrogate(data)) is not None:
            raise HausJsonError.at(data, at, "invalid-utf8", UNPAIRED_SURROGATE)
        return data
    try:
        return data.decode("utf-8")
    except UnicodeDecodeError as e:
        valid = data[: e.start].decode("utf-8")
        raise HausJsonError.at(valid, len(valid), "invalid-utf8", "invalid UTF-8") from None


def read_json(
    data: str | bytes,
    limits: Limits,
    max_depth: int | None = None,
    *,
    bom: bool = True,
    strict: bool = False,
) -> Json:
    """One JSON text, read strictly: I-JSON (no duplicate names, no lone surrogates) within `limits`.

    Numbers are normalized literals. `max_depth` (objects and arrays) is `limits.max_depth` by default.
    A leading byte order mark is ignored if `bom`: in JSON Lines only at the start of the stream.
    With `strict` (self-describing JSON), raw DEL, C1 and bidi controls in strings are errors too.
    """
    text = json_text(data)
    return _Reader(text, limits, limits.max_depth if max_depth is None else max_depth, bom, strict).document()


def schema_json_depth(limits: Limits) -> int:
    """The JSON nesting read for schema-based JSON (§16.3).

    Up to four JSON levels make one haus level (`Tag { … }` is `{"_tag": …, "_args": [{"_rec": {…}}]}`),
    and a number one more (`{"_num": …}`). The haus depth is then checked against `limits`.
    """
    return 4 * limits.max_depth + 1


def haus_json_depth(limits: Limits) -> int:
    """The JSON nesting read for self-describing JSON (§16.2): one more level than schema-based JSON, the envelope."""
    return schema_json_depth(limits) + 1


# ── writing JSON text ────────────────────────────────────────


@dataclass(frozen=True, slots=True)
class _Text:
    """Text to write as it is: punctuation between the parts of a container."""

    text: str


def write_json(j: Json) -> str:
    """JSON text on one line, without spaces; strings as UTF-8 (`"`, `\\` and controls escaped, spec §16).

    Iterative, so any nesting can be written.
    """
    out: list[str] = []
    work: list[Json | _Text] = [j]
    while work:
        match work.pop():
            case _Text(text):
                out.append(text)
            case None:
                out.append("null")
            case True:
                out.append("true")
            case False:
                out.append("false")
            case str() as s:
                out.append(_string(s))
            case JsonNumber(text):
                out.append(text)
            case list() as items:
                out.append("[")
                work.append(_Text("]"))
                for i in range(len(items) - 1, -1, -1):
                    work.append(items[i])
                    if i:
                        work.append(_Text(","))
            case dict() as members:
                out.append("{")
                work.append(_Text("}"))
                pairs = list(members.items())
                for i in range(len(pairs) - 1, -1, -1):
                    k, x = pairs[i]
                    work.append(x)
                    work.append(_Text(_string(k) + ":"))
                    if i:
                        work.append(_Text(","))
    return "".join(out)


_UNSAFE = re.compile(r"[\x7f-\x9f\u2028-\u202e\u2066-\u2069]")
"""What writers escape besides C0 controls (§16): DEL, C1 and bidi controls, which could change what is
displayed, and U+2028 and U+2029, at which some software splits lines."""


def _string(s: str) -> str:
    return _UNSAFE.sub(lambda m: f"\\u{ord(m[0]):04x}", json.dumps(s, ensure_ascii=False))


# ── haus values without a schema (§16.1, §16.2) ─────────────
# With stacks of their own, not Python's: any nesting within the limits, wherever they are called from.

_TRUE, _FALSE, _NONE = Variant("True"), Variant("False"), Variant("None")
_HEX_BYTES = re.compile(r"(?:[0-9a-f]{2})*+")
_VERSION: Final = JsonNumber("1")
"""The version of self-describing JSON, `_haus` in its envelope (§16.2)."""


class _Open:
    """An array, record or payload being read: its parts left to read, and those read."""

    __slots__ = ("finish", "key", "parts", "path", "read")

    def __init__(
        self,
        parts: Iterator[tuple[PathKey, Json]],
        read: list[Value] | dict[str, Value],
        finish: Callable[[Any], Value],
        path: tuple[PathKey, ...] = (),
    ) -> None:
        self.parts = parts
        self.read = read
        self.finish = finish
        """The value of the parts read."""
        self.path = path
        """The steps from the container before this one to this one's parts, before `key`."""
        self.key: PathKey = 0
        """The part being read."""


class _Builder:
    """Builds a haus value from JSON, a container at a time (`start`), its errors with their paths."""

    __slots__ = ("limits", "open", "prefix")

    def __init__(self, limits: Limits, prefix: tuple[PathKey, ...]) -> None:
        self.limits = limits
        self.prefix = prefix
        self.open: list[_Open] = []

    def start(self, j: Json) -> Value | _Open:
        """The value of `j` if nothing is nested in it, else its container, opened."""
        raise NotImplementedError

    def fail(self, reason: str, code: ErrorCode, path: tuple[PathKey, ...] = ()) -> Never:
        """Fails at `path` in the JSON value being read."""
        steps = [step for x in self.open for step in (*x.path, x.key)]
        raise HausJsonError(reason, code=code, path=(*self.prefix, *steps, *path))

    def string(self, s: str) -> Value:
        if (issue := string_length_issue(s, self.limits)) is not None:
            self.fail(issue[1], issue[0])
        return string_unchecked(s)

    def build(self, j: Json) -> Value:
        while True:
            x = self.start(j)
            if type(x) is _Open:
                self.open.append(x)
            else:
                value = cast("Value", x)
                if not self.open:
                    return value
                self.add(value)
            while (part := next((top := self.open[-1]).parts, None)) is None:
                self.open.pop()
                value = top.finish(top.read)
                if not self.open:
                    return value
                self.add(value)
            key, j = part
            if type(key) is str and (issue := key_length_issue(key, self.limits)) is not None:
                top = self.open.pop()
                self.fail(issue[1], issue[0], top.path)
            top.key = key

    def add(self, value: Value) -> None:
        top = self.open[-1]
        if type(top.read) is dict:
            top.read[cast("str", top.key)] = value
        else:
            cast("list[Value]", top.read).append(value)


def _array(items: list[Value]) -> Value:
    return array_unchecked(tuple(items))


class _Imported(_Builder):
    """The JSON import (§16.1)."""

    __slots__ = ("depth",)

    def __init__(self, limits: Limits, prefix: tuple[PathKey, ...], depth: int | None) -> None:
        super().__init__(limits, prefix)
        self.depth = depth
        """How deep the value is in another one: its containers count from here. None: the reader counted them."""

    def start(self, j: Json) -> Value | _Open:
        match j:
            case None:
                return _NONE
            case True:
                return _TRUE
            case False:
                return _FALSE
            case str():
                return self.string(j)
            case JsonNumber(text):
                return number_unchecked(text)
            case list() | dict():
                if self.depth is not None and self.depth + len(self.open) >= self.limits.max_depth:
                    self.fail(f"nesting deeper than {self.limits.max_depth} levels", "nesting-too-deep")
                if isinstance(j, list):
                    return _Open(enumerate(j), [], _array)
                return _Open(iter(j.items()), {}, record_unchecked)


def imported(j: Json, limits: Limits, depth: int | None = None, path: tuple[PathKey, ...] = ()) -> Value:
    """Any JSON as a haus value, the JSON import (§16.1): objects are records, `null` is `None`.

    Nothing in the data is special: `{"_tag": "A"}` is a record. Strings and keys are checked against
    `limits` (`HausJsonError` with the path, after `path`). With `depth`, the levels `j` is in already,
    its nesting is checked too; without it, the reader has limited it.
    """
    return _Imported(limits, path, depth).build(j)


def envelope(j: Json) -> Json:
    """A self-describing value in its envelope (§16.2): `{"_haus": 1, "_value": …}`, the form of a whole text."""
    return {"_haus": _VERSION, "_value": j}


def self_describing(v: Value) -> Json:
    """The self-describing form of a value (§16.2), without the envelope.

    The value must be valid (checked with the `Any` type).
    """
    # Each array and object is put in its place when it is met, and filled later.
    arrays: list[tuple[list[Json], tuple[Value, ...]]] = []
    records: list[tuple[dict[str, Json], Mapping[str, Value]]] = []

    def form(v: Value) -> Json:
        if type(v) is String:
            return v.value
        if type(v) is Number:
            return {"_num": v.text}
        if type(v) is Record:
            out: dict[str, Json] = {}
            records.append((out, v.fields))
            return {"_rec": out}
        if type(v) is Array:
            return array(v.items)
        if type(v) is Variant:
            return {"_tag": v.tag, "_args": array(v.args)} if v.args else {"_tag": v.tag}
        assert type(v) is Bytes
        return {"_bytes": v.data.hex()}

    def array(items: tuple[Value, ...]) -> list[Json]:
        out: list[Json] = []
        arrays.append((out, items))
        return out

    whole = form(v)
    while arrays or records:
        while arrays:
            values, items = arrays.pop()
            for x in items:
                values.append(form(x))
        while records:
            members, fields = records.pop()
            for k, x in fields.items():
                members[k] = form(x)
    return whole


def from_envelope(j: Json, limits: Limits, prefix: tuple[PathKey, ...] = ()) -> Value:
    """The value of a self-describing JSON text (§16.2): the envelope, then its value.

    Paths start at the envelope (`$._value._args[1]`), after `prefix`. Raises `HausJsonError` with the path.
    """
    reader = _SelfDescribing(limits, prefix)
    if not isinstance(j, dict) or len(j) != 2 or "_haus" not in j or "_value" not in j:
        reader.fail(f'expected the envelope {{"_haus": 1, "_value": …}}, found {describe(j)}')
    if j["_haus"] != _VERSION:
        reader.fail(
            f"expected version 1 of self-describing JSON in '_haus', found {describe(j['_haus'])}",
            "haus-json-version",
            ("_haus",),
        )
    return from_self_describing(j["_value"], limits, 0, (*prefix, "_value"))


def from_self_describing(j: Json, limits: Limits, depth: int = 0, path: tuple[PathKey, ...] = ()) -> Value:
    """The value whose self-describing form (§16.2, no envelope) is `j`, at nesting `depth`.

    Raises `HausJsonError` with the path (after `path`).
    """
    return _SelfDescribing(limits, path, depth).build(j)


class _SelfDescribing(_Builder):
    """The self-describing form (§16.2), without the envelope."""

    __slots__ = ("depth",)

    def __init__(self, limits: Limits, prefix: tuple[PathKey, ...], depth: int = 0) -> None:
        super().__init__(limits, prefix)
        self.depth = depth

    def fail(self, reason: str, code: ErrorCode = "haus-json-form", path: tuple[PathKey, ...] = ()) -> Never:
        super().fail(reason, code, path)

    def deeper(self, path: tuple[PathKey, ...] = ()) -> None:
        """Into a container (record, array or payload): one more level, at most `max_depth`."""
        if self.depth + len(self.open) >= self.limits.max_depth:
            self.fail(f"nesting deeper than {self.limits.max_depth} levels", "nesting-too-deep", path)

    def start(self, j: Json) -> Value | _Open:
        """A string, an array, `{"_rec": …}`, `{"_num": …}`, `{"_bytes": …}`, `{"_tag": …}` or
        `{"_tag": …, "_args": […]}`."""
        match j:
            case str():
                return self.string(j)
            case list():
                self.deeper()
                return _Open(enumerate(j), [], _array)
            case dict():
                return self.object(j)
            case _:
                self.fail(f"expected the self-describing form of a haus value, found {describe(j)}")

    def object(self, j: dict[str, Json]) -> Value | _Open:
        match j:
            case {"_rec": fields} if len(j) == 1:
                return self.record(fields, record_unchecked, ())
            case {"_num": text} if len(j) == 1:
                if not isinstance(text, str) or not NORMALIZED_NUMBER.fullmatch(text):
                    self.fail("expected a normalized number literal in '_num'", "haus-json-number", ("_num",))
                if (issue := number_limit_issue(text, self.limits)) is not None:
                    self.fail(issue[1], issue[0], ("_num",))
                return number_unchecked(text)
            case {"_bytes": digits} if len(j) == 1:
                if not isinstance(digits, str) or not _HEX_BYTES.fullmatch(digits):
                    self.fail("expected two lowercase hex digits per byte in '_bytes'", "haus-json-bytes", ("_bytes",))
                if len(digits) > self.limits.max_string_length:
                    limit = self.limits.max_string_length
                    self.fail(f"byte string longer than {limit} characters", "string-too-long", ("_bytes",))
                return bytes_unchecked(bytes.fromhex(digits))
            case {"_tag": tag} if len(j) == 1:
                return variant_unchecked(self.tag(tag))
            case {"_tag": tag, "_args": args} if len(j) == 2:
                return self.variant(self.tag(tag), args)
            case _:
                self.fail(f"expected the self-describing form of a haus value, found {describe(j)}")

    def variant(self, tag: str, args: Json) -> _Open:
        """A tag with its `_args`."""
        if not isinstance(args, list) or not args:
            reason = "'_args' must be a non-empty array (a tag without arguments has no '_args')"
            self.fail(reason, path=("_args",))
        match args:
            case [dict() as only] if len(only) == 1 and "_rec" in only:
                # `Tag { … }` is one level, as in the parser.
                return self.record(
                    only["_rec"], lambda out: variant_unchecked(tag, (record_unchecked(out),)), ("_args", 0)
                )
            case _:
                self.deeper()
                return _Open(enumerate(args), [], lambda out: variant_unchecked(tag, tuple(out)), ("_args",))

    def record(self, fields: Json, finish: Callable[[dict[str, Value]], Value], path: tuple[PathKey, ...]) -> _Open:
        if not isinstance(fields, dict):
            reason = f"expected the fields of a record (an object), found {describe(fields)}"
            self.fail(reason, path=(*path, "_rec"))
        self.deeper(path)
        return _Open(iter(fields.items()), {}, finish, (*path, "_rec"))

    def tag(self, tag: Json) -> str:
        if not isinstance(tag, str) or not TAG.fullmatch(tag):
            self.fail(f"expected a tag ([A-Z][A-Za-z0-9_]*) in '_tag', found {describe(tag)}", "invalid-tag")
        if len(tag) > self.limits.max_string_length:
            self.fail(f"tag longer than {self.limits.max_string_length} characters", "tag-too-long")
        return tag


def self_describing_arguments(tag: str, args: Json, limits: Limits, depth: int) -> Variant:
    """`tag` with the self-describing arguments `args` (no envelope), as the `_args` of an object."""
    return cast("Variant", from_self_describing({"_tag": tag, "_args": args}, limits, depth))


def describe_kind(j: Json) -> str:
    """What `describe` says without anything of the value itself."""
    match j:
        case None:
            return "null"
        case bool():
            return "a boolean"
        case str():
            return "a string"
        case JsonNumber():
            return "a number"
        case list():
            return "an array"
        case dict():
            return "an object"


def describe(j: Json) -> str:
    """A short description of a JSON value, for errors."""
    match j:
        case None:
            return "null"
        case bool():
            return "true" if j else "false"
        case str():
            return f'string "{quote_for_message(j, 31)}"'
        case JsonNumber(text):
            return f"number {quote_for_message(text, 31)}"
        case list():
            return "an array"
        case dict():
            keys = ", ".join(f'"{quote_for_message(k)}"' for k in islice(j, 3))
            return f"an object with {keys}" if keys else "an object"


# ── base64 (RFC 4648 §4, with padding) ───────────────────────

_BASE64 = re.compile(r"(?:[A-Za-z0-9+/]{4})*+(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?")


def from_base64(text: str) -> bytes | None:
    """The bytes of canonical padded base64, or None: other characters, missing padding or nonzero pad bits."""
    if not _BASE64.fullmatch(text):
        return None
    try:
        data = base64.b64decode(text, validate=True)
    except binascii.Error:
        return None
    return data if base64.b64encode(data).decode("ascii") == text else None


def to_base64(data: bytes) -> str:
    return base64.b64encode(data).decode("ascii")


# ── JSON Lines ───────────────────────────────────────────────


def json_lines(source: str | bytes | Readable | Iterable[str | bytes]) -> Iterator[str]:
    """The lines of JSON Lines, without their line feeds, from a text, a file or chunks split anywhere.

    A last line without a line feed is a line too; nothing after the last line feed is not. A line
    has no length limit of its own (spec §16): the limits apply to the value read from it.
    """
    decoder = codecs.getincrementaldecoder("utf-8")("strict")
    pending = ""
    line = 1
    for chunk in [source] if isinstance(source, str | bytes) else chunks_of(source):
        valid = True
        try:
            text = decoder.decode(chunk) if isinstance(chunk, bytes) else chunk
        except UnicodeDecodeError as e:  # raised after the lines before it
            text, valid = e.object[: e.start].decode("utf-8"), False
        start = 0
        while (end := text.find("\n", start)) >= 0:
            yield pending + text[start:end]
            pending = ""
            start = end + 1
            line += 1
        pending += text[start:]
        if not valid:
            raise HausJsonError("invalid UTF-8", code="invalid-utf8", line=line, column=len(pending) + 1)
    try:
        pending += decoder.decode(b"", final=True)
    except UnicodeDecodeError:
        raise HausJsonError(
            "invalid UTF-8 at the end", code="invalid-utf8", line=line, column=len(pending) + 1
        ) from None
    if pending:
        yield pending


def read_lines(
    source: str | bytes | Readable | Iterable[str | bytes],
    limits: Limits,
    max_depth: int,
    convert: Callable[[Json, int], R],
    *,
    strict: bool = False,
) -> Iterator[R]:
    """Each line of JSON Lines read as JSON, then `convert(json, index)`; syntax errors get the line's number.

    A byte order mark is ignored only at the start of the stream, as in haus streams (spec §16).
    `strict` is as for `read_json`.
    """

    @needs_room(NO_ROOM_FOR_JSON)
    def line(text: str, i: int) -> R:
        try:
            return convert(read_json(text, limits, max_depth, bom=i == 0, strict=strict), i)
        except HausJsonError as e:
            if e.line is None:
                raise
            raise e.with_line(i + 1) from None

    for i, text in enumerate(json_lines(source)):
        # An empty line is no JSON text; a byte order mark after the first line is no whitespace (spec §16).
        if text in ("", "\r"):
            raise HausJsonError(
                "empty line: JSON Lines holds one JSON text per line",
                code="json-syntax",
                line=i + 1,
                column=1,
                expected="a JSON value",
                found="end of line",
            )
        if i > 0 and text.startswith("\ufeff"):
            raise HausJsonError(
                "a byte order mark at the start of a line after the first (only the stream may start with one)",
                code="json-syntax",
                line=i + 1,
                column=1,
                expected="a JSON value",
                found="U+FEFF",
            )
        yield line(text, i)
