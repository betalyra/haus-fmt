"""The load cost of a schema (core §14, "The load cost"; rules.md §7): counted before the work it stands for; and the
meter of that work (core §14, "A meter for loading")."""

from __future__ import annotations

from collections.abc import Callable
from dataclasses import dataclass
from typing import Never

from .._error_codes import ErrorCode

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

    @property
    def total(self) -> int:
        return _ENTRY * self.entries + self.pairs

    def add(self, entries: int, pairs: int = 0) -> bool:
        """Counts them; whether the schema is over the budget with them."""
        self.entries += entries
        self.pairs += pairs
        return self.limited and self.total > MAX_LOAD_COST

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
