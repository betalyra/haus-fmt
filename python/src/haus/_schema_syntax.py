# mypy: disable-error-code="no-any-return"
# (A trampolined step gets its sub-steps' results as Any: `_trampoline`.)
"""The syntax of schema files (spec §14 and grammar.ebnf): their tokens, their tree and the parser.

The parser hands the rule language's text to `_rulelang` and the haus values in it (an attribute's arguments, an
example) to the data parser. Types nest through `_trampoline`, so reading them takes no stack of the caller's.
"""

from __future__ import annotations

import json
import re
from bisect import bisect_right
from collections.abc import Callable, Sequence
from dataclasses import dataclass
from functools import partial
from typing import Literal, Never, Protocol, TypeAlias

from ._error_codes import ErrorCode
from ._errors import UNPAIRED_SURROGATE, HausSyntaxError, unpaired_surrogate
from ._parser import Parser
from ._rulelang import RESERVED, RULE_DEFINITIONS, Rule, RuleDef, RuleParser, Step, run, text_problem
from ._scan import quote_for_message
from ._types import ATTRIBUTES, Attribute, WarningKind
from ._value import String, Value


class HausSchemaFileError(HausSyntaxError):
    """A schema file that can't be used (spec §14): a syntax error, or a rule it breaks.

    `line` is 1-based, and 0 for an error at no place in a file (a batch runner's file whose types don't
    compile, rules/formats.md, Appendix A): its message then has no position, and `to_json()` leaves out `line` and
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


def escape(text: str) -> str:
    """The module of an import, a file's path or another text of up to 256 characters, for a message (spec §9.2)."""
    return quote_for_message(text, 256)


quote = quote_for_message
"""Text from a file (a token, a name, a version) as a message quotes it: escaped, at most 40 characters."""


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
_PATH_NAME = r"[A-Za-z0-9_-][A-Za-z0-9_.-]*+(?<!\.)"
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
        # (The module after `import` is read by the parser: SchemaParser.parse_module.)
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
class NameNode:
    name: str
    pos: int


@dataclass(frozen=True, slots=True)
class VarNode:
    name: str
    pos: int


@dataclass(frozen=True, slots=True)
class AppNode:
    head: str
    args: tuple[Node, ...]
    pos: int


@dataclass(frozen=True, slots=True)
class Spread:
    """`...Name`. `at` is how many own fields or cases come before it, to keep the written order."""

    name: str
    at: int
    pos: int


@dataclass(frozen=True, slots=True)
class AttributeNode:
    attribute: Attribute
    pos: int
    end: int


@dataclass(frozen=True, slots=True)
class RawWarning:
    """A warning whose message is written once it is known to be shown."""

    kind: WarningKind
    message: Callable[[], str]
    pos: int
    end: int


@dataclass(frozen=True, slots=True)
class FieldNode:
    key: str
    optional: bool
    type: Node
    pos: int
    attributes: tuple[Attribute, ...]


@dataclass(frozen=True, slots=True)
class RecordNode:
    fields: tuple[FieldNode, ...]
    spreads: tuple[Spread, ...]
    closed: bool
    pos: int


@dataclass(frozen=True, slots=True)
class CaseNode:
    tag: str
    args: tuple[Node, ...]
    pos: int
    attributes: tuple[Attribute, ...]


@dataclass(frozen=True, slots=True)
class VariantNode:
    cases: tuple[CaseNode, ...]
    spreads: tuple[Spread, ...]
    closed: bool
    pos: int


Node: TypeAlias = NameNode | VarNode | AppNode | RecordNode | VariantNode


@dataclass(frozen=True, slots=True)
class TypeDecl:
    name: str
    params: tuple[tuple[str, int], ...]
    body: Node
    nodes: tuple[Node, ...]
    """Every type node of the body, each after those inside it, the body last."""
    pos: int
    name_pos: int
    end: int
    doc_start: int
    doc: str
    attributes: tuple[Attribute, ...]
    rule: Rule | None = None
    """Its rule (rules.md), if it has one."""
    direct_variant: bool = False
    """The body is a variant written directly, not in parentheses (rules.md §2.2)."""
    closed_empty: int | None = None
    """Where `closed < >` is in it, when the parser was asked to let it pass (a batch runner, rules.md App. A)."""


@dataclass(frozen=True, slots=True)
class ImportDecl:
    module: str
    names: tuple[tuple[str, int], ...]
    pos: int


_MAX_NESTING = 128
"""How deep type expressions nest (spec §14)."""
_KEYWORDS = frozenset({"type", "import", "closed", "open"})
"""What can't be a type parameter; `open` is kept for a later version."""


def _unknown_attribute(name: str) -> str:
    known = ", ".join(f"@{n}" for n in ATTRIBUTES)
    return f"unknown attribute @{quote(name)}: this version of haus gives it no meaning (it knows {known})"


class SchemaParser:
    """Recursive descent over the tokens, following spec/grammar.ebnf."""

    def __init__(self, text: str, fail: Fail, *, runner: bool = False) -> None:
        if (at := unpaired_surrogate(text)) is not None:
            fail("invalid-utf8", UNPAIRED_SURROGATE, at)  # a str can hold one; UTF-8 can't (spec §4)
        self.text = text
        self.fail = fail
        self.runner = runner
        """A batch runner's reading (rules/formats.md, Appendix A): `closed < >` is left to the rule checks."""
        self.closed_empty: int | None = None
        self.items: list[TypeDecl | RuleDef] = []
        """The type definitions and the rule language's definitions, in source order."""
        self.lexer = _Lexer(text, fail)
        self.tok = self.lexer.next()
        self.depth = 0
        self.last_end = 0
        self.attributes: list[AttributeNode] = []
        """Every attribute, in source order."""
        self.warnings: list[RawWarning] = []
        self.strings: dict[str, str] = {}
        """The strings of the file's rules, one object for equal ones."""
        self.nodes: list[Node] = []
        """The type nodes read of the current definition, each once it is whole."""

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

    def parse_file(self) -> tuple[list[ImportDecl], list[TypeDecl]]:
        imports: list[ImportDecl] = []
        types: list[TypeDecl] = []
        while self.kind() != "eof":
            attributes = self.parse_attributes()
            kw = self.keyword()
            if kw == "type":
                types.append(self.parse_type(attributes))
                self.items.append(types[-1])
            elif attributes:
                self.unexpected("a type definition after the attribute (attributes go before a type, a field or a tag)")
            elif kw == "import":
                if self.items:
                    self.fail(
                        "schema-syntax", "an import after a definition: imports come first in a file", self.tok.pos
                    )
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
        return RuleParser(self.text, self.tok.pos, self.lexer.data, self.fail, self.strings)

    def resume(self, end: int) -> None:
        """Goes on after the rule language's text, which ends at `end`."""
        self.lexer.pos = end
        self.last_end = end
        self.tok = self.lexer.next()

    # ── attributes ──

    def parse_attributes(self) -> list[AttributeNode]:
        out: list[AttributeNode] = []
        while self.kind() == "attribute":
            a = self.parse_attribute()
            self.check_attribute(a, out)
            out.append(a)
            self.attributes.append(a)
        return out

    def parse_attribute(self) -> AttributeNode:
        t = self.advance()
        name_end = t.pos + 1 + len(t.value)
        args: tuple[Value, ...] = ()
        if self.is_("("):
            if self.tok.pos != name_end:
                self.fail("attribute-space", f"no space is allowed between @{quote(t.value)} and '('", name_end)
            args = self.parse_attribute_args(self.tok.pos)
        return AttributeNode(Attribute(t.value, args), t.pos, self.last_end)

    def check_attribute(self, a: AttributeNode, before: Sequence[AttributeNode]) -> None:
        """Spec §14: a defined attribute takes its arguments, once; others are accepted with a warning."""
        name = a.attribute.name
        if name not in ATTRIBUTES:
            message = partial(_unknown_attribute, name)
            self.warnings.append(RawWarning("unknown-attribute", message, a.pos, a.end))
            return
        if any(b.attribute.name == name for b in before):
            self.fail("attribute-twice", f"@{name} appears twice here", a.pos)
        match a.attribute.args:
            case ():
                pass
            case (String(why),):
                if (problem := text_problem(why)) is not None:
                    self.fail("attribute-arguments", f"the text of @deprecated {problem}", a.pos)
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
                value, lexer.pos = lexer.data.value_at(lexer.pos)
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
                f"{escape(module)} is not a file path: it goes up with .. only at its start, then names files and"
                " directories; a name starts with a letter, a digit, _ or - and doesn't end in a dot, and the path"
                " doesn't end in /",
                start,
            )
        lexer.pos = m.end()
        self.last_end = lexer.pos
        self.tok = lexer.next()
        return module

    def parse_import(self) -> ImportDecl:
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
        return ImportDecl(module, tuple(names), pos)

    def parse_type(self, attributes: Sequence[AttributeNode]) -> TypeDecl:
        pos = self.advance().pos
        if self.kind() != "upper":
            self.unexpected("a type name (starting with a capital letter)")
        name_token = self.advance()
        params: list[tuple[str, int]] = []
        while self.kind() == "lower" and not self.keyword() and self.tok.value not in RESERVED:
            t = self.advance()
            params.append((t.value, t.pos))
        self.expect("=")
        direct = self.is_("<") or (self.kind() == "lower" and self.tok.value == "closed")
        self.closed_empty = None
        self.nodes = []
        body = run(self.parse_app())
        end = self.last_end
        closed_empty = self.closed_empty
        rule = None
        if self.kind() == "lower" and self.tok.value == "by":
            parser = self.rule_parser()
            rule = parser.rule()
            self.resume(parser.prev_end)
        doc_start, doc = _doc_comment(self.text, attributes[0].pos if attributes else pos)
        attrs = tuple(a.attribute for a in attributes)
        direct = direct and isinstance(body, VariantNode)
        return TypeDecl(
            name_token.value, tuple(params), body, tuple(self.nodes), pos, name_token.pos, end, doc_start, doc, attrs,
            rule, direct, closed_empty,
        )  # fmt: skip

    # ── types ──

    def node(self, n: Node) -> Node:
        """`n`, read whole: the nodes inside it are in `nodes` before it."""
        self.nodes.append(n)
        return n

    def parse_app(self) -> Step[Node]:
        """`Name atom*`, or a single atom."""
        if self.kind() != "upper":
            return (yield from self.parse_atom())
        head = self.advance()
        args = yield from self.parse_atoms()
        return self.node(AppNode(head.value, args, head.pos) if args else NameNode(head.value, head.pos))

    def parse_atoms(self) -> Step[tuple[Node, ...]]:
        args: list[Node] = []
        while self.starts_atom():
            args.append((yield from self.parse_atom()))
        return tuple(args)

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

    def parse_atom(self) -> Step[Node]:
        """A name, a parameter, or a bracketed type: one nesting level deeper, a step of its own."""
        t = self.tok
        if t.kind == "upper":
            self.advance()
            return self.node(NameNode(t.value, t.pos))
        closed = t.kind == "lower" and t.value == "closed"
        if t.kind == "lower" and not closed and not self.keyword() and t.value not in RESERVED:
            if t.value == "_":
                self.fail(
                    "underscore-type",
                    "types are open by default, so there is no _: write < > for any tag, or a type parameter",
                    t.pos,
                )
            self.advance()
            return self.node(VarNode(t.value, t.pos))
        if closed:
            self.advance()
            if not (self.is_("{") or self.is_("<")):
                self.unexpected("a record { … } or a variant < … > after 'closed'")
        elif not (self.is_("(") or self.is_("{") or self.is_("<")):
            self.unexpected("a type")
        self.depth += 1
        if self.depth > _MAX_NESTING:
            self.fail("type-too-deep", f"types nested deeper than {_MAX_NESTING} levels", t.pos)
        inner: Node
        if self.is_("("):
            self.advance()
            inner = yield self.parse_app()
            self.expect(")")
        elif self.is_("{"):
            inner = self.node((yield self.parse_record(closed=closed)))
        else:
            inner = self.node((yield self.parse_variant(closed=closed)))
        self.depth -= 1
        return inner

    def parse_spread(self, at: int) -> Spread:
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
        if t.kind == "lower":
            self.fail(
                "row-parameter",
                f"row parameters (...{quote(t.value)}) aren't supported; spread a named type instead: ...UserEvent",
                t.pos,
            )
        if t.kind != "upper":
            self.unexpected("a type name after '...': ...UserEvent")
        self.advance()
        return Spread(t.value, at, t.pos)

    def parse_record(self, *, closed: bool) -> Step[RecordNode]:
        pos = self.advance().pos
        if self.is_("|"):
            self.fail("schema-syntax", "{| … |} is gone: write closed { … } for a closed record", self.tok.pos)
        fields: list[FieldNode] = []
        spreads: list[Spread] = []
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
                type_ = yield from self.parse_app()
                attrs = tuple(a.attribute for a in attributes)
                fields.append(FieldNode(k.value, optional, type_, k.pos, attrs))
            if self.is_(","):
                self.advance()
            elif not self.is_("}"):
                self.unexpected("',' or '}'")
        self.expect("}")
        return RecordNode(tuple(fields), tuple(spreads), closed, pos)

    def parse_variant(self, *, closed: bool) -> Step[VariantNode]:
        pos = self.advance().pos
        cases: list[CaseNode] = []
        spreads: list[Spread] = []
        if self.is_("|"):
            self.advance()
            if self.is_(">"):
                self.unexpected("a tag or ...Name after '|'")
        while not self.is_(">"):
            attributes = self.parse_attributes()
            if self.kind() == "upper":
                tag = self.advance()
                args = yield from self.parse_atoms()
                attrs = tuple(a.attribute for a in attributes)
                cases.append(CaseNode(tag.value, args, tag.pos, attrs))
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
        return VariantNode(tuple(cases), tuple(spreads), closed, pos)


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


class Lines:
    """Where a text's lines start: the line and column of many positions in it, without counting from its start for
    each."""

    __slots__ = ("starts",)

    def __init__(self, text: str) -> None:
        self.starts = [0, *(m.end() for m in re.finditer("\n", text))]

    def place(self, pos: int) -> tuple[int, int]:
        """The line and column of a position, 1-based."""
        line = bisect_right(self.starts, pos)
        return line, pos - self.starts[line - 1] + 1


def fail_in(text: str) -> Fail:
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
    parser = SchemaParser(text, fail_in(text))
    parser.parse_file()
    out: list[str] = []
    at = 0
    for a in parser.attributes:
        out += [text[at : a.pos], re.sub(r"[^\n]", " ", text[a.pos : a.end])]
        at = a.end
    return "".join(out) + text[at:]
