"""Checking a value with a loaded rule (rules.md §9): the order of checks, `s is p`, and the messages."""

from __future__ import annotations

from collections.abc import Mapping, Sequence
from dataclasses import dataclass
from decimal import Decimal

from .._host import Tagged, Unknown
from ._automaton import Matcher
from ._expr import ABSENT, Code, evaluate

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
    conditions: Sequence[tuple[Code, str | None]] = ()
    """A named pattern's conditions, with their `otherwise`."""
    own_scope: int = 0


class CompiledPattern:
    """A pattern of an `is` or a tag clause, ready to check texts."""

    __slots__ = ("bound", "matcher", "scopes", "tags")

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

    def check(
        self, text: str, otherwise: str | None, *, length_first: bool = True
    ) -> tuple[str | None, dict[str, object]]:
        """The failure's message (or None), and the values of the pattern's own captures."""
        if length_first and self.bound is not None and len(text) > self.bound:
            return f"longer than {self.bound} characters", {}
        events = self.matcher.match(text)
        if events is None:
            return otherwise or DOES_NOT_MATCH, {}
        opened: dict[int, int] = {}
        values: dict[int, object] = {}
        for event, offset in events:
            tag = event >> 1
            if not event & 1:
                opened[tag] = offset
                continue
            check = self.tags[tag]
            if check.capture is not None:
                piece = text[opened[tag] : offset]
                if check.integer is not None:
                    value = int(piece)
                    if not check.integer[0] <= value <= check.integer[1]:
                        return otherwise or OUT_OF_RANGE, {}
                    values[tag] = value
                else:
                    values[tag] = piece
                continue
            env = {name: values.get(t, ABSENT) for name, t in self.scopes.get(check.own_scope, ())}
            for code, own in check.conditions:
                if not evaluate(code, env):
                    return own or otherwise or DOES_NOT_HOLD, {}
        return None, {name: values.get(t, ABSENT) for name, t in self.scopes.get(0, ())}


@dataclass(frozen=True, slots=True)
class IsStep:
    name: str
    pattern: CompiledPattern
    otherwise: str | None


@dataclass(frozen=True, slots=True)
class ExprStep:
    code: Code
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
            if any(_nan(env[n]) for n in step.floats) or not evaluate(step.code, env):
                return step.otherwise or DOES_NOT_HOLD
    return None
