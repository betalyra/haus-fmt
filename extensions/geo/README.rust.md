# haus-fmt-geo

The haus schema package `@haus-fmt/geo` for Rust: points and boxes on the earth, WGS 84, `LatLng(52.52, 13.405)`.

```toml
[dependencies]
haus-fmt = "1.0"                # imported as haus
haus-fmt-geo = "1"

[build-dependencies]
haus-fmt-build = "1.0"
```

> ⚠️ haus is a draft. Everything may still change.

Import its types in your schema like any other package's:

```haus
import @haus-fmt/geo (LatLng)
```

The schema gives the shape and, in the rule language, the rules of `LatLng`
and `BBox` (WGS 84 degrees; a box's south edge not north of its north
edge), which say which values are valid. The generated code checks them
wherever such a value is decoded or encoded, before any codec:
`LatLng(91, 0)` is rejected (`rule-rejected`) with or without codecs. Its
codecs are optional, run after the rules and carry none, and give you Rust
types for the values the rules accept:

```rust
haus_build::Config::new()
    .codec("@haus-fmt/geo@1#LatLng", "haus_geo::LatLngCodec")
    .codec("@haus-fmt/geo@1#BBox", "haus_geo::BBoxCodec")
    .compile("app.schema.haus")?;
```

| Codec | For | Rust type |
|---|---|---|
| `haus_geo::LatLngCodec` | `LatLng` | `Point` (`lat()`, `lng()`) |
| `haus_geo::BBoxCodec` | `BBox` | `Bounds` (`sw()`, `ne()`, `crosses_antimeridian()`) |

More: [haus for Rust](https://github.com/betalyra/haus-fmt/tree/main/rust).
