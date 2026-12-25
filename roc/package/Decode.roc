## Building blocks for decoding a haus `Value` into your own Roc types.
##
## A decoder is a function `Value -> Try(a, Decode.Error)`. Errors carry a
## path that is built on the way out (`[1].amount.currency`), so decoders
## don't need to know where they are.
##
## Decoders are plain functions, so recursion (a tree decoder calling itself
## for the children) is just a recursive function, bounded by the parser's
## depth limit. Keep each decoder to one pass: pick the case by the tag and
## never try one decoder after another on the same value, which would grow
## exponentially with the nesting depth (spec §9.8).
##
##     user_created : Value -> Try({ id : U64, email : Str }, Decode.Error)
##     user_created = |v| {
##         fields = Decode.record(v)?
##         Ok({ id: Decode.field(fields, "id", Decode.u64)?, email: Decode.field(fields, "email", Decode.str)? })
##     }
##
## Each error has a code (spec §17, `ErrorCode`): `type-mismatch` for a value
## of another kind, `missing-field`, `out-of-range` and so on.
import Decimal
import Encode
import ErrorCode
import Int
import Secret
import Streaming
import Value
import StdTime

Decode := [].{
	# ── documents ───────────────────────────────────────────

	## Decode every top-level value of a file (a stream), one at a time as a
	## stream reader reads them (spec §15, "Streams"): each value is parsed,
	## then decoded, before the next is read, so an item's error comes before
	## a syntax error in a later item.
	all : Str, (Value -> Try(a, Error)) -> Try(List(a), [Syntax(Value.ParseError), Decode(Error)])
	all = |text, decoder| all_with(text, Value.default_limits, decoder)

	## `all` with your own parser limits (see `Value.Limits`).
	all_with : Str, Value.Limits, (Value -> Try(a, Error)) -> Try(List(a), [Syntax(Value.ParseError), Decode(Error)])
	all_with = |text, limits, decoder| {
		var $reader = Streaming.reader({ ..Streaming.defaults, limits })
		var $out = []
		# A value ends only at a comma, and a comma never waits for more input:
		# each part that ends at one completes at most one value.
		for part in after_commas(text.to_utf8()) {
			(next, values) = Streaming.push($reader, part).map_err(|e| Syntax(e))?
			$reader = next
			for v in values {
				$out = $out.append(at(decoder(v), "[${$out.len().to_str()}]").map_err(|e| Decode(e))?)
			}
		}
		for v in Streaming.finish($reader).map_err(|e| Syntax(e))? {
			$out = $out.append(at(decoder(v), "[${$out.len().to_str()}]").map_err(|e| Decode(e))?)
		}
		Ok($out)
	}

	## Parse a text holding exactly one value and decode it. A text with none
	## or several is `not-one-value`, a decoding error at the root (`$`).
	one : Str, (Value -> Try(a, Error)) -> Try(a, [Syntax(Value.ParseError), Decode(Error)])
	one = |text, decoder| one_with(text, Value.default_limits, decoder)

	## `one` with your own parser limits (see `Value.Limits`). A generated
	## `decode_<name>` checks the value's depth against the default limits;
	## for a deeper limit, decode with `read_value_<name>`: the parser has
	## checked the depth already.
	one_with : Str, Value.Limits, (Value -> Try(a, Error)) -> Try(a, [Syntax(Value.ParseError), Decode(Error)])
	one_with = |text, limits, decoder| {
		values = Value.parse_all_with(text, limits).map_err(|e| Syntax(e))?
		match values {
			[v] => decoder(v).map_err(|e| Decode(e))
			_ => Err(Decode({ code: ErrorCode.not_one_value, reason: "expected exactly one value, found ${values.len().to_str()}", path: "", detail: None }))
		}
	}

	## Item `i` of a stream, already parsed: errors say which (`[3].total`).
	item : Value, U64, (Value -> Try(a, Error)) -> Try(a, Error)
	item = |v, i, decoder| at(decoder(v), "[${i.to_str()}]")

	## What `decoder` (a generated `read_value_<name>`) gives for `v`, if `v`
	## nests at most 256 levels (spec §7, §9.8), counted as the parser counts
	## them, and has at most `max_nodes` values (64 Mi by default, spec §7),
	## a shared part counted each time it is reached: else `nesting-too-deep`,
	## at the first container too deep, or `too-many-nodes`. A parsed value is
	## within the parser's limits, but a `Value` built in code may nest
	## arbitrarily deep, and decoders recurse once per level, so the depth is
	## checked first, without recursion. It may also share its parts (a DAG),
	## which decoding visits each time they are reached: 40 levels that each
	## hold the one below twice are 2^41 − 1 values to decode, so the values
	## are counted first, and stop at the limit. A generated `decode_<name>`
	## decodes so; the decoders it is built from don't check.
	within_depth : Value, (Value -> Try(a, Error)) -> Try(a, Error)
	within_depth = |v, decoder| within_limits(v, decoder, Value.default_limits)

	## `within_depth` for the depth limit of `limits`, which must be at most
	## `Value.max_supported_depth`, and its node limit, `limits.max_nodes`:
	##
	##     Decode.within_limits(value, Order.read_value_order, limits)
	within_limits : Value, (Value -> Try(a, Error)), Value.Limits -> Try(a, Error)
	within_limits = |v, decoder, limits| decode_within(v, decoder, limits, limits.max_nodes)

	# ── scalars ─────────────────────────────────────────────

	str : Value -> Try(Str, Error)
	str = |v| match v.view() {
		Text(s) => Ok(s)
		_ => mismatch("String", v)
	}

	## A byte string: `x"9f86d081"`.
	bytes : Value -> Try(List(U8), Error)
	bytes = |v| match v.view() {
		Bytes(b) => Ok(b)
		_ => mismatch("Bytes", v)
	}

	## `Int`: an integer of any size, kept as its digits (see `Int`).
	int : Value -> Try(Int, Error)
	int = |v| match v.view() {
		Num(text) => Int.from_str(text).map_err(|_| { code: ErrorCode.not_an_integer, reason: "expected a whole number (Int), found ${ErrorCode.shown(text)}", path: "", detail: None })
		_ => mismatch("a number (Int)", v)
	}

	i8 : Value -> Try(I8, Error)
	i8 = |v| whole(v, "Int8", "-128", "127", I8.from_str)

	i16 : Value -> Try(I16, Error)
	i16 = |v| whole(v, "Int16", "-32768", "32767", I16.from_str)

	i32 : Value -> Try(I32, Error)
	i32 = |v| whole(v, "Int32", "-2147483648", "2147483647", I32.from_str)

	i64 : Value -> Try(I64, Error)
	i64 = |v| whole(v, "Int64", "-9223372036854775808", "9223372036854775807", I64.from_str)

	u8 : Value -> Try(U8, Error)
	u8 = |v| whole(v, "UInt8", "0", "255", U8.from_str)

	u16 : Value -> Try(U16, Error)
	u16 = |v| whole(v, "UInt16", "0", "65535", U16.from_str)

	u32 : Value -> Try(U32, Error)
	u32 = |v| whole(v, "UInt32", "0", "4294967295", U32.from_str)

	u64 : Value -> Try(U64, Error)
	u64 = |v| whole(v, "UInt64", "0", "18446744073709551615", U64.from_str)

	## `Float64`: any number, rounded to the nearest binary64 value (spec §15),
	## and the tags `NaN`, `Infinity`, `NegInfinity`. A number too large for
	## a Float64 is an error, not an infinity.
	f64 : Value -> Try(F64, Error)
	f64 = |v| match v.view() {
		Num(text) => F64.from_str(text).map_err(|_| { code: ErrorCode.out_of_range, reason: "${ErrorCode.shown(text)} is too large for Float64", path: "", detail: None })
		Tag("NaN", []) => Ok(0.0 / 0.0)
		Tag("Infinity", []) => Ok(1.0 / 0.0)
		Tag("NegInfinity", []) => Ok(-1.0 / 0.0)
		_ => mismatch("a number (Float64)", v)
	}

	## `Float32`: any number, rounded directly from its exact decimal value to
	## the nearest binary32 value (never through a binary64), and the tags
	## `NaN`, `Infinity`, `NegInfinity`. Too large for a Float32 is an error.
	f32 : Value -> Try(F32, Error)
	f32 = |v| match v.view() {
		Num(text) => F32.from_str(text).map_err(|_| { code: ErrorCode.out_of_range, reason: "${ErrorCode.shown(text)} is too large for Float32", path: "", detail: None })
		Tag("NaN", []) => Ok(0.0 / 0.0)
		Tag("Infinity", []) => Ok(1.0 / 0.0)
		Tag("NegInfinity", []) => Ok(-1.0 / 0.0)
		_ => mismatch("a number (Float32)", v)
	}

	## An exact decimal: any number, kept as its normalized literal, scale and
	## exponent included (`19.90` stays `19.90`, `1.5e3` stays `1.5e3`).
	decimal : Value -> Try(Decimal, Error)
	decimal = |v| match v.view() {
		Num(text) => Decimal.from_str(text).map_err(|_| { code: ErrorCode.invalid_number, reason: "invalid number ${ErrorCode.shown(text)}", path: "", detail: None })
		_ => mismatch("a number", v)
	}

	## `True` / `False`.
	bool : Value -> Try(Bool, Error)
	bool = |v| match v.view() {
		Tag("True", []) => Ok(True)
		Tag("False", []) => Ok(False)
		_ => not_case("True | False", v, ["True", "False"], describe(v))
	}

	## A payload-less tag, returned as its name: `EUR` → "EUR".
	tag_name : Value -> Try(Str, Error)
	tag_name = |v| match v.view() {
		Tag(name, []) => Ok(name)
		_ => mismatch("a tag without payload", v)
	}

	## The message of `invalid-time` for the string `text` of the std/time
	## type `name` that its rule rejects with `why`.
	invalid_time : Str, Str, Str -> Str
	invalid_time = |name, text, why| "\"${ErrorCode.shown(text)}\" is not a valid ${name}: ${why}"

	time_value : Str, (Str -> Try(a, Str)) -> (Value -> Try(a, Error))
	time_value = |name, make| |v| {
		text = tagged_string(name, v)?
		make(text).map_err(|why| { code: ErrorCode.invalid_time, reason: invalid_time(name, text, why), path: "(${name})[0]", detail: None })
	}

	## `Date("2026-11-07")`, checked by its rule in std/time.
	date : Value -> Try(StdTime.Date, Error)
	date = time_value("Date", StdTime.Date.from_str)

	## `Time("14:30:00")`, checked by its rule in std/time.
	time : Value -> Try(StdTime.Time, Error)
	time = time_value("Time", StdTime.Time.from_str)

	## `DateTime("2026-11-07T14:30:00")`, checked by its rule in std/time.
	date_time : Value -> Try(StdTime.DateTime, Error)
	date_time = time_value("DateTime", StdTime.DateTime.from_str)

	## `Instant("2026-11-07T10:00:00Z")`, checked by its rule in std/time.
	instant : Value -> Try(StdTime.Instant, Error)
	instant = time_value("Instant", StdTime.Instant.from_str)

	## `ZonedDateTime("2026-11-07T10:00:00Z[UTC]")`, checked by its rule in std/time.
	zoned_date_time : Value -> Try(StdTime.ZonedDateTime, Error)
	zoned_date_time = time_value("ZonedDateTime", StdTime.ZonedDateTime.from_str)

	## `Duration("PT30S")`, checked by its rule in std/time.
	duration : Value -> Try(StdTime.Duration, Error)
	duration = time_value("Duration", StdTime.Duration.from_str)

	## `YearMonth("2026-11")`, checked by its rule in std/time.
	year_month : Value -> Try(StdTime.YearMonth, Error)
	year_month = time_value("YearMonth", StdTime.YearMonth.from_str)

	## `TimeZone("Europe/Lisbon")`, checked by its rule in std/time.
	time_zone : Value -> Try(StdTime.TimeZone, Error)
	time_zone = time_value("TimeZone", StdTime.TimeZone.from_str)

	## `< >`: a bare tag by its name, or any other variant as it was.
	any_tag : Value -> Try([Bare(Str), Other(Str, List(Value))], Error)
	any_tag = |v| match v.view() {
		Tag(name, []) => Ok(Bare(name))
		Tag(name, args) => Ok(Other(name, args))
		_ => mismatch("a tag", v)
	}

	## `Any`: any value, kept as parsed.
	any : Value -> Try(Value, Error)
	any = |v| Ok(v)

	## `Secret a`: decoded with `decoder`, but an error says only that the
	## value isn't a valid `what` (`"Secret String"`), never what was found or
	## where in it (spec §15), with the code `invalid-secret`. The path to the
	## secret is added on the way out.
	secret : Value, Str, (Value -> Try(a, Error)) -> Try(Secret(a), Error)
	secret = |v, what, decoder| match decoder(v) {
		Ok(x) => Ok(Secret.new(x))
		Err(_) => fail(ErrorCode.invalid_secret, "not a valid ${what} (the value is hidden)")
	}

	# ── containers ──────────────────────────────────────────

	## The fields of a record, or of a variant's record payload (`Circle { … }`).
	record : Value -> Try(List((Str, Value)), Error)
	record = |v| match v.view() {
		Rec(fields) => Ok(fields)
		Tag(_, [payload_value]) =>
			match payload_value.view() {
				Rec(fields) => Ok(fields)
				_ => expected("a record", v)
			}
		_ => expected("a record", v)
	}

	## The fields of a record, and only of a record: `User { … }` is a variant,
	## not a record (spec §15). Generated decoders use this one.
	strict_record : Value -> Try(List((Str, Value)), Error)
	strict_record = |v| match v.view() {
		Rec(fs) => Ok(fs)
		_ => expected("a record", v)
	}

	## A required field.
	field : List((Str, Value)), Str, (Value -> Try(a, Error)) -> Try(a, Error)
	field = |fields, key, decoder| match fields.find_first(|(k, _)| k == key) {
		Ok((_, v)) => at(decoder(v), ErrorCode.path_key(key))
		Err(_) => fail(ErrorCode.missing_field, "missing field '${key}'")
	}

	## An optional field (`name?: T` in a schema): `Missing`, or `Present(value)`.
	## Missing is never `None`: for a `Maybe` value use `Decode.field(fs, key, |v| Decode.maybe(v, …))`,
	## and for a partial update that can also clear a value, both:
	## `Decode.optional_field(fs, "nickname", |v| Decode.maybe(v, Decode.str))`.
	optional_field : List((Str, Value)), Str, (Value -> Try(a, Error)) -> Try([Missing, Present(a)], Error)
	optional_field = |fields, key, decoder| match fields.find_first(|(k, _)| k == key) {
		Err(_) => Ok(Missing)
		Ok((_, v)) => Ok(Present(at(decoder(v), ErrorCode.path_key(key))?))
	}

	## A `Maybe` value: `None` or `Some(x)`.
	maybe : Value, (Value -> Try(a, Error)) -> Try([None, Some(a)], Error)
	maybe = |v, decoder| match v.view() {
		Tag("None", []) => Ok(None)
		Tag("Some", [inner]) => Ok(Some(at(decoder(inner), "[0]")?))
		_ => not_case("None | Some(…)", v, ["None", "Some"], kind(v))
	}

	## A closed record has only the fields listed: another is `unknown-field`, at its place.
	closed : List((Str, Value)), List(Str) -> Try({}, Error)
	closed = |fields, known| match fields.find_first(|(k, _)| !known.contains(k)) {
		Ok((k, _)) => at(fail(ErrorCode.unknown_field, "unknown field '${ErrorCode.shown(k)}' in a closed record"), ErrorCode.path_key(k))
		Err(_) => Ok({})
	}

	## `Map v`: a record used as a dictionary.
	map : Value, (Value -> Try(a, Error)) -> Try(List((Str, a)), Error)
	map = |v, decoder| match v.view() {
		Rec(fields) => {
			var $out = []
			for (k, x) in fields {
				$out = $out.append((k, at(decoder(x), ErrorCode.path_key(k))?))
			}
			Ok($out)
		}
		_ => expected("a record (Map)", v)
	}

	## `Result e a`: `Ok(a)` or `Err(e)`.
	result : Value, (Value -> Try(a, Error)), (Value -> Try(e, Error)) -> Try(Try(a, e), Error)
	result = |v, ok, err| match v.view() {
		Tag("Ok", [x]) => Ok(Ok(at(ok(x), "(Ok)[0]")?))
		Tag("Err", [x]) => Ok(Err(at(err(x), "(Err)[0]")?))
		_ => not_case("Ok(…) | Err(…)", v, ["Ok", "Err"], kind(v))
	}

	## Payload value `i` of `tag`.
	arg : Str, U64, Value, (Value -> Try(a, Error)) -> Try(a, Error)
	arg = |tag, i, v, decoder| at(decoder(v), "(${tag})[${i.to_str()}]")

	## The record payload of `Tag { … }`, with errors inside it under `(Tag)`.
	## An argument that isn't a record (`Circle(1.5)`) is the wrong payload,
	## a `wrong-payload` at the variant's place (spec §15).
	payload : Str, Value, (List((Str, Value)) -> Try(a, Error)) -> Try(a, Error)
	payload = |tag, v, decoder| match v.view() {
		Rec(fields) => at(decoder(fields), "(${tag})")
		_ => fail(ErrorCode.wrong_payload, "${tag} takes one argument, a record, found ${kind(v)}: write `${tag} { … }`")
	}

	## The record of a record case whose record is a named type (`Wrap Box`
	## with `type Box = { w: Int }`, spec §15), decoded with `decoder`: as for
	## `payload`, an argument that isn't a record (`Wrap(1)`) is the wrong
	## payload, and errors inside it are under `(Tag)`.
	record_arg : Str, Value, (Value -> Try(a, Error)) -> Try(a, Error)
	record_arg = |tag, v, decoder| match v.view() {
		Rec(_) => at(decoder(v), "(${tag})")
		_ => fail(ErrorCode.wrong_payload, "${tag} takes one argument, a record, found ${kind(v)}: write `${tag} { … }`")
	}

	## A type with a codec, set for the type id `type`
	## (`@haus-fmt/money@1#Currency`): its base decoder first, then the codec
	## (spec §13.4). A value the codec rejects is `codec-rejected`, with
	## `Codec({ type })` and the codec's reason.
	codec : Value, Str, (Value -> Try(b, Error)), (b -> Try(t, Str)) -> Try(t, Error)
	codec = |v, type, base, decode| match base(v) {
		Ok(x) => decode(x).map_err(|reason| { code: ErrorCode.codec_rejected, reason, path: "", detail: Codec({ type: type }) })
		Err(e) => Err(e)
	}

	## A type with a codec whose parts have codecs of their own (a `Currency`
	## inside a `Money`): `check` runs the parts' codecs first, each at its
	## own place, then the base decoder and the codec run (spec §13.4:
	## codecs run from the inside out, and the first that rejects gives the
	## error). Generated code builds `check` from the `check_*` functions below.
	codec_inside : Value, Str, (Value -> Try({}, Error)), (Value -> Try(b, Error)), (b -> Try(t, Str)) -> Try(t, Error)
	codec_inside = |v, type, check, base, decode| {
		check(v)?
		codec(v, type, base, decode)
	}

	## A value of a type with a rule in the rule language (spec/rules.md),
	## `x` as its shape decoded it, checked by the rule (`check`, a generated
	## `rule_<name>`, which runs `Rules.check`) on the value its shape decoded:
	## `x` written back by `encode`, the type's encoder without the rule
	## (`encode_shape_<name>`), so that a part reads as its type decoded it (a
	## `Float32` as the float its literal rounds to, spec/rules.md §2.3). The
	## rules of its parts were checked when they were decoded. A value the
	## rule rejects is `rule-rejected`, at the place of the type, with
	## `Rule({ type })`, the type's id, and the rule's message (§9.5).
	## Generated decoders call it after the shape, before any codec (§9.1).
	## The rule checks the value with its secrets, which go nowhere else.
	ruled : a, Str, (Value -> Try({}, Str)), (a, Encode.Encoder -> Try(Encode.Encoded(Value), Encode.Error)) -> Try(a, Error)
	ruled = |x, type, check, encode| {
		written = Encode.value_with(x, Encode.reveal_secrets(encode), Value.unlimited).map_err(|e| { code: e.code, reason: e.reason, path: e.path, detail: None })?
		match check(written) {
			Ok({}) => Ok(x)
			Err(reason) => Err({ code: ErrorCode.rule_rejected, reason, path: "", detail: Rule({ type: type }) })
		}
	}

	# The checks of a codec's type for the codecs of its parts: each runs
	# `check` on the parts where it applies, and leaves a value of another
	# shape to the base decoder, which runs next and reports it.

	## Each item of an array.
	check_items : Value, (Value -> Try({}, Error)) -> Try({}, Error)
	check_items = |v, check| match v.view() {
		Arr(items) => {
			var $i = 0.U64
			for x in items {
				at(check(x), "[${$i.to_str()}]")?
				$i = $i + 1
			}
			Ok({})
		}
		_ => Ok({})
	}

	## Each entry of a `Map`.
	check_entries : Value, (Value -> Try({}, Error)) -> Try({}, Error)
	check_entries = |v, check| match v.view() {
		Rec(fields) => {
			for (k, x) in fields {
				at(check(x), ErrorCode.path_key(k))?
			}
			Ok({})
		}
		_ => Ok({})
	}

	## The fields of a record that have checks, where present.
	check_fields : Value, List((Str, (Value -> Try({}, Error)))) -> Try({}, Error)
	check_fields = |v, checks| match v.view() {
		Rec(fields) => {
			for (k, x) in fields {
				match checks.find_first(|(name, _)| name == k) {
					Ok((_, check)) => at(check(x), ErrorCode.path_key(k))?
					Err(_) => {}
				}
			}
			Ok({})
		}
		_ => Ok({})
	}

	## The payload of a variant's case: its positional values (`Args`), or
	## the fields of its record (`Fields`), a step from the case itself.
	check_cases : Value, List((Str, [Args(List((Value -> Try({}, Error)))), Fields(List((Str, (Value -> Try({}, Error)))))])) -> Try({}, Error)
	check_cases = |v, cases| match v.view() {
		Tag(name, args) =>
			match cases.find_first(|(tag, _)| tag == name) {
				Ok((_, Args(checks))) if checks.len() == args.len() => {
					var $i = 0.U64
					for (x, check) in args.map2(checks, |x, check| (x, check)) {
						at(check(x), "(${name})[${$i.to_str()}]")?
						$i = $i + 1
					}
					Ok({})
				}
				Ok((_, Fields(checks))) =>
					match args {
						[r] => at(check_fields(r, checks), "(${name})")
						_ => Ok({})
					}
				_ => Ok({})
			}
		_ => Ok({})
	}

	## Inside a `Secret`: an error says only that it isn't a valid `what`, at the secret.
	check_secret : Value, Str, (Value -> Try({}, Error)) -> Try({}, Error)
	check_secret = |v, what, check| match check(v) {
		Ok({}) => Ok({})
		Err(_) => fail(ErrorCode.invalid_secret, "not a valid ${what} (the value is hidden)")
	}

	## A tag with the wrong number of payload values: `wrong-payload`.
	arity : Str, U64 -> Try(a, Error)
	arity = |tag, n| fail(
		ErrorCode.wrong_payload,
		if (n == 0) "${tag} takes no payload: write `${tag}`" else if (n == 1) "${tag} takes one argument" else "${tag} takes ${n.to_str()} arguments",
	)

	## A tag a closed variant doesn't list: `unknown-tag`.
	unknown_tag : Str, List(Str) -> Try(a, Error)
	unknown_tag = |tag, known| fail(ErrorCode.unknown_tag, "unknown tag ${ErrorCode.shown(tag)}; expected one of ${Str.join_with(known, ", ")}")

	## `unknown_tag` where a case of the variant has a `Secret` in it: the tag
	## found isn't shown, as it may be the secret, written without its case.
	hidden_tag : List(Str) -> Try(a, Error)
	hidden_tag = |known| fail(ErrorCode.unknown_tag, "expected one of ${Str.join_with(known, ", ")}, found another tag (hidden, as it may be a secret)")

	## An array, decoding each item.
	list : Value, (Value -> Try(a, Error)) -> Try(List(a), Error)
	list = |v, decoder| match v.view() {
		Arr(items) => {
			var $out = []
			var $i = 0.U64
			for x in items {
				$out = $out.append(at(decoder(x), "[${$i.to_str()}]")?)
				$i = $i + 1
			}
			Ok($out)
		}
		_ => expected("an array", v)
	}

	# ── errors ──────────────────────────────────────────────

	## `.total: 44.405 has more than 2 decimal places`, or just the reason at the root.
	message : Error -> Str
	message = |e| if (e.path == "") e.reason else "${e.path}: ${e.reason}"

	## The JSON form of an error (spec §17), on one line, with its place as
	## `$.items[2].price` (see `ErrorCode.place`):
	## `{"code":"missing-field","message":"missing field 'id'","path":"$[0]","hint":…,"docs":…}`.
	## A rule's or a codec's rejection has `"type"` after the path (spec §17).
	error_json : Error -> Str
	error_json = |e| {
		own = match e.detail {
			None => []
			Rule({ type }) => [("type", type)]
			Codec(codec_type) => [("type", codec_type.type)]
		}
		ErrorCode.json_with({ code: e.code, message: e.reason, at: Path(e.path) }, own)
	}

	## Fail with a code (spec §17, `ErrorCode`) and a reason, at the current position.
	fail : Str, Str -> Try(a, Error)
	fail = |code, reason| Err(error(code, reason))

	## An error with a code and a reason, at the current position, with no
	## `detail`: what `fail` fails with.
	error : Str, Str -> Error
	error = |code, reason| { code, reason, path: "", detail: None }

	## Fail with "expected …, found …": a `type-mismatch`. It names the kind of
	## value found (`a number`), not its content: where a container is
	## expected, the value may be a secret that was written without its
	## `Some(…)`, `[…]` or tag (spec §15).
	expected : Str, Value -> Try(a, Error)
	expected = |what, v| fail(ErrorCode.type_mismatch, "expected ${what}, found ${kind(v)}")

	## What's wrong: its code (spec §17, `ErrorCode`) and reason, and where in
	## the value (`.total(Money)[1]`, empty at the root; a key that isn't an
	## identifier as `["pt-BR"]`). The same paths as the Rust binding.
	##
	## `detail` says who rejected a value its shape accepts: `Rule({ type })`
	## for `rule-rejected`, the id of the type whose rule it is (spec/rules.md
	## §9.5); `Codec({ type })` for
	## `codec-rejected`, the id of the type the application's codec is set for,
	## whose own error (the cause) is the `reason`. `None` for every other error,
	## also inside a `Secret`, where either is `invalid-secret`.
	Error : { code : Str, reason : Str, path : Str, detail : Detail }

	## Who rejected a value its schema accepts: see `Error`.
	Detail : [None, Rule({ type : Str }), Codec({ type : Str })]
}

## A whole number in range for `name`, converted with `from_str`.
whole : Value, Str, Str, Str, (Str -> Try(n, [BadNumStr])) -> Try(n, Error)
whole = |v, name, min, max, from_str| match v.view() {
	Num(text) => {
		digits = if (text.starts_with("-")) text.drop_prefix("-") else text
		if digits.is_empty() or !digits.to_utf8().all(|b| b >= '0' and b <= '9') {
			return Decode.fail(ErrorCode.not_an_integer, "expected a whole number (${name}), found ${ErrorCode.shown(text)}")
		}
		# `-0` is 0, also for the unsigned types.
		from_str(if (text == "-0") "0" else text).map_err(|_| { code: ErrorCode.out_of_range, reason: "${ErrorCode.shown(text)} is out of range for ${name} (${min} to ${max})", path: "", detail: None })
	}
	_ => mismatch("a number (${name})", v)
}

## `within_limits` with at most `max_nodes` values: what `decoder` gives for
## `v` if `v` nests within `limits.max_depth` levels, counted as the parser
## and the writer count them, and has at most `max_nodes` values, a part
## shared in a value built in code counted each time it is reached, as
## decoding visits it (spec §9.8): `nesting-too-deep` or `too-many-nodes`
## otherwise (see `Value.within_bounds`). `too-many-nodes` is at the value
## given (`$`, or `[i]` for item `i` of a stream), not a place in it (spec §15).
decode_within : Value, (Value -> Try(a, Error)), Value.Limits, U64 -> Try(a, Error)
decode_within = |v, decoder, limits, max_nodes| {
	Value.check_limits(limits).map_err(|reason| { code: ErrorCode.unsupported_depth, reason, path: "", detail: None })?
	Value.within_bounds(v, limits.max_depth, max_nodes).map_err(|e| { ..Decode.error(e.code, e.reason), path: if (e.code == ErrorCode.too_many_nodes) "" else e.path })?
	decoder(v)
}

## Prefix the path of an error coming out of a nested decoder.
at : Try(a, Error), Str -> Try(a, Error)
at = |result, segment| result.map_err(|e| { ..e, path: "${segment}${e.path}" })

## `bytes` in parts that each end at a comma, and what follows the last one.
after_commas : List(U8) -> List(List(U8))
after_commas = |bytes| {
	var $parts = []
	var $start = 0
	var $i = 0
	for b in bytes {
		$i = $i + 1
		if b == ',' {
			$parts = $parts.append(bytes.sublist({ start: $start, len: $i - $start }))
			$start = $i
		}
	}
	$parts.append(bytes.sublist({ start: $start, len: bytes.len() - $start }))
}

## Not `what`, for a closed variant with the tags `known` (`Bool`, `Maybe`,
## `Result`): an unknown tag is `unknown-tag`, a known one with the wrong
## payload `wrong-payload`, any other value a `type-mismatch`.
## `found` says what `v` is.
not_case : Str, Value, List(Str), Str -> Try(a, Error)
not_case = |what, v, known, found| {
	reason = "expected ${what}, found ${found}"
	match v.view() {
		Tag(tag, _) if known.contains(tag) => Decode.fail(ErrorCode.wrong_payload, reason)
		Tag(_, _) => Decode.fail(ErrorCode.unknown_tag, reason)
		_ => Decode.fail(ErrorCode.type_mismatch, reason)
	}
}

tagged_string : Str, Value -> Try(Str, Error)
tagged_string = |name, v| match v.view() {
	Tag(tag, [payload_value]) if tag == name =>
		match payload_value.view() {
			Text(s) => Ok(s)
			_ => mismatch("${name}(\"…\")", v)
		}
	_ => mismatch("${name}(\"…\")", v)
}

## `Decode.expected` where a scalar is expected, which holds no secret: a
## number or a tag found is shown.
mismatch : Str, Value -> Try(a, Error)
mismatch = |what, v| Decode.fail(ErrorCode.type_mismatch, "expected ${what}, found ${describe(v)}")

## What a value is, without its content (see `Decode.expected`).
kind : Value -> Str
kind = |v| match v.view() {
	Num(_) => "a number"
	Text(_) => "a string"
	Bytes(_) => "bytes"
	Arr(_) => "an array"
	Rec(_) => "a record"
	Tag(_, _) => "a variant"
}

## What a value is, with a number's literal and a variant's tag.
describe : Value -> Str
describe = |v| match v.view() {
	Num(t) => "number ${ErrorCode.shown(t)}"
	Text(_) => "a string"
	Bytes(_) => "bytes"
	Arr(_) => "an array"
	Rec(_) => "a record"
	Tag(name, _) => "variant ${ErrorCode.shown(name)}"
}

# ── tests ────────────────────────────────────────────────────

# Values built in code, for the tests: the constructors' value, or a string
# that says which one failed.
num : Str -> Value
num = |literal| Value.num(literal) ?? Value.text("(not a number: ${literal})")

rec : List((Str, Value)) -> Value
rec = |fields| Value.rec(fields) ?? Value.text("(not a record)")

variant : Str, List(Value) -> Value
variant = |name, args| Value.tag(name, args) ?? Value.text("(not a tag: ${name})")

Order : { id : U64, note : [Missing, Present(Str)], coupon : [None, Some(Str)], prices : List(Decimal), paid : Bool }

order : Value -> Try(Order, Error)
order = |v| {
	fs = Decode.record(v)?
	Ok({
		id: Decode.field(fs, "id", Decode.u64)?,
		note: Decode.optional_field(fs, "note", Decode.str)?,
		coupon: Decode.field(fs, "coupon", |c| Decode.maybe(c, Decode.str))?,
		prices: Decode.field(fs, "prices", |p| Decode.list(p, Decode.decimal))?,
		paid: Decode.field(fs, "paid", Decode.bool)?,
	})
}

# The tag found may be a secret written without its case: it isn't shown.
expect {
	r : Try({}, Decode.Error)
	r = Decode.hidden_tag(["Key", "NoKey"])
	r.map_err(|e| (e.code, e.reason, e.path)) == Err(("unknown-tag", "expected one of Key, NoKey, found another tag (hidden, as it may be a secret)", ""))
}

expect Decode.one("{ id: 1, coupon: None, prices: [19.90], paid: True }", order).map_ok(|o| o.prices.map(|d| d.to_str())) == Ok(["19.90"])
expect Decode.one("{ id: 1, note: \"hi\", coupon: Some(\"X1\"), prices: [], paid: False }", order) == Ok({ id: 1, note: Present("hi"), coupon: Some("X1"), prices: [], paid: False })
# A Maybe must be written; an optional field is never None.
expect Decode.one("{ id: 1, prices: [], paid: True }", order) == Err(Decode({ code: "missing-field", reason: "missing field 'coupon'", path: "", detail: None }))
expect Decode.one("{ id: 1, note: None, coupon: None, prices: [], paid: True }", order) == Err(Decode({ code: "type-mismatch", reason: "expected String, found variant None", path: ".note", detail: None }))
expect Decode.one("{ id: 1, coupon: None, prices: [1, Two], paid: True }", order) == Err(Decode({ code: "type-mismatch", reason: "expected a number, found variant Two", path: ".prices[1]", detail: None }))
# A stream is read item by item: an item's error comes before a later item's syntax error (spec §15).
stream_place : [Syntax(Value.ParseError), Decode(Error)] -> (Str, Str)
stream_place = |e| match e {
	Syntax(p) => (p.code, "${p.line.to_str()}:${p.column.to_str()}")
	Decode(d) => (d.code, d.path)
}

expect Decode.all("1,\n\"ok\",\n\"ok\" \"oops\"", Decode.str).map_err(stream_place) == Err(("type-mismatch", "[0]"))
expect Decode.all("\"a\",\n\"ok\" \"oops\"", Decode.str).map_err(stream_place) == Err(("missing-comma", "2:6"))
expect Decode.all("\"a\", \"b\",\n\"c\"", Decode.str) == Ok(["a", "b", "c"])
expect Decode.message({ code: "missing-field", reason: "missing field 'id'", path: "", detail: None }) == "missing field 'id'"
expect Decode.message({ code: "type-mismatch", reason: "expected a string", path: ".total", detail: None }) == ".total: expected a string"
expect Decode.one("300", Decode.u8) == Err(Decode({ code: "out-of-range", reason: "300 is out of range for UInt8 (0 to 255)", path: "", detail: None }))
expect Decode.one("1.5", Decode.i64) == Err(Decode({ code: "not-an-integer", reason: "expected a whole number (Int64), found 1.5", path: "", detail: None }))
expect Decode.one("-12", Decode.int) == Ok(Int.from_i64(-12))
expect Decode.one("1.5", Decode.int) == Err(Decode({ code: "not-an-integer", reason: "expected a whole number (Int), found 1.5", path: "", detail: None }))
# Int has no size limit, and writes back unchanged (2^128 + 1).
expect Decode.one("340282366920938463463374607431768211457", Decode.int).map_ok(|n| n.to_str()) == Ok("340282366920938463463374607431768211457")
expect Decode.one("Date(\"2026-02-30\")", Decode.date) == Err(Decode({ code: "invalid-time", reason: "\"2026-02-30\" is not a valid Date: the month has no such day", path: "(Date)[0]", detail: None }))
expect Decode.one("{ id: 1, coupon: Some(1), prices: [], paid: True }", order) == Err(Decode({ code: "type-mismatch", reason: "expected String, found number 1", path: ".coupon[0]", detail: None }))
expect Decode.one("{ id: 1, coupon: None, prices: [], paid: Yes }", order) == Err(Decode({ code: "unknown-tag", reason: "expected True | False, found variant Yes", path: ".paid", detail: None }))
expect Decode.one("{ hash: x\"9f86 D0\" }", |v| Decode.field(Decode.record(v)?, "hash", Decode.bytes)) == Ok([0x9f, 0x86, 0xd0])
expect Decode.one("x\"\"", Decode.bytes) == Ok([])
expect Decode.one("x\"00\"", Decode.str) == Err(Decode({ code: "type-mismatch", reason: "expected String, found bytes", path: "", detail: None }))
expect Decode.one("\"00\"", Decode.bytes) == Err(Decode({ code: "type-mismatch", reason: "expected Bytes, found a string", path: "", detail: None }))
# In a stream, the place of an error in an item starts with the item's index (spec §15).
expect {
	price = |v| Decode.field(Decode.record(v)?, "price", Decode.u64)
	match Decode.all("{ price: 1 }, { price: 2 }, { price: 3 }, { price: \"4\" },", price) {
		Err(Decode(e)) => e.code == "type-mismatch" and ErrorCode.place(e.path) == "$[3].price"
		_ => False
	}
}
expect Decode.all("1, 2, x", Decode.u64) == Err(Syntax({ code: "bare-identifier", reason: "unexpected identifier 'x': lowercase identifiers can only be record keys", line: 1, column: 7 }))

# A partial update: `name?: String, nickname?: Maybe String`.
UserUpdate : { name : [Missing, Present(Str)], nickname : [Missing, Present([None, Some(Str)])] }

user_update : Value -> Try(UserUpdate, Error)
user_update = |v| {
	fs = Decode.record(v)?
	Ok({
		name: Decode.optional_field(fs, "name", Decode.str)?,
		nickname: Decode.optional_field(fs, "nickname", |n| Decode.maybe(n, Decode.str))?,
	})
}

expect Decode.one("{}", user_update) == Ok({ name: Missing, nickname: Missing })
expect Decode.one("{ name: \"Jan\", nickname: None }", user_update) == Ok({ name: Present("Jan"), nickname: Present(None) })
expect Decode.one("{ nickname: Some(\"J\") }", user_update) == Ok({ name: Missing, nickname: Present(Some("J")) })

# Floats are rounded to their type, and too large for it is an error (spec §15).
expect Decode.one("1.000000059604644775390625", Decode.f32) == Ok(1.0)
expect Decode.one("1e-400", Decode.f64) == Ok(0.0)
expect Decode.one("1e400", Decode.f64) == Err(Decode({ code: "out-of-range", reason: "1e400 is too large for Float64", path: "", detail: None }))
expect Decode.one("3.4028236e38", Decode.f32) == Err(Decode({ code: "out-of-range", reason: "3.4028236e38 is too large for Float32", path: "", detail: None }))
# `-0` is 0, also for the unsigned types.
expect Decode.one("-0", Decode.u8) == Ok(0)
# `-0x0` is `-0` (spec §2): an integer 0, a negative zero float.
expect Decode.one("-0x0", Decode.u8) == Ok(0) and Decode.one("-0b0", Decode.int).map_ok(|n| n.to_str()) == Ok("0")
expect Decode.one("-0x0", Decode.f64).map_ok(|x| 1.0 / x) == Ok(-1.0 / 0.0) and Decode.one("0x0", Decode.f64).map_ok(|x| 1.0 / x) == Ok(1.0 / 0.0)
expect Decode.one("-0b0", Decode.f32).map_ok(|x| 1.0 / x) == Ok(-1.0 / 0.0)
expect Decode.one("-1", Decode.u8) == Err(Decode({ code: "out-of-range", reason: "-1 is out of range for UInt8 (0 to 255)", path: "", detail: None }))
# A variant with a record payload is not a record.
expect Decode.one("User { id: 1 }", |v| Decode.strict_record(v).map_ok(|fs| fs.len())) == Err(Decode({ code: "type-mismatch", reason: "expected a record, found a variant", path: "", detail: None }))
expect Decode.one("{ id: 1 }", |v| Decode.strict_record(v).map_ok(|fs| fs.len())) == Ok(1)

# Any keeps the value; Secret hides it, from inspection and from errors.
# So does what a secret is in, when the `Some(…)`, `[…]` or tag around it was
# forgotten and the value found there is the secret itself.
expect {
	pin = |v| Decode.secret(v, "Secret Int", Decode.int).map_ok(|_| {})
	around = [
		|v| Decode.maybe(v, pin).map_ok(|_| {}),
		|v| Decode.result(v, pin, pin).map_ok(|_| {}),
		|v| Decode.list(v, pin).map_ok(|_| {}),
		|v| Decode.map(v, pin).map_ok(|_| {}),
		|v| Decode.strict_record(v).map_ok(|_| {}),
		|v| Decode.payload("Pin", v, |_| Ok({})),
		|v| Decode.record_arg("Pin", v, |_| Ok({})),
		|v| Decode.expected("a variant (Pin)", v),
	]
	secrets = ["4711", "\"4711\"", "Hunter4711", "Hunter4711(4711)", "x\"4711\""]
	around.all(
		|decoder| secrets.all(
			|text| match Decode.one(text, decoder) {
				Err(Decode(e)) => !Decode.message(e).contains("4711")
				_ => False
			},
		),
	)
}
expect Decode.one("4711", |v| Decode.maybe(v, Decode.i32)) == Err(Decode({ code: "type-mismatch", reason: "expected None | Some(…), found a number", path: "", detail: None }))
expect Decode.one("[1, Some({ a: 19.90 })]", Decode.any).map_ok(Value.to_test_json) == Ok("[{\"num\":\"1\"},{\"tag\":\"Some\",\"args\":[{\"rec\":{\"a\":{\"num\":\"19.90\"}}}]}]")
expect Decode.one("\"sk-1\"", |v| Decode.secret(v, "Secret String", Decode.str)).map_ok(|s| s.expose()) == Ok("sk-1")
expect Decode.one("\"sk-1\"", |v| Decode.secret(v, "Secret String", Decode.str)).map_ok(Str.inspect) == Ok("<redacted>")
expect {
	pin = |v| Decode.field(Decode.record(v)?, "pin", |p| Decode.secret(p, "Secret UInt8", Decode.u8))
	Decode.one("{ pin: 9999 }", pin).map_ok(|s| s.expose()) == Err(Decode({ code: "invalid-secret", reason: "not a valid Secret UInt8 (the value is hidden)", path: ".pin", detail: None }))
}

# Your own parser limits: at the limit, and just past it.
expect {
	limits = { ..Value.default_limits, max_depth: 2 }
	Decode.one_with("[[1]]", limits, Decode.any).is_ok()
		and Decode.one_with("[[[1]]]", limits, Decode.any).map_ok(|_| {}) == Err(Syntax({ code: "nesting-too-deep", reason: "nesting deeper than 2 levels", line: 1, column: 3 }))
		and Decode.all_with("1, [[2]],", limits, Decode.any).map_ok(|vs| vs.len()) == Ok(2)
		and Decode.all_with("1, [[[2]]],", limits, Decode.any).is_err()
}
expect Decode.one_with("1", { ..Value.default_limits, max_depth: 1025 }, Decode.any).map_ok(|_| {}) == Err(Syntax({ code: "unsupported-depth", reason: "max_depth 1025 is more than the supported maximum, 1024", line: 1, column: 1 }))
expect Decode.all_with("1", { ..Value.default_limits, max_depth: 1025 }, Decode.any).map_ok(|_| {}).is_err()

# Error codes (spec §17): Bool, Maybe and Result as closed variants.
code_of : Str, (Value -> Try(a, Error)) -> Str
code_of = |text, decoder| match Decode.one(text, decoder) {
	Ok(_) => "ok"
	Err(Decode(e)) => "${e.code} at ${ErrorCode.place(e.path)}"
	Err(Syntax(e)) => e.code
}

expect code_of("Yes", Decode.bool) == "unknown-tag at $" and code_of("True(1)", Decode.bool) == "wrong-payload at $" and code_of("\"True\"", Decode.bool) == "type-mismatch at $"
expect code_of("Some", |v| Decode.maybe(v, Decode.i32)) == "wrong-payload at $" and code_of("Just(1)", |v| Decode.maybe(v, Decode.i32)) == "unknown-tag at $"
expect code_of("Some(\"1\")", |v| Decode.maybe(v, Decode.i32)) == "type-mismatch at $[0]" and code_of("1", |v| Decode.maybe(v, Decode.i32)) == "type-mismatch at $"
expect code_of("Ok", |v| Decode.result(v, Decode.i32, Decode.str)) == "wrong-payload at $" and code_of("Fine(1)", |v| Decode.result(v, Decode.i32, Decode.str)) == "unknown-tag at $"
expect code_of("1e3", Decode.i32) == "not-an-integer at $" and code_of("1.0", Decode.int) == "not-an-integer at $" and code_of("\"1\"", Decode.int) == "type-mismatch at $"
expect code_of("Date(\"2026-02-30\")", Decode.date) == "invalid-time at $[0]" and code_of("Instant(\"2026-11-13T10:00:00Z\")", Decode.date) == "type-mismatch at $"
expect code_of("Date(\"2026-11-13\", \"x\")", Decode.date) == "type-mismatch at $" and code_of("[1, 2]", |v| Decode.secret(v, "Secret Int8", |x| Decode.list(x, Decode.i8))) == "ok"
expect code_of("[1, 999]", |v| Decode.secret(v, "Secret (Array Int8)", |x| Decode.list(x, Decode.i8))) == "invalid-secret at $"
expect code_of("1", |v| Decode.codec(v, "@acme/ids@1#Id", Decode.i32, |_| Err("no"))) == "codec-rejected at $" and code_of("1, 2", Decode.any) == "not-one-value at $" and code_of("", Decode.any) == "not-one-value at $"
expect Decode.one("1", |v| Decode.check_secret(v, "Secret Id", |w| Decode.codec(w, "@acme/ids@1#Id", Decode.i32, |_| Err("no")).map_ok(|_| {}))) == Err(Decode({ code: "invalid-secret", reason: "not a valid Secret Id (the value is hidden)", path: "", detail: None }))
# A codec's rejection carries the type id and its reason, a rule's the type id (spec §17), also in the JSON form.
expect Decode.one("1", |v| Decode.codec(v, "@acme/ids@1#Id", Decode.i32, |_| Err("too small"))) == Err(Decode({ code: "codec-rejected", reason: "too small", path: "", detail: Codec({ type: "@acme/ids@1#Id" }) }))
expect Decode.error_json({ code: "rule-rejected", reason: "no", path: "[1]", detail: Rule({ type: "@haus-fmt/money@1#Currency" }) }) == "{\"code\":\"rule-rejected\",\"message\":\"no\",\"path\":\"$[1]\",\"type\":\"@haus-fmt/money@1#Currency\",\"hint\":\"Write a value the rule accepts: the rule, in the schema that defines the type, says which (its `by`, conditions and examples). To accept other values, use another type.\",\"docs\":\"https://haus-fmt.org/docs/errors#rule-rejected\"}"
expect Decode.error_json({ code: "codec-rejected", reason: "no", path: "", detail: Codec({ type: "@acme/ids@1#Id" }) }) == "{\"code\":\"codec-rejected\",\"message\":\"no\",\"path\":\"$\",\"type\":\"@acme/ids@1#Id\",\"hint\":\"Write a value the application's codec accepts; the codec (its cause, in the error) says which.\",\"docs\":\"https://haus-fmt.org/docs/errors#codec-rejected\"}"
# Codecs run from the inside out (spec §13.4): a part's codec, checked first, rejects at its own place.
expect {
	currency = |c| Decode.codec(
		c,
		"@haus-fmt/money@1#Currency",
		Decode.any,
		|x| match x.view() {
			Tag("EUR", []) => Ok({})
			_ => Err("not a currency")
		},
	)
	check = |v| Decode.check_cases(v, [("Money", Args([|_| Ok({}), currency]))])
	money = |v| Decode.codec_inside(
		v,
		"@haus-fmt/money@1#Money",
		check,
		Decode.any,
		|x| match x.view() {
			Tag("Money", [_, _]) => Ok({})
			_ => Err("not money")
		},
	)
	place = |text| match Decode.one(text, |v| Decode.list(v, money)) {
		Ok(_) => "ok"
		Err(Decode(e)) => "${e.code} at ${ErrorCode.place(e.path)}"
		Err(Syntax(e)) => e.code
	}
	place("[Money(1, EUR), Money(2, Eur)]") == "codec-rejected at $[1][1]" and place("[Money(1, EUR)]") == "ok" and place("[Money(1)]") == "codec-rejected at $[0]"
}
expect {
	fails = |_| Decode.fail("type-mismatch", "no")
	place = |v, check| match check(v) {
		Ok({}) => "ok"
		Err(e) => ErrorCode.place(e.path)
	}
	place(Value.arr([num("1"), num("2")]), |v| Decode.check_items(v, fails)) == "$[0]"
		and place(rec([("pt-BR", num("1"))]), |v| Decode.check_entries(v, fails)) == "$[\"pt-BR\"]"
		and place(rec([("a", num("1")), ("b", num("2"))]), |v| Decode.check_fields(v, [("b", fails)])) == "$.b"
		and place(variant("Circle", [rec([("r", num("1"))])]), |v| Decode.check_cases(v, [("Circle", Fields([("r", fails)]))])) == "$.r"
		and place(num("1"), |v| Decode.check_items(v, fails)) == "ok"
		and Decode.check_secret(num("1"), "Secret Money", fails).map_err(|e| (e.code, e.path)) == Err(("invalid-secret", ""))
}
# A closed record: an unknown field at its place; keys that aren't identifiers quoted.
expect {
	closed = |v| {
		fs = Decode.strict_record(v)?
		Decode.closed(fs, ["id"])?
		Decode.field(fs, "id", Decode.i32)
	}
	code_of("{ id: 1, extra: 2 }", closed) == "unknown-field at $.extra" and code_of("{ id: 1, \"pt-BR\": 2 }", closed) == "unknown-field at $[\"pt-BR\"]"
}
expect Decode.one("{ \"pt-BR\": \"x\" }", |v| Decode.map(v, Decode.i32)) == Err(Decode({ code: "type-mismatch", reason: "expected a number (Int32), found a string", path: "[\"pt-BR\"]", detail: None }))
expect {
	shape = |v| match v.view() {
		Tag("Shape", [p]) => Decode.payload("Shape", p, |fs| Decode.field(fs, "r", Decode.i32))
		_ => Decode.expected("Shape { … }", v)
	}
	code_of("Shape { r: \"1\" }", shape) == "type-mismatch at $.r" and code_of("Shape(1)", shape) == "wrong-payload at $" and code_of("Shape([1])", shape) == "wrong-payload at $"
}
expect {
	shape = |v| match v.view() {
		Tag("Circle", [p]) => Decode.payload("Circle", p, |fs| Decode.field(fs, "r", Decode.f64))
		_ => Decode.expected("Circle { … }", v)
	}
	Decode.one("Circle(1.5)", shape) == Err(Decode({ code: "wrong-payload", reason: "Circle takes one argument, a record, found a number: write `Circle { … }`", path: "", detail: None }))
}
expect Decode.error_json({ code: "missing-field", reason: "missing field 'id'", path: "[2](Item)", detail: None }) == "{\"code\":\"missing-field\",\"message\":\"missing field 'id'\",\"path\":\"$[2]\",\"hint\":\"Add the field, or mark it optional in the schema with `?` after its name.\",\"docs\":\"https://haus-fmt.org/docs/errors#missing-field\"}"
# A record case by name: one record, as `Tag { … }`; anything else is the wrong payload.
expect Decode.record_arg("Wrap", rec([("w", num("1"))]), |v| Decode.field(Decode.record(v)?, "w", Decode.i32)) == Ok(1)
expect Decode.record_arg("Wrap", num("1"), |v| Decode.i32(v)).map_err(|e| e.code) == Err("wrong-payload")
expect Decode.record_arg("Wrap", rec([]), |v| Decode.field(Decode.record(v)?, "w", Decode.i32)).map_err(|e| (e.code, e.path)) == Err(("missing-field", "(Wrap)"))

# A value built in code may nest deeper than any parser takes (spec §9.8):
# `within_depth` checks the depth before the decoder recurses, as the parser
# and the writer count it, and fails at the limit instead of overflowing.
deep : U64, (Value -> Value) -> Value
deep = |n, wrap| {
	var $v = Value.arr([])
	var $i = 0
	while $i < n {
		$v = wrap($v)
		$i = $i + 1
	}
	$v
}

Nest := [Nest(List(Nest))]

decode_nest : Value -> Try(Nest, Error)
decode_nest = |v| Decode.list(v, decode_nest).map_ok(|items| Nest(items))

# Far deeper than the call stack takes: about as deep as `roc test` drops a value
# (an array 150,000 levels deep; 180,000 overflow its stack, as do 140,000 of `Some`).
expect {
	v = deep(150_000, |x| Value.arr([x]))
	Decode.within_depth(v, decode_nest).map_err(|e| (e.code, e.reason, e.path == "[0]".repeat(256))).map_ok(|_| {}) == Err(("nesting-too-deep", "nesting deeper than 256 levels", True))
}
expect Decode.within_depth(deep(100_000, |x| variant("Some", [x])), Decode.any).map_err(|e| e.path.count_utf8_bytes()).map_ok(|_| {}) == Err(256 * "(Some)[0]".count_utf8_bytes())
# At the limit and one past it, at the place the writer names: arrays, records,
# payloads, and records as a tag's only argument, which share its level (`Tag { … }`).
expect [(|x| Value.arr([x]), "[0]"), (|x| rec([("a", x)]), ".a"), (|x| variant("Some", [x]), "(Some)[0]"), (|x| variant("A", [rec([("a", x)])]), "(A).a"), (|x| variant("P", [num("1"), x]), "(P)[1]")].all(
	|(wrap, place)| {
		at_limit = deep(255, wrap)
		decoded = Decode.within_depth(wrap(at_limit), Decode.any).map_ok(|_| {})
		Decode.within_depth(at_limit, Decode.any).is_ok() and decoded == Err({ code: "nesting-too-deep", reason: "nesting deeper than 256 levels", path: place.repeat(256), detail: None })
	},
)
expect Decode.within_depth(deep(3, |x| variant("A", [rec([("pt-BR", x)])])), Decode.any).is_ok()
# Your own limits, at most `Value.max_supported_depth`.
expect {
	three = { ..Value.default_limits, max_depth: 3 }
	ok = Decode.within_limits(deep(2, |x| Value.arr([x])), decode_nest, three).is_ok()
	ok and Decode.within_limits(deep(3, |x| Value.arr([x])), decode_nest, three).map_ok(|_| {}) == Err({ code: "nesting-too-deep", reason: "nesting deeper than 3 levels", path: "[0][0][0]", detail: None })
}
expect Decode.within_limits(deep(1023, |x| Value.arr([x])), decode_nest, { ..Value.default_limits, max_depth: 1024 }).is_ok()
expect Decode.within_limits(num("1"), Decode.any, { ..Value.default_limits, max_depth: 1025 }).map_err(|e| e.code).map_ok(|_| {}) == Err("unsupported-depth")
# An empty record, array or record payload is a level, as the parser counts it
# (spec §7): a value built in code has the depth of the same value parsed.
expect {
	limits = |d| { ..Value.default_limits, max_depth: d }
	built = |v, d| Decode.within_limits(v, Decode.any, limits(d)).is_ok()
	parsed = |text, d| Value.parse_with(text, limits(d)).is_ok()
	empties = [(Value.arr([]), "[]"), (rec([]), "{}"), (variant("A", [rec([])]), "A {}"), (variant("Some", [Value.arr([])]), "Some([])"), (Value.arr([rec([])]), "[{}]")]
	empties.map(|(v, _)| (built(v, 0), built(v, 1), built(v, 2))) == [(False, True, True), (False, True, True), (False, True, True), (False, False, True), (False, False, True)]
		and empties.all(|(v, text)| [0, 1, 2].all(|d| built(v, d) == parsed(text, d)))
}
expect Decode.within_limits(Value.arr([]), Decode.any, { ..Value.default_limits, max_depth: 0 }).map_err(|e| e.path).map_ok(|_| {}) == Err("") and Decode.within_limits(num("1"), Decode.any, { ..Value.default_limits, max_depth: 0 }).is_ok()

# A value built in code may share its parts (a DAG, spec §9.8): `deep(n, twice)`
# is n + 1 arrays in memory but a tree of 2^(n + 1) − 1 values, which decoding
# visits. They are counted first, so 2^41 − 1 fail at the limit, without
# decoding anything. (At the default limit, `Value.max_nodes`, that
# takes some 1.5 seconds built with `--opt=speed`, but half a minute in `roc
# test`, so these tests take a smaller one.)
twice : Value -> Value
twice = |x| Value.arr([x, x])

## The values in nested arrays, as decoding visits them.
values_in : Value -> Try(U64, Error)
values_in = |v| Decode.list(v, values_in).map_ok(|counts| counts.fold(1, |a, b| a + b))

expect Value.max_nodes == 64 * 1024 * 1024
expect {
	e = decode_within(deep(40, twice), values_in, Value.default_limits, 100_000).map_ok(|_| {})
	e.map_err(|err| (err.code, err.reason, err.path)) == Err(("too-many-nodes", "value has more than 100000 nodes", ""))
}
expect decode_within(deep(40, twice), Decode.any, Value.default_limits, 1000).map_err(|e| e.code).map_ok(|_| {}) == Err("too-many-nodes")
# A shared part counts each time it is reached: as many values as the tree it
# stands for, and decoded as it is. 2^4 − 1 for three levels, at the limit and one under.
expect {
	tree = Value.parse("[[[[], []], [[], []]], [[[], []], [[], []]]]") ?? num("0")
	[deep(3, twice), tree].all(
		|v| decode_within(v, values_in, Value.default_limits, 15) == Ok(15) and decode_within(v, values_in, Value.default_limits, 14).map_err(|e| e.code) == Err("too-many-nodes"),
	)
		and Decode.within_depth(deep(3, twice), values_in) == Ok(15)
}
# `Tag { … }` is two values, the tag and its record, as the parser makes them.
expect {
	built = variant("A", [rec([("a", num("1"))])])
	parsed = Value.parse("A { a: 1 }") ?? num("0")
	[built, parsed].all(|v| decode_within(v, Decode.any, Value.default_limits, 3).is_ok() and decode_within(v, Decode.any, Value.default_limits, 2).map_err(|e| (e.code, e.path)).map_ok(|_| {}) == Err(("too-many-nodes", "")))
}
# At the value given, not a place in it (spec §15); in a stream, at the item.
expect decode_within(Value.arr([num("1"), rec([("pt-BR", num("2"))])]), Decode.any, Value.default_limits, 3).map_err(|e| e.path).map_ok(|_| {}) == Err("")
expect Decode.item(Value.arr([num("1"), num("2")]), 3, |v| decode_within(v, Decode.any, Value.default_limits, 2)).map_err(|e| (e.code, e.path)).map_ok(|_| {}) == Err(("too-many-nodes", "[3]"))
