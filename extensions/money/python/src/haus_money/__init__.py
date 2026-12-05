"""Deprecated: `@haus-fmt/money` is built into `haus` (packages.md §3), its rule with it, and this package only
gives what is left for programs written against it. It is no longer published.

    import haus

    s = haus.compile(haus.read_sources("order.schema.haus"))      # @haus-fmt/money built in
    s.decode("Order", "{ total: Money(19.90, Eur) }")             # HausDecodeError, rule-rejected

`Currency`'s rule is written in the package's schema.haus, in the rule language, and `haus` checks it on every
value (packages.md §6). `iso` is a codec that gives a `Currency` as its tag, a `str` (`"EUR"`), where the
schema alone gives an `Unknown`: it chooses a host type, runs after the rule, and carries no rule of its own.
"""

from __future__ import annotations

from pathlib import Path
from typing import Final

from haus import Codec, Package, Variant
from haus.schema import Unknown, official_packages

__all__ = ["CURRENCY", "MONEY", "PACKAGE", "iso", "iso_currency", "package"]


def _package() -> Path:
    here = Path(__file__).resolve().parent
    # A wheel has the package's files next to this module; a source checkout has them in the extension's directory.
    return here if (here / "package.haus").is_file() else here.parents[2]


PACKAGE: Path = _package()
"""The schema package's directory: byte for byte the package built into `haus`, so giving it changes nothing."""

package: Final[Package] = official_packages()["@haus-fmt/money"]
"""The package as a value: the one built into `haus`."""

MONEY: Final = "@haus-fmt/money@1#Money"
CURRENCY: Final = "@haus-fmt/money@1#Currency"


def _tag(value: Unknown) -> str:
    return value.value.tag


def _currency(value: object) -> Unknown:
    """A tag as the schema's value; `Currency`'s rule then checks it (`cannot-encode` if it rejects it)."""
    if not isinstance(value, str):
        raise TypeError(f"expected a currency as its tag, a str, not {type(value).__name__}")
    return Unknown(Variant(value, ()))


iso_currency: Final[Codec[str]] = Codec(CURRENCY, _tag, _currency)
"""`Currency` as its tag, a `str` (`Currency`'s rule has checked it before)."""

iso: Final[tuple[Codec[str], ...]] = (iso_currency,)
"""The codecs this package gives: `schema.with_codec(*haus_money.iso)`."""
