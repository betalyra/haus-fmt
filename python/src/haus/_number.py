"""Number literals built in code (spec §11): normalized as the parser would when a
`Number` is built, and checked against the limits as they are written.

    >>> normalize_number("1E+05"), normalize_number("0xFF"), normalize_number("1.")
    ('1e5', '255', None)
"""

from __future__ import annotations

import re
from decimal import Decimal
from typing import Final

from ._error_codes import ErrorCode
from ._limits import DEFAULT_LIMITS, UNLIMITED, Limits
from ._parser import Parser
from ._scan import BIN_LITERAL, HEX_LITERAL, NORMALIZED_NUMBER

INTEGER: Final = re.compile(r"-?[0-9]+")
"""A normalized literal that is a whole number: digits with an optional `-` (`-0` included)."""

_EXPONENT = re.compile(r"e-?([0-9]+)$")


def normalize_number(text: str, limits: Limits = DEFAULT_LIMITS) -> str | None:
    """The normalized text of one number literal (`1_000` → `1000`), or None if `text` isn't one."""
    if NORMALIZED_NUMBER.fullmatch(text):
        return text
    return Parser(text, limits).number_literal()


def built_number(text: str, limits: Limits) -> str | tuple[ErrorCode, str] | None:
    """The normalized literal of a number given in any spelling, if it is within the number limits as it is written
    then (spec §11); else why not, as `number_limit_issue`, or None for text that isn't a number literal."""
    for literal, bits in ((HEX_LITERAL, 4), (BIN_LITERAL, 1)):
        if (m := literal.fullmatch(text)) is not None:
            digits = len(m[1].replace("_", "").lstrip("0"))
            # At least 2**(bits * (digits - 1)), so longer than the limit in decimal whatever the digits are: refused
            # before it is converted. log10(2) is a little over 0.30102999.
            if bits * (digits - 1) * 30102999 >= limits.max_number_length * 10**8:
                return _too_long(limits)
    if (normalized := normalize_number(text, UNLIMITED)) is None:
        return None
    return number_limit_issue(normalized, limits) or normalized


def to_int(text: str) -> int:
    """A whole-number literal as an `int`, also beyond CPython's 4300-digit limit of `int(str)`."""
    return int(text) if len(text) < 4000 else int(Decimal(text))


def int_text(n: int) -> str:
    """`str(n)`, also beyond CPython's 4300-digit limit."""
    return str(n) if n.bit_length() < 13000 else str(Decimal(n))


def _too_long(limits: Limits) -> tuple[ErrorCode, str]:
    return "number-too-long", f"number literal longer than {limits.max_number_length} characters"


def number_limit_issue(text: str, limits: Limits) -> tuple[ErrorCode, str] | None:
    """Why the normalized number `text` is outside `limits` (its code and message), or None.

    Parsed numbers are always within.
    """
    # The length first, as a parser meets it (spec §7): a literal too long with an exponent too large is too long.
    if len(text) > limits.max_number_length:
        return _too_long(limits)
    if (m := _EXPONENT.search(text)) and (len(m[1]) > 15 or int(m[1]) > limits.max_exponent):
        return "exponent-too-large", f"exponent larger than {limits.max_exponent}"
    return None
