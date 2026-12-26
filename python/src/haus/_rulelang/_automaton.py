# mypy: disable-error-code="no-any-return"
# (A trampolined step gets its sub-steps' results as Any: `_trampoline`.)
"""Patterns as position automata (rules.md §5.5, §9.2, §9.6).

A pattern's expansion (named patterns inlined, counts copied) becomes Glushkov's automaton: its
states are the start and the positions, and each edge carries the sequence of tags (captures, and
uses of named patterns with conditions) it crosses. It is built as §9.6's note says, in row
operations bounded by the use's load cost (§7.3):

- `build`: bottom up, each node's one empty reading (a second is two readings: `Ambiguous`) and the
  row of its first positions; then top down, the row `after(n)` of the positions that may follow
  each node's end, whose value at a position is its edges;
- `width` decides, by the masked pair search (`_paired`), whether some text has two readings, and gives how many
  positions can be live at once (§7.5);
- `tag_problem` decides whether a tag clause's pattern accepts only tags (§4.3);
- `Matcher` reads a text once, left to right, with the row of the states it reaches: in an
  unambiguous pattern one path reaches each, so the reading is followed back from the end.

Rows of bits (§9.6) are Python ints: bit `s` stands for state `s`, the positions 0 to n-1 and the
start n.

A tag event is an int: `2 * tag` opens the tag, `2 * tag + 1` closes it.
"""

from __future__ import annotations

from bisect import bisect_left, bisect_right
from collections.abc import Callable, Iterable, Iterator, Sequence
from dataclasses import dataclass, field
from functools import reduce
from itertools import accumulate
from threading import Lock
from typing import TypeAlias

from .._scan import quote_for_message as quote
from ._charset import TAG_FIRST, TAG_REST, Ranges, contains, intersection, subset
from ._syntax import PAlt, Pattern, PCapture, PGroup, PLit, PName, PRange, PRep, PSeq
from ._trampoline import Step, run

TagSeq: TypeAlias = tuple[int, ...]


@dataclass(frozen=True, slots=True, eq=False)
class Crossed:
    """The tags crossed on the way to the positions of a row, which aren't written out for each: `tags`, then those of
    the one of `parts` that has the position. An edge's tags are fixed by its source and target (§9.6), and the edges of
    neighbouring positions share their parts."""

    row: int
    tags: TagSeq
    parts: tuple[Crossed, ...]

    def to(self, q: int) -> TagSeq:
        """What is crossed to the position `q`, if it is in the row."""
        out: list[int] = []
        here: Crossed | None = self if self.row >> q & 1 else None
        while here is not None:
            out += here.tags
            here = next((part for part in here.parts if part.row >> q & 1), None)
        return tuple(out)


Tags: TypeAlias = Crossed | None
"""None: no position of a row crosses tags."""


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


@dataclass(slots=True)
class Automaton:
    positions: list[Ranges] = field(default_factory=list[Ranges])
    tags: list[Tag] = field(default_factory=list[Tag])
    targets: list[int] = field(default_factory=list[int])
    """Each state's row of targets: the positions', then the start's."""
    edge_tags: list[Tags] = field(default_factory=list[Tags])
    """Each state's tags to its targets."""
    finals: int = 0
    """The row of the states that may end a text."""
    final_tags: dict[int, TagSeq] = field(default_factory=dict[int, TagSeq])
    """The tags crossed at the end, for each final state that crosses some."""
    scopes: int = 1
    graph: _Graph | None = None
    """Its rows for the ambiguity check and the matcher, made once (`_Graph.of`)."""

    @property
    def start(self) -> int:
        return len(self.positions)


class Ambiguous(Exception):
    """A pattern found ambiguous (§5.5): the reason, after "the pattern is ambiguous:"."""


_EMPTY_TWICE = "a part of it reads the empty text in two ways, so some text has two readings"


class Lookup:
    """What an expansion needs to know about the file's definitions."""

    def __init__(self, charset: Callable[[str], Ranges | None], named: Callable[[str], tuple[Pattern, bool]]) -> None:
        self.charset = charset
        """A character set by name (built-in or defined), or None for a named pattern."""
        self.named = named
        """A named pattern by name: its body, and whether it has conditions."""


# ── rows of bits ──────────────────────────────────────────────


_BYTE_BITS = (1, 2, 4, 8, 16, 32, 64, 128)


def _row(states: Iterable[int]) -> int:
    # Bits set in a byte array, one int made at the end: a sum of shifts would make an int per state.
    out = bytearray()
    for s in states:
        i = s >> 3
        if i >= len(out):
            out.extend(bytes(i + 1 - len(out)))
        out[i] |= _BYTE_BITS[s & 7]
    return int.from_bytes(out, "little")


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


# ── the expansion and its automaton (§5.5, §9.6) ──────────────

_POS, _EMPTY, _SEQ, _ALT, _OPT, _STAR, _TAG = range(7)
"""The kinds of the nodes of an expansion."""


def _merged(a: Tags, b: Tags) -> Tags:
    """The tags of the union of two rows."""
    return a if b is None else b if a is None else Crossed(a.row | b.row, (), (a, b))


def build(pattern: Pattern, lookup: Lookup, step: Callable[[int], object], *, tagged: bool = True) -> Automaton:
    """The position automaton of `pattern`'s expansion, in a few row operations per node (§9.6, the note's
    part 1). Raises `Ambiguous` when a part has two readings of the empty text. Its size is bounded by the load cost
    (§7.3).

    Without `tagged`, the edges are made without their tags, for the check of a named pattern: it may have any number
    of captures, where the operations of a clause keep those of a use few. `step` counts the work (core §14, "A meter
    for loading"): the nodes made, and the row operations."""
    a = Automaton()
    # The expansion in post-order: each node after its children, the root last.
    kind: list[int] = []
    arg: list[int] = []
    """A position's number, or a tag's."""
    kids: list[tuple[int, ...]] = []

    made = 0

    def node(k: int, x: int = -1, ch: tuple[int, ...] = ()) -> int:
        nonlocal made
        made += 1
        if not made & 1023:
            step(1024)
        kind.append(k)
        arg.append(x)
        kids.append(ch)
        return len(kind) - 1

    def position(r: Ranges) -> int:
        a.positions.append(r)
        return node(_POS, len(a.positions) - 1)

    def seq(items: list[int]) -> int:
        return node(_EMPTY) if not items else items[0] if len(items) == 1 else node(_SEQ, ch=tuple(items))

    def lit(text: str) -> int:
        return seq([position(((ord(ch), ord(ch)),)) for ch in text])

    def walk(p: Pattern, scope: int) -> Step[int]:
        match p:
            case PLit(text):
                return lit(text)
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
                return node(_TAG, tag, ((yield walk(body, inner_scope)),))
            case PGroup(inner):
                return (yield walk(inner, scope))
            case PCapture(inner=inner):
                tag = len(a.tags)
                a.tags.append(Tag(p, None, scope))
                return node(_TAG, tag, ((yield walk(inner, scope)),))
            case PSeq(items) | PAlt(items):
                parts: list[int] = []
                for item in items:
                    # A literal without a step of its own (a sequence may have tens of thousands of them).
                    parts.append(lit(item.text) if isinstance(item, PLit) else (yield walk(item, scope)))
                if isinstance(p, PSeq):
                    return seq(parts)
                return parts[0] if len(parts) == 1 else node(_ALT, ch=tuple(parts))
            case PRep(inner, "?"):
                return node(_OPT, ch=((yield walk(inner, scope)),))
            case PRep(inner, "*"):
                return node(_STAR, ch=((yield walk(inner, scope)),))
            case PRep(inner, _, n, m):
                if m == 0:
                    return node(_EMPTY)
                mark = len(kind), len(a.positions), len(a.tags), a.scopes
                one = yield walk(inner, scope)
                if (len(a.positions), len(a.tags)) == mark[1:3]:
                    # A part without positions or tags reads the empty text one way and nothing else, as "" does:
                    # its copies are one "" (§9.6: what loading builds stays within the cost, also for N).
                    del kind[mark[0] :], arg[mark[0] :], kids[mark[0] :]
                    a.scopes = mark[3]
                    return node(_EMPTY)
                copies = [one] if n else []
                for _ in range(n - 1):
                    copies.append((yield walk(inner, scope)))
                if m is None:
                    copies.append(node(_STAR, ch=((yield walk(inner, scope)) if n else one,)))
                elif m > n:
                    rest = node(_OPT, ch=((yield walk(inner, scope)) if n else one,))
                    for _ in range(m - n - 1):
                        rest = node(_OPT, ch=(seq([(yield walk(inner, scope)), rest]),))
                    copies.append(rest)
                return seq(copies)

    root = run(walk(pattern, 0))
    count = len(kind)
    step(made % 1024 + 2 * (count + sum(map(len, kids))))  # the nodes left, and the two passes below

    def cat(a: TagSeq, b: TagSeq) -> TagSeq:
        """Two sequences, one after the other. Two parts of a pattern share no tags, so an empty reading with tags
        differs from every other: without `tagged` it is enough to know that there are some."""
        return a + b if tagged else a or b

    def prefixed(before: TagSeq, row: int, tags: Tags) -> Tags:
        """The tags of `row`'s positions with `before` crossed first."""
        if not before or not row or not tagged:
            return tags
        return Crossed(row, before, () if tags is None else (tags,))

    # Bottom up: each node's one empty reading (None: it doesn't accept the empty text), and the row of its first
    # positions with the tags crossed before them (§9.6: at most one of each; a second empty reading is two readings).
    null: list[TagSeq | None] = [None] * count
    first = [0] * count
    first_tags: list[Tags] = [None] * count
    for i in range(count):
        k = kind[i]
        if k == _POS:
            first[i] = 1 << arg[i]
        elif k == _EMPTY:
            null[i] = ()
        elif k == _SEQ:
            e: TagSeq | None = ()
            row, tags = 0, None
            for c in kids[i]:
                if e is None:
                    break
                if first[c]:  # the parts' positions are their own: the rows don't overlap
                    row, tags = row | first[c], _merged(tags, prefixed(e, first[c], first_tags[c]))
                ce = null[c]
                e = None if ce is None else cat(e, ce)
            null[i], first[i], first_tags[i] = e, row, tags
        elif k == _ALT:
            e = None
            row, tags = 0, None
            for c in kids[i]:
                if (ce := null[c]) is not None:
                    if e is not None and (e or ce):
                        raise Ambiguous(_EMPTY_TWICE)
                    e = ce
                row, tags = row | first[c], _merged(tags, first_tags[c])
            null[i], first[i], first_tags[i] = e, row, tags
        elif k in (_OPT, _STAR):
            c = kids[i][0]
            if null[c]:  # an empty reading that crosses tags, and the one that skips the part
                raise Ambiguous(_EMPTY_TWICE)
            null[i], first[i], first_tags[i] = (), first[c], first_tags[c]
        else:  # _TAG
            c = kids[i][0]
            o, cl = (2 * arg[i],), (2 * arg[i] + 1,)
            ce = null[c]
            null[i] = None if ce is None else cat(cat(o, ce), cl)
            first[i], first_tags[i] = first[c], prefixed(o, first[c], first_tags[c])

    # Top down: the row `after(n)` of the positions that may follow the end of each node, with the tags crossed
    # on the way, and the tags to the end of the text if it may end there (None if not).
    n = len(a.positions)
    a.targets = [0] * (n + 1)
    a.edge_tags = [None] * (n + 1)
    after = [0] * count
    after_tags: list[Tags] = [None] * count
    after_end: list[TagSeq | None] = [None] * count
    after_end[root] = ()
    for i in range(count - 1, -1, -1):
        k = kind[i]
        row, tags, end = after[i], after_tags[i], after_end[i]
        if k == _POS:
            p = arg[i]
            a.targets[p], a.edge_tags[p] = row, tags
            if end is not None:
                a.finals |= 1 << p
                if end:
                    a.final_tags[p] = end
        elif k == _SEQ:
            ch = kids[i]
            for j in range(len(ch) - 1, -1, -1):
                c = ch[j]
                after[c], after_tags[c], after_end[c] = row, tags, end
                if not j:
                    break
                if (ce := null[c]) is None:
                    row, tags, end = first[c], first_tags[c], None
                else:  # through c's empty reading
                    tags = prefixed(ce, row, tags)
                    end = None if end is None else cat(ce, end)
                    row, tags = row | first[c], _merged(first_tags[c], tags)
        elif k in (_ALT, _OPT):
            for c in kids[i]:
                after[c], after_tags[c], after_end[c] = row, tags, end
        elif k == _STAR:
            c = kids[i][0]
            after[c], after_tags[c], after_end[c] = row | first[c], _merged(first_tags[c], tags), end
        elif k == _TAG:
            c = kids[i][0]
            cl = (2 * arg[i] + 1,)
            after[c], after_tags[c] = row, prefixed(cl, row, tags)
            after_end[c] = None if end is None else cat(cl, end)
    a.targets[n], a.edge_tags[n] = first[root], first_tags[root]
    if (e := null[root]) is not None:
        a.finals |= 1 << n
        if e:
            a.final_tags[n] = e
    return a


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
    # A state with more than `_SPARSE` edges is in no offset's row: all its edges are taken on their own.
    rest = [
        t if t.bit_count() > _SPARSE else t & ~_row(q for q in _bits(t) if shared.get(q - p, 0) >> p & 1)
        for p, t in enumerate(targets)
    ]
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


@dataclass(slots=True)
class _Graph:
    """An automaton's edges and final states in rows; the start is the state `n`. The matcher's step is made when
    it is first needed (`step`): the ambiguity check doesn't use it."""

    positions: list[Ranges]
    targets: list[int]
    finals: int
    stepper: Callable[[int], int] | None = None

    @staticmethod
    def of(a: Automaton) -> _Graph:
        if a.graph is None:
            a.graph = _Graph(a.positions, a.targets, a.finals)
        return a.graph

    @property
    def start(self) -> int:
        return len(self.positions)

    @property
    def step(self) -> Callable[[int], int]:
        if self.stepper is None:
            self.stepper = _stepper(self.targets)
        return self.stepper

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


_SPAN = 16
"""The most classes of one range whose rows `_Cover.meeting` ors one by one; a wider range takes the tree."""


@dataclass(slots=True)
class _Cover:
    """The code points cut into classes at each end of the positions' ranges: where each class
    starts, and the row of the positions that read it."""

    starts: list[int]
    rows: list[int]
    tree: list[int] | None = None
    """The rows of the classes in a segment tree, made when a range is wide (`meeting`)."""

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

    def meeting(self, ranges: Ranges, step: Callable[[int], object]) -> int:
        """The row of the positions that read a character of `ranges`: the or of the rows of its classes (§9.6,
        the note's part 2), a range of many classes in about twice the logarithm of their number."""
        cut, rows = self.starts, self.rows
        step(len(ranges))
        out = 0
        for lo, hi in ranges:
            i, j = bisect_left(cut, lo), bisect_left(cut, hi + 1)
            if j - i <= _SPAN:
                for k in range(i, j):
                    out |= rows[k]
                continue
            tree, size = self.tree, len(rows)
            step(2 * size.bit_length())
            if tree is None:
                step(size)
                tree = self.tree = [0] * size + rows
                for k in range(size - 1, 0, -1):
                    tree[k] = tree[2 * k] | tree[2 * k + 1]
            i, j = i + size, j + size
            while i < j:
                if i & 1:
                    out |= tree[i]
                    i += 1
                if j & 1:
                    j -= 1
                    out |= tree[j]
                i >>= 1
                j >>= 1
        return out


# ── ambiguity (§5.5) ──────────────────────────────────────────


def width(a: Automaton, step: Callable[[int], object]) -> int:
    """The width of a pattern (§7.5): its co-live graph's degeneracy plus one. Raises `Ambiguous` for a pattern that
    gives some text two readings.

    `build` has found two readings of the empty text of a part, and two edges to one target with different tags.
    Every state is on a reading of some text: the start leads to every position, and every position to a final
    state, as no character set is empty. So some text has two readings exactly when two different states that one
    text reaches lead into one state, or are both final: the masked pair search (`_paired`).
    """
    left = _paired(_Graph.of(a), step)
    for x, row in enumerate(left):
        left[x] = row & ~(1 << x)
    degree = [row.bit_count() for row in left]
    step(len(left) + sum(degree))
    # A position with the fewest neighbours is taken away, again and again: `by_degree` holds them by how many they
    # had when they were put there, so an entry whose position has fewer by now, or is gone, is skipped.
    by_degree: list[list[int]] = [[] for _ in range(max(degree, default=0) + 1)]
    for x, d in enumerate(degree):
        by_degree[d].append(x)
    most = d = 0
    taken = 0
    while d < len(by_degree):
        if not by_degree[d]:
            d += 1
            continue
        x = by_degree[d].pop()
        if degree[x] != d or taken >> x & 1:
            continue
        taken |= 1 << x
        most = max(most, d)
        if d:
            for y in _bits(left[x] & ~taken):
                degree[y] -= 1
                by_degree[degree[y]].append(y)
            d -= 1
    return most + 1


def _paired(g: _Graph, step: Callable[[int], object]) -> list[int]:
    """The masked pair search of rules.md §9.6 (the note's part 3), on rows of bits: for each position, the row of
    those that some text reaches together with it, itself included. Raises `Ambiguous` with a text that has two
    readings. At most 2(P + 1)² row operations.

    From the pair `(start, start)`, for each pair `(p, q)` found (`work`, in the order found):

    - if `p != q` and `T(p) ∧ T(q)` isn't empty, two paths meet: ambiguous;
    - for each `x` in `T(p) ∧ ¬taken[q]`, the row `(x, q)`, taken once: each `y` in `T(q) ∧ meets(x) ∧ ¬seen[x]`
      is a new pair `(x, y)`, ambiguous if `x != y` and both are final.

    The pairs found from `(p, q)` through `x` don't depend on `p`; the test `T(p) ∧ T(q)` catches a meeting through
    an `x` taken earlier for `q`. A position whose set meets no other's (`alone`) gives at most the pair `(x, x)`:
    those are taken all at once, a row operation for all of them.
    """
    n = len(g.positions)
    start, targets, finals, positions = n, g.targets, g.finals, g.positions
    step(4 * sum(map(len, positions)))  # where a range starts and ends, and the row there
    cover = _Cover.of(positions)
    meets_of = {r: cover.meeting(r, step) for r in set(positions)}
    meets = [meets_of[r] for r in positions]
    alone = _row(x for x in range(n) if meets[x] == 1 << x)
    taken = [0] * (n + 1)
    """For each state `q`, the positions `x` whose row `(x, q)` is taken."""
    seen = [0] * n
    """For each position `x`, the positions `y` it is paired with (both orders of each pair)."""
    twice = 0
    """The positions `x` paired with themselves."""
    # The pairs found, in the order found (breadth first), and the index of the pair each was found from.
    left, right, source = [start], [start], [-1]

    def ambiguous(i: int, rest: str = "") -> Ambiguous:
        """The text that reaches the `i`th pair found, then `rest`, has two readings."""
        chars: list[str] = []
        while i > 0:
            chars.append(_common(positions[left[i]], positions[right[i]]))
            i = source[i]
        return Ambiguous(f"the text '{quote(''.join(reversed(chars)) + rest)}' has two readings")

    i = rows = counted = 0
    while i < len(left):
        p, q = left[i], right[i]
        tq = targets[q]
        if p != q and targets[p] & tq:
            z = _lowest(targets[p] & tq)
            raise ambiguous(i, _sample(positions[z]) + g.text(g.route(z, finals)))
        i += 1
        if not (xs := targets[p] & ~taken[q]):
            continue
        rows += xs.bit_count()
        if rows > 1024:
            step(rows + i - counted)
            rows, counted = 0, i
        taken[q] |= xs
        if lone := xs & alone:
            new = lone & tq & ~twice
            twice |= new
            for x in _bits(new):
                seen[x] |= 1 << x
                left.append(x)
                right.append(x)
                source.append(i - 1)
            xs ^= lone
        while xs:  # each `x`, inline: this is the inner loop
            low = xs & -xs
            xs ^= low
            x = low.bit_length() - 1
            row = tq & meets[x] & ~seen[x]
            if not row:
                continue
            seen[x] |= row
            if finals & low and (both := row & finals & ~low):
                left.append(x)
                right.append(_lowest(both))
                source.append(i - 1)
                raise ambiguous(len(left) - 1)
            if row & low:
                twice |= low
            while row:
                bit = row & -row
                row ^= bit
                y = bit.bit_length() - 1
                seen[y] |= low
                left.append(x)
                right.append(y)
                source.append(i - 1)
    step(rows + i - counted)
    return seen


def tag_problem(a: Automaton) -> str | None:
    """Why a tag clause's pattern accepts more than tags (§4.3), or None."""
    if a.finals >> a.start & 1:
        return "it accepts the empty text"
    for q in _bits(a.targets[a.start]):
        if not subset(a.positions[q], TAG_FIRST):
            return f"a tag starts with a capital letter A-Z, and it accepts '{quote(_sample(a.positions[q]))}' first"
    for q in _bits(reduce(int.__or__, a.targets[: a.start], 0)):
        if not subset(a.positions[q], TAG_REST):
            bad = next(chr(c) for lo, hi in a.positions[q] for c in range(lo, hi + 1) if not contains(TAG_REST, c))
            return f"a tag has only A-Z, a-z, 0-9 and _, and it accepts '{quote(bad)}'"
    return None


_BLOCK = 256
"""The characters between two rows that a match keeps to follow its reading back; it reads the
rows between them again, so that a long text costs little memory."""

_ROWS = 4096
"""The most rows a matcher's lazy DFA keeps (§9.6) before it starts again empty."""


class _Dfa:
    """A matcher's cache (a lazy DFA, §9.6). Each row reached has an id; for each id, the id of the row
    after it for each class of characters (-1: not computed yet, 0: the dead row), and the steps back
    taken from it. New rows are added under a lock."""

    __slots__ = ("back", "classes", "ids", "lock", "most", "rows", "table")

    def __init__(self, classes: int, most: int) -> None:
        self.classes = classes
        self.most = most
        """The cells of the table, and the steps back, above which it is dropped."""
        self.rows = [0]
        self.ids = {0: 0}
        self.table = [[0] * classes]
        self.back: dict[int, tuple[int, TagSeq]] = {}
        """For `id * stride + x`, `x` a state on a reading, the state before it in the row `id`, and the
        tags of its edge to `x`, reversed."""
        self.lock = Lock()

    @property
    def full(self) -> bool:
        n = len(self.rows)
        return n > _ROWS or n * self.classes > self.most or len(self.back) > self.most

    def id(self, row: int) -> int:
        """The id of a row, given now if it is new."""
        if (n := self.ids.get(row)) is None:
            with self.lock:
                if (n := self.ids.get(row)) is None:
                    n = len(self.rows)
                    self.rows.append(row)
                    self.table.append([-1] * self.classes)
                    self.ids[row] = n
        return n


class Matcher:
    """Reads a text once by the automaton of an unambiguous pattern (§9.2, §9.6).

    The states a text reaches are one row per character. `match` gives the one reading's tag events
    with their offsets (in code points), or None. It follows the reading back from its final state:
    in an unambiguous pattern, each state on it has one predecessor in the row before.

    Rows are cached as a lazy DFA (§9.6, `_Dfa`) over classes of characters: the code points between
    two ends of the positions' sets that the same positions read, class 0 read by none. The cache is bounded by
    `cost`, that of the pattern's use, and dropped when it is over: a match looks at each block of characters.
    """

    __slots__ = (
        "ascii",
        "class_rows",
        "dfa",
        "edge_tags",
        "final_tags",
        "finals",
        "intervals",
        "most",
        "start",
        "starts",
        "step",
        "stride",
        "tagged",
        "targets",
    )

    def __init__(self, a: Automaton, cost: int) -> None:
        g = _Graph.of(a)
        self.step = g.step
        cover = _Cover.of(a.positions)
        classes: dict[int, int] = {0: 0}
        self.starts = cover.starts
        self.intervals = [classes.setdefault(r, len(classes)) for r in cover.rows]
        """The class of each interval of the cover."""
        self.class_rows = list(classes)
        """The row of the positions that read each class."""
        ascii = [self.class_of(c) for c in range(128)]
        self.ascii = bytes(ascii) + bytes(128) if len(classes) < 256 else None
        """For ASCII text, `bytes.translate`'s table from characters to classes (if fewer than 256)."""
        self.start = 1 << g.start
        self.stride = g.start + 1
        self.finals = g.finals
        self.final_tags: dict[int, TagSeq] = a.final_tags
        self.edge_tags = a.edge_tags
        self.tagged = bool(a.tags)
        """Without tags, there is nothing to follow back."""
        self.targets = g.targets
        self.most = 1024 + 8 * cost
        self.dfa = _Dfa(len(classes), self.most)

    def class_of(self, c: int) -> int:
        k = bisect_right(self.starts, c) - 1
        return self.intervals[k] if k >= 0 else 0

    def classes(self, text: str) -> Sequence[int]:
        """The class of each character of `text`."""
        if self.ascii is not None and text.isascii():
            return text.encode("ascii").translate(self.ascii)
        return [self.class_of(ord(ch)) for ch in text]

    def key(self, text: str) -> bytes | None:
        """The classes of a short ASCII text, as bytes: texts with the same classes have the same match."""
        if self.ascii is not None and len(text) <= _BLOCK and text.isascii():
            return text.encode("ascii").translate(self.ascii)
        return None

    def after(self, dfa: _Dfa, s: int, cls: int) -> int:
        """The id of the row after the row `s` for a character of the class `cls`, computed and cached."""
        n = dfa.table[s][cls] = dfa.id(self.step(dfa.rows[s]) & self.class_rows[cls])
        return n

    def read(self, dfa: _Dfa, s: int, classes: Iterable[int]) -> list[int] | None:
        """The ids of the rows from `s` and after each character, by its class; None once no state is left."""
        table, after = dfa.table, self.after
        out = [s]
        for cls in classes:
            nxt = table[s][cls]
            if nxt <= 0:
                if not nxt:
                    return None
                nxt = after(dfa, s, cls)
                if not nxt:
                    return None
            s = nxt
            out.append(s)
        return out

    def match(self, text: str, classes: Sequence[int] | None = None) -> list[tuple[int, int]] | None:
        """The tag events of the one reading of `text`, or None; `classes` are its characters' classes, if known."""
        if classes is None:
            classes = self.classes(text)
        row = self.start
        kept: list[int] = []  # the row before each block of characters
        dfa, last = self.dfa, [0]
        for begin in range(0, len(classes) or 1, _BLOCK):
            dfa = self.cache()
            kept.append(row)
            if (ids := self.read(dfa, dfa.id(row), classes[begin : begin + _BLOCK])) is None:
                return None
            last, row = ids, dfa.rows[ids[-1]]
        end = row & self.finals
        if not end:
            return None
        return self.reading(classes, kept, dfa, last, _lowest(end)) if self.tagged else []

    def cache(self) -> _Dfa:
        if self.dfa.full:
            self.dfa = _Dfa(len(self.class_rows), self.most)
        return self.dfa

    def before(self, dfa: _Dfa, s: int, x: int) -> tuple[int, TagSeq]:
        """The state before `x` in the row `s` on a reading, and the tags of its edge to `x`, reversed."""
        p = next(p for p in _bits(dfa.rows[s]) if self.targets[p] >> x & 1)
        tags = self.edge_tags[p]
        step = dfa.back[s * self.stride + x] = p, () if tags is None else tags.to(x)[::-1]
        return step

    def reading(
        self, classes: Sequence[int], kept: list[int], dfa: _Dfa, ids: list[int] | None, x: int
    ) -> list[tuple[int, int]]:
        """The tag events of the reading of a text that ends at the state `x`, block by block from the last, whose
        rows are `ids` of `dfa`, with the rows `kept` before each block."""
        events = [(t, len(classes)) for t in reversed(self.final_tags.get(x, ()))]
        before, stride = self.before, self.stride
        for b in reversed(range(len(kept))):
            begin = b * _BLOCK
            if ids is None:
                dfa = self.cache()
                ids = self.read(dfa, dfa.id(kept[b]), classes[begin : begin + _BLOCK])
            assert ids is not None
            back = dfa.back
            for i in range(len(ids) - 2, -1, -1):
                s = ids[i]
                p, tags = back.get(s * stride + x) or before(dfa, s, x)
                if tags:
                    events += [(t, begin + i) for t in tags]
                x = p
            ids = None
        events.reverse()
        return events
