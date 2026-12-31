## Tests of the official packages' rules and std/uuid's, written in their
## schemas in the rule language and checked by the generated modules: the
## `ok` and `bad` examples of the schemas (extensions/*/schema.haus,
## spec/std/uuid.schema.haus), and the rules inside the types of a package
## that uses the official packages (rust/haus-build-tests/travel.schema.haus),
## as rust/haus-build-tests/tests/rules.rs checks them.
import haus.Decode
import haus.Encode
import haus.ErrorCode
import haus.StdUuid
import haus.Value
import money.HausFmtMoney
import geo.HausFmtGeo
import net.HausFmtNet
import travel.HausTestTravel
import Travel

RulesTest := [].{

	## The examples of a type that don't hold, with why (spec/rules.md §10):
	## an `ok` one decodes as the type and encodes again; a `bad` one is
	## `rule-rejected` at `$`, by the rule of the type `id`.
	failures : Str, List((Bool, Str)), (Value -> Try(t, Decode.Error)), (t, Encode.Encoder -> Try(Encode.Encoded(Value), Encode.Error)) -> List(Str)
	failures = |id, examples, decode, encode|
		examples.keep_oks(
			|(ok, text)| match (ok, Decode.one(text, decode)) {
				(True, Ok(x)) => match Encode.value(x, encode) {
					Ok(_) => Err({})
					Err(e) => Ok("ok ${text}: can't write it: ${Encode.message(e)}")
				}
				(False, Err(Decode(e))) if e.code == "rule-rejected" and e.path == "" and e.detail == Rule({ type: id }) => Err({})
				(True, Err(Decode(e))) => Ok("ok ${text}: rejected: ${Decode.message(e)}")
				(False, Err(Decode(e))) => Ok("bad ${text}: rejected with ${e.code}: ${Decode.message(e)}")
				(False, Ok(_)) => Ok("bad ${text}: accepted")
				(_, Err(Syntax(e))) => Ok("${text}: doesn't parse: ${e.reason}")
			},
		)

	## The examples of `@haus-fmt/money@1#Currency`.
	currency : List((Bool, Str))
	currency = [(True, "EUR"), (True, "USD"), (True, "CHF"), (True, "JPY"), (True, "BTC"), (False, "Eur"), (False, "EURO"), (False, "E1R"), (False, "US"), (False, "Bitcoin"), (False, "CHF(1)")]

	## The examples of `@haus-fmt/geo@1#LatLng`.
	lat_lng : List((Bool, Str))
	lat_lng = [
		(True, "LatLng(38.7223, -9.1393)"),
		(True, "LatLng(90, 180)"),
		(True, "LatLng(-90, -180)"),
		(True, "LatLng(-0, 0)"),
		(True, "LatLng(90.00000000000000001, 0)"),
		(False, "LatLng(91, 0)"),
		(False, "LatLng(-90.0000001, 0)"),
		(False, "LatLng(0, 180.5)"),
		(False, "LatLng(NaN, 0)"),
		(False, "LatLng(0, NaN)"),
		(False, "LatLng(Infinity, 0)"),
		(False, "LatLng(0, NegInfinity)"),
	]

	## The examples of `@haus-fmt/geo@1#BBox`.
	b_box : List((Bool, Str))
	b_box = [
		(True, "BBox(LatLng(38.69, -9.23), LatLng(38.80, -9.09))"),
		(True, "BBox(LatLng(0, 170), LatLng(10, -170))"),
		(True, "BBox(LatLng(5, 5), LatLng(5, 5))"),
		(True, "BBox(LatLng(1, 2), LatLng(3, 4))"),
		(True, "BBox(LatLng(0, 180), LatLng(10, -180))"),
		(False, "BBox(LatLng(10, 0), LatLng(0, 1))"),
		(False, "BBox(LatLng(10, 0), LatLng(0, 0))"),
	]

	## The examples of `std/uuid#Uuid`.
	uuid : List((Bool, Str))
	uuid = [
		(True, "Uuid(\"0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57\")"),
		(True, "Uuid(\"00000000-0000-0000-0000-000000000000\")"),
		(True, "Uuid(\"ffffffff-ffff-ffff-ffff-ffffffffffff\")"),
		(True, "Uuid(\"0190c7a8-5b6e-fd3f-ea41-6c2e8f1b0d57\")"),
		(False, "Uuid(\"0190C7A8-5B6E-7D3F-9A41-6C2E8F1B0D57\")"),
		(False, "Uuid(\"{0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57}\")"),
		(False, "Uuid(\"0190c7a85b6e7d3f9a416c2e8f1b0d57\")"),
		(False, "Uuid(\"\")"),
	]

	## The examples of `@haus-fmt/net@1#Ipv4`.
	ipv4 : List((Bool, Str))
	ipv4 = [
		(True, "Ipv4(\"192.0.2.1\")"),
		(True, "Ipv4(\"0.0.0.0\")"),
		(True, "Ipv4(\"255.255.255.255\")"),
		(True, "Ipv4(\"10.0.0.255\")"),
		(False, "Ipv4(\"256.0.0.1\")"),
		(False, "Ipv4(\"01.2.3.4\")"),
		(False, "Ipv4(\"1.2.3\")"),
		(False, "Ipv4(\"1.2.3.4.5\")"),
		(False, "Ipv4(\"1.2.3.4 \")"),
		(False, "Ipv4(\"0x7f.0.0.1\")"),
		(False, "Ipv4(\"\")"),
	]

	## The examples of `@haus-fmt/net@1#Ipv6`.
	ipv6 : List((Bool, Str))
	ipv6 = [
		(True, "Ipv6(\"2001:db8::ff00:42:8329\")"),
		(True, "Ipv6(\"2001:0DB8:0000:0000:0000:ff00:0042:8329\")"),
		(True, "Ipv6(\"::\")"),
		(True, "Ipv6(\"::1\")"),
		(True, "Ipv6(\"fe80::\")"),
		(True, "Ipv6(\"::ffff:192.0.2.128\")"),
		(True, "Ipv6(\"1:2:3:4:5:6:7:8\")"),
		(False, "Ipv6(\"2001:db8::ff00::8329\")"),
		(False, "Ipv6(\"1:2:3:4:5:6:7:8:9\")"),
		(False, "Ipv6(\"1:2:3:4:5:6:7\")"),
		(False, "Ipv6(\"fe80::1%eth0\")"),
		(False, "Ipv6(\"::ffff:192.0.2.256\")"),
		(False, "Ipv6(\"12345::\")"),
		(False, "Ipv6(\"[::1]\")"),
		(False, "Ipv6(\":::\")"),
		(False, "Ipv6(\"\")"),
	]

	## The examples of `@haus-fmt/net@1#Ip`.
	ip : List((Bool, Str))
	ip = [
		(True, "Ip(\"192.0.2.1\")"),
		(True, "Ip(\"2001:db8::1\")"),
		(True, "Ip(\"::\")"),
		(True, "Ip(\"::ffff:192.0.2.1\")"),
		(False, "Ip(\"256.0.0.1\")"),
		(False, "Ip(\"2001:db8::1::\")"),
		(False, "Ip(\"fe80::1%eth0\")"),
		(False, "Ip(\"localhost\")"),
		(False, "Ip(\"\")"),
	]

	## The examples of `@haus-fmt/net@1#Url`.
	url : List((Bool, Str))
	url = [
		(True, "Url(\"https://example.org\")"),
		(True, "Url(\"https://example.org/a/b?q=1&r=%C3%A9#top\")"),
		(True, "Url(\"http://user:pass@example.org:8080/\")"),
		(True, "Url(\"http://[2001:db8::1]:80/\")"),
		(True, "Url(\"http://192.0.2.1/\")"),
		(True, "Url(\"mailto:jan@example.org\")"),
		(True, "Url(\"urn:isbn:9780306406157\")"),
		(True, "Url(\"file:///etc/hosts\")"),
		(True, "Url(\"HTTPS://EXAMPLE.ORG/\")"),
		(True, "Url(\"http://[v1.fe80::a+en1]/\")"),
		(True, "Url(\"tel:+1-201-555-0123\")"),
		(True, "Url(\"a:\")"),
		(False, "Url(\"example.org\")"),
		(False, "Url(\"//example.org/a\")"),
		(False, "Url(\"/a/b\")"),
		(False, "Url(\"https://exa mple.org\")"),
		(False, "Url(\"https://example.org/%zz\")"),
		(False, "Url(\"https://example.org/%4\")"),
		(False, "Url(\"http://[::1%eth0]/\")"),
		(False, "Url(\"http://[2001:db8::1/\")"),
		(False, "Url(\"https://example.org/ü\")"),
		(False, "Url(\"1http://x\")"),
		(False, "Url(\"http://a:b:c/\")"),
		(False, "Url(\"https://example.org/a#b#c\")"),
		(False, "Url(\"\")"),
	]

	## The examples of `@haus-fmt/net@1#HttpUrl`.
	http_url : List((Bool, Str))
	http_url = [
		(True, "HttpUrl(\"https://example.org\")"),
		(True, "HttpUrl(\"https://example.org/a/b?q=1&r=%C3%A9#top\")"),
		(True, "HttpUrl(\"http://[2001:db8::1]:80/\")"),
		(True, "HttpUrl(\"http://192.0.2.1/\")"),
		(True, "HttpUrl(\"https://999.0.0.1?q\")"),
		(True, "HttpUrl(\"HTTPS://EXAMPLE.ORG/\")"),
		(True, "HttpUrl(\"hTtP://example.org\")"),
		(True, "HttpUrl(\"hTTpS://example.org:8080/a\")"),
		(True, "HttpUrl(\"http://[v1.fe80::a+en1]/\")"),
		(True, "HttpUrl(\"http://h:/\")"),
		(False, "HttpUrl(\"example.org\")"),
		(False, "HttpUrl(\"//example.org/a\")"),
		(False, "HttpUrl(\"/a/b\")"),
		(False, "HttpUrl(\"https://exa mple.org\")"),
		(False, "HttpUrl(\"https://example.org/%zz\")"),
		(False, "HttpUrl(\"http://[::1%eth0]/\")"),
		(False, "HttpUrl(\"https://example.org/ü\")"),
		(False, "HttpUrl(\"mailto:jan@example.org\")"),
		(False, "HttpUrl(\"javascript:alert(1)\")"),
		(False, "HttpUrl(\"file:///etc/hosts\")"),
		(False, "HttpUrl(\"http:bla\")"),
		(False, "HttpUrl(\"https:example.org\")"),
		(False, "HttpUrl(\"https:/example.org\")"),
		(False, "HttpUrl(\"hTtP:\")"),
		(False, "HttpUrl(\"https://\")"),
		(False, "HttpUrl(\"hTTpS://\")"),
		(False, "HttpUrl(\"http://:80/\")"),
		(False, "HttpUrl(\"http://user:pass@example.org/\")"),
		(False, "HttpUrl(\"http://user@example.org/\")"),
		(False, "HttpUrl(\"http://@example.org/\")"),
		(False, "HttpUrl(\"\")"),
	]

	## The examples of `@haus-fmt/net@1#Email`.
	email : List((Bool, Str))
	email = [
		(True, "Email(\"jan@example.org\")"),
		(True, "Email(\"first.last+tag@sub.example.co.uk\")"),
		(True, "Email(\"jan@localhost\")"),
		(True, "Email(\"!#$%&'*+-/=?^_`{|}~@example.org\")"),
		(True, "Email(\"a@b-c.d1\")"),
		(False, "Email(\"jan@-example.org\")"),
		(False, "Email(\"jan@example-.org\")"),
		(False, "Email(\"jan.@example.org\")"),
		(False, "Email(\".jan@example.org\")"),
		(False, "Email(\"j..an@example.org\")"),
		(False, "Email(\"jan\")"),
		(False, "Email(\"jan@\")"),
		(False, "Email(\"@example.org\")"),
		(False, "Email(\"jan@example..org\")"),
		(False, "Email(\"jan@ex ample.org\")"),
		(False, "Email(\"\\\"jan\\\"@example.org\")"),
		(False, "Email(\"jan@[192.0.2.1]\")"),
		(False, "Email(\"jän@example.org\")"),
	]

	## The same travel as rust/haus-build-tests/tests/rules.rs.
	travel : Str
	travel =
		\\{ trips: [{ fare: Money(12.50, EUR), area: BBox(LatLng(0, 170), LatLng(10, -170)), stops: [LatLng(-0, 0), LatLng(38.7223, -9.1393)], legs: [Walk, Ride { fare: Money(3.10, EUR), from: LatLng(38.7, -9.1), to: LatLng(38.8, -9.2) }, Tip(CHF)] }], traveller: { name: "Ada" }, budget: Money(100.00, USD) }
}

## `x` encoded with `encode` (at the top, for a reader with the default limits), as text.
encoded_text : b, (b, Encode.Encoder -> Try(Encode.Encoded(Value), Encode.Error)) -> Try(Str, Encode.Error)
encoded_text = |x, encode| Encode.value(x, encode).map_ok(Encode.to_str)

# ── the examples ──

expect RulesTest.failures("@haus-fmt/money@1#Currency", RulesTest.currency, HausFmtMoney.decode_currency, HausFmtMoney.encode_currency) == []
expect RulesTest.failures("@haus-fmt/geo@1#LatLng", RulesTest.lat_lng, HausFmtGeo.decode_lat_lng, HausFmtGeo.encode_lat_lng) == []
expect RulesTest.failures("@haus-fmt/geo@1#BBox", RulesTest.b_box, HausFmtGeo.decode_b_box, HausFmtGeo.encode_b_box) == []
expect RulesTest.failures("@haus-fmt/net@1#Url", RulesTest.url, HausFmtNet.decode_url, HausFmtNet.encode_url) == []
expect RulesTest.failures("@haus-fmt/net@1#HttpUrl", RulesTest.http_url, HausFmtNet.decode_http_url, HausFmtNet.encode_http_url) == []
expect RulesTest.failures("@haus-fmt/net@1#Email", RulesTest.email, HausFmtNet.decode_email, HausFmtNet.encode_email) == []
expect RulesTest.failures("@haus-fmt/net@1#Ipv4", RulesTest.ipv4, HausFmtNet.decode_ipv4, HausFmtNet.encode_ipv4) == []
expect RulesTest.failures("@haus-fmt/net@1#Ipv6", RulesTest.ipv6, HausFmtNet.decode_ipv6, HausFmtNet.encode_ipv6) == []
expect RulesTest.failures("@haus-fmt/net@1#Ip", RulesTest.ip, HausFmtNet.decode_ip, HausFmtNet.encode_ip) == []
expect RulesTest.failures("std/uuid#Uuid", RulesTest.uuid, StdUuid.decode_uuid, StdUuid.encode_uuid) == []

# A Money has no rule of its own: its currency's rejects, at its place.
expect match Decode.one("Money(19.90, Eur)", HausFmtMoney.decode_money) {
	Err(Decode(e)) => (e.code, ErrorCode.place(e.path), e.detail) == ("rule-rejected", "$[1]", Rule({ type: "@haus-fmt/money@1#Currency" }))
	_ => False
}
# The amount is kept as written: scale, sign, exponent.
expect ["Money(19.90, EUR)", "Money(-0, EUR)", "Money(0.000, EUR)", "Money(1e3, EUR)"].all(
	|text| match Decode.one(text, HausFmtMoney.decode_money) {
		Ok(m) => encoded_text(m, HausFmtMoney.encode_money) == Ok(text)
		Err(_) => False
	},
)
# Encoding a value the rule rejects is `cannot-encode`.
expect match Encode.value(Bare("Eur"), HausFmtMoney.encode_currency) {
	Err(e) => e.code == "cannot-encode"
	Ok(_) => False
}
# Checked on the decoded float: rounds to 90 (and 180), accepted, written as the float it is.
expect match Decode.one("LatLng(90.00000000000000001, 180.00000000000000001)", HausFmtGeo.decode_lat_lng) {
	Ok(p) => encoded_text(p, HausFmtGeo.encode_lat_lng) == Ok("LatLng(90, 180)")
	Err(_) => False
}
# Negative zero is kept.
expect match Decode.one("LatLng(-0, -0)", HausFmtGeo.decode_lat_lng) {
	Ok(p) => encoded_text(p, HausFmtGeo.encode_lat_lng) == Ok("LatLng(-0, -0)")
	Err(_) => False
}

# ── the rules inside another package's types ──

# Decoded and encoded back to the same text.
expect match Decode.one(RulesTest.travel, Travel.decode_travel) {
	Ok(t) => {
		traveller : HausTestTravel.Traveller
		traveller = t.traveller
		traveller.name == "Ada" and encoded_text(t, Travel.encode_travel) == Ok(RulesTest.travel)
	}
	Err(_) => False
}

# The rules reject wherever the type is, as `rule-rejected` with the type's
# id, from the inside out: a currency's rule runs before the Money that
# holds it, and rejects at the currency's own place.
rejected = |from, to| match Decode.one(RulesTest.travel.replace_first(from, to), Travel.decode_travel) {
	Err(Decode(e)) if e.code == "rule-rejected" => Ok((ErrorCode.place(e.path), e.detail))
	Err(Decode(e)) => Err(e.code)
	_ => Err("accepted")
}
expect rejected("Money(3.10, EUR)", "Money(3.10, Eur)") == Ok(("$.trips[0].legs[1].fare[1]", Rule({ type: "@haus-fmt/money@1#Currency" })))
expect rejected("Tip(CHF)", "Tip(CHFR)") == Ok(("$.trips[0].legs[2][0]", Rule({ type: "@haus-fmt/money@1#Currency" })))
expect rejected("LatLng(-0, 0)", "LatLng(-0, 181)") == Ok(("$.trips[0].stops[0]", Rule({ type: "@haus-fmt/geo@1#LatLng" })))
expect rejected("LatLng(38.8, -9.2)", "LatLng(NaN, -9.2)") == Ok(("$.trips[0].legs[1].to", Rule({ type: "@haus-fmt/geo@1#LatLng" })))
expect rejected("LatLng(10, -170)", "LatLng(-10, -170)") == Ok(("$.trips[0].area", Rule({ type: "@haus-fmt/geo@1#BBox" })))
expect rejected("LatLng(10, -170)", "LatLng(91, -170)") == Ok(("$.trips[0].area[1]", Rule({ type: "@haus-fmt/geo@1#LatLng" })))
expect rejected("Money(100.00, USD)", "Money(100.00, US)") == Ok(("$.budget[1]", Rule({ type: "@haus-fmt/money@1#Currency" })))
expect rejected("Money(12.50, EUR)", "Money(12.50, EUR(1))") == Ok(("$.trips[0].fare[1]", Rule({ type: "@haus-fmt/money@1#Currency" })))
# The JSON form names the type (spec §17), and no rule.
expect match Decode.one(RulesTest.travel.replace_first("Tip(CHF)", "Tip(CHFR)"), Travel.decode_travel) {
	Err(Decode(e)) => {
		json = Decode.error_json(e)
		json.contains("\"path\":\"$.trips[0].legs[2][0]\",\"type\":\"@haus-fmt/money@1#Currency\",\"hint\":") and !json.contains("\"rule\"")
	}
	_ => False
}
