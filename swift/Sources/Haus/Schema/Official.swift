// The official packages (spec/packages.md §3): @haus-fmt/money and
// @haus-fmt/geo, built into every compile. Their rules are in their schemas,
// in the rule language, and checked like any schema's. Their texts are byte
// for byte the files of the repository's extensions/ at the version this
// library ships (the tests check it).

extension HausPackage {
    /// `@haus-fmt/money`, built into every compile.
    public static let money = official(manifest: moneyManifest, schema: moneySchema)
    /// `@haus-fmt/geo`, built into every compile.
    public static let geo = official(manifest: geoManifest, schema: geoSchema)

    /// The official packages, built into every compile.
    public static let official: [HausPackage] = [money, geo]

    private static func official(manifest: String, schema: String) -> HausPackage {
        let text = Array(manifest.utf8)
        guard case .success(let m) = HausManifest.parse(text) else { fatalError("an official manifest is invalid") }
        return HausPackage(
            PackageData(manifest: m, manifestText: text, schemaText: Array(schema.utf8), origin: .builtIn))
    }
}

// ── the texts (extensions/*/package.haus and schema.haus) ───────

private let moneyManifest = #"""
    // The manifest of a schema package: its name and version are the identity of
    // its types in every language (@haus-fmt/money@1#Money).
    { name: "@haus-fmt/money", version: "1.0.2" }

    """#

private let moneySchema = #"""
    // @haus-fmt/money: exact amounts with a currency.
    //
    //   import @haus-fmt/money (Money, Currency)
    //
    // An official package: an ordinary schema, maintained with haus. A currency is
    // a bare tag of three capital letters, the form of an ISO 4217 code. Whether
    // the code is assigned is not checked: the list changes, and which currencies
    // an application takes (a shop's own list, BTC) is the application's choice,
    // made in its own code or with a type of its own. An application that takes
    // other codes (Bitcoin, Eur) defines a type of its own.

    // An exact amount: Money(19.99, EUR). The scale is kept (19.90 is not 19.9).
    // Any Decimal: negative amounts, zero and any scale. Money has no rule of its
    // own: its currency is checked as a Currency (a value's parts first).
    type Money = closed < Money Decimal Currency >

    // A currency, written as a bare tag: EUR, USD, BTC.
    type Currency = < >
      by "ISO 4217, the form of a code: three letters A-Z, not membership in the list"
      where tag is upper*3                                otherwise "a currency is three capital letters A-Z, without payload"
      ok  EUR
      ok  USD
      ok  CHF
      ok  JPY
      ok  BTC
      bad Eur
      bad EURO
      bad E1R
      bad US
      bad Bitcoin
      bad CHF(1)

    """#

private let geoManifest = #"""
    { name: "@haus-fmt/geo", version: "1.0.2" }

    """#

private let geoSchema = #"""
    // @haus-fmt/geo: points and boxes on the earth.
    //
    //   import @haus-fmt/geo (LatLng, BBox)
    //
    // Degrees in WGS 84, latitude first. The rules are checked on the floats the
    // schema decoded, never on the literals: LatLng(90.00000000000000001, 0) is
    // the float 90, and valid. NaN fails every condition that reads it; Infinity
    // and NegInfinity are out of every range. Negative zero is a valid coordinate
    // and equals zero in comparisons. Poles and the antimeridian are not
    // normalised: longitudes -180 and 180 are different values.

    // A point: LatLng(38.7223, -9.1393) is Lisbon.
    type LatLng = closed < LatLng Float64 Float64 >
      by "WGS 84, degrees, latitude first"
      where LatLng(lat, lng):
        lat in -90..90                                    otherwise "the latitude is not between -90 and 90",
        lng in -180..180                                  otherwise "the longitude is not between -180 and 180"
      ok  LatLng(38.7223, -9.1393)
      ok  LatLng(90, 180)
      ok  LatLng(-90, -180)
      ok  LatLng(-0, 0)
      ok  LatLng(90.00000000000000001, 0)
      bad LatLng(91, 0)
      bad LatLng(-90.0000001, 0)
      bad LatLng(0, 180.5)
      bad LatLng(NaN, 0)
      bad LatLng(0, NaN)
      bad LatLng(Infinity, 0)
      bad LatLng(0, NegInfinity)

    // A box from its south-west to its north-east corner. Both corners are valid
    // LatLngs (their own rule, checked first). The longitudes are not ordered: a
    // box with sw.lng > ne.lng crosses the antimeridian (RFC 7946, section 5.2).
    type BBox = closed < BBox LatLng LatLng >
      by "RFC 7946, section 5: south-west corner first"
      where BBox(LatLng(south, _), LatLng(north, _)):
        south <= north                                    otherwise "the south edge is north of the north edge"
      ok  BBox(LatLng(38.69, -9.23), LatLng(38.80, -9.09))
      ok  BBox(LatLng(0, 170), LatLng(10, -170))
      ok  BBox(LatLng(5, 5), LatLng(5, 5))
      ok  BBox(LatLng(1, 2), LatLng(3, 4))
      ok  BBox(LatLng(0, 180), LatLng(10, -180))
      bad BBox(LatLng(10, 0), LatLng(0, 1))
      bad BBox(LatLng(10, 0), LatLng(0, 0))

    """#
