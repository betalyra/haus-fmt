"""The Python values a schema decodes to, where Python has no type of its own
(spec §15): `Maybe`, variants, unknown values and secrets. Frozen and
matchable:

    >>> from haus.schema import Nothing, Some, Tagged
    >>> def describe(x: object) -> str:
    ...     match x:
    ...         case Some(Nothing()):
    ...             return "Some(None)"
    ...         case Nothing():
    ...             return "None"
    ...         case Tagged("Circle", {"r": r}):
    ...             return f"a circle of radius {r}"
    ...         case _:
    ...             return "something else"
    >>> describe(Some(Nothing())), describe(Nothing()), describe(Tagged("Circle", {"r": 1.5}))
    ('Some(None)', 'None', 'a circle of radius 1.5')
"""

from __future__ import annotations

from collections.abc import Mapping
from copy import deepcopy
from dataclasses import dataclass
from typing import Generic, Never, NewType, SupportsIndex, TypeAlias, TypeVar

from ._scan import NORMALIZED_NUMBER, quote_for_message
from ._value import Variant

A = TypeVar("A")

# ── distinct text host types (R8, spec §13.4) ────────────────

Decimal = NewType("Decimal", str)
"""A haus `Decimal` as its exact normalized literal text (`"19.90"`, `"1.5e3"`, `"-0"`).

Distinct from plain `str` for static type checkers with zero runtime cost. Build one with `make_decimal`."""

Date = NewType("Date", str)
"""A `std/time` `Date` as its checked `YYYY-MM-DD` text (`"2026-11-13"`). Build one with `make_date`."""

Time = NewType("Time", str)
"""A `std/time` `Time` as its checked `hh:mm:ss[.f]` text (`"14:30:00.250"`). Build one with `make_time`."""

DateTime = NewType("DateTime", str)
"""A `std/time` `DateTime` as its checked local date-time text (`"2026-11-09T14:30:00"`).

Build one with `make_date_time`."""

Instant = NewType("Instant", str)
"""A `std/time` `Instant` as its checked UTC/offset timestamp text (`"2026-11-09T14:30:00Z"`).

Build one with `make_instant`."""

ZonedDateTime = NewType("ZonedDateTime", str)
"""A `std/time` `ZonedDateTime` as its checked RFC 9557 zoned timestamp text.

Build one with `make_zoned_date_time`."""

Duration = NewType("Duration", str)
"""A `std/time` `Duration` as its checked ISO 8601 duration text (`"PT1H30M"`). Build one with `make_duration`."""

YearMonth = NewType("YearMonth", str)
"""A `std/time` `YearMonth` as its checked `YYYY-MM` text (`"2026-11"`). Build one with `make_year_month`."""

TimeZone = NewType("TimeZone", str)
"""A `std/time` `TimeZone` as its checked time zone text (`"Europe/Lisbon"`, `"+01:00"`).

Build one with `make_time_zone`."""


def _check_str(value: object) -> str:
    if not isinstance(value, str):
        raise TypeError(f"expected a str, got {type(value).__name__}")
    return value


def _make_time(name: str, text: object) -> str:
    s = _check_str(text)
    from ._decode import _time_rules  # pyright: ignore[reportPrivateUsage]

    if (message := _time_rules()[name].check(Tagged(name, (s,)))) is not None:
        raise ValueError(f'"{quote_for_message(s)}" is not a valid {name}: {message}')
    return s


def make_decimal(text: str) -> Decimal:
    """Validate an exact normalized haus `Decimal` literal (no normalizing: `"1E+05"` and `"1_000"` are rejected)."""
    s = _check_str(text)
    if NORMALIZED_NUMBER.fullmatch(s) is None:
        raise ValueError(f'"{quote_for_message(s)}" is not a normalized haus Decimal literal')
    return Decimal(s)


def make_date(text: str) -> Date:
    """Validate an exact `std/time` `Date` spelling (`YYYY-MM-DD`)."""
    return Date(_make_time("Date", text))


def make_time(text: str) -> Time:
    """Validate an exact `std/time` `Time` spelling (`hh:mm:ss[.f]`)."""
    return Time(_make_time("Time", text))


def make_date_time(text: str) -> DateTime:
    """Validate an exact `std/time` `DateTime` spelling (`YYYY-MM-DDThh:mm:ss[.f]`)."""
    return DateTime(_make_time("DateTime", text))


def make_instant(text: str) -> Instant:
    """Validate an exact `std/time` `Instant` spelling (`YYYY-MM-DDThh:mm:ss[.f](Z|±hh:mm)`)."""
    return Instant(_make_time("Instant", text))


def make_zoned_date_time(text: str) -> ZonedDateTime:
    """Validate an exact `std/time` `ZonedDateTime` spelling (`...[<zone>]`)."""
    return ZonedDateTime(_make_time("ZonedDateTime", text))


def make_duration(text: str) -> Duration:
    """Validate an exact `std/time` `Duration` spelling (`[-]P...`)."""
    return Duration(_make_time("Duration", text))


def make_year_month(text: str) -> YearMonth:
    """Validate an exact `std/time` `YearMonth` spelling (`YYYY-MM`)."""
    return YearMonth(_make_time("YearMonth", text))


def make_time_zone(text: str) -> TimeZone:
    """Validate an exact `std/time` `TimeZone` spelling (IANA name or `±hh:mm`)."""
    return TimeZone(_make_time("TimeZone", text))


@dataclass(frozen=True, slots=True)
class Some(Generic[A]):
    """`Some(x)` of a `Maybe a`."""

    value: A


@dataclass(frozen=True, slots=True)
class Nothing:
    """`None` of a `Maybe a`. Not Python's `None`, so `Some(Nothing())` and `Nothing()` stay apart."""


Maybe: TypeAlias = Some[A] | Nothing
"""`Maybe a`: `Some(value)` or `Nothing()`."""


@dataclass(frozen=True, slots=True)
class Tagged:
    """A case a variant type lists, decoded:

    | Case in the schema       | Data            | Python                              |
    |--------------------------|-----------------|-------------------------------------|
    | `Empty`                  | `Empty`         | `Tagged("Empty")`                   |
    | `Circle { r: Float64 }`  | `Circle { r: 1 }` | `Tagged("Circle", {"r": 1.0})`    |
    | `Point Float64 Float64`  | `Point(1, 2)`   | `Tagged("Point", (1.0, 2.0))`       |

    A record case by name (`Circle Disc` with `type Disc = { r: Float64 }`, spec §15) is the same as
    `Circle { r: Float64 }`. A type parameter is not a record case: `Ok a` is `Tagged("Ok", (x,))`.
    """

    tag: str
    payload: tuple[object, ...] | Mapping[str, object] = ()
    """`()` without payload, a dict of fields for a record case, a tuple of arguments for `Tag A B`."""


@dataclass(frozen=True, slots=True)
class Unknown:
    """A tag an open variant doesn't list, kept exactly as parsed (spec §15). Untrusted data."""

    value: Variant

    @property
    def tag(self) -> str:
        return self.value.tag


_REDACTED = "<redacted>"


class Secret(Generic[A]):
    """A value that must not end up in logs (`Secret a`, spec §15): an API key, a password.

    `str`, `repr`, f-strings and logging show `<redacted>`; `expose()` gives the value out.
    Secrets are equal only to themselves, so comparing them reveals nothing either, nor does their hash.
    A copy (`copy`, `dataclasses.asdict`) is a secret too. Pickling one is a `TypeError`: a pickle is
    data that leaves the program, as JSON is, which has no form for a secret either.

        >>> key = Secret("sk-123")
        >>> key, str(key), f"{key}"
        (Secret(<redacted>), '<redacted>', '<redacted>')
        >>> key.expose()
        'sk-123'
    """

    __slots__ = ("__value",)

    def __init__(self, value: A) -> None:
        self.__value = value

    def expose(self) -> A:
        """The hidden value. The only way to get it."""
        return self.__value

    def __repr__(self) -> str:
        return f"Secret({_REDACTED})"

    def __str__(self) -> str:
        return _REDACTED

    def __format__(self, spec: str) -> str:
        return _REDACTED

    def __dir__(self) -> list[str]:
        """Without the attribute that holds the value, which tools that inspect objects would read."""
        return [name for name in super().__dir__() if name != "_Secret__value"]

    def __copy__(self) -> Secret[A]:
        return self

    def __deepcopy__(self, memo: dict[int, object]) -> Secret[A]:
        return Secret(deepcopy(self.__value, memo))

    def __reduce_ex__(self, protocol: SupportsIndex) -> Never:
        raise TypeError("a Secret isn't pickled, as that would write its value: expose() it to save it on purpose")

    def __getstate__(self) -> Never:
        self.__reduce_ex__(0)
