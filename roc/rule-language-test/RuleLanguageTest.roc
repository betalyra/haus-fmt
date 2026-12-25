## Tests of the rule language (spec/rules.md) in generated modules: Ruled
## (ruled.schema.haus), Geo and StdTime (test-suite/rules/schemas), each
## generated with haus-gen (../examples/gen.sh). Each type's rule is checked
## by haus.Rules wherever the module decodes or encodes: haus text, values,
## schema-based JSON, encoders, inside out, and inside a Secret.
import haus.Decode
import haus.Encode
import haus.ErrorCode
import haus.FromJson
import haus.JsonValue
import haus.Rules
import haus.ToJson
import haus.Value
import Geo
import Hostile
import Ruled
import StdTime

RuleLanguageTest := [].{}

## What decoding `text` with `decoder` gives: `ok`, or the error's code,
## place (spec §15) and message, and the type whose rule rejected it.
decoded : Str, (Value -> Try(a, Decode.Error)) -> Str
decoded = |text, decoder| match Decode.one(text, decoder) {
	Ok(_) => "ok"
	Err(Decode(e)) => shown(e)
	Err(Syntax(e)) => "syntax ${e.code}"
}

## The same for schema-based JSON.
from_json : Str, (JsonValue -> Try(a, Decode.Error)) -> Str
from_json = |text, reader| match JsonValue.parse(text) {
	Ok(j) =>
		match reader(j) {
			Ok(_) => "ok"
			Err(e) => shown(e)
		}
	Err(e) => "syntax ${e.code}"
}

shown : Decode.Error -> Str
shown = |e| {
	by = match e.detail {
		Rule({ type }) => " (${type})"
		_ => ""
	}
	"${e.code} at ${ErrorCode.place(e.path)}: ${e.reason}${by}"
}

# ── a type's own rule, and its message ───────────────────────

expect decoded("Pos(1)", Ruled.decode_pos) == "ok"
expect decoded("Pos(0)", Ruled.decode_pos) == "rule-rejected at $: not positive (./ruled#Pos)"
# The shape first: no rule is checked on a value of another shape.
expect decoded("Pos(\"1\")", Ruled.decode_pos) == "type-mismatch at $[0]: expected a number (Int32), found a string"
expect decoded("EUR", Ruled.decode_code) == "ok"
expect decoded("Eur", Ruled.decode_code) == "rule-rejected at $: not three capital letters (./ruled#Code)"
# A tag clause rejects a value with a payload (§4.3).
expect decoded("EUR(1)", Ruled.decode_code) == "rule-rejected at $: not three capital letters (./ruled#Code)"
expect decoded("EUR {}", Ruled.decode_code) == "rule-rejected at $: not three capital letters (./ruled#Code)"

# A Float32 is checked as the float its literal rounds to (§2.3).
expect decoded("Small(16777217)", Ruled.decode_small) == "ok"
expect decoded("Small(16777218)", Ruled.decode_small) == "rule-rejected at $: above 2^24 (./ruled#Small)"

# The conditions in order, length first, a capture's range, a named pattern's conditions (§9.2, §9.3).
expect decoded("Item(\"AB-7\", Pos(1))", Ruled.decode_item) == "ok"
expect decoded("Item(\"AB-8\", Pos(1))", Ruled.decode_item) == "rule-rejected at $: an even number (./ruled#Item)"
expect decoded("Item(\"AB-1234567\", Pos(1))", Ruled.decode_item) == "rule-rejected at $: longer than 6 characters (./ruled#Item)"
expect decoded("Item(\"AB-1234567890123\", Pos(1))", Ruled.decode_item) == "rule-rejected at $: a condition does not hold (./ruled#Item)"
expect decoded("Item(\"ab-1\", Pos(1))", Ruled.decode_item) == "rule-rejected at $: not a product code (./ruled#Item)"
expect decoded("Item(\"AB-000\", Pos(1))", Ruled.decode_item) == "rule-rejected at $: not a product code (./ruled#Item)"
expect decoded("Item(\"AB-ÄÖ\", Pos(1))", Ruled.decode_item) == "rule-rejected at $: not a product code (./ruled#Item)"
# A case without a clause is not checked.
expect decoded("Gift", Ruled.decode_item) == "ok"

# ── the parts' rules first, at their places ──────────────────

order = |items, code, total| "{ items: [${items}], code: ${code}, total: ${total} }"

expect decoded(order("Item(\"AB-1\", Pos(2)), Gift", "EUR", "Pos(3)"), Ruled.decode_order) == "ok"
expect decoded(order("Gift, Item(\"AB-2\", Pos(1))", "EUR", "Pos(3)"), Ruled.decode_order) == "rule-rejected at $.items[1]: an even number (./ruled#Item)"
# The part's rule, before the rule of the value it is in.
expect decoded(order("Item(\"AB-2\", Pos(0))", "EUR", "Pos(3)"), Ruled.decode_order) == "rule-rejected at $.items[0][1]: not positive (./ruled#Pos)"
expect decoded(order("", "Eur", "Pos(3)"), Ruled.decode_order) == "rule-rejected at $.code: not three capital letters (./ruled#Code)"
# A type that names a type with a rule (`type Count = Pos`) has that rule.
expect decoded(order("", "EUR", "Pos(0)"), Ruled.decode_order) == "rule-rejected at $.total: not positive (./ruled#Pos)"
# Inside a Secret, the error says nothing of the value (§9.5).
expect decoded("{ items: [], code: EUR, total: Pos(1), pin: Pos(0) }", Ruled.decode_order) == "invalid-secret at $.pin: not a valid Secret Pos (the value is hidden)"
expect decoded("{ items: [], code: EUR, total: Pos(1), pin: Pos(7) }", Ruled.decode_order) == "ok"

# A rule on a value with a secret in it: decoding checks it on the whole value, and
# only a revealing encoder writes the value back.
expect decoded("Login(\"ada.lovelace\", \"hunter2\")", Ruled.decode_login) == "rule-rejected at $: a long user name (./ruled#Login)"
expect from_json("{\"_tag\": \"Login\", \"values\": [\"ada\", \"hunter2\"]}", Ruled.from_json_login) == "ok"
expect {
	login = Decode.one("Login(\"ada\", \"hunter2\")", Ruled.decode_login)
	place = |r| r.map_err(|e| "${e.code} at ${ErrorCode.place(e.path)}")
	login.map_ok(|x| place(Encode.value(x, Ruled.encode_login).map_ok(Encode.to_str))) == Ok(Err("cannot-encode at $[1]"))
		and login.map_ok(|x| place(Encode.value(x, Encode.reveal_secrets(Ruled.encode_login)).map_ok(Encode.to_str))) == Ok(Ok("Login(\"ada\", \"hunter2\")"))
		and login.map_ok(|x| place(ToJson.to_str(x, Ruled.to_json_login))) == Ok(Err("cannot-encode at $[1]"))
		and login.map_ok(|x| place(ToJson.to_str(x, Encode.reveal_secrets(Ruled.to_json_login)))) == Ok(Ok("{\"_tag\":\"Login\",\"values\":[\"ada\",\"hunter2\"]}"))
}

# ── encoding ─────────────────────────────────────────────────

expect Encode.value(Bare("EUR"), Ruled.encode_code).map_ok(Encode.to_str) == Ok("EUR")
expect
	match Encode.value(Bare("Eur"), Ruled.encode_code) {
		Err(e) => (e.code, e.reason, e.path) == ("cannot-encode", "not three capital letters (the rule of ./ruled#Code)", "")
		Ok(_) => Bool.False
	}
# A decoded value encodes; one changed so that its rule rejects it doesn't, at its place.
expect
	match Decode.one(order("Item(\"AB-1\", Pos(2))", "EUR", "Pos(3)"), Ruled.decode_order) {
		Ok(o) =>
			match Encode.value({ ..o, code: Bare("EURO") }, Ruled.encode_order) {
				Err(e) => (e.code, ErrorCode.place(e.path)) == ("cannot-encode", "$.code")
				Ok(_) => Bool.False
			}
		Err(_) => Bool.False
	}

# ── schema-based JSON ────────────────────────────────────────

expect
	match Decode.one("Small(1.5)", Ruled.decode_small) {
		Ok(x) =>
			match Ruled.to_json_small(x, Encode.top) {
				Ok(written) =>
					match JsonValue.to_str(written.value) {
						Ok(text) => from_json(text, Ruled.from_json_small) == "ok" and from_json(Str.replace_first(text, "1.5", "16777218"), Ruled.from_json_small) == "rule-rejected at $: above 2^24 (./ruled#Small)"
						Err(_) => Bool.False
					}
				Err(_) => Bool.False
			}
		Err(_) => Bool.False
	}

# ── the official schemas' rules ──────────────────────────────

expect decoded("LatLng(38.7223, -9.1393)", Geo.decode_lat_lng) == "ok"
expect decoded("LatLng(90.00000000000000001, 0)", Geo.decode_lat_lng) == "ok"
expect decoded("LatLng(91, 0)", Geo.decode_lat_lng) == "rule-rejected at $: the latitude is not between -90 and 90 (./geo#LatLng)"
expect decoded("LatLng(0, NaN)", Geo.decode_lat_lng) == "rule-rejected at $: the longitude is not between -180 and 180 (./geo#LatLng)"
expect decoded("LatLng(-0, NegInfinity)", Geo.decode_lat_lng) == "rule-rejected at $: the longitude is not between -180 and 180 (./geo#LatLng)"
expect decoded("BBox(LatLng(0, 170), LatLng(10, -170))", Geo.decode_b_box) == "ok"
expect decoded("BBox(LatLng(10, 0), LatLng(0, 0))", Geo.decode_b_box) == "rule-rejected at $: the south edge is north of the north edge (./geo#BBox)"
expect decoded("BBox(LatLng(0, 0), LatLng(91, 1))", Geo.decode_b_box) == "rule-rejected at $[1]: the latitude is not between -90 and 90 (./geo#LatLng)"
expect decoded("Date(\"2024-02-29\")", StdTime.decode_date) == "ok"
expect decoded("Date(\"2025-02-29\")", StdTime.decode_date) |> Str.starts_with("rule-rejected at $: ")
expect decoded("Instant(\"2026-11-07T14:30:00Z\")", StdTime.decode_instant) == "ok"
expect decoded("Instant(\"2026-11-07T24:30:00Z\")", StdTime.decode_instant) |> Str.starts_with("rule-rejected at $: ")
expect decoded("ZonedDateTime(\"2027-03-29T10:00:00+01:00[Europe/Lisbon]\")", StdTime.decode_zoned_date_time) == "ok"
expect decoded("ZonedDateTime(\"2027-03-29T10:00:00+01:00[${"A".repeat(300)}]\")", StdTime.decode_zoned_date_time) |> Str.contains("longer than")

# The error's JSON names the type (spec/rules.md §9.5), and no rule name: a rule has none.
expect
	match Decode.one("Pos(0)", Ruled.decode_pos) {
		Err(Decode(e)) => Decode.error_json(e) |> Str.contains("\"path\":\"$\",\"type\":\"./ruled#Pos\",\"hint\"")
		_ => Bool.False
	}

# The rules a module carries are the program haus-gen compiled; anything else is no program.
expect Rules.load_hex("02") == Err(BadProgram)
expect Rules.load_hex("030000000000") == Ok(Rules.empty)
expect Rules.load_hex("0300000000") == Err(BadProgram)

# The rule of a `< >` is checked wherever its type stands: a field, an alias, an array, a generic type and a map.
code_row : Str, Str, Str, Str, Str -> Str
code_row = |code, same, all, held, by| "{ code: ${code}, same: ${same}, all: [${all}], held: { item: ${held} }, by: { a: ${by} }, any: Eur }"

code_row_json : Str, Str, Str, Str, Str -> Str
code_row_json = |code, same, all, held, by| {
	tag = |t| "{\"_tag\": \"${t}\"}"
	"{\"code\": ${tag(code)}, \"same\": ${tag(same)}, \"all\": [${tag(all)}], \"held\": {\"item\": ${tag(held)}}, \"by\": {\"a\": ${tag(by)}}, \"any\": ${tag("Eur")}}"
}

rejected_code : Str -> Str
rejected_code = |place| "rule-rejected at ${place}: not three capital letters (./ruled#Code)"

expect decoded(code_row("EUR", "EUR", "EUR", "EUR", "EUR"), Ruled.decode_code_row) == "ok"
expect decoded(code_row("Eur", "EUR", "EUR", "EUR", "EUR"), Ruled.decode_code_row) == rejected_code("$.code")
expect decoded(code_row("EUR", "Eur", "EUR", "EUR", "EUR"), Ruled.decode_code_row) == rejected_code("$.same")
expect decoded(code_row("EUR", "EUR", "Eur", "EUR", "EUR"), Ruled.decode_code_row) == rejected_code("$.all[0]")
expect decoded(code_row("EUR", "EUR", "EUR", "Eur", "EUR"), Ruled.decode_code_row) == rejected_code("$.held.item")
expect decoded(code_row("EUR", "EUR", "EUR", "EUR", "Eur"), Ruled.decode_code_row) == rejected_code("$.by.a")
expect from_json(code_row_json("EUR", "EUR", "EUR", "EUR", "EUR"), Ruled.from_json_code_row) == "ok"
expect from_json(code_row_json("Eur", "EUR", "EUR", "EUR", "EUR"), Ruled.from_json_code_row) == rejected_code("$.code")
expect from_json(code_row_json("EUR", "Eur", "EUR", "EUR", "EUR"), Ruled.from_json_code_row) == rejected_code("$.same")
expect from_json(code_row_json("EUR", "EUR", "Eur", "EUR", "EUR"), Ruled.from_json_code_row) == rejected_code("$.all[0]")
expect from_json(code_row_json("EUR", "EUR", "EUR", "Eur", "EUR"), Ruled.from_json_code_row) == rejected_code("$.held.item")
expect from_json(code_row_json("EUR", "EUR", "EUR", "EUR", "Eur"), Ruled.from_json_code_row) == rejected_code("$.by.a")
expect decoded("Eur", Ruled.decode_same_code) == rejected_code("$")
expect decoded("[EUR, Eur]", Ruled.decode_codes) == rejected_code("$[1]")
expect decoded("{ item: Eur }", Ruled.decode_held_code) == rejected_code("$.item")
expect decoded("{ a: Eur }", Ruled.decode_code_by_name) == rejected_code("$.a")

# A rule reads as deep as its binders go, and the lengths of arrays and maps.
expect decoded("Crate([Gift, Gift], { a: Pos(1), b: Pos(1) }, Part(\"AB-1\", Pos(2)))", Ruled.decode_crate) == "ok"
expect decoded("Crate([Gift], {}, Part(\"AB-3\", Pos(1)))", Ruled.decode_crate) == "rule-rejected at $: an item without a name (./ruled#Crate)"
expect decoded("Crate([], {}, Part(\"AB-1\", Pos(1)))", Ruled.decode_crate) == "rule-rejected at $: too few (./ruled#Crate)"
expect from_json("{\"_tag\": \"Crate\", \"values\": [[], {}, {\"_tag\": \"Part\", \"values\": [\"AB-1\", {\"_tag\": \"Pos\", \"value\": 1}]}]}", Ruled.from_json_crate) == "rule-rejected at $: too few (./ruled#Crate)"

# A type with a rule inside itself, as deep as the depth limit: each rule reads
# its own value only, so a value takes the same steps at every depth.
expect {
	deep = "${"Tree(1, [".repeat(126)}Tree(0, [Tree(0, [])])${"])".repeat(126)}"
	json = |text| match Decode.one(text, Ruled.decode_tree) {
		Ok(tree) => ToJson.to_str(tree, Ruled.to_json_tree) ?? ""
		Err(_) => ""
	}
	decoded(deep, Ruled.decode_tree) == "rule-rejected at $${"[1][0]".repeat(126)}: too many (./ruled#Tree)"
		and from_json(json(deep.replace_first("Tree(0, [T", "Tree(1, [T")), Ruled.from_json_tree) == "ok"
}

# ── names and texts that mean something in Roc ───────────────

# hostile.schema.haus: every key and text is itself, in the data and in messages.
expect {
	words = ["targets", "with", "in", "hosted", "provides", "exposes", "generates", "imports", "implements", "interface", "packages", "requires", "if", "match", "expect", "crash", "dbg", "return", "var", "as"]
	keys = ["\"\\\"quoted\\\"\"", "\"\${crash \\\"no\\\"}\"", "\"back\\\\slash\\\\\"", "\"line\\nbreak\\r\\t\"", "\"\\u{0}\\u{1B}\\u{202E}\"", "\"naïve café 😀\"", "\"1st\""].concat(words)
	record = |n| "{${Str.join_with(keys.map(|k| "${k}:${n}"), ",")}}"
	written = Decode.one(record("7"), Hostile.decode_names).map_ok(|x| Encode.value(x, Hostile.encode_names).map_ok(|v| Encode.minimised(v)))
	written == Ok(Ok(record("7"))) and decoded(record("7").replace_first("7", "\"\""), Hostile.decode_names).starts_with("type-mismatch at $[\"\\\"quoted\\\"\"]: ")
}
expect {
	text = "Pick{\"a(fs, b\":1,\"{x}\":{\"{x}{e}\":2}}"
	json = "{\"_tag\":\"Pick\",\"a(fs, b\":1,\"{x}\":{\"{x}{e}\":2}}"
	picked = Decode.one(text, Hostile.decode_templates)
	written = picked.map_ok(|x| Encode.value(x, Encode.reveal_secrets(Hostile.encode_templates)).map_ok(|v| Encode.minimised(v)))
	in_json = picked.map_ok(|x| ToJson.to_str(x, Encode.reveal_secrets(Hostile.to_json_templates)))
	read = FromJson.one(json, Hostile.from_json_templates).map_ok(|x| Encode.value(x, Encode.reveal_secrets(Hostile.encode_templates)).map_ok(|v| Encode.minimised(v)))
	written == Ok(Ok(text)) and in_json == Ok(Ok(json)) and read == Ok(Ok(text))
}
expect decoded("Pick { \"a(fs, b\": 1, \"{x}\": {} }", Hostile.decode_templates) == "invalid-secret at $[\"{x}\"]: not a valid Secret { … } (the value is hidden)"
expect decoded("{ value: Ok(\"a\"), encode: None }", Hostile.decode_decode) == "ok"
expect decoded("Quoted(\"\${s}\\\"\\\\\")", Hostile.decode_quoted) == "rule-rejected at $: not \${s}, \"quoted\"\\ (./hostile#Quoted)"
# A tag or a payload found around a secret isn't said.
expect match Decode.one("{ value: Hunter2(1), encode: Tag }", Hostile.decode_decode) {
	Err(Decode(e)) => Decode.message(e) == ".value: expected a variant (Str), found a variant with another tag (hidden, as it may be a secret)"
	_ => Bool.False
}
