"""Checking a value with a loaded rule (rules.md §9): the order of checks, `s is p`, and the messages."""

from __future__ import annotations

from collections.abc import Mapping, Sequence
from dataclasses import dataclass
from decimal import Decimal
from typing import TypeAlias
from uuid import UUID

from .._host import Tagged, Unknown
from ._automaton import Matcher
from ._expr import ABSENT, Program

DOES_NOT_MATCH = "does not match"
OUT_OF_RANGE = "a capture is out of its range"
DOES_NOT_HOLD = "a condition does not hold"


@dataclass(frozen=True, slots=True)
class TagCheck:
    """What the post-order step checks for a tag of a pattern's expansion (§9.2)."""

    capture: str | None
    """The capture's name; None for a use of a named pattern with conditions."""
    integer: tuple[int, int] | None
    """An integer capture's range."""
    conditions: Sequence[tuple[Program, str | None]] = ()
    """A named pattern's conditions, with their `otherwise`."""
    own_scope: int = 0


_PlanStep: TypeAlias = tuple[
    int, int, int, "tuple[int, int] | None", Sequence[tuple[str, int]], "Sequence[tuple[Program, str | None]] | None"
]
"""A step of the post-order checks (§9.2) of one reading: a tag, where its text starts and ends, an integer
capture's range, and for a named pattern with conditions (None for a capture), its scope and conditions."""

_MEMO = 4096
"""The most readings a pattern keeps by their texts' classes before it starts again empty."""

_MISS = object()


class CompiledPattern:
    """A pattern of an `is` or a tag clause, ready to check texts.

    The automaton reads only the classes of a text's characters (`Matcher.key`), so texts with the same
    classes have the same reading: each pattern keeps the post-order steps of the readings of short ASCII
    texts by their classes (and that a text doesn't match), as a lazy DFA keeps rows (§9.6)."""

    __slots__ = ("bound", "matcher", "memo", "scopes", "tags")

    def __init__(
        self,
        matcher: Matcher,
        tags: Sequence[TagCheck],
        scopes: Mapping[int, Sequence[tuple[str, int]]],
        bound: int | None,
    ) -> None:
        self.matcher = matcher
        self.tags = tags
        self.scopes = scopes
        """The captures of each scope, by name, with their tag."""
        self.bound = bound
        """The bound N of length first (§9.2), or None."""
        self.memo: dict[bytes, tuple[_PlanStep, ...] | None] = {}

    def plan(self, text: str) -> tuple[_PlanStep, ...] | None:
        """The post-order steps of the reading of `text`, or None when it doesn't match."""
        key = self.matcher.key(text)
        if key is not None and (known := self.memo.get(key, _MISS)) is not _MISS:
            return known  # type: ignore[return-value]
        events = self.matcher.match(text, key)
        plan = None if events is None else self.steps(events)
        if key is not None:
            if len(self.memo) >= _MEMO:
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
            elif (check := self.tags[tag]).capture is not None:
                out.append((tag, opened[tag], offset, check.integer, (), None))
            else:
                out.append((tag, 0, 0, None, self.scopes.get(check.own_scope, ()), check.conditions))
        return tuple(out)

    def check(
        self, text: str, otherwise: str | None, *, length_first: bool = True
    ) -> tuple[str | None, dict[str, object]]:
        """The failure's message (or None), and the values of the pattern's own captures."""
        if length_first and self.bound is not None and len(text) > self.bound:
            return f"longer than {self.bound} characters", {}
        plan = self.plan(text)
        if plan is None:
            return otherwise or DOES_NOT_MATCH, {}
        values: dict[int, object] = {}
        for tag, start, end, integer, scope, conditions in plan:
            if conditions is None:
                piece = text[start:end]
                if integer is None:
                    values[tag] = piece
                    continue
                value = int(piece)
                if not integer[0] <= value <= integer[1]:
                    return otherwise or OUT_OF_RANGE, {}
                values[tag] = value
                continue
            env = {name: values.get(t, ABSENT) for name, t in scope}
            for condition, own in conditions:
                if not condition(env):
                    return own or otherwise or DOES_NOT_HOLD, {}
        return None, {name: values.get(t, ABSENT) for name, t in self.scopes.get(0, ())}


@dataclass(frozen=True, slots=True)
class IsStep:
    name: str
    pattern: CompiledPattern
    otherwise: str | None


@dataclass(frozen=True, slots=True)
class ExprStep:
    code: Program
    otherwise: str | None
    floats: tuple[str, ...]
    """The names of float arguments written in the condition: a NaN fails it (§6.6)."""


Step = IsStep | ExprStep


@dataclass(frozen=True, slots=True)
class CompiledClause:
    binds: Sequence[tuple[str, tuple[int, ...], bool]]
    """Each binder name, the path to its argument through the payloads (`BBox(LatLng(south, _), …)`: (0, 0)), and
    whether it is a `Decimal` (decoded as its text, compared as its number)."""
    steps: Sequence[Step]


def _argument(payload: object, path: tuple[int, ...]) -> object:
    x = payload
    for i in path:
        if isinstance(x, UUID):
            assert i == 0
            x = UUID.__str__(x)
            continue
        assert isinstance(x, Tagged) and isinstance(x.payload, tuple)
        x = x.payload[i]
    return x


def _nan(x: object) -> bool:
    return isinstance(x, float) and x != x


class CompiledRule:
    """A type's rule, loaded: checks the value its shape decoded (§9.1)."""

    __slots__ = ("clauses", "tag_clause", "type")

    def __init__(
        self, type: str, tag_clause: tuple[CompiledPattern, str | None] | None, clauses: Mapping[str, CompiledClause]
    ) -> None:
        self.type = type
        self.tag_clause = tag_clause
        self.clauses = clauses

    def check_tag(self, tag: str) -> str | None:
        """The tag clause on a value without payload whose tag is `tag` (§4.3, the batch format's `@TYPE`)."""
        if self.tag_clause is None:
            return None
        pattern, otherwise = self.tag_clause
        return pattern.check(tag, otherwise, length_first=False)[0]

    def check(self, value: object) -> str | None:
        """The message of the first failure, or None when the rule accepts `value` (a `Tagged` or an `Unknown`)."""
        if self.tag_clause is not None:
            match value:
                case Tagged(tag, payload) if payload == ():
                    pass
                case Unknown(raw) if not raw.args:
                    tag = raw.tag
                case _:
                    return self.tag_clause[1] or DOES_NOT_MATCH
            if (message := self.check_tag(tag)) is not None:
                return message
        if not isinstance(value, Tagged) or (clause := self.clauses.get(value.tag)) is None:
            return None
        return check_clause(clause, value)


def check_clause(clause: CompiledClause, value: Tagged) -> str | None:
    env: dict[str, object] = {}
    for name, path, decimal in clause.binds:
        x = _argument(value, path)
        env[name] = Decimal(x) if decimal and isinstance(x, str) else x
    for step in clause.steps:
        if isinstance(step, IsStep):
            text = env[step.name]
            assert isinstance(text, str)
            message, captured = step.pattern.check(text, step.otherwise)
            if message is not None:
                return message
            env.update(captured)
        else:
            if any(_nan(env[n]) for n in step.floats) or not step.code(env):
                return step.otherwise or DOES_NOT_HOLD
    return None
