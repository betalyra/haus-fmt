"""Sets of code points, as sorted disjoint inclusive ranges: what a position of a pattern reads (rules.md §5.1, §5.2).

>>> union(BUILTIN["digit"], ((ord("a"), ord("f")),))
((48, 57), (97, 102))
>>> contains(BUILTIN["alnum"], ord("_"))
False
"""

from __future__ import annotations

from bisect import bisect_right
from collections.abc import Iterable
from typing import TypeAlias

Ranges: TypeAlias = tuple[tuple[int, int], ...]

_DIGIT = (0x30, 0x39)
_UPPER = (0x41, 0x5A)
_LOWER = (0x61, 0x7A)

BUILTIN: dict[str, Ranges] = {
    "digit": (_DIGIT,),
    "upper": (_UPPER,),
    "lower": (_LOWER,),
    "alpha": (_UPPER, _LOWER),
    "alnum": (_DIGIT, _UPPER, _LOWER),
}
"""The built-in character sets (§5.1)."""

TAG_FIRST: Ranges = (_UPPER,)
TAG_REST: Ranges = (_DIGIT, _UPPER, (0x5F, 0x5F), _LOWER)
"""`[A-Z]` and `[A-Za-z0-9_]`: the characters of a tag (§4.3)."""


def union(*sets: Iterable[tuple[int, int]]) -> Ranges:
    spans = sorted(r for s in sets for r in s)
    out: list[tuple[int, int]] = []
    for lo, hi in spans:
        if out and lo <= out[-1][1] + 1:
            out[-1] = (out[-1][0], max(out[-1][1], hi))
        else:
            out.append((lo, hi))
    return tuple(out)


def contains(s: Ranges, c: int) -> bool:
    """Whether `c` is in `s`: a binary search over its ranges (rules.md §9.6)."""
    k = bisect_right(s, (c, 0x10FFFF + 1)) - 1
    return k >= 0 and s[k][0] <= c <= s[k][1]


def intersection(a: Ranges, b: Ranges) -> Ranges:
    out: list[tuple[int, int]] = []
    i = j = 0
    while i < len(a) and j < len(b):
        lo, hi = max(a[i][0], b[j][0]), min(a[i][1], b[j][1])
        if lo <= hi:
            out.append((lo, hi))
        if a[i][1] < b[j][1]:
            i += 1
        else:
            j += 1
    return tuple(out)


def subset(a: Ranges, b: Ranges) -> bool:
    return intersection(a, b) == a


def range_problem(lo: str, hi: str) -> str | None:
    """Why `"lo".."hi"` is no range (§5.1), or None: one code point each end, of one class, in order."""
    if len(lo) != 1 or len(hi) != 1:
        return "each end of a range is one character"
    a, b = ord(lo), ord(hi)
    same = any(x[0] <= a <= x[1] and x[0] <= b <= x[1] for x in (_DIGIT, _UPPER, _LOWER)) or (a >= 0x80 and b >= 0x80)
    if not same:
        return (
            "the ends of a range are both digits, both lowercase or both uppercase ASCII letters, or both beyond ASCII"
        )
    if a > b:
        return "a range's first end is not after its second"
    return None
