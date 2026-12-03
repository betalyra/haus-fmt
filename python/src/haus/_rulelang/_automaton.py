# mypy: disable-error-code="no-any-return"
# (A trampolined step gets its sub-steps' results as Any: `_trampoline`.)
"""Patterns as position automata (rules.md §5.5, §9.2, §9.6).

A pattern's expansion (named patterns inlined, counts copied) becomes Glushkov's automaton: its
states are the start and the positions, and each edge carries the sequence of tags (captures, and
uses of named patterns with conditions) it crosses. Edges are sets, so two ways to the same edge
are one. From it:

- `ambiguity` decides, over pairs of states, whether some text has two readings, and gives one;
- `tag_problem` decides whether a tag clause's pattern accepts only tags (§4.3);
- `Matcher` reads a text once, left to right, keeping one path per position: in an unambiguous
  pattern no two paths reach one position.

A tag event is an int: `2 * tag` opens the tag, `2 * tag + 1` closes it.
"""

from __future__ import annotations

from collections.abc import Callable, Mapping
from collections.abc import Set as AbstractSet
from dataclasses import dataclass, field
from typing import TypeAlias

from ._charset import TAG_FIRST, TAG_REST, Ranges, contains, intersection, subset
from ._syntax import PAlt, Pattern, PCapture, PGroup, PLit, PName, PRange, PRep, PSeq
from ._trampoline import Step, run

TagSeq: TypeAlias = tuple[int, ...]
Seqs: TypeAlias = frozenset[TagSeq]

_EMPTY: Seqs = frozenset({()})
_NONE: Seqs = frozenset()


@dataclass(frozen=True, slots=True)
class Tag:
    """A tag of an expansion: a capture, or a use of a named pattern with conditions (a marker)."""

    capture: PCapture | None
    """The capture; None for a marker."""
    pattern: str | None
    """The named pattern of a marker."""
    scope: int
    """The scope the capture is visible in: 0 for the pattern's own, else one per use of a named pattern."""
    own_scope: int = -1
    """For a marker, the scope of the captures of its body."""


@dataclass(frozen=True, slots=True)
class _Part:
    null: Seqs
    first: Mapping[int, Seqs]
    last: Mapping[int, Seqs]


@dataclass(slots=True)
class Automaton:
    positions: list[Ranges] = field(default_factory=list[Ranges])
    tags: list[Tag] = field(default_factory=list[Tag])
    follow: list[dict[int, set[TagSeq]]] = field(default_factory=list[dict[int, set[TagSeq]]])
    start: dict[int, Seqs] = field(default_factory=dict[int, Seqs])
    final: dict[int, Seqs] = field(default_factory=dict[int, Seqs])
    null: Seqs = _NONE
    scopes: int = 1


class Lookup:
    """What an expansion needs to know about the file's definitions."""

    def __init__(self, charset: Callable[[str], Ranges | None], named: Callable[[str], tuple[Pattern, bool]]) -> None:
        self.charset = charset
        """A character set by name (built-in or defined), or None for a named pattern."""
        self.named = named
        """A named pattern by name: its body, and whether it has conditions."""


def _cat(a: Seqs, b: Seqs) -> Seqs:
    if a is _EMPTY:
        return b
    if b is _EMPTY:
        return a
    return frozenset(x + y for x in a for y in b)


def build(pattern: Pattern, lookup: Lookup) -> Automaton:
    """The position automaton of `pattern`'s expansion. Its size is bounded by the limits of §7."""
    a = Automaton()

    def position(r: Ranges) -> _Part:
        p = len(a.positions)
        a.positions.append(r)
        a.follow.append({})
        return _Part(_NONE, {p: _EMPTY}, {p: _EMPTY})

    def link(last: Mapping[int, Seqs], first: Mapping[int, Seqs]) -> None:
        for p, tp in last.items():
            out = a.follow[p]
            for q, tq in first.items():
                out.setdefault(q, set()).update(_cat(tp, tq))

    def seq(x: _Part, y: _Part) -> _Part:
        link(x.last, y.first)
        first = dict(x.first)
        if x.null:
            first.update((q, _cat(x.null, t)) for q, t in y.first.items())
        last = dict(y.last)
        if y.null:
            last.update((p, _cat(t, y.null)) for p, t in x.last.items())
        return _Part(_cat(x.null, y.null), first, last)

    def alt(x: _Part, y: _Part) -> _Part:
        def merge(m: Mapping[int, Seqs], n: Mapping[int, Seqs]) -> dict[int, Seqs]:
            out = dict(m)
            for k, v in n.items():
                out[k] = out[k] | v if k in out else v
            return out

        return _Part(x.null | y.null, merge(x.first, y.first), merge(x.last, y.last))

    def opt(x: _Part) -> _Part:
        return _Part(x.null | _EMPTY, x.first, x.last)

    def star(x: _Part) -> _Part:
        link(x.last, x.first)  # no tags inside a repetition (§5.4)
        return _Part(_EMPTY, x.first, x.last)

    def tagged(tag: int, x: _Part) -> _Part:
        o, c = (2 * tag,), (2 * tag + 1,)
        return _Part(
            frozenset(o + n + c for n in x.null),
            {q: frozenset(o + t for t in ts) for q, ts in x.first.items()},
            {p: frozenset(t + c for t in ts) for p, ts in x.last.items()},
        )

    def walk(p: Pattern, scope: int) -> Step[_Part]:
        match p:
            case PLit(text):
                if not text:
                    return _Part(_EMPTY, {}, {})
                part = position(((ord(text[0]), ord(text[0])),))
                for ch in text[1:]:
                    part = seq(part, position(((ord(ch), ord(ch)),)))
                return part
            case PRange(lo, hi):
                return position(((ord(lo), ord(hi)),))
            case PName(name):
                if (r := lookup.charset(name)) is not None:
                    return position(r)
                body, conds = lookup.named(name)
                inner_scope = a.scopes
                a.scopes += 1
                if not conds:
                    return (yield walk(body, inner_scope))
                tag = len(a.tags)
                a.tags.append(Tag(None, name, scope, inner_scope))
                return tagged(tag, (yield walk(body, inner_scope)))
            case PGroup(inner):
                return (yield walk(inner, scope))
            case PCapture(inner=inner):
                tag = len(a.tags)
                a.tags.append(Tag(p, None, scope))
                return tagged(tag, (yield walk(inner, scope)))
            case PSeq(items) | PAlt(items):
                part = yield walk(items[0], scope)
                for item in items[1:]:
                    nxt = yield walk(item, scope)
                    part = seq(part, nxt) if isinstance(p, PSeq) else alt(part, nxt)
                return part
            case PRep(inner, "?"):
                return opt((yield walk(inner, scope)))
            case PRep(inner, "*"):
                return star((yield walk(inner, scope)))
            case PRep(inner, _, n, m):
                part = _Part(_EMPTY, {}, {})
                for _ in range(n):
                    part = seq(part, (yield walk(inner, scope)))
                if m is None:
                    return seq(part, star((yield walk(inner, scope))))
                if m > n:
                    rest = opt((yield walk(inner, scope)))
                    for _ in range(m - n - 1):
                        rest = opt(seq((yield walk(inner, scope)), rest))
                    part = seq(part, rest)
                return part

    whole = run(walk(pattern, 0))
    a.start = dict(whole.first)
    a.final = dict(whole.last)
    a.null = whole.null
    return a


def _sample(r: Ranges) -> str:
    return chr(r[0][0])


_State: TypeAlias = tuple[int, int, bool]
"""Two paths, at a pair of states (the start is the state after the positions), and whether they differed."""


def ambiguity(a: Automaton) -> str | None:
    """A text with two readings (§5.5), or None when the pattern is unambiguous.

    A search over pairs of states `(p, q)` reading the same text, with whether the two paths
    have differed yet (a position, or the tags of an edge); two paths that reach final states and
    have differed, or end with different final tags, are two readings.
    """
    n = len(a.positions)
    start = n
    out: list[Mapping[int, AbstractSet[TagSeq]]] = [*a.follow, a.start]
    final: list[Seqs] = [a.final.get(p, _NONE) for p in range(n)] + [a.null]
    meets: dict[tuple[int, int], Ranges] = {}

    def common(p: int, q: int) -> Ranges:
        key = (p, q) if p <= q else (q, p)
        if (r := meets.get(key)) is None:
            r = meets[key] = intersection(a.positions[p], a.positions[q])
        return r

    init: _State = (start, start, False)
    parent: dict[_State, tuple[_State, int] | None] = {init: None}
    queue: list[_State] = [init]

    def witness(s: _State) -> str:
        chars: list[str] = []
        while (step := parent[s]) is not None:
            s, c = step
            chars.append(chr(c))
        return "".join(reversed(chars))

    i = 0
    while i < len(queue):
        s = queue[i]
        i += 1
        p, q, differ = s
        fp, fq = final[p], final[q]
        if fp and fq and (differ or len(fp) > 1):
            return witness(s)
        for p2, t1 in out[p].items():
            for q2 in out[q]:
                if p == q and q2 < p2:
                    continue  # the pair (q2, p2) is the same
                r = common(p2, q2)
                if not r:
                    continue
                nexts: list[_State] = []
                if p2 != q2:
                    nexts.append((min(p2, q2), max(p2, q2), True))
                elif differ:
                    nexts.append((p2, p2, True))
                else:
                    nexts.append((p2, p2, False))
                    if len(t1) > 1:
                        nexts.append((p2, p2, True))
                for nxt in nexts:
                    if nxt not in parent:
                        parent[nxt] = (s, r[0][0])
                        queue.append(nxt)
    return None


def tag_problem(a: Automaton) -> str | None:
    """Why a tag clause's pattern accepts more than tags (§4.3), or None."""
    if a.null:
        return "it accepts the empty text"
    for q in a.start:
        if not subset(a.positions[q], TAG_FIRST):
            return f"a tag starts with a capital letter A-Z, and it accepts {_sample(a.positions[q])!r} first"
    for edges in a.follow:
        for q in edges:
            if not subset(a.positions[q], TAG_REST):
                bad = next(chr(c) for lo, hi in a.positions[q] for c in range(lo, hi + 1) if not contains(TAG_REST, c))
                return f"a tag has only A-Z, a-z, 0-9 and _, and it accepts {bad!r}"
    return None


Edge: TypeAlias = tuple[int, Ranges, tuple[int, ...]]
"""A target position, what it reads, and the tag events crossed on the way."""


class Matcher:
    """Reads a text once by the automaton of an unambiguous pattern (§9.2, §9.6).

    `match` gives the one reading's tag events with their offsets (in code points), or None. The
    paths share their events and copy them only on an edge that crosses a tag.
    """

    __slots__ = ("final", "out", "start_final", "tags")

    def __init__(self, a: Automaton) -> None:
        def one(s: Seqs | set[TagSeq]) -> TagSeq:
            return next(iter(s))

        n = len(a.positions)
        self.out: list[list[Edge]] = [
            [(q, a.positions[q], one(t)) for q, t in a.follow[p].items()] for p in range(n)
        ] + [[(q, a.positions[q], one(t)) for q, t in a.start.items()]]
        self.final: dict[int, TagSeq] = {p: one(t) for p, t in a.final.items()}
        if a.null:
            self.final[n] = one(a.null)
        self.tags = a.tags

    def match(self, text: str) -> list[tuple[int, int]] | None:
        live: dict[int, tuple[tuple[int, int], ...]] = {len(self.out) - 1: ()}
        out = self.out
        for i, ch in enumerate(text):
            c = ord(ch)
            nxt: dict[int, tuple[tuple[int, int], ...]] = {}
            for p, events in live.items():
                for q, ranges, tags in out[p]:
                    for lo, hi in ranges:
                        if lo <= c <= hi:
                            nxt[q] = events + tuple((t, i) for t in tags) if tags else events
                            break
            if not nxt:
                return None
            live = nxt
        end = len(text)
        for p, events in live.items():
            if (last := self.final.get(p)) is not None:
                return [*events, *((t, end) for t in last)]
        return None
