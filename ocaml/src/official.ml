(* The official packages (spec/packages.md §3) and the standard modules (core
   §13.2), built in: byte for byte the files of extensions/ and spec/std/ at
   the version this library ships (the test suite checks that they are). The
   rules of their types are written in them, in the rule language. *)

let money_manifest = {|// The manifest of a schema package: its name and version are the identity of
// its types in every language (@haus-fmt/money@1#Money).
{ name: "@haus-fmt/money", version: "1.0.2" }
|}

let money_schema = {|// @haus-fmt/money: exact amounts with a currency.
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
|}

let geo_manifest = {|{ name: "@haus-fmt/geo", version: "1.0.2" }
|}

let geo_schema = {|// @haus-fmt/geo: points and boxes on the earth.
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
|}

let net_manifest = {net|{ name: "@haus-fmt/net", version: "1.1.0" }
|net}

(* Quoted with {net|…|net}: the schema has |} in an example. *)
let net_schema = {net|// @haus-fmt/net: URLs, email addresses and IP addresses.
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
|net}

(* (directory under extensions/, manifest, schema) *)
let all =
  [ ("money", money_manifest, money_schema); ("geo", geo_manifest, geo_schema); ("net", net_manifest, net_schema) ]

let std_time = {|// std/time: dates, times and durations.
//
//   import std/time (Date, Instant, Duration)
//
// The same model as JavaScript's Temporal and java.time, and no more than
// that. Payloads are RFC 3339 / RFC 9557 strings in the ISO (Gregorian)
// calendar; each type's rule below fixes exactly which strings are valid
// (spec/rules.md; spec/std/time.md gives the reasons). A
// binding keeps the text by default and may offer native types
// (Temporal.PlainDate, LocalDate, …) as codecs; a parser, which knows no
// schema, reads them as ordinary tagged strings.

// ── The calendar ─────────────────────────────────────────────────────────────

fn leap(y)       = y mod 4 == 0 and (y mod 100 != 0 or y mod 400 == 0)
fn days_in(y, m) = if m == 2 then (if leap(y) then 29 else 28)
                   else if m in { 4, 6, 9, 11 } then 30 else 31

// YYYY-MM-DD, years 0000-9999 (0000 is 1 BC), a day that exists in the
// proleptic Gregorian calendar.
pattern date = {year: digit*4 in 0..9999} "-" {month: digit*2 in 1..12} "-" {day: digit*2 in 1..31}
  where day in 1..days_in(year, month)                otherwise "the month has no such day"

// ── Times of day and offsets ─────────────────────────────────────────────────

// A fraction of a second: 1-9 digits (nanoseconds). Trailing zeros are
// allowed, and don't change the value (.250 is .25).
pattern frac = "." digit*1..9

// hh:mm:ss, seconds required: no 24:00:00, no leap second (:60).
pattern clock = {hour: digit*2 in 0..23} ":" {minute: digit*2 in 0..59} ":" {second: digit*2 in 0..59} frac?

// ±hh:mm up to ±23:59. The offset zero is Z or +00:00; -00:00 means something
// else in RFC 3339, and is not accepted.
pattern num_offset = {sign: "+" | "-"} {hours: digit*2 in 0..23} ":" {minutes: digit*2 in 0..59}
  where sign == "+" or hours + minutes > 0            otherwise "the offset zero is Z or +00:00, not -00:00"
pattern offset = "Z" | num_offset

// ── Zones ────────────────────────────────────────────────────────────────────

// An IANA zone name by its syntax, never looked up: at most 255 characters,
// parts of A-Z a-z 0-9 . _ + - separated by /, the first starting with a
// letter, no part empty, "." or "..". Not Z or z: that is the offset letter.
chars zone_char  = alnum | "." | "_" | "+" | "-"
chars zone_nodot = alnum | "_" | "+" | "-"
pattern zone_part = zone_nodot zone_char* | "." (zone_nodot zone_char* | "." zone_char zone_char*)
pattern zone_name = {name: alpha zone_char* ("/" zone_part)*}
  where len(name) <= 255                              otherwise "a zone name has at most 255 characters",
        name != "Z"                                   otherwise "Z is the offset letter, not a zone name",
        name != "z"                                   otherwise "Z is the offset letter, not a zone name"
pattern zone = zone_name | num_offset

// ── The types ────────────────────────────────────────────────────────────────

type Date = closed < Date String >                   // Date("2026-11-07")
  by "RFC 3339 full-date, years 0000-9999, proleptic Gregorian calendar"
  where Date(s): s is date                            otherwise "not a date YYYY-MM-DD (month 01-12, day 01-31)"
  ok  Date("2026-11-09"), Date("2024-02-29"), Date("0000-02-29")
  bad Date("2026-02-29"), Date("1900-02-29"), Date("2026-13-01"), Date("20261109")

type Time = closed < Time String >                   // Time("14:30:00.250")
  by "RFC 3339 partial-time, seconds required, no leap second"
  where Time(s): s is clock                           otherwise "not a time hh:mm:ss[.f] (hour 00-23, no leap second)"
  ok  Time("14:30:00.250"), Time("23:59:59.999999999")
  bad Time("24:00:00"), Time("23:59:60"), Time("14:30")

type DateTime = closed < DateTime String >           // DateTime("2026-11-07T14:30:00"), no zone
  by "RFC 3339 date-time without an offset"
  where DateTime(s): s is date "T" clock              otherwise "not a date-time YYYY-MM-DDThh:mm:ss[.f] without an offset"
  ok  DateTime("2026-11-09T14:30:00")
  bad DateTime("2026-11-09t14:30:00"), DateTime("2026-11-09T14:30:00Z")

type Instant = closed < Instant String >             // Instant("2026-11-07T14:30:00Z")
  by "RFC 3339 date-time"
  where Instant(s): s is date "T" clock offset        otherwise "not an instant YYYY-MM-DDThh:mm:ss[.f] and Z or ±hh:mm"
  ok  Instant("2026-11-09T14:30:00Z"), Instant("2026-11-09T14:30:00.5-23:59")
  ok  Instant("2026-11-09T13:30:00+00:00")
  bad Instant("2026-11-09T14:30:00-00:00"), Instant("2026-11-09T14:30:00")
  bad Instant("2026-11-09T14:30:00+24:00")

type ZonedDateTime = closed < ZonedDateTime String > // ZonedDateTime("2027-03-29T10:00:00+01:00[Europe/Lisbon]")
  by "RFC 9557: an RFC 3339 date-time and exactly one zone, an IANA name by its syntax or an offset"
  where ZonedDateTime(s): s is date "T" clock offset "[" zone "]"
                                                      otherwise "not a zoned date-time: an instant and one [zone]"
  ok  ZonedDateTime("2027-03-29T10:00:00+01:00[Europe/Lisbon]")
  ok  ZonedDateTime("2026-11-09T14:30:00Z[+01:00]"), ZonedDateTime("2026-11-09T14:30:00Z[Zulu]")
  bad ZonedDateTime("2024-01-01T00:00:00Z[Z]")
  bad ZonedDateTime("2027-03-29T10:00:00+01:00[Europe/../etc]")
  bad ZonedDateTime("2027-03-29T10:00:00+01:00[Europe/Lisbon][u-ca=iso8601]")

// ISO 8601 durations, one spelling per value: -?P[nY][nM][nW][nD][T[nH][nM][n[.f]S]].
// Numbers have no leading zero and no component is zero; the zero duration is
// zero seconds alone, unsigned, with or without a fraction of zeros (PT0S,
// PT0.000S). Zero whole seconds with a fraction that isn't zero (PT0.5S) are
// not zero. Years, months and weeks are below 2^32; days and time together
// below 2^53 seconds, the fraction not counted, and weeks counted only toward
// their own bound.
pattern count = "1".."9" digit*0..15                  // a whole number above zero, no leading zero
pattern subsecond = "0." {digits: "0"*0..8 "1".."9" digit*0..8}   // 0.f, f not all zeros
  where len(digits) <= 9                              otherwise "a fraction has at most 9 digits"

type Duration = closed < Duration String >           // Duration("PT1H30M"), ISO 8601
  by "ISO 8601 durations, one spelling per value"
  where Duration(s):
    s is {zero: "PT0" ("." "0"*1..9)? "S"}
       | "-"? "P" ({years:  count in 1..4294967295} "Y")?
                  ({months: count in 1..4294967295} "M")?
                  ({weeks:  count in 1..4294967295} "W")?
                  ({days:   count in 1..9007199254740991 div 86400} "D")?
                  ({t: "T"} ({hours:   count in 1..9007199254740991 div 3600} "H")?
                            ({minutes: count in 1..9007199254740991 div 60} "M")?
                            (({seconds: count in 1..9007199254740991} frac? | {subsec: subsecond}) "S")?)?
                                                      otherwise "not a duration in its one spelling: no leading zeros, no zero components",
    has(zero) or has(years) or has(months) or has(weeks) or has(days)
      or has(hours) or has(minutes) or has(seconds) or has(subsec)
                                                      otherwise "a duration has at least one component",
    not has(t) or has(hours) or has(minutes) or has(seconds) or has(subsec)
                                                      otherwise "T is followed by hours, minutes or seconds",
    (days ?? 0) * 86400 + (hours ?? 0) * 3600 + (minutes ?? 0) * 60 + (seconds ?? 0) <= 9007199254740991
                                                      otherwise "days and time together are 2^53 seconds or more"
  ok  Duration("PT1H30M"), Duration("P1Y2M3W4DT5H6M7.5S"), Duration("PT0S"), Duration("PT0.0S")
  ok  Duration("-PT0.001S"), Duration("PT9007199254740991.999999999S")
  bad Duration("P"), Duration("PT"), Duration("P01D"), Duration("P1DT0S"), Duration("-PT0S")
  bad Duration("-PT0.0S"), Duration("P1DT0.0S"), Duration("P104249991375D")

type YearMonth = closed < YearMonth String >         // YearMonth("2026-11")
  by "RFC 3339 date-fullyear and date-month"
  where YearMonth(s): s is digit*4 "-" {month: digit*2 in 1..12}
                                                      otherwise "not a year and month YYYY-MM (month 01-12)"
  ok  YearMonth("2026-11"), YearMonth("0000-01")
  bad YearMonth("2026-13"), YearMonth("2026-11-01")

type TimeZone = closed < TimeZone String >           // TimeZone("Europe/Lisbon"), IANA
  by "an IANA zone name by its syntax, or an offset ±hh:mm"
  where TimeZone(s): s is zone                        otherwise "not a zone name or an offset ±hh:mm"
  ok  TimeZone("Europe/Lisbon"), TimeZone("+01:00"), TimeZone("Etc/GMT+1")
  bad TimeZone("Z"), TimeZone("-00:00"), TimeZone("Europe//Lisbon")
|}

let std_uuid = {|// std/uuid: universally unique identifiers.
//
//   import std/uuid (Uuid)
//
// RFC 9562's text form, in lowercase only: 32 hexadecimal digits in groups of
// 8, 4, 4, 4 and 12. One spelling per value (RFC 9562 asks for lowercase
// output), so haus equality, the canonical form and the hash agree with UUID
// equality. The version and the variant are not checked, so a new UUID
// version never changes the type; the nil and max UUIDs are valid. An
// application that takes version 7 only checks that itself.

chars hex_lower = digit | "a".."f"

// A UUID: Uuid("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57").
type Uuid = closed < Uuid String >
  by "RFC 9562, section 4: the text form, in lowercase"
  where Uuid(s): s is hex_lower*8 "-" hex_lower*4 "-" hex_lower*4 "-" hex_lower*4 "-" hex_lower*12
                                                      otherwise "not a UUID: 8-4-4-4-12 lowercase hexadecimal digits"
  ok  Uuid("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57"), Uuid("00000000-0000-0000-0000-000000000000")
  ok  Uuid("ffffffff-ffff-ffff-ffff-ffffffffffff"), Uuid("0190c7a8-5b6e-fd3f-ea41-6c2e8f1b0d57")
  bad Uuid("0190C7A8-5B6E-7D3F-9A41-6C2E8F1B0D57"), Uuid("{0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57}")
  bad Uuid("0190c7a85b6e7d3f9a416c2e8f1b0d57"), Uuid("")
|}

(* (name under spec/std/, schema) *)
let std = [ ("time", std_time); ("uuid", std_uuid) ]
