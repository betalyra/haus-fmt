"""Checking a value with a loaded rule (rules.md §9): the order of checks, `s is p`, and the messages.

What a check needs beyond the loaded rule (a pattern's matcher, a clause's programs) is made the first time a value is
checked with it, and never changes afterwards.
"""

from __future__ import annotations

from collections.abc import Mapping, Sequence
from dataclasses import dataclass, field
from decimal import Decimal
from threading import Lock
from typing import TypeAlias
from uuid import UUID

from .._host import Tagged, Unknown
from ._automaton import Automaton, Matcher
from ._expr import ABSENT, Compiler, Instruction, Op, Program, Values, failure

DOES_NOT_MATCH = "does not match"
OUT_OF_RANGE = "a capture is out of its range"
DOES_NOT_HOLD = "a condition does not hold"


# ── programs ──────────────────────────────────────────────────


@dataclass(frozen=True, slots=True)
class Condition:
    """An expression that must hold."""

    root: Op
    otherwise: str | None
    floats: tuple[Op, ...] = ()
    """The float arguments written in the condition: a NaN fails it (§6.6)."""


@dataclass(slots=True)
class Conditions:
    """The conditions of a clause or a named pattern, whose programs share what they work out (§7.2)."""

    blocks: Sequence[Sequence[Condition]]
    """In source order; those with no `is` between them are one block, and one program."""
    places: Mapping[Op, int]
    """The place in the values of each argument and capture that they read."""
    made: tuple[Values, Sequence[Program]] | None = None

    def ready(self) -> tuple[Values, Sequence[Program]]:
        """The values that a check starts from, on a list of its own, and the program of each block on them."""
        if (made := self.made) is None:
            compiler = Compiler(self.places)
            programs: list[Program] = []
            for block in self.blocks:
                code: list[Instruction] = []
                checks = [(compiler.condition(c.root, c.floats, code), c.otherwise) for c in block]
                programs.append(Program(code, checks))
            made = self.made = compiler.values, programs
        values, programs_ = made
        return values.copy(), programs_


# ── patterns ──────────────────────────────────────────────────


@dataclass(frozen=True, slots=True)
class TagCheck:
    """What the post-order step checks for a tag of a pattern's expansion (§9.2): a capture's range, or the conditions
    of a use of a named pattern."""

    integer: tuple[int, int] | None = None
    """An integer capture's range."""
    read: bool = False
    """A text capture that a condition reads."""
    conditions: Conditions | None = None
    """Those of a named pattern."""
    captures: Sequence[tuple[int, int]] = ()
    """The tag of each capture its conditions read, and the capture's place in their values."""


_PlanStep: TypeAlias = tuple[int, int, int, TagCheck]
"""A step of the post-order checks (§9.2) of one reading: a tag, where its text starts and ends, and its check."""

_MEMO = 4096
"""The most readings a pattern keeps by their texts' classes before it starts again empty."""

_MISS = object()


class CompiledPattern:
    """A pattern of an `is` or a tag clause, ready to check texts.

    The automaton reads only the classes of a text's characters (`Matcher.key`), so texts with the same
    classes have the same reading: each pattern keeps the post-order steps of the readings of short ASCII
    texts by their classes (and that a text doesn't match), as a lazy DFA keeps rows, and as many as its load
    cost pays for (§9.6)."""

    __slots__ = ("automaton", "bound", "cost", "lock", "matcher", "memo", "tags")

    def __init__(self, automaton: Automaton, tags: Sequence[TagCheck], bound: int | None, cost: int) -> None:
        self.automaton = automaton
        self.matcher: Matcher | None = None
        self.tags = tags
        self.bound = bound
        """The bound N of length first (§9.2), or None."""
        self.cost = cost
        """What its use costs to load."""
        self.memo: dict[bytes, tuple[_PlanStep, ...] | None] = {}
        self.lock = Lock()

    def plan(self, text: str) -> tuple[_PlanStep, ...] | None:
        """The post-order steps of the reading of `text`, or None when it doesn't match."""
        if (matcher := self.matcher) is None:
            with self.lock:
                if (matcher := self.matcher) is None:
                    matcher = self.matcher = Matcher(self.automaton, self.cost)
        key = matcher.key(text)
        if key is not None and (known := self.memo.get(key, _MISS)) is not _MISS:
            return known  # type: ignore[return-value]
        events = matcher.match(text, key)
        plan = None if events is None else self.steps(events)
        if key is not None:
            with self.lock:
                if len(self.memo) >= min(_MEMO, 16 + self.cost // 4):
                    self.memo = {}
                self.memo[key] = plan
        return plan

    def steps(self, events: Sequence[tuple[int, int]]) -> tuple[_PlanStep, ...]:
        opened: dict[int, int] = {}
        out: list[_PlanStep] = []
        for event, offset in events:
            tag = event >> 1
            if not event & 1:
                opened[tag] = offset
            else:
                check = self.tags[tag]
                if check.read or check.integer is not None or check.conditions is not None:
                    out.append((tag, opened[tag], offset, check))
        return tuple(out)

    def check(
        self, text: str, otherwise: str | None, *, length_first: bool = True
    ) -> tuple[str | None, Mapping[int, object]]:
        """The failure's message (or None), and the values of the captures that took part, by their tag."""
        if length_first and self.bound is not None and len(text) > self.bound:
            return f"longer than {self.bound} characters", {}
        plan = self.plan(text)
        if plan is None:
            return otherwise or DOES_NOT_MATCH, {}
        values: dict[int, object] = {}
        for tag, start, end, check in plan:
            if check.conditions is None:
                piece = text[start:end]
                if check.integer is None:
                    values[tag] = piece
                    continue
                value = int(piece)
                if not check.integer[0] <= value <= check.integer[1]:
                    return otherwise or OUT_OF_RANGE, {}
                values[tag] = value
                continue
            v, programs = check.conditions.ready()
            for t, place in check.captures:
                v[place] = values.get(t, ABSENT)
            for program in programs:
                if (message := failure(program, v, otherwise or DOES_NOT_HOLD)) is not None:
                    return message, {}
        return None, values


# ── clauses ───────────────────────────────────────────────────


@dataclass(frozen=True, slots=True)
class IsStep:
    """`s is pattern [otherwise "…"]`."""

    text: int
    """The place of `s` in the clause's values."""
    pattern: CompiledPattern
    otherwise: str | None
    captures: Sequence[tuple[int, int]]
    """The tag of each capture that a later condition reads, and its place."""


@dataclass(frozen=True, slots=True)
class Read:
    """An argument that a clause reads: which payload it is in, and where."""

    payload: int
    index: int
    decimal: bool
    """A `Decimal`: decoded as its text, compared as its number."""
    steps: int
    """The steps the clause takes for each of its characters (§7.5)."""


@dataclass(frozen=True, slots=True)
class CompiledClause:
    operations: int
    """The operations it takes for a value (§7.4)."""
    payloads: Sequence[tuple[int, int]]
    """The payloads that nested binders reach, after the value's own: each from another one, by an argument's index."""
    reads: Sequence[Read]
    """The arguments read, at the first places of the values."""
    steps: Sequence[IsStep | int]
    """Its conditions in source order: an `is`, or a block of expressions by its number in `expressions`."""
    expressions: Conditions = field(default_factory=lambda: Conditions((), {}))

    def run(self, value: Tagged) -> int | str:
        """The steps it took to accept the value (§7), or why it doesn't."""
        payloads = [_payload(value)] if self.reads else []  # a record case is read by none
        for source, index in self.payloads:
            payloads.append(_payload(payloads[source][index]))
        v, programs = self.expressions.ready()
        steps = self.operations
        for place, read in enumerate(self.reads):
            x = payloads[read.payload][read.index]
            if read.steps:
                steps += read.steps * _characters(x)
            v[place] = Decimal(x) if read.decimal and isinstance(x, str) else x
        for step in self.steps:
            if isinstance(step, IsStep):
                message, captured = step.pattern.check(v[step.text], step.otherwise)
                if message is not None:
                    return message
                for tag, place in step.captures:
                    v[place] = captured.get(tag, ABSENT)
            elif (message := failure(programs[step], v, DOES_NOT_HOLD)) is not None:
                return message
        return steps


def _characters(x: object) -> int:
    """The characters of an argument that a rule reads (§7.5). An `int`'s digits are counted without writing them, one
    too few at times."""
    if isinstance(x, str):
        return len(x)
    return x.bit_length() * 3 // 10 if isinstance(x, int) else 0


def _payload(x: object) -> tuple[object, ...]:
    if isinstance(x, Tagged) and isinstance(payload := x.payload, tuple):
        return payload
    assert isinstance(x, UUID)
    return (UUID.__str__(x),)


@dataclass(frozen=True, slots=True)
class CompiledTagClause:
    pattern: CompiledPattern
    otherwise: str | None
    operations: int
    steps: int
    """For each character of the tag."""

    def run(self, tag: str) -> int | str:
        """The steps it took to accept the tag (§7), or why it doesn't."""
        message = self.pattern.check(tag, self.otherwise, length_first=False)[0]
        return self.operations + self.steps * len(tag) if message is None else message


class CompiledRule:
    """A type's rule, loaded: checks the value its shape decoded (§9.1)."""

    __slots__ = ("clauses", "tag_clause", "type")

    def __init__(
        self,
        type: str,
        tag_clause: CompiledTagClause | None,
        clauses: Mapping[str, CompiledClause | str | None],
    ) -> None:
        self.type = type
        """The type's id."""
        self.tag_clause = tag_clause
        self.clauses = clauses
        """By tag. The clause of a case without payload reads nothing of a value: what it says, a message or None, is
        worked out when it is loaded (§7.4)."""

    def check_tag(self, tag: str) -> str | None:
        """The tag clause on a value without payload whose tag is `tag` (§4.3, the batch format's `@TYPE`)."""
        result = None if self.tag_clause is None else self.tag_clause.run(tag)
        return result if isinstance(result, str) else None

    def check(self, value: object) -> str | None:
        """The message of the first failure, or None when the rule accepts `value` (a `Tagged` or an `Unknown`)."""
        result = self.run(value)
        return result if isinstance(result, str) else None

    def run(self, value: object) -> int | str:
        """`check`, giving the steps it took (§7) when the rule accepts `value`."""
        steps = 0
        if self.tag_clause is not None:
            match value:
                case Tagged(tag, payload) if payload == ():
                    pass
                case Unknown(raw) if not raw.args:
                    tag = raw.tag
                case _:
                    return self.tag_clause.otherwise or DOES_NOT_MATCH
            if isinstance(result := self.tag_clause.run(tag), str):
                return result
            steps = result
        if not isinstance(value, Tagged) or (clause := self.clauses.get(value.tag)) is None:
            return steps
        return clause if isinstance(clause, str) else clause.run(value)
