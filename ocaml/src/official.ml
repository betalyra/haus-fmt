(* The official packages (spec/packages.md §3), built in: byte for byte the
   files of extensions/ at the version this library ships (the test suite
   checks that they are). *)

let money_manifest = {|// The manifest of a schema package: its name and version are the identity of
// its types in every language (@haus-fmt/money@1#Money). `rules` gives a type
// its package rule, defined in rules/<name>.md (packages.md §4, §6); Money is
// covered through its Currency.
{ name: "@haus-fmt/money", version: "1.0.1", rules: { "Currency": "iso" } }
|}

let money_schema = {|// @haus-fmt/money: exact amounts with a currency.
//
//   import @haus-fmt/money (Money, Currency)
//
// An official extension: an ordinary schema, maintained with haus. It fixes
// the shape only. Which currencies an application accepts (ISO 4217 codes, a
// shop's own list, BTC) is its own choice, made with a codec; the iso
// rule (rules/iso.md) is the recommended one.

// An exact amount: Money(19.99, EUR). The scale is kept (19.90 is not 19.9).
type Money = closed < Money Decimal Currency >

// A currency, written as a bare tag: EUR, USD, BTC.
type Currency = < >
|}

let geo_manifest = {|{ name: "@haus-fmt/geo", version: "1.0.1", rules: { "LatLng": "wgs84", "BBox": "wgs84" } }
|}

let geo_schema = {|// @haus-fmt/geo: points and boxes on the earth.
//
//   import @haus-fmt/geo (LatLng, BBox)
//
// Degrees in WGS 84, latitude first. The schema fixes the shape; the ranges
// are the wgs84 rule (rules/wgs84.md), checked by codecs.

// A point: LatLng(38.7223, -9.1393) is Lisbon.
type LatLng = closed < LatLng Float64 Float64 >

// A box from its south-west to its north-east corner.
type BBox = closed < BBox LatLng LatLng >
|}

let uuid_manifest = {|// The manifest of a schema package: its name and version are the identity of
// its types in every language (@haus-fmt/uuid@1#Uuid). `rules` gives a type
// its package rule, defined in rules/<name>.md (packages.md §4, §6).
{ name: "@haus-fmt/uuid", version: "1.0.1", rules: { "Uuid": "rfc9562" } }
|}

let uuid_schema = {|// @haus-fmt/uuid: universally unique identifiers.
//
//   import @haus-fmt/uuid (Uuid)
//
// An official extension: an ordinary schema, maintained with haus. It fixes
// the shape only; the text form of RFC 9562, in lowercase, is the rfc9562
// rule (rules/rfc9562.md), checked by codecs. Every version is the same
// type: a schema that wants version 7 only says so in a comment, and the
// application checks it.

// A UUID: Uuid("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57").
type Uuid = closed < Uuid String >
|}

(* (directory under extensions/, manifest, schema) *)
let all = [ ("money", money_manifest, money_schema); ("geo", geo_manifest, geo_schema); ("uuid", uuid_manifest, uuid_schema) ]
