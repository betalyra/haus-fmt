# haus-fmt-geo (deprecated)

`@haus-fmt/geo` (`LatLng`, `BBox`) is built into
[`haus-fmt`](https://github.com/betalyra/haus-fmt/tree/main/python) (spec/packages.md §3), with its rules: a
schema imports the package by name, and nothing gives it to the build. The rules of `LatLng` and `BBox` are
written in the package's
[`schema.haus`](https://github.com/betalyra/haus-fmt/tree/main/extensions/geo/schema.haus), in the rule
language, and `haus` checks them on every value. This package only gives what is left for programs written
against it, and is no longer published. Imported as `haus_geo`.

```python
import haus

s = haus.compile(haus.read_sources("trip.schema.haus"))  # import @haus-fmt/geo (LatLng)
s.decode("Trip", "{ to: LatLng(38.7223, -9.1393) }")  # {'to': Tagged(tag='LatLng', payload=(38.7223, -9.1393))}
s.decode("Trip", "{ to: LatLng(91, 0) }")  # HausDecodeError, rule-rejected: the latitude is not between -90 and 90
```

What is left here, all thin:

- `haus_geo.package`: the built-in package value; `haus_geo.PACKAGE`: its directory, byte for byte the same
  files.
- `haus_geo.wgs84`: no codecs (the default host type is kept, `-0.0` included), so
  `schema.with_codec(*haus_geo.wgs84)` changes nothing.
- The ids `LAT_LNG` and `BBOX`.
