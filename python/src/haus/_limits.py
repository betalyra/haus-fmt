"""The limits of spec §7: what a parser, a JSON reader, a constructor, an encoder and a formatter accept."""

from __future__ import annotations

from dataclasses import dataclass
from typing import Final, cast

from ._errors import HausLimitsError

MAX_SUPPORTED_DEPTH: Final = 512
"""The deepest nesting this binding supports (spec §7): 512 levels.

No path over a value needs Python's call stack for its nesting, and none changes Python's
recursion limit, which is the application's: this many levels work from any caller that
leaves 175 frames. A `max_depth` above it is rejected when the `Limits` are made.
"""


@dataclass(frozen=True, slots=True, kw_only=True)
class Limits:
    """Resource limits (spec §7): enforced while parsing, reading JSON and formatting, by the constructors of
    values, and by the encoders with a schema.

    A value is within the limits it was built or read with, so the canonical form, hashing and the writers of
    values have none, but for the length of pretty text (spec §11).

    Raises `HausLimitsError` (a `ValueError`, code `unsupported-depth`) for a `max_depth` above
    `MAX_SUPPORTED_DEPTH` (512), or not a whole number.
    """

    max_depth: int = 256
    """Nesting depth of records, arrays and payloads: at most `MAX_SUPPORTED_DEPTH` (512)."""
    max_number_length: int = 1000
    """Characters in one number literal, including sign, separators and exponent."""
    max_exponent: int = 6144
    """Largest absolute exponent: 6144 allows `1e6144` but not `1e6145`."""
    max_text_length: int = 16 * 1024 * 1024
    """Characters (code points) of a text given whole, of one value of a stream (from comma to comma, whitespace
    and comments included), of one line of JSON Lines, and of a value built in code as it is written: its
    canonical form, plus 2 for the comma and line break after it. Also of formatted text. More is `text-too-long`."""

    def __post_init__(self) -> None:
        depth = cast("object", self.max_depth)  # whatever the caller passed
        if isinstance(depth, bool) or not isinstance(depth, int) or depth < 0:
            raise HausLimitsError(f"max_depth must be a whole number from 0 to {MAX_SUPPORTED_DEPTH}, not {depth!r}")
        if depth > MAX_SUPPORTED_DEPTH:
            raise HausLimitsError(
                f"max_depth {depth} is above {MAX_SUPPORTED_DEPTH}, the deepest nesting this binding supports (spec §7)"
            )


DEFAULT_LIMITS: Final = Limits()

UNLIMITED: Final = Limits(max_number_length=1 << 62, max_exponent=1 << 62, max_text_length=1 << 62)
"""Limits with which the parser reads a number literal of any length, and an exponent of any size, also beyond
`max_exponent`: for numbers built in code, which are checked as they are written (spec §11)."""
