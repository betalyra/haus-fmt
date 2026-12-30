# mypy: disable-error-code="no-any-return"
# (A trampolined step gets its sub-steps' results as Any: `_trampoline`.)
"""The syntax of the rule language (rules.md §3): its tree, its tokens, and a parser.

The parser reads the rule language's parts of a schema file — `chars`, `pattern` and `fn`
definitions, and the rule after a type's shape — starting at a position the schema parser gives
it, and says where it stopped. It recurses through `_trampoline`, so text of any depth reads
without the call stack (§7.7), and reads operator chains in loops (`a + b + … + z` is one node).
"""

from __future__ import annotations

import re
from dataclasses import dataclass
from decimal import Decimal
from typing import Literal, Never, Protocol, TypeAlias

from .._error_codes import ErrorCode
from .._errors import HausSyntaxError
from .._parser import Parser
from .._scan import quote_for_message as quote
from .._value import String, Value
from ._trampoline import Step, run

# ── words and names (§3.1) ─────────────────────────────────────

WORDS = frozenset(
    (
        "type",
        "fn",
        "pattern",
        "chars",
        "where",
        "is",
        "otherwise",
        "in",
        "by",
        "ok",
        "bad",
        "tag",
        "if",
        "then",
        "else",
        "and",
        "or",
        "not",
        "div",
        "mod",
        "has",
        "len",
    )
)
"""The words of the rule language."""
BUILTIN_SETS = frozenset(("digit", "upper", "lower", "alpha", "alnum"))
"""The built-in character sets."""
RESERVED = WORDS | BUILTIN_SETS
"""What can't be a type parameter (§3.1)."""
RULE_DEFINITIONS = frozenset(("chars", "pattern", "fn"))
"""The words that start a definition of the rule language at the top of a schema file."""

_IDENT = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")
_LOWER = re.compile(r"[a-z_][A-Za-z0-9_]*")
_NUMBER = re.compile(r"(0|[1-9](?:_?[0-9])*)(?:\.([0-9](?:_?[0-9])*))?")


def is_name(s: str) -> bool:
    """A name (§3.1): not `_`, a word, `import` or a built-in character set."""
    return _LOWER.fullmatch(s) is not None and s != "_" and s != "import" and s not in RESERVED


def is_pname(s: str) -> bool:
    """The name of a character set or a named pattern, as written in a pattern: a built-in set too."""
    return _LOWER.fullmatch(s) is not None and s != "_" and s != "import" and s not in WORDS


# ── texts (§4.1) ───────────────────────────────────────────────

MAX_TEXT = 512
"""The characters of a text a schema's author wrote to be shown (`by`, `otherwise`, `@deprecated`), after escapes."""
_NOT_IN_TEXT = re.compile(
    "["
    + "".join(f"{chr(lo)}-{chr(hi)}" for lo, hi in ((0, 0x1F), (0x7F, 0x9F), (0x202A, 0x202E), (0x2066, 0x2069)))
    + f"{chr(0x2028)}{chr(0x2029)}]"
)
"""What a text may not hold: controls (C0, DEL, C1), bidirectional controls, U+2028 and U+2029."""


def character_problem(text: str) -> str | None:
    """Why a text can't be shown as it is, or None."""
    if not text.strip(" "):
        return "is empty or holds only spaces"
    bad = _NOT_IN_TEXT.search(text)
    return None if bad is None else f"holds U+{ord(bad[0]):04X}, a control character"


def text_problem(text: str) -> str | None:
    """Why a text can't be shown whole and as it is, or None."""
    if len(text) > MAX_TEXT:
        return f"has {len(text)} characters, over {MAX_TEXT}"
    return character_problem(text)


# ── the tree ───────────────────────────────────────────────────


@dataclass(frozen=True, slots=True, eq=False)
class Num:
    """A number literal: `5`, `0.25`."""

    value: int | Decimal
    """An `int` when it is whole, however it is written (§7.2)."""
    pos: int
    fraction: bool = False
    """Written with a fraction, also `1.0`: compared with a `Decimal` only (§6.6)."""


@dataclass(frozen=True, slots=True, eq=False)
class NegLit:
    """A negative literal: a unary minus whose operand is a number literal (`-5`, `- 5`), §6.2."""

    value: int | Decimal
    """The literal after the minus (positive)."""
    pos: int
    fraction: bool = False


@dataclass(frozen=True, slots=True, eq=False)
class Str:
    value: str
    pos: int


@dataclass(frozen=True, slots=True, eq=False)
class Name:
    name: str
    pos: int


@dataclass(frozen=True, slots=True, eq=False)
class Paren:
    inner: Expr
    pos: int


@dataclass(frozen=True, slots=True, eq=False)
class Neg:
    """A unary minus that is not a negative literal: `-x`, `-(5)`, `- -5`."""

    inner: Expr
    pos: int


@dataclass(frozen=True, slots=True, eq=False)
class Not:
    inner: Expr
    pos: int


@dataclass(frozen=True, slots=True, eq=False)
class Call:
    """`f(a, …)`, and the built-in calls `len(x)` and `has(x)` (name `len`, `has`)."""

    name: str
    args: tuple[Expr, ...]
    pos: int


@dataclass(frozen=True, slots=True, eq=False)
class Default:
    """`x ?? d`."""

    name: str
    default: Literal_
    pos: int


@dataclass(frozen=True, slots=True, eq=False)
class Chain:
    """`a + b - c` or `a * b div k mod k`: operators of one precedence, grouped to the left."""

    first: Expr
    rest: tuple[tuple[str, Expr], ...]
    pos: int


@dataclass(frozen=True, slots=True, eq=False)
class Cmp:
    op: str
    left: Expr
    right: Expr
    pos: int


@dataclass(frozen=True, slots=True, eq=False)
class InRange:
    x: Expr
    lo: Expr
    hi: Expr
    pos: int


@dataclass(frozen=True, slots=True, eq=False)
class InSet:
    x: Expr
    items: tuple[Literal_, ...]
    pos: int


@dataclass(frozen=True, slots=True, eq=False)
class Logic:
    """`a and b and …` or `a or b or …`."""

    op: Literal["and", "or"]
    items: tuple[Expr, ...]
    pos: int


@dataclass(frozen=True, slots=True, eq=False)
class If:
    cond: Expr
    then: Expr
    else_: Expr
    pos: int


Literal_: TypeAlias = Num | NegLit | Str
"""The grammar's `literal`: in a set, and after `??`."""
Expr: TypeAlias = (
    Num | NegLit | Str | Name | Paren | Neg | Not | Call | Default | Chain | Cmp | InRange | InSet | Logic | If
)


@dataclass(frozen=True, slots=True, eq=False)
class PLit:
    """`"text"`: one position per code point; `""` is the empty text."""

    text: str
    pos: int


@dataclass(frozen=True, slots=True, eq=False)
class PRange:
    """`"a".."f"`."""

    lo: str
    hi: str
    pos: int


@dataclass(frozen=True, slots=True, eq=False)
class PName:
    """A character set (built-in or defined) or a named pattern."""

    name: str
    pos: int


@dataclass(frozen=True, slots=True, eq=False)
class PGroup:
    inner: Pattern
    pos: int


@dataclass(frozen=True, slots=True, eq=False)
class PCapture:
    """`{name: p}`, or `{name: p in lo..hi}` (an integer capture)."""

    name: str
    inner: Pattern
    lo: Expr | None
    hi: Expr | None
    pos: int


@dataclass(frozen=True, slots=True, eq=False)
class PSeq:
    items: tuple[Pattern, ...]
    pos: int


@dataclass(frozen=True, slots=True, eq=False)
class PAlt:
    items: tuple[Pattern, ...]
    pos: int


@dataclass(frozen=True, slots=True, eq=False)
class PRep:
    """`p?` (0..1, an option), `p*` (0.., a star), `p*n`, `p*n..m`, `p*n..` (counts)."""

    inner: Pattern
    kind: Literal["?", "*", "count"]
    n: int
    m: int | None
    """The upper count; None for `p*` and `p*n..`."""
    pos: int


Pattern: TypeAlias = PLit | PRange | PName | PGroup | PCapture | PSeq | PAlt | PRep


@dataclass(frozen=True, slots=True, eq=False)
class IsCond:
    """`s is pattern [otherwise "…"]`."""

    name: str
    pattern: Pattern
    otherwise: str | None
    pos: int


@dataclass(frozen=True, slots=True, eq=False)
class ExprCond:
    expr: Expr
    otherwise: str | None
    pos: int


Cond: TypeAlias = IsCond | ExprCond


@dataclass(frozen=True, slots=True, eq=False)
class Skip:
    """`_` in a binder."""

    pos: int


@dataclass(frozen=True, slots=True, eq=False)
class BindName:
    name: str
    pos: int


@dataclass(frozen=True, slots=True, eq=False)
class Binder:
    """`Tag` or `Tag(sub, …)`."""

    tag: str
    subs: tuple[Sub, ...] | None
    pos: int


Sub: TypeAlias = Skip | BindName | Binder


@dataclass(frozen=True, slots=True, eq=False)
class CaseClause:
    binder: Binder
    conds: tuple[Cond, ...]
    pos: int


@dataclass(frozen=True, slots=True, eq=False)
class TagClause:
    pattern: Pattern
    otherwise: str | None
    pos: int


Clause: TypeAlias = CaseClause | TagClause


@dataclass(frozen=True, slots=True, eq=False)
class Example:
    ok: bool
    value: Value
    pos: int


@dataclass(frozen=True, slots=True, eq=False)
class Rule:
    """`by "…" clauses examples` after a type's shape."""

    by: str
    clauses: tuple[Clause, ...]
    examples: tuple[Example, ...]
    pos: int


@dataclass(frozen=True, slots=True, eq=False)
class CStr:
    text: str
    pos: int


@dataclass(frozen=True, slots=True, eq=False)
class CRange:
    lo: str
    hi: str
    pos: int


@dataclass(frozen=True, slots=True, eq=False)
class CName:
    name: str
    pos: int


CItem: TypeAlias = CStr | CRange | CName


@dataclass(frozen=True, slots=True, eq=False)
class CharsDef:
    name: str
    items: tuple[CItem, ...]
    pos: int


@dataclass(frozen=True, slots=True, eq=False)
class PatternDef:
    name: str
    body: Pattern
    conds: tuple[Cond, ...]
    pos: int


@dataclass(frozen=True, slots=True, eq=False)
class FnDef:
    name: str
    params: tuple[tuple[str, int], ...]
    body: Expr
    pos: int


RuleDef: TypeAlias = CharsDef | PatternDef | FnDef


# ── tokens ─────────────────────────────────────────────────────

TokenKind: TypeAlias = Literal["word", "tag", "nat", "str", "op", "eof"]

_MAX_NUMBER = 1000
"""The characters of a number of the rule language, `_` counted (§3.2)."""

_OPS = ("..", "==", "!=", "<=", ">=", "??", "(", ")", "{", "}", ",", ":", "|", "?", "*", "+", "-", "<", ">", "=", "@")


@dataclass(frozen=True, slots=True)
class Token:
    kind: TokenKind
    text: str
    """The token as written; for a string, its value."""
    pos: int
    end: int
    number: int | Decimal = 0
    fraction: bool = False
    mistake: HausSyntaxError | None = None
    """What is wrong inside a string: said only where a string may stand, when it is taken."""


class Fail(Protocol):
    def __call__(self, code: ErrorCode, reason: str, pos: int) -> Never: ...


def _value_of(whole: str, fraction: str | None) -> int | Decimal:
    digits = (fraction or "").replace("_", "").rstrip("0")
    n = int(whole.replace("_", ""))
    return Decimal(f"{n}.{digits}") if digits else n


class _Lexer:
    """Tokens of the rule language. Blanks are those of data files, read by the data parser (§3.2)."""

    __slots__ = ("data", "fail", "text")

    def __init__(self, text: str, data: Parser, fail: Fail) -> None:
        self.text = text
        self.data = data
        self.fail = fail

    def raise_(self, e: HausSyntaxError) -> Never:
        self.fail(e.code, e.reason, e.offset)

    def skip(self, pos: int) -> int:
        try:
            return self.data.trivia_end(pos)
        except HausSyntaxError as e:
            self.raise_(e)

    def number(self, m: re.Match[str]) -> Token:
        s, pos, end = self.text, m.start(), m.end()
        nxt = s[end : end + 1]
        if (nxt.isalnum() and nxt.isascii()) or nxt == "_" or (nxt == "." and s[end + 1 : end + 2] != "."):
            self.fail(
                "schema-syntax",
                f"{quote(s[pos:end] + nxt)}: a number of the rule language is decimal, without leading zeros, with"
                " single _ between digits, in a fraction a digit after the '.', and a blank before a word",
                pos,
            )
        # Checked before the number is made (Python's int() refuses more than 4300 digits).
        if end - pos > _MAX_NUMBER:
            self.fail("number-too-long", f"a number of more than {_MAX_NUMBER} characters", pos)
        return Token("nat", m[0], pos, end, _value_of(m[1], m[2]), m[2] is not None)

    def token(self, at: int) -> Token:
        """The token after the blanks at `at`."""
        s = self.text
        pos = self.skip(at)
        if pos >= len(s):
            return Token("eof", "", pos, pos)
        c = s[pos]
        if m := _IDENT.match(s, pos):
            word = m[0]
            return Token("tag" if word[0].isupper() else "word", word, pos, m.end())
        if m := _NUMBER.match(s, pos):
            return self.number(m)
        if c == '"':
            if s.startswith('""', pos):  # a string ends at its first unescaped quote: `"""a"` is "" and "a" (§3.2)
                return Token("str", "", pos, pos + 2)
            try:
                value, end = self.data.value_at(pos)
            except HausSyntaxError as e:
                return Token("str", "", pos, pos + 1, mistake=e)
            assert isinstance(value, String)
            return Token("str", value.value, pos, end)
        for op in _OPS:
            if s.startswith(op, pos):
                return Token("op", op, pos, pos + len(op))
        if c == "/":
            self.fail("stray-slash", "unexpected '/' (comments are // or /* */)", pos)
        self.fail("schema-syntax", f"unexpected character '{quote(c)}' in a rule", pos)


# ── the parser ─────────────────────────────────────────────────

MAX_DEPTH = 128
"""How deep a pattern, an expression or a binder nests, as written (§7.6)."""
_CMP_OPS = frozenset(("==", "!=", "<=", ">=", "<", ">"))
_CLAUSE_END = frozenset(("where", "ok", "bad"))
_DEF_END = frozenset(("type", "fn", "pattern", "chars", "import"))


class RuleParser:
    """Reads the rule language from a position of a schema file."""

    __slots__ = ("data", "depth", "fail", "lexer", "prev_end", "strings", "text", "tok")

    def __init__(self, text: str, pos: int, data: Parser, fail: Fail, strings: dict[str, str]) -> None:
        self.text = text
        self.fail = fail
        self.data = data
        self.lexer = _Lexer(text, data, fail)
        self.tok = self.lexer.token(pos)
        self.prev_end = pos
        self.depth = 0
        """The levels around the current token (§7.6)."""
        self.strings: dict[str, str] = strings
        """The file's string literals: equal ones are one object, so comparing two takes no time (§7.2)."""

    def nest(self, levels: int, pos: int) -> None:
        """Goes `levels` deeper (§7.6), or back out."""
        self.depth += levels
        if self.depth > MAX_DEPTH:
            self.fail("rule-too-large", f"nested deeper than {MAX_DEPTH} levels", pos)

    # ── tokens ──

    def advance(self) -> Token:
        t = self.tok
        if t.mistake is not None:
            self.lexer.raise_(t.mistake)
        self.prev_end = t.end
        self.tok = self.lexer.token(t.end)
        return t

    def peek(self) -> Token:
        """The token after the current one."""
        return self.lexer.token(self.tok.end)

    def is_op(self, op: str) -> bool:
        return self.tok.kind == "op" and self.tok.text == op

    def is_word(self, word: str) -> bool:
        return self.tok.kind == "word" and self.tok.text == word

    def word_in(self, words: frozenset[str]) -> bool:
        """The current token is one of `words` (a method, so that checks don't narrow across `advance()`)."""
        return self.tok.kind == "word" and self.tok.text in words

    def adjacent(self) -> bool:
        """No blank between the previous token and the current one."""
        return self.tok.pos == self.prev_end

    def unexpected(self, what: str) -> Never:
        t = self.tok
        found = "the end of the file" if t.kind == "eof" else f"'{quote(t.text)}'"
        if t.kind == "str":
            found = "a string"
        self.fail("schema-syntax", f"expected {what}, found {found}", t.pos)

    def expect_op(self, op: str) -> Token:
        if not self.is_op(op):
            self.unexpected(f"'{op}'")
        return self.advance()

    def expect_word(self, word: str) -> Token:
        if not self.is_word(word):
            self.unexpected(f"'{word}'")
        return self.advance()

    def expect_string(self) -> Token:
        if self.tok.kind != "str":
            self.unexpected("a string")
        return self.advance()

    def name(self, what: str) -> Token:
        """A name (§3.1): a word, `import`, `_` or a built-in set there is `schema-syntax`."""
        t = self.tok
        if t.kind != "word":
            self.unexpected(what)
        if not is_name(t.text):
            why = (
                "a word of the rule language"
                if t.text in WORDS
                else "a built-in character set"
                if t.text in BUILTIN_SETS
                else "not a name"
            )
            self.fail("schema-syntax", f"{quote(t.text)} can't be {what}: it is {why}", t.pos)
        return self.advance()

    def otherwise(self) -> str | None:
        if not self.is_word("otherwise"):
            return None
        self.advance()
        return self.expect_string().text

    # ── definitions ──

    def definition(self) -> RuleDef:
        """`chars`, `pattern` or `fn`, at its first word."""
        return run(self._definition())

    def _definition(self) -> Step[RuleDef]:
        kw = self.advance()
        pos = kw.pos
        if kw.text == "chars":
            name = self.name("the name of a character set").text
            self.expect_op("=")
            items = [self.citem()]
            while self.is_op("|"):
                self.advance()
                items.append(self.citem())
            return CharsDef(name, tuple(items), pos)
        if kw.text == "pattern":
            name = self.name("the name of a pattern").text
            self.expect_op("=")
            body = yield self.pattern()
            conds: list[Cond] = []
            if self.is_word("where"):
                self.advance()
                conds.append((yield self.cond()))
                while self.is_op(","):
                    self.advance()
                    t = self.tok
                    if (
                        t.kind == "eof"
                        or (t.kind == "word" and t.text in _DEF_END)
                        or (t.kind == "op" and t.text == "@")
                    ):
                        break
                    conds.append((yield self.cond()))
            return PatternDef(name, body, tuple(conds), pos)
        name = self.name("the name of a function").text
        self.expect_op("(")
        params: list[tuple[str, int]] = []
        if not self.is_op(")"):
            t = self.name("a parameter")
            params.append((t.text, t.pos))
            while self.is_op(","):
                self.advance()
                t = self.name("a parameter")
                params.append((t.text, t.pos))
        self.expect_op(")")
        self.expect_op("=")
        body = yield self.expr()
        return FnDef(name, tuple(params), body, pos)

    def citem(self) -> CItem:
        t = self.tok
        if t.kind == "str":
            self.advance()
            if self.is_op("..") and self.adjacent():
                self.advance()
                if self.tok.kind != "str" or not self.adjacent():
                    self.unexpected('a string right after ".." (no blanks inside "a".."f")')
                return CRange(t.text, self.advance().text, t.pos)
            return CStr(t.text, t.pos)
        if t.kind == "word" and is_pname(t.text):
            self.advance()
            return CName(t.text, t.pos)
        self.unexpected('a character "a", a range "a".."f" or a character set')

    # ── rules ──

    def rule(self) -> Rule:
        """`by "…" clause* example+`, at `by`."""
        return run(self._rule())

    def _rule(self) -> Step[Rule]:
        pos = self.advance().pos
        by = self.expect_string().text
        clauses: list[Clause] = []
        while self.is_word("where"):
            clauses.append((yield self.clause()))
        examples: list[Example] = []
        while self.is_word("ok") or self.is_word("bad"):
            examples.extend(self.examples())
        if not examples:
            self.unexpected("'where', or an example: 'ok' or 'bad' and a value (a rule has examples)")
        return Rule(by, tuple(clauses), tuple(examples), pos)

    def clause(self) -> Step[Clause]:
        pos = self.advance().pos
        if self.is_word("tag"):
            self.advance()
            self.expect_word("is")
            pattern = yield self.pattern()
            return TagClause(pattern, self.otherwise(), pos)
        if self.tok.kind != "tag":
            self.unexpected("a binder (Tag(…)) or 'tag is' after 'where'")
        binder = self.binder()
        self.expect_op(":")
        conds = [(yield self.cond())]
        while self.is_op(","):
            self.advance()
            if self.word_in(_CLAUSE_END):
                break
            conds.append((yield self.cond()))
        return CaseClause(binder, tuple(conds), pos)

    def binder(self) -> Binder:
        """A binder; nested binders are as deep as the types they match, read with an explicit stack."""
        root: list[Sub] = []
        # Frames of the binders being read: (tag token, the subs read so far, None until '(' is seen).
        stack: list[tuple[Token, list[Sub]]] = []
        tag = self.advance()
        if not self.is_op("("):
            return Binder(tag.text, None, tag.pos)
        self.advance()
        stack.append((tag, []))
        while True:
            # Read one sub of the innermost open binder.
            t = self.tok
            if t.kind == "tag":
                self.advance()
                if self.is_op("("):
                    self.nest(1, t.pos)
                    self.advance()
                    stack.append((t, []))
                    continue
                stack[-1][1].append(Binder(t.text, None, t.pos))
            elif t.kind == "word" and t.text == "_":
                self.advance()
                stack[-1][1].append(Skip(t.pos))
            elif t.kind == "word":
                n = self.name("a binder's name")
                stack[-1][1].append(BindName(n.text, n.pos))
            else:
                self.unexpected("'_', a name or a binder Tag(…)")
            # After a sub: ',' and another, or ')' closing binders.
            while True:
                if self.is_op(","):
                    self.advance()
                    break
                self.expect_op(")")
                tag_t, subs = stack.pop()
                done_binder = Binder(tag_t.text, tuple(subs), tag_t.pos)
                if not stack:
                    root.append(done_binder)
                    break
                self.nest(-1, tag_t.pos)
                stack[-1][1].append(done_binder)
            if not stack:
                result = root[0]
                assert isinstance(result, Binder)
                return result

    def examples(self) -> list[Example]:
        """`ok VALUE, VALUE…` or `bad …`: each value one example, read by the data parser (§3.3)."""
        kw = self.advance()
        ok = kw.text == "ok"
        start = self.lexer.skip(kw.end)
        if start >= len(self.text):
            self.unexpected("a value after the example's ok or bad")
        examples = [Example(ok, self.example_value(start), kw.pos)]
        while self.is_op(","):
            # The token after the comma is a value's, not the rule language's: read it with the data parser.
            comma = self.tok
            start = self.lexer.skip(comma.end)
            if start >= len(self.text) or ((m := _IDENT.match(self.text, start)) and m[0][0].islower()):
                self.fail("schema-syntax", "a comma after an example's last value", comma.pos)
            examples.append(Example(ok, self.example_value(start), kw.pos))
        return examples

    def example_value(self, start: int) -> Value:
        """The haus value at `start`, read by the data parser; the token after it is the next."""
        try:
            value, end = self.data.value_at(start)
        except HausSyntaxError as e:
            code: ErrorCode = e.code if e.code in EXAMPLE_CODES else "schema-syntax"
            self.fail(code, f"an example that is no haus value: {e.reason}", e.offset)
        self.prev_end = end
        self.tok = self.lexer.token(end)
        return value

    def cond(self) -> Step[Cond]:
        t = self.tok
        if t.kind == "word" and (nxt := self.peek()).kind == "word" and nxt.text == "is":
            name = self.name("the name before 'is'").text
            self.advance()
            pattern = yield self.pattern()
            return IsCond(name, pattern, self.otherwise(), t.pos)
        e = yield self.expr()
        return ExprCond(e, self.otherwise(), t.pos)

    # ── patterns ──

    def starts_part(self) -> bool:
        t = self.tok
        return t.kind == "str" or (t.kind == "op" and t.text in ("(", "{")) or (t.kind == "word" and is_pname(t.text))

    def pattern(self) -> Step[Pattern]:
        pos = self.tok.pos
        items = [(yield self.pseq())]
        while self.is_op("|"):
            self.advance()
            items.append((yield self.pseq()))
        return items[0] if len(items) == 1 else PAlt(tuple(items), pos)

    def pseq(self) -> Step[Pattern]:
        pos = self.tok.pos
        items: list[Pattern] = []
        while True:
            # A part with a suffix: a string, range or name read here, without a step of its own (a sequence may
            # have tens of thousands of them); a group or a capture through the trampoline.
            at = self.tok.pos
            p = self.patom()
            if p is None:
                p = yield self.pprim()
            items.append(self.suffix(p, at))
            if not self.starts_part():
                return items[0] if len(items) == 1 else PSeq(tuple(items), pos)
            if self.adjacent():
                self.fail("schema-syntax", "a blank stands between the parts of a pattern", self.tok.pos)

    def suffix(self, p: Pattern, pos: int) -> Pattern:
        """`p`, read from `pos`, with the suffix after it (`?`, `*`, `*n`, `*n..`, `*n..m`), if any."""
        if not (self.is_op("?") or self.is_op("*")):
            return p
        if not self.adjacent():
            self.fail(
                "schema-syntax",
                f"a suffix {quote(self.tok.text)} follows its part directly, with no blank",
                self.tok.pos,
            )
        if self.advance().text == "?":
            return PRep(p, "?", 0, 1, pos)
        if self.tok.kind != "nat" or not self.adjacent():
            return PRep(p, "*", 0, None, pos)
        n = self.count()
        if not (self.is_op("..") and self.adjacent()):
            return PRep(p, "count", n, n, pos)
        self.advance()
        if self.tok.kind != "nat" or not self.adjacent():
            return PRep(p, "count", n, None, pos)
        return PRep(p, "count", n, self.count(), pos)

    def count(self) -> int:
        t = self.advance()
        if t.fraction or not isinstance(t.number, int):
            self.fail("schema-syntax", f"{quote(t.text)}: a count takes no fraction", t.pos)
        return t.number

    def patom(self) -> Pattern | None:
        """A string, a range or a name; None (nothing read) at anything else."""
        t = self.tok
        if t.kind == "str":
            self.advance()
            if self.is_op("..") and self.adjacent():
                self.advance()
                if self.tok.kind != "str" or not self.adjacent():
                    self.unexpected('a string right after ".." (no blanks inside "a".."f")')
                return PRange(t.text, self.advance().text, t.pos)
            return PLit(t.text, t.pos)
        if t.kind == "word" and is_pname(t.text):
            self.advance()
            return PName(t.text, t.pos)
        return None

    def pprim(self) -> Step[Pattern]:
        """A group or a capture (strings, ranges and names: `patom`)."""
        t = self.tok
        if self.is_op("("):
            self.nest(1, t.pos)
            self.advance()
            inner = yield self.pattern()
            self.expect_op(")")
            self.nest(-1, t.pos)
            return PGroup(inner, t.pos)
        if self.is_op("{"):
            self.nest(1, t.pos)
            self.advance()
            name = self.name("a capture's name").text
            self.expect_op(":")
            inner = yield self.pattern()
            lo = hi = None
            if self.is_word("in"):
                self.advance()
                lo = yield self.sum()
                self.expect_op("..")
                hi = yield self.sum()
            self.expect_op("}")
            self.nest(-1, t.pos)
            return PCapture(name, inner, lo, hi, t.pos)
        self.unexpected('a pattern: a string, "a".."f", a name, ( … ) or { … }')

    # ── expressions ──

    def expr(self) -> Step[Expr]:
        if self.is_word("if"):
            pos = self.advance().pos
            self.nest(1, pos)
            c = yield self.expr()
            self.expect_word("then")
            a = yield self.expr()
            self.expect_word("else")
            b = yield self.expr()
            self.nest(-1, pos)
            return If(c, a, b, pos)
        return (yield self.logic("or"))

    def logic(self, op: Literal["and", "or"]) -> Step[Expr]:
        pos = self.tok.pos
        items = [(yield (self.logic("and") if op == "or" else self.neg()))]
        while self.is_word(op):
            self.advance()
            items.append((yield (self.logic("and") if op == "or" else self.neg())))
        return items[0] if len(items) == 1 else Logic(op, tuple(items), pos)

    def neg(self) -> Step[Expr]:
        # `not not … x`: read in a loop, then wrapped.
        nots: list[int] = []
        while self.is_word("not"):
            nots.append(self.advance().pos)
            self.nest(1, nots[-1])
        e = yield self.cmp()
        for pos in reversed(nots):
            e = Not(e, pos)
            self.nest(-1, pos)
        return e

    def cmp(self) -> Step[Expr]:
        pos = self.tok.pos
        left = yield self.sum()
        t = self.tok
        if t.kind == "op" and t.text in _CMP_OPS:
            self.advance()
            right = yield self.sum()
            return Cmp(t.text, left, right, pos)
        if self.is_word("in"):
            self.advance()
            if self.is_op("{"):
                self.advance()
                items = [self.literal()]
                while self.is_op(","):
                    self.advance()
                    items.append(self.literal())
                self.expect_op("}")
                return InSet(left, tuple(items), pos)
            lo = yield self.sum()
            self.expect_op("..")
            hi = yield self.sum()
            return InRange(left, lo, hi, pos)
        return left

    def sum(self) -> Step[Expr]:
        pos = self.tok.pos
        first = yield self.term()
        rest: list[tuple[str, Expr]] = []
        while self.is_op("+") or self.is_op("-"):
            op = self.advance().text
            rest.append((op, (yield self.term())))
        return Chain(first, tuple(rest), pos) if rest else first

    def term(self) -> Step[Expr]:
        pos = self.tok.pos
        first = yield self.unary()
        rest: list[tuple[str, Expr]] = []
        while self.is_op("*") or self.is_word("div") or self.is_word("mod"):
            op = self.advance().text
            rest.append((op, (yield self.unary())))
        return Chain(first, tuple(rest), pos) if rest else first

    def unary(self) -> Step[Expr]:
        t = self.tok
        if self.is_op("-"):
            # `- - … x`: read in a loop, then wrapped; the innermost minus of a number literal is a literal.
            minuses: list[int] = []
            while self.is_op("-"):
                minuses.append(self.advance().pos)
                if self.tok.kind != "nat":
                    self.nest(1, minuses[-1])
            e = yield self.unary()
            if isinstance(e, Num):
                e = NegLit(e.value, minuses.pop(), e.fraction)
            for pos in reversed(minuses):
                e = Neg(e, pos)
                self.nest(-1, pos)
            return e
        if t.kind == "nat":
            self.advance()
            return Num(t.number, t.pos, t.fraction)
        if t.kind == "str":
            self.advance()
            return Str(self.strings.setdefault(t.text, t.text), t.pos)
        if self.is_op("("):
            self.nest(1, t.pos)
            self.advance()
            inner = yield self.expr()
            self.expect_op(")")
            self.nest(-1, t.pos)
            return Paren(inner, t.pos)
        if t.kind == "word" and t.text in ("len", "has"):
            self.advance()
            if not self.is_op("("):
                self.fail(
                    "schema-syntax",
                    f"{quote(t.text)} stands only as a call: {quote(t.text)}(x)",
                    t.pos,
                )
            args = yield self.args()
            return Call(t.text, args, t.pos)
        if t.kind == "word":
            name = self.name("a name in an expression")
            if self.is_op("("):
                args = yield self.args()
                return Call(name.text, args, name.pos)
            if self.is_op("??"):
                self.advance()
                return Default(name.text, self.literal(), name.pos)
            return Name(name.text, name.pos)
        self.unexpected("an expression")

    def args(self) -> Step[tuple[Expr, ...]]:
        self.nest(1, self.tok.pos)
        self.expect_op("(")
        out: list[Expr] = []
        if not self.is_op(")"):
            out.append((yield self.expr()))
            while self.is_op(","):
                self.advance()
                out.append((yield self.expr()))
        self.nest(-1, self.expect_op(")").pos)
        return tuple(out)

    def literal(self) -> Literal_:
        """The grammar's `literal`: `5`, `-5` (no blank after the minus) or a string."""
        t = self.tok
        if t.kind == "str":
            self.advance()
            return Str(self.strings.setdefault(t.text, t.text), t.pos)
        if t.kind == "nat":
            self.advance()
            return Num(t.number, t.pos, t.fraction)
        if self.is_op("-"):
            self.advance()
            if self.tok.kind != "nat" or not self.adjacent():
                self.unexpected("a number right after '-' (a negative literal has no blank inside)")
            n = self.advance()
            return NegLit(n.number, t.pos, n.fraction)
        self.unexpected("a literal: a number, -number or a string")


EXAMPLE_CODES: frozenset[ErrorCode] = frozenset(
    (
        "invalid-utf8",
        "unterminated-string",
        "string-line-break",
        "control-character",
        "bidi-control",
        "invalid-escape",
        "invalid-unicode-escape",
        "lone-carriage-return",
        "unterminated-comment",
        "stray-slash",
        "block-string-opening",
        "block-string-closing",
        "block-string-indent",
        "unterminated-block-string",
        "number-too-long",
        "exponent-too-large",
        "nesting-too-deep",
    )
)
"""The codes of comments, whitespace, strings and limits, which an example keeps (§8.1)."""
