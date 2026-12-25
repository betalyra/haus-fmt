"""Errors (spec §17): every error has a code from the catalogue (`ERROR_CODES`),
a message (`reason`), a hint, and a JSON form for tools and agents (`to_json`).
"""

from __future__ import annotations

from collections.abc import Callable, Iterable
from functools import wraps
from typing import ParamSpec, TypeVar

from ._error_codes import ERROR_CODES, ErrorCode
from ._scan import BARE_KEY, MAX_QUOTED, cut, quote

PathKey = str | int
"""A step of a path to a value: a record key or an index."""

DOCS = "https://haus-fmt.org/docs/errors"


def format_path(path: Iterable[PathKey]) -> str:
    """`$.items[2].price`, `$["x-y"]`: a key that isn't an identifier as a canonical haus string (spec §12, §15)."""
    parts = (f"[{p}]" if isinstance(p, int) else f".{p}" if BARE_KEY.fullmatch(p) else f"[{quote(p)}]" for p in path)
    return "$" + "".join(parts)


def _shown_path(path: Iterable[PathKey]) -> str:
    """The path as a message shows it: a key longer than 40 characters is cut, its end a `…` (spec §9.2, §15)."""
    return "".join(("$", *map(_shown_step, path)))


def _shown_step(p: PathKey) -> str:
    # No key is shown shorter than it is: only the start of a long one is looked at.
    if isinstance(p, str) and (len(p) > MAX_QUOTED or len(quote(p)) - 2 > MAX_QUOTED):
        return f'["{cut(p)}"]'
    return format_path((p,))[1:]


NO_ROOM = "Python's recursion limit is reached: the program's own calls leave no room for this one"
"""The reason of a `nesting-too-deep` raised for the depth of the caller, not of the data."""

_P = ParamSpec("_P")
_R = TypeVar("_R")


def needs_room(error: HausError) -> Callable[[Callable[_P, _R]], Callable[_P, _R]]:
    """A function that takes a bounded part of Python's stack, whatever its input: where the program's own calls leave
    less, it raises a copy of `error`, not a `RecursionError`. (But for a caller right at the limit, where the function
    can't even be called.)

    The copy is made here without calling a Python function, such as the errors' own constructors: there may be no
    frame left for one."""
    kind, args, members = type(error), error.args, vars(error)

    def decorate(f: Callable[_P, _R]) -> Callable[_P, _R]:
        @wraps(f)
        def call(*a: _P.args, **kw: _P.kwargs) -> _R:
            try:
                return f(*a, **kw)
            except RecursionError:
                pass
            e = kind.__new__(kind, *args)
            e.__dict__.update(members)
            raise e

        return call

    return decorate


UNPAIRED_SURROGATE = "an unpaired surrogate, which has no UTF-8 form"
"""The reason of `invalid-utf8` for text given as a `str` (spec §4)."""


def unpaired_surrogate(text: str) -> int | None:
    """Where the first surrogate code point of `text` is, or None: a `str` can hold one, UTF-8 can't (spec §4).

    Text given as a `str` is read as the UTF-8 it encodes to, so one is `invalid-utf8` there.
    """
    if text.isascii():  # a flag of the str: no scan
        return None
    try:
        text.encode("utf-8")
    except UnicodeEncodeError as e:
        return e.start
    return None


def is_error_code(s: object) -> bool:
    """Whether `s` is an error code of the catalogue (spec §17)."""
    return isinstance(s, str) and s in ERROR_CODES


def error_docs(code: ErrorCode) -> str:
    """The documentation of an error code: `https://haus-fmt.org/docs/errors#<code>`."""
    return f"{DOCS}#{code}"


class HausError(ValueError):
    """Every error haus reports (spec §17): a stable `code`, a `reason`, a `hint` and `to_json()`.

    `expected` and `found` say what should be there and what is, where that is natural.
    """

    code: ErrorCode
    """The error's code (spec §17): stable, the same in every binding, e.g. `payload-newline`."""
    reason: str
    """The message, without the position."""
    hint: str
    """A concrete fix: the catalogue's fix for the code, unless the error knows a better one."""
    expected: str | None
    found: str | None
    type: str | None = None
    """The id of the type whose codec or rule rejected the value (`@haus-fmt/money@1#Currency`), in
    `codec-rejected` and `rule-rejected`. A `codec-rejected` keeps the codec's own exception as `__cause__`,
    which is no member of `to_json()`."""

    def __init__(
        self,
        message: str,
        *,
        code: ErrorCode,
        reason: str,
        hint: str | None = None,
        expected: str | None = None,
        found: str | None = None,
    ) -> None:
        super().__init__(message)
        self.code = code
        self.reason = reason
        self.hint = ERROR_CODES[code].hint if hint is None else hint
        self.expected = expected
        self.found = found

    @property
    def docs(self) -> str:
        """`https://haus-fmt.org/docs/errors#<code>`"""
        return error_docs(self.code)

    def _place(self) -> dict[str, object]:
        """Where the error is: `line` and `column`, or `path`."""
        return {}

    def to_json(self) -> dict[str, object]:
        """The JSON form of spec §17: `{ code, message, line?, column?, path?, expected?, found?, type?, hint,
        docs }`.

        Members that don't apply are left out. `json.dumps(e.to_json())` gives the text.
        """
        out: dict[str, object] = {"code": self.code, "message": self.reason, **self._place()}
        if self.expected is not None:
            out["expected"] = self.expected
        if self.found is not None:
            out["found"] = self.found
        if self.type is not None:
            out["type"] = self.type
        out["hint"] = self.hint
        out["docs"] = self.docs
        return out


class HausSyntaxError(HausError):
    """Input that isn't valid haus. The position is 1-based; columns count code points (spec §8)."""

    offset: int
    """Offset in code points from the start of the text."""
    line: int
    column: int

    def __init__(
        self,
        reason: str,
        offset: int,
        line: int,
        column: int,
        code: ErrorCode,
        *,
        hint: str | None = None,
        expected: str | None = None,
        found: str | None = None,
    ) -> None:
        super().__init__(
            f"{reason} at {line}:{column}", code=code, reason=reason, hint=hint, expected=expected, found=found
        )
        self.offset = offset
        self.line = line
        self.column = column

    @classmethod
    def at(
        cls,
        text: str,
        pos: int,
        code: ErrorCode,
        reason: str,
        *,
        hint: str | None = None,
        expected: str | None = None,
        found: str | None = None,
    ) -> HausSyntaxError:
        """An error at code point `pos` of `text`."""
        last_newline = text.rfind("\n", 0, pos)
        line = text.count("\n", 0, pos) + 1
        return cls(reason, pos, line, pos - last_newline, code, hint=hint, expected=expected, found=found)

    def moved(self, offset: int, line: int, column: int) -> HausSyntaxError:
        """The same error at another position (of a text that holds this one's)."""
        return type(self)(
            self.reason,
            offset,
            line,
            column,
            self.code,
            hint=self.hint,
            expected=self.expected,
            found=self.found,
        )

    def _place(self) -> dict[str, object]:
        return {"line": self.line, "column": self.column}


class HausJsonError(HausError):
    """JSON that can't be read (spec §16).

    Either a text that isn't I-JSON within the limits, with a 1-based `line` and `column`
    (code points), or JSON that isn't a form of the mapping, with the `path` of the value.
    """

    line: int | None
    column: int | None
    path: tuple[PathKey, ...]

    def __init__(
        self,
        reason: str,
        *,
        code: ErrorCode,
        line: int | None = None,
        column: int | None = None,
        path: tuple[PathKey, ...] = (),
        hint: str | None = None,
        expected: str | None = None,
        found: str | None = None,
    ) -> None:
        where = f"{line}:{column}" if line is not None else _shown_path(path)
        super().__init__(f"{reason} at {where}", code=code, reason=reason, hint=hint, expected=expected, found=found)
        self.line = line
        self.column = column
        self.path = path

    @classmethod
    def at(
        cls,
        text: str,
        pos: int,
        code: ErrorCode,
        reason: str,
        *,
        expected: str | None = None,
        found: str | None = None,
    ) -> HausJsonError:
        """A syntax error at code point `pos` of `text`."""
        last_newline = text.rfind("\n", 0, pos)
        line, column = text.count("\n", 0, pos) + 1, pos - last_newline
        return cls(reason, code=code, line=line, column=column, expected=expected, found=found)

    def with_line(self, line: int) -> HausJsonError:
        """The same error on another line (of JSON Lines)."""
        return HausJsonError(
            self.reason,
            code=self.code,
            line=line,
            column=self.column,
            hint=self.hint,
            expected=self.expected,
            found=self.found,
        )

    def _place(self) -> dict[str, object]:
        if self.line is not None:
            return {"line": self.line, "column": self.column}
        return {"path": format_path(self.path)}


class HausLimitsError(HausError):
    """Limits this binding can't use (spec §7): a `max_depth` above `MAX_SUPPORTED_DEPTH`, or not a whole number.

    Raised when the `Limits` are made, not by any input. Its code is `unsupported-depth`.
    """

    def __init__(self, reason: str) -> None:
        super().__init__(reason, code="unsupported-depth", reason=reason)


class ErrorAtPath(HausError):
    """An error at a place in a value: its `path`."""

    path: tuple[PathKey, ...]
    """Where the error is: `("items", 2, "price")`, written `$.items[2].price`. Its keys are whole, also here where the
    message cuts a long one."""

    def __init__(
        self,
        reason: str,
        path: tuple[PathKey, ...],
        code: ErrorCode,
        *,
        hint: str | None = None,
        expected: str | None = None,
        found: str | None = None,
    ) -> None:
        super().__init__(
            f"{reason} at {_shown_path(path)}", code=code, reason=reason, hint=hint, expected=expected, found=found
        )
        self.path = path

    def _place(self) -> dict[str, object]:
        return {"path": format_path(self.path)}


class HausDecodeError(ErrorAtPath):
    """A value the type doesn't accept, with the place of the failing value (spec §15)."""


class HausEncodeError(ErrorAtPath):
    """A value that can't be built or written, with its place (spec §11).

    Raised by the value constructors for what isn't a haus value (`Number("01")`, at `$`), by the
    writers for a value outside their limits, and by the encoders for a Python value that doesn't fit its type.
    """


NO_ROOM_TO_PARSE = HausSyntaxError(NO_ROOM, 0, 1, 1, "nesting-too-deep")
NO_ROOM_FOR_JSON = HausJsonError(NO_ROOM, code="nesting-too-deep", line=1, column=1)
NO_ROOM_TO_DECODE = HausDecodeError(NO_ROOM, (), "nesting-too-deep")
NO_ROOM_TO_WRITE = HausEncodeError(NO_ROOM, (), "nesting-too-deep")
"""What each kind of function raises (`needs_room`)."""
