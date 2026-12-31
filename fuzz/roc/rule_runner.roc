## The Roc runner of the rule fuzzer (../README.md, "Rules"):
## `rule_runner FILE` reads lines `TYPE HEX` (a value's haus text as
## hex-encoded UTF-8), decodes the value with the generated module of its
## type, which checks the type's rule in the rule language (the official
## packages' schemas, and std/uuid's): money.HausFmtMoney for `Money` and
## `Currency`, geo.HausFmtGeo for `LatLng` and `BBox`, net.HausFmtNet for
## `Url`, `Email`, `Ipv4`, `Ipv6` and `Ip`, haus.StdUuid for `Uuid`. It
## encodes the result and prints one line each: `ok <canonical form>` or
## `err <place> <code> <reason>` (`-` for an input that isn't one value).
app [main!] {
	haus: "../../roc/package/main.roc",
	money: "../../extensions/money/roc/main.roc",
	geo: "../../extensions/geo/roc/main.roc",
	net: "../../extensions/net/roc/main.roc",
	pf: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
}

import pf.OsStr
import pf.Path
import pf.Stdout
import haus.Value
import haus.Decode
import haus.Encode
import haus.ErrorCode
import haus.StdUuid
import money.HausFmtMoney
import geo.HausFmtGeo
import net.HausFmtNet

main! : List(OsStr) => Try({}, _)
main! = |args| {
	file = match args.map(|a| OsStr.to_str_try(a) ?? "") {
		[f] => f
		_ => ""
	}
	path : Path
	path = "${file}"
	bytes = path.read_bytes!()?
	var $line = []
	for b in bytes {
		if b == '\n' {
			Stdout.line!(run($line))?
			$line = []
		} else {
			$line = $line.append(b)
		}
	}
	Ok({})
}

## One line: `TYPE HEX`.
run : List(U8) -> Str
run = |line| {
	sp = space(line, 0)
	ty = text(line.sublist({ start: 0, len: sp }))
	hex = line.sublist({ start: sp + 1, len: line.len() - sp - 1 })
	var $bytes = []
	var $i = 0
	while $i + 1 < hex.len() {
		$bytes = $bytes.append(nibble(at(hex, $i)) * 16 + nibble(at(hex, $i + 1)))
		$i = $i + 2
	}
	match Str.from_utf8($bytes) {
		Ok(input) => match Value.parse_all(input) {
			Ok([v]) => match ty {
				"Money" => typed(v, HausFmtMoney.decode_money, HausFmtMoney.encode_money)
				"Currency" => typed(v, HausFmtMoney.decode_currency, HausFmtMoney.encode_currency)
				"LatLng" => typed(v, HausFmtGeo.decode_lat_lng, HausFmtGeo.encode_lat_lng)
				"BBox" => typed(v, HausFmtGeo.decode_b_box, HausFmtGeo.encode_b_box)
				"Url" => typed(v, HausFmtNet.decode_url, HausFmtNet.encode_url)
				"HttpUrl" => typed(v, HausFmtNet.decode_http_url, HausFmtNet.encode_http_url)
				"Email" => typed(v, HausFmtNet.decode_email, HausFmtNet.encode_email)
				"Ipv4" => typed(v, HausFmtNet.decode_ipv4, HausFmtNet.encode_ipv4)
				"Ipv6" => typed(v, HausFmtNet.decode_ipv6, HausFmtNet.encode_ipv6)
				"Ip" => typed(v, HausFmtNet.decode_ip, HausFmtNet.encode_ip)
				"Uuid" => typed(v, StdUuid.decode_uuid, StdUuid.encode_uuid)
				_ => "crash no type ${ty}"
			}
			_ => "err $ - not a single value"
		}
		Err(_) => "err $ - invalid UTF-8"
	}
}

## Decode with the type's generated decoder (its shape, then its rule),
## and encode what it decoded.
typed : Value, (Value -> Try(t, Decode.Error)), (t, Encode.Encoder -> Try(Encode.Encoded(Value), Encode.Error)) -> Str
typed = |v, decode, encode| match decode(v) {
	Ok(x) => match Encode.value(x, encode) {
		Ok(encoded) => "ok ${Encode.canonical(encoded)}"
		Err(e) => "crash encoding failed: ${one_line(Encode.message(e))}"
	}
	Err(e) => "err ${ErrorCode.place(e.path)} ${e.code} ${one_line(e.reason)}"
}

## A reason on one line.
one_line : Str -> Str
one_line = |s| s.replace_each("\r", "\\r").replace_each("\n", "\\n")

## The index of the next space from `from`, or the end.
space : List(U8), U64 -> U64
space = |line, from| {
	var $at = from
	while $at < line.len() and at(line, $at) != ' ' {
		$at = $at + 1
	}
	$at
}

text : List(U8) -> Str
text = |bs| match Str.from_utf8(bs) {
	Ok(s) => s
	Err(_) => ""
}

nibble : U8 -> U8
nibble = |c| if c >= 'a' c - 'a' + 10 else c - '0'

at : List(U8), U64 -> U8
at = |s, i| match s.get(i) {
	Ok(b) => b
	Err(_) => 0
}
