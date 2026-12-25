"""The load cost of a schema (core §14, "The load cost"; rules.md §7): counted before the work it stands for."""

from __future__ import annotations

from dataclasses import dataclass

MAX_LOAD_COST = 1 << 24
"""The most a schema may cost to load, all its files together."""
_ENTRY = 32
MANY = 1 << 32
"""Counts stop growing here, far over any limit: a count of counts can be exponential in the text."""


@dataclass(slots=True)
class LoadCost:
    """What a schema costs so far: the entries of its types and rules, and `P * (P + R)` for each use of a pattern."""

    entries: int = 0
    pairs: int = 0
    limited: bool = True
    """False for a standard module, which costs a schema nothing."""

    @property
    def total(self) -> int:
        return _ENTRY * self.entries + self.pairs

    def add(self, entries: int, pairs: int = 0) -> bool:
        """Counts them; whether the schema is over the budget with them."""
        self.entries += entries
        self.pairs += pairs
        return self.limited and self.total > MAX_LOAD_COST
