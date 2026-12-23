"""Opt-in host types (codecs, spec §13.4). Each keeps less than the haus value,
so encoding what it decoded can give a different value (another hash): the
application chooses them explicitly.

    schema = haus.compile(sources).with_codec(schema.instant_as_datetime)
"""

from __future__ import annotations

import datetime as dt
import re
from decimal import Decimal, InvalidOperation
from typing import Final

from ._decode import Codec
from ._host import Date, Instant
from ._host import Decimal as HausDecimal

_FRACTION: Final = re.compile(r"(\.[0-9]{6})[0-9]+")


def _to_decimal(value: HausDecimal) -> Decimal:
    try:
        return Decimal(value)
    except InvalidOperation:
        raise ValueError("not a decimal") from None


def _from_decimal(value: object) -> object:
    if not isinstance(value, Decimal) or not value.is_finite():
        raise TypeError("expected a finite decimal.Decimal")
    return value


decimal_as_decimal: Final[Codec[Decimal]] = Codec("prelude#Decimal", _to_decimal, _from_decimal)
"""`Decimal` as `decimal.Decimal`. Drops the spelling of the exponent.

`decimal.Decimal` keeps the scale (`19.90`) and `-0`, but not how the exponent was written: `15e2` and
`1.5e3` are both `Decimal('1.5E+3')`, written back as `1.5e3`. Its `==` also ignores scale
(`Decimal("19.90") == Decimal("19.9")`), unlike haus (§3)."""


def _from_date(value: object) -> Date:
    if not isinstance(value, dt.date) or isinstance(value, dt.datetime):
        raise TypeError("expected a datetime.date")
    return Date(value.isoformat())


date_as_date: Final[Codec[dt.date]] = Codec("std/time#Date", dt.date.fromisoformat, _from_date)
"""std/time `Date` as `datetime.date`. Keeps the value; rejects the year 0000, which Python lacks."""


def _to_datetime(value: Instant) -> dt.datetime:
    return dt.datetime.fromisoformat(_FRACTION.sub(r"\1", value))


def _from_datetime(value: object) -> Instant:
    if not isinstance(value, dt.datetime) or value.utcoffset() is None:
        raise TypeError("expected an aware datetime.datetime")
    text = value.isoformat()
    return Instant(text.removesuffix("+00:00") + "Z" if value.utcoffset() == dt.timedelta(0) else text)


instant_as_datetime: Final[Codec[dt.datetime]] = Codec("std/time#Instant", _to_datetime, _from_datetime)
"""std/time `Instant` as an aware `datetime.datetime`. Keeps the instant and its offset.

Drops: digits of the fraction beyond microseconds (truncated), the spelling of the fraction (`.25` is
written `.250000`), and `Z` versus `+00:00` (written `Z`). Rejects the year 0000."""
