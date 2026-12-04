"""The compatibility package haus_geo: the rules of `LatLng` and `BBox`, in the package's schema built into
`haus`, on their edge cases."""

from __future__ import annotations

import math
from collections.abc import Mapping
from typing import cast

import haus
import pytest
from haus.schema import HausDecodeError, HausEncodeError, Tagged

import haus_geo

TRIP = haus.compile("import @haus-fmt/geo (LatLng, BBox)\ntype Trip = { to: LatLng, area: BBox }").with_codec(
    *haus_geo.wgs84
)["Trip"]


def test_the_package_is_the_one_built_in() -> None:
    assert haus_geo.package.schema == (haus_geo.PACKAGE / "schema.haus").read_text("utf-8")
    assert (
        TRIP.id != haus_geo.LAT_LNG and haus.compile("import @haus-fmt/geo (LatLng)")["LatLng"].id == haus_geo.LAT_LNG
    )


def _at(point: str, area: str = "BBox(LatLng(0, 0), LatLng(1, 1))") -> str:
    return f"{{ to: {point}, area: {area} }}"


ACCEPTED = [
    # Rounding: checked on the decoded float.
    (_at("LatLng(90.00000000000000001, 0)"), _at("LatLng(90, 0)")),
    (_at("LatLng(-90.00000000000000001, 180.00000000000000001)"), _at("LatLng(-90, 180)")),
    # Negative zero is kept, in either position and in a box.
    (_at("LatLng(-0, -0)"), None),
    (_at("LatLng(0, 0)", "BBox(LatLng(-0, -0), LatLng(0, 0))"), None),
    # The poles and the antimeridian are not normalised.
    (_at("LatLng(90, 10)"), None),
    (_at("LatLng(0, -180)"), None),
    (_at("LatLng(0, 180)"), None),
    # Boxes across the antimeridian, and from -180 to 180.
    (_at("LatLng(0, 0)", "BBox(LatLng(0, 170), LatLng(10, -170))"), None),
    (_at("LatLng(0, 0)", "BBox(LatLng(-10, 180), LatLng(10, -180))"), None),
    (_at("LatLng(0, 0)", "BBox(LatLng(-90, -180), LatLng(90, 180))"), None),
]

REJECTED = [
    _at("LatLng(90.0000000000001, 0)"),
    _at("LatLng(0, -180.0000000000001)"),
    _at("LatLng(Infinity, 0)"),
    _at("LatLng(NegInfinity, 0)"),
    _at("LatLng(0, Infinity)"),
    _at("LatLng(0, NegInfinity)"),
    _at("LatLng(NaN, NaN)"),
    _at("LatLng(0, 0)", "BBox(LatLng(1, 0), LatLng(-1, 0))"),
    _at("LatLng(0, 0)", "BBox(LatLng(0, 0), LatLng(10, 181))"),
    _at("LatLng(0, 0)", "BBox(LatLng(NaN, 0), LatLng(10, 0))"),
]


@pytest.mark.parametrize(("text", "output"), ACCEPTED)
def test_edge_cases_accepted(text: str, output: str | None) -> None:
    assert TRIP.canonical(TRIP.parse(text)) == TRIP.canonical(TRIP.parse(output or text))
    assert haus.equals(TRIP.encode(TRIP.parse(text)), TRIP.encode(TRIP.parse(output or text)))


def test_negative_zero_is_kept() -> None:
    trip = cast(Mapping[str, Tagged], TRIP.parse(_at("LatLng(-0, 0)")))
    lat = cast(tuple[float, float], trip["to"].payload)[0]
    assert lat == 0.0 and math.copysign(1.0, lat) == -1.0
    assert TRIP.canonical(trip) == "{area:BBox(LatLng(0,0),LatLng(1,1)),to:LatLng(-0,0)}"


@pytest.mark.parametrize("text", REJECTED)
def test_edge_cases_rejected(text: str) -> None:
    with pytest.raises(HausDecodeError):
        TRIP.parse(text)


def test_messages() -> None:
    with pytest.raises(HausDecodeError, match="the latitude is not between -90 and 90"):
        TRIP.parse(_at("LatLng(91, 0)"))
    with pytest.raises(HausDecodeError, match="the south edge is north of the north edge"):
        TRIP.parse(_at("LatLng(0, 0)", "BBox(LatLng(1, 0), LatLng(-1, 0))"))


def test_it_checks_what_it_encodes() -> None:
    south, north = Tagged("LatLng", (0.0, 0.0)), Tagged("LatLng", (1.0, 1.0))
    with pytest.raises(HausEncodeError):
        TRIP.encode({"to": Tagged("LatLng", (math.inf, 0.0)), "area": Tagged("BBox", (south, north))})
    with pytest.raises(HausEncodeError):
        TRIP.encode({"to": south, "area": Tagged("BBox", (north, south))})


def test_json_goes_through_the_codecs() -> None:
    with pytest.raises(HausDecodeError, match="the latitude is not between -90 and 90"):
        TRIP.from_json(
            '{"to": {"_tag": "LatLng", "values": [91, 0]}, "area": {"_tag": "BBox", "values": '
            '[{"_tag": "LatLng", "values": [0, 0]}, {"_tag": "LatLng", "values": [1, 1]}]}}'
        )
