"""Deprecated: `@haus-fmt/uuid` and its rule `rfc9562` are built into `haus` (packages.md §3), and this
package only re-exports them for programs written against it. It is not published as 1.0.1.

    import haus

    s = haus.compile(haus.read_sources("user.schema.haus"))           # @haus-fmt/uuid built in, rfc9562 on
    s.decode("User", '{ id: Uuid("0190C7A8-5B6E-7D3F-9A41-6C2E8F1B0D57") }')   # rule-rejected

The rule is `rules/rfc9562.md` in the package directory, implemented by `haus.schema.uuid_rule`: 32 digits
`0`-`9`, `a`-`f` in groups 8-4-4-4-12, lowercase only, any version. The text is the UUID's one spelling, so
both codecs keep the value (spec §13.4): `rfc9562` gives the text as a `str`, `rfc9562_as_uuid` a `uuid.UUID`.
"""

from __future__ import annotations

import re
import uuid as _uuid
from pathlib import Path
from typing import Final

from haus import Codec, Package
from haus.schema import Tagged, official_packages, uuid_rule

__all__ = ["PACKAGE", "UUID", "is_uuid", "package", "rfc9562", "rfc9562_as_uuid", "uuid_rule"]


def _package() -> Path:
    here = Path(__file__).resolve().parent
    # A wheel has the package's files next to this module; a source checkout has them in the extension's directory.
    return here if (here / "package.haus").is_file() else here.parents[2]


PACKAGE: Path = _package()
"""The schema package's directory: byte for byte the package built into `haus`, so giving it changes nothing."""

package: Final[Package] = official_packages()["@haus-fmt/uuid"]
"""The package as a value: the one built into `haus` (`package.shape_only()` turns its rule off)."""

UUID: Final = "@haus-fmt/uuid@1#Uuid"

_TEXT = re.compile(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")
_REJECTED = "not a UUID of the rfc9562 rule: 32 digits 0-9, a-f in groups of 8-4-4-4-12, joined by hyphens"


def is_uuid(text: object) -> bool:
    """Whether the rfc9562 rule accepts a UUID's text: 32 digits `0`-`9`, `a`-`f` in groups 8-4-4-4-12."""
    return isinstance(text, str) and _TEXT.fullmatch(text) is not None


def _text(value: Tagged) -> str:
    """The text of a `Uuid` as the schema decodes it, `Tagged("Uuid", (text,))`: the rule has checked it."""
    assert isinstance(value.payload, tuple)
    text = value.payload[0]
    assert isinstance(text, str)
    return text


def _from_text(value: object) -> Tagged:
    if not is_uuid(value):
        raise ValueError(f"expected a str: {_REJECTED}")
    return Tagged("Uuid", (value,))


def _from_uuid(value: object) -> Tagged:
    if not isinstance(value, _uuid.UUID):
        raise TypeError("expected a uuid.UUID")
    return Tagged("Uuid", (str(value),))


rfc9562: Final[tuple[Codec[str], ...]] = (Codec(UUID, _text, _from_text),)
"""The codec of a `Uuid` as its text, a `str`: `schema.with_codec(*haus_uuid.rfc9562)`."""

rfc9562_as_uuid: Final[tuple[Codec[_uuid.UUID], ...]] = (Codec(UUID, lambda v: _uuid.UUID(_text(v)), _from_uuid),)
"""The codec of a `Uuid` as a `uuid.UUID`, whose `str()` writes the text."""
