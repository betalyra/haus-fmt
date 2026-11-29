"""The rules of the official packages (`@haus-fmt/money`, `@haus-fmt/geo`, `@haus-fmt/uuid`), built in
(packages.md §3, §6). Each is a `Rule`: it gets the value the type's schema decoded, without any codec
(`Tagged`, `Unknown`, floats and strings as `haus.schema` decodes them), and gives the reason it rejects
it, or None. Their prose is `extensions/<name>/rules/<rule>.md`.
"""

from __future__ import annotations

import re
from collections.abc import Mapping
from typing import Final

from ._decode import Rule
from ._host import Tagged, Unknown

MONEY: Final = "@haus-fmt/money@1#Money"
CURRENCY: Final = "@haus-fmt/money@1#Currency"
LAT_LNG: Final = "@haus-fmt/geo@1#LatLng"
BBOX: Final = "@haus-fmt/geo@1#BBox"
UUID: Final = "@haus-fmt/uuid@1#Uuid"

_CURRENCY: Final = re.compile(r"[A-Z]{3}")
_UUID: Final = re.compile(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")


def _shown(tag: str) -> str:
    return tag if len(tag) <= 20 else tag[:20] + "…"


def currency_rule(value: object) -> str | None:
    """`iso` (`@haus-fmt/money`): a `Currency` is a tag of three letters `A` to `Z`, without a payload. It
    checks the currency of every `Money` too (packages.md §6, "Types that hold a checked type")."""
    if not isinstance(value, Unknown):
        return "expected a currency tag"
    tag, args = value.value.tag, value.value.args
    if args or _CURRENCY.fullmatch(tag) is None:
        return f"{_shown(tag)}{'(…)' if args else ''} is not a currency of the iso rule: three letters A to Z"
    return None


def _pair(value: object, tag: str) -> tuple[object, object] | None:
    if isinstance(value, Tagged) and value.tag == tag and isinstance(value.payload, tuple) and len(value.payload) == 2:
        return value.payload[0], value.payload[1]
    return None


def _within(x: object, low: float, high: float) -> bool:
    """A float in [low, high]; NaN and the infinities are not."""
    return isinstance(x, float) and low <= x <= high


def lat_lng_rule(value: object) -> str | None:
    """`wgs84` (`@haus-fmt/geo`) for `LatLng`: -90 ≤ lat ≤ 90 and -180 ≤ lng ≤ 180."""
    if (p := _pair(value, "LatLng")) is None:
        return "not a LatLng"
    lat, lng = p
    if not _within(lat, -90.0, 90.0):
        return f"latitude {lat!r} out of range: the wgs84 rule takes -90 to 90"
    if not _within(lng, -180.0, 180.0):
        return f"longitude {lng!r} out of range: the wgs84 rule takes -180 to 180"
    return None


def bbox_rule(value: object) -> str | None:
    """`wgs84` for `BBox`: both corners are accepted (each a `LatLng`, checked by its own rule too), and the
    south-west one is not north of the north-east one. Longitudes aren't ordered: `sw.lng` > `ne.lng` crosses
    the antimeridian."""
    if (b := _pair(value, "BBox")) is None:
        return "not a BBox"
    sw, ne = b
    if (corner := lat_lng_rule(sw) or lat_lng_rule(ne)) is not None:
        return f"a corner: {corner}"
    sw_lat, ne_lat = (_pair(sw, "LatLng") or (0.0, 0.0))[0], (_pair(ne, "LatLng") or (0.0, 0.0))[0]
    assert isinstance(sw_lat, float) and isinstance(ne_lat, float)
    if sw_lat > ne_lat:
        return f"the south-west corner (latitude {sw_lat!r}) is north of the north-east one ({ne_lat!r})"
    return None


def uuid_rule(value: object) -> str | None:
    """`rfc9562` (`@haus-fmt/uuid`): 32 digits `0`-`9`, `a`-`f` in groups 8-4-4-4-12, joined by hyphens,
    lowercase only, any version."""
    if not (isinstance(value, Tagged) and value.tag == "Uuid" and isinstance(value.payload, tuple)):
        return "expected a Uuid"
    text = value.payload[0] if len(value.payload) == 1 else None
    if not isinstance(text, str) or _UUID.fullmatch(text) is None:
        return "not a UUID of the rfc9562 rule: 32 digits 0-9, a-f in groups of 8-4-4-4-12, joined by hyphens"
    return None


OFFICIAL_RULES: Final[Mapping[str, Mapping[str, Rule]]] = {
    "@haus-fmt/money": {"Currency": currency_rule},
    "@haus-fmt/geo": {"LatLng": lat_lng_rule, "BBox": bbox_rule},
    "@haus-fmt/uuid": {"Uuid": uuid_rule},
}
"""The built-in implementation of every rule the official packages' manifests name, by package and type."""

OFFICIAL_DIRECTORIES: Final[Mapping[str, str]] = {
    "@haus-fmt/money": "money",
    "@haus-fmt/geo": "geo",
    "@haus-fmt/uuid": "uuid",
}
"""Where each official package's `package.haus` and `schema.haus` are in `haus/_official/`: byte for byte the
files of `extensions/<name>/` at the version this library ships."""
