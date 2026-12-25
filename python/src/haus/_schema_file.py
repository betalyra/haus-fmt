"""Schema files (`.schema.haus`, spec §14): parse, resolve and check them.

    import std/time (Instant)            built in (spec §13.2)
    import @haus-fmt/money (Money)       a schema package, found by a ModuleResolver
    import ./common (Address)            a schema file next to this one
    type Comment = < Comment { author: String, at: Instant, replies: Array Comment } >

The result is a set of resolved types (`Type`) that `haus.schema` turns into
decoders. The checker enforces what keeps decoding linear (spec §9.9, §9.10):
recursion passes through a record field, array element or variant payload,
and generic types can't grow without bound: no type parameter passes, inside a
bigger type, along a cycle of references back to itself.

A port of typescript/packages/haus/src/schema-file.ts. Errors are
`HausSchemaFileError`, with the position in the schema file.
"""

from __future__ import annotations

import json
import re
from bisect import bisect_right
from collections.abc import Callable, Iterable, Iterator, Mapping, Sequence
from dataclasses import dataclass, field
from functools import cache, partial
from typing import Literal, Never, Protocol, TypeAlias, TypeVar

from ._error_codes import ERROR_CODES, ErrorCode
from ._errors import UNPAIRED_SURROGATE, HausSyntaxError, error_docs, unpaired_surrogate
from ._parser import Parser
from ._rulelang import (
    MAX_LOAD_COST,
    RESERVED,
    RULE_DEFINITIONS,
    Arg,
    CaseShape,
    CompiledRule,
    LoadBudget,
    RuleDef,
    RuleParser,
    TypeInfo,
    load_rules,
)
from ._rulelang import Rule as _Rule
from ._scan import escape_for_message, quote_for_message
from ._std import STD_MODULES, STD_TIME, std_schema
from ._value import String, Value

_T = TypeVar("_T")


class HausSchemaFileError(HausSyntaxError):
    """A schema file that can't be used (spec §14): a syntax error, or a rule it breaks.

    `line` is 1-based, and 0 for an error at no place in a file (a batch runner's file whose types don't
    compile, rules.md Appendix A): its message then has no position, and `to_json()` leaves out `line` and
    `column`."""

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
        super().__init__(reason, offset, line, column, code, hint=hint, expected=expected, found=found)
        if not line:
            self.args = (reason,)

    def _place(self) -> dict[str, object]:
        return super()._place() if self.line else {}


# ── resolved types ───────────────────────────────────────────

BUILTINS: tuple[str, ...] = (
    "String", "Bytes", "Bool", "Decimal", "Int",
    "Int8", "Int16", "Int32", "Int64", "UInt8", "UInt16", "UInt32", "UInt64",
    "Float32", "Float64", "Any",
)  # fmt: skip
"""The prelude's types without parameters."""

ATTRIBUTES: tuple[str, ...] = ("deprecated",)
"""The attributes this version defines (spec §14). Others are accepted, without meaning, with a warning."""

_MOVED_MODULES = {"std/money": "@haus-fmt/money"}
_MOVED_PACKAGES = {"@haus-fmt/uuid": "std/uuid"}
"""Former packages whose types are in a standard module now (spec §13.2): a hint when no package of the name is
given."""
_PRELUDE_GENERIC = {"Array": 1, "Map": 1, "Maybe": 1, "Result": 2, "Secret": 1, "Stream": 1}
_MAX_NESTING = 128
_MAX_INSTANCES = 10_000
MAX_FILES = 256
"""The schema files in one schema, the root included (spec §13.3)."""


@dataclass(frozen=True, slots=True)
class Attribute:
    """`@deprecated("use email")` before a type, field or tag: metadata for tools, never for decoding."""

    name: str
    args: tuple[Value, ...] = ()


@dataclass(frozen=True, slots=True)
class BuiltinType:
    """A prelude type without parameters: `String`, `Int8`, `Any`, …"""

    name: str


@dataclass(frozen=True, slots=True)
class StdType:
    """A type of a standard module: `Date`, `Instant`, …"""

    name: str


@dataclass(frozen=True, slots=True)
class ArrayType:
    item: Type


@dataclass(frozen=True, slots=True)
class MapType:
    value: Type


@dataclass(frozen=True, slots=True)
class MaybeType:
    item: Type


@dataclass(frozen=True, slots=True)
class SecretType:
    """`Secret a`: the same data as `a`, hidden on the host side (spec §15)."""

    item: Type


@dataclass(frozen=True, slots=True)
class Field:
    key: str
    optional: bool
    type: Type
    attributes: tuple[Attribute, ...] = ()
    """Its attributes (a spread copies them with the field). Never read when decoding."""


@dataclass(frozen=True, slots=True)
class RecordType:
    fields: tuple[Field, ...]
    closed: bool
    """`closed { … }`: other fields are an error. Otherwise they are ignored."""


@dataclass(frozen=True, slots=True)
class NoPayload:
    """A case without payload: `Empty`."""


@dataclass(frozen=True, slots=True)
class RecordPayload:
    """`Circle { r: Float64 }`."""

    record: RecordType


@dataclass(frozen=True, slots=True)
class PositionalPayload:
    """`Point Float64 Float64`; also `Circle Disc`, a record case by name (see `record`)."""

    items: tuple[Type, ...]
    parameter: bool = False
    """Its one argument is written as a type parameter (`Ok a` of `Result e a`): never a record case."""

    @property
    def record(self) -> RecordType | None:
        """The record of a record case written by name (spec §15), else None.

        A case with one argument whose type is a record is a record case, however the record is
        written: `Circle Disc` with `type Disc = { r: Float64 }`, through aliases, or a name applied
        to arguments that gives a record (`Found (Page Int)`). Its data is that of `Circle { … }`.
        A type parameter is not a record, even where the argument given for it is one.
        """
        if len(self.items) != 1 or self.parameter:
            return None
        return record_of(self.items[0])


Payload: TypeAlias = NoPayload | RecordPayload | PositionalPayload


@dataclass(frozen=True, slots=True)
class Case:
    tag: str
    payload: Payload
    attributes: tuple[Attribute, ...] = ()
    """Its attributes (a spread copies them with the case). Never read when decoding."""


@dataclass(frozen=True, slots=True)
class VariantType:
    cases: tuple[Case, ...]
    open: bool
    """Not `closed`: other tags decode to unknown values."""


@dataclass(frozen=True, slots=True, eq=False)
class RefType:
    """A named type: how recursion is represented. Equal only to itself."""

    instance: Instance


@dataclass(frozen=True, slots=True)
class ParamType:
    """A type parameter, only in the template of a generic type."""

    name: str


Type: TypeAlias = (
    BuiltinType
    | StdType
    | ArrayType
    | MapType
    | MaybeType
    | SecretType
    | RecordType
    | VariantType
    | RefType
    | ParamType
)


def record_of(t: Type) -> RecordType | None:
    """The record a type is through names (`type Disc = { … }`, aliases, applied names), else None.

    Not through `Secret`, `Maybe` or a type parameter. Read once the schema is checked.
    """
    seen: set[int] = set()
    while isinstance(t, RefType) and id(t.instance) not in seen:
        seen.add(id(t.instance))
        t = t.instance.body
    return t if isinstance(t, RecordType) else None


@dataclass(frozen=True, slots=True)
class Definition:
    """A type definition of a schema file."""

    name: str
    id: str
    """The type's identity, the same in every language: `@haus-fmt/money@1#Money`, `<file id>#Name`, or the name."""
    module: str | None
    """The identity of the file that defines it; None for the root file when it has no id."""
    params: tuple[str, ...]
    doc: str
    """The `//` comment lines just above the definition."""
    source: str
    """The definition's source text, with its comment and attributes."""
    attributes: tuple[Attribute, ...]
    offset: int


class Instance:
    """A named type applied to its arguments: `Comment`, `List Int`. References point here."""

    __slots__ = ("args", "body", "definition", "key", "state", "stream")

    def __init__(self, definition: Definition, args: tuple[Type, ...], key: str) -> None:
        self.definition = definition
        self.args = args
        self.key = key
        self.body: Type = VariantType((), open=False)
        self.stream = False
        """`type Events = Stream Event`: a file of `body` values."""
        self.state: Literal["new", "evaluating", "done"] = "new"

    @property
    def name(self) -> str:
        return self.definition.name

    def __repr__(self) -> str:
        return f"Instance({self.key})"


WarningKind: TypeAlias = Literal["unknown-attribute", "deprecated", "no-json-form", "unused-codec"]


@dataclass(frozen=True, slots=True)
class SchemaWarning:
    """Something a tool should point out without failing (spec §14)."""

    kind: WarningKind
    """`unknown-attribute`: `@since(…)` and the like; `deprecated`: a use of a `@deprecated` type;
    `no-json-form`: a record case with a field `_tag` or `_args`, which has no schema-based JSON form (spec §16);
    `unused-codec`: a codec set for an id no type of the schema has (packages.md §7)."""
    message: str
    offset: int
    """Code point offsets into the schema file, `end` exclusive."""
    end: int
    line: int
    """1-based; 0 for a warning about no place in the file (`unused-codec`: about the codecs)."""
    column: int

    @property
    def code(self) -> WarningKind:
        """Its code (spec §17): the same as `kind`."""
        return self.kind

    @property
    def hint(self) -> str:
        """The catalogue's fix for the code."""
        return ERROR_CODES[self.kind].hint

    @property
    def docs(self) -> str:
        """`https://haus-fmt.org/docs/errors#<code>`"""
        return error_docs(self.kind)

    def to_json(self) -> dict[str, object]:
        """The JSON form of spec §17: `{ code, message, line, column, hint, docs }`, without `line` and
        `column` for a warning about no place."""
        place: dict[str, object] = {"line": self.line, "column": self.column} if self.line else {}
        return {"code": self.kind, "message": self.message, **place, "hint": self.hint, "docs": self.docs}


@dataclass(frozen=True, slots=True)
class SchemaFile:
    """A checked schema file."""

    definitions: tuple[Definition, ...]
    """The file's own definitions, in source order."""
    imports: Mapping[str, str]
    """Types imported from standard modules, by name."""
    imported: Mapping[str, Definition]
    """Types imported from other files and packages, by the name they have here."""
    id: str | None
    warnings: tuple[SchemaWarning, ...]
    """Attributes this version doesn't define, uses of deprecated types, and cases without a
    schema-based JSON form, in this file only."""
    instances: Mapping[str, Instance]
    """The template instance of each definition (own and imported), by name here."""
    rules: Mapping[str, CompiledRule] = field(default_factory=dict[str, CompiledRule])
    """The rule of each type that has one (rules.md), in this file and the files it imports, by type id."""

    def definition(self, name: str) -> Definition | None:
        """The definition named `name` here, own or imported."""
        return next((d for d in self.definitions if d.name == name), None) or self.imported.get(name)

    def instance(self, name: str) -> Instance | None:
        """The instance of a definition without parameters, to decode with."""
        inst = self.instances.get(name)
        return inst if inst is not None and not inst.definition.params else None


def deprecation(attributes: Sequence[Attribute]) -> str | None:
    """The message of `@deprecated` among `attributes` ("" without one), or None when it isn't there."""
    for a in attributes:
        if a.name == "deprecated":
            match a.args:
                case (String(why),):
                    return why
                case _:
                    return ""
    return None


def deprecation_note(name: str, attributes: Sequence[Attribute]) -> str | None:
    why = deprecation(attributes)
    return None if why is None else f"{quote(name)} is deprecated" + (f": {quote(why)}" if why else "")


# ── imports ──────────────────────────────────────────────────


@dataclass(frozen=True, slots=True)
class ResolvedModule:
    """A schema file found for an import."""

    key: str
    """Unique for each file (e.g. its absolute path); passed back as `from_key` for its own imports."""
    id: str
    """The file's identity: `@haus-fmt/money@1` for a package's schema, `./` and the path from the root without
    `.schema.haus` for other files (`./billing/order`, spec §13.3)."""
    text: str
    version: str | None = None
    """The package version (semver), checked against an `@major` in the import."""
    path: str | None = None
    """Where the file is, for messages (such as its path relative to the build's root); by default `key`."""


class ModuleResolver(Protocol):
    """Finds the schema files imports name, when the schema is built (never while data is parsed, §9.2)."""

    def resolve(self, module: str, from_key: str | None) -> ResolvedModule:
        """`module` as written without `@major` (`@haus-fmt/money`, `./common`), imported by `from_key`.

        Raise an exception with a readable message when it can't be found (code
        `import-not-found`), or a `ModuleError` for another code.
        """
        ...


class ModuleError(Exception):
    """An error a resolver raises for a code other than `import-not-found`.

    `package-path`: a file outside its package; `package-manifest`: a broken
    manifest; `duplicate-package`: two packages with one name (spec §13.3).
    The message never quotes a file the resolver refused to read.
    """

    def __init__(self, code: ErrorCode, message: str) -> None:
        super().__init__(message)
        self.code: ErrorCode = code


escape = escape_for_message
"""`text` with control and bidirectional characters escaped as `\\u{…}`, for a message (spec §9.2)."""
quote = quote_for_message
"""Text from a file (a token, a name, a version) as a message quotes it: escaped, at most 40 characters."""


def _listed(names: Iterable[str]) -> str:
    """Up to ten names, each as a message quotes it, and how many there are if there are more."""
    ns = list(names)
    shown = ", ".join(map(quote, ns[:10]))
    return shown if len(ns) <= 10 else f"{shown}, … ({len(ns)})"


# ── lexer ────────────────────────────────────────────────────


class Fail(Protocol):
    """Fails with an error at `pos` of a schema file."""

    def __call__(
        self,
        code: ErrorCode,
        reason: str,
        pos: int,
        *,
        hint: str | None = None,
        expected: str | None = None,
        found: str | None = None,
    ) -> Never: ...


TokenKind: TypeAlias = Literal["upper", "lower", "string", "attribute", "punct", "eof"]


@dataclass(frozen=True, slots=True)
class _Token:
    kind: TokenKind
    value: str
    pos: int
    error: HausSyntaxError | None = None
    """A quoted key that doesn't read (`"a: Int, b: "" }`, its second '"' running into the line break)
    carries its error, raised only when the parser takes it: a '"' where a key can't be is a syntax error
    there, as in Lean, which reads a string only where one may be."""


_PUNCT = ("...", "{", "}", "<", ">", "(", ")", "|", ":", "?", ",", "=", "/")
_IDENT = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")
_MODULE = re.compile(r"std/[a-z_][A-Za-z0-9_]*|@[A-Za-z0-9_.\-/@~]+|\.[A-Za-z0-9_.\-/]+")
"""The module of an import as written (grammar `module`), no whitespace inside; what it names is checked on loading.

A package (`@org/name@1`) is read to the end of its version, so `@a/b@1~x` names the version `1~x`
(`import-version`); a file path (`./name`) has only A-Z, a-z, 0-9, `_`, `.`, `/` and `-` (grammar `path`),
so `./a~b` and `./a@1` end before the `~` and the `@`."""
_PATH_NAME = r"[A-Za-z0-9_-][A-Za-z0-9_.-]*"
FILE_PATH = re.compile(rf"(?:\./|(?:\.\./)+){_PATH_NAME}(?:/{_PATH_NAME})*")
PATH_NAME = re.compile(_PATH_NAME)
"""A name of a path as an import spells it (grammar `path_name`): also every name from the root to the entry file
(spec §13.3, packages.identity.entry-names). Always `fullmatch`."""
"""A file path (grammar `path`): `..` only at its start, then names; no `.` name, no empty name, no `/` at the end."""
_MAJOR_VERSION = re.compile(r"0|[1-9][0-9]*")
"""The version an import may name: a major version, without leading zeros (spec §13.3)."""
_VERSION_DIGITS = re.compile(r"([0-9]+)(\.|$)")


def _import_version_error(fail: Fail, name: str, version: str, pos: int) -> Never:
    """`@haus-fmt/money@1.1`, `@01`, `@x`: an import names only a major version (code `import-version`)."""
    name, version = quote(name), quote(version)
    digits = _VERSION_DIGITS.match(version)
    major = (digits[1].lstrip("0") or "0") if digits else ""
    if digits and digits[2] == ".":
        fail(
            "import-version",
            f"{name}@{version}: an import names only the major version ({name}@{major})",
            pos,
            hint="An import names only the major version (`@1`); the minimum minor goes in your package manager's"
            " dependency range.",
        )
    if digits:
        fail(
            "import-version",
            f"{name}@{version}: a major version has no leading zeros ({name}@{major})",
            pos,
            hint="Write the major version without leading zeros (`@1`).",
        )
    fail(
        "import-version",
        f"{name}@{version}: expected a major version after '@', like {name}@1",
        pos,
        hint="An import names only the major version (`@1`), or none.",
    )


_ATTRIBUTE = re.compile(r"@([a-z_][A-Za-z0-9_]*)")
_PARAM = re.compile(r"[a-z][A-Za-z0-9_]*")


class _Lexer:
    __slots__ = ("data", "fail", "pos", "quote_at", "text")

    def __init__(self, text: str, fail: Fail) -> None:
        self.text = text
        self.fail = fail
        self.pos = 1 if text.startswith("\ufeff") else 0
        if text.startswith("#haus", self.pos):
            fail(
                "version-directive",
                "this file starts with a #haus version directive: it needs a newer version of haus",
                self.pos,
            )
        self.data = Parser(text)
        """Comments, whitespace and `"…"` strings are those of data files (spec §14), read by the data parser."""
        self.quote_at = -1
        """Where the third '"' of a `\"\"\"` is: a token of its own (`next`)."""

    def raise_(self, e: HausSyntaxError) -> Never:
        """Fails with an error of the data parser (its code), where it is in the schema file."""
        self.fail(e.code, e.reason, e.offset)

    def skip(self) -> None:
        """Skip whitespace and comments: those of data files (spec §14), read by the data parser."""
        try:
            self.pos = self.data.trivia_end(self.pos)
        except HausSyntaxError as e:
            self.raise_(e)

    def next(self) -> _Token:
        self.skip()
        s, pos = self.text, self.pos
        if pos >= len(s):
            return _Token("eof", "", pos)
        if m := _IDENT.match(s, pos):
            self.pos = m.end()
            return _Token("upper" if m[0][0].isupper() else "lower", m[0], pos)
        # (The module after `import` is read by the parser: _SchemaParser.parse_module.)
        if s[pos] == "@":
            if not (m := _ATTRIBUTE.match(s, pos)):
                self.fail("schema-syntax", "expected an attribute name after '@', like @deprecated", pos)
            self.pos = m.end()
            return _Token("attribute", m[1], pos)
        if s[pos] == '"':
            # `"""` is the string "" and a '"' that no rule takes: the grammar has no block strings.
            if self.quote_at == pos:
                self.pos = pos + 1
                return _Token("punct", '"', pos)
            if s.startswith('"""', pos):
                self.pos = self.quote_at = pos + 2
                return _Token("string", "", pos)
            try:
                value, self.pos = self.data.value_at(pos)
            except HausSyntaxError as e:
                return _Token("string", "", pos, e)
            assert isinstance(value, String)
            return _Token("string", value.value, pos)
        for p in _PUNCT:
            if s.startswith(p, pos):
                self.pos = pos + len(p)
                return _Token("punct", p, pos)
        self.fail("schema-syntax", f"unexpected character {json.dumps(escape(s[pos]), ensure_ascii=False)}", pos)


# ── syntax tree ──────────────────────────────────────────────


@dataclass(frozen=True, slots=True)
class _Name:
    name: str
    pos: int


@dataclass(frozen=True, slots=True)
class _Var:
    name: str
    pos: int


@dataclass(frozen=True, slots=True)
class _App:
    head: str
    args: tuple[_Node, ...]
    pos: int


@dataclass(frozen=True, slots=True)
class _Spread:
    """`...Name`. `at` is how many own fields or cases come before it, to keep the written order."""

    name: str
    at: int
    pos: int


@dataclass(frozen=True, slots=True)
class _AttributeNode:
    attribute: Attribute
    pos: int
    end: int


@dataclass(frozen=True, slots=True)
class _RawWarning:
    kind: WarningKind
    message: str
    pos: int
    end: int


@dataclass(frozen=True, slots=True)
class _FieldNode:
    key: str
    optional: bool
    type: _Node
    pos: int
    attributes: tuple[Attribute, ...]


@dataclass(frozen=True, slots=True)
class _RecordNode:
    fields: tuple[_FieldNode, ...]
    spreads: tuple[_Spread, ...]
    closed: bool
    pos: int


@dataclass(frozen=True, slots=True)
class _CaseNode:
    tag: str
    args: tuple[_Node, ...]
    pos: int
    attributes: tuple[Attribute, ...]


@dataclass(frozen=True, slots=True)
class _VariantNode:
    cases: tuple[_CaseNode, ...]
    spreads: tuple[_Spread, ...]
    closed: bool
    pos: int


_Node: TypeAlias = _Name | _Var | _App | _RecordNode | _VariantNode


@dataclass(frozen=True, slots=True)
class _TypeDecl:
    name: str
    params: tuple[tuple[str, int], ...]
    body: _Node
    pos: int
    end: int
    doc_start: int
    doc: str
    attributes: tuple[Attribute, ...]
    rule: _Rule | None = None
    """Its rule (rules.md), if it has one."""
    direct_variant: bool = False
    """The body is a variant written directly, not in parentheses (rules.md §2.2)."""
    closed_empty: int | None = None
    """Where `closed < >` is in it, when the parser was asked to let it pass (a batch runner, rules.md App. A)."""


@dataclass(frozen=True, slots=True)
class _ImportDecl:
    module: str
    names: tuple[tuple[str, int], ...]
    pos: int


_KEYWORDS = frozenset({"type", "import", "closed"})


class _SchemaParser:
    """Recursive descent over the tokens, following spec/grammar.ebnf."""

    def __init__(self, text: str, fail: Fail, *, runner: bool = False) -> None:
        if (at := unpaired_surrogate(text)) is not None:
            fail("invalid-utf8", UNPAIRED_SURROGATE, at)  # a str can hold one; UTF-8 can't (spec §4)
        self.text = text
        self.fail = fail
        self.runner = runner
        """A batch runner's reading (rules.md Appendix A): `closed < >` is left to the rule checks."""
        self.closed_empty: int | None = None
        self.items: list[_TypeDecl | RuleDef] = []
        """The type definitions and the rule language's definitions, in source order."""
        self.lexer = _Lexer(text, fail)
        self.tok = self.lexer.next()
        self.depth = 0
        self.last_end = 0
        self.attributes: list[_AttributeNode] = []
        """Every attribute, in source order."""
        self.warnings: list[_RawWarning] = []

    def advance(self) -> _Token:
        t = self.tok
        if t.error:
            self.lexer.raise_(t.error)
        self.last_end = self.lexer.pos
        self.tok = self.lexer.next()
        return t

    def kind(self) -> TokenKind:
        """The current token's kind (a method, so that checks don't narrow it across `advance()`)."""
        return self.tok.kind

    def is_(self, value: str) -> bool:
        return self.kind() == "punct" and self.tok.value == value

    def expect(self, value: str) -> _Token:
        if not self.is_(value):
            self.unexpected(f"'{value}'")
        return self.advance()

    def unexpected(self, what: str, code: ErrorCode = "schema-syntax") -> Never:
        t = self.tok
        # A '/' that doesn't start a comment, where whitespace may be: as in data (§14).
        if t.kind == "punct" and t.value == "/":
            self.fail("stray-slash", "unexpected '/' (comments are // or /* */)", t.pos)
        # A quoted key that doesn't read is found as its '"'.
        found = "end of file" if t.kind == "eof" else "'\"'" if t.error else f"'{quote(t.value)}'"
        self.fail(code, f"expected {what}, found {found}", t.pos, expected=what, found=found)

    def keyword(self) -> str | None:
        t = self.tok
        return t.value if t.kind == "lower" and t.value in _KEYWORDS else None

    def parse_file(self) -> tuple[list[_ImportDecl], list[_TypeDecl]]:
        imports: list[_ImportDecl] = []
        types: list[_TypeDecl] = []
        while self.kind() != "eof":
            attributes = self.parse_attributes()
            kw = self.keyword()
            if kw == "type":
                types.append(self.parse_type(attributes))
                self.items.append(types[-1])
            elif attributes:
                self.unexpected("a type definition after the attribute (attributes go before a type, a field or a tag)")
            elif kw == "import":
                imports.append(self.parse_import())
            elif self.kind() == "lower" and self.tok.value in RULE_DEFINITIONS:
                parser = self.rule_parser()
                self.items.append(parser.definition())
                self.resume(parser.prev_end)
            else:
                self.unexpected("'type', 'import', 'chars', 'pattern' or 'fn'")
        return imports, types

    def rule_parser(self) -> RuleParser:
        """The rule language's parser, from the current token (rules.md §3)."""
        return RuleParser(self.text, self.tok.pos, self.lexer.data, self.fail)

    def resume(self, end: int) -> None:
        """Goes on after the rule language's text, which ends at `end`."""
        self.lexer.pos = end
        self.last_end = end
        self.tok = self.lexer.next()

    # ── attributes ──

    def parse_attributes(self) -> list[_AttributeNode]:
        out: list[_AttributeNode] = []
        while self.kind() == "attribute":
            a = self.parse_attribute()
            self.check_attribute(a, out)
            out.append(a)
            self.attributes.append(a)
        return out

    def parse_attribute(self) -> _AttributeNode:
        t = self.advance()
        name_end = t.pos + 1 + len(t.value)
        args: tuple[Value, ...] = ()
        if self.is_("("):
            if self.tok.pos != name_end:
                self.fail("attribute-space", f"no space is allowed between @{quote(t.value)} and '('", name_end)
            args = self.parse_attribute_args(self.tok.pos)
        return _AttributeNode(Attribute(t.value, args), t.pos, self.last_end)

    def check_attribute(self, a: _AttributeNode, before: Sequence[_AttributeNode]) -> None:
        """Spec §14: a defined attribute takes its arguments, once; others are accepted with a warning."""
        name = a.attribute.name
        if name not in ATTRIBUTES:
            known = ", ".join(f"@{n}" for n in ATTRIBUTES)
            message = f"unknown attribute @{quote(name)}: this version of haus gives it no meaning (it knows {known})"
            self.warnings.append(_RawWarning("unknown-attribute", message, a.pos, a.end))
            return
        if any(b.attribute.name == name for b in before):
            self.fail("attribute-twice", f"@{name} appears twice here", a.pos)
        match a.attribute.args:
            case () | (String(),):
                pass
            case _:
                self.fail(
                    "attribute-arguments",
                    '@deprecated takes no argument or one string: @deprecated or @deprecated("use email")',
                    a.pos,
                )

    def parse_attribute_args(self, open_: int) -> tuple[Value, ...]:
        """`( value, … )` at `open_`: haus values, read by the data parser."""
        values: list[Value] = []
        lexer, text = self.lexer, self.text
        data = Parser(text)
        lexer.pos = open_ + 1
        while True:
            lexer.skip()
            c = text[lexer.pos : lexer.pos + 1]
            if c == ")":
                if not values:
                    self.fail(
                        "attribute-arguments",
                        "an attribute's ( … ) needs at least one value; write it without parentheses",
                        open_,
                    )
                break
            if c == "":
                self.fail("unclosed-bracket", "unclosed '(' of an attribute", open_)
            try:
                value, lexer.pos = data.value_at(lexer.pos)
            except HausSyntaxError as e:
                lexer.raise_(e)
            values.append(value)
            lexer.skip()
            if text.startswith(",", lexer.pos):
                lexer.pos += 1
            elif not text.startswith(")", lexer.pos):
                self.fail("missing-comma", "expected ',' or ')' in the attribute's arguments", lexer.pos)
        lexer.pos += 1
        self.last_end = lexer.pos
        self.tok = lexer.next()
        return tuple(values)

    # ── imports and definitions ──

    def parse_module(self) -> str:
        """The module of an import (grammar `module`), the current token being `import`.

        `std/` and an identifier, or `@` or `.` and the characters a module may have
        after it, with no whitespace inside (`std/ time` is not a module). Read from
        the text, as the lexer doesn't know modules; what it names is checked when
        the import is loaded.
        """
        lexer = self.lexer
        lexer.skip()
        start = lexer.pos
        m = _MODULE.match(self.text, start)
        if not m:
            self.tok = lexer.next()
            self.unexpected("a module like std/time, @org/name or ./file")
        module = m[0]
        # `@org/name@V`: an import names only a major version (spec §13.3).
        at = module.find("@", 1) if module.startswith("@") else -1
        if at >= 0 and not _MAJOR_VERSION.fullmatch(module[at + 1 :]):
            _import_version_error(self.fail, module[:at], module[at + 1 :], start)
        # `./a/../b`, `./a/`, `./a//b`, `./.x`, `./`: not a path (grammar `path`, spec §13.3).
        if module.startswith(("./", "../")) and not FILE_PATH.fullmatch(module):
            self.fail(
                "schema-syntax",
                f"{quote(module)} is not a file path: it goes up with .. only at its start, then names files and"
                " directories; a name starts with a letter, a digit, _ or -, and the path doesn't end in /",
                start,
            )
        lexer.pos = m.end()
        self.last_end = lexer.pos
        self.tok = lexer.next()
        return module

    def parse_import(self) -> _ImportDecl:
        # The token after `import` is read by parse_module, not the lexer.
        pos = self.tok.pos
        module = self.parse_module()
        self.expect("(")
        names: list[tuple[str, int]] = []
        while not self.is_(")"):
            if self.kind() != "upper":
                self.unexpected("a type name")
            t = self.advance()
            names.append((t.value, t.pos))
            if not self.is_(")"):
                self.expect(",")
        if not names:
            self.unexpected("a type name (an import names at least one type)", "unknown-import")
        self.advance()
        return _ImportDecl(module, tuple(names), pos)

    def parse_type(self, attributes: Sequence[_AttributeNode]) -> _TypeDecl:
        pos = self.advance().pos
        if self.kind() != "upper":
            self.unexpected("a type name (starting with a capital letter)")
        name = self.advance().value
        params: list[tuple[str, int]] = []
        while self.kind() == "lower" and not self.keyword() and self.tok.value not in RESERVED:
            t = self.advance()
            params.append((t.value, t.pos))
        self.expect("=")
        direct = self.is_("<") or (self.kind() == "lower" and self.tok.value == "closed")
        self.closed_empty = None
        body = self.parse_app()
        end = self.last_end
        closed_empty = self.closed_empty
        rule = None
        if self.kind() == "lower" and self.tok.value == "by":
            parser = self.rule_parser()
            rule = parser.rule()
            self.resume(parser.prev_end)
        doc_start, doc = _doc_comment(self.text, attributes[0].pos if attributes else pos)
        attrs = tuple(a.attribute for a in attributes)
        direct = direct and isinstance(body, _VariantNode)
        return _TypeDecl(name, tuple(params), body, pos, end, doc_start, doc, attrs, rule, direct, closed_empty)

    # ── types ──

    def _nested(self, pos: int) -> None:
        self.depth += 1
        if self.depth > _MAX_NESTING:
            self.fail("type-too-deep", f"types nested deeper than {_MAX_NESTING} levels", pos)

    def parse_app(self) -> _Node:
        """`Name atom*`, or a single atom."""
        if self.kind() == "upper":
            head = self.advance()
            args: list[_Node] = []
            while self.starts_atom():
                args.append(self.parse_atom())
            return _App(head.value, tuple(args), head.pos) if args else _Name(head.value, head.pos)
        return self.parse_atom()

    def starts_atom(self) -> bool:
        t = self.tok
        match t.kind:
            case "upper":
                return True
            case "lower":
                return (self.keyword() is None and t.value not in RESERVED) or t.value == "closed"
            case "punct":
                return t.value in ("(", "{", "<")
            case _:
                return False

    def parse_atom(self) -> _Node:
        t = self.tok
        if t.kind == "upper":
            self.advance()
            return _Name(t.value, t.pos)
        if t.kind == "lower" and t.value == "closed":
            self.advance()
            if self.is_("{"):
                return self.inner(t.pos, lambda: self.parse_record(closed=True))
            if self.is_("<"):
                return self.inner(t.pos, lambda: self.parse_variant(closed=True))
            self.unexpected("a record { … } or a variant < … > after 'closed'")
        if t.kind == "lower" and not self.keyword() and t.value not in RESERVED:
            if t.value == "_":
                self.fail(
                    "underscore-type",
                    "types are open by default, so there is no _: write < > for any tag, or a type parameter",
                    t.pos,
                )
            self.advance()
            return _Var(t.value, t.pos)
        if self.is_("("):
            self.advance()
            node = self.inner(t.pos, self.parse_app)
            self.expect(")")
            return node
        if self.is_("{"):
            return self.inner(t.pos, lambda: self.parse_record(closed=False))
        if self.is_("<"):
            return self.inner(t.pos, lambda: self.parse_variant(closed=False))
        self.unexpected("a type")

    def inner(self, pos: int, f: Callable[[], _Node]) -> _Node:
        """`f()` one nesting level deeper."""
        self._nested(pos)
        try:
            return f()
        finally:
            self.depth -= 1

    def parse_spread(self, at: int) -> _Spread:
        """`...Name`, at the `...`: one token, nothing between `...` and the name (spec §14)."""
        dots = self.tok.pos
        # Checked before the next token is read, which would skip whitespace and comments.
        if self.text[dots + 3 : dots + 4] in (" ", "\t", "\n", "\r", "/"):
            self.fail(
                "schema-syntax",
                "...Name is one word: nothing may come between '...' and the type name (...UserEvent)",
                dots + 3,
            )
        self.advance()
        t = self.tok
        if t.kind == "lower" and not self.keyword():
            self.fail(
                "row-parameter",
                f"row parameters (...{quote(t.value)}) aren't supported; spread a named type instead: ...UserEvent",
                t.pos,
            )
        if t.kind != "upper":
            self.unexpected("a type name after '...': ...UserEvent")
        self.advance()
        return _Spread(t.value, at, t.pos)

    def parse_record(self, *, closed: bool) -> _RecordNode:
        pos = self.advance().pos
        if self.is_("|"):
            self.fail("schema-syntax", "{| … |} is gone: write closed { … } for a closed record", self.tok.pos)
        fields: list[_FieldNode] = []
        spreads: list[_Spread] = []
        while not self.is_("}"):
            attributes = self.parse_attributes()
            if self.is_("..."):
                if attributes:
                    self.fail(
                        "attribute-on-spread",
                        "attributes can't be put on a spread: the fields it copies keep their own",
                        attributes[0].pos,
                    )
                spreads.append(self.parse_spread(len(fields)))
            else:
                k = self.tok
                if k.kind not in ("lower", "string"):
                    self.unexpected(
                        "a field name after the attribute" if attributes else "a field name, ...Name or '}'"
                    )
                self.advance()
                optional = self.is_("?")
                if optional:
                    self.advance()
                self.expect(":")
                type_ = self.parse_app()
                attrs = tuple(a.attribute for a in attributes)
                fields.append(_FieldNode(k.value, optional, type_, k.pos, attrs))
            if self.is_(","):
                self.advance()
            elif not self.is_("}"):
                self.unexpected("',' or '}'")
        self.expect("}")
        return _RecordNode(tuple(fields), tuple(spreads), closed, pos)

    def parse_variant(self, *, closed: bool) -> _VariantNode:
        pos = self.advance().pos
        cases: list[_CaseNode] = []
        spreads: list[_Spread] = []
        if self.is_("|"):
            self.advance()
        while not self.is_(">"):
            attributes = self.parse_attributes()
            if self.kind() == "upper":
                tag = self.advance()
                args: list[_Node] = []
                while self.starts_atom():
                    args.append(self.parse_atom())
                attrs = tuple(a.attribute for a in attributes)
                cases.append(_CaseNode(tag.value, tuple(args), tag.pos, attrs))
            elif self.is_("..."):
                if attributes:
                    self.fail(
                        "attribute-on-spread",
                        "attributes can't be put on a spread: the tags it copies keep their own",
                        attributes[0].pos,
                    )
                spreads.append(self.parse_spread(len(cases)))
            else:
                self.unexpected("a tag after the attribute" if attributes else "a tag, ...Name or '>'")
            if self.is_(">"):
                break
            self.expect("|")
            # The grammar has no '|' after the last alternative: `< Y | >` is an error.
            if self.is_(">"):
                self.unexpected("a tag or ...Name after '|'")
        self.advance()
        if closed and not cases and not spreads:
            if not self.runner:
                self.fail(
                    "closed-empty-variant",
                    "a closed variant needs at least one tag (closed < > would accept nothing)",
                    pos,
                )
            if self.closed_empty is None:
                self.closed_empty = pos
        return _VariantNode(tuple(cases), tuple(spreads), closed, pos)


def _children(n: _Node) -> tuple[_Node, ...]:
    match n:
        case _App(args=args):
            return args
        case _RecordNode(fields=fields):
            return tuple(f.type for f in fields)
        case _VariantNode(cases=cases):
            return tuple(a for c in cases for a in c.args)
        case _:
            return ()


def _nodes(n: _Node) -> Iterator[_Node]:
    """`n` and every type node inside it, depth first (nesting is limited to _MAX_NESTING)."""
    yield n
    for child in _children(n):
        yield from _nodes(child)


def _names_in(n: _Node) -> Iterator[tuple[str, int]]:
    """The type names `n` refers to, spreads included, with their positions."""
    for x in _nodes(n):
        match x:
            case _Name(name, pos) | _App(name, _, pos):
                yield name, pos
            case _RecordNode(spreads=spreads) | _VariantNode(spreads=spreads):
                yield from ((s.name, s.pos) for s in spreads)
            case _:
                pass


def _doc_comment(text: str, pos: int) -> tuple[int, str]:
    """The `//` lines directly above `pos` (no blank line in between), and where they start."""
    lines: list[str] = []
    start = text.rfind("\n", 0, pos) + 1
    while start > 0:
        prev = text.rfind("\n", 0, start - 1) + 1
        line = text[prev : start - 1].strip()
        if not line.startswith("//"):
            break
        lines.append(re.sub(r"^// ?", "", line))
        start = prev
    return start, "\n".join(reversed(lines))


class _Lines:
    """Where a text's lines start: the line and column of many positions in it, without counting from its start for
    each."""

    __slots__ = ("starts",)

    def __init__(self, text: str) -> None:
        self.starts = [0, *(m.end() for m in re.finditer("\n", text))]

    def place(self, pos: int) -> tuple[int, int]:
        """The line and column of a position, 1-based."""
        line = bisect_right(self.starts, pos)
        return line, pos - self.starts[line - 1] + 1


def _fail_in(text: str) -> Fail:
    def fail(
        code: ErrorCode,
        reason: str,
        pos: int,
        *,
        hint: str | None = None,
        expected: str | None = None,
        found: str | None = None,
    ) -> Never:
        e = HausSyntaxError.at(text, pos, code, reason)
        raise HausSchemaFileError(reason, e.offset, e.line, e.column, code, hint=hint, expected=expected, found=found)

    return fail


def without_attributes(text: str) -> str:
    """The schema file with every attribute replaced by spaces (line breaks kept), so positions stay.

    Decoding with the result is the same as with the file (spec §15, "Attributes don't matter").
    Raises `HausSchemaFileError` when the file can't be parsed.
    """
    parser = _SchemaParser(text, _fail_in(text))
    parser.parse_file()
    out: list[str] = []
    at = 0
    for a in parser.attributes:
        out += [text[at : a.pos], re.sub(r"[^\n]", " ", text[a.pos : a.end])]
        at = a.end
    return "".join(out) + text[at:]


# ── resolution and checking ──────────────────────────────────


@dataclass(slots=True, eq=False)
class _Unit:
    """One schema file: the root, or one it imports."""

    root: bool
    id: str | None
    text: str
    fail: Fail
    warnings: list[_RawWarning]
    own: dict[str, _Def] = field(default_factory=dict[str, "_Def"])
    """Its own definitions: what other files can import."""
    scope: dict[str, _Def] = field(default_factory=dict[str, "_Def"])
    """Every named type in scope: its own and imported ones."""
    std: dict[str, str] = field(default_factory=dict[str, str])
    items: list[_TypeDecl | RuleDef] = field(default_factory=list["_TypeDecl | RuleDef"])
    """Its type definitions and rule-language definitions, in source order (rules.md §8.1)."""
    time_import: int | None = None
    """Where it first imports std/time, whose patterns' cost the schema's load cost counts (rules.md §7.8)."""
    is_standard: bool = False
    """A standard module loaded as a schema file (std/uuid), whose types can't be spread (spec §14)."""


@dataclass(slots=True, eq=False)
class _Def:
    decl: _TypeDecl
    unit: _Unit
    definition: Definition | None = None

    @property
    def params(self) -> tuple[str, ...]:
        return tuple(p for p, _ in self.decl.params)


_WANTED_MAJOR = re.compile(r"@.+@([0-9]+)")
_PACKAGE_OR_FILE = re.compile(r"@[^/]+/|\.\.?/")
_PACKAGE_IMPORT = re.compile(
    r"@(?!node_modules/)[a-z0-9][a-z0-9._-]*/(?!node_modules(?:@|\Z))[a-z0-9][a-z0-9._-]*(?:@[0-9]+)?"
)
"""A package import: npm's rules for scoped names, in lowercase, no part `node_modules` (spec §13.3)."""
_PACKAGE_ID = re.compile(r"(@[^@/]+/[^@/]+)@[0-9]+")
"""The id of a package's schema, `@org/name@major`, with the package's name."""


def _applied(name: str, d: _Def) -> str:
    """`Pair a b`: how the type is written with its parameters, as a message quotes it."""
    return quote(" ".join((name, *d.params[:20])))


def _plural(n: int) -> str:
    return "" if n == 1 else "s"


def _refs_of(d: _Def) -> Iterator[tuple[_Def, tuple[_Node, ...], int]]:
    """The definitions `d` refers to by name, applied (with its arguments as written) or spread, and where."""
    for n in _nodes(d.decl.body):
        match n:
            case _Name(name, pos):
                refs: Iterator[tuple[str, tuple[_Node, ...], int]] = iter(((name, (), pos),))
            case _App(head, args, pos):
                refs = iter(((head, args, pos),))
            case _RecordNode(spreads=spreads) | _VariantNode(spreads=spreads):
                refs = ((sp.name, (), sp.pos) for sp in spreads)
            case _:
                continue
        for name, args, pos in refs:
            if (to := d.unit.scope.get(name)) is not None:
                yield to, args, pos


_N = TypeVar("_N")


def _components(nodes: Sequence[_N], edges: Callable[[_N], Sequence[_N]]) -> dict[_N, int]:
    """The strongly connected components of a graph: each node's number (Tarjan's algorithm, without recursion)."""
    index: dict[_N, int] = {}
    low: dict[_N, int] = {}
    component: dict[_N, int] = {}
    stack: list[_N] = []
    work: list[tuple[_N, Iterator[_N]]] = []

    def visit(n: _N) -> None:
        index[n] = low[n] = len(index)
        stack.append(n)
        work.append((n, iter(edges(n))))

    count = 0
    for start in nodes:
        if start in index:
            continue
        visit(start)
        while work:
            n, out = work[-1]
            if (m := next(out, None)) is not None:
                if m not in index:
                    visit(m)
                elif m not in component:
                    low[n] = min(low[n], index[m])
                continue
            work.pop()
            if work:
                parent = work[-1][0]
                low[parent] = min(low[parent], low[n])
            if low[n] == index[n]:
                while True:
                    m = stack.pop()
                    component[m] = count
                    if m == n:
                        break
                count += 1
    return component


def _shortest_path(start: _N, goal: _N, edges: Callable[[_N], Sequence[_N]]) -> list[_N]:
    """The nodes of a shortest path from `start` to `goal` (breadth first), both included; `goal` must be reachable."""
    parent: dict[_N, _N | None] = {start: None}
    queue = [start]
    i = 0
    while i < len(queue) and goal not in parent:
        for m in edges(queue[i]):
            if m not in parent:
                parent[m] = queue[i]
                queue.append(m)
        i += 1
    path = [goal]
    while (p := parent[path[-1]]) is not None:
        path.append(p)
    return path[::-1]


_ParamNode: TypeAlias = tuple[_Def, int]
"""A type parameter of a definition, by its index: a node of the parameter graph (§9.10)."""


@dataclass(frozen=True, slots=True)
class _ParamEdge:
    """Parameter `source` occurs in the argument a reference (at `pos`) passes to parameter `target`;
    expanding when the argument isn't `source` itself."""

    source: _ParamNode
    target: _ParamNode
    expanding: bool
    pos: int


def _param_edges(d: _Def) -> Iterator[_ParamEdge]:
    """The edges of the parameter graph from `d`'s parameters: references, arguments and occurrences in order."""
    params = d.params
    for to, args, pos in _refs_of(d):
        for i, arg in enumerate(args[: len(to.params)]):
            for n in _nodes(arg):
                if isinstance(n, _Var):
                    yield _ParamEdge((d, params.index(n.name)), (to, i), not isinstance(arg, _Var), pos)


def _check_expansive_cycles(defs: Sequence[_Def]) -> None:
    """§9.10, the expansive-cycle rule: a graph with one node per type parameter of every definition, and for
    each reference `B t1 … tn` in the body of `A`, an edge from each parameter of `A` that occurs in `ti` to the
    i-th parameter of `B`, expanding when `ti` isn't that parameter itself. An expanding edge on a cycle (both
    ends in one strongly connected component) means instances could grow without bound; without one there are
    finitely many. Checked on the definitions as written, before anything is instantiated; the first such edge
    (definitions, references, arguments and occurrences in order) is reported.
    """
    edges = [e for d in defs for e in _param_edges(d)]
    out: dict[_ParamNode, list[_ParamNode]] = {}
    for e in edges:
        out.setdefault(e.source, []).append(e.target)
    nodes = [(d, i) for d in defs for i in range(len(d.params))]
    component = _components(nodes, lambda n: out.get(n, []))
    growing = next((e for e in edges if e.expanding and component[e.source] == component[e.target]), None)
    if growing is None:
        return
    (d, index), target = growing.source, growing.target
    name, param = quote(d.decl.name), quote(d.params[index])
    if growing.source == target:
        d.unit.fail(
            "growing-recursion",
            f"{name} passes its parameter {param} to itself inside a bigger type: instances could grow without bound",
            growing.pos,
        )
    to = "itself" if target[0] is d else quote(target[0].decl.name)
    same = component[growing.source]
    path = _shortest_path(target, growing.source, lambda n: [m for m in out.get(n, []) if component[m] == same])
    names = [quote(n[0].decl.name) for n in (growing.source, *path[:-1][:9])]
    cycle = " → ".join([*names, *(["…"] if len(path) > 10 else []), quote(path[-1][0].decl.name)])
    d.unit.fail(
        "growing-recursion",
        f"{name} passes its parameter {param} to {to} inside a bigger type, and it comes back ({cycle}): "
        "instances could grow without bound",
        growing.pos,
    )


class _Checker:
    """Loads every file, then evaluates every definition: the rules of spec §13.3 and §14."""

    def __init__(self, resolver: ModuleResolver | None, *, runner: bool = False) -> None:
        self.resolver = resolver
        self.runner = runner
        """A batch runner's reading (rules.md Appendix A): imports read for their syntax only, a type defined
        twice and `closed < >` with a rule left to the rule checks (`rule-invalid`)."""
        self.core_error: ErrorCode | None = None
        """In a batch runner, the code of the first error of core §14, which it doesn't report when loading."""
        self.loaded: list[_Unit] = []
        """Every file, once loaded, the files it imports before it."""
        self.units: dict[str, _Unit] = {}
        self.loading: list[str] = []
        self.all_defs: list[_Def] = []
        self.packages: dict[str, ResolvedModule] = {}
        """The package with each name: one schema reaches one package per name."""
        self.instances: dict[str, Instance] = {}
        self.instance_ids: dict[Instance, int] = {}
        self.generic_instances = 0
        """The instances of generic types made: at most `_MAX_INSTANCES` (spec §14, "Instances")."""
        self.shapes: dict[str, str] = {}
        self.shape_of: dict[int, tuple[Type, str]] = {}
        """The key of each record and variant object, by its id (the object kept, so the id stays its own)."""
        self.def_of: dict[Instance, _Def] = {}
        self.queue: list[tuple[Instance, _Def]] = []
        self.pending_streams: list[tuple[Instance, int, _Unit]] = []
        self.root_cases: dict[int, Case] = {}
        """The root file's own cases, by position: checked for a JSON form once every type is evaluated."""
        self.current: _Unit | None = None
        self.budget = LoadBudget()
        """The load cost of the schema's patterns (rules.md §7.8): one budget for every file it loads, each once."""

    # ── loading ──

    def load(self, text: str, key: str | None, id: str | None, fail: Fail, *, root: bool) -> _Unit:
        if len(self.units) >= MAX_FILES:
            fail("too-many-files", f"more than {MAX_FILES} schema files are imported", 0)
        parser = _SchemaParser(text, fail, runner=self.runner)
        imports, types = parser.parse_file()
        unit = _Unit(root, id, text, fail, parser.warnings, items=parser.items)
        if key is not None:
            self.units[key] = unit
        self.loading.append(key or "")
        try:
            for imp in imports if not self.runner else ():
                self.import_into(unit, imp, key)
            for decl in types:
                if self.runner and decl.name in unit.own:
                    continue  # rule-invalid, at its place among the rule checks
                self.define(unit, decl)
        finally:
            self.loading.pop()
        self.loaded.append(unit)
        return unit

    def import_into(self, unit: _Unit, imp: _ImportDecl, key: str | None) -> None:
        fail = unit.fail

        def check_new(name: str, pos: int) -> None:
            if name in unit.std or name in unit.scope:
                fail("duplicate-import", f"{quote(name)} is imported twice", pos)

        if imp.module.startswith("std/"):
            names = STD_MODULES.get(imp.module)
            if names is None:
                listed = _listed(n for n, _ in imp.names)
                moved = _MOVED_MODULES.get(imp.module)
                fail(
                    "unknown-module",
                    f"{imp.module} is no longer a standard module; it is the package {moved}: import {moved} ({listed})"
                    if moved
                    else f"unknown standard module {quote(imp.module)} (there is {', '.join(STD_MODULES)})",
                    imp.pos,
                )
            if imp.module != STD_TIME:
                self.import_names(unit, imp, self.load_std(imp, fail), check_new)
                return
            if unit.time_import is None:
                unit.time_import = imp.pos
            for name, pos in imp.names:
                if name not in names:
                    fail(
                        "unknown-import",
                        f"{quote(imp.module)} has no type {quote(name)} (it has {', '.join(names)})",
                        pos,
                    )
                check_new(name, pos)
                unit.std[name] = name
            return
        if not _PACKAGE_OR_FILE.match(imp.module):
            fail(
                "unknown-module",
                f"unknown module {quote(imp.module)}: import std/…, a package @org/name or a file ./name",
                imp.pos,
            )
        if imp.module.startswith("@") and not _PACKAGE_IMPORT.fullmatch(imp.module):
            fail(
                "unknown-module",
                f"unknown module {quote(imp.module)}: a package name is @org/name in lowercase (a-z, 0-9, -, ., _),"
                " and no part is node_modules",
                imp.pos,
            )
        self.import_names(unit, imp, self.load_import(imp, key, fail), check_new)

    def import_names(self, unit: _Unit, imp: _ImportDecl, dep: _Unit, check_new: Callable[[str, int], None]) -> None:
        for name, pos in imp.names:
            if (d := dep.own.get(name)) is None:
                has = f" (it has {_listed(dep.own)})" if dep.own else ""
                unit.fail("unknown-import", f"{quote(imp.module)} has no type {quote(name)}{has}", pos)
            check_new(name, pos)
            unit.scope[name] = d

    def load_std(self, imp: _ImportDecl, fail: Fail) -> _Unit:
        """A standard module that is a schema file (std/uuid), built in: its types have the ids `std/uuid#Uuid`.
        An error in it (its patterns bringing the schema's load cost above the budget, rules.md §7.8) is reported
        at the import that loads it."""
        module = imp.module
        key = f"\0{module}"
        if (cached := self.units.get(key)) is not None:
            return cached
        text = std_schema(module)

        def at_import(
            code: ErrorCode,
            reason: str,
            pos: int,
            *,
            hint: str | None = None,
            expected: str | None = None,
            found: str | None = None,
        ) -> Never:
            at = HausSyntaxError.at(text, pos, code, reason)
            fail(code, f"{module} ({at.line}:{at.column}): {reason}", imp.pos, hint=hint)

        unit = self.load(text, key, module, at_import, root=False)
        unit.is_standard = True
        return unit

    def load_import(self, imp: _ImportDecl, from_key: str | None, fail: Fail) -> _Unit:
        if self.resolver is None:
            fail(
                "import-unavailable",
                f"can't import {quote(imp.module)}: no module resolver (only std modules can be imported here)",
                imp.pos,
            )
        # A package's major version is checked below; a file path has no `@` (grammar `path`).
        module = re.sub(r"@[0-9]+\Z", "", imp.module) if imp.module.startswith("@") else imp.module
        try:
            r = self.resolver.resolve(module, from_key)
        except Exception as e:  # the resolver's own errors, reported at the import
            code: ErrorCode = e.code if isinstance(e, ModuleError) else "import-not-found"
            moved = _MOVED_PACKAGES.get(module) if code == "import-not-found" else None
            fail(
                code,
                f"can't import {quote(imp.module)}: {escape(str(e))}",
                imp.pos,
                hint=None
                if moved is None
                else f"{module} is no longer a package: its types are in the standard module {moved} (spec §13.2);"
                f" import {moved} ({_listed(n for n, _ in imp.names)})",
            )
        # Major versions compare as text: `@18446744073709551616` is valid, and no package has it.
        wanted = _WANTED_MAJOR.fullmatch(imp.module)
        if wanted and r.version is not None and r.version.split(".")[0] != wanted[1]:
            fail(
                "import-version",
                f"{quote(imp.module)} wants major version {quote(wanted[1])}, but version {quote(r.version)} was found",
                imp.pos,
            )
        if r.key in self.loading:
            fail("import-cycle", f"import cycle: {quote(imp.module)} imports this file again", imp.pos)
        if (cached := self.units.get(r.key)) is not None:
            return cached
        if r.version is not None and (package := _PACKAGE_ID.fullmatch(r.id)):
            name = package[1]
            if (seen := self.packages.get(name)) is not None and seen.key != r.key:
                fail(
                    "duplicate-package",
                    f"{quote(imp.module)}: two packages are called {quote(name)}: {quote(seen.version or '?')}"
                    f" ({escape(seen.path or seen.key)}) and {quote(r.version)} ({escape(r.path or r.key)});"
                    " install one copy",
                    imp.pos,
                )
            self.packages[name] = r

        # Errors inside an imported file are reported at the import, with their place in that file.
        def nested(
            code: ErrorCode,
            reason: str,
            pos: int,
            *,
            hint: str | None = None,
            expected: str | None = None,
            found: str | None = None,
        ) -> Never:
            at = HausSyntaxError.at(r.text, pos, code, reason)
            fail(code, f"{quote(imp.module)} ({at.line}:{at.column}): {reason}", imp.pos, hint=hint)

        return self.load(r.text, r.key, r.id, nested, root=False)

    def define(self, unit: _Unit, decl: _TypeDecl) -> None:
        fail = unit.fail
        if decl.name in unit.own:
            fail("duplicate-type", f"type {quote(decl.name)} is defined twice", decl.pos)
        if decl.name in unit.scope or decl.name in unit.std:
            fail("duplicate-type", f"type {quote(decl.name)} is already imported", decl.pos)
        if decl.name in BUILTINS or decl.name in _PRELUDE_GENERIC:
            fail("redefine-prelude", f"{decl.name} is a prelude type and can't be redefined", decl.pos)
        seen: set[str] = set()
        for p, pos in decl.params:
            if p == "_":
                fail("invalid-parameter", "_ can't be a parameter name", pos)
            if not _PARAM.fullmatch(p):
                fail("invalid-parameter", f"type parameter {quote(p)} must start with a lowercase letter", pos)
            if p in seen:
                fail("invalid-parameter", f"parameter {quote(p)} appears twice", pos)
            seen.add(p)
        d = _Def(decl, unit)
        unit.own[decl.name] = d
        unit.scope[decl.name] = d
        self.all_defs.append(d)

    # ── checks on the syntax tree ──

    def check_params(self, d: _Def) -> None:
        fail, params = d.unit.fail, d.params
        for n in _nodes(d.decl.body):
            if isinstance(n, _Var) and n.name not in params:
                fail("unknown-parameter", f"unknown type parameter {quote(n.name)}", n.pos)

    # ── evaluation ──

    @property
    def unit(self) -> _Unit:
        assert self.current is not None
        return self.current

    def fail(self, code: ErrorCode, reason: str, pos: int, *, hint: str | None = None) -> Never:
        self.unit.fail(code, reason, pos, hint=hint)

    def definition_of(self, d: _Def) -> Definition:
        if d.definition is None:
            decl = d.decl
            d.definition = Definition(
                name=decl.name,
                id=decl.name if d.unit.id is None else f"{d.unit.id}#{decl.name}",
                module=d.unit.id,
                params=d.params,
                doc=decl.doc,
                source=d.unit.text[decl.doc_start : decl.end].strip(),
                attributes=decl.attributes,
                offset=decl.pos,
            )
        return d.definition

    def name_key(self, d: _Def) -> str:
        """Types of other files are keyed by their id, so equal names in two files stay apart."""
        return d.decl.name if d.unit.root else self.definition_of(d).id

    def instance(self, d: _Def, args: tuple[Type, ...], pos: int) -> Instance:
        key = self.name_key(d) if not args else f"{self.name_key(d)}({','.join(map(self.key_of, args))})"
        if (inst := self.instances.get(key)) is not None:
            return inst
        # Only instances of generic types count (spec §14, "Instances"): a definition without parameters is one
        # instance of itself, and a schema of 20,000 of them loads.
        if args:
            if self.generic_instances >= _MAX_INSTANCES:
                self.fail(
                    "growing-recursion",
                    f"more than {_MAX_INSTANCES} instances of generic types: a generic type grows without bound",
                    pos,
                )
            self.generic_instances += 1
        inst = Instance(self.definition_of(d), args, key)
        self.instance_ids[inst] = len(self.instances)
        self.instances[key] = inst
        self.def_of[inst] = d
        self.queue.append((inst, d))
        return inst

    def evaluate_instance(self, inst: Instance, d: _Def) -> None:
        saved, self.current = self.current, d.unit
        try:
            if inst.state == "done":
                return
            if inst.state == "evaluating":
                self.fail(
                    "spread-cycle",
                    f"type {quote(d.decl.name)} spreads itself (directly or through another type)",
                    d.decl.pos,
                )
            inst.state = "evaluating"
            env = dict(zip(d.params, inst.args, strict=True))
            match d.decl.body:
                case _App("Stream", (item,)):
                    inst.stream = True
                    inst.body = self.evaluate(item, env)
                case _App("Stream", _, pos) | _Name("Stream", pos):
                    self.fail("wrong-arity", "Stream needs 1 argument", pos)
                case body:
                    inst.body = self.evaluate(body, env)
            self._check_expanded_type(inst.body, d.decl.pos)
            inst.state = "done"
        finally:
            self.current = saved

    def _check_expanded_type(self, root: Type, pos: int) -> None:
        stack: list[tuple[Type, int]] = [(root, 0)]
        seen: dict[int, int] = {}
        nodes = 0
        while stack:
            t, depth = stack.pop()
            if depth > 256:
                self.fail("type-too-deep", "type expands deeper than 256 levels", pos)
            if isinstance(t, (RecordType, VariantType)):
                tid = id(t)
                prev = seen.get(tid)
                if prev is not None and prev >= depth:
                    continue
                if prev is None:
                    nodes += 1
                    if nodes > 65_536:
                        self.fail("type-too-deep", "type expands to more than 65536 nodes", pos)
                seen[tid] = depth
            else:
                nodes += 1
                if nodes > 65_536:
                    self.fail("type-too-deep", "type expands to more than 65536 nodes", pos)
            match t:
                case ArrayType(item) | MapType(item) | MaybeType(item) | SecretType(item):
                    stack.append((item, depth + 1))
                case RecordType(fields, _):
                    for fld in fields:
                        stack.append((fld.type, depth + 1))
                case VariantType(cases, _):
                    for c in cases:
                        match c.payload:
                            case NoPayload():
                                pass
                            case RecordPayload(record):
                                for fld in record.fields:
                                    stack.append((fld.type, depth + 1))
                            case PositionalPayload(items):
                                for it in items:
                                    stack.append((it, depth + 1))
                case _:
                    pass

    def body_of(self, inst: Instance) -> Type:
        self.evaluate_instance(inst, self.def_of[inst])
        return inst.body

    def resolve_ref(self, t: Type, pos: int, *, through_secret: bool = False) -> Type:
        """What a reference stands for; with `through_secret`, also what a Secret holds (it guards nothing, §9.9)."""
        seen: set[Instance] = set()
        while True:
            match t:
                case SecretType(item) if through_secret:
                    t = item
                case RefType(inst):
                    if inst in seen:
                        self.fail(
                            "unguarded-recursion",
                            f"type {quote(inst.name)} refers to itself without a record, array or variant in between",
                            pos,
                        )
                    seen.add(inst)
                    t = self.body_of(inst)
                case _:
                    return t

    def lookup_name(self, name: str, pos: int) -> Type:
        unit = self.unit
        if (d := unit.scope.get(name)) is not None:
            if d.params:
                n = len(d.params)
                self.fail("wrong-arity", f"{quote(name)} needs {n} argument{_plural(n)} ({_applied(name, d)})", pos)
            return self.ref_to(self.instance(d, (), pos), pos)
        if name in unit.std:
            return StdType(name)
        if name in BUILTINS:
            return BuiltinType(name)
        if (arity := _PRELUDE_GENERIC.get(name)) is not None:
            self.fail("wrong-arity", f"{name} needs {arity} argument{_plural(arity)}", pos)
        module = next((m for m, names in STD_MODULES.items() if name in names), None)
        if name in ("Money", "Currency"):
            module = "@haus-fmt/money"
        if name in ("LatLng", "BBox"):
            module = "@haus-fmt/geo"
        if name in ("Url", "Email", "Ipv4", "Ipv6", "Ip"):
            module = "@haus-fmt/net"
        if module is None:
            self.fail("unknown-type", f"unknown type {quote(name)}", pos)
        how = f"import it with: import {module} ({name})"
        self.fail("unknown-type", f"unknown type {name}; {how}", pos, hint=f"I{how[1:]}.")

    def ref_to(self, inst: Instance, pos: int) -> RefType:
        if inst.state == "done" and inst.stream:
            self.fail(
                "misplaced-stream",
                f"{quote(inst.name)} is a Stream; a stream can only be the whole file, not part of a type",
                pos,
            )
        self.pending_streams.append((inst, pos, self.unit))
        return RefType(inst)

    def evaluate(self, n: _Node, env: Mapping[str, Type]) -> Type:
        match n:
            case _Name("Stream", pos):
                self.fail("wrong-arity", "Stream needs 1 argument", pos)
            case _Name(name, pos):
                return self.lookup_name(name, pos)
            case _Var(name, pos):
                if name not in env:  # a batch runner goes on past core §14 (rules.md App. A)
                    self.fail("unknown-parameter", f"unknown type parameter {quote(name)}", pos)
                return env[name]
            case _App():
                return self.apply(n, env)
            case _RecordNode():
                return self.evaluate_record(n, env)
            case _VariantNode():
                return self.evaluate_variant(n, env)

    def apply(self, n: _App, env: Mapping[str, Type]) -> Type:
        if (arity := _PRELUDE_GENERIC.get(n.head)) is not None:
            if len(n.args) != arity:
                self.fail("wrong-arity", f"{n.head} needs {arity} argument{_plural(arity)}", n.pos)
            args = [self.evaluate(x, env) for x in n.args]
            match n.head:
                case "Array":
                    return ArrayType(args[0])
                case "Map":
                    return MapType(args[0])
                case "Maybe":
                    return MaybeType(args[0])
                case "Secret":
                    return SecretType(args[0])
                case "Result":
                    return VariantType(
                        (
                            Case("Err", PositionalPayload((args[0],), parameter=True)),
                            Case("Ok", PositionalPayload((args[1],), parameter=True)),
                        ),
                        open=False,
                    )
                case _:
                    self.fail(
                        "misplaced-stream",
                        "Stream can only be the whole type of a definition: type Events = Stream Event",
                        n.pos,
                    )
        d = self.unit.scope.get(n.head)
        if d is None:
            if n.head in self.unit.std or n.head in BUILTINS:
                self.fail("wrong-arity", f"{quote(n.head)} takes no arguments", n.pos)
            return self.lookup_name(n.head, n.pos)
        if len(n.args) != len(d.params):
            self.fail(
                "wrong-arity",
                f"{quote(n.head)} needs {len(d.params)} argument{_plural(len(d.params))} ({_applied(n.head, d)}),"
                f" got {len(n.args)}",
                n.pos,
            )
        return self.ref_to(self.instance(d, tuple(self.evaluate(a, env) for a in n.args), n.pos), n.pos)

    def spread_of(self, sp: _Spread, want: Literal["record", "variant"]) -> RecordType | VariantType:
        """The record or variant `...Name` copies from, evaluated now if necessary."""
        d = self.unit.scope.get(sp.name)
        if d is None:
            # An imported standard type or a prelude type is known, just not spreadable;
            # any other name is unknown (with an import hint when it's a standard type not imported).
            if sp.name not in self.unit.std and sp.name not in BUILTINS and sp.name not in _PRELUDE_GENERIC:
                self.lookup_name(sp.name, sp.pos)
            self.fail("invalid-spread", f"{quote(sp.name)} is not a {want}, so it can't be spread here", sp.pos)
        if d.unit.is_standard:
            self.fail(
                "invalid-spread", f"{quote(sp.name)} is a type of a standard module, which can't be spread", sp.pos
            )
        if d.params:
            self.fail(
                "invalid-spread",
                f"{quote(sp.name)} has parameters ({_applied(sp.name, d)});"
                " only a type without parameters can be spread",
                sp.pos,
            )
        inst = self.instance(d, (), sp.pos)
        seen: set[Instance] = set()
        t: Type = RefType(inst)
        while isinstance(t, RefType):
            cur = t.instance
            if cur in seen:
                self.fail(
                    "unguarded-recursion",
                    f"type {quote(cur.name)} refers to itself without a record, array or variant in between",
                    sp.pos,
                )
            if self.def_of[cur].unit.is_standard:
                self.fail(
                    "invalid-spread", f"{quote(sp.name)} is a type of a standard module, which can't be spread", sp.pos
                )
            seen.add(cur)
            t = self.body_of(cur)
            if cur.stream:
                self.fail("invalid-spread", f"{quote(sp.name)} is a Stream and can't be spread", sp.pos)
        match t:
            case RecordType() if want == "record":
                return t
            case VariantType() if want == "variant":
                return t
            case _:
                self.fail("invalid-spread", f"{quote(sp.name)} is not a {want}, so it can't be spread here", sp.pos)

    def evaluate_record(self, n: _RecordNode, env: Mapping[str, Type]) -> RecordType:
        own = [(Field(f.key, f.optional, self.evaluate(f.type, env), f.attributes), "", f.pos) for f in n.fields]

        def spread(sp: _Spread) -> list[tuple[Field, str, int]]:
            record = self.spread_of(sp, "record")
            assert isinstance(record, RecordType)
            return [(f, f"from ...{quote(sp.name)}", sp.pos) for f in record.fields]

        entries = _in_order(own, n.spreads, spread)
        self.once("field", [(f.key, origin, pos) for f, origin, pos in entries])
        # Open or closed is decided here alone, never by what is spread in.
        return RecordType(tuple(f for f, _, _ in entries), closed=n.closed)

    def evaluate_variant(self, n: _VariantNode, env: Mapping[str, Type]) -> VariantType:
        def payload(c: _CaseNode) -> Payload:
            match c.args:
                case ():
                    return NoPayload()
                case (_RecordNode() as record,):
                    return RecordPayload(self.evaluate_record(record, env))
                case (_Var() as var,):
                    # Never a record case, even where the argument given is a record (spec §15).
                    return PositionalPayload((self.evaluate(var, env),), parameter=True)
                case args:
                    return PositionalPayload(tuple(self.evaluate(a, env) for a in args))

        own = [(Case(c.tag, payload(c), c.attributes), "", c.pos) for c in n.cases]
        if self.unit.root:
            self.root_cases.update((pos, case) for case, _, pos in own)

        def spread(sp: _Spread) -> list[tuple[Case, str, int]]:
            variant = self.spread_of(sp, "variant")
            assert isinstance(variant, VariantType)
            return [(c, f"from ...{quote(sp.name)}", sp.pos) for c in variant.cases]

        entries = _in_order(own, n.spreads, spread)
        self.once("tag", [(c.tag, origin, pos) for c, origin, pos in entries])
        return VariantType(tuple(c for c, _, _ in entries), open=not n.closed)

    def once(self, what: str, entries: Sequence[tuple[str, str, int]]) -> None:
        """Reports a field or tag that appears twice, saying where each one came from."""
        seen: dict[str, str] = {}
        for name, origin, pos in entries:
            if (before := seen.get(name)) is not None:
                where = " and ".join(x for x in (before, origin) if x)
                code: ErrorCode = "duplicate-field" if what == "field" else "duplicate-tag"
                self.fail(code, f"{what} {quote(name)} appears twice" + (f" ({where})" if where else ""), pos)
            seen[name] = origin

    # ── keys of instances ──
    # Keys never hold the whole of their arguments, which can grow exponentially with legitimate
    # nesting (`P a a` inside `P a a` …): an instance is keyed by its number, a record or variant by
    # the number of its shape, so a key is as long as one type expression. Each object is keyed once.

    def key_of(self, t: Type) -> str:
        """A key for a type, to share instances of generic types."""
        match t:
            case BuiltinType(name) | StdType(name):
                return name
            case ParamType(name):
                return f"'{name}"
            case ArrayType(item):
                s = f"Array({self.key_of(item)})"
                return self.shapes.setdefault(s, f"~{len(self.shapes)}")
            case MapType(value):
                s = f"Map({self.key_of(value)})"
                return self.shapes.setdefault(s, f"~{len(self.shapes)}")
            case MaybeType(item):
                s = f"Maybe({self.key_of(item)})"
                return self.shapes.setdefault(s, f"~{len(self.shapes)}")
            case SecretType(item):
                s = f"Secret({self.key_of(item)})"
                return self.shapes.setdefault(s, f"~{len(self.shapes)}")
            case RefType(inst):
                return f"#{self.instance_ids[inst]}"
            case RecordType() | VariantType():
                if (known := self.shape_of.get(id(t))) is not None:
                    return known[1]
                shape = self.shape(t)
                key = self.shapes.setdefault(shape, f"~{len(self.shapes)}")
                self.shape_of[id(t)] = (t, key)
                return key

    def shape(self, t: RecordType | VariantType) -> str:
        match t:
            case RecordType(fields, closed):
                inner = ",".join(
                    f"{json.dumps(f.key)}{'?' if f.optional else ''}:{self.key_of(f.type)}" for f in fields
                )
                return "{" + ("|" if closed else "") + inner + "}"
            case VariantType(cases, open_):
                return (
                    "<" + "|".join(c.tag + self.payload_key(c.payload) for c in cases) + ("|_" if open_ else "") + ">"
                )

    def payload_key(self, p: Payload) -> str:
        match p:
            case NoPayload():
                return ""
            case RecordPayload(record):
                return "{" + self.key_of(record) + "}"
            case PositionalPayload(items, parameter):
                # A parameter's case writes other JSON than a record case by name: keep them apart.
                return ("(^" if parameter else "(") + ",".join(map(self.key_of, items)) + ")"

    # ── the whole check ──

    def check(self, text: str, key: str | None, id: str | None) -> SchemaFile:
        root = self.load(text, key, id, _fail_in(text), root=True)
        self.core(self.check_all_params)
        self.core(lambda: _check_expansive_cycles(self.all_defs))
        # Evaluate every definition of every file (templates for generic ones), so all errors surface.
        templates: dict[_Def, Instance] = {}
        for d in self.all_defs:
            if self.undefined_name(d.decl, d.unit) is not None:
                self.core_error = self.core_error or "unknown-type"
                continue  # a batch runner's type naming one the file lacks: its rule's error, or unknown-type
            self.core(partial(self.evaluate_template, d, templates))
        self.core(self.check_streams)
        # §9.9: every cycle passes through a record, array or variant.
        self.core(self.check_guarded)
        self.current = None
        rules: dict[str, CompiledRule] = {}
        time_counted = False
        for unit in self.loaded:  # the files each file imports before it
            if unit.time_import is not None and not time_counted:
                time_counted = True
                if self.budget.add(std_time_cost()):
                    unit.fail(
                        "rule-too-large",
                        f"std/time brings the schema's patterns above a load cost of {MAX_LOAD_COST} (rules.md §7.8)",
                        unit.time_import,
                    )
            for name, rule in self.unit_rules(unit, templates).items():
                rules[self.definition_of(unit.own[name]).id] = rule

        definitions = tuple(self.definition_of(d) for d in root.own.values())
        imported = {name: self.definition_of(d) for name, d in root.scope.items() if d.unit is not root}
        instances = {name: templates[d] for name, d in root.scope.items() if d in templates}
        raw = [*root.warnings, *_deprecated_uses(root), *_without_json_form(self.root_cases)]
        raw.sort(key=lambda w: w.pos)
        lines = _Lines(text)
        warnings = tuple(SchemaWarning(w.kind, w.message, w.pos, w.end, *lines.place(w.pos)) for w in raw)
        return SchemaFile(definitions, dict(root.std), imported, id, warnings, instances, rules)

    def core(self, step: Callable[[], object]) -> None:
        """A check of core §14. A batch runner reports none of their errors when loading (rules.md Appendix A): it
        keeps the first one's code for its `=` lines."""
        if not self.runner:
            step()
            return
        try:
            step()
        except HausSchemaFileError as e:
            self.core_error = self.core_error or e.code
            self.queue.clear()

    def check_all_params(self) -> None:
        for d in self.all_defs:
            self.check_params(d)

    def evaluate_template(self, d: _Def, templates: dict[_Def, Instance]) -> None:
        self.current = d.unit
        templates[d] = self.instance(d, tuple(ParamType(p) for p in d.params), d.decl.pos)
        while self.queue:
            inst, owner = self.queue.pop(0)
            self.evaluate_instance(inst, owner)

    def check_streams(self) -> None:
        for inst, pos, unit in self.pending_streams:
            if inst.stream:
                unit.fail(
                    "misplaced-stream",
                    f"{quote(inst.name)} is a Stream; a stream can only be the whole file, not part of a type",
                    pos,
                )

    def check_guarded(self) -> None:
        for inst in list(self.instances.values()):
            self.current = self.def_of[inst].unit
            self.resolve_ref(RefType(inst), inst.definition.offset, through_secret=True)

    # ── rules (rules.md) ──

    def undefined_name(self, decl: _TypeDecl, unit: _Unit, *, reach: bool = False) -> str | None:
        """In a batch runner, the first type name `decl`'s shape names that its file lacks, or a parameter it doesn't
        have (`closed < T tring >`) (rules.md App. A)."""
        if not self.runner:
            return None
        decls, seen = [decl], set[str]()
        while decls:  # with `reach`, through the types it names too
            current = decls.pop()
            params = {p for p, _ in current.params}
            if var := next(
                (x.name for x in _nodes(current.body) if isinstance(x, _Var) and x.name not in params), None
            ):
                return var
            for name, _ in _names_in(current.body):
                if (d := unit.scope.get(name)) is not None:
                    if reach and name not in seen:
                        seen.add(name)
                        decls.append(d.decl)
                elif name not in BUILTINS and name not in _PRELUDE_GENERIC:
                    return name
        return None

    def unit_rules(self, unit: _Unit, templates: Mapping[_Def, Instance]) -> dict[str, CompiledRule]:
        """Checks the rules of one file in the order of rules.md §8.1, and compiles them, by type name."""

        def info(decl: _TypeDecl) -> TypeInfo:
            d = unit.own[decl.name]
            duplicate = d.decl is not decl
            inst = templates.get(d)
            body = inst.body if inst is not None and not duplicate else None
            cases = {c.tag: self.case_shape(c.payload) for c in body.cases} if isinstance(body, VariantType) else {}
            own = frozenset(c.tag for c in decl.body.cases) if isinstance(decl.body, _VariantNode) else frozenset[str]()
            return TypeInfo(
                decl.name,
                self.definition_of(d).id,
                decl.pos,
                decl.rule,
                bool(decl.params),
                decl.direct_variant,
                own,
                cases,
                lambda value: self.example_problem(inst, value) if inst is not None else "no shape",
                duplicate,
                self.undefined_name(decl, unit, reach=decl.rule is not None),
            )

        definitions = [info(item) if isinstance(item, _TypeDecl) else item for item in unit.items]
        return load_rules(definitions, lambda code, reason, pos: unit.fail(code, reason, pos), self.budget)

    def case_shape(self, p: Payload) -> CaseShape:
        match p:
            case NoPayload():
                return CaseShape(None)
            case RecordPayload():
                return CaseShape((Arg(None),))
            case PositionalPayload(items) as positional:
                if positional.record is not None:
                    return CaseShape((Arg(None),))
                return CaseShape(tuple(self.arg(t) for t in items))

    def arg(self, t: Type) -> Arg:
        match t:
            case BuiltinType(name):
                return Arg(name)
            case RefType(inst):
                return Arg(None, lambda: self.single_case(inst))
            case _:
                return Arg(None)

    def single_case(self, inst: Instance) -> tuple[str, CaseShape] | None:
        """The one case of a type name defined directly as a closed variant with exactly one case (rules.md §4.2)."""
        d = self.def_of[inst]
        if not d.decl.direct_variant or not isinstance(d.decl.body, _VariantNode) or not d.decl.body.closed:
            return None
        template = self.instance(d, tuple(ParamType(p) for p in d.params), d.decl.pos)
        body = template.body
        if not isinstance(body, VariantType) or len(body.cases) != 1:
            return None
        return body.cases[0].tag, self.case_shape(body.cases[0].payload)

    def example_problem(self, inst: Instance, value: Value) -> str | None:
        """Why `value` is no value of the type's shape, rules not applied (rules.md §4.4), or None."""
        from ._decode import Builder, decode
        from ._errors import HausDecodeError
        from ._parser import DEFAULT_LIMITS

        try:
            decode(Builder({}, None).ref(inst), value, DEFAULT_LIMITS, None)
        except HausDecodeError as e:
            return e.reason
        return None


def _in_order(own: Sequence[_T], spreads: Sequence[_Spread], spread: Callable[[_Spread], list[_T]]) -> list[_T]:
    """Own entries and spread ones, in the order they are written."""
    out: list[_T] = []
    for i, x in enumerate(own):
        out += (y for sp in spreads if sp.at == i for y in spread(sp))
        out.append(x)
    out += (y for sp in spreads if sp.at == len(own) for y in spread(sp))
    return out


def _deprecated_uses(unit: _Unit) -> list[_RawWarning]:
    """Spec §14: each place in the file's own definitions that names a deprecated type.

    Not inside deprecated definitions (they go together), and once per place.
    """
    out: list[_RawWarning] = []
    for d in unit.own.values():
        if deprecation(d.decl.attributes) is not None:
            continue
        for name, pos in _names_in(d.decl.body):
            used = unit.scope.get(name)
            if used is not None and (message := deprecation_note(name, used.decl.attributes)) is not None:
                out.append(_RawWarning("deprecated", message, pos, pos + len(name)))
    return out


def _without_json_form(cases: Mapping[int, Case]) -> list[_RawWarning]:
    """Spec §16: each record case with a field `_tag` or `_args`, which has no schema-based JSON form.

    The schema is valid; a converter fails only on a value of the case. The record is written in
    the case, by name, through aliases or applied (`Circle Disc`), never as a type parameter.
    """
    out: list[_RawWarning] = []
    for pos, case in cases.items():
        match case.payload:
            case RecordPayload(record):
                fields = record.fields
            case PositionalPayload() as p:
                fields = p.record.fields if p.record is not None else ()
            case NoPayload():
                fields = ()
        if (key := next((f.key for f in fields if f.key in ("_tag", "_args")), None)) is not None:
            message = f"{quote(case.tag)} has a field named {key}, so it has no schema-based JSON form"
            out.append(_RawWarning("no-json-form", message, pos, pos + len(case.tag)))
    return out


def parse_schema_file(
    text: str, *, resolver: ModuleResolver | None = None, key: str | None = None, id: str | None = None
) -> SchemaFile:
    """Parse and check a schema file and the files it imports (spec §13.3, §14).

    `resolver` finds imported packages and files (without one, only std modules can be
    imported); `key` is the root file's key for it (e.g. its path), and `id` its identity.
    Raises `HausSchemaFileError`.
    """
    return _Checker(resolver).check(text, key, id)


@cache
def std_time_cost() -> int:
    """The load cost of std/time's patterns (rules.md §7.8; 75,543), from its rules, loaded once: a schema that
    imports std/time counts it once."""
    checker = _Checker(None)
    checker.check(std_schema(STD_TIME), None, STD_TIME)
    return checker.budget.spent


@dataclass(frozen=True, slots=True)
class Declarations:
    """What a schema file imports and defines, read without checking it (for reading its relative files, and for
    a package's `rules` field, packages.md §4)."""

    imports: tuple[str, ...]
    """The modules imported, as written."""
    types: Mapping[str, tuple[int, bool]]
    """Each type defined: its number of parameters, and whether it is a `Stream`."""


class _Unparsed(Exception):
    pass


def declarations(text: str) -> Declarations | None:
    """The imports and type definitions of a schema file, or None for one that doesn't parse (checking it
    reports why)."""

    def fail(
        code: ErrorCode,
        reason: str,
        pos: int,
        *,
        hint: str | None = None,
        expected: str | None = None,
        found: str | None = None,
    ) -> Never:
        raise _Unparsed

    try:
        imports, types = _SchemaParser(text, fail).parse_file()
    except (_Unparsed, RecursionError):
        return None
    stream = {d.name for d in types if isinstance(d.body, _App) and d.body.head == "Stream"}
    return Declarations(tuple(i.module for i in imports), {d.name: (len(d.params), d.name in stream) for d in types})


def read_rules_file(text: str) -> tuple[SchemaFile, ErrorCode | None]:
    """Read a rules file as a batch runner does (rules.md Appendix A): a schema file whose imports are read for
    their syntax only, where a type defined twice and `closed < >` with a rule are the rule checks' errors
    (`rule-invalid`), and whose errors of core §14 aren't reported: the file, and the first such error's code (its
    types don't compile). Raises `HausSchemaFileError`."""
    checker = _Checker(None, runner=True)
    file = checker.check(text, None, None)
    return file, checker.core_error


def parse_rules_file(text: str) -> SchemaFile:
    """`read_rules_file`'s file."""
    return read_rules_file(text)[0]
