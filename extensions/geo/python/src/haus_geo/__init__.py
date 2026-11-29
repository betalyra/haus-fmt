"""Deprecated: `@haus-fmt/geo` and its rule `wgs84` are built into `haus` (packages.md §3), and this
package only re-exports them for programs written against it. It is not published as 1.0.1.

    import haus

    s = haus.compile(haus.read_sources("trip.schema.haus"))      # @haus-fmt/geo built in, wgs84 on
    s.decode("Trip", "{ to: LatLng(91, 0) }")                    # HausDecodeError, rule-rejected

The rule is `rules/wgs84.md` in the package directory, implemented by `haus.schema.lat_lng_rule` and
`haus.schema.bbox_rule`. The default host type is kept: `Tagged("LatLng", (lat, lng))` of floats as decoded,
`-0.0` included, the poles and the antimeridian not normalised; `wgs84` sets no codec.
"""

from __future__ import annotations

from pathlib import Path
from typing import Final

from haus import Codec, Package
from haus.schema import bbox_rule, lat_lng_rule, official_packages

__all__ = [
    "BBOX",
    "LAT_LNG",
    "PACKAGE",
    "bbox_problem",
    "bbox_rule",
    "lat_lng_problem",
    "lat_lng_rule",
    "package",
    "wgs84",
]


def _package() -> Path:
    here = Path(__file__).resolve().parent
    # A wheel has the package's files next to this module; a source checkout has them in the extension's directory.
    return here if (here / "package.haus").is_file() else here.parents[2]


PACKAGE: Path = _package()
"""The schema package's directory: byte for byte the package built into `haus`, so giving it changes nothing."""

package: Final[Package] = official_packages()["@haus-fmt/geo"]
"""The package as a value: the one built into `haus` (`package.shape_only()` turns its rule off)."""

LAT_LNG: Final = "@haus-fmt/geo@1#LatLng"
BBOX: Final = "@haus-fmt/geo@1#BBox"

lat_lng_problem = lat_lng_rule
"""Why the wgs84 rule rejects a `LatLng`, or None (the name this package gave `haus.schema.lat_lng_rule`)."""
bbox_problem = bbox_rule
"""Why the wgs84 rule rejects a `BBox`, or None (the name this package gave `haus.schema.bbox_rule`)."""

wgs84: Final[tuple[Codec[object], ...]] = ()
"""The codecs this package used to give with the rule: none now, the rule is built in and the host type is the
default one (`schema.with_codec(*haus_geo.wgs84)` changes nothing)."""
