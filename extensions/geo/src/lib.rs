//! `@haus-fmt/geo`: points and boxes on the earth, generated from
//! `schema.haus` (the same file as for every other language).
//!
//! ```
//! let lisbon: haus_geo::LatLng = haus::from_str("LatLng(38.7223, -9.1393)").unwrap();
//! assert_eq!((lisbon.0, lisbon.1), (38.7223, -9.1393));
//! ```
//!
//! **The rules.** `LatLng` and `BBox` have rules in `schema.haus`, in the
//! rule language (spec/rules.md): WGS 84 degrees, the south edge of a box
//! not north of its north edge. The generated code checks them on every
//! value of the types the schema decodes or encodes, before any codec,
//! whatever codecs an application sets. A value one rejects is
//! `rule-rejected`, with the type's id.
//!
//! ```
//! let Err(haus::Error::Decode(e)) = haus::from_str::<haus_geo::LatLng>("LatLng(91, 0)") else { panic!() };
//! assert_eq!(e.code, haus::ErrorCode::RuleRejected);
//! assert_eq!(e.rejection().unwrap().type_id(), "@haus-fmt/geo@1#LatLng");
//! ```
//!
//! **The codecs** choose Rust types (spec §13.4), which an application
//! registers in its build script: [`LatLngCodec`] for `LatLng` and [`BBoxCodec`]
//! for `BBox`. They apply wherever their types occur, inside other
//! packages' types too, run after the schema's check, the rules included,
//! and keep the value: the floats as decoded, `-0` included.
//!
//! ```ignore
//! // build.rs
//! haus_build::Config::new()
//!     .codec("@haus-fmt/geo@1#LatLng", "haus_geo::LatLngCodec")
//!     .codec("@haus-fmt/geo@1#BBox", "haus_geo::BBoxCodec")
//!     .compile("app.schema.haus")
//! ```
//!
//! ```
//! use haus::Codec;
//! use haus_geo::{LatLng, LatLngCodec};
//!
//! let lisbon = LatLngCodec::decode(haus::from_str::<LatLng>("LatLng(38.7223, -9.1393)").unwrap()).unwrap();
//! assert_eq!((lisbon.lat(), lisbon.lng()), (38.7223, -9.1393));
//! ```
//!
//! [`MANIFEST`] and [`SCHEMA`] are the package's files, for a program that
//! compiles schemas at run time (`haus_schema::Package::make`).

haus::include_schema!("schema");

mod codec;

pub use codec::{BBoxCodec, Bounds, LatLngCodec, Point};

/// The package's manifest, `package.haus`.
pub const MANIFEST: &str = include_str!("../package.haus");
/// The package's schema, `schema.haus`.
pub const SCHEMA: &str = include_str!("../schema.haus");
