"""The load cost of a schema (core §14, "The load cost"; rules.md §7): counted before the work it stands for; and the
meter of that work (core §14, "A meter for loading")."""

from __future__ import annotations

from collections.abc import Callable
from dataclasses import dataclass, field
from typing import Never

from .._error_codes import ErrorCode
from .._scan import quote_for_message as quote

MAX_LOAD_COST = 1 << 24
"""The most a schema may cost to load, all its files together."""
_ENTRY = 32
MANY = 1 << 32
"""Counts stop growing here, far over any limit: a count of counts can be exponential in the text."""
_STEPS = 16
"""The most steps for each character of the schema's files and each unit of its load cost; at most 4.7 are measured (a
set of 1000 runs that many patterns use)."""
_FREE_STEPS = 65_536
"""Steps that any schema may take besides."""
_SHOWN = 3
"""So many of the dearest definitions a message names."""


@dataclass(slots=True)
class _Paid:
    """A type, named pattern or character set, and what was paid for it."""

    of: object
    """What tells it from others: a type's id, or the `id` of another definition."""
    name: str
    cost: int


@dataclass(slots=True)
class LoadCost:
    """What a schema costs so far: the entries of its types and rules, and `P * (P + R)` for each use of a pattern; and
    the steps that loading it took."""

    characters: int
    """The length of its files."""
    fail: Callable[[ErrorCode, str, int], Never]
    """Fails in the file that is being loaded, at a position."""
    pos: int = 0
    """The definition that is being loaded."""
    entries: int = 0
    pairs: int = 0
    limited: bool = True
    """False for a standard module, which costs a schema nothing."""
    steps: int = 0
    most: int = 0
    """The steps allowed when `allowed` was last asked."""
    now: _Paid | None = None
    """The definition that is being paid for."""
    dearest: list[_Paid] = field(default_factory=list[_Paid])
    """Those before it, dearest first: one more than a message names, as the one paid for now may be among them."""

    @property
    def total(self) -> int:
        return _ENTRY * self.entries + self.pairs

    def add(self, entries: int, pairs: int = 0) -> bool:
        """Counts them; whether the schema is over the budget with them."""
        self.entries += entries
        self.pairs += pairs
        if self.now is not None:
            self.now.cost += _ENTRY * entries + pairs
        return self.limited and self.total > MAX_LOAD_COST

    def turn(self, of: object, name: str, entries: int = 0) -> None:
        """What is paid from here on is for the definition `name`, for which `entries` are paid already."""
        done = self.now
        if done is not None and done.of == of:
            return
        self.now = _Paid(of, name, _ENTRY * entries)
        if done is None or done.cost == 0 or (len(self.dearest) > _SHOWN and done.cost <= self.dearest[-1].cost):
            return  # most definitions
        dearest = [p for p in self.dearest if p.of != done.of]
        place = next((i for i, p in enumerate(dearest) if p.cost < done.cost), len(dearest))
        dearest.insert(place, done)
        self.dearest = dearest[: _SHOWN + 1]

    def reason(self) -> str:
        """Why a schema over the budget doesn't load."""
        now = self.now
        others = [p for p in self.dearest if now is None or p.of != now.of][:_SHOWN]
        by = "" if now is None else f" with {quote(now.name)}"
        dearest = ", ".join(f"{quote(p.name)} ({p.cost:,})" for p in others)
        return f"the schema costs too much to load: {self.total:,}{by}, at most {MAX_LOAD_COST:,} (spec §14)" + (
            f". The dearest so far: {dearest}" if dearest else ""
        )

    def allowed(self) -> int:
        """The most steps that loading may have taken by now."""
        return _STEPS * (self.characters + self.total) + _FREE_STEPS

    def step(self, turns: int) -> None:
        """Counts turns of the loops that load. No schema takes more than `allowed`: it is a mistake in this package."""
        self.steps += turns
        if self.steps > self.most:
            self.most = self.allowed()
            if self.steps > self.most:
                self.fail(
                    "step-budget",
                    f"loading took more than {self.most} steps, the most that this schema may take: a mistake in the"
                    " binding, please report it",
                    self.pos,
                )

    def again(self, fail: Callable[[ErrorCode, str, int], Never] | None = None) -> LoadCost:
        """The meter of building more from a schema that is loaded, as long as loading it was."""
        return LoadCost(self.characters, fail or self.fail, 0, self.entries, self.pairs, self.limited)
