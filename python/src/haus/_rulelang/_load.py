# mypy: disable-error-code="no-any-return"
# (A trampolined step gets its sub-steps' results as Any: `_trampoline`.)
"""Loading a schema file's rules (rules.md §8): the checks in their order, then the compiled rules.

`load_rules` gets the file's definitions in source order — the rule language's own (`chars`,
`pattern`, `fn`) and the types, each with what the schema checker resolved about its shape — and
checks them as §8.1 orders: the names that are syntax errors, then each definition, step by step,
then the functions no definition calls. The first error raises; otherwise it gives each type's
compiled rule.
"""

from __future__ import annotations

import re
from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass, field
from typing import Never

from .._error_codes import ErrorCode
from .._scan import quote_for_message as quote
from .._value import Value
from ._automaton import Ambiguous, Automaton, Lookup, Matcher, ambiguity, build, tag_problem
from ._charset import BUILTIN, Ranges, range_problem, union
from ._expr import (
    INT,
    INTEGER_TYPES,
    TEXT,
    Function,
    Intervals,
    Kinds,
    Program,
    Var,
    binder_kind,
    check_body,
    children,
    compile_expr,
    depth_form,
    evaluate,
    node_form,
    program,
)
from ._measure import Measures, captures, counts, measure, runs
from ._runtime import CompiledClause, CompiledPattern, CompiledRule, ExprStep, IsStep, TagCheck
from ._syntax import (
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
    TagClause,
)
from ._trampoline import Step, run

MAX_POSITIONS = 1024
MAX_TAGGED_POSITIONS = 256
MAX_COUNT = 255
MAX_PATTERN_NODES = 65_536
MAX_CAPTURES = 32
MAX_DIGITS = 18
MAX_CONDITION_NODES = 4096
MAX_DEPTH = 128
MAX_EXAMPLES = 64
MAX_FN_PARAMS = 32
MAX_IS_PER_CLAUSE = 256
MAX_CHARS_RUNS = 4096


def _binder_depth(b: Binder) -> int:
    best = 0
    stack: list[tuple[Binder, int]] = [(b, 0)]
    while stack:
        node, d = stack.pop()
        if d > best:
            best = d
        if node.subs is not None:
            for sub in node.subs:
                if isinstance(sub, Binder):
                    stack.append((sub, d + 1))
    return best


MAX_LOAD_COST = 1 << 24
"""The load cost of one schema's patterns (§7.8): the sum of N + P * (P + R) over the uses of every file it loads."""
MAX_TEXT = 512
"""The characters of a text (`by`, `otherwise`), code points after escapes (§4.1)."""
_NOT_IN_TEXT = re.compile(
    "["
    + "".join(f"{chr(lo)}-{chr(hi)}" for lo, hi in ((0, 0x1F), (0x7F, 0x9F), (0x202A, 0x202E), (0x2066, 0x2069)))
    + f"{chr(0x2028)}{chr(0x2029)}]"
)
"""What a text may not hold after its escapes (§4.1): controls (C0, DEL, C1), bidirectional controls, U+2028 and
U+2029."""


# ── what the schema checker says about a type ──────────────────


@dataclass(frozen=True, slots=True)
class Arg:
    """An argument of a case: what a binder may do with it (§4.2)."""

    type: str | None
    """The prelude type a name may be bound to (`String`, `Bytes`, a number type), as written; None: only `_`."""
    single: Callable[[], tuple[str, CaseShape] | None] | None = None
    """For a type name defined directly as a closed variant with exactly one case: that case."""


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
    """Every case, spreads resolved."""
    decode: Callable[[Value], str | None]
    """Decodes an example with the type's shape, without rules: None, or why it is no value of it (§4.4)."""
    duplicate: bool = False
    """A type defined twice, in a batch runner (Appendix A): `rule-invalid` there."""
    undefined: str | None = None
    """A type its shape names that the file doesn't define, in a batch runner (Appendix A): `rule-invalid` for a type
    with a rule."""


Definition = RuleDef | TypeInfo

Fail = Callable[[ErrorCode, str, int], Never]


@dataclass(slots=True)
class LoadBudget:
    """The load cost of a schema's patterns so far (§7.8): one budget, shared by every file a compile loads (the
    entry file, the files it imports, the standard modules and the packages it reaches, each file once)."""

    spent: int = 0

    def add(self, cost: int) -> bool:
        """Adds a use's cost, saturating just above the budget; whether the sum is now above it."""
        self.spent = min(self.spent + cost, MAX_LOAD_COST + 1)
        return self.spent > MAX_LOAD_COST


# ── the file's definitions as they are checked ─────────────────


@dataclass(slots=True, eq=False)
class _Named:
    """A named pattern, checked."""

    definition: PatternDef
    measures: Measures
    """Its body's sizes, with its bound lowered by its own `len` bound."""
    conds: bool
    tagged: bool
    """It has captures or conditions, also through the named patterns it uses: never in a repetition (§5.4)."""
    condition_nodes: int
    runs: int
    """Its body's runs (§7.8's R), named patterns inlined."""
    code: list[tuple[Program, str | None]] = field(default_factory=list)  # pyright: ignore


@dataclass(frozen=True, slots=True)
class _Capture:
    node: PCapture
    absent: bool


def _len_bound(conds: Sequence[Cond], capture: str) -> int | None:
    """The smallest `len(c) <= n` among `conds`, written exactly so, as a whole condition (§9.2)."""
    bounds = [
        c.expr.right.value
        for c in conds
        if isinstance(c, ExprCond)
        and isinstance(c.expr, Cmp)
        and c.expr.op == "<="
        and isinstance(c.expr.left, Call)
        and c.expr.left.name == "len"
        and len(c.expr.left.args) == 1
        and isinstance(c.expr.left.args[0], Name)
        and c.expr.left.args[0].name == capture
        and isinstance(c.expr.right, Num)
    ]
    return min(bounds, default=None)


def _min(a: int | None, b: int | None) -> int | None:
    return b if a is None else a if b is None else min(a, b)


class _Loader:
    def __init__(self, fail: Fail, budget: LoadBudget) -> None:
        self.fail = fail
        self.chars: dict[str, Ranges] = {}
        self.patterns: dict[str, _Named] = {}
        self.functions: dict[str, Function] = {}
        self.defined: set[str] = set()
        self.ranges: dict[PCapture, tuple[int, int]] = {}
        """Each integer capture's range, once evaluated (step 4)."""
        self.cond_captures: dict[IsCond, list[_Capture]] = {}
        self.kinds = Kinds(self.functions, self.invalid)
        self.intervals = Intervals(self.functions, self.invalid)
        self.budget = budget
        """The schema's load cost so far (§7.8)."""
        self.measured: dict[int, Measures] = {}
        """The sizes of each pattern measured in the size step, by its id: compiling it needs them again."""

    def invalid(self, reason: str, pos: int) -> Never:
        self.fail("rule-invalid", reason, pos)

    def too_large(self, reason: str, pos: int) -> Never:
        self.fail("rule-too-large", reason, pos)

    # ── lookups ──

    def charset(self, name: str) -> Ranges | None:
        return BUILTIN.get(name) or self.chars.get(name)

    def named(self, name: str) -> tuple[Pattern, bool]:
        p = self.patterns[name]
        return p.definition.body, p.conds

    def lookup(self) -> Lookup:
        return Lookup(self.charset, self.named)

    def depth(self, e: Expr) -> int:
        return depth_form(e, (), self.functions)[0]

    def measure(self, p: Pattern) -> Measures:
        return measure(p, self.charset, lambda n: (self.patterns[n].measures, self.patterns[n].conds), self.depth)

    # ── step 2: scope and kinds of a pattern (§5, §8.2) ──

    def scope(self, p: Pattern, names: set[str]) -> list[_Capture]:
        """Checks names, ranges, counts, captures and integer captures; gives the pattern's own captures."""
        found: list[_Capture] = []
        bound: set[str] = set()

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
                    if repeated and named.tagged:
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
                        m = self.measure(inner)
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

        def names(e: Expr) -> Step[None]:
            if isinstance(e, Name | Default):
                self.invalid("a capture range's end is a constant: no name may stand in it", e.pos)
            if isinstance(e, Call) and e.name == "has":
                self.invalid("a capture range's end is a constant: no has in it", e.pos)
            for x in children(e):
                yield names(x)

        run(names(e))
        if (k := self.kinds.kind_of(e, {})) != INT:
            self.invalid(f"a capture range's end is an integer, not {k}", e.pos)

    def text_kinds(self, text: str | None, pos: int) -> None:
        """A text of a rule, a `by` or an `otherwise` (§4.1): no control, bidirectional control, U+2028 or U+2029
        after its escapes (scope and kinds)."""
        if text is not None and (bad := _NOT_IN_TEXT.search(text)) is not None:
            self.invalid(f"a text of a rule (by, otherwise) holds U+{ord(bad[0]):04X}, a control character", pos)

    def text_size(self, text: str | None, pos: int) -> None:
        """A text of a rule has at most 512 characters, code points after its escapes (§4.1, size)."""
        if text is not None and len(text) > MAX_TEXT:
            self.too_large(f"a text of a rule (by, otherwise) of {len(text)} characters, over {MAX_TEXT}", pos)

    def check_conditions(self, conds: Sequence[Cond], env: dict[str, Var], *, named: bool) -> None:
        for c in conds:
            self.text_kinds(c.otherwise, c.pos)
            if isinstance(c, IsCond):
                if named:
                    self.invalid("a named pattern's conditions are expressions: no is in them", c.pos)
                v = env.get(c.name)
                if v is None or v.capture or v.kind != TEXT:
                    self.invalid(f"is applies to a binder name of a String, and {quote(c.name)} is none", c.pos)
                caps = self.cond_captures[c] = self.scope(c.pattern, set(env))
                for cap in caps:
                    env[cap.node.name] = self.capture_var(cap)
            else:
                self.kinds.check_cond(c.expr, env)

    def capture_var(self, cap: _Capture) -> Var:
        integer = cap.node.lo is not None
        return Var(INT if integer else TEXT, capture=True, absent=cap.absent, interval=self.ranges.get(cap.node))

    # ── step 3: sizes (§7) ──

    def limit_pattern(self, p: Pattern, pos: int, *, marker: bool = False) -> Measures:
        """The limits of §7.1 on a pattern: as an `is` (or, with `marker`, a named pattern at its definition)."""
        for rep in run(counts(p)):
            for c in (rep.n, rep.m):
                if c is not None and c > MAX_COUNT:
                    self.too_large(f"the count {c} is over {MAX_COUNT}", rep.pos)
        m = self.measured[id(p)] = self.measure(p)
        tagged = m.tags or marker
        limit = MAX_TAGGED_POSITIONS if tagged else MAX_POSITIONS
        if m.positions > limit:
            self.too_large(f"{m.positions} positions, over {limit}", pos)
        if m.nodes > MAX_PATTERN_NODES:
            self.too_large(f"{m.nodes} nodes, over {MAX_PATTERN_NODES}", pos)
        if m.captures + (1 if marker else 0) > MAX_CAPTURES:
            self.too_large(f"{m.captures + (1 if marker else 0)} captures, over {MAX_CAPTURES}", pos)
        for cap in run(captures(p)):
            if cap.lo is not None:
                longest = self.measure(cap.inner).longest
                if longest is None or longest > MAX_DIGITS:
                    shown = quote(cap.name)
                    self.too_large(f"the integer capture {shown} may have more than {MAX_DIGITS} digits", cap.pos)
        if m.depth > MAX_DEPTH:
            self.too_large(f"nested {m.depth} levels deep, over {MAX_DEPTH}", pos)
        # Each use adds its cost N + P * (P + R) to the schema's before its automaton is built (§7.8), saturating.
        r = runs(p, self.charset, lambda n: self.patterns[n].runs)
        if self.budget.add(m.nodes + m.positions * (m.positions + r)):
            self.too_large(f"the schema's patterns cost more than {MAX_LOAD_COST} to load (§7.8)", pos)
        return m

    def condition_nodes(self, p: Pattern) -> int:
        """The nodes of the conditions of the named patterns `p` uses and of its capture ranges' ends, each use
        counted (§7.4)."""

        def walk(p: Pattern) -> Step[int]:
            match p:
                case PName(name) if name in self.patterns:
                    return self.patterns[name].condition_nodes
                case PCapture(inner=inner, lo=lo, hi=hi):
                    ends = sum(self.nodes(e) for e in (lo, hi) if e is not None)
                    return ends + (yield walk(inner))
                case PGroup(inner) | PRep(inner):
                    return (yield walk(inner))
                case PSeq(items) | PAlt(items):
                    total = 0
                    for item in items:
                        if not isinstance(item, PLit):  # a literal has none: no step for it
                            total += yield walk(item)
                    return total
                case _:
                    return 0

        return run(walk(p))

    def nodes(self, e: Expr) -> int:
        return node_form(e, (), self.functions)[0]

    def limit_expr(self, e: Expr) -> int:
        if (d := self.depth(e)) > MAX_DEPTH:
            self.too_large(f"nested {d} levels deep, over {MAX_DEPTH}", e.pos)
        return self.nodes(e)

    # ── step 4: intervals (§6.5) ──

    def evaluate_ranges(self, p: Pattern) -> None:
        for cap in run(captures(p)):
            if cap.lo is None or cap.hi is None:
                continue
            ends: list[int] = []
            for end in (cap.lo, cap.hi):
                self.intervals.check(end, {})
                ends.append(evaluate(compile_expr(end, self.functions), {}))
            if ends[0] > ends[1]:
                self.invalid(f"the range {ends[0]}..{ends[1]} of the capture {quote(cap.name)} is empty", cap.pos)
            self.ranges[cap] = (ends[0], ends[1])

    def interval_conditions(self, conds: Sequence[Cond], env: dict[str, Var]) -> None:
        for c in conds:
            if isinstance(c, IsCond):
                self.evaluate_ranges(c.pattern)
                for cap in self.cond_captures[c]:
                    env[cap.node.name] = self.capture_var(cap)
            else:
                self.intervals.check(c.expr, env)

    # ── step 5: patterns ──

    def automaton(self, p: Pattern) -> Automaton:
        try:
            a = build(p, self.lookup())
        except Ambiguous as e:
            self.invalid(f"the pattern is ambiguous: {e}", p.pos)
        if not self.checked(p) and (text := ambiguity(a)) is not None:
            self.invalid(f"the pattern is ambiguous: the text '{quote(text)}' has two readings", p.pos)
        return a

    def checked(self, p: Pattern) -> bool:
        """Whether `p` is a named pattern alone, checked where it is defined: its body, in a tag
        if it has conditions, has the readings of the body, one each."""
        while isinstance(p, PGroup):
            p = p.inner
        return isinstance(p, PName) and p.name in self.patterns

    # ── compiling ──

    def compile_pattern(self, p: Pattern, a: Automaton, bound: int | None) -> CompiledPattern:
        checks: list[TagCheck] = []
        scopes: dict[int, list[tuple[str, int]]] = {}
        for i, tag in enumerate(a.tags):
            if tag.capture is not None:
                scopes.setdefault(tag.scope, []).append((tag.capture.name, i))
                checks.append(TagCheck(tag.capture.name, self.ranges.get(tag.capture)))
            else:
                assert tag.pattern is not None
                checks.append(TagCheck(None, None, self.patterns[tag.pattern].code, tag.own_scope))
        del p
        return CompiledPattern(Matcher(a), checks, scopes, bound)

    def compile_conditions(self, conds: Sequence[Cond]) -> list[tuple[Program, str | None]]:
        out: list[tuple[Program, str | None]] = []
        for c in conds:
            assert isinstance(c, ExprCond)
            out.append((program(compile_expr(c.expr, self.functions)), c.otherwise))
        return out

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
        sets: list[Ranges] = []
        runs = 0
        for item in d.items:
            match item:
                case CStr(text, pos):
                    if len(text) != 1:
                        self.invalid(f'an item of a character set is one character, and "{quote(text)}" is not', pos)
                    runs += 1
                    if runs > MAX_CHARS_RUNS:
                        self.too_large(f"chars {quote(d.name)} expands to more than {MAX_CHARS_RUNS} runs", d.pos)
                    sets.append(((ord(text), ord(text)),))
                case CRange(lo, hi, pos):
                    if (why := range_problem(lo, hi)) is not None:
                        self.invalid(f'"{quote(lo)}".."{quote(hi)}": {why}', pos)
                    runs += 1
                    if runs > MAX_CHARS_RUNS:
                        self.too_large(f"chars {quote(d.name)} expands to more than {MAX_CHARS_RUNS} runs", d.pos)
                    sets.append(((ord(lo), ord(hi)),))
                case CName(name, pos):
                    if (r := self.charset(name)) is None:
                        self.invalid(f"{quote(name)} is not a character set defined before", pos)
                    runs += len(r)
                    if runs > MAX_CHARS_RUNS:
                        self.too_large(f"chars {quote(d.name)} expands to more than {MAX_CHARS_RUNS} runs", d.pos)
                    sets.append(r)
        self.chars[d.name] = union(*sets)

    def fn_def(self, d: FnDef) -> None:
        self.name_once(d.name, d.pos)
        seen: set[str] = set()
        for p, pos in d.params:
            if p in seen:
                self.invalid(f"the parameter {quote(p)} appears twice", pos)
            seen.add(p)
        fn = Function(d.name, tuple(p for p, _ in d.params), d.body, d.pos)
        check_body(fn, self.functions, self.invalid)
        if len(d.params) > MAX_FN_PARAMS:
            self.too_large(f"fn {quote(d.name)} has more than {MAX_FN_PARAMS} parameters", d.pos)
        fn.nodes = node_form(d.body, fn.params, self.functions)
        fn.depth = depth_form(d.body, fn.params, self.functions)
        self.functions[d.name] = fn

    def pattern_def(self, d: PatternDef) -> None:
        # 1. Its name.
        self.name_once(d.name, d.pos)
        # 2. Scope and kinds.
        caps = self.scope(d.body, set())
        env = {c.node.name: self.capture_var(c) for c in caps}
        self.check_conditions(d.conds, env, named=True)
        # 3. Size, as if used alone.
        m = self.limit_pattern(d.body, d.pos, marker=bool(d.conds))
        own_nodes = 0
        for c in d.conds:
            assert isinstance(c, ExprCond)
            own_nodes += self.limit_expr(c.expr)
            self.text_size(c.otherwise, c.pos)
        total = own_nodes + self.condition_nodes(d.body)
        if total > MAX_CONDITION_NODES:
            self.too_large(f"its conditions have {total} nodes, over {MAX_CONDITION_NODES}", d.pos)
        # 4. Intervals.
        self.evaluate_ranges(d.body)
        env = {c.node.name: self.capture_var(c) for c in caps}
        for c in d.conds:
            assert isinstance(c, ExprCond)
            self.intervals.check(c.expr, env)
        # 5. Ambiguity.
        self.automaton(d.body)
        own = _len_bound(d.conds, d.body.name) if isinstance(d.body, PCapture) else None
        measures = Measures(
            m.positions, m.nodes, m.depth, m.captures, m.tags, m.longest, _min(m.bound, own), m.nullable, m.digits
        )
        body_runs = runs(d.body, self.charset, lambda n: self.patterns[n].runs)
        named = _Named(d, measures, bool(d.conds), m.tags or bool(d.conds), total, body_runs)
        self.patterns[d.name] = named
        named.code = self.compile_conditions(d.conds)

    def type_def(self, t: TypeInfo) -> CompiledRule | None:
        rule = t.rule
        # 1. Place.
        if t.duplicate:
            self.invalid(f"type {quote(t.name)} is defined twice", t.pos)
        if rule is None:
            return None
        if t.undefined is not None:
            self.invalid(f"{quote(t.name)}'s shape reaches {quote(t.undefined)}, which this file doesn't define", t.pos)
        clauses = rule.clauses
        if not t.direct_variant:
            self.invalid("a rule stands only on a variant written directly as the type's definition", rule.pos)
        if t.params:
            self.invalid("a rule can't stand on a type with parameters", rule.pos)
        if not clauses:
            self.invalid("by without any clause: a rule has clauses", rule.pos)
        if not any(e.ok for e in rule.examples):
            self.invalid("a rule has at least one ok example", rule.pos)
        if all(e.ok for e in rule.examples):
            self.invalid("a rule has at least one bad example", rule.pos)
        seen_tags: set[str] = set()
        tag_clause = False
        binds: dict[CaseClause, dict[str, tuple[Var, tuple[int, ...]]]] = {}
        for c in clauses:
            if isinstance(c, TagClause):
                if tag_clause:
                    self.invalid("a type has at most one tag clause", c.pos)
                tag_clause = True
                continue
            tag = c.binder.tag
            if tag not in t.own_tags:
                self.invalid(f"{quote(t.name)} has no case {quote(tag)} written in its variant", c.binder.pos)
            if tag in seen_tags:
                self.invalid(f"a second clause for the case {quote(tag)}", c.pos)
            seen_tags.add(tag)
            if (shape := t.cases.get(tag)) is None:
                # Its shape wasn't evaluated: a batch runner goes on after an error of core §14 (Appendix A).
                self.invalid(f"the shape of {quote(t.name)} is not known (the schema has an error)", c.binder.pos)
            binds[c] = self.binder(c.binder, shape)
        # 2. Scope and kinds.
        self.text_kinds(rule.by, rule.pos)
        for c in clauses:
            if isinstance(c, TagClause):
                self.scope(c.pattern, set())
                self.text_kinds(c.otherwise, c.pos)
            else:
                env = {name: v for name, (v, _) in binds[c].items()}
                self.check_conditions(c.conds, env, named=False)
        # 3. Size.
        self.text_size(rule.by, rule.pos)
        for c in clauses:
            if isinstance(c, TagClause):
                self.limit_pattern(c.pattern, c.pos)
                self.text_size(c.otherwise, c.pos)
                if (n := self.condition_nodes(c.pattern)) > MAX_CONDITION_NODES:
                    self.too_large(f"the tag clause has {n} condition nodes, over {MAX_CONDITION_NODES}", c.pos)
                continue
            if _binder_depth(c.binder) > MAX_DEPTH:
                self.too_large(f"binder nested deeper than {MAX_DEPTH} levels", c.binder.pos)
            total = 0
            is_count = 0
            for cond in c.conds:
                if isinstance(cond, IsCond):
                    is_count += 1
                    if is_count > MAX_IS_PER_CLAUSE:
                        self.too_large(f"more than {MAX_IS_PER_CLAUSE} 'is' conditions in one clause", cond.pos)
                    self.limit_pattern(cond.pattern, cond.pos)
                    total += self.condition_nodes(cond.pattern)
                else:
                    total += self.limit_expr(cond.expr)
                self.text_size(cond.otherwise, cond.pos)
            if total > MAX_CONDITION_NODES:
                self.too_large(f"the clause's conditions have {total} nodes, over {MAX_CONDITION_NODES}", c.pos)
        for ok in (True, False):
            if (n := sum(1 for e in rule.examples if e.ok == ok)) > MAX_EXAMPLES:
                self.too_large(f"{n} {'ok' if ok else 'bad'} examples, over {MAX_EXAMPLES}", rule.pos)
        # 4. Intervals.
        for c in clauses:
            if isinstance(c, TagClause):
                self.evaluate_ranges(c.pattern)
            else:
                env = {name: v for name, (v, _) in binds[c].items()}
                self.interval_conditions(c.conds, env)
        # 5. Patterns.
        automata: dict[Pattern, Automaton] = {}
        for c in clauses:
            if isinstance(c, TagClause):
                a = automata[c.pattern] = self.automaton(c.pattern)
                if (why := tag_problem(a)) is not None:
                    self.invalid(f"a tag clause's pattern accepts only tags: {why}", c.pos)
            else:
                for cond in c.conds:
                    if isinstance(cond, IsCond):
                        automata[cond.pattern] = self.automaton(cond.pattern)
        # 6. Examples.
        for e in rule.examples:
            if (why := t.decode(e.value)) is not None:
                self.invalid(f"the example is no value of {quote(t.name)}'s shape: {why}", e.pos)
        return self.compile_rule(t, binds, automata)

    def binder(self, b: Binder, case: CaseShape) -> dict[str, tuple[Var, tuple[int, ...]]]:
        """Checks that a binder fits its case (§4.2); gives each name's kind and path."""
        out: dict[str, tuple[Var, tuple[int, ...]]] = {}
        stack: list[tuple[Binder, CaseShape, tuple[int, ...]]] = [(b, case, ())]
        while stack:
            binder, shape, path = stack.pop(0)
            subs, args = binder.subs, shape.args
            if subs is None or args is None:
                if (subs is None) != (args is None):
                    want = "no payload" if args is None else f"{len(args)} argument(s)"
                    self.invalid(f"the binder {quote(binder.tag)} doesn't fit its case: it has {want}", binder.pos)
                continue
            if len(subs) != len(args):
                self.invalid(
                    f"the binder {quote(binder.tag)} has {len(subs)} names, and its case {len(args)} argument(s)",
                    binder.pos,
                )
            for i, (sub, arg) in enumerate(zip(subs, args, strict=True)):
                match sub:
                    case Skip():
                        pass
                    case BindName(name, pos):
                        kind = binder_kind(arg.type) if arg.type is not None else None
                        if kind is None:
                            self.invalid(
                                f"{quote(name)} names an argument that can only be skipped (_): only String, Bytes and"
                                " the prelude's number types take a name",
                                pos,
                            )
                        if name in out:
                            self.invalid(f"the binder binds {quote(name)} twice", pos)
                        assert arg.type is not None
                        out[name] = (Var(kind, interval=INTEGER_TYPES.get(arg.type)), (*path, i))
                    case Binder():
                        single = arg.single() if arg.single is not None else None
                        if single is None or single[0] != sub.tag:
                            self.invalid(
                                f"the nested binder {quote(sub.tag)} needs a type defined directly as a closed variant"
                                f" with exactly one case, {quote(sub.tag)}",
                                sub.pos,
                            )
                        stack.append((sub, single[1], (*path, i)))
        return out

    def compile_rule(
        self,
        t: TypeInfo,
        binds: Mapping[CaseClause, Mapping[str, tuple[Var, tuple[int, ...]]]],
        automata: Mapping[Pattern, Automaton],
    ) -> CompiledRule:
        assert t.rule is not None
        tag_clause: tuple[CompiledPattern, str | None] | None = None
        clauses: dict[str, CompiledClause] = {}
        for c in t.rule.clauses:
            if isinstance(c, TagClause):
                tag_clause = (self.compile_pattern(c.pattern, automata[c.pattern], None), c.otherwise)
                continue
            names = binds[c]
            floats = {n for n, (v, _) in names.items() if v.kind in ("num:Float32", "num:Float64")}
            steps: list[IsStep | ExprStep] = []
            for cond in c.conds:
                if isinstance(cond, IsCond):
                    m = self.measured.get(id(cond.pattern)) or self.measure(cond.pattern)
                    bound = m.bound
                    if isinstance(cond.pattern, PCapture):
                        bound = _min(bound, _len_bound(c.conds, cond.pattern.name))
                    pattern = self.compile_pattern(cond.pattern, automata[cond.pattern], bound)
                    steps.append(IsStep(cond.name, pattern, cond.otherwise))
                else:
                    written = tuple(sorted(n for n in _names(cond.expr) if n in floats))
                    steps.append(ExprStep(program(compile_expr(cond.expr, self.functions)), cond.otherwise, written))
            binders = tuple((n, path, v.kind == "num:Decimal") for n, (v, path) in names.items())
            clauses[c.binder.tag] = CompiledClause(binders, tuple(steps))
        return CompiledRule(t.id, tag_clause, clauses)


def _names(e: Expr) -> set[str]:
    """The names written in `e` (not inside function bodies)."""
    out: set[str] = set()
    stack = [e]
    while stack:
        x = stack.pop()
        if isinstance(x, Name):
            out.add(x.name)
        stack.extend(children(x))
    return out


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
        stack = [b]
        while stack:
            x = stack.pop(0)
            for sub in x.subs or ():
                if isinstance(sub, BindName):
                    out.append((sub.name, sub.pos))
                elif isinstance(sub, Binder):
                    stack.append(sub)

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


def load_rules(
    definitions: Sequence[Definition], fail: Fail, budget: LoadBudget | None = None
) -> dict[str, CompiledRule]:
    """Checks the rules of one schema file (§8) and compiles them, by type name. Raises at the first error.

    `budget` is the schema's load cost so far (§7.8), which this file's uses add to; a file alone has its own."""
    defined = {d.name for d in definitions if isinstance(d, CharsDef | PatternDef | FnDef)}
    for d in definitions:
        for name, pos in _bound_names(d):
            if name in defined:
                fail(
                    "schema-syntax",
                    f"{quote(name)} is the name of a character set, pattern or function of this file, so it can't name"
                    " a capture, a parameter or a binder's argument",
                    pos,
                )
    loader = _Loader(fail, budget if budget is not None else LoadBudget())
    rules: dict[str, CompiledRule] = {}
    for d in definitions:
        match d:
            case CharsDef():
                loader.chars_def(d)
            case FnDef():
                loader.fn_def(d)
            case PatternDef():
                loader.pattern_def(d)
            case TypeInfo():
                if (r := loader.type_def(d)) is not None:
                    rules[d.name] = r
    for fn in loader.functions.values():
        if not fn.used:
            loader.invalid(f"the function {quote(fn.name)} is called by no definition of the file", fn.pos)
    return rules
