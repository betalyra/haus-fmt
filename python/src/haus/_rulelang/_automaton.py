# mypy: disable-error-code="no-any-return"
# (A trampolined step gets its sub-steps' results as Any: `_trampoline`.)
"""Patterns as position automata (rules.md §5.5, §9.2, §9.6).

A pattern's expansion (named patterns inlined, counts copied) becomes Glushkov's automaton: its
states are the start and the positions, and each edge carries the sequence of tags (captures, and
uses of named patterns with conditions) it crosses. Edges are sets, so two ways to the same edge
are one. From it:

- `ambiguity` decides, over pairs of states, whether some text has two readings, and gives one;
- `tag_problem` decides whether a tag clause's pattern accepts only tags (§4.3);
- `Matcher` reads a text once, left to right, with the row of the states it reaches: in an
  unambiguous pattern one path reaches each, so the reading is followed back from the end.

Both work on rows of bits (§9.6, the note), a Python int each.

A tag event is an int: `2 * tag` opens the tag, `2 * tag + 1` closes it.
"""

from __future__ import annotations

from bisect import bisect_left, bisect_right
from collections.abc import Callable, Iterable, Iterator, Mapping, Sequence
from collections.abc import Set as AbstractSet
from dataclasses import dataclass, field
from functools import reduce
from heapq import heappop, heappush
from itertools import accumulate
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

    def edges(self) -> list[Mapping[int, AbstractSet[TagSeq]]]:
        """Each state's edges: target and tag sequences, the positions' first and the start's last."""
        return [*self.follow, self.start]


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


# ── rows of bits ──────────────────────────────────────────────
# A row is an int whose bit `s` stands for state `s`: the positions are 0 to n-1, the start is n.


def _row(states: Iterable[int]) -> int:
    return sum(1 << s for s in states)


def _bits(row: int) -> Iterator[int]:
    """The states of a row, lowest first."""
    while row:
        low = row & -row
        yield low.bit_length() - 1
        row ^= low


def _lowest(row: int) -> int:
    return (row & -row).bit_length() - 1


def _union(rows: Sequence[int], of: int) -> int:
    """The union of `rows[s]` for each state `s` of the row `of`."""
    out = 0
    while of:
        low = of & -of
        out |= rows[low.bit_length() - 1]
        of ^= low
    return out


@dataclass(frozen=True, slots=True)
class _Cover:
    """The code points cut into intervals at each end of the positions' ranges: where each interval
    starts, and the row of the positions that read it."""

    starts: list[int]
    rows: list[int]

    @staticmethod
    def of(positions: Sequence[Ranges]) -> _Cover:
        # A position's bit turns on where one of its ranges starts, and off after it ends.
        toggles: dict[int, int] = {}
        for p, ranges in enumerate(positions):
            for lo, hi in ranges:
                toggles[lo] = toggles.get(lo, 0) ^ 1 << p
                toggles[hi + 1] = toggles.get(hi + 1, 0) ^ 1 << p
        starts = sorted(toggles)
        return _Cover(starts, list(accumulate((toggles[c] for c in starts), int.__xor__)))

    def meeting(self, ranges: Ranges) -> int:
        """The row of the positions that read a character of `ranges`."""
        cut = self.starts
        return reduce(
            int.__or__,
            (self.rows[k] for lo, hi in ranges for k in range(bisect_left(cut, lo), bisect_left(cut, hi + 1))),
            0,
        )


_SHIFT = 4
"""The edges with one offset that are taken by one shift of a row."""
_SPARSE = 16
"""The most edges of a state that count towards the offsets; a state with more is taken on its own."""


def _stepper(targets: list[int]) -> Callable[[int], int]:
    """The function from a row of states to the row of the states their edges lead to.

    In an expansion, sequences and repetitions link neighbouring positions, so many edges share
    an offset `q - p`. Each offset that `_SHIFT` edges share is one shift of the row; the other
    edges are taken state by state, and a row of few states is taken state by state too.
    """
    offsets: dict[int, int] = {}
    for p, t in enumerate(targets):
        if t.bit_count() <= _SPARSE:
            for q in _bits(t):
                offsets[q - p] = offsets.get(q - p, 0) | 1 << p
    shared = {d: m for d, m in offsets.items() if m.bit_count() >= _SHIFT}
    rest = [t & ~_row(q for q in _bits(t) if shared.get(q - p, 0) >> p & 1) for p, t in enumerate(targets)]
    odd = _row(p for p, t in enumerate(rest) if t)
    ups = [(m, d) for d, m in shared.items() if d >= 0]
    downs = [(m, -d) for d, m in shared.items() if d < 0]
    shifts = len(shared)

    def step(row: int) -> int:
        if row.bit_count() <= shifts:
            return _union(targets, row)
        out = _union(rest, row & odd)
        for m, d in ups:
            out |= (row & m) << d
        for m, d in downs:
            out |= (row & m) >> d
        return out

    return step


@dataclass(frozen=True, slots=True)
class _Graph:
    """An automaton's edges and final states in rows; the start is the state `n`."""

    positions: list[Ranges]
    targets: list[int]
    finals: int
    step: Callable[[int], int]

    @staticmethod
    def of(a: Automaton) -> _Graph:
        targets = [*map(_row, a.edges())]
        finals = _row(a.final) | (1 << len(a.positions) if a.null else 0)
        return _Graph(a.positions, targets, finals, _stepper(targets))

    @property
    def start(self) -> int:
        return len(self.positions)

    def preds(self, x: int) -> int:
        """The row of the states with an edge to `x`."""
        return _row(s for s, t in enumerate(self.targets) if t >> x & 1)

    def all_preds(self) -> list[int]:
        """For each position, the row of the states with an edge to it."""
        out = [0] * self.start
        for s, t in enumerate(self.targets):
            for x in _bits(t):
                out[x] |= 1 << s
        return out

    def route(self, source: int, goal: int) -> list[int]:
        """The states of a shortest way from `source` into the row `goal`, `source` left out."""
        came = {source: source}
        queue = [source]
        for s in queue:
            if goal >> s & 1:
                way: list[int] = []
                while s != source:
                    way.append(s)
                    s = came[s]
                return way[::-1]
            for t in _bits(self.targets[s]):
                if t not in came:
                    came[t] = s
                    queue.append(t)
        raise AssertionError("every state leads to a final state")

    def text(self, way: Iterable[int]) -> str:
        return "".join(_sample(self.positions[p]) for p in way)


def _sample(r: Ranges) -> str:
    return chr(r[0][0])


def _common(a: Ranges, b: Ranges) -> str:
    return chr(intersection(a, b)[0][0])


# ── ambiguity (§5.5) ──────────────────────────────────────────


def ambiguity(a: Automaton) -> str | None:
    """A text with two readings (§5.5), or None when the pattern is unambiguous.

    Every state is on a reading of some text: the start leads to every position, and every
    position to a final state, as no character set is empty. So some text has two readings when:

    - one edge, or one final state, has two tag sequences (`_tag_clash`);
    - or two different states that one text reaches lead into one state, or are both final
      (`_pair_clash`).
    """
    g = _Graph.of(a)
    text = _tag_clash(a, g)
    return text if text is not None else _pair_clash(g)


def _tag_clash(a: Automaton, g: _Graph) -> str | None:
    if len(a.null) > 1:
        return ""
    for p, ends in a.final.items():
        if len(ends) > 1:
            return g.text(g.route(g.start, 1 << p))
    for p, edges in enumerate(a.edges()):
        for q, seqs in edges.items():
            if len(seqs) > 1:
                return g.text([*g.route(g.start, 1 << p), q, *g.route(q, g.finals)])
    return None


def _pair_clash(g: _Graph) -> str | None:
    """The search over pairs of different states that one text reaches, in rows of bits (§9.6).

    `paired[x]` is the row of the positions `y` paired with `x` so far: the pair `(x, y)`, taken
    once (and `(y, x)` once, in `y`'s row). New ones wait in `pending[x]` until `x` is taken with
    all of them at once: the targets of `x` paired with the targets of the row, where their
    character sets meet. The lowest state is taken first: most edges go forward in the expansion,
    so a row mostly has all its pairs by then.
    """
    n = len(g.positions)
    cover = _Cover.of(g.positions)
    meets_set = {r: cover.meeting(r) for r in set(g.positions)}
    meets = [meets_set[r] for r in g.positions]
    targets, finals, step = g.targets, g.finals, g.step
    paired = [0] * n
    pending = [0] * n
    work: list[int] = []  # a heap of the states with pending pairs
    # For the text of two readings: what each row gained, from which state and row of pairs before.
    # A source `~s` (negative) is the one path at the state `s`, splitting in two.
    log: list[list[tuple[int, int, int]]] = [[] for _ in range(n)]

    def trace(x: int, y: int) -> str:
        """A text that reaches the pair `(x, y)`."""
        chars: list[str] = []
        while True:
            chars.append(_common(g.positions[x], g.positions[y]))
            source, row = next((s, r) for new, s, r in log[x] if new >> y & 1)
            if source < 0:
                return g.text(g.route(g.start, 1 << ~source)) + "".join(reversed(chars))
            x, y = source, _lowest(row & g.preds(y))

    def pair(x: int, new: int, source: int, row: int) -> str | None:
        """Pairs `x` with each position of `new`; a text with two readings if two such are final."""
        paired[x] |= new
        log[x].append((new, source, row))
        if not pending[x]:
            heappush(work, x)
        pending[x] |= new
        return trace(x, _lowest(new & finals)) if finals >> x & 1 and new & finals else None

    # The search from `(start, start)` reaches `(s, s)`, one path, for every state `s`: so the
    # two paths begin where any state has two edges whose targets meet.
    splits = {t: s for s, t in reversed(list(enumerate(targets)))}
    for t, s in splits.items():
        for x in _bits(t):
            if (new := t & meets[x] & ~(1 << x) & ~paired[x]) and (text := pair(x, new, ~s, 0)) is not None:
                return text
    while work:
        x = heappop(work)
        ys, pending[x] = pending[x], 0
        reach = step(ys)
        if meet := reach & targets[x]:  # the two paths meet again
            x2 = _lowest(meet)
            return trace(x, _lowest(ys & g.preds(x2))) + _sample(g.positions[x2]) + g.text(g.route(x2, finals))
        t = targets[x]
        while t:  # each target `x2` of `x`, inline: this is the inner loop
            low = t & -t
            t ^= low
            x2 = low.bit_length() - 1
            if (new := reach & meets[x2] & ~paired[x2]) and (text := pair(x2, new, x, ys)) is not None:
                return text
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


_BLOCK = 256
"""The characters between two rows that a match keeps to follow its reading back; it reads the
rows between them again, so that a long text costs little memory."""


class Matcher:
    """Reads a text once by the automaton of an unambiguous pattern (§9.2, §9.6).

    The states a text reaches are one row per character. `match` gives the one reading's tag events
    with their offsets (in code points), or None. It follows the reading back from its final state:
    in an unambiguous pattern, each state on it has one predecessor in the row before.
    """

    __slots__ = ("cover", "edge_tags", "final_tags", "finals", "preds", "start", "step")

    def __init__(self, a: Automaton) -> None:
        def one(s: AbstractSet[TagSeq]) -> TagSeq:
            return next(iter(s))

        g = _Graph.of(a)
        self.step = g.step
        self.cover = _Cover.of(a.positions)
        self.start = 1 << g.start
        self.finals = g.finals
        self.final_tags: dict[int, TagSeq] = {p: t for p, s in a.final.items() if (t := one(s))}
        if a.null and (t := one(a.null)):
            self.final_tags[g.start] = t
        self.edge_tags: dict[tuple[int, int], TagSeq] = {
            (p, q): t for p, edges in enumerate(a.edges()) for q, s in edges.items() if (t := one(s))
        }
        # Without tags, there is nothing to follow back.
        tagged = self.edge_tags or self.final_tags
        self.preds: list[int] | None = g.all_preds() if tagged else None

    def rows(self, row: int, text: str) -> Iterator[int]:
        """The rows after each character of `text`, read from `row`."""
        step, starts, cover = self.step, self.cover.starts, self.cover.rows
        for ch in text:
            k = bisect_right(starts, ord(ch)) - 1
            row = step(row) & cover[k] if k >= 0 else 0
            yield row

    def match(self, text: str) -> list[tuple[int, int]] | None:
        row = self.start
        kept = [row]  # the row before each block of characters
        keep = self.preds is not None
        for i, row in enumerate(self.rows(self.start, text), 1):
            if not row:
                return None
            if keep and i % _BLOCK == 0:
                kept.append(row)
        end = row & self.finals
        if not end:
            return None
        return self.reading(text, kept, _lowest(end)) if keep else []

    def reading(self, text: str, kept: list[int], x: int) -> list[tuple[int, int]]:
        """The tag events of the reading of `text` that ends at the state `x`, block by block from
        the last, with the rows `kept` before each block."""
        assert self.preds is not None
        events = [(t, len(text)) for t in reversed(self.final_tags.get(x, ()))]
        for b in reversed(range(len(kept))):
            begin = b * _BLOCK
            rows = [kept[b], *self.rows(kept[b], text[begin : begin + _BLOCK])]
            for i in reversed(range(1, len(rows))):
                p = _lowest(self.preds[x] & rows[i - 1])
                events.extend((t, begin + i - 1) for t in reversed(self.edge_tags.get((p, x), ())))
                x = p
        events.reverse()
        return events
