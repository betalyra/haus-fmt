"""Deprecated: `@haus-fmt/geo` is built into `haus` (packages.md §3), its rules with it, and this package only
gives what is left for programs written against it. It is no longer published.

    import haus

    s = haus.compile(haus.read_sources("trip.schema.haus"))      # @haus-fmt/geo built in
    s.decode("Trip", "{ to: LatLng(91, 0) }")                    # HausDecodeError, rule-rejected

The rules of `LatLng` and `BBox` are written in the package's schema.haus, in the rule language, and `haus`
checks them on every value (packages.md §6). The default host type is kept: `Tagged("LatLng", (lat, lng))` of
floats as decoded, `-0.0` included, the poles and the antimeridian not normalised; `wgs84` sets no codec.
"""

from __future__ import annotations

from pathlib import Path
from typing import Final

from haus import Codec, Package
from haus.schema import official_packages

__all__ = ["BBOX", "LAT_LNG", "PACKAGE", "package", "wgs84"]


def _package() -> Path:
    here = Path(__file__).resolve().parent
    # A wheel has the package's files next to this module; a source checkout has them in the extension's directory.
    return here if (here / "package.haus").is_file() else here.parents[2]


PACKAGE: Path = _package()
"""The schema package's directory: byte for byte the package built into `haus`, so giving it changes nothing."""

package: Final[Package] = official_packages()["@haus-fmt/geo"]
"""The package as a value: the one built into `haus`."""

LAT_LNG: Final = "@haus-fmt/geo@1#LatLng"
BBOX: Final = "@haus-fmt/geo@1#BBox"

wgs84: Final[tuple[Codec[object], ...]] = ()
"""The codecs this package used to give: none, the host type is the default one (`schema.with_codec(*haus_geo.wgs84)`
changes nothing)."""
