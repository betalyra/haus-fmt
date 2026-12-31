// The official packages (spec/packages.md §3): @haus-fmt/money,
// @haus-fmt/geo and @haus-fmt/net, built into every compile. Their rules are
// in their schemas, in the rule language, and checked like any schema's. Their
// texts are byte for byte the files of the repository's extensions/ at the
// version this library ships (the tests check it).

extension HausPackage {
    /// `@haus-fmt/money`, built into every compile.
    public static let money = official(manifest: moneyManifest, schema: moneySchema)
    /// `@haus-fmt/geo`, built into every compile.
    public static let geo = official(manifest: geoManifest, schema: geoSchema)
    /// `@haus-fmt/net`, built into every compile.
    public static let net = official(manifest: netManifest, schema: netSchema)

    /// The official packages, built into every compile.
    public static let official: [HausPackage] = [money, geo, net]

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
      ok  EUR, USD, CHF, JPY, BTC
      bad Eur, EURO, E1R, US, Bitcoin, CHF(1)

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
      ok  LatLng(38.7223, -9.1393), LatLng(90, 180), LatLng(-90, -180), LatLng(-0, 0)
      ok  LatLng(90.00000000000000001, 0)
      bad LatLng(91, 0), LatLng(-90.0000001, 0), LatLng(0, 180.5), LatLng(NaN, 0), LatLng(0, NaN)
      bad LatLng(Infinity, 0), LatLng(0, NegInfinity)

    // A box from its south-west to its north-east corner. Both corners are valid
    // LatLngs (their own rule, checked first). The longitudes are not ordered: a
    // box with sw.lng > ne.lng crosses the antimeridian (RFC 7946, section 5.2).
    type BBox = closed < BBox LatLng LatLng >
      by "RFC 7946, section 5: south-west corner first"
      where BBox(LatLng(south, _), LatLng(north, _)):
        south <= north                                    otherwise "the south edge is north of the north edge"
      ok  BBox(LatLng(38.69, -9.23), LatLng(38.80, -9.09)), BBox(LatLng(0, 170), LatLng(10, -170))
      ok  BBox(LatLng(5, 5), LatLng(5, 5)), BBox(LatLng(1, 2), LatLng(3, 4))
      ok  BBox(LatLng(0, 180), LatLng(10, -180))
      bad BBox(LatLng(10, 0), LatLng(0, 1)), BBox(LatLng(10, 0), LatLng(0, 0))

    """#

private let netManifest = #"""
    { name: "@haus-fmt/net", version: "1.1.0" }

    """#

private let netSchema = #"""
    // @haus-fmt/net: URLs, email addresses and IP addresses.
    //
    //   import @haus-fmt/net (HttpUrl, Url, Email, Ipv4, Ipv6, Ip)
    //
    // An official package: an ordinary schema, maintained with haus. Each type is
    // a string in one tag, checked by the syntax of its standard only: nothing is
    // looked up (no DNS, no registry of schemes or top-level domains), and
    // nothing is normalised. Two spellings of one address (2001:DB8::1 and
    // 2001:db8::1, HTTP://x and http://x) are both valid and stay two values. The
    // IP grammar is written once, for Ipv4, Ipv6, Ip and URLs' IPv6 hosts.

    // ── IP addresses ────────────────────────────────────────────────────────────

    chars hex = digit | "a".."f" | "A".."F"

    // 0-255 without leading zeros (RFC 3986's dec-octet), so each address has one
    // spelling in dotted-decimal.
    pattern dec_octet = "25" "0".."5" | "2" "0".."4" digit | "1" digit digit | "1".."9" digit | digit
    pattern ipv4 = dec_octet "." dec_octet "." dec_octet "." dec_octet

    // RFC 3986 section 3.2.2's IPv6address: eight groups of 1-4 hex digits, "::"
    // once for one or more zero groups, an IPv4 address in place of the last
    // two. The RFC's nine forms, the seven ending in ls32 sharing it.
    pattern h16 = hex*1..4
    pattern ls32 = h16 ":" h16 | ipv4
    pattern ipv6 = (                        (h16 ":")*6
                   |                   "::" (h16 ":")*5
                   | h16?              "::" (h16 ":")*4
                   | ((h16 ":")*0..1 h16)? "::" (h16 ":")*3
                   | ((h16 ":")*0..2 h16)? "::" (h16 ":")*2
                   | ((h16 ":")*0..3 h16)? "::" h16 ":"
                   | ((h16 ":")*0..4 h16)? "::"
                   ) ls32
                 | ((h16 ":")*0..5 h16)? "::" h16
                 | ((h16 ":")*0..6 h16)? "::"

    // An IPv4 address in dotted-decimal: Ipv4("192.0.2.1").
    type Ipv4 = closed < Ipv4 String >
      by "RFC 791 address in the dotted-decimal form of RFC 3986 section 3.2.2 (dec-octet: no leading zeros)"
      where Ipv4(s): s is ipv4                            otherwise "not an IPv4 address: four numbers 0-255 without leading zeros, separated by dots"
      ok  Ipv4("192.0.2.1"), Ipv4("0.0.0.0"), Ipv4("255.255.255.255"), Ipv4("10.0.0.255")
      bad Ipv4("256.0.0.1"), Ipv4("01.2.3.4"), Ipv4("1.2.3"), Ipv4("1.2.3.4.5"), Ipv4("1.2.3.4 ")
      bad Ipv4("0x7f.0.0.1"), Ipv4("")

    // An IPv6 address in a text form of RFC 4291: Ipv6("2001:db8::1"). Hex
    // digits in either case; "::" and the IPv4 tail as the RFC allows them, so
    // an address has several spellings (RFC 5952's one spelling is not
    // required). No zone id (fe80::1%eth0): that names an interface, not an
    // address.
    type Ipv6 = closed < Ipv6 String >
      by "RFC 4291 section 2.2 text forms (the IPv6address of RFC 3986 section 3.2.2), either case, no zone id"
      where Ipv6(s): s is ipv6                            otherwise "not an IPv6 address: eight groups of 1-4 hex digits, \"::\" at most once, no zone id"
      ok  Ipv6("2001:db8::ff00:42:8329"), Ipv6("2001:0DB8:0000:0000:0000:ff00:0042:8329"), Ipv6("::")
      ok  Ipv6("::1"), Ipv6("fe80::"), Ipv6("::ffff:192.0.2.128"), Ipv6("1:2:3:4:5:6:7:8")
      bad Ipv6("2001:db8::ff00::8329"), Ipv6("1:2:3:4:5:6:7:8:9"), Ipv6("1:2:3:4:5:6:7")
      bad Ipv6("fe80::1%eth0"), Ipv6("::ffff:192.0.2.256"), Ipv6("12345::"), Ipv6("[::1]")
      bad Ipv6(":::"), Ipv6("")

    // An IPv4 or an IPv6 address, each in its own form: Ip("192.0.2.1"),
    // Ip("2001:db8::1"). An IPv4 address written as IPv6 (::ffff:192.0.2.1) is
    // the IPv6 text, kept as written.
    type Ip = closed < Ip String >
      by "an IPv4 address (RFC 3986 dec-octets) or an IPv6 address (RFC 4291 section 2.2), as Ipv4 and Ipv6"
      where Ip(s): s is ipv4 | ipv6                       otherwise "not an IPv4 or IPv6 address"
      ok  Ip("192.0.2.1"), Ip("2001:db8::1"), Ip("::"), Ip("::ffff:192.0.2.1")
      bad Ip("256.0.0.1"), Ip("2001:db8::1::"), Ip("fe80::1%eth0"), Ip("localhost"), Ip("")

    // ── URLs ────────────────────────────────────────────────────────────────────

    // RFC 3986's character classes: unreserved, sub-delims, and what may stand
    // unencoded in each part. Anything else is percent-encoded: "%" and two hex
    // digits, either case.
    chars unreserved = alnum | "-" | "." | "_" | "~"
    chars sub_delims = "!" | "$" | "&" | "'" | "(" | ")" | "*" | "+" | "," | ";" | "="
    chars scheme_char = alnum | "+" | "-" | "."
    chars reg_char = unreserved | sub_delims
    chars user_char = reg_char | ":"
    chars path_char = user_char | "@"
    chars query_char = path_char | "/" | "?"
    pattern pct = "%" hex hex

    // A URL: Url("https://example.org/a?b#c"). An absolute URI of RFC 3986
    // (section 3, URI): a scheme, then any part the scheme's syntax allows, a
    // fragment included. Any scheme (https, mailto, urn, file, …), in either
    // case. ASCII only: other characters are percent-encoded (an IRI is not a
    // URI). A host is an IP literal in brackets ([2001:db8::1], or IPvFuture
    // [v1.x]) or a registered name; an IPv4 address is a registered name by its
    // syntax too, so 192.0.2.1 and 999.0.0.1 are both valid hosts (RFC 3986
    // section 3.2.2). A port is any digits. Not accepted: relative references
    // (//example.org, /a, a/b), spaces, a "%" without two hex digits, a zone id.
    // RFC 3986 puts no scheme-specific rules on what follows ":", so Url accepts
    // "http:bla" and "javascript:…"; for web addresses use HttpUrl.
    type Url = closed < Url String >
      by "RFC 3986 section 3, URI (absolute, with an optional fragment), ASCII only"
      where Url(s): s is alpha scheme_char* ":"
                         ( "//" ((user_char | pct)* "@")?
                                ( "[" (ipv6 | ("v" | "V") hex*1.. "." user_char*1..) "]" | (reg_char | pct)* )
                                (":" digit*)?
                                ("/" (path_char | pct)*)*
                         | "/" ((path_char | pct)*1.. ("/" (path_char | pct)*)*)?
                         | (path_char | pct)*1.. ("/" (path_char | pct)*)*
                         )?
                         ("?" (query_char | pct)*)?
                         ("#" (query_char | pct)*)?
                                                          otherwise "not an absolute URI (RFC 3986): a scheme, \":\", then only URI characters, with \"%\" and two hex digits for any other"
      ok  Url("https://example.org"), Url("https://example.org/a/b?q=1&r=%C3%A9#top")
      ok  Url("http://user:pass@example.org:8080/"), Url("http://[2001:db8::1]:80/"), Url("http://192.0.2.1/")
      ok  Url("mailto:jan@example.org"), Url("urn:isbn:9780306406157"), Url("file:///etc/hosts")
      ok  Url("HTTPS://EXAMPLE.ORG/"), Url("http://[v1.fe80::a+en1]/"), Url("tel:+1-201-555-0123"), Url("a:")
      bad Url("example.org"), Url("//example.org/a"), Url("/a/b"), Url("https://exa mple.org")
      bad Url("https://example.org/%zz"), Url("https://example.org/%4"), Url("http://[::1%eth0]/")
      bad Url("http://[2001:db8::1/"), Url("https://example.org/ü"), Url("1http://x"), Url("http://a:b:c/")
      bad Url("https://example.org/a#b#c"), Url("")

    // An HTTP or HTTPS URL: HttpUrl("https://example.org/a?b#c"). RFC 9110
    // (section 4.2, http-URI and https-URI), with an optional fragment: the
    // scheme http or https in any case, "://", a non-empty host (an IP literal
    // in brackets or a registered name), optional port, path, query and
    // fragment, ASCII only. No userinfo (user:pass@host): RFC 9110 section
    // 4.2.4 deprecates it and advises rejecting it from untrusted sources
    // (use Url when a URL needs userinfo or another scheme).
    type HttpUrl = closed < HttpUrl String >
      by "RFC 9110 section 4.2, http or https URI (with an optional fragment), non-empty host, no userinfo (section 4.2.4), ASCII only"
      where HttpUrl(s): s is ("h" | "H") ("t" | "T") ("t" | "T") ("p" | "P") ("s" | "S")? "://"
                             ("[" (ipv6 | ("v" | "V") hex*1.. "." user_char*1..) "]" | (reg_char | pct)*1..)
                             (":" digit*)?
                             ("/" (path_char | pct)*)*
                             ("?" (query_char | pct)*)?
                             ("#" (query_char | pct)*)?
                                                          otherwise "not an http or https URL (RFC 9110): \"http://\" or \"https://\", a host (no userinfo), then only URI characters"
      ok  HttpUrl("https://example.org"), HttpUrl("https://example.org/a/b?q=1&r=%C3%A9#top")
      ok  HttpUrl("http://[2001:db8::1]:80/"), HttpUrl("http://192.0.2.1/"), HttpUrl("https://999.0.0.1?q")
      ok  HttpUrl("HTTPS://EXAMPLE.ORG/"), HttpUrl("hTtP://example.org"), HttpUrl("hTTpS://example.org:8080/a")
      ok  HttpUrl("http://[v1.fe80::a+en1]/"), HttpUrl("http://h:/")
      bad HttpUrl("example.org"), HttpUrl("//example.org/a"), HttpUrl("/a/b"), HttpUrl("https://exa mple.org")
      bad HttpUrl("https://example.org/%zz"), HttpUrl("http://[::1%eth0]/"), HttpUrl("https://example.org/ü")
      bad HttpUrl("mailto:jan@example.org"), HttpUrl("javascript:alert(1)"), HttpUrl("file:///etc/hosts")
      bad HttpUrl("http:bla"), HttpUrl("https:example.org"), HttpUrl("https:/example.org"), HttpUrl("hTtP:")
      bad HttpUrl("https://"), HttpUrl("hTTpS://"), HttpUrl("http://:80/"), HttpUrl("http://user:pass@example.org/")
      bad HttpUrl("http://user@example.org/"), HttpUrl("http://@example.org/"), HttpUrl("")

    // ── Email addresses ─────────────────────────────────────────────────────────

    // atext of RFC 5322, as WHATWG's valid email address takes it.
    chars atext = alnum | "!" | "#" | "$" | "%" | "&" | "'" | "*" | "+" | "-" | "/" | "=" | "?" | "^" | "_" | "`" | "{" | "|" | "}" | "~"
    chars ldh = alnum | "-"
    // A domain label: letters, digits and hyphens, not starting or ending with a
    // hyphen, at most 63 characters.
    pattern label = alnum (ldh*0..61 alnum)?

    // An email address: Email("jan@example.org"). WHATWG HTML's valid email
    // address, with the local part a dot-atom (RFC 5321 section 4.1.2
    // Dot-string: no leading, trailing or doubled dot; WHATWG takes those), and
    // RFC 5321's lengths. Not accepted: quoted local parts ("a b"@x), comments,
    // address literals (jan@[192.0.2.1]), non-ASCII (internationalised) addresses.
    // The domain is checked by its syntax only: a single label (jan@localhost) is
    // valid.
    type Email = closed < Email String >
      by "WHATWG HTML, valid email address, the local part an RFC 5321 Dot-string; RFC 5321 section 4.5.3.1 (lengths)"
      where Email(s):
        len(s) <= 254                                     otherwise "the address has more than 254 characters",
        s is {local: atext*1.. ("." atext*1..)*} "@" {domain: label ("." label)*}
                                                          otherwise "not an email address: a local part, \"@\" and a domain name",
        len(local) <= 64                                  otherwise "the local part has more than 64 characters",
        len(domain) <= 253                                otherwise "the domain has more than 253 characters"
      ok  Email("jan@example.org"), Email("first.last+tag@sub.example.co.uk"), Email("jan@localhost")
      ok  Email("!#$%&'*+-/=?^_`{|}~@example.org"), Email("a@b-c.d1")
      bad Email("jan@-example.org"), Email("jan@example-.org"), Email("jan.@example.org"), Email(".jan@example.org")
      bad Email("j..an@example.org"), Email("jan"), Email("jan@"), Email("@example.org"), Email("jan@example..org")
      bad Email("jan@ex ample.org"), Email("\"jan\"@example.org"), Email("jan@[192.0.2.1]"), Email("jän@example.org")

    """#
