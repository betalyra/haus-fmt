# mypy: disable-error-code="no-any-return"
# (A trampolined step gets its sub-steps' results as Any: `_trampoline`.)
"""Sizes of patterns, computed on the text without expanding anything (rules.md §5.4, §7.3, §9.2). They stop growing
at `MANY`, far over any limit."""

from __future__ import annotations

from collections.abc import Callable
from dataclasses import dataclass

from ._charset import BUILTIN, Ranges, subset
from ._cost import MANY
from ._syntax import PAlt, Pattern, PCapture, PGroup, PLit, PName, PRange, PRep, PSeq
from ._trampoline import Step, run


@dataclass(frozen=True, slots=True)
class Measures:
    nodes: int
    """`N` (§7.3)."""
    positions: int
    """`P`."""
    runs: int
    """`R`: the runs of the positions' sets, summed."""
    tags: bool
    """A capture or a use of a named pattern with conditions anywhere, following references."""
    longest: int | None
    """The longest text it accepts; None when there is none (§9.2)."""
    bound: int | None
    """The bound of length first (§9.2): the longest text, or less where a named pattern has a `len` bound."""
    nullable: bool
    digits: bool
    """Reads digits 0-9 only (§5.4)."""

    @property
    def pairs(self) -> int:
        """`P * (P + R)`: what its automaton and its check for ambiguity cost."""
        return self.positions * (self.positions + self.runs)


def _sum(xs: list[int | None]) -> int | None:
    return None if any(x is None for x in xs) else min(sum(x for x in xs if x is not None), MANY)


def _max(xs: list[int | None]) -> int | None:
    return None if any(x is None for x in xs) else max((x for x in xs if x is not None), default=0)


def _times(m: int, x: int | None) -> int | None:
    return 0 if m == 0 else None if x is None else min(m * x, MANY)


_DIGITS: Ranges = BUILTIN["digit"]


def _literal(text: str) -> Measures:
    n = len(text)
    return Measures(1 + n, n, n, False, n, n, not text, not text or (text.isascii() and text.isdigit()))


def measure(
    p: Pattern,
    charset: Callable[[str], Ranges | None],
    named: Callable[[str], Measures],
    inside: dict[int, Measures] | None = None,
) -> Measures:
    """The sizes of `p`. `named` gives those of a use of a named pattern (its bound with its own `len` bound);
    `inside` holds those of the pattern in each capture of `p`, by the capture's id: one that it has is not measured
    again."""

    def walk(p: Pattern) -> Step[Measures]:
        match p:
            case PLit(text):
                return _literal(text)
            case PRange(lo, hi):
                return Measures(1, 1, 1, False, 1, 1, False, lo >= "0" and hi <= "9")
            case PName(name):
                if (r := charset(name)) is not None:
                    return Measures(1, 1, len(r), False, 1, 1, False, len(r) == 1 and subset(r, _DIGITS))
                return named(name)
            case PGroup(inner):
                return (yield walk(inner))
            case PCapture(inner=inner):
                known = None if inside is None else inside.get(id(p))
                m: Measures = known or (yield walk(inner))
                if inside is not None:
                    inside[id(p)] = m
                return Measures(
                    min(1 + m.nodes, MANY), m.positions, m.runs, True, m.longest, m.bound, m.nullable, m.digits
                )
            case PSeq(items) | PAlt(items):
                ms: list[Measures] = []
                for item in items:
                    # A literal without a step of its own (a sequence may have tens of thousands of them).
                    ms.append(_literal(item.text) if isinstance(item, PLit) else (yield walk(item)))
                seq = isinstance(p, PSeq)
                return Measures(
                    min(1 + sum(m.nodes for m in ms), MANY),
                    min(sum(m.positions for m in ms), MANY),
                    min(sum(m.runs for m in ms), MANY),
                    any(m.tags for m in ms),
                    (_sum if seq else _max)([m.longest for m in ms]),
                    (_sum if seq else _max)([m.bound for m in ms]),
                    all(m.nullable for m in ms) if seq else any(m.nullable for m in ms),
                    all(m.digits for m in ms),
                )
            case PRep(inner, kind, n, most):
                m = yield walk(inner)
                if kind == "?":
                    return Measures(
                        min(1 + m.nodes, MANY), m.positions, m.runs, m.tags, m.longest, m.bound, True, m.digits
                    )
                if kind == "*":
                    copies, own = 1, 1
                elif most is None:  # p*n..: n copies, and a star of one more
                    copies, own = n + 1, 2
                else:
                    copies, own = max(most, 1), 1 + most - n  # p*0 counts like p*1
                endless = 0 if m.longest == 0 else None
                return Measures(
                    min(own + copies * m.nodes, MANY),
                    min(copies * m.positions, MANY),
                    min(copies * m.runs, MANY),
                    m.tags,
                    endless if most is None else _times(most, m.longest),
                    endless if most is None else _times(most, m.bound),
                    n == 0 or m.nullable,
                    m.digits,
                )

    return run(walk(p))
