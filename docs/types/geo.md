---
title: Geo
description: Points and boxes on the map, from the official package @haus-fmt/geo.
---

```haus-schema
import @haus-fmt/geo (LatLng, BBox)

type Root = { shop: LatLng, deliveryArea: BBox }
```

```haus
{
  shop: LatLng(38.7223, -9.1393),
  deliveryArea: BBox(LatLng(38.69, -9.23), LatLng(38.80, -9.09)),
}
```

It is built in, so there is nothing to install. Only Rust (`cargo add haus-fmt-geo`) and [Roc](/docs/languages/roc) need it added.

## Types

| Type | Accepts | Example |
|---|---|---|
| `LatLng` | latitude from -90 to 90, then longitude from -180 to 180, in degrees (WGS 84) | `LatLng(38.7223, -9.1393)` |
| `BBox` | the south-west corner, then the north-east one | `BBox(LatLng(0, 170), LatLng(10, -170))` |

**Latitude comes first.** GeoJSON has it the other way round, so swap the two when you convert.

## Common mistakes

| Rejected | Why |
|---|---|
| `LatLng(91, 0)` | a latitude stops at 90 |
| `LatLng(0, 180.5)` | a longitude stops at 180 |
| `BBox(LatLng(10, 0), LatLng(0, 1))` | the south edge is north of the north edge |

A box may cross the 180° line: then its west edge is a larger number than its east edge, as in the table above.

The coordinates are `Float64`s, so very long decimals are rounded.

The rules: [`schema.haus`](https://github.com/betalyra/haus-fmt/blob/main/extensions/geo/schema.haus).
