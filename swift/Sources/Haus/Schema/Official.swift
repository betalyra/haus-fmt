// The official packages (spec/packages.md §3): @haus-fmt/money,
// @haus-fmt/geo and @haus-fmt/uuid, built into every compile with the
// implementations of their rules. Their texts are byte for byte the files of
// the repository's extensions/ at the version this library ships (the tests
// check it).

extension HausPackage {
    /// `@haus-fmt/money`, built in with its rule `iso` for `Currency`. Every
    /// compile has it; a program gives it only to take it shape-only:
    /// `sources.with(package: .money.shapeOnly())`.
    public static let money = official(manifest: moneyManifest, schema: moneySchema, rules: ["Currency": isoCurrency])
    /// `@haus-fmt/geo`, built in with its rule `wgs84` for `LatLng` and `BBox`.
    public static let geo = official(
        manifest: geoManifest, schema: geoSchema, rules: ["LatLng": wgs84LatLng, "BBox": wgs84BBox])
    /// `@haus-fmt/uuid`, built in with its rule `rfc9562` for `Uuid`.
    public static let uuid = official(manifest: uuidManifest, schema: uuidSchema, rules: ["Uuid": rfc9562Uuid])

    /// The official packages, built into every compile.
    public static let official: [HausPackage] = [money, geo, uuid]

    private static func official(manifest: String, schema: String, rules: [String: HausRule]) -> HausPackage {
        let text = Array(manifest.utf8)
        guard case .success(let m) = HausManifest.parse(text) else { fatalError("an official manifest is invalid") }
        return HausPackage(
            PackageData(
                manifest: m, manifestText: text, schemaText: Array(schema.utf8), origin: .builtIn, documents: nil),
            rules: rules)
    }
}

// ── the rules ───────────────────────────────────────────────────

/// At most 20 characters of a tag, for messages.
private func shortTag(_ tag: HausTag) -> String {
    tag.name.unicodeScalars.count > 20
        ? String(String.UnicodeScalarView(tag.name.unicodeScalars.prefix(20))) + "…" : tag.name
}

/// The rule `iso` of @haus-fmt/money's `Currency` (extensions/money/rules/iso.md):
/// a tag of three letters A–Z, the shape of an ISO 4217 code, without a
/// payload. Whether the code is assigned is not checked. `Money` is covered
/// through its `Currency`.
@Sendable func isoCurrency(_ value: HausValue) -> String? {
    guard case .variant(let tag, let args) = value else { return "a currency is a tag" }
    guard args.isEmpty else {
        return "the currency \(shortTag(tag)) has a payload; a currency is three letters A–Z (ISO 4217)"
    }
    let b = tag.name.utf8
    guard b.count == 3, b.allSatisfy({ (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains($0) }) else {
        return "\(shortTag(tag)) is not a currency: three letters A–Z (ISO 4217)"
    }
    return nil
}

/// `LatLng(lat, lng)` with two numbers (the tags NaN, Infinity and
/// NegInfinity are no numbers): their literals and values.
private func latLng(_ value: HausValue) -> (lat: (String, Double), lng: (String, Double))? {
    guard case .variant(let tag, let args) = value, tag.name == "LatLng", args.count == 2,
        case .number(let a) = args[0], case .number(let b) = args[1],
        let lat = Double(a.literal), let lng = Double(b.literal)
    else { return nil }
    return ((a.literal, lat), (b.literal, lng))
}

private func latLngProblem(_ p: (lat: (String, Double), lng: (String, Double))) -> String? {
    if !(-90...90).contains(p.lat.1) { return "latitude \(p.lat.0) is outside −90 to 90" }
    if !(-180...180).contains(p.lng.1) { return "longitude \(p.lng.0) is outside −180 to 180" }
    return nil
}

/// The rule `wgs84` of @haus-fmt/geo's `LatLng` (extensions/geo/rules/wgs84.md):
/// −90 ≤ lat ≤ 90 and −180 ≤ lng ≤ 180, on the decoded floats.
@Sendable func wgs84LatLng(_ value: HausValue) -> String? {
    guard let p = latLng(value) else { return "expected LatLng(lat, lng) with two finite numbers" }
    return latLngProblem(p)
}

/// The rule `wgs84` of `BBox`: both corners are points of the rule, and the
/// south-west corner is not north of the north-east one.
@Sendable func wgs84BBox(_ value: HausValue) -> String? {
    guard case .variant(let tag, let args) = value, tag.name == "BBox", args.count == 2 else {
        return "expected BBox(sw, ne)"
    }
    guard let sw = latLng(args[0]), let ne = latLng(args[1]) else {
        return "the corners of a BBox are LatLng(lat, lng) with finite numbers"
    }
    if let why = latLngProblem(sw) { return "south-west corner: \(why)" }
    if let why = latLngProblem(ne) { return "north-east corner: \(why)" }
    if sw.lat.1 > ne.lat.1 {
        return "the south-west corner (latitude \(sw.lat.0)) is north of the north-east one (\(ne.lat.0))"
    }
    return nil
}

/// The rule `rfc9562` of @haus-fmt/uuid's `Uuid` (extensions/uuid/rules/rfc9562.md):
/// the text form of RFC 9562 in lowercase, 32 digits 0–9, a–f in groups
/// 8-4-4-4-12 joined by hyphens. Any version and variant, the nil and the max
/// UUID too.
@Sendable func rfc9562Uuid(_ value: HausValue) -> String? {
    guard case .variant(let tag, let args) = value, tag.name == "Uuid", args.count == 1 else {
        return "expected Uuid(text)"
    }
    guard case .string(let text) = args[0], isUUID(text) else {
        // The text is not quoted: it can be anything.
        return "not a UUID of the rule rfc9562: 32 digits 0–9, a–f in groups of 8-4-4-4-12, joined by hyphens"
    }
    return nil
}

/// Whether the rule rfc9562 accepts `s`: 36 characters, hyphens at 8, 13, 18
/// and 23 (from 0), and 0–9, a–f everywhere else.
func isUUID(_ s: String) -> Bool {
    let b = Array(s.utf8)
    guard b.count == 36 else { return false }
    return b.enumerated().allSatisfy { i, c in
        [8, 13, 18, 23].contains(i)
            ? c == UInt8(ascii: "-")
            : (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(c) || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains(c)
    }
}

// ── the texts (extensions/*/package.haus and schema.haus) ───────

private let moneyManifest = #"""
    // The manifest of a schema package: its name and version are the identity of
    // its types in every language (@haus-fmt/money@1#Money). `rules` gives a type
    // its package rule, defined in rules/<name>.md (packages.md §4, §6); Money is
    // covered through its Currency.
    { name: "@haus-fmt/money", version: "1.0.1", rules: { "Currency": "iso" } }

    """#

private let moneySchema = #"""
    // @haus-fmt/money: exact amounts with a currency.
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

    """#

private let geoManifest = #"""
    { name: "@haus-fmt/geo", version: "1.0.1", rules: { "LatLng": "wgs84", "BBox": "wgs84" } }

    """#

private let geoSchema = #"""
    // @haus-fmt/geo: points and boxes on the earth.
    //
    //   import @haus-fmt/geo (LatLng, BBox)
    //
    // Degrees in WGS 84, latitude first. The schema fixes the shape; the ranges
    // are the wgs84 rule (rules/wgs84.md), checked by codecs.

    // A point: LatLng(38.7223, -9.1393) is Lisbon.
    type LatLng = closed < LatLng Float64 Float64 >

    // A box from its south-west to its north-east corner.
    type BBox = closed < BBox LatLng LatLng >

    """#

private let uuidManifest = #"""
    // The manifest of a schema package: its name and version are the identity of
    // its types in every language (@haus-fmt/uuid@1#Uuid). `rules` gives a type
    // its package rule, defined in rules/<name>.md (packages.md §4, §6).
    { name: "@haus-fmt/uuid", version: "1.0.1", rules: { "Uuid": "rfc9562" } }

    """#

private let uuidSchema = #"""
    // @haus-fmt/uuid: universally unique identifiers.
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

    """#
