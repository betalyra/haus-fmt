"""Deprecated: `@haus-fmt/money` and its rule `iso` are built into `haus` (packages.md §3), and this
package only re-exports them for programs written against it. It is not published as 1.0.1.

    import haus

    s = haus.compile(haus.read_sources("order.schema.haus"))      # @haus-fmt/money built in, iso on
    s.decode("Order", "{ total: Money(19.90, Eur) }")             # HausDecodeError, rule-rejected

The rule is `rules/iso.md` in the package directory, implemented by `haus.schema.currency_rule`. `iso` is
the codec that gives a `Currency` as its tag, a `str` (`"EUR"`), where the schema alone gives an `Unknown`.
"""

from __future__ import annotations

import re
from pathlib import Path
from typing import Final

from haus import Codec, Package, Variant
from haus.schema import Unknown, currency_rule, official_packages

__all__ = ["CURRENCY", "MONEY", "PACKAGE", "currency_rule", "is_currency", "iso", "iso_currency", "package"]


def _package() -> Path:
    here = Path(__file__).resolve().parent
    # A wheel has the package's files next to this module; a source checkout has them in the extension's directory.
    return here if (here / "package.haus").is_file() else here.parents[2]


PACKAGE: Path = _package()
"""The schema package's directory: byte for byte the package built into `haus`, so giving it changes nothing."""

package: Final[Package] = official_packages()["@haus-fmt/money"]
"""The package as a value: the one built into `haus` (`package.shape_only()` turns its rule off)."""

MONEY: Final = "@haus-fmt/money@1#Money"
CURRENCY: Final = "@haus-fmt/money@1#Currency"

_CODE = re.compile(r"[A-Z]{3}")


def is_currency(tag: object) -> bool:
    """Whether the iso rule accepts a currency tag: three characters, each `A` to `Z`."""
    return isinstance(tag, str) and _CODE.fullmatch(tag) is not None


def _tag(value: Unknown) -> str:
    return value.value.tag


def _currency(value: object) -> Unknown:
    if not is_currency(value):
        raise ValueError("expected a currency of the iso rule: a str of three letters A to Z")
    assert isinstance(value, str)
    return Unknown(Variant(value, ()))


iso_currency: Final[Codec[str]] = Codec(CURRENCY, _tag, _currency)
"""`Currency` as its tag, a `str` of three letters (the rule, built in, has checked it before)."""

iso: Final[tuple[Codec[str], ...]] = (iso_currency,)
"""The codecs this package used to give with the rule: `schema.with_codec(*haus_money.iso)`."""
