"""The JSON conformance suite (test-suite/json, spec §16; format in test-suite/README.md).

Every valid/NAME.jsonl of the parser suite is a self-describing case too: JSON Lines, one
envelope per value of the file.
"""

from __future__ import annotations

import json
from dataclasses import dataclass
from functools import cache
from pathlib import Path

import pytest

import haus
from haus import Array, HausEncodeError, HausError, Limits, Number, Record, String, Value, Variant
from haus.schema import HausDecodeError, HausJsonError, Schema, compile_schema, format_path

SUITE = Path(__file__).resolve().parents[2] / "test-suite"
JSON_SUITE = SUITE / "json"


@dataclass(frozen=True, slots=True)
class Case:
    kind: str
    """`Ok`, `Read` or `Err`."""
    json: str | None
    """None for an `Err` whose `input` can't be written."""
    type: str | None = None
    input: Value | None = None
    output: Value | None = None
    code: str | None = None
    """`Err`: the error code (spec §17) reading must fail with."""
    path: str | None = None
    """`Err`, optional: the error's place in the JSON (spec §16.3 "Places"), e.g. `$.shape.values[1]`."""
    hides: tuple[str, ...] = ()
    """`Err`: what no part of the error may show."""
    secrets: tuple[str, ...] = ()
    """`Ok`: the places of the secrets in the decoded value."""
    limits: Limits = haus.DEFAULT_LIMITS

    @property
    def text(self) -> str:
        assert self.json is not None
        return self.json

    @property
    def name(self) -> str:
        shown = self.json if self.json is not None or self.input is None else haus.canonical(self.input)
        return f"{self.kind} {self.type or ''} {shown}"[:120]


def strings(v: Value | None) -> tuple[str, ...]:
    return tuple(x.value for x in v.items if isinstance(x, String)) if isinstance(v, Array) else ()


def load(name: str) -> list[Case]:
    """The cases of `json/NAME.cases.haus`: `Ok { type?, input, json, output? }`, `Read { … }`, `Err { … }`."""
    out: list[Case] = []
    for v in haus.parse_all((JSON_SUITE / name).read_text("utf-8")):
        match v:
            case Variant(("Ok" | "Read" | "Err") as kind, (Record(fields),)) if isinstance(
                j := fields.get("json"), String
            ) or (j is None and kind == "Err" and "input" in fields):
                t = fields.get("type")
                input_ = fields.get("input")
                code = fields.get("code")
                path = fields.get("path")
                limit = fields.get("maxTextLength")
                assert (kind == "Err") == isinstance(code, String), f"an Err case has a code: {haus.canonical(v)}"
                out.append(
                    Case(
                        kind,
                        j.value if isinstance(j, String) else None,
                        t.value if isinstance(t, String) else None,
                        input_,
                        fields.get("output", input_),
                        code.value if isinstance(code, String) else None,
                        path.value if isinstance(path, String) else None,
                        strings(fields.get("hides")),
                        strings(fields.get("secrets")),
                        Limits(max_text_length=int(limit.text)) if isinstance(limit, Number) else haus.DEFAULT_LIMITS,
                    )
                )
            case _:
                raise ValueError(f"not a case: {haus.canonical(v)}")
    assert out, f"no cases in {name}"
    return out


def data(text: str | bytes) -> object:
    """JSON as data, to compare: member order and whitespace don't matter, numbers compare by their text."""

    def number(s: str) -> tuple[str, str]:
        return ("number", s)

    def constant(s: str) -> object:
        raise ValueError(f"not JSON: {s}")

    return json.loads(text, parse_int=number, parse_float=number, parse_constant=constant)


def expect_error(e: HausError, case: Case) -> None:
    """The error has the case's code and, if the case gives one, its place in the JSON."""
    assert e.code == case.code, e.reason
    if case.path is not None:
        error = e.to_json()
        # An error in the text has a line and column, and no path: it is at `$` (spec §8).
        assert error.get("path", "$" if "line" in error else None) == case.path, str(e)
    for shown in (str(e), repr(e), e.reason, *map(str, e.to_json().values())):
        assert not any(s in shown for s in case.hides), shown


def canonical(v: Value | None) -> str:
    assert v is not None
    return haus.canonical(v)


# ── schema-based (§16.3) ─────────────────────────────────────


@cache
def schema_based() -> Schema:
    return compile_schema((JSON_SUITE / "schema-based.schema.haus").read_text("utf-8"))


@pytest.mark.parametrize("case", load("schema-based.cases.haus"), ids=lambda c: c.name)
def test_schema_based(case: Case) -> None:
    assert case.type is not None
    t = schema_based()[case.type]
    if case.json is None:  # an `Err` with an `input`: it can't be written
        assert case.input is not None
        with pytest.raises(HausEncodeError) as unwritable:
            t.to_json(t.decode(case.input), reveal_secrets=True)
        assert (unwritable.value.code, format_path(unwritable.value.path)) == (case.code, case.path)
        return
    match case.kind:
        case "Ok":
            assert case.input is not None
            written = t.to_json(t.decode(case.input), reveal_secrets=True)
            assert data(written) == data(case.text)
            read = t.from_json(case.text)
            assert canonical(t.encode(read, reveal_secrets=True)) == canonical(case.output)
            assert data(t.to_json(read, reveal_secrets=True)) == data(case.text)  # round trip (§16.3)
            if case.secrets:
                with pytest.raises(HausEncodeError) as refused:
                    t.to_json(read)
                assert refused.value.code == "cannot-encode"
                assert format_path(refused.value.path) in case.secrets
            else:
                assert data(t.to_json(read)) == data(case.text)
        case "Read":
            assert canonical(t.encode(t.from_json(case.text), reveal_secrets=True)) == canonical(case.output)
        case _:
            with pytest.raises((HausDecodeError, HausJsonError)) as e:
                t.from_json(case.text)
            expect_error(e.value, case)


# ── self-describing (§16.2) ──────────────────────────────────


@pytest.mark.parametrize("case", load("self-describing.cases.haus"), ids=lambda c: c.name)
def test_self_describing(case: Case) -> None:
    if case.kind == "Ok":
        assert case.input is not None
        assert data(haus.to_haus_json(case.input)) == data(case.text)
        assert haus.equals(haus.from_haus_json(case.text), case.input)
    else:
        with pytest.raises(HausJsonError) as e:
            haus.from_haus_json(case.text)
        expect_error(e.value, case)


# ── JSON Lines of self-describing JSON (spec §16, "Streams") ──


def lines_cases() -> list[Case]:
    """`Ok { json, output }` (output: an array of the values read) and `Err { json, code, path? }`."""
    out = load("lines.cases.haus")
    assert all(c.kind in ("Ok", "Err") for c in out)
    return out


@pytest.mark.parametrize("case", lines_cases(), ids=lambda c: c.name)
def test_json_lines(case: Case) -> None:
    if case.kind == "Ok":
        assert isinstance(case.output, haus.Array)
        read = list(haus.from_haus_json_lines(case.text, limits=case.limits))
        assert [haus.canonical(v) for v in read] == [haus.canonical(v) for v in case.output.items]
    else:
        with pytest.raises(HausError) as e:
            list(haus.from_haus_json_lines(case.text, limits=case.limits))
        expect_error(e.value, case)


VALID = sorted((SUITE / "valid").glob("*.haus"))


@pytest.mark.parametrize("path", VALID, ids=lambda p: p.stem)
def test_self_describing_valid(path: Path) -> None:
    """`valid/NAME.jsonl` is the self-describing JSON of the file's values, one envelope per line."""
    expected = path.with_suffix(".jsonl").read_bytes()
    values = haus.parse_bytes(path.read_bytes())
    lines = expected.splitlines()
    assert len(lines) == len(values)
    for line, value in zip(lines, values, strict=True):
        assert data(haus.to_haus_json(value)) == data(line)
        assert haus.equals(haus.from_haus_json(line), value)
    written = "".join(haus.to_haus_json_lines(values))
    assert [data(line) for line in written.splitlines()] == [data(line) for line in lines]
    read = list(haus.from_haus_json_lines(expected))
    assert len(read) == len(values)
    assert all(map(haus.equals, read, values))


def test_every_valid_file_has_json_lines() -> None:
    assert VALID
    assert all(p.with_suffix(".jsonl").is_file() for p in VALID)


# ── the JSON import (§16.1) ──────────────────────────────────


@pytest.mark.parametrize("case", load("import.cases.haus"), ids=lambda c: c.name)
def test_import(case: Case) -> None:
    if case.kind == "Read":
        assert case.output is not None
        assert haus.equals(haus.import_json(case.text), case.output)
    else:
        with pytest.raises(HausJsonError) as e:
            haus.import_json(case.text)
        expect_error(e.value, case)
