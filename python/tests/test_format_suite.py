"""The format suite (test-suite/format/README.md): every input, formatted in the pretty, compact and
minimised layouts, gives the expected files byte for byte, and the output keeps the properties of
spec §11."""

from __future__ import annotations

import io
import re
from collections.abc import Callable, Mapping
from dataclasses import dataclass
from pathlib import Path
from typing import TypedDict

import pytest

import haus
from haus import HausEncodeError, Limits, Number, Record, Style
from haus._format import _Item, _Printer, _scan  # pyright: ignore[reportPrivateUsage]
from haus._writers import Output

SUITE = Path(__file__).resolve().parents[2] / "test-suite"
FORMAT = SUITE / "format"
STYLES: tuple[Style, ...] = ("pretty", "compact", "minimised")


class Options(TypedDict, total=False):
    indent: int
    width: int
    stream: bool
    limits: Limits


def read_options(fields: Mapping[str, haus.Value]) -> Options:
    """`indent`, `width` and `maxTextLength` (numbers) and `stream` (`True` or `False`) where given."""
    found = Options()
    if isinstance(limit := fields.get("maxTextLength"), Number):
        found["limits"] = Limits(max_text_length=int(limit.text))
    if isinstance(indent := fields.get("indent"), Number):
        found["indent"] = int(indent.text)
    if isinstance(width := fields.get("width"), Number):
        found["width"] = int(width.text)
    match fields.get("stream"):
        case haus.Variant("True", ()):
            found["stream"] = True
        case haus.Variant("False", ()):
            found["stream"] = False
        case None:
            pass
        case other:
            raise AssertionError(f"stream: {other!r}")
    return found


@dataclass(frozen=True)
class Case:
    name: str
    input: Path
    expected: Path
    """NAME.pretty, NAME.compact, NAME.minimised and NAME.options are here, with these extensions."""

    def text(self) -> str:
        # Raw bytes: a byte order mark stays, for the parser to skip.
        return self.input.read_bytes().decode("utf-8")

    def options(self) -> Options:
        """NAME.options, a record `{ indent: 4, width: 40 }` or `{ stream: True }`, for every layout."""
        file = self.expected.with_suffix(".options")
        if not file.exists():
            return {}
        options = haus.parse(file.read_text("utf-8"))
        assert isinstance(options, Record)
        assert set(options.fields) <= {"indent", "width", "stream"}
        return read_options(options.fields)

    def output(self, style: Style) -> str:
        return self.expected.with_suffix(f".{style}").read_bytes().decode("utf-8")


def _cases() -> list[Case]:
    found = [
        Case(f"{group}/{path.stem}", path, path.with_suffix(""))
        for group in ("cases", "examples")
        for path in sorted((FORMAT / group).glob("*.haus"))
    ]
    found += [
        Case(f"valid/{path.stem}", path, FORMAT / "valid" / path.stem)
        for path in sorted((SUITE / "valid").glob("*.haus"))
    ]
    assert found, "no cases in test-suite/format"
    return found


CASES = _cases()
ids = [c.name for c in CASES]


def same_values(a: str, b: str) -> bool:
    return [haus.canonical(v) for v in haus.parse_all(a)] == [haus.canonical(v) for v in haus.parse_all(b)]


def without_comments(text: str, options: Options) -> str:
    """The pretty layout of `text` with its comments taken out of the tree."""
    _, items, _ = _scan(text, haus.DEFAULT_LIMITS)

    def strip(item: _Item) -> None:
        item.leading, item.trailing = [], []
        item.node.dangling = []
        for child in item.node.items:
            strip(child)

    for item in items:
        strip(item)
    out: list[str] = []
    output = Output(out.append, None, options.get("stream", False))
    _Printer(output, "pretty", options.get("indent", 2), options.get("width", 80)).file(items, [])
    return "".join(out)


def trailing_blanks(text: str) -> list[int]:
    """The offsets of the spaces and tabs that end a line outside a comment."""
    spans = _scan(text, haus.DEFAULT_LIMITS)[0].spans
    return [m.start() for m in re.finditer(r"[ \t](?=\n|$)", text) if not any(s <= m.start() < e for s, e in spans)]


def without_blank_lines(text: str) -> str:
    return "\n".join(line for line in text.split("\n") if line)


@pytest.mark.parametrize("style", STYLES)
@pytest.mark.parametrize("case", CASES, ids=ids)
def test_layout(case: Case, style: Style) -> None:
    """The expected file, byte for byte; LF line endings, idempotent, the same values."""
    text, options = case.text(), case.options()
    out = haus.format(text, style=style, **options)
    assert out == case.output(style)
    assert haus.format(case.input.read_bytes(), style=style, **options) == out
    file = io.StringIO()
    haus.write_formatted(text, file, style=style, **options)
    assert file.getvalue() == out
    # A writer of values gives what the formatter gives for a text without comments, spellings and blank lines.
    values = haus.parse_all(text)
    written = haus.stringify_all(values, style=style, **options)
    assert haus.format(written, style=style, **options) == written
    file = io.StringIO()
    haus.write_all(values, file, style=style, **options)
    assert file.getvalue() == written
    for v in values:
        file = io.StringIO()
        haus.write(v, file, style=style)
        assert file.getvalue() == haus.stringify(v, style=style) == haus.stringify_all([v], style=style)[:-1]
    assert "\r" not in out
    assert haus.format(out, style=style, **options) == out
    assert same_values(out, text)
    if style != "pretty":
        assert not re.search("[\\u2028\\u2029]", out)  # raw only in comments, which only pretty keeps


@pytest.mark.parametrize("case", CASES, ids=ids)
def test_minimised_has_no_whitespace_between_tokens(case: Case) -> None:
    out = haus.format(case.text(), style="minimised", **case.options())
    assert not re.search(r"[ \t]", re.sub(r'x?"(?:[^"\\]|\\.)*"', "", out))


@pytest.mark.parametrize("case", CASES, ids=ids)
def test_minimised_as_pretty_is_pretty_without_comments(case: Case) -> None:
    text, options = case.text(), case.options()
    back = haus.format(haus.format(text, style="minimised", **options), **options)
    assert back == haus.format(haus.format(text, style="compact", **options), **options)
    assert without_blank_lines(back) == without_blank_lines(without_comments(text, options))


@pytest.mark.parametrize("case", CASES, ids=ids)
def test_pretty_survives_trimming_trailing_whitespace(case: Case) -> None:
    text = case.text()
    out = haus.format(text, **case.options())
    assert trailing_blanks(out) == []
    assert same_values(re.sub(r"[ \t]+$", "", out, flags=re.MULTILINE), text)


# ── options.cases.haus: the pretty layout's indent and width, 0 and negative (spec §11) ──


@dataclass(frozen=True)
class OptionsCase:
    input: str
    options: Options
    result: str | type[Exception]
    """The pretty text, or how it fails: the options are refused (`ValueError`), or the text is too long."""


def _options_case(v: haus.Value) -> OptionsCase:
    assert isinstance(v, Record), haus.canonical(v)
    f = v.fields
    options = read_options(f)
    match f.get("input"), f.get("result"):
        case haus.String(text), haus.Variant("Ok", (haus.String(out),)):
            return OptionsCase(text, options, out)
        case haus.String(text), haus.Variant("Rejected", ()):
            return OptionsCase(text, options, ValueError)
        case haus.String(text), haus.Variant("TooLong", ()):
            return OptionsCase(text, options, HausEncodeError)
        case _:
            raise AssertionError(f"not a case: {haus.canonical(v)}")


OPTIONS = [_options_case(v) for v in haus.parse_all((FORMAT / "options.cases.haus").read_text("utf-8"))]


def test_the_options_suite_has_cases() -> None:
    assert len(OPTIONS) > 0


@pytest.mark.parametrize("case", OPTIONS, ids=[f"{c.input} {dict(c.options)}" for c in OPTIONS])
def test_options(case: OptionsCase) -> None:
    """The formatter, and the writer of values that takes a list (the inputs have no comments), and both to a file."""
    values = haus.parse_all(case.input)
    writers: list[Callable[[io.StringIO], object]] = [
        lambda out: out.write(haus.format(case.input, **case.options)),
        lambda out: out.write(haus.stringify_all(values, **case.options)),
        lambda out: haus.write_formatted(case.input, out, **case.options),
        lambda out: haus.write_all(iter(values), out, **case.options),
    ]
    for write in writers:
        out = io.StringIO()
        if isinstance(case.result, str):
            write(out)
            assert out.getvalue() == case.result
        else:
            with pytest.raises(case.result) as e:
                write(out)
            assert not isinstance(e.value, HausEncodeError) or e.value.code == "text-too-long"


@pytest.mark.parametrize("stream", ["yes", 1])
def test_the_stream_option_is_true_or_false(stream: object) -> None:
    with pytest.raises(ValueError):
        haus.format("1", stream=stream)  # type: ignore[arg-type]
