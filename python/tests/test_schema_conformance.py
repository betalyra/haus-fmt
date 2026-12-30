"""The schema conformance suite (test-suite/schema, spec §14, §15; format in test-suite/README.md)."""

from __future__ import annotations

from dataclasses import dataclass
from functools import cache
from pathlib import Path

import pytest

import haus
from haus import Array, Record, String, Value, Variant
from haus.schema import (
    HausDecodeError,
    HausEncodeError,
    HausSchemaFileError,
    Schema,
    compile_schema,
    format_path,
    load_schema,
    without_attributes,
)

SUITE = Path(__file__).resolve().parents[2] / "test-suite" / "schema"
SUITES = sorted(p.name.removesuffix(".schema.haus") for p in SUITE.glob("*.schema.haus"))


@dataclass(frozen=True, slots=True)
class Case:
    ok: bool
    type: str
    input: Value
    output: Value
    code: str | None
    """`Err`: the error code (spec §17) decoding must fail with."""
    path: str | None
    """`Err`: the place of the error (spec §15) as text, `$.items[2].price`."""
    hides: tuple[str, ...]
    """`Err`: what no part of the error may show."""
    secrets: tuple[str, ...]
    """`Ok`: the places of the secrets in the decoded value."""

    @property
    def name(self) -> str:
        return f"{'Ok' if self.ok else 'Err'} {self.type} {haus.canonical(self.input)}"[:120]


def strings(v: Value | None) -> tuple[str, ...]:
    return tuple(x.value for x in v.items if isinstance(x, String)) if isinstance(v, Array) else ()


def schema_cases(text: str) -> list[Case]:
    """`Ok { type, input, output?, secrets? }` and `Err { type, input, code, path, hides? }`."""
    out: list[Case] = []
    for v in haus.parse_all(text):
        match v:
            case Variant(("Ok" | "Err") as tag, (Record(fields),)) if isinstance(t := fields.get("type"), String):
                value = fields["input"]
                code = fields.get("code")
                code_text = code.value if isinstance(code, String) else None
                path = fields.get("path")
                path_text = path.value if isinstance(path, String) else None
                assert (tag == "Err") == (code_text is not None), f"an Err case has a code: {haus.canonical(v)}"
                assert (tag == "Err") == (path_text is not None), f"an Err case has a path: {haus.canonical(v)}"
                output, hides, secrets = fields.get("output", value), fields.get("hides"), fields.get("secrets")
                out.append(
                    Case(tag == "Ok", t.value, value, output, code_text, path_text, strings(hides), strings(secrets))
                )
            case _:
                raise ValueError(f"not a case: {haus.canonical(v)}")
    return out


def run(schema: Schema, case: Case) -> None:
    t = schema[case.type]
    if case.ok:
        decoded = t.decode(case.input)
        assert haus.canonical(t.encode(decoded, reveal_secrets=True)) == haus.canonical(case.output)
        if case.secrets:
            with pytest.raises(HausEncodeError) as refused:
                t.encode(decoded)
            assert refused.value.code == "cannot-encode"
            assert format_path(refused.value.path) in case.secrets
        else:
            assert haus.canonical(t.encode(decoded)) == haus.canonical(case.output)
    else:
        with pytest.raises(HausDecodeError) as e:
            t.decode(case.input)
        assert e.value.code == case.code, e.value.reason
        assert format_path(e.value.path) == case.path, e.value.reason
        for shown in (str(e.value), repr(e.value), *map(str, e.value.to_json().values())):
            assert not any(s in shown for s in case.hides), shown


CASES = [
    pytest.param(suite, case, id=f"{suite}: {case.name}")
    for suite in SUITES
    for case in schema_cases((SUITE / f"{suite}.cases.haus").read_text("utf-8"))
]


@cache
def compiled(suite: str, *, stripped: bool = False) -> Schema:
    text = (SUITE / f"{suite}.schema.haus").read_text("utf-8")
    return compile_schema(without_attributes(text) if stripped else text)


def test_every_suite_has_cases() -> None:
    assert SUITES
    assert all((SUITE / f"{s}.cases.haus").is_file() for s in SUITES)


@pytest.mark.parametrize(("suite", "case"), CASES)
def test_case(suite: str, case: Case) -> None:
    run(compiled(suite), case)


@pytest.mark.parametrize(("suite", "case"), CASES)
def test_case_without_attributes(suite: str, case: Case) -> None:
    """Attributes don't matter (spec §15): the same result without them."""
    run(compiled(suite, stripped=True), case)


@pytest.mark.parametrize("suite", SUITES)
def test_stripping_removes_every_attribute(suite: str) -> None:
    text = (SUITE / f"{suite}.schema.haus").read_text("utf-8")
    stripped = without_attributes(text)
    assert without_attributes(stripped) == stripped
    assert "@" not in stripped
    assert len(stripped) == len(text)
    if suite == "attributes":
        assert stripped != text
        assert compile_schema(stripped).warnings == ()


# Each invalid schema, with a piece of the reason it must be rejected for.
INVALID = {
    "any-arity": "Any takes no arguments",
    "attribute-bom": "expected a value, found '\ufeff'",
    "attribute-duplicate-key": "duplicate key 'a'",
    "attribute-invalid-number": "invalid number '007'",
    "attribute-null": "unexpected identifier 'null'",
    "attribute-on-spread": "attributes can't be put on a spread",
    "attribute-space": "no space is allowed between @deprecated and '('",
    "attribute-too-deep": "nesting deeper than 256 levels",
    "attribute-too-deep-payload": "nesting deeper than 256 levels",
    "attribute-too-deep-record": "nesting deeper than 256 levels",
    "attribute-unclosed": "expected ',' or ')' in the attribute's arguments",
    "attribute-version-directive": "expected a value, found '#'",
    "bidi-in-comment": "raw bidirectional control character U+202E in comment",
    "bidi-in-key": "raw bidirectional control character U+2066",
    "block-quotes-as-key": "expected ':', found '\"'",
    "closed-empty-variant": "a closed variant needs at least one tag",
    "control-in-comment": "raw control character U+0007",
    "control-in-key": "raw control character U+0007",
    "deprecated-blanks": "the text of @deprecated is empty or holds only spaces",
    "deprecated-empty": "the text of @deprecated is empty or holds only spaces",
    "deprecated-number": "@deprecated takes no argument or one string",
    "deprecated-twice": "@deprecated appears twice",
    "deprecated-two-args": "@deprecated takes no argument or one string",
    "duplicate-field": "field x appears twice",
    "duplicate-import": "Date is imported twice",
    "duplicate-tag-spread": "tag X appears twice (from ...B)",
    "duplicate-type": "type A is defined twice",
    "expanded-depth-too-deep": "Secrets nested directly deeper than 4 levels",
    "growing-array": "L passes its parameter a to itself inside a bigger type: instances could grow",
    "growing-mutual-recursion": "A passes its parameter a to B inside a bigger type, and it comes back (A → B → A)",
    "growing-self-recursion": "T passes its parameter a to itself inside a bigger type: instances could grow",
    "growing-swap": "S passes its parameter a to itself inside a bigger type, and it comes back (S → S → S)",
    "growing-three-cycle": "B passes its parameter b to C inside a bigger type, and it comes back (B → C → A → B)",
    "hash-other": 'unexpected character "#"',
    "import-after-chars": "an import after a definition",
    "import-after-type": "an import after a definition",
    "import-and-define": "type Date is already imported",
    "import-bare-path": "expected a module like std/time, @org/name or ./file, found 'foo'",
    "import-dot-alone": 'unexpected character "."',
    "import-dots": "unknown module .../a",
    "import-empty-version": "expected a major version after '@'",
    "import-full-version": "an import names only the major version (@haus-fmt/money@1)",
    "import-leading-zero": "a major version has no leading zeros (@haus-fmt/money@1)",
    "import-minor": "an import names only the major version (@haus-fmt/money@1)",
    "import-no-names": "expected a type name",
    "import-not-a-version": "expected a major version after '@'",
    "import-package-dot-at-end": "unknown module @acme/money.: a package name is @org/name in lowercase",
    "import-package-scope-dot-at-end": "unknown module @acme./money@1: a package name is @org/name in lowercase",
    "import-package-dot-scope": "unknown module @../x: a package name is @org/name in lowercase",
    "import-package-dot-segment": "unknown module @acme/..: a package name is @org/name in lowercase",
    "import-package-three-parts": "unknown module @acme/x/y: a package name is @org/name in lowercase",
    "import-package-uppercase": "a package name is @org/name in lowercase",
    "import-path-at": "expected '(', found 'b'",
    "import-path-backslash": 'unexpected character "\\\\"',
    "import-path-directory-dot-at-end": "./sub./x is not a file path",
    "import-path-dot-at-end": "./foo. is not a file path",
    "import-path-dot-name": "./a/./b is not a file path",
    "import-path-dotdot-alone": "../ is not a file path",
    "import-path-dotdot-middle": "./a/../b is not a file path",
    "import-path-drive": "expected '(', found ':'",
    "import-path-empty-name": "./a//b is not a file path",
    "import-path-hidden": "./.env is not a file path",
    "import-path-percent": "./ is not a file path",
    "import-path-tilde": 'unexpected character "~"',
    "import-path-trailing-slash": "./a/ is not a file path",
    "import-space": "expected a module like std/time, @org/name or ./file",
    "import-std-money": "std/money is no longer a standard module; it is the package @haus-fmt/money",
    "import-std-version": "expected an attribute name after '@'",
    "import-two-versions": "expected a major version after '@'",
    "import-two-dots": "unknown module ..",
    "import-unknown-type": "std/time has no type Moment",
    "import-version-token": "expected a major version after '@'",
    "import-word-path": "expected a module like std/time, @org/name or ./file, found 'Lib'",
    "invalid-escape-in-key": "invalid escape '\\x'",
    "invalid-utf8": "is not UTF-8",
    "key-line-break": "line break in string",
    "line-separator-in-comment": "raw control character U+2028 in comment",
    "line-separator-in-quoted-field": "raw control character U+2028",
    "lone-carriage-return": "carriage return without a line feed",
    "misplaced-stream": "Stream can only be the whole type of a definition",
    "param-twice": "parameter a appears twice",
    "param-underscore": "must start with a lowercase letter",
    "parameter-open": "expected '=', found 'open'",
    "parameter-open-used": "expected a type, found 'open'",
    "parens-too-deep": "types nested deeper than 128 levels",
    "record-comment-comma": "expected a field name, ...Name or '}', found ','",
    "record-lone-comma": "expected a field name, ...Name or '}', found ','",
    "redefine-any": "Any is a prelude type and can't be redefined",
    "redefine-secret": "Secret is a prelude type and can't be redefined",
    "row-parameter": "row parameters (...r) aren't supported",
    "secret-arity": "Secret needs 1 argument",
    "secret-recursion": "type A refers to itself without a record, array or variant in between",
    "spread-comment": "...Name is one word",
    "spread-line-break": "...Name is one word",
    "spread-space": "...Name is one word",
    "spread-cycle": "spreads itself",
    "spread-cycle-alias": "type Q spreads itself",
    "spread-cycle-nested": "spreads itself",
    "spread-generic": "P has parameters (P a); only a type without parameters can be spread",
    "spread-prelude-variant": "Bool is not a variant, so it can't be spread here",
    "spread-std-time": "Date is not a variant, so it can't be spread here",
    "spread-std-uuid": "Uuid is a type of a standard module, which can't be spread",
    "spread-stream": "S is a Stream and can't be spread",
    "spread-variant-into-record": "V is not a record, so it can't be spread here",
    "std-type-without-import": "unknown type Date; import it with: import std/time (Date)",
    "stray-quote-in-key": "expected ':', found '\"'",
    "stray-slash": "unexpected '/'",
    "stream-arity": "Stream needs 1 argument",
    "stream-arity-nested": "Stream needs 1 argument",
    "unguarded-recursion": "refers to itself without a record, array or variant in between",
    "unguarded-unused-generic": "type Q refers to itself without a record, array or variant in between",
    "unknown-parameter": "unknown type parameter a",
    "underscore-type": "types are open by default, so there is no _",
    "underscore-type-argument": "types are open by default, so there is no _",
    "row-parameter-keyword": "row parameters (...in) aren't supported",
    "row-parameter-closed": "row parameters (...closed) aren't supported",
    "attribute-on-spread-no-name": "attributes can't be put on a spread",
    "unknown-type": "unknown type Foo",
    "unterminated-comment": "unterminated block comment",
    "unterminated-string": "unterminated string",
    "variant-bar-only": "expected a tag or ...Name after '|'",
    "variant-bar-only-closed": "expected a tag or ...Name after '|'",
    "variant-trailing-bar": "expected a tag or ...Name after '|'",
    "version-directive": "this file starts with a #haus version directive: it needs a newer version of haus",
    "version-directive-bom": "this file starts with a #haus version directive: it needs a newer version of haus",
    "wrong-arity-generic": "P needs 1 argument (P a), got 2",
    "deprecated-text-bidi": "the text of @deprecated holds U+202E, a control character",
    "deprecated-text-control": "the text of @deprecated holds U+001B, a control character",
    "deprecated-text-too-long": "the text of @deprecated has 513 characters, over 512",
    "duplicate-field-control": "field a\\u{1B}[2Jb appears twice",
    "rule-example-bidi-in-comment": "raw bidirectional control character U+202E in comment",
    "rule-example-block-closing": 'closing """ must be on its own line',
    "rule-example-block-indent": 'line is indented less than the closing """',
    "rule-example-block-opening": 'opening """ must be followed by a line break',
    "rule-example-block-unterminated": "unterminated block string",
    "rule-example-bytes-not-hex": "an example that is no haus value: invalid character 'z' in byte string",
    "rule-example-control-in-string": "raw control character U+001B in string",
    "rule-example-duplicate-key": "an example that is no haus value: duplicate key 'a'",
    "rule-example-exponent-too-large": "exponent larger than 6144",
    "rule-example-invalid-escape": "invalid escape '\\q'",
    "rule-example-invalid-unicode-escape": "is not a Unicode scalar value",
    "rule-example-lone-carriage-return": "carriage return without a line feed",
    "rule-example-nesting-too-deep": "nesting deeper than 256 levels",
    "rule-example-no-value": "an example that is no haus value: unexpected identifier 'abc'",
    "rule-example-number-too-long": "number literal longer than 1000 characters",
    "rule-example-stray-slash": "unexpected '/'",
    "rule-example-string-line-break": "line break in string",
    "rule-example-unterminated-comment": "unterminated block comment",
    "rule-example-unterminated-string": "unterminated string",
    "rule-operations": "the clause of T takes 97 operations for one value, at most 96 (rules.md §7.4)",
    "rule-pattern-blank-escape": "invalid escape",
    "rule-pattern-blank-open": "line break in string",
    "rule-pattern-no-blank-escape": "a blank stands between the parts of a pattern",
    "rule-pattern-no-blank-open": "a blank stands between the parts of a pattern",
    "rule-steps": "the clause of T takes 66 steps for each character of an argument, at most 64 (rules.md §7.5)",
    "rule-string-escape-misplaced": "found a string",
    "rule-text-too-long": "a text of a rule (by, otherwise) of 513 characters, over 512",
    "schema-too-large-instances": "the schema costs too much to load: 16,777,376 with D2, at most 16,777,216"
    " (spec §14). The dearest so far: P (5,241,120), D3 (2,883,936), D4 (1,442,144)",
    "schema-too-large": "the schema costs too much to load: 16,777,248 with R, at most 16,777,216 (spec §14)."
    " The dearest so far: B (64,032), C0 (32,032), C1 (32,032)",
    "secrets-too-deep-in-instance": "Secrets nested directly deeper than 4 levels",
    "secrets-too-deep-argument": "Secrets nested directly deeper than 4 levels",
    "secrets-too-deep-written": "Secrets nested directly deeper than 4 levels",
}


def test_every_invalid_schema_has_a_reason() -> None:
    assert sorted(INVALID) == sorted(p.name.removesuffix(".schema.haus") for p in (SUITE / "invalid").glob("*.haus"))


@pytest.mark.parametrize(("name", "reason"), sorted(INVALID.items()))
def test_invalid_schema(name: str, reason: str) -> None:
    path = SUITE / "invalid" / f"{name}.schema.haus"
    with pytest.raises(HausSchemaFileError) as e:
        try:
            text = path.read_bytes().decode("utf-8")
        except UnicodeDecodeError:
            load_schema(path)  # read as a file is: invalid UTF-8 is invalid-utf8
        else:
            compile_schema(text)
    assert reason in e.value.reason
    assert e.value.code == (SUITE / "invalid" / f"{name}.error").read_text("utf-8").strip()
