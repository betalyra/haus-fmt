# haus-fmt-geo (deprecated)

`@haus-fmt/geo` (`LatLng`, `BBox`) and its rule `wgs84` are built into
[`haus-fmt`](https://github.com/betalyra/haus-fmt/tree/main/python) (spec/packages.md §3): a schema imports
the package by name, and nothing gives it to the build. This package only re-exports what it used to give,
for programs written against it, and is not published as 1.0.1. Imported as `haus_geo`.

```python
import haus

s = haus.compile(haus.read_sources("trip.schema.haus"))  # import @haus-fmt/geo (LatLng)
s.decode("Trip", "{ to: LatLng(38.7223, -9.1393) }")  # {'to': Tagged(tag='LatLng', payload=(38.7223, -9.1393))}
s.decode("Trip", "{ to: LatLng(91, 0) }")  # HausDecodeError, rule-rejected: latitude 91.0 out of range
```

What is left here, all thin:

- `haus_geo.package`: the built-in package value (`haus_geo.package.shape_only()` turns the rule off);
  `haus_geo.PACKAGE`: its directory, byte for byte the same files.
- `haus_geo.wgs84`: no codecs any more (the default host type is kept, `-0.0` included), so
  `schema.with_codec(*haus_geo.wgs84)` changes nothing.
- `haus_geo.lat_lng_problem` and `bbox_problem`: the rule's checks, `haus.schema.lat_lng_rule` and
  `haus.schema.bbox_rule`; the ids `LAT_LNG` and `BBOX`.

The rule: [`rules/wgs84.md`](https://github.com/betalyra/haus-fmt/tree/main/extensions/geo/rules/wgs84.md).
