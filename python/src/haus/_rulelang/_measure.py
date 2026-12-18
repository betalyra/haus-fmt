# mypy: disable-error-code="no-any-return"
# (A trampolined step gets its sub-steps' results as Any: `_trampoline`.)
"""Sizes of patterns, computed on the text without expanding anything (rules.md §5.4, §7.2, §7.3, §7.5, §9.2)."""

from __future__ import annotations

from collections.abc import Callable
from dataclasses import dataclass

from ._charset import BUILTIN, Ranges, subset
from ._syntax import Expr, PAlt, Pattern, PCapture, PGroup, PLit, PName, PRange, PRep, PSeq
from ._trampoline import Step, run


@dataclass(frozen=True, slots=True)
class Measures:
    positions: int
    nodes: int
    depth: int
    captures: int
    """Captures, the captures of the named patterns used, and a marker per use of one with conditions (§7.3)."""
    tags: bool
    """A capture or a use of a named pattern with conditions anywhere, following references."""
    longest: int | None
    """The longest text it accepts; None when there is none (§9.2)."""
    bound: int | None
    """The bound of length first (§9.2): the longest text, or less where a named pattern has a `len` bound."""
    nullable: bool
    digits: bool
    """Reads digits 0-9 only (§5.4)."""


def _sum(xs: list[int | None]) -> int | None:
    return None if any(x is None for x in xs) else sum(x for x in xs if x is not None)


def _max(xs: list[int | None]) -> int | None:
    return None if any(x is None for x in xs) else max((x for x in xs if x is not None), default=0)


def _times(m: int, x: int | None) -> int | None:
    return 0 if m == 0 else None if x is None else m * x


_DIGITS: Ranges = BUILTIN["digit"]

_EMPTY_TEXT = Measures(0, 1, 0, 0, False, 0, 0, True, True)
"""The measures of `""`: no position, one node, and it reads digits only (it reads no character)."""


def measure(
    p: Pattern,
    charset: Callable[[str], Ranges | None],
    named: Callable[[str], tuple[Measures, bool]],
    expr_depth: Callable[[Expr], int],
) -> Measures:
    """The sizes of `p`. `named` gives a named pattern's body measures (its bound with its own `len` bound) and
    whether it has conditions; `expr_depth` the depth of a capture range's end."""

    def lit(text: str) -> Measures:
        if not text:
            return _EMPTY_TEXT
        return Measures(
            len(text), 1 + len(text), 0, 0, False, len(text), len(text), not text,
            all("0" <= c <= "9" for c in text),
        )  # fmt: skip

    def walk(p: Pattern) -> Step[Measures]:
        match p:
            case PLit(text):
                return lit(text)
            case PRange(lo, hi):
                return Measures(1, 1, 0, 0, False, 1, 1, False, lo >= "0" and hi <= "9")
            case PName(name):
                if (r := charset(name)) is not None:
                    return Measures(1, 1, 0, 0, False, 1, 1, False, subset(r, _DIGITS))
                m, conds = named(name)
                return Measures(
                    m.positions, m.nodes, 1 + m.depth, m.captures + (1 if conds else 0), m.tags or conds,
                    m.longest, m.bound, m.nullable, m.digits,
                )  # fmt: skip
            case PGroup(inner):
                m = yield walk(inner)
                return Measures(
                    m.positions, m.nodes, 1 + m.depth, m.captures, m.tags, m.longest, m.bound, m.nullable, m.digits
                )
            case PCapture(inner=inner, lo=lo, hi=hi):
                m = yield walk(inner)
                depth = max([m.depth, *(expr_depth(e) for e in (lo, hi) if e is not None)])
                return Measures(
                    m.positions, 1 + m.nodes, 1 + depth, 1 + m.captures, True, m.longest, m.bound, m.nullable, m.digits
                )
            case PSeq(items) | PAlt(items):
                ms: list[Measures] = []
                for item in items:
                    # A literal without a step of its own (a sequence may have tens of thousands of them).
                    ms.append(lit(item.text) if isinstance(item, PLit) else (yield walk(item)))
                seq = isinstance(p, PSeq)
                return Measures(
                    sum(m.positions for m in ms),
                    1 + sum(m.nodes for m in ms),
                    max(m.depth for m in ms),
                    sum(m.captures for m in ms),
                    any(m.tags for m in ms),
                    (_sum if seq else _max)([m.longest for m in ms]),
                    (_sum if seq else _max)([m.bound for m in ms]),
                    all(m.nullable for m in ms) if seq else any(m.nullable for m in ms),
                    all(m.digits for m in ms),
                )
            case PRep(inner, kind, n, m_):
                m = yield walk(inner)
                if kind == "?":
                    return Measures(
                        m.positions, 1 + m.nodes, m.depth, m.captures, m.tags, m.longest, m.bound, True, m.digits
                    )
                star_len = 0 if m.longest == 0 else None
                if kind == "*":
                    return Measures(
                        m.positions, 1 + m.nodes, m.depth, m.captures, m.tags, star_len, star_len, True, m.digits
                    )
                if m_ is None:  # p*n..
                    return Measures(
                        (n + 1) * m.positions,
                        1 + n * m.nodes + 1 + m.nodes,
                        m.depth,
                        (n + 1) * m.captures,
                        m.tags,
                        star_len,
                        star_len,
                        n == 0 or m.nullable,
                        m.digits,
                    )
                return Measures(
                    m_ * m.positions,
                    1 + m_ * m.nodes + (m_ - n),
                    m.depth,
                    m_ * m.captures,
                    m.tags and m_ > 0,
                    _times(m_, m.longest),
                    _times(m_, m.bound),
                    n == 0 or m.nullable,
                    m.digits,
                )

    return run(walk(p))


def runs(p: Pattern, charset: Callable[[str], Ranges | None], named: Callable[[str], int]) -> int:
    """The runs of the positions' sets, summed, as `positions` counts positions (rules.md §7.8's R): a literal's
    character or a range is one run, a character set its maximal runs of code points (its ranges, merged by
    `union`). `named` gives a named pattern's runs."""

    def walk(p: Pattern) -> Step[int]:
        match p:
            case PLit(text):
                return len(text)
            case PRange():
                return 1
            case PName(name):
                r = charset(name)
                return len(r) if r is not None else named(name)
            case PGroup(inner) | PCapture(inner=inner):
                return (yield walk(inner))
            case PSeq(items) | PAlt(items):
                total = 0
                for item in items:
                    total += len(item.text) if isinstance(item, PLit) else (yield walk(item))
                return total
            case PRep(inner, kind, n, m):
                r = yield walk(inner)
                if kind in ("?", "*"):
                    return r
                return (n + 1) * r if m is None else m * r

    return run(walk(p))


def counts(p: Pattern) -> Step[list[PRep]]:
    """The counts written in `p` itself (not in the named patterns it uses), in source order."""
    match p:
        case PRep(inner, "count"):
            return [p, *(yield counts(inner))]
        case PRep(inner) | PGroup(inner) | PCapture(inner=inner):
            return (yield counts(inner))
        case PSeq(items) | PAlt(items):
            out: list[PRep] = []
            for item in items:
                if not isinstance(item, PLit):  # a literal has none: no step for it
                    out += yield counts(item)
            return out
        case _:
            return []


def captures(p: Pattern) -> Step[list[PCapture]]:
    """The captures written in `p` itself, outermost first, in source order."""
    match p:
        case PCapture(inner=inner):
            return [p, *(yield captures(inner))]
        case PRep(inner) | PGroup(inner):
            return (yield captures(inner))
        case PSeq(items) | PAlt(items):
            out: list[PCapture] = []
            for item in items:
                if not isinstance(item, PLit):  # a literal has none: no step for it
                    out += yield captures(item)
            return out
        case _:
            return []
