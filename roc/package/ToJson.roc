## Writing your own Roc types as schema-based JSON (spec §16.3): the building
## blocks that generated modules (`haus-gen roc --json`) use, like `Encode` for haus.
##
## A writer is a function `a, Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)`:
## like a haus encoder it knows where it is, and it checks the haus value
## that the JSON stands for as the haus encoder does, on the way: its depth,
## its numbers and its length (spec §7.2). The JSON itself, which can be much
## longer, has no limit (§16).
##
##     ToJson.to_str({ id: 1 }, |u, e| ToJson.object(e, [("id", ToJson.required(u.id, ToJson.i32))]))
##     # Ok("{\"id\":1}")
##
## Its errors have the codes of spec §17 (`ErrorCode`), like `Encode`'s, and
## `no-json-form` for a record payload with a field named `_tag` or `_args`.
## Their places are those of the haus value, as when encoding haus (spec
## §15): `(Some)[0]`, not `.value`. A `Secret` is refused, `cannot-encode`,
## unless `Encode.reveal_secrets` wraps the writer.
import Decimal
import ErrorCode
import Int
import JsonValue
import Rules
import Secret
import StdTime
import Value
import Encode

ToJson := [].{
	# ── documents ───────────────────────────────────────────

	## A value as schema-based JSON text, on one line.
	to_str : a, (a, Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)) -> Try(Str, Encode.Error)
	to_str = |x, writer| to_str_with(x, writer, Value.default_limits)

	## `to_str` with your own limits for the haus value. To write secrets,
	## wrap the writer: `Encode.reveal_secrets(Order.to_json_order)`.
	##
	##     ToJson.to_str_with(order, Order.to_json_order, limits)
	to_str_with : a, (a, Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)), Value.Limits -> Try(Str, Encode.Error)
	to_str_with = |x, writer, limits| JsonValue.to_str_with(value_with(x, writer, limits)?, limits)

	## The JSON `writer` (a generated `to_json_<name>`) gives for `x`, within
	## the default limits.
	value : a, (a, Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)) -> Try(JsonValue, Encode.Error)
	value = |x, writer| value_with(x, writer, Value.default_limits)

	## `value` with your own limits.
	value_with : a, (a, Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)), Value.Limits -> Try(JsonValue, Encode.Error)
	value_with = |x, writer, limits| {
		Value.check_limits(limits).map_err(|reason| { code: ErrorCode.unsupported_depth, reason, path: "" })?
		writer(x, Encode.top_with(limits)).map_ok(|o| o.value)
	}

	## Values as JSON Lines: each on its own line, followed by a line feed.
	## Errors say which value: `[3].total`.
	lines : List(a), (a, Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)) -> Try(Str, Encode.Error)
	lines = |values, writer| lines_with(values, writer, Value.default_limits)

	## `lines` with your own limits for each haus value.
	lines_with : List(a), (a, Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)), Value.Limits -> Try(Str, Encode.Error)
	lines_with = |values, writer, limits| {
		Value.check_limits(limits).map_err(|reason| { code: ErrorCode.unsupported_depth, reason, path: "" })?
		var $out = []
		for v in values {
			line = to_str_with(v, writer, limits).map_err(|e| { ..e, path: "[${$out.len().to_str()}]${e.path}" })?
			$out = $out.append("${line}\n")
		}
		Ok(Str.join_with($out, ""))
	}

	# ── scalars ─────────────────────────────────────────────
	#
	# Each is encoded as haus first, which checks it and counts its length.

	str : Str, Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)
	str = |s, e| instead(Encode.str(s, e), |_| String(s))

	## `Bytes`: base64 with padding (RFC 4648 §4).
	bytes : List(U8), Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)
	bytes = |b, e| instead(Encode.bytes(b, e), |_| String(JsonValue.base64(b)))

	## The prelude's `Bool`: `true` or `false`.
	bool : Bool, Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)
	bool = |b, e| instead(Encode.bool(b, e), |_| Boolean(b))

	i8 : I8, Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)
	i8 = |n, e| number(n.to_str(), e)

	i16 : I16, Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)
	i16 = |n, e| number(n.to_str(), e)

	i32 : I32, Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)
	i32 = |n, e| number(n.to_str(), e)

	u8 : U8, Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)
	u8 = |n, e| number(n.to_str(), e)

	u16 : U16, Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)
	u16 = |n, e| number(n.to_str(), e)

	u32 : U32, Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)
	u32 = |n, e| number(n.to_str(), e)

	## `Int64`: a string, since many JSON parsers round integers beyond 2⁵³.
	i64 : I64, Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)
	i64 = |n, e| quoted_number(Encode.number(n.to_str(), e))

	## `UInt64`: a string.
	u64 : U64, Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)
	u64 = |n, e| quoted_number(Encode.number(n.to_str(), e))

	## `Int`: a string, the decimal integer.
	int : Int, Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)
	int = |n, e| quoted_number(Encode.int(n, e))

	## `Float64`: a number in the spelling of spec §15, or `"NaN"`,
	## `"Infinity"`, `"-Infinity"`.
	f64 : F64, Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)
	f64 = |x, e| instead(Encode.f64(x, e), float)

	## `Float32`: as `f64`, in the spelling of a binary32.
	f32 : F32, Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)
	f32 = |x, e| instead(Encode.f32(x, e), float)

	## `Decimal`: a string, the normalized literal (`"19.90"`).
	decimal : Decimal, Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)
	decimal = |d, e| quoted_number(Encode.decimal(d, e))

	date : StdTime.Date, Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)
	date = |v, e| instead(Encode.date(v, e), |_| String(v.to_str()))

	time : StdTime.Time, Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)
	time = |v, e| instead(Encode.time(v, e), |_| String(v.to_str()))

	date_time : StdTime.DateTime, Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)
	date_time = |v, e| instead(Encode.date_time(v, e), |_| String(v.to_str()))

	instant : StdTime.Instant, Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)
	instant = |v, e| instead(Encode.instant(v, e), |_| String(v.to_str()))

	zoned_date_time : StdTime.ZonedDateTime, Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)
	zoned_date_time = |v, e| instead(Encode.zoned_date_time(v, e), |_| String(v.to_str()))

	duration : StdTime.Duration, Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)
	duration = |v, e| instead(Encode.duration(v, e), |_| String(v.to_str()))

	year_month : StdTime.YearMonth, Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)
	year_month = |v, e| instead(Encode.year_month(v, e), |_| String(v.to_str()))

	time_zone : StdTime.TimeZone, Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)
	time_zone = |v, e| instead(Encode.time_zone(v, e), |_| String(v.to_str()))

	## `Any`: its self-describing value (spec §16.2), without the envelope.
	any : Value, Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)
	any = |v, e| instead(Encode.any(v, e), JsonValue.haus_json_value)

	## `< >`: any tag, as an unknown value.
	any_tag : [Bare(Str), Other(Str, List(Value))], Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)
	any_tag = |t, e| match t {
		Bare(name) => unknown(name, [], e)
		Other(name, args) => unknown(name, args, e)
	}

	## `Secret a`: refused, unless the writer reveals secrets
	## (`Encode.reveal_secrets`); then the value in full, and an error says
	## only that it isn't a valid `what`, never where in it.
	secret : Secret(a), Str, Encode.Encoder, (a, Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)) -> Try(Encode.Encoded(JsonValue), Encode.Error)
	secret = |s, what, e, writer| Encode.secret(s, what, e, writer)

	## A value `x` of a type with a rule (spec/rules.md): `written` by the
	## type's writer without the rule, then checked by the rule on the haus
	## value of `x`, so many `levels` of it as the rule reads (see
	## `Encode.read_by_rule`). A value it rejects is `cannot-encode`, as when
	## encoding haus (`Encode.ruled`).
	ruled : Try(Encode.Encoded(JsonValue), Encode.Error), a, Str, (Value -> Try({}, Rules.Failure)), U64, (a, Encode.Encoder -> Try(Encode.Encoded(Value), Encode.Error)) -> Try(Encode.Encoded(JsonValue), Encode.Error)
	ruled = |written, x, type, check, levels, encode_shape| {
		out = written?
		Encode.rule_holds(check(Encode.read_by_rule(x, levels, encode_shape)?), type)?
		Ok(out)
	}

	# ── containers ──────────────────────────────────────────

	list : List(a), Encode.Encoder, (a, Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)) -> Try(Encode.Encoded(JsonValue), Encode.Error)
	list = |items, e, writer| {
		var $e = Encode.array_level(e, items.len())?
		var $out = List.with_capacity(items.len())
		for x in items {
			item = Encode.within(writer(x, $e), "[${$out.len().to_str()}]")?
			$out = $out.append(item.value)
			$e = { ..$e, length: item.length }
		}
		Ok({ value: Array($out), length: $e.length })
	}

	## `Map v`: an object. A key used twice is `duplicate-key`, at the key.
	map : List((Str, a)), Encode.Encoder, (a, Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)) -> Try(Encode.Encoded(JsonValue), Encode.Error)
	map = |entries, e, writer| {
		inner = Encode.record_level(e, entries.len())?
		Encode.unique_keys(entries.map(|(k, _)| k))?
		written = Encode.members(entries.map(|(k, x)| (k, Present(|e1| writer(x, e1)))), inner)?
		Ok({ value: Object(written.value), length: written.length })
	}

	## `Maybe a`: `null` or `a`, when `a`'s JSON can't be `null` (`nullable`
	## is False); otherwise `{"_tag": "None"}` or `{"_tag": "Some", "value": …}`.
	maybe : [None, Some(a)], Encode.Encoder, Bool, (a, Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)) -> Try(Encode.Encoded(JsonValue), Encode.Error)
	maybe = |m, e, nullable, writer| match m {
		None => if (nullable) tag("None", e) else instead(Encode.tag("None", e), |_| Null)
		Some(x) => if (nullable) tagged("Some", e, |inner| writer(x, inner)) else untagged("Some", e, |inner| writer(x, inner))
	}

	## `Result e a`: `{"_tag": "Ok", "value": …}` or `{"_tag": "Err", "value": …}`.
	result : Try(a, x), Encode.Encoder, (a, Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)), (x, Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)) -> Try(Encode.Encoded(JsonValue), Encode.Error)
	result = |r, e, ok, err| match r {
		Ok(x) => tagged("Ok", e, |inner| ok(x, inner))
		Err(x) => tagged("Err", e, |inner| err(x, inner))
	}

	# ── records and variants ────────────────────────────────

	## A required field: `x`, written with `writer` inside the record, after
	## the fields before it.
	required : a, (a, Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)) -> [Missing, Present(Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error))]
	required = |x, writer| Present(|inner| writer(x, inner))

	## An optional field (`key?: T`): left out when `Missing`.
	optional : [Missing, Present(a)], (a, Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)) -> [Missing, Present(Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error))]
	optional = |o, writer| match o {
		Missing => Missing
		Present(x) => Present(|inner| writer(x, inner))
	}

	## An object from fields in order, leaving out missing optional ones;
	## each is written inside the record, after the one before it.
	object : Encode.Encoder, List((Str, [Missing, Present(Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error))])) -> Try(Encode.Encoded(JsonValue), Encode.Error)
	object = |e, fields| {
		written = Encode.members(fields, Encode.record_level(e, Encode.present(fields))?)?
		Ok({ value: Object(written.value), length: written.length })
	}

	## A case with a record payload: `{"_tag": "Circle", "r": 1.5}`.
	tagged_object : Str, Encode.Encoder, List((Str, [Missing, Present(Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error))])) -> Try(Encode.Encoded(JsonValue), Encode.Error)
	tagged_object = |name, e, fields| record_case(name, e, |inner| object(inner, fields))

	## A record case whose record is a named type (`Box BoxRec` with `type
	## BoxRec = { w: Int32 }`, spec §15): the record's members beside
	## `"_tag"`, `{"_tag": "Box", "w": 1}`, as for `Box { w: Int32 }`.
	## `record` writes the record, inside the tag.
	record_case : Str, Encode.Encoder, (Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)) -> Try(Encode.Encoded(JsonValue), Encode.Error)
	record_case = |name, e, record| {
		written = Encode.within(record(Encode.payload(name, e)?), "(${name})")?
		match written.value {
			Object(ms) => Ok({ value: Object([("_tag", String(name))].concat(ms)), length: written.length })
			other => Err({ code: ErrorCode.cannot_encode, reason: "${name} takes a record, whose JSON is an object; found ${JsonValue.describe(other)}", path: "" })
		}
	}

	## A case without payload in a variant written as objects: `{"_tag": "Empty"}`.
	tag : Str, Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)
	tag = |name, e| instead(Encode.tag(name, e), |_| Object([("_tag", String(name))]))

	## A case with one positional value: `{"_tag": "Wrap", "value": 3}`.
	tagged : Str, Encode.Encoder, (Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)) -> Try(Encode.Encoded(JsonValue), Encode.Error)
	tagged = |name, e, writer| {
		written = untagged(name, e, writer)?
		Ok({ value: Object([("_tag", String(name)), ("value", written.value)]), length: written.length })
	}

	## The one value of a tag that the JSON leaves out (`Some`, `Uuid`).
	untagged : Str, Encode.Encoder, (Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)) -> Try(Encode.Encoded(JsonValue), Encode.Error)
	untagged = |name, e, writer| Encode.within(writer(Encode.payload(name, e)?), "(${name})[0]")

	## A case with two or more positional values, each written after the one
	## before: `{"_tag": "Point", "values": [1, 2]}`.
	tagged_args : Str, Encode.Encoder, List(Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)) -> Try(Encode.Encoded(JsonValue), Encode.Error)
	tagged_args = |name, e, writers| {
		written = Encode.arguments(name, e, writers)?
		Ok({ value: Object([("_tag", String(name)), ("values", Array(written.value))]), length: written.length })
	}

	## A closed variant whose tags have no payload: the tag as a string.
	tag_name : Str, Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)
	tag_name = |name, e| instead(Encode.tag(name, e), |_| String(name))

	## An unknown value: `{"_tag": "Hexagon"}`, with `"_args"`, the arguments'
	## self-describing values (without the envelope), if it has any (spec §16.3).
	unknown : Str, List(Value), Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)
	unknown = |name, args, e| instead(
		Encode.unknown(name, args, e),
		|_| Object(
			[("_tag", String(name))].concat(if (args.is_empty()) [] else [("_args", Array(args.map(JsonValue.haus_json_value)))]),
		),
	)

	## A case whose record payload has a field named `_tag` or `_args`
	## (`name`): it has no schema-based form (spec §16.3).
	no_json_form : Str, Str -> Try(Encode.Encoded(JsonValue), Encode.Error)
	no_json_form = |name, field| Err({ code: ErrorCode.no_json_form, reason: "${name} has a field named ${ErrorCode.shown(field)}, so it has no schema-based JSON form", path: "" })
}

## The JSON that `json` gives for what the haus encoder encoded.
instead : Try(Encode.Encoded(Value), Encode.Error), (Value -> JsonValue) -> Try(Encode.Encoded(JsonValue), Encode.Error)
instead = |encoded, json| encoded.map_ok(|o| { value: json(o.value), length: o.length })

number : Str, Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)
number = |text, e| instead(Encode.number(text, e), |_| Number(text))

## A number as a string with its literal.
quoted_number : Try(Encode.Encoded(Value), Encode.Error) -> Try(Encode.Encoded(JsonValue), Encode.Error)
quoted_number = |encoded| instead(
	encoded,
	|v| match v.view() {
		Num(literal) => String(literal)
		_ => Null
	},
)

## A float as the haus encoder writes it.
float : Value -> JsonValue
float = |v| match v.view() {
	Num(text) => Number(text)
	Tag("NaN", []) => String("NaN")
	Tag("Infinity", []) => String("Infinity")
	_ => String("-Infinity")
}

# ── tests ────────────────────────────────────────────────────

expect ToJson.to_str([1, 2], |xs, e| ToJson.list(xs, e, ToJson.i32)) == Ok("[1,2]")
expect ToJson.to_str(-12, ToJson.i64) == Ok("\"-12\"")
expect ToJson.to_str(0.1, ToJson.f64) == Ok("0.1")
expect ToJson.to_str(-0.0, ToJson.f64) == Ok("-0")
expect ToJson.to_str(0.0 / 0.0, ToJson.f64) == Ok("\"NaN\"")
expect Decimal.from_str("1e5").map_ok(|d| ToJson.to_str(d, ToJson.decimal)) == Ok(Ok("\"1e5\""))
expect ToJson.to_str([0x0B, 0x34], ToJson.bytes) == Ok("\"CzQ=\"")
expect ToJson.to_str(Some(None), |m, e| ToJson.maybe(m, e, True, |x, e1| ToJson.maybe(x, e1, False, ToJson.i32))) == Ok("{\"_tag\":\"Some\",\"value\":null}")
expect ToJson.to_str(Some(5), |m, e| ToJson.maybe(m, e, False, ToJson.i32)) == Ok("5")
expect ToJson.to_str(Ok(1), |r, e| ToJson.result(r, e, ToJson.i32, ToJson.str)) == Ok("{\"_tag\":\"Ok\",\"value\":1}")
expect ToJson.to_str({ id: 1, nick: Missing }, |u, e| ToJson.object(e, [("id", ToJson.required(u.id, ToJson.i32)), ("nick", ToJson.optional(u.nick, ToJson.str))])) == Ok("{\"id\":1}")
expect ToJson.to_str((1, 2), |(a, b), e| ToJson.tagged_args("Point", e, [|inner| ToJson.i32(a, inner), |inner| ToJson.i32(b, inner)])) == Ok("{\"_tag\":\"Point\",\"values\":[1,2]}")
expect ToJson.to_str({}, |_, e| ToJson.tag("Empty", e)) == Ok("{\"_tag\":\"Empty\"}")
expect Value.num("1").map_ok(|n| ToJson.to_str([n], |args, e| ToJson.unknown("Hexagon", args, e))) == Ok(Ok("{\"_tag\":\"Hexagon\",\"_args\":[{\"_num\":\"1\"}]}"))
expect ToJson.unknown("hexagon", [], Encode.top).map_ok(|_| {}) == Err({ code: "invalid-tag", reason: "invalid tag 'hexagon': a tag is A to Z, then letters, digits and _", path: "" })
expect Value.tag("A", []).map_ok(|v| ToJson.to_str(v, ToJson.any)) == Ok(Ok("{\"_tag\":\"A\"}"))
# DEL, C1 and bidi controls are escaped.
expect ToJson.to_str("a\u(7F)\u(85)\u(202E)", ToJson.str) == Ok("\"a\\u007f\\u0085\\u202e\"")
expect ToJson.lines([1, 2], ToJson.u8) == Ok("1\n2\n")
expect ToJson.lines_with([], ToJson.u8, { ..Value.default_limits, max_depth: 1025 }).map_err(|e| e.code) == Err("unsupported-depth")
expect ToJson.to_str([("a", 1), ("a", 2)], |m, e| ToJson.map(m, e, ToJson.i32)).map_err(|e| (e.code, e.path)) == Err(("duplicate-key", ".a"))

at_most : U64 -> Value.Limits
at_most = |n| { ..Value.default_limits, max_text_length: n }

# The text limit counts the haus value (spec §7.2, §16), exactly as the haus
# encoder counts it, however long its JSON is.
expect ToJson.to_str_with("\n", ToJson.str, at_most(6)) == Ok("\"\\n\"") and ToJson.lines_with(["a", "\nb"], ToJson.str, at_most(6)) == Err({ code: "text-too-long", reason: "a value written with more than 6 characters", path: "[1]" })
expect {
	same = |json, haus| json.map_ok(|o| o.length) == haus.map_ok(|o| o.length) and json.is_ok()
	e = Encode.top
	i32 = |n, e1| Encode.number(I32.to_str(n), e1)
	same(ToJson.bytes([1, 2], e), Encode.bytes([1, 2], e))
		and same(ToJson.f64(1.0 / 0.0, e), Encode.f64(1.0 / 0.0, e))
		and same(ToJson.i64(-12, e), Encode.number("-12", e))
		and same(ToJson.map([("k", 1), ("K", 2)], e, ToJson.i32), Encode.map([("k", 1), ("K", 2)], e, i32))
		and same(ToJson.maybe(Some([1, 2]), e, False, |l, e1| ToJson.list(l, e1, ToJson.i32)), Encode.maybe(Some([1, 2]), e, |l, e1| Encode.list(l, e1, i32)))
		and same(ToJson.tagged_object("Box", e, [("w", ToJson.required(1, ToJson.i32)), ("h", Missing)]), Encode.tagged_record("Box", e, [("w", Encode.required(1, i32)), ("h", Missing)]))
		and same(ToJson.tagged("Ok", e, |e1| ToJson.object(e1, [])), Encode.tagged("Ok", e, |e1| Encode.record(e1, [])))
		and same(ToJson.tagged_args("P", e, [|e1| ToJson.i32(1, e1), |e1| ToJson.bool(True, e1)]), Encode.tagged_args("P", e, [|e1| i32(1, e1), |e1| Encode.bool(True, e1)]))
}

at_depth : U64 -> Value.Limits
at_depth = |d| { ..Value.default_limits, max_depth: d }

# An empty array is a level, as when it is parsed (spec §7): `[[]]` needs depth 2.
expect {
	inner = |l, e| ToJson.list(l, e, ToJson.u8)
	outer = |l, e| ToJson.list(l, e, inner)
	ToJson.to_str_with([[]], outer, at_depth(2)) == Ok("[[]]") and ToJson.to_str_with([[]], outer, at_depth(1)).map_err(|e| (e.code, e.path)) == Err(("nesting-too-deep", "[0]"))
}
expect ToJson.to_str_with("a", ToJson.str, at_depth(1025)) == Err({ code: "unsupported-depth", reason: "max_depth 1025 is more than the supported maximum, 1024", path: "" })
expect ToJson.record_case("Box", Encode.top, |e| ToJson.object(e, [("w", ToJson.required(1, ToJson.i32))])).map_ok(|o| o.value) == Ok(Object([("_tag", String("Box")), ("w", Number("1"))]))
expect ToJson.record_case("Box", Encode.top, |e| ToJson.i32(1, e)).map_err(|e| e.code) == Err("cannot-encode")
expect ToJson.no_json_form("Odd", "_tag").map_err(|e| e.code) == Err("no-json-form")
expect Decimal.from_str("1e7000").map_ok(|d| ToJson.to_str(Secret.new(d), Encode.reveal_secrets(|s, e| ToJson.secret(s, "Secret Decimal", e, ToJson.decimal))).map_err(|e| (e.code, e.reason))) == Ok(Err(("invalid-secret", "not a valid Secret Decimal (the value is hidden)")))
expect Decimal.from_str("1e7000").map_ok(|d| ToJson.to_str([("pt-BR", d)], |m, e| ToJson.map(m, e, ToJson.decimal)).map_err(|e| (e.code, ErrorCode.place(e.path)))) == Ok(Err(("exponent-too-large", "$[\"pt-BR\"]")))

# Without `Encode.reveal_secrets` a secret is refused, at its place in the haus value
# (spec §15), by every function that writes; with it, written as `a` is.
Vault : { keys : List([None, Some(Secret(Str))]) }

to_json_vault : Vault, Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)
to_json_vault = |v, e| ToJson.object(e, [("keys", Present(|e1| ToJson.list(v.keys, e1, |k, e2| ToJson.maybe(k, e2, False, |s, e3| ToJson.secret(s, "Secret String", e3, ToJson.str)))))])

expect {
	vault = { keys: [None, Some(Secret.new("sk-1"))] }
	reveal = Encode.reveal_secrets(to_json_vault)
	refused = |path| Err({ code: "cannot-encode", reason: "a Secret String is written only by an encoder that reveals secrets (Encode.reveal_secrets)", path })
	json = "{\"keys\":[null,\"sk-1\"]}"
	ToJson.to_str(vault, to_json_vault) == refused(".keys[1](Some)[0]")
		and ToJson.lines([vault], to_json_vault) == refused("[0].keys[1](Some)[0]")
		and ToJson.to_str(vault, reveal) == Ok(json)
		and ToJson.lines([vault], reveal) == Ok("${json}\n")
}
# The places of a payload's values are those of the haus value, as when encoding haus.
expect {
	fails = |e| ToJson.secret(Secret.new(1.I32), "Secret Int32", e, ToJson.i32)
	place = |writer| ToJson.to_str({}, |_, e| writer(e)).map_ok(|_| "").map_err(|e| ErrorCode.place(e.path))
	place(|e| ToJson.tagged("Box", e, fails)) == Err("$[0]")
		and place(|e| ToJson.tagged_args("Pair", e, [|e1| ToJson.i32(1, e1), fails])) == Err("$[1]")
		and place(|e| ToJson.tagged_object("Box", e, [("w", Present(fails))])) == Err("$.w")
		and place(|e| ToJson.record_case("Box", e, |e1| ToJson.object(e1, [("w", Present(fails))]))) == Err("$.w")
}
# A rule is checked on the haus value of what is written.
expect {
	check = |outcome| |v| if (Encode.canonical(v) == "T(7)") outcome else Err(Rejected(Encode.canonical(v)))
	encode = |n, e| Encode.tagged("T", e, |e1| Encode.number(n.to_str(), e1))
	ruled = |outcome| ToJson.to_str(7.I32, |n, e| ToJson.ruled(ToJson.i32(n, e), n, "m#T", check(outcome), 1, encode))
	ruled(Ok({})) == Ok("7") and ruled(Err(Rejected("no"))) == Err({ code: "cannot-encode", reason: "no (the rule of m#T)", path: "" })
}

# A native value nested far deeper than the limit: the writer stops at the
# limit of the haus value's depth, without recursing on (see Encode's tests).
Chain := [End, Link(Chain)]

to_json_chain : Chain, Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)
to_json_chain = |c, e| match c {
	End => ToJson.tag("End", e)
	Link(next) => ToJson.tagged("Link", e, |inner| to_json_chain(next, inner))
}

chain : U64 -> Chain
chain = |n| {
	var $c = End
	var $i = 0
	while $i < n {
		$c = Link($c)
		$i = $i + 1
	}
	$c
}

expect ToJson.to_str(chain(200_000), to_json_chain).map_err(|e| (e.code, e.reason)) == Err(("nesting-too-deep", "nesting deeper than 256 levels"))
# At the limit, and one past it: as the haus value's depth counts.
expect [0, 3, 256].all(|d| ToJson.to_str_with(chain(d), to_json_chain, at_depth(d)).is_ok() and ToJson.to_str_with(chain(d + 1), to_json_chain, at_depth(d)).is_err())

# A native value whose parts are shared (a DAG) stops when as much is written as the text limit allows.
Dag := [Leaf, Two(Dag, Dag)]

to_json_dag : Dag, Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)
to_json_dag = |d, e| match d {
	Leaf => ToJson.list([], e, to_json_dag)
	Two(a, b) => ToJson.list([a, b], e, to_json_dag)
}

dag : U64 -> Dag
dag = |levels| {
	var $d = Leaf
	var $i = 0
	while $i < levels {
		$d = Two($d, $d)
		$i = $i + 1
	}
	$d
}

expect ToJson.to_str_with(dag(40), to_json_dag, at_most(10_000)).map_err(|e| (e.code, e.path)) == Err(("text-too-long", ""))
