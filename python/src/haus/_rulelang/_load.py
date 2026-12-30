# mypy: disable-error-code="no-any-return"
# (A trampolined step gets its sub-steps' results as Any: `_trampoline`.)
"""Loading a schema file's rules (rules.md §8): the checks in their order, then the compiled rules.

`load_rules` gets the file's definitions in source order — the rule language's own (`chars`,
`pattern`, `fn`) and the types, each with what the schema checker resolved about its shape — and
checks them as §8.1 orders: the names that are syntax errors, then each definition, step by step,
then the functions no definition calls. The first error raises; otherwise it gives each type's
compiled rule and what it costs (`FileRules`). What a rule adds to the load cost is counted before
the work it stands for (§7.2, §7.3).
"""

from __future__ import annotations

from collections.abc import Callable, Container, Iterator, Mapping, Sequence
from dataclasses import dataclass, field, replace
from typing import Never, TypeAlias

from .._error_codes import ErrorCode
from .._scan import quote_for_message as quote
from .._value import Value
from ._automaton import Ambiguous, Automaton, Lookup, build, tag_problem, width
from ._charset import BUILTIN, Ranges, range_problem, union
from ._cost import LoadCost
from ._expr import (
    INT,
    INTEGER_TYPES,
    TEXT,
    Function,
    Input,
    Interval,
    Kind,
    Kinds,
    Op,
    Operations,
    Reads,
    Var,
    binder_kind,
    check_body,
    children,
    names,
    needed,
    nodes,
)
from ._measure import Measures, measure
from ._runtime import (
    DOES_NOT_HOLD,
    CompiledClause,
    CompiledPattern,
    CompiledRule,
    CompiledTagClause,
    Condition,
    Conditions,
    IsStep,
    Read,
    TagCheck,
)
from ._syntax import (
    MAX_TEXT,
    Binder,
    BindName,
    Call,
    CaseClause,
    CharsDef,
    Cmp,
    CName,
    Cond,
    CRange,
    CStr,
    Default,
    Expr,
    ExprCond,
    FnDef,
    IsCond,
    Name,
    Num,
    PAlt,
    Pattern,
    PatternDef,
    PCapture,
    PGroup,
    PLit,
    PName,
    PRange,
    PRep,
    PSeq,
    Rule,
    RuleDef,
    Skip,
    Sub,
    TagClause,
    character_problem,
)
from ._trampoline import Step, run

MAX_DIGITS = 18
MAX_TAG_OPERATIONS = 32
MAX_CASE_OPERATIONS = 96
"""The operations of a tag clause and of a case clause for one value (§7.4)."""
MAX_STEPS = 64
"""The steps for each character of an argument or a tag (§7.5)."""
_MANY_OPS = 4 * (MAX_CASE_OPERATIONS + 1)
"""Operands enough to be over every limit: an operation takes three at most."""


# ── what the schema checker says about a type ──────────────────


@dataclass(frozen=True, slots=True)
class Arg:
    """An argument of a case: what a binder may do with it (§4.2)."""

    type: str | None
    """The prelude type a name may be bound to (`String`, `Bytes`, a number type, `Array`, `Map`), as written; None:
    only `_`."""
    single: Callable[[], tuple[str, str, CaseShape] | None] | None = None
    """For a type name defined directly as a closed variant with exactly one case: the type's id, and that case."""


@dataclass(frozen=True, slots=True)
class CaseShape:
    args: tuple[Arg, ...] | None
    """None for a case without payload; a record case has one argument."""


@dataclass(frozen=True, slots=True)
class TypeInfo:
    name: str
    id: str
    pos: int
    rule: Rule | None
    params: bool
    direct_variant: bool
    """Defined directly as a variant, open or closed, not in parentheses (§2.2)."""
    own_tags: frozenset[str]
    """The tags of the cases written in the variant itself, not copied by a spread."""
    cases: Mapping[str, CaseShape]
    """Every case, spreads resolved, of a type with a rule."""
    decode: Callable[[Value], str | None]
    """Decodes an example with the type's shape, without rules: None, or why it is no value of it (§4.4)."""
    duplicate: bool = False
    """A type defined twice, in a batch runner (Appendix A): `rule-invalid` there."""
    undefined: str | None = None
    """A type its shape names that the file doesn't define, in a batch runner (Appendix A): `rule-invalid` for a type
    with a rule."""
    paid: int = 0
    """The entries paid for it so far (core §14)."""


Definition = RuleDef | TypeInfo

Fail = Callable[[ErrorCode, str, int], Never]
Path = tuple[int, ...]
"""The place of an argument in a value: an index, then one for each nested binder's payload."""


# ── what a file's rules come to ────────────────────────────────


@dataclass(frozen=True, slots=True)
class Use:
    """A use of a pattern (§7.3), as the compile report shows it."""

    owner: str
    """The type's id, or a named pattern's name."""
    named: bool
    number: int
    measures: Measures
    width: int


@dataclass(slots=True)
class _Reader:
    """An argument on which a clause takes steps, for the sum with the clauses of the types inside (§7.5)."""

    type: str
    tag: str
    path: Path
    through: tuple[str, ...]
    """The ids of the types that nested binders take apart on the way to it, outermost first."""
    pos: int
    steps: int


@dataclass(slots=True)
class FileRules:
    """The rules of a schema file, checked and compiled, and what they cost (rules.md §7)."""

    fail: Fail
    compiled: list[CompiledRule] = field(default_factory=list[CompiledRule])
    operations: dict[str, int] = field(default_factory=dict[str, int])
    """The most operations of a clause of each type with a rule, by its id."""
    own_steps: dict[tuple[str, Path], int] = field(default_factory=dict[tuple[str, Path], int])
    """The steps that a type's own case clause takes for each character of an argument."""
    readers: list[_Reader] = field(default_factory=list[_Reader])
    tag_steps: dict[str, int] = field(default_factory=dict[str, int])
    uses: list[Use] = field(default_factory=list[Use])

    def add_nested_steps(self, own_steps: Mapping[tuple[str, Path], int], cost: LoadCost) -> None:
        """Adds what the clauses of the types inside take, from every file (§8.1, item 4)."""
        cost.fail = self.fail
        for r in self.readers:
            cost.pos = r.pos
            cost.step(1 + len(r.through) * len(r.path))
            r.steps += sum(own_steps.get((id, r.path[i:]), 0) for i, id in enumerate(r.through, 1))
            if r.steps > MAX_STEPS:
                self.fail(
                    "rule-too-large",
                    _too_many_steps(f"the clause of {quote(r.tag)} and those of the types inside take", r.steps),
                    r.pos,
                )

    def report(self, file: str) -> list[str]:
        """The lines of the compile report about rules (Appendix B); `file` is what the ids of named patterns begin
        with."""
        out = [f"argument {id} - - {steps}" for id, steps in self.tag_steps.items()]
        out += (f"argument {r.type} {r.tag} ${''.join(f'[{i}]' for i in r.path)} {r.steps}" for r in self.readers)
        for u in self.uses:
            m, owner = u.measures, f"{file}{u.owner}" if u.named else u.owner
            out.append(f"use {owner} {u.number} {m.nodes} {m.positions} {m.runs} {u.width}")
        return out


def _too_many_operations(clause: str, tally: _Tally, most: int) -> str:
    takes = f"more than {most} operations" if tally.cut else f"{tally.total} operations"
    return f"{clause} takes {takes} for one value{'' if tally.cut else f', at most {most}'} (rules.md §7.4)"


def _too_many_steps(takes: str, steps: int, of: str = "an argument") -> str:
    return f"{takes} {steps} steps for each character of {of}, at most {MAX_STEPS} (rules.md §7.5)"


# ── the file's definitions as they are checked ─────────────────


@dataclass(slots=True)
class _Tally:
    """What a pattern's captures, and the named patterns it uses, take for one value (§7.4, §7.5)."""

    operations: int = 0
    known: set[Op] = field(default_factory=set[Op])
    """Operations on literals only, which are one wherever they stand (§7.2)."""
    steps: dict[int, int] = field(default_factory=dict[int, int])
    """The steps for each character of an argument, by the argument's number."""
    cut: bool = False
    """Counting stopped over every limit: there are more operations than `total`."""

    def add(self, other: _Tally, argument: int) -> None:
        """Adds a use, on `argument`, of a named pattern: its own argument has the number 0."""
        self.operations += other.operations
        self.take(argument, other.steps.get(0, 0))
        self.cut |= other.cut or len(self.known) > MAX_CASE_OPERATIONS
        if not self.cut:
            self.known |= other.known

    def take(self, argument: int, steps: int) -> None:
        if steps:
            self.steps[argument] = self.steps.get(argument, 0) + steps

    def need(self, roots: Sequence[Op]) -> dict[Op, None]:
        """Adds the operations that `roots` need; gives those, and the inputs they read."""
        found: dict[Op, None] = {}
        needed(roots, found, _MANY_OPS)
        self.cut |= len(found) > _MANY_OPS
        for x in found:
            if x.known:
                self.known.add(x)
            else:
                self.operations += x.operations
                for argument, steps in x.steps().items():
                    self.take(argument, steps)
        return found

    @property
    def total(self) -> int:
        return self.operations + sum(x.operations for x in self.known)


@dataclass(frozen=True, slots=True, eq=False)
class _Named:
    """A named pattern, checked."""

    expansion: Pattern
    """Its body, or that of the pattern it only gives another name to: a chain of names is followed once."""
    measures: Measures
    """Those of a use: its bound lowered by its own `len` bound, tags also for its conditions."""
    entries: int
    """What the conditions and ranges in it add to the load cost, at each use again (§7.2)."""
    tally: _Tally
    width: int
    conditions: Conditions | None
    reads: tuple[int, ...]
    """The captures its conditions read, by their number in it, at the first places of their values."""


@dataclass(frozen=True, slots=True)
class _Capture:
    node: PCapture
    absent: bool


@dataclass(frozen=True, slots=True, eq=False)
class _Bound:
    """A name that a clause's binder gives an argument."""

    kind: Kind
    interval: Interval | None
    reads: Reads | None
    payload: int
    index: int
    path: Path
    through: tuple[str, ...]


@dataclass(slots=True)
class _Binders:
    names: dict[str, _Bound] = field(default_factory=dict[str, _Bound])
    payloads: list[tuple[int, int]] = field(default_factory=list[tuple[int, int]])
    """Each nested binder: the payload it stands in (0: the value's own), and its place there."""


@dataclass(slots=True, eq=False)
class _Is:
    """An `is` or a tag clause's pattern, between the steps of a definition's check."""

    pattern: Pattern
    measures: Measures
    captures: list[tuple[PCapture, Op]]
    """Its own captures, each with what conditions read."""


def _len_bounds(conds: Sequence[Cond]) -> dict[str, int]:
    """For each name, the smallest `len(name) <= n` among `conds`, written exactly so, as a whole condition (§9.2)."""
    out: dict[str, int] = {}
    for c in conds:
        match c:
            case ExprCond(Cmp("<=", Call("len", (Name(name),)), Num(int() as n, fraction=False))):
                out[name] = min(n, out.get(name, n))
            case _:
                pass
    return out


def _min(a: int | None, b: int | None) -> int | None:
    return b if a is None else a if b is None else min(a, b)


_READS: Mapping[str, Reads] = {
    "String": "argument",
    "Int": "number",
    "Decimal": "number",
    "UInt64": "uint64",
}


class _Loader:
    def __init__(self, fail: Fail, cost: LoadCost) -> None:
        self.fail = fail
        self.cost = cost
        """The schema's load cost so far (core §14)."""
        self.rules = FileRules(fail)
        self.chars: dict[str, Ranges] = {}
        self.patterns: dict[str, _Named] = {}
        self.functions: dict[str, Function] = {}
        self.defined: set[str] = set()
        self.ranges: dict[PCapture, tuple[int, int]] = {}
        """Each integer capture's range."""
        self.kinds = Kinds(self.functions, self.invalid, cost.step)
        self.operations = Operations(self.functions, self.pay, cost.step)
        self.lookup = Lookup(self.charset, self.named)

    def invalid(self, reason: str, pos: int) -> Never:
        self.fail("rule-invalid", reason, pos)

    def too_large(self, reason: str, pos: int) -> Never:
        self.fail("rule-too-large", reason, pos)

    def pay(self, entries: int, pos: int, pairs: int = 0) -> None:
        """Counts what is about to be made."""
        if self.cost.add(entries, pairs):
            self.fail("schema-too-large", self.cost.reason(), pos)

    # ── lookups ──

    def charset(self, name: str) -> Ranges | None:
        return BUILTIN.get(name) or self.chars.get(name)

    def named(self, name: str) -> tuple[Pattern, bool]:
        p = self.patterns[name]
        return p.expansion, p.conditions is not None

    def measure(self, p: Pattern, inside: dict[int, Measures] | None = None) -> Measures:
        return measure(p, self.charset, lambda n: self.patterns[n].measures, inside)

    # ── step 2: scope and kinds (§5, §6, §8.2) ──

    def scope(self, p: Pattern, names: Mapping[str, Var]) -> list[_Capture]:
        """Checks names, ranges, counts, captures and integer captures; gives the pattern's own captures."""
        found: list[_Capture] = []
        bound: set[str] = set()
        inside: dict[int, Measures] = {}

        def walk(p: Pattern, repeated: bool, optional: bool) -> Step[None]:
            match p:
                case PLit():
                    pass
                case PRange(lo, hi, pos):
                    if (why := range_problem(lo, hi)) is not None:
                        self.invalid(f'"{quote(lo)}".."{quote(hi)}": {why}', pos)
                case PName(name, pos):
                    if self.charset(name) is not None:
                        return
                    named = self.patterns.get(name)
                    if named is None:
                        self.invalid(f"{quote(name)} is not a character set or a pattern defined before its use", pos)
                    if repeated and named.measures.tags:
                        shown = quote(name)
                        self.invalid(f"{shown} has captures or conditions, so it can't stand in a repetition", pos)
                case PGroup(inner):
                    yield walk(inner, repeated, optional)
                case PCapture(name, inner, lo, hi, pos):
                    if repeated:
                        shown = quote(name)
                        self.invalid(f"the capture {shown} stands in a repetition (write p, or p? for p*0..1)", pos)
                    if name in names or name in bound:
                        self.invalid(f"{quote(name)} is bound twice in this clause or pattern", pos)
                    bound.add(name)
                    found.append(_Capture(p, optional))
                    yield walk(inner, repeated, optional)
                    if lo is not None and hi is not None:
                        m = inside.get(id(p)) or self.measure(inner, inside)
                        inside[id(p)] = m
                        if not m.digits:
                            self.invalid(f"the integer capture {quote(name)} reads digits 0-9 only", pos)
                        if m.nullable:
                            self.invalid(f"the integer capture {quote(name)} doesn't accept the empty text", pos)
                        for end in (lo, hi):
                            self.constant(end)
                case PSeq(items):
                    for item in items:
                        if not isinstance(item, PLit):  # nothing to check in a literal: no step for it
                            yield walk(item, repeated, optional)
                case PAlt(items):
                    for item in items:
                        if not isinstance(item, PLit):
                            yield walk(item, repeated, True)
                case PRep(inner, kind, n, m, pos):
                    if kind == "count" and m is not None and m < n:
                        self.invalid(f"the count *{n}..{m} is reversed", pos)
                    yield walk(inner, repeated or kind != "?", optional or kind == "?")

        run(walk(p, False, False))
        return found

    def constant(self, e: Expr) -> None:
        """A capture range's end: a constant integer expression (§5.4)."""

        stack = [e]
        while stack:
            x = stack.pop()
            if isinstance(x, Name | Default) or (isinstance(x, Call) and x.name == "has"):
                self.invalid("a capture range's end is a constant: no name may stand in it", x.pos)
            stack.extend(reversed(children(x)))
        if (k := self.kinds.kind_of(e, {})) != INT:
            self.invalid(f"a capture range's end is an integer, not {k}", e.pos)

    def text_kinds(self, text: str | None, pos: int) -> None:
        """A text of a rule, a `by` or an `otherwise` (§4.1): not only spaces, and no control, bidirectional control,
        U+2028 or U+2029 after its escapes (scope and kinds)."""
        if text is not None and (problem := character_problem(text)) is not None:
            self.invalid(f"a text of a rule (by, otherwise) {problem}", pos)

    def check_conditions(self, conds: Sequence[Cond], env: dict[str, Var], *, named: bool) -> None:
        for c in conds:
            self.text_kinds(c.otherwise, c.pos)
            if isinstance(c, IsCond):
                if named:
                    self.invalid("a named pattern's conditions are expressions: no is in them", c.pos)
                v = env.get(c.name)
                if v is None or v.capture or v.kind != TEXT:
                    self.invalid(f"is applies to a binder name of a String, and {quote(c.name)} is none", c.pos)
                for cap in self.scope(c.pattern, env):
                    env[cap.node.name] = _capture_var(cap)
            else:
                self.kinds.check_cond(c.expr, env)

    # ── step 3: size (§7) ──

    def size(self, p: Pattern, pos: int, tally: _Tally, argument: int) -> _Is:
        """A use of a pattern on an argument: its cost and that of the conditions and ranges in it paid, what they take
        for a value added to `tally`, the ranges of its integer captures worked out."""
        inside: dict[int, Measures] = {}
        m = self.measure(p, inside)
        self.pay(m.nodes, pos, m.pairs)
        found: list[tuple[PCapture, Op]] = []

        def walk(p: Pattern) -> Step[None]:
            match p:
                case PName(name) if (named := self.patterns.get(name)) is not None:
                    self.pay(named.entries, p.pos)
                    tally.add(named.tally, argument)
                case PCapture(name, inner, lo, hi, pos):
                    tally.operations += 1
                    interval = None
                    if lo is not None and hi is not None:
                        longest = inside[id(p)].longest
                        if longest is None or longest > MAX_DIGITS:
                            shown = quote(name)
                            self.too_large(f"the integer capture {shown} may have more than {MAX_DIGITS} digits", pos)
                        tally.operations += 1
                        interval = self.range(p, lo, hi)
                    source = Input(argument, None if interval else "capture")
                    found.append((p, Op("input", (), source, interval, None if interval else source)))
                    yield walk(inner)
                case PGroup(inner) | PRep(inner):
                    yield walk(inner)
                case PSeq(items) | PAlt(items):
                    for item in items:
                        if not isinstance(item, PLit):  # nothing in a literal: no step for it
                            yield walk(item)
                case _:
                    pass

        run(walk(p))
        return _Is(p, m, found)

    def range(self, p: PCapture, lo: Expr, hi: Expr) -> Interval:
        """An integer capture's range: its ends are programs of their own (§7.2)."""
        ends: list[Op] = []
        for end in (lo, hi):
            n = nodes(end)
            self.pay(n, end.pos)
            self.cost.step(n)
            ends.append(self.operations.compile(end, {}, {}))
        a, b = (x.constant if x.known else 0 for x in ends)
        if a > b:
            self.operations.problem(f"the range {a}..{b} of the capture {quote(p.name)} is empty", p.pos)
        found = self.ranges[p] = (a, max(a, b))
        return found

    def expression(self, c: ExprCond, env: Mapping[str, Op], calls: dict[tuple[object, ...], Op]) -> Op:
        n = nodes(c.expr)
        self.pay(n, c.pos)
        self.cost.step(n)
        return self.operations.compile(c.expr, env, calls)

    def text_size(self, text: str | None, pos: int) -> None:
        """A text of a rule has at most 512 characters, code points after its escapes (§4.1, size)."""
        if text is not None and len(text) > MAX_TEXT:
            self.too_large(f"a text of a rule (by, otherwise) of {len(text)} characters, over {MAX_TEXT}", pos)

    # ── step 4: intervals (§6.5) ──

    def intervals(self) -> None:
        """The first expression of the definition that may not fit 64 bits, or range that is empty, is an error."""
        for reason, pos in self.operations.problems:
            self.invalid(reason, pos)

    # ── step 5: patterns ──

    def automaton(self, p: Pattern) -> tuple[Automaton, int]:
        """The automaton of a use, once it is known to be unambiguous, and its width."""
        try:
            a = build(p, self.lookup, self.cost.step)
            return a, width(a, self.cost.step) if (named := self.alone(p)) is None else named.width
        except Ambiguous as e:
            self.invalid(f"the pattern is ambiguous: {e}", p.pos)

    def width(self, p: Pattern) -> int:
        """The width of a named pattern's body, once it is known to be unambiguous."""
        if (named := self.alone(p)) is not None:
            return named.width
        try:
            return width(build(p, self.lookup, self.cost.step, tagged=False), self.cost.step)
        except Ambiguous as e:
            self.invalid(f"the pattern is ambiguous: {e}", p.pos)

    def alone(self, p: Pattern) -> _Named | None:
        """The named pattern that `p` is and nothing more: it was checked where it is defined."""
        while isinstance(p, PGroup):
            p = p.inner
        return self.patterns.get(p.name) if isinstance(p, PName) else None

    # ── definitions ──

    def name_once(self, name: str, pos: int) -> None:
        if name in self.defined:
            self.invalid(
                f"{quote(name)} is defined twice (character sets, patterns and functions share one namespace)",
                pos,
            )
        self.defined.add(name)

    def chars_def(self, d: CharsDef) -> None:
        self.name_once(d.name, d.pos)
        before = self.cost.entries
        sets: list[Ranges] = []
        for item in d.items:
            match item:
                case CStr(text, pos):
                    if len(text) != 1:
                        self.invalid(f'an item of a character set is one character, and "{quote(text)}" is not', pos)
                    self.pay(1, d.pos)
                    sets.append(((ord(text), ord(text)),))
                case CRange(lo, hi, pos):
                    if (why := range_problem(lo, hi)) is not None:
                        self.invalid(f'"{quote(lo)}".."{quote(hi)}": {why}', pos)
                    self.pay(1, d.pos)
                    sets.append(((ord(lo), ord(hi)),))
                case CName(name, pos):
                    if (r := self.charset(name)) is None:
                        self.invalid(f"{quote(name)} is not a character set defined before", pos)
                    self.pay(len(r), d.pos)
                    sets.append(r)
        runs = self.cost.entries - before
        self.cost.step(runs * runs.bit_length())
        self.chars[d.name] = union(*sets)

    def fn_def(self, d: FnDef) -> None:
        self.name_once(d.name, d.pos)
        seen: set[str] = set()
        for p, pos in d.params:
            if p in seen:
                self.invalid(f"the parameter {quote(p)} appears twice", pos)
            seen.add(p)
        fn = Function(d.name, tuple(p for p, _ in d.params), d.body, d.pos, nodes(d.body))
        check_body(fn, self.functions, self.invalid)
        self.functions[d.name] = fn

    def pattern_def(self, d: PatternDef) -> None:
        # 1. Its name.
        self.name_once(d.name, d.pos)
        # 2. Scope and kinds.
        self.check_conditions(d.conds, {c.node.name: _capture_var(c) for c in self.scope(d.body, {})}, named=True)
        # 3. Size, as if used alone.
        before = self.cost.entries
        tally = _Tally(operations=1 if d.conds else 0)
        use = self.size(d.body, d.pos, tally, 0)
        env = {c.name: x for c, x in use.captures}
        calls: dict[tuple[object, ...], Op] = {}
        conditions: list[Condition] = []
        for c in d.conds:
            assert isinstance(c, ExprCond)
            conditions.append(Condition(self.expression(c, env, calls), c.otherwise))
            self.text_size(c.otherwise, c.pos)
        found = tally.need([c.root for c in conditions])
        self.cost.step(len(found))
        entries = self.cost.entries - before - use.measures.nodes
        # 4. Intervals.
        self.intervals()
        # 5. Ambiguity.
        wide = self.width(d.body)
        own = _len_bounds(d.conds).get(d.body.name) if isinstance(d.body, PCapture) else None
        m = use.measures
        measures = replace(m, tags=m.tags or bool(d.conds), bound=_min(m.bound, own))
        self.rules.uses.append(Use(d.name, True, 0, m, wide))
        reads = tuple(i for i, (_, x) in enumerate(use.captures) if x in found)
        places = {use.captures[i][1]: place for place, i in enumerate(reads)}
        only = self.alone(d.body)
        self.patterns[d.name] = _Named(
            only.expansion if only is not None and only.conditions is None else d.body,
            measures,
            entries,
            tally,
            wide,
            Conditions((conditions,), places) if conditions else None,
            reads,
        )

    def type_def(self, t: TypeInfo) -> None:
        rule = t.rule
        if t.duplicate:
            self.invalid(f"type {quote(t.name)} is defined twice", t.pos)
        if rule is None:
            return
        # 1. Place.
        binds = self.place(t, rule)
        # 2. Scope and kinds.
        self.text_kinds(rule.by, rule.pos)
        for c in rule.clauses:
            if isinstance(c, TagClause):
                self.scope(c.pattern, {})
                self.text_kinds(c.otherwise, c.pos)
            else:
                self.check_conditions(c.conds, {n: Var(b.kind) for n, b in binds[c].names.items()}, named=False)
        # 3. Size.
        self.text_size(rule.by, rule.pos)
        clauses = [
            _TagRule(self, t, c) if isinstance(c, TagClause) else _CaseRule(self, c, binds[c]) for c in rule.clauses
        ]
        # 4. Intervals.
        self.intervals()
        # 5. Patterns.
        first = 0
        for clause in clauses:
            clause.patterns(t, first)
            first += len(clause.uses)
        # 6. The steps that each clause takes for each character.
        for clause in clauses:
            clause.check_steps(t)
        # 7. Examples.
        self.cost.step(len(rule.examples))  # decoding one has a meter of its own
        for e in rule.examples:
            if (why := t.decode(e.value)) is not None:
                self.invalid(f"the example is no value of {quote(t.name)}'s shape: {why}", e.pos)
        self.rules.operations[t.id] = max(clause.tally.total for clause in clauses)
        tag_clause = next((c.compiled() for c in clauses if isinstance(c, _TagRule)), None)
        cases = {c.clause.binder.tag: c.compiled() for c in clauses if isinstance(c, _CaseRule)}
        self.rules.compiled.append(CompiledRule(t.id, tag_clause, cases))

    def place(self, t: TypeInfo, rule: Rule) -> dict[CaseClause, _Binders]:
        """Step 1 of a type with a rule (§8.2): the names that each case clause binds."""
        if t.undefined is not None:
            self.invalid(f"{quote(t.name)}'s shape reaches {quote(t.undefined)}, which this file doesn't define", t.pos)
        if not t.direct_variant:
            self.invalid(
                "a rule stands only on a variant written directly as the type's definition"
                "; put it on a type of its own, such as `type Email = closed < Email String >`",
                rule.pos,
            )
        if t.params:
            self.invalid("a rule can't stand on a type with parameters", rule.pos)
        if not rule.clauses:
            self.invalid("by without any clause: a rule has clauses", rule.pos)
        if not any(e.ok for e in rule.examples):
            self.invalid("a rule has at least one ok example", rule.pos)
        if all(e.ok for e in rule.examples):
            self.invalid("a rule has at least one bad example", rule.pos)
        seen: set[str | None] = set()
        binds: dict[CaseClause, _Binders] = {}
        for c in rule.clauses:
            tag = c.binder.tag if isinstance(c, CaseClause) else None
            if tag in seen:
                what = "a type has at most one tag clause" if tag is None else f"a second clause for {quote(tag)}"
                self.invalid(what, c.pos)
            seen.add(tag)
            if isinstance(c, CaseClause):
                if c.binder.tag not in t.own_tags:
                    self.invalid(f"{quote(t.name)} has no case {quote(c.binder.tag)} written in it", c.binder.pos)
                if (shape := t.cases.get(c.binder.tag)) is None:
                    # Its shape wasn't built: a batch runner goes on after an error of core §14 (Appendix A).
                    self.invalid(f"the shape of {quote(t.name)} is not known (the schema has an error)", c.binder.pos)
                binds[c] = self.binder(c.binder, shape)
        if None in seen:
            for c in binds:
                if t.cases[c.binder.tag].args is not None:
                    self.invalid(
                        f"beside a tag clause, which refuses every case with a payload, the clause of"
                        f" {quote(c.binder.tag)} is never reached",
                        c.pos,
                    )
        return binds

    def binder(self, b: Binder, case: CaseShape) -> _Binders:
        """Checks that a binder fits its case (§4.2); gives what its names are bound to."""
        out = _Binders()
        # Each frame a binder's arguments, which payload they are, where that is, and the types taken apart so far.
        stack: list[tuple[Iterator[tuple[int, tuple[Sub, Arg]]], int, Path, tuple[str, ...]]] = [
            (enumerate(self.arguments(b, case)), 0, (), ())
        ]
        while stack:
            rest, payload, path, through = stack[-1]
            if (item := next(rest, None)) is None:
                stack.pop()
                continue
            i, (sub, arg) = item
            match sub:
                case Skip():
                    pass
                case BindName(name, pos):
                    kind = binder_kind(arg.type) if arg.type is not None else None
                    if kind is None or arg.type is None:
                        self.invalid(
                            f"{quote(name)} names an argument that can only be skipped (_): only String, Bytes, the"
                            " prelude's number types, arrays and maps take a name",
                            pos,
                        )
                    if name in out.names:
                        self.invalid(f"the binder binds {quote(name)} twice", pos)
                    interval, reads = INTEGER_TYPES.get(arg.type), _READS.get(arg.type)
                    out.names[name] = _Bound(kind, interval, reads, payload, i, (*path, i), through)
                case Binder():
                    single = arg.single() if arg.single is not None else None
                    if single is None or single[1] != sub.tag:
                        self.invalid(
                            f"the nested binder {quote(sub.tag)} needs a type defined directly as a closed variant"
                            f" with exactly one case, {quote(sub.tag)}",
                            sub.pos,
                        )
                    out.payloads.append((payload, i))
                    inner = self.arguments(sub, single[2])
                    stack.append((enumerate(inner), len(out.payloads), (*path, i), (*through, single[0])))
        return out

    def arguments(self, b: Binder, shape: CaseShape) -> list[tuple[Sub, Arg]]:
        """Each `sub` of a binder with the argument it is for."""
        subs, args = b.subs, shape.args
        if subs is None or args is None:
            if (subs is None) != (args is None):
                want = "no payload" if args is None else f"{len(args)} argument(s)"
                self.invalid(f"the binder {quote(b.tag)} doesn't fit its case: it has {want}", b.pos)
            return []
        if len(subs) != len(args):
            self.invalid(
                f"the binder {quote(b.tag)} has {len(subs)} names, and its case {len(args)} argument(s)", b.pos
            )
        return list(zip(subs, args, strict=True))

    # ── compiling ──

    def compiled(self, use: _Is, automaton: Automaton, read: Container[Op], bound: int | None) -> _Compiled:
        """A use ready to check texts, with the tag of each of its captures that is in `read`."""
        scopes: dict[int, list[int]] = {}
        owners: dict[int, _Named] = {}
        for i, tag in enumerate(automaton.tags):
            if tag.capture is not None:
                scopes.setdefault(tag.scope, []).append(i)
            elif tag.pattern is not None:
                owners[tag.own_scope] = self.patterns[tag.pattern]
        own = [(tag, x) for tag, (_, x) in zip(scopes.get(0, ()), use.captures, strict=True) if x in read]
        needed_tags = {tag for tag, _ in own}
        captured: dict[int, list[tuple[int, int]]] = {}
        for scope, named in owners.items():
            captured[scope] = [(scopes[scope][i], place) for place, i in enumerate(named.reads)]
            needed_tags.update(tag for tag, _ in captured[scope])
        checks = [
            TagCheck(self.ranges.get(tag.capture), i in needed_tags)
            if tag.capture is not None
            else TagCheck(conditions=owners[tag.own_scope].conditions, captures=captured[tag.own_scope])
            for i, tag in enumerate(automaton.tags)
        ]
        m = use.measures
        return CompiledPattern(automaton, checks, bound, 32 * m.nodes + m.pairs), own


_Compiled: TypeAlias = tuple[CompiledPattern, list[tuple[int, Op]]]


def _capture_var(c: _Capture) -> Var:
    return Var(INT if c.node.lo is not None else TEXT, capture=True, absent=c.absent)


class _TagRule:
    """A tag clause, from its size on (§8.2)."""

    def __init__(self, loader: _Loader, t: TypeInfo, c: TagClause) -> None:
        self.loader = loader
        self.clause = c
        self.tally = _Tally(operations=1)
        self.uses = [loader.size(c.pattern, c.pos, self.tally, 0)]
        loader.text_size(c.otherwise, c.pos)
        if self.tally.total > MAX_TAG_OPERATIONS:
            loader.too_large(
                _too_many_operations(f"the tag clause of {quote(t.name)}", self.tally, MAX_TAG_OPERATIONS), c.pos
            )

    def patterns(self, t: TypeInfo, first: int) -> None:
        loader, c, use = self.loader, self.clause, self.uses[0]
        self.automaton, wide = loader.automaton(c.pattern)
        if (why := tag_problem(self.automaton)) is not None:
            loader.invalid(f"a tag clause's pattern accepts only tags: {why}", c.pos)
        self.steps = 2 * wide + self.tally.steps.get(0, 0)
        loader.rules.uses.append(Use(t.id, False, first, use.measures, wide))

    def check_steps(self, t: TypeInfo) -> None:
        if self.steps > MAX_STEPS:
            takes = f"the tag clause of {quote(t.name)} takes"
            self.loader.too_large(_too_many_steps(takes, self.steps, "the tag"), self.clause.pos)
        self.loader.rules.tag_steps[t.id] = self.steps

    def compiled(self) -> CompiledTagClause:
        pattern, _ = self.loader.compiled(self.uses[0], self.automaton, (), None)
        return CompiledTagClause(pattern, self.clause.otherwise, self.tally.total, self.steps)


class _CaseRule:
    """A case clause, from its size on (§8.2)."""

    def __init__(self, loader: _Loader, c: CaseClause, binders: _Binders) -> None:
        self.loader = loader
        self.clause = c
        self.binders = binders
        self.names = list(binders.names)
        """The names bound, each argument by its number."""
        self.arguments: list[Op] = []
        for i, b in enumerate(binders.names.values()):
            source = Input(i, b.reads)
            self.arguments.append(Op("input", (), source, b.interval, source if b.reads else None))
        self.tally = _Tally(operations=len(binders.payloads))
        self.uses: list[_Is] = []
        self.conditions: list[Condition] = []
        self.size()

    def size(self) -> None:
        loader, c, tally = self.loader, self.clause, self.tally
        env = dict(zip(self.names, self.arguments, strict=True))
        self.number = {name: i for i, name in enumerate(self.names)}
        floats = {n: env[n] for n, b in self.binders.names.items() if b.kind in ("num:Float32", "num:Float64")}
        calls: dict[tuple[object, ...], Op] = {}
        for cond in c.conds:
            if isinstance(cond, IsCond):
                loader.pay(1, cond.pos)
                tally.operations += 1
                use = loader.size(cond.pattern, cond.pos, tally, self.number[cond.name])
                self.uses.append(use)
                env.update((capture.name, x) for capture, x in use.captures)
            else:
                root = loader.expression(cond, env, calls)
                written = tuple(floats[n] for n in sorted(names(cond.expr) & floats.keys())) if floats else ()
                tally.operations += len(written)
                self.conditions.append(Condition(root, cond.otherwise, written))
            loader.text_size(cond.otherwise, cond.pos)
        self.found = tally.need([x.root for x in self.conditions])
        loader.cost.step(len(self.found))
        """The operations of its expressions, and what they read."""
        for x in self.conditions:
            self.found.update(dict.fromkeys(x.floats))
        if tally.total > MAX_CASE_OPERATIONS:
            loader.too_large(
                _too_many_operations(f"the clause of {quote(c.binder.tag)}", tally, MAX_CASE_OPERATIONS), c.pos
            )

    def patterns(self, t: TypeInfo, first: int) -> None:
        loader, c = self.loader, self.clause
        steps = self.steps = dict(self.tally.steps)
        self.automata: list[Automaton] = []
        ises = (cond for cond in c.conds if isinstance(cond, IsCond))
        for k, (cond, use) in enumerate(zip(ises, self.uses, strict=True), first):
            automaton, wide = loader.automaton(cond.pattern)
            self.automata.append(automaton)
            argument = self.number[cond.name]
            steps[argument] = steps.get(argument, 0) + 2 * wide
            loader.rules.uses.append(Use(t.id, False, k, use.measures, wide))

    def check_steps(self, t: TypeInfo) -> None:
        loader, c = self.loader, self.clause
        for argument, n in sorted(self.steps.items()):
            name = self.names[argument]
            if n > MAX_STEPS:
                loader.too_large(_too_many_steps(f"the clause of {quote(c.binder.tag)} takes", n), c.pos)
            b = self.binders.names[name]
            loader.rules.own_steps[t.id, b.path] = n
            loader.rules.readers.append(_Reader(t.id, c.binder.tag, b.path, b.through, c.pos, n))

    def compiled(self) -> CompiledClause | str | None:
        loader, c = self.loader, self.clause
        if c.binder.subs is None:
            return next((x.otherwise or DOES_NOT_HOLD for x in self.conditions if not x.root.constant), None)
        texts = {self.number[cond.name] for cond in c.conds if isinstance(cond, IsCond)}
        read = [i for i, x in enumerate(self.arguments) if i in texts or x in self.found]
        places = {self.arguments[i]: place for place, i in enumerate(read)}
        payloads, reads = self.reached(read)
        bounds = _len_bounds(c.conds)
        steps: list[IsStep | int] = []
        blocks: list[list[Condition]] = []
        ises, expressions = iter(zip(self.uses, self.automata, strict=True)), iter(self.conditions)
        for cond in c.conds:
            if isinstance(cond, IsCond):
                use, automaton = next(ises)
                own = bounds.get(cond.pattern.name) if isinstance(cond.pattern, PCapture) else None
                pattern, captured = loader.compiled(use, automaton, self.found, _min(use.measures.bound, own))
                placed = [(tag, places.setdefault(x, len(places))) for tag, x in captured]
                text = places[self.arguments[self.number[cond.name]]]
                steps.append(IsStep(text, pattern, cond.otherwise, placed))
            else:
                if not steps or isinstance(steps[-1], IsStep):
                    steps.append(len(blocks))
                    blocks.append([])
                blocks[-1].append(next(expressions))
        return CompiledClause(self.tally.total, payloads, reads, steps, Conditions(blocks, places))

    def reached(self, arguments: Sequence[int]) -> tuple[list[tuple[int, int]], list[Read]]:
        """The payloads that the arguments read are in, each after the one it is in, and the arguments."""
        every = self.binders.payloads
        read = [(i, self.binders.names[self.names[i]]) for i in arguments]
        wanted = {0}
        for _, b in read:
            payload = b.payload
            while payload not in wanted:
                wanted.add(payload)
                payload = every[payload - 1][0]
        number = {payload: i for i, payload in enumerate(sorted(wanted))}
        payloads = [(number[every[p - 1][0]], every[p - 1][1]) for p in sorted(wanted) if p]
        return payloads, [
            Read(number[b.payload], b.index, b.kind == "num:Decimal", self.steps.get(i, 0)) for i, b in read
        ]


# ── names that are syntax errors (§3.1) ────────────────────────


def _bound_names(d: Definition) -> list[tuple[str, int]]:
    """The capture, parameter and binder names of a definition, in source order."""
    out: list[tuple[str, int]] = []

    def pattern(p: Pattern) -> Step[None]:
        match p:
            case PCapture(name, inner, _, _, pos):
                out.append((name, pos))
                yield pattern(inner)
            case PGroup(inner) | PRep(inner):
                yield pattern(inner)
            case PSeq(items) | PAlt(items):
                for item in items:
                    if not isinstance(item, PLit):  # a literal binds no name: no step for it
                        yield pattern(item)
            case _:
                pass

    def conds(cs: Sequence[Cond]) -> None:
        for c in cs:
            if isinstance(c, IsCond):
                run(pattern(c.pattern))

    def binder(b: Binder) -> None:
        stack: list[Sub] = [b]
        while stack:
            x = stack.pop()
            if isinstance(x, BindName):
                out.append((x.name, x.pos))
            elif isinstance(x, Binder):
                stack.extend(reversed(x.subs or ()))

    match d:
        case FnDef(params=params):
            out += params
        case PatternDef(body=body, conds=cs):
            run(pattern(body))
            conds(cs)
        case TypeInfo(rule=Rule(clauses=clauses)):
            for c in clauses:
                if isinstance(c, TagClause):
                    run(pattern(c.pattern))
                else:
                    binder(c.binder)
                    conds(c.conds)
        case _:
            pass
    return out


def load_rules(definitions: Sequence[Definition], fail: Fail, cost: LoadCost) -> FileRules:
    """Checks the rules of one schema file (§8) and compiles them. Raises at the first error.

    `cost` is the schema's load cost so far, which this file's rules add to."""
    defined = {d.name for d in definitions if isinstance(d, CharsDef | PatternDef | FnDef)}
    for d in definitions:
        for name, pos in _bound_names(d) if defined else ():
            if name in defined:
                fail(
                    "schema-syntax",
                    f"{quote(name)} is the name of a character set, pattern or function of this file, so it can't name"
                    " a capture, a parameter or a binder's argument",
                    pos,
                )
    cost.fail = fail
    loader = _Loader(fail, cost)
    for d in definitions:
        cost.pos = d.pos
        cost.step(1)
        if not isinstance(d, TypeInfo):
            cost.turn(id(d), d.name)
        elif d.rule is not None:
            cost.turn(d.id, d.name, d.paid)
        match d:
            case CharsDef():
                loader.chars_def(d)
            case FnDef():
                loader.fn_def(d)
            case PatternDef():
                loader.pattern_def(d)
            case TypeInfo():
                loader.type_def(d)
    for fn in loader.functions.values():
        if not fn.used:
            loader.invalid(f"the function {quote(fn.name)} is called by no definition of the file", fn.pos)
    return loader.rules
