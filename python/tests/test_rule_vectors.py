"""The official rules' vectors, `extensions/<name>/rules/<rule>.vectors.haus` (test-suite/README.md, "Rule
vectors"; packages.md §6), through the rules built into `haus`. Python has no check-only mode, so there are no
check-only runs."""

from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path

import pytest

import haus
from haus import Array, Codec, Record, String, Value, Variant
from haus._packages import official_packages
from haus._schema_file import declarations
from haus.schema import HausDecodeError, Schema

EXTENSIONS = Path(__file__).resolve().parents[2] / "extensions"
PACKAGES = {"money": "@haus-fmt/money", "geo": "@haus-fmt/geo", "uuid": "@haus-fmt/uuid"}


@dataclass(frozen=True, slots=True)
class Wrapped:
    """A host value of another form than the default one: the default one in a wrapper of the runner's."""

    value: object


@dataclass(frozen=True, slots=True)
class Vector:
    package: str
    rule: str
    accept: bool
    type: str
    value: str
    output: str | None
    codecs: tuple[str, ...]
    """`reshaped` (an Accept) or `looser` (a Reject)."""


def strings(v: Value | None) -> tuple[str, ...]:
    match v:
        case None:
            return ()
        case Array(items):
            return tuple(s.value for s in items if isinstance(s, String))
        case _:
            raise ValueError(f"not a list of strings: {haus.canonical(v)}")


def read_vectors() -> list[Vector]:
    out: list[Vector] = []
    for directory, package in PACKAGES.items():
        for path in sorted((EXTENSIONS / directory / "rules").glob("*.vectors.haus")):
            rule = path.name.removesuffix(".vectors.haus")
            for v in haus.parse_all(path.read_text("utf-8")):
                match v:
                    case Variant(("Accept" | "Reject") as tag, (Record(f),)):
                        known = {"type", "value", "output", "reshaped", "looser", "note"}
                        assert set(f) <= known, f"unknown keys in {haus.canonical(v)}"
                        kind = "reshaped" if tag == "Accept" else "looser"
                        assert ("looser" if tag == "Accept" else "reshaped") not in f
                        match f["type"], f["value"], f.get("output"):
                            case String(t), String(value), (None | String()) as output:
                                text = output.value if isinstance(output, String) else None
                                out.append(Vector(package, rule, tag == "Accept", t, value, text, strings(f.get(kind))))
                            case _:
                                raise ValueError(f"not a vector: {haus.canonical(v)}")
                    case _:
                        raise ValueError(f"not a vector: {haus.canonical(v)}")
    return out


VECTORS = read_vectors()


def schema_of(package: str) -> Schema:
    found = declarations(official_packages()[package].schema)
    assert found is not None
    names = ", ".join(t for t, (params, stream) in found.types.items() if not params and not stream)
    return haus.compile(f"import {package} ({names})")


def codecs(v: Vector) -> tuple[Codec[Wrapped], ...]:
    """For each type named, a codec that accepts every value of its schema and wraps it (reshaped), or (looser)
    the same: any codec that accepts more can't let a value past the rule."""
    return tuple(Codec(f"{v.package}@1#{t}", Wrapped, lambda w: w.value) for t in v.codecs)


@pytest.mark.parametrize("directory", PACKAGES)
def test_the_built_in_packages_are_the_extensions_files(directory: str) -> None:
    """packages.md §3: byte for byte the files of `extensions/<name>` at the version this library ships."""
    built_in = official_packages()[PACKAGES[directory]]
    assert built_in.manifest == (EXTENSIONS / directory / "package.haus").read_text("utf-8")
    assert built_in.schema == (EXTENSIONS / directory / "schema.haus").read_text("utf-8")


def test_there_are_vectors_for_every_official_rule() -> None:
    assert {(v.package, v.rule) for v in VECTORS} == {
        ("@haus-fmt/money", "iso"),
        ("@haus-fmt/geo", "wgs84"),
        ("@haus-fmt/uuid", "rfc9562"),
    }
    assert any(v.codecs for v in VECTORS if v.accept) and any(v.codecs for v in VECTORS if not v.accept)


@pytest.mark.parametrize("v", VECTORS, ids=lambda v: f"{v.rule} {'Accept' if v.accept else 'Reject'} {v.value}"[:80])
def test_vector(v: Vector) -> None:
    plain = schema_of(v.package)
    runs = [plain, plain.with_codec(*codecs(v))] if v.codecs else [plain]
    errors: list[tuple[object, ...]] = []
    for s in runs:
        if v.accept:
            decoded = s.decode(v.type, v.value)
            assert haus.stringify(s.encode(v.type, decoded), style="compact") == (v.output or v.value)
            continue
        assert plain[v.type] is not None
        with pytest.raises(HausDecodeError) as e:
            s.decode(v.type, v.value)
        assert e.value.code == "rule-rejected", str(e.value)
        assert e.value.rule == v.rule and (e.value.type or "").startswith(f"{v.package}@1#")
        errors.append((e.value.code, e.value.path, e.value.type, e.value.rule))
    assert len(set(errors)) <= 1, errors  # the same error with the looser codecs
