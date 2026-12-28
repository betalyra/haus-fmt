"""The stream suite, test-suite/stream (test-suite/README.md, "Stream suite").

Each case of limits.cases.haus is read whole, one character at a time, and split
in two at every position (as UTF-8 also at every byte), with the value limit and strict
mode of the case (spec §6, §7); a case with `whole` also parses whole. document.cases.haus
checks single documents (`parse`), typed.cases.haus streams decoded with a type (spec §15).
`HAUS_STREAM_SUITE` names another directory holding the suite's files.

And the limits suite, test-suite/limits/cases.haus (spec §7).
"""

from __future__ import annotations

import os
from collections.abc import Callable, Iterable, Iterator, Mapping, Sequence
from dataclasses import dataclass
from pathlib import Path

import pytest

import haus
from haus import MAX_SUPPORTED_DEPTH, Array, Bytes, Limits, Number, Record, String, Value, Variant
from haus.schema import HausDecodeError, compile_schema, format_path

SUITE = Path(os.environ.get("HAUS_STREAM_SUITE", Path(__file__).resolve().parents[2] / "test-suite" / "stream"))

Result = tuple[Value, ...] | str
"""The values read, or the code of the error, with its place (`code at line:column`) where the case gives one."""


@dataclass(frozen=True, slots=True)
class Case:
    text: str | bytes
    """Bytes for a text that isn't UTF-8."""
    max_value_length: int
    strict: bool
    result: Result
    before: tuple[Value, ...] | None
    """The values given before the error, where the case says."""
    whole: Result | None
    """The result of parsing the whole text, where the case says."""

    @property
    def data(self) -> bytes:
        return self.text if isinstance(self.text, bytes) else self.text.encode()


def text_of(v: Value | None) -> str | bytes:
    match v:
        case String(text):
            return text
        case Bytes(data):
            return data
        case _:
            raise AssertionError(f"not a text: {v!r}")


def result(v: Value | None, at: str = "") -> Result:
    match v:
        case Variant("Ok", (Array(values),)) if not at:
            return values
        case Variant("Err", (String(code),)):
            return code + at
        case _:
            raise AssertionError(f"not a result: {v!r}")


def case(v: Value) -> Case:
    assert isinstance(v, Record), haus.canonical(v)
    f = v.fields
    assert set(f) <= {"text", "maxValueLength", "strict", "result", "line", "column", "before", "whole"}
    # `line` and `column`, both or neither: where the error is, for every split.
    match f.get("line"), f.get("column"):
        case Number(line), Number(column):
            at = f" at {line}:{column}"
        case None, None:
            at = ""
        case _:
            raise AssertionError(f"line without column: {haus.canonical(v)}")
    limit, before = f["maxValueLength"], f.get("before")
    assert isinstance(limit, Number) and (before is None or isinstance(before, Array))
    return Case(
        text_of(f.get("text")),
        int(limit.text),
        f.get("strict") == Variant("True"),
        result(f.get("result"), at),
        None if before is None else before.items,
        None if "whole" not in f else result(f["whole"]),
    )


CASES = [case(v) for v in haus.parse_all((SUITE / "limits.cases.haus").read_text("utf-8"))]


def splits(source: str | bytes) -> Iterator[tuple[str, Sequence[str | bytes]]]:
    """Whole, one character or byte at a time, and in two pieces split at every position."""
    for text in (source,) if isinstance(source, bytes) else (source, source.encode()):
        kind = type(text).__name__
        yield f"{kind} whole", [text]
        yield f"{kind} by one", [text[i : i + 1] for i in range(len(text))]
        for k in range(len(text)):
            yield f"{kind} split at {k}", [text[:k], text[k:]]


def shown(e: haus.HausSyntaxError, like: Result) -> str:
    return f"{e.code} at {e.line}:{e.column}" if isinstance(like, str) and " at " in like else e.code


def read(c: Case, chunks: Sequence[str | bytes]) -> tuple[tuple[Value, ...], Result]:
    """The values read, and those again or the error's code (with its place if the case gives one)."""
    reader = haus.StreamReader(limits=Limits(max_text_length=c.max_value_length), require_terminator=c.strict)
    values: list[Value] = []
    try:
        for chunk in chunks:
            values += reader.push(chunk)
        values += reader.finish()
    except haus.HausSyntaxError as e:
        return tuple(values), shown(e, c.result)
    return tuple(values), tuple(values)


def same(got: Result, want: Result) -> bool:
    if isinstance(got, str) or isinstance(want, str):
        return got == want
    return len(got) == len(want) and all(haus.equals(a, b) for a, b in zip(got, want, strict=True))


def test_the_suite_has_all_its_cases() -> None:
    assert len(CASES) >= 60
    assert any(isinstance(c.result, str) and " at " in c.result for c in CASES)
    assert any(c.before for c in CASES)
    assert any(isinstance(c.text, bytes) for c in CASES)


@pytest.mark.parametrize(
    "c", CASES, ids=lambda c: f"{c.text!r} max {c.max_value_length}{' strict' if c.strict else ''}"
)
def test_stream_case(c: Case) -> None:
    failures: list[str] = []
    for how, chunks in splits(c.text):
        before, got = read(c, chunks)
        if not same(got, c.result) or not (c.before is None or same(before, c.before)):
            failures.append(f"{how}: {got!r} after {len(before)} values")
    assert failures == []


# ── whole: the text limit of the stream reader isn't the other parser's (spec §7) ──

WHOLES = [c for c in CASES if c.whole is not None]


def test_the_suite_has_whole_cases() -> None:
    assert len(WHOLES) > 0


@pytest.mark.parametrize("c", WHOLES, ids=lambda c: repr(c.text))
def test_whole(c: Case) -> None:
    assert c.whole is not None
    try:
        got: Result = tuple(haus.parse_bytes(c.data))
    except haus.HausSyntaxError as e:
        got = shown(e, c.whole)
    assert same(got, c.whole)


# ── single documents (spec §6) ──


def document(v: Value) -> tuple[str | bytes, str]:
    """`text`, and the result as `Ok <canonical>` or `Err <code>`."""
    if isinstance(v, Record):
        match v.fields.get("result"):
            case Variant("Ok", (value,)):
                return text_of(v.fields.get("text")), f"Ok {haus.canonical(value)}"
            case Variant("Err", (String(code),)):
                return text_of(v.fields.get("text")), f"Err {code}"
            case _:
                pass
    raise AssertionError(f"not a case: {haus.canonical(v)}")


DOCUMENTS = [document(v) for v in haus.parse_all((SUITE / "document.cases.haus").read_text("utf-8"))]


def test_the_suite_has_documents() -> None:
    assert len(DOCUMENTS) > 0


@pytest.mark.parametrize(("text", "want"), DOCUMENTS, ids=[repr(t) for t, _ in DOCUMENTS])
def test_document(text: str | bytes, want: str) -> None:
    try:
        if isinstance(text, bytes):
            (value,) = haus.parse_bytes(text)
        else:
            value = haus.parse(text)
        got = f"Ok {haus.canonical(value)}"
    except haus.HausSyntaxError as e:
        got = f"Err {e.code}"
    assert got == want


# ── streams decoded with a type (spec §15, "Streams") ──


def typed(v: Value) -> tuple[str, str | bytes, str]:
    """`type`, `text`, and the result as `Ok <canonical output>` or `Err <code> <path>`."""

    def fields(f: Mapping[str, Value], *names: str) -> tuple[str, ...]:
        return tuple(x.value for name in names if isinstance(x := f[name], String))

    match v:
        case Variant("Ok", (Record(f),)):
            (t,) = fields(f, "type")
            return t, text_of(f["text"]), f"Ok {haus.canonical(f['output'])}"
        case Variant("Err", (Record(f),)):
            t, code, path = fields(f, "type", "code", "path")
            return t, text_of(f["text"]), f"Err {code} {path}"
        case _:
            raise AssertionError(f"not a case: {haus.canonical(v)}")


TYPED_SCHEMA = compile_schema((SUITE / "typed.schema.haus").read_text("utf-8"))
TYPED = [typed(v) for v in haus.parse_all((SUITE / "typed.cases.haus").read_text("utf-8"))]


def test_the_suite_has_typed_cases() -> None:
    assert len(TYPED) > 0


@pytest.mark.parametrize(("type_", "text", "want"), TYPED, ids=[f"{t} {x!r}" for t, x, _ in TYPED])
def test_typed(type_: str, text: str | bytes, want: str) -> None:
    t = TYPED_SCHEMA[type_]
    try:
        if t.stream:
            # The binding's stream decoding gives the item's index in the path.
            got = f"Ok {haus.canonical(Array(tuple(t.encode(x) for x in t.parse_stream([text]))))}"
        else:
            assert isinstance(text, str)
            got = f"Ok {haus.canonical(t.encode(t.parse(text)))}"
    except HausDecodeError as e:
        got = f"Err {e.code} {format_path(e.path)}"
    except haus.HausSyntaxError as e:
        got = f"Err {e.code} -"
    assert got == want


# ── limits/cases.haus: each case with limits of its own (spec §7) ──

LIMITS_SUITE = Path(__file__).resolve().parents[2] / "test-suite" / "limits" / "cases.haus"

ANYTHING = compile_schema("type A = Any")["A"]

LIMITS = {
    "maxDepth": "max_depth",
    "maxNumberLength": "max_number_length",
    "maxExponent": "max_exponent",
    "maxTextLength": "max_text_length",
}


@dataclass(frozen=True, slots=True)
class LimitCase:
    do: str
    text: str
    limits: Mapping[str, int]
    """The arguments of `Limits`, which refuses a depth that isn't supported itself."""
    result: Result


def limit_case(v: Value) -> LimitCase:
    """A case, as the head of the file says; anything unknown is an error."""

    def limit(v: Value) -> int:
        match v:
            case Variant("Unsupported", ()):
                return MAX_SUPPORTED_DEPTH + 1
            case Number(text):
                return int(text)
            case _:
                raise AssertionError(f"not a limit: {v!r}")

    assert isinstance(v, Record), haus.canonical(v)
    f = v.fields
    assert set(f) <= {"do", "text", "result", "line", "column", *LIMITS}, haus.canonical(v)
    do, text = f["do"], f["text"]
    assert isinstance(do, Variant) and do.tag in DO and isinstance(text, String), haus.canonical(v)
    match f.get("line"), f.get("column"):
        case Number(line), Number(column):
            at = f" at {line}:{column}"
        case None, None:
            at = ""
        case _:
            raise AssertionError(f"line without column: {haus.canonical(v)}")
    limits = {name: limit(f[key]) for key, name in LIMITS.items() if key in f}
    return LimitCase(do.tag, text.value, limits, result(f["result"], at))


Pieces = Sequence[str | bytes]

DO: Mapping[str, Callable[[str, Limits, Pieces], Iterable[Value]]] = {
    "Parse": lambda text, limits, _: [haus.parse(text, limits=limits)],
    "Stream": lambda _, limits, pieces: haus.parse_stream(pieces, limits=limits),
    "ReadJson": lambda text, limits, _: [haus.from_haus_json(text, limits=limits)],
    "ImportJson": lambda text, limits, _: [haus.import_json(text, limits=limits)],
    "ReadJsonLines": lambda _, limits, pieces: haus.from_haus_json_lines(pieces, limits=limits),
    "Write": lambda text, limits, _: [ANYTHING.encode(haus.parse(text), limits=limits)],
}
"""What each `do` calls, with the pieces of a text that is read in pieces."""


def limited(c: LimitCase, pieces: Pieces) -> Result:
    try:
        return tuple(DO[c.do](c.text, Limits(**c.limits), pieces))
    except haus.HausError as e:
        if isinstance(c.result, str) and " at " in c.result:
            at = e.to_json()
            return f"{e.code} at {at.get('line')}:{at.get('column')}"
        return e.code


LIMIT_CASES = [(haus.canonical(v), limit_case(v)) for v in haus.parse_all(LIMITS_SUITE.read_text("utf-8"))]


def test_the_limits_suite_has_cases() -> None:
    assert len(LIMIT_CASES) > 0


@pytest.mark.parametrize("c", [c for _, c in LIMIT_CASES], ids=[name for name, _ in LIMIT_CASES])
def test_limits(c: LimitCase) -> None:
    got = {how: limited(c, pieces) for how, pieces in splits(c.text)}
    assert {how: r for how, r in got.items() if not same(r, c.result)} == {}


@pytest.mark.parametrize(
    "text",
    [
        '{ do: Other, text: "1", result: Ok([1]) }',
        '{ do: Parse, maxDeep: 1, text: "1", result: Ok([1]) }',
    ],
)
def test_the_limits_suite_refuses(text: str) -> None:
    with pytest.raises(AssertionError):
        limit_case(haus.parse(text))
