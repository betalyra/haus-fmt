## Writing haus: the compact layout (spec §11: one value per line, normal
## spacing), the minimised layout (the same without spaces), the canonical
## form (§12) with hashing, equality and order, and the building blocks that
## generated encoders use.
##
##     ada = Value.rec([("name", Value.text("Ada")?)])?
##     Encode.to_str(ada)      # "{ name: \"Ada\" }"
##     Encode.minimised(ada)   # "{name:\"Ada\"}"
##
## Every `Value` is a haus value within the limits it was built or parsed
## with (spec §11, "Values built in code"), so writing one never fails.
## Encoding a native value can: it builds a `Value`, and checks it as the
## constructors do.
import Decimal
import ErrorCode
import Int
import Rules
import Secret
import StdTime
import Value

Encode := [].{

	## One value on one line. Numbers are written as their normalized
	## literal, integers always in decimal.
	to_str : Value -> Str
	to_str = |v| bytes_to_str(all_of(writer(v, Compact)))

	## One value on one line in the minimised layout (spec §11): the compact
	## layout without the whitespace between tokens, for the wire and storage.
	##
	##     person = Value.tag("Person", [Value.rec([("age", Value.num("30")?)])?])?
	##     Encode.minimised(person)   # "Person{age:30}"
	minimised : Value -> Str
	minimised = |v| bytes_to_str(all_of(writer(v, Minimised)))

	## A stream: one value per line, each followed by a comma.
	stream : List(Value) -> Str
	stream = |values| Str.join_with(values.map(|v| "${to_str(v)},\n"), "")

	## A stream in the minimised layout (spec §11): one value per line, each
	## followed by a comma, without spaces: `Person{age:30},`.
	stream_minimised : List(Value) -> Str
	stream_minimised = |values| Str.join_with(values.map(|v| "${minimised(v)},\n"), "")

	## The canonical form (spec §12): one exact text per value, the same in
	## every binding, so equal values (§2) give identical text.
	##
	##     Encode.canonical(Value.rec([("b", Value.num("1")?), ("a", Value.num("0xFF")?)])?)   # "{a:255,b:1}"
	canonical : Value -> Str
	canonical = |v| bytes_to_str(canonical_bytes(v))

	## The SHA-256 digest of the canonical form, as 64 lowercase hex digits
	## (spec §12): the same whatever the layout, comments or key order.
	hash : Value -> Str
	hash = |v| Crypto.SHA256.hash(canonical_bytes(v)).to_hex()

	## The hash of a list of values, such as a whole file (spec §12): the
	## SHA-256 digest of their canonical forms joined by `,`. A list of one
	## value hashes like the value: `hash_all([v])` is `hash(v)`. The items of
	## a stream are hashed one by one with `hash`.
	hash_all : List(Value) -> Str
	hash_all = |values| {
		var $bytes = []
		for v in values {
			$bytes = (if ($bytes.is_empty()) $bytes else $bytes.append(',')).concat(canonical_bytes(v))
		}
		Crypto.SHA256.hash($bytes).to_hex()
	}

	## Whether two values are equal (spec §2): the same canonical form.
	equals : Value, Value -> Bool
	equals = |a, b| Value.length(a) == Value.length(b) and canonical_bytes(a) == canonical_bytes(b)

	## Orders values by the bytes of their canonical forms (spec §12): a total
	## order consistent with `equals`. Not numeric order: `10` sorts before
	## `9`. To sort values: `values.sort_with(Encode.compare)`.
	compare : Value, Value -> [Before, Same, After]
	compare = |a, b| compare_bytes(canonical_bytes(a), canonical_bytes(b))

	# ── writing in pieces ───────────────────────────────────

	## How a value is written: `Compact` and `Minimised` (spec §11), or the
	## canonical form (§12), which has sorted keys.
	Layout : [Compact, Minimised, Canonical]

	## What is written of a value so far (see `writer`): the text not given
	## yet, and the containers open around the place reached, each with the
	## next of its parts.
	Writer : { out : List(U8), open : List(Open), layout : Layout }

	## The text of `v` in pieces, for a file or a connection, so that a large
	## value is never held as one text beside itself:
	##
	##     var $writer = Encode.writer(v, Minimised)
	##     while …
	##         match Encode.next($writer) {
	##             Piece(bytes, rest) => …   # write the bytes, go on with rest
	##             Done => …
	##         }
	##
	## The text of a stream is that of its values, with `,` and a line feed
	## after each.
	writer : Value, Layout -> Writer
	writer = |v, layout| {
		(out, open) = begin(v, layout)
		{ out, open, layout }
	}

	## The next piece of the text, as UTF-8: some 64 KiB, or as long as the
	## longest string in it.
	next : Writer -> [Piece(List(U8), Writer), Done]
	next = |w| {
		(written, rest) = advance(w, 65_536)
		if (written.is_empty()) Done else Piece(written, rest)
	}

	# ── errors ──────────────────────────────────────────────

	## `.extra[1]: number literal longer than 1000 characters`, or just the
	## reason at the root. Keys longer than 40 characters are cut; the
	## error's `path` has them whole.
	message : Error -> Str
	message = |e| if (e.path == "") e.reason else "${ErrorCode.shown_path(e.path)}: ${e.reason}"

	## The JSON form of an error (spec §17), on one line, with its place as
	## `$.extra[1]` (see `ErrorCode.place`):
	## `{"code":"number-too-long","message":"number literal longer than 1000 characters","path":"$.extra[1]","hint":…,"docs":…}`.
	error_json : Error -> Str
	error_json = |e| ErrorCode.json({ code: e.code, message: e.reason, at: Path(e.path) })

	# ── building blocks ─────────────────────────────────────
	#
	# What generated encoders (`encode_<name> : T, Encode.Encoder ->
	# Try(Encode.Encoded(Value), Encode.Error)`) are built from. Each checks
	# what it builds as the constructors of `Value` do (spec §7.2), at its
	# place. A container fails with `nesting-too-deep` at the depth limit
	# before its contents are encoded, so a native value nested deeper than
	# the limit (a long linked list, a deep tree) never recurses past it. The
	# length written so far goes from value to value, so a native value whose
	# parts are shared (a DAG, which Roc can't tell from a tree) fails with
	# `text-too-long` when it has written as much as the text limit allows,
	# instead of expanding without bound.

	## At the top, with the default limits: `Thread.encode_comment(c, Encode.top)`.
	top : Encoder
	top = top_with(Value.default_limits)

	## At the top, with your own limits. Secrets are refused (see `reveal_secrets`).
	top_with : Value.Limits -> Encoder
	# The length of a value counts the comma and the line break after it.
	top_with = |limits| { limits, depth: 0, payload: False, length: 2, reveal_secrets: False, levels: All }

	## `encode` (a generated `encode_<name>` or `to_json_<name>`), writing
	## every `Secret` in full (spec §15, "Encoding a secret"). Without it an
	## encoder refuses a secret, `cannot-encode` at the secret, so a secret
	## leaves the program only where the program says so:
	##
	##     Encode.value(config, App.encode_config)                          # Err: cannot-encode at .key
	##     Encode.value(config, Encode.reveal_secrets(App.encode_config))   # { key: "sk-123" }
	##     ToJson.to_str(config, Encode.reveal_secrets(App.to_json_config))
	##
	## What it gives is ordinary data: whoever prints or hashes it shows the
	## secret.
	reveal_secrets : (a, Encoder -> Try(Encoded(b), Error)) -> (a, Encoder -> Try(Encoded(b), Error))
	reveal_secrets = |encode| |x, e| encode(x, { ..e, reveal_secrets: True })

	## The value `encode` (a generated `encode_<name>`) gives for `x`, within
	## the default limits:
	##
	##     Encode.to_str(Encode.value(comment, Thread.encode_comment)?)
	value : a, (a, Encoder -> Try(Encoded(Value), Error)) -> Try(Value, Error)
	value = |x, encode| value_with(x, encode, Value.default_limits)

	## `value` with your own limits.
	value_with : a, (a, Encoder -> Try(Encoded(Value), Error)), Value.Limits -> Try(Value, Error)
	value_with = |x, encode, limits| encode(x, top_with(limits)).map_ok(|o| o.value)

	## The value `encode_shape` gives for `x`, only as many `levels` deep as a
	## rule reads (spec/rules.md §4.2: 1 for the arguments of its tag, and one
	## more for each binder in a binder), secrets included. A container that is
	## deeper has its length but not its parts, and no rule of a part is
	## checked again: so what checking a rule costs doesn't grow with what is
	## inside the value. `Decode.ruled` and `ToJson.ruled` check it.
	read_by_rule : a, U64, (a, Encoder -> Try(Encoded(Value), Error)) -> Try(Value, Error)
	read_by_rule = |x, levels, encode_shape| encode_shape(x, { ..top_with(Value.unlimited), reveal_secrets: True, levels: Only(levels) }).map_ok(|o| o.value)

	## Inside one more container (a record, an array, a payload): fails with
	## `nesting-too-deep` at the depth limit, or `unsupported-depth` if the
	## limit is more than `Value.max_supported_depth`.
	nested : Encoder -> Try(Encoder, Error)
	nested = |e| {
		supported(e.limits)?
		if e.depth >= e.limits.max_depth {
			return fail(ErrorCode.nesting_too_deep, "nesting deeper than ${e.limits.max_depth.to_str()} levels")
		}
		levels = match e.levels {
			Only(n) if n > 0 => Only(n - 1)
			other => other
		}
		Ok({ ..e, depth: e.depth + 1, payload: False, levels })
	}

	## Inside an array, or the parentheses of a tag's arguments, with `parts` parts.
	array_level : Encoder, U64 -> Try(Encoder, Error)
	array_level = |e, parts| wrote(nested(e)?, 2 + commas(parts))

	## Inside a record with `parts` fields: one more level, unless the record
	## is a tag's only argument (`Tag { … }`), whose level it shares and
	## whose parentheses its braces stand for.
	record_level : Encoder, U64 -> Try(Encoder, Error)
	record_level = |e, parts| if (e.payload) wrote({ ..e, payload: False }, commas(parts)) else array_level(e, parts)

	## Inside the only argument of the tag `name`, where a record takes no level of its own.
	payload : Str, Encoder -> Try(Encoder, Error)
	payload = |name, e| {
		check_tag(name)?
		inner = wrote(nested(e)?, name.count_utf8_bytes() + 2)?
		Ok({ ..inner, payload: True })
	}

	## `e` after `n` more characters: `text-too-long` beyond the text limit.
	wrote : Encoder, U64 -> Try(Encoder, Error)
	wrote = |e, n|
		if n > e.limits.max_text_length or e.length > e.limits.max_text_length - n {
			fail(ErrorCode.text_too_long, "a value written with more than ${e.limits.max_text_length.to_str()} characters")
		} else {
			Ok({ ..e, length: e.length + n })
		}

	## `v`, a value without parts, or one kept as it was.
	made : Value, Encoder -> Try(Encoded(Value), Error)
	made = |v, e| {
		# Its braces are the parentheses of `payload`.
		braces = match v.view() {
			Rec(_) if e.payload => 2
			_ => 0
		}
		Ok({ value: v, length: wrote(e, Value.length(v) - braces)?.length })
	}

	str : Str, Encoder -> Try(Encoded(Value), Error)
	str = |s, e| made(constructed(Value.text_with(s, e.limits))?, e)

	bytes : List(U8), Encoder -> Try(Encoded(Value), Error)
	bytes = |b, e| made(constructed(Value.bytes_with(b, e.limits))?, e)

	bool : Bool, Encoder -> Try(Encoded(Value), Error)
	bool = |b, e| made(Value.bool(b), e)

	## `Int`: an integer of any size, as its digits.
	int : Int, Encoder -> Try(Encoded(Value), Error)
	int = |n, e| number(n.to_str(), e)

	## A number literal (`Int8`…`UInt64` as `n.to_str()`), normalized as the
	## parser reads it (`Value.num`), within the number limits. A text that
	## isn't a number literal, such as a `Decimal`'s, is `cannot-encode`.
	number : Str, Encoder -> Try(Encoded(Value), Error)
	number = |text, e| match Value.num_with(text, e.limits) {
		Ok(v) => made(v, e)
		Err(err) => fail(if (err.code == ErrorCode.invalid_number) ErrorCode.cannot_encode else err.code, err.reason)
	}

	## An exact decimal, as its exact literal: `19.90`.
	decimal : Decimal, Encoder -> Try(Encoded(Value), Error)
	decimal = |d, e| number(d.to_str(), e)

	## A Float64 in its one spelling (spec §15): the fewest digits that read
	## back as the same binary64 value, laid out like JavaScript's
	## `Number.prototype.toString` without `+` in the exponent (`1e21`,
	## `1.5e-7`, `-0`). NaN and the infinities are tags (prelude).
	f64 : F64, Encoder -> Try(Encoded(Value), Error)
	f64 = |x, e|
		if x != x {
			tag("NaN", e)
		} else if x > 1.7976931348623157e308 {
			tag("Infinity", e)
		} else if x < -1.7976931348623157e308 {
			tag("NegInfinity", e)
		} else {
			# Roc's `to_str` has the digits the spec asks for: the fewest that read
			# back as the same float, the closest of them, ties to even.
			number(float_text(x.to_str()), e)
		}

	## A Float32 in its one spelling: the fewest digits that read back as the
	## same binary32 value (`0.1`, not `0.10000000149011612`), laid out as for `f64`.
	f32 : F32, Encoder -> Try(Encoded(Value), Error)
	f32 = |x, e|
		if x != x {
			tag("NaN", e)
		} else if x > 3.4028235e38 {
			tag("Infinity", e)
		} else if x < -3.4028235e38 {
			tag("NegInfinity", e)
		} else {
			number(float_text(x.to_str()), e)
		}

	## `Date("2026-11-09")`.
	date : StdTime.Date, Encoder -> Try(Encoded(Value), Error)
	date = |v, e| tagged("Date", e, |inner| str(v.to_str(), inner))

	## `Time("14:30:00")`.
	time : StdTime.Time, Encoder -> Try(Encoded(Value), Error)
	time = |v, e| tagged("Time", e, |inner| str(v.to_str(), inner))

	## `DateTime("2026-11-09T14:30:00")`.
	date_time : StdTime.DateTime, Encoder -> Try(Encoded(Value), Error)
	date_time = |v, e| tagged("DateTime", e, |inner| str(v.to_str(), inner))

	## `Instant("2026-11-09T14:30:00Z")`.
	instant : StdTime.Instant, Encoder -> Try(Encoded(Value), Error)
	instant = |v, e| tagged("Instant", e, |inner| str(v.to_str(), inner))

	## `ZonedDateTime("2026-11-09T14:30:00Z[UTC]")`.
	zoned_date_time : StdTime.ZonedDateTime, Encoder -> Try(Encoded(Value), Error)
	zoned_date_time = |v, e| tagged("ZonedDateTime", e, |inner| str(v.to_str(), inner))

	## `Duration("PT30S")`.
	duration : StdTime.Duration, Encoder -> Try(Encoded(Value), Error)
	duration = |v, e| tagged("Duration", e, |inner| str(v.to_str(), inner))

	## `YearMonth("2026-11")`.
	year_month : StdTime.YearMonth, Encoder -> Try(Encoded(Value), Error)
	year_month = |v, e| tagged("YearMonth", e, |inner| str(v.to_str(), inner))

	## `TimeZone("Europe/Lisbon")`.
	time_zone : StdTime.TimeZone, Encoder -> Try(Encoded(Value), Error)
	time_zone = |v, e| tagged("TimeZone", e, |inner| str(v.to_str(), inner))

	list : List(a), Encoder, (a, Encoder -> Try(Encoded(Value), Error)) -> Try(Encoded(Value), Error)
	list = |items, e, encode| {
		if e.levels == Only(0) {
			return Ok({ value: constructed(Value.arr_with(items.map(|_| Value.bool(True)), e.limits))?, length: e.length })
		}
		var $e = array_level(e, items.len())?
		var $out = List.with_capacity(items.len())
		for x in items {
			item = at_index(encode(x, $e), $out.len(), "")?
			$out = $out.append(item.value)
			$e = { ..$e, length: item.length }
		}
		Ok({ value: constructed(Value.arr_with($out, e.limits))?, length: $e.length })
	}

	## `Map v`: a record used as a dictionary. A key used twice is
	## `duplicate-key`, at the key, before any value is encoded.
	map : List((Str, a)), Encoder, (a, Encoder -> Try(Encoded(Value), Error)) -> Try(Encoded(Value), Error)
	map = |entries, e, encode| {
		if e.levels == Only(0) {
			return Ok({ value: constructed(Value.rec_with(entries.map(|(k, _)| (k, Value.bool(True))), e.limits))?, length: e.length })
		}
		var $e = record_level(e, entries.len())?
		unique_keys(entries.map(|(k, _)| k))?
		var $out = List.with_capacity(entries.len())
		for (k, x) in entries {
			entry = field(k, $e, |inner| encode(x, inner))?
			$out = $out.append((k, entry.value))
			$e = { ..$e, length: entry.length }
		}
		Ok({ value: constructed(Value.rec_with($out, e.limits))?, length: $e.length })
	}

	maybe : [None, Some(a)], Encoder, (a, Encoder -> Try(Encoded(Value), Error)) -> Try(Encoded(Value), Error)
	maybe = |m, e, encode| match m {
		None => tag("None", e)
		Some(x) => tagged("Some", e, |inner| encode(x, inner))
	}

	result : Try(a, x), Encoder, (a, Encoder -> Try(Encoded(Value), Error)), (x, Encoder -> Try(Encoded(Value), Error)) -> Try(Encoded(Value), Error)
	result = |r, e, ok, err| match r {
		Ok(x) => tagged("Ok", e, |inner| ok(x, inner))
		Err(x) => tagged("Err", e, |inner| err(x, inner))
	}

	## A required field: `x`, encoded with `encode` inside the record, after
	## the fields before it.
	required : a, (a, Encoder -> Try(Encoded(Value), Error)) -> [Missing, Present(Encoder -> Try(Encoded(Value), Error))]
	required = |x, encode| Present(|inner| encode(x, inner))

	## An optional field (`key?: T`): left out of the record when `Missing`.
	optional : [Missing, Present(a)], (a, Encoder -> Try(Encoded(Value), Error)) -> [Missing, Present(Encoder -> Try(Encoded(Value), Error))]
	optional = |o, encode| match o {
		Missing => Missing
		Present(x) => Present(|inner| encode(x, inner))
	}

	## A record from its fields in order, leaving out missing optional ones.
	## Each field is encoded inside the record, after the one before it:
	##
	##     Encode.record(e, [("id", Encode.required(u.id, Encode.int)), ("nick", Encode.optional(u.nick, Encode.str))])
	record : Encoder, List((Str, [Missing, Present(Encoder -> Try(Encoded(Value), Error))])) -> Try(Encoded(Value), Error)
	record = |e, fields| {
		if e.levels == Only(0) {
			return Ok({ value: Value.bool(True), length: e.length })
		}
		written = members(fields, record_level(e, present(fields))?)?
		Ok({ value: constructed(Value.rec_with(written.value, e.limits))?, length: written.length })
	}

	## The fields that are there, each encoded with the encoder after the one
	## before, from `e`, inside their record: what `record` writes, for haus
	## and for JSON (`ToJson.object`).
	members : List((Str, [Missing, Present(Encoder -> Try(Encoded(a), Error))])), Encoder -> Try(Encoded(List((Str, a))), Error)
	members = |fields, e| {
		var $e = e
		var $out = []
		for (k, f) in fields {
			match f {
				Present(encode) => {
					entry = field(k, $e, encode)?
					$out = $out.append((k, entry.value))
					$e = { ..$e, length: entry.length }
				}
				Missing => {}
			}
		}
		Ok({ value: $out, length: $e.length })
	}

	## How many of the fields are there.
	present : List((Str, [Missing, Present(a)])) -> U64
	present = |fields| fields.count_if(
		|(_, f)| match f {
			Present(_) => True
			Missing => False
		},
	)

	## A tag without payload: `None`, `Circle`.
	tag : Str, Encoder -> Try(Encoded(Value), Error)
	tag = |name, e| made(constructed(Value.tag_with(name, [], e.limits))?, e)

	## A tag with one argument, which `encode` encodes inside it: `Some(1)`.
	## An error in the argument is in the tag's first one: `(Some)[0]`.
	tagged : Str, Encoder, (Encoder -> Try(Encoded(Value), Error)) -> Try(Encoded(Value), Error)
	tagged = |name, e, encode| one_argument(name, e, encode, "(${name})[0]")

	## A record case (spec §15) whose record is a named type: `Wrap Box` is
	## `Wrap { w: 1 }`, one level for both (§7). An error in one of its
	## fields is right inside the tag: `(Wrap).w`.
	record_case : Str, Encoder, (Encoder -> Try(Encoded(Value), Error)) -> Try(Encoded(Value), Error)
	record_case = |name, e, encode| one_argument(name, e, encode, "(${name})")

	## A tag with two or more arguments, each encoded inside it after the
	## one before: `Point(1, 2)`.
	tagged_args : Str, Encoder, List(Encoder -> Try(Encoded(Value), Error)) -> Try(Encoded(Value), Error)
	tagged_args = |name, e, encoders| {
		if e.levels == Only(0) {
			return Ok({ value: Value.bool(True), length: e.length })
		}
		written = arguments(name, e, encoders)?
		Ok({ value: constructed(Value.tag_with(name, written.value, e.limits))?, length: written.length })
	}

	## The arguments of the tag `name`, each encoded after the one before: what
	## `tagged_args` writes, for haus and for JSON (`ToJson.tagged_args`).
	arguments : Str, Encoder, List(Encoder -> Try(Encoded(a), Error)) -> Try(Encoded(List(a)), Error)
	arguments = |name, e, encoders| {
		check_tag(name)?
		var $e = wrote(array_level(e, encoders.len())?, name.count_utf8_bytes())?
		var $out = []
		for encode in encoders {
			arg = at_index(encode($e), $out.len(), name)?
			$out = $out.append(arg.value)
			$e = { ..$e, length: arg.length }
		}
		Ok({ value: $out, length: $e.length })
	}

	## A tag with a record payload: `Circle { r: 1.5 }`, as `record` takes it.
	tagged_record : Str, Encoder, List((Str, [Missing, Present(Encoder -> Try(Encoded(Value), Error))])) -> Try(Encoded(Value), Error)
	tagged_record = |name, e, fields| record_case(name, e, |inner| record(inner, fields))

	## An unknown variant kept as it was (`invalid-tag` if `name` isn't a tag
	## name).
	unknown : Str, List(Value), Encoder -> Try(Encoded(Value), Error)
	unknown = |name, args, e| any(constructed(Value.tag_with(name, args, Value.unlimited))?, e)

	## `Any`: the value as it was, if it nests within the depth limit here.
	any : Value, Encoder -> Try(Encoded(Value), Error)
	any = |v, e| {
		supported(e.limits)?
		# A record that is a tag's only argument shares the tag's level.
		around = match v.view() {
			Rec(_) if e.payload => e.depth - 1
			_ => e.depth
		}
		left = if (around > e.limits.max_depth) 0 else e.limits.max_depth - around
		Value.nests_within(v, left).map_err(|err| { ..err, reason: "nesting deeper than ${e.limits.max_depth.to_str()} levels" })?
		out = made(v, e)?
		# Check numbers after the text limit bounds how many nodes `v` expands to,
		# skipping only when both number limits are unbounded (e.g. `Value.unlimited`).
		if e.limits.max_number_length < U64.highest or e.limits.max_exponent < U64.highest {
			Value.numbers_within(v, e.limits).map_err(|{ code, reason }| { code, reason, path: "" })?
		}
		Ok(out)
	}

	## `Secret a`: refused (`cannot-encode`), unless the encoder reveals
	## secrets (see `reveal_secrets`); then the value in full. An error inside
	## it is reported at the secret, saying only that it isn't a valid `what`
	## (`"Secret Any"`), with the code `invalid-secret`: never the value, nor
	## where in it, since a key of a `Map` or an `Any` in the path could reveal
	## it (spec §15). `text-too-long` is about the whole value given.
	secret : Secret(a), Str, Encoder, (a, Encoder -> Try(Encoded(b), Error)) -> Try(Encoded(b), Error)
	secret = |s, what, e, encode|
		if e.reveal_secrets {
			encode(s.expose(), e).map_err(|err| if (err.code == ErrorCode.text_too_long) err else { code: ErrorCode.invalid_secret, reason: "not a valid ${what} (the value is hidden)", path: "" })
		} else {
			fail(ErrorCode.cannot_encode, "a ${what} is written only by an encoder that reveals secrets (Encode.reveal_secrets)")
		}

	## A value of a type with a rule in the rule language (spec/rules.md):
	## `encoded` with `e` by the type's encoder without the rule
	## (`encode_shape_<name>`), then checked by the rule (`check`, a generated
	## `rule_<name>`, which runs `Rules.check`) on the value encoded. A value
	## it rejects is `cannot-encode`, at the place of the type, with the
	## rule's message and the type's id (§9.5): `the latitude is out of range
	## (the rule of @haus-fmt/geo@1#LatLng)`.
	ruled : Encoder, Try(Encoded(Value), Error), Str, (Value -> Try({}, Rules.Failure)) -> Try(Encoded(Value), Error)
	ruled = |e, encoded, type, check| {
		out = encoded?
		# The rules of the parts of a value that a rule reads were checked before.
		if e.levels == All {
			rule_holds(check(out.value), type)?
		}
		Ok(out)
	}

	## What the check of a rule gave, as an encoder's error (see `ruled`).
	rule_holds : Try({}, Rules.Failure), Str -> Try({}, Error)
	rule_holds = |checked, type| match checked {
		Ok({}) => Ok({})
		Err(Rejected(reason)) => fail(ErrorCode.cannot_encode, "${reason} (the rule of ${type})")
		Err(StepBudget) => fail(ErrorCode.step_budget, Rules.reason(StepBudget))
	}

	## `< >`: a bare tag, or any other variant kept as it was.
	any_tag : [Bare(Str), Other(Str, List(Value))], Encoder -> Try(Encoded(Value), Error)
	any_tag = |t, e| match t {
		Bare(name) => unknown(name, [], e)
		Other(name, args) => unknown(name, args, e)
	}

	## Keys are unique (spec §1): a native map might repeat one.
	unique_keys : List(Str) -> Try({}, Error)
	unique_keys = |keys| {
		var $numbered = List.with_capacity(keys.len())
		for k in keys {
			$numbered = $numbered.append((k, $numbered.len()))
		}
		match Value.first_repeated($numbered) {
			Ok((k, _)) => Err({ code: ErrorCode.duplicate_key, reason: "duplicate key '${ErrorCode.shown(k)}'", path: ErrorCode.path_key(k) })
			Err(_) => Ok({})
		}
	}

	## An error with `segment` before its path, coming out of a part. A text
	## that is too long is the whole value's: its place stays `$` (spec §15).
	within : Try(a, Error), Str -> Try(a, Error)
	within = |r, segment| r.map_err(|e| if (e.code == ErrorCode.text_too_long) e else { ..e, path: "${segment}${e.path}" })

	## What's wrong: its code (spec §17, `ErrorCode`) and reason, and where in the
	## value (`.extra[1]`, empty at the root): the same paths as `Decode.Error`.
	## An encoder checks what it builds as the constructors do (spec §11,
	## "Values built in code"): a tag that isn't a tag name is `invalid-tag`, a
	## key used twice `duplicate-key`, and a host number type's text that isn't
	## a number literal, such as a `Decimal`'s, `cannot-encode`.
	Error : { code : Str, reason : Str, path : Str }

	## Where a value is encoded (spec §7, §9.8): with `limits`, inside `depth`
	## containers (records, arrays, payloads), after `length` characters
	## written so far, counted as `Value.length` counts them. `payload`: the
	## value is a tag's only argument, so a record here is written `Tag { … }`
	## and takes no level of its own. `reveal_secrets`: secrets are written
	## in full instead of refused (`Encode.reveal_secrets`). `levels`: how many
	## levels of containers a rule reads (`Encode.read_by_rule`), else `All`.
	## Start with `Encode.top` or `Encode.top_with(limits)`.
	Encoder : { limits : Value.Limits, depth : U64, payload : Bool, length : U64, reveal_secrets : Bool, levels : [All, Only(U64)] }

	## What an encoder gives: the value it made, and the length written so
	## far, its own included, for the next value to go on from.
	Encoded(a) : { value : a, length : U64 }
}

# ── writing ──────────────────────────────────────────────────

## A container being written: its parts, and the next one to write.
Open : [Items(List(Value), U64, U8), Fields(List((Str, Value)), U64)]

## All the text left to write.
all_of : Encode.Writer -> List(U8)
all_of = |w| advance(w, U64.highest).0

canonical_bytes : Value -> List(U8)
canonical_bytes = |v| all_of(Encode.writer(v, Canonical))

## Writes at least `least` bytes, unless less is left: what it wrote, and
## the rest. Written with a list of the open containers rather than
## recursion, so a value of any depth is written.
advance : Encode.Writer, U64 -> (List(U8), Encode.Writer)
advance = |w, least| {
	layout = w.layout
	var $out = w.out
	var $open = w.open
	while $out.len() < least and !$open.is_empty() {
		top = $open.len() - 1
		(before, part, container) = match $open.last() {
			Ok(Items(items, i, close)) => (if (i == 0) [] else comma(layout), items.get(i).map_err(|_| [close]), Items(items, i + 1, close))
			Ok(Fields(fields, i)) => {
				start = if (i == 0) space(layout) else comma(layout)
				(
					match fields.get(i) {
						Ok((k, _)) => start.concat(ErrorCode.haus_key(k).to_utf8()).append(':').concat(space(layout))
						Err(_) => []
					},
					fields.get(i).map_ok(|(_, v)| v).map_err(|_| (if (fields.is_empty()) [] else space(layout)).append('}')),
					Fields(fields, i + 1),
				)
			}
			Err(_) => ([], Err([]), Items([], 0, ' '))
		}
		match part {
			Ok(v) => {
				$open = $open.set(top, container) ?? $open
				(text, inside) = begin(v, layout)
				$out = $out.concat(before).concat(text)
				$open = $open.concat(inside)
			}
			Err(close) => {
				$out = $out.concat(close)
				$open = $open.drop_last(1)
			}
		}
	}
	($out, { ..w, out: [], open: $open })
}

## The text at the start of `v`, all of it for a value without parts, and
## the container it opens, if it has parts.
begin : Value, Encode.Layout -> (List(U8), List(Open))
begin = |v, layout| match v.view() {
	Num(literal) => (literal.to_utf8(), [])
	Text(s) => (ErrorCode.haus_string(s).to_utf8(), [])
	Bytes(b) => (['x', '"'].concat(hex(b)).append('"'), [])
	Arr(items) => (['['], [Items(items, 0, ']')])
	Rec(fields) => (['{'], [Fields(ordered(fields, layout), 0)])
	Tag(name, []) => (name.to_utf8(), [])
	Tag(name, args) =>
		match args.map(Value.view) {
			[Rec(fields)] => (name.to_utf8().concat(space(layout)).append('{'), [Fields(ordered(fields, layout), 0)])
			_ => (name.to_utf8().append('('), [Items(args, 0, ')')])
		}
}

## A record's fields as the layout has them: in the canonical form sorted by
## their keys' UTF-8 bytes, which is the order of code points.
ordered : List((Str, Value)), Encode.Layout -> List((Str, Value))
ordered = |fields, layout| if (layout == Canonical) fields.sort_with(|(a, _), (b, _)| compare_bytes(a.to_utf8(), b.to_utf8())) else fields

## A space between tokens, in the compact layout.
space : Encode.Layout -> List(U8)
space = |layout| if (layout == Compact) [' '] else []

comma : Encode.Layout -> List(U8)
comma = |layout| [','].concat(space(layout))

compare_bytes : List(U8), List(U8) -> [Before, Same, After]
compare_bytes = |a, b| {
	var $i = 0
	while $i < a.len() and $i < b.len() {
		(x, y) = (a.get($i) ?? 0, b.get($i) ?? 0)
		if x != y {
			return if (x < y) Before else After
		}
		$i = $i + 1
	}
	if (a.len() < b.len()) Before else if (a.len() > b.len()) After else Same
}

hex : List(U8) -> List(U8)
hex = |bytes| {
	digit = |d| if (d < 10) '0' + d else 'a' + d - 10
	var $out = List.with_capacity(2 * bytes.len())
	for b in bytes {
		$out = $out.append(digit(b // 16)).append(digit(b % 16))
	}
	$out
}

bytes_to_str : List(U8) -> Str
bytes_to_str = |bytes| Str.from_utf8(bytes) ?? ""

# ── floats ───────────────────────────────────────────────────

## Roc's float text (`1e20`, `1e-6`, `-0`, `0.30000000000000004`) laid out as
## spec §15 says, like JavaScript's `Number.prototype.toString` without `+`
## in the exponent. Roc's `to_str` already has the right digits.
float_text : Str -> Str
float_text = |shortest| {
	(sign, magnitude) = if (shortest.starts_with("-")) ("-", shortest.drop_prefix("-")) else ("", shortest)
	(mantissa, exp) = match magnitude.split_on("e") {
		[m, e] => (m, I64.from_str(e.drop_prefix("+")) ?? 0)
		_ => (magnitude, 0)
	}
	(whole, fraction) = match mantissa.split_on(".") {
		[w, f] => (w, f)
		_ => (mantissa, "")
	}
	# The digits without the zeros around them, d₁…dₖ, and n with the value 0.d₁…dₖ × 10ⁿ.
	digits = whole.to_utf8().concat(fraction.to_utf8())
	match (digits.find_first_index(|c| c != '0'), digits.find_last_index(|c| c != '0')) {
		(Ok(first), Ok(last)) => {
			d = digits.sublist({ start: first, len: last + 1 - first })
			n = whole.count_utf8_bytes().to_i64_wrap() + exp - first.to_i64_wrap()
			"${sign}${bytes_to_str(layout_digits(d, n))}"
		}
		_ => "${sign}0"
	}
}

## The digits d₁…dₖ of the value 0.d₁…dₖ × 10ⁿ, laid out like JavaScript's
## `Number.prototype.toString`: `123000`, `1.5`, `0.000001`, `1.5e-7`.
layout_digits : List(U8), I64 -> List(U8)
layout_digits = |d, n| {
	k = d.len().to_i64_wrap()
	zeros = |count| List.repeat('0', count.to_u64_wrap())
	digits = |start, len| d.sublist({ start: start.to_u64_wrap(), len: len.to_u64_wrap() })
	if k <= n and n <= 21 {
		d.concat(zeros(n - k))
	} else if 0 < n and n <= 21 {
		digits(0, n).append('.').concat(digits(n, k - n))
	} else if -6 < n and n <= 0 {
		['0', '.'].concat(zeros(-n)).concat(d)
	} else {
		fraction = if (k > 1) ['.'].concat(digits(1, k - 1)) else []
		digits(0, 1).concat(fraction).append('e').concat((n - 1).to_str().to_utf8())
	}
}

# ── encoding ─────────────────────────────────────────────────

## A value a constructor built, or why it didn't, at the current place.
constructed : Try(Value, Value.ValueError) -> Try(Value, Encode.Error)
constructed = |built| built.map_err(|e| { code: e.code, reason: e.reason, path: "" })

fail : Str, Str -> Try(a, Encode.Error)
fail = |code, reason| Err({ code, reason, path: "" })

## The commas between `parts` parts.
commas : U64 -> U64
commas = |parts| if (parts == 0) 0 else parts - 1

## A field of a record, under its key: `encode` runs inside the record, from `e`.
field : Str, Encode.Encoder, (Encode.Encoder -> Try(Encode.Encoded(a), Encode.Error)) -> Try(Encode.Encoded(a), Encode.Error)
field = |k, e, encode| Encode.within(encode(Encode.wrote(e, Value.key_length(k) + 1)?), ErrorCode.path_key(k))

## The result of the item `i` of an array, or argument `i` of `tag`, with its
## place in the path of an error. That is made only for an error: a tag can
## be long, and it has a place for each of its arguments.
at_index : Try(a, Encode.Error), U64, Str -> Try(a, Encode.Error)
at_index = |result, i, tag| match result {
	Ok(x) => Ok(x)
	Err(_) => Encode.within(result, "${if (tag == "") "" else "(${tag})"}[${i.to_str()}]")
}

## A tag with one argument, which `encode` encodes inside it, at `place`.
one_argument : Str, Encode.Encoder, (Encode.Encoder -> Try(Encode.Encoded(Value), Encode.Error)), Str -> Try(Encode.Encoded(Value), Encode.Error)
one_argument = |name, e, encode, place| {
	if e.levels == Only(0) {
		return Ok({ value: Value.bool(True), length: e.length })
	}
	arg = Encode.within(encode(Encode.payload(name, e)?), place)?
	Ok({ value: constructed(Value.tag_with(name, [arg.value], e.limits))?, length: arg.length })
}

## A tag name, checked before its arguments are encoded.
check_tag : Str -> Try({}, Encode.Error)
check_tag = |name| {
	_ = constructed(Value.tag_with(name, [], Value.unlimited))?
	Ok({})
}

## Whether this binding supports `limits` (spec §7).
supported : Value.Limits -> Try({}, Encode.Error)
supported = |limits| Value.check_limits(limits).map_err(|reason| { code: ErrorCode.unsupported_depth, reason, path: "" })

# ── tests ────────────────────────────────────────────────────

# Values built in code, for the tests: the constructors' value, or a tag
# that says which one failed.
num : Str -> Value
num = |literal| Value.num_with(literal, Value.unlimited) ?? failed("NotANumber")

text : Str -> Value
text = |s| Value.text(s) ?? failed("TooLong")

arr : List(Value) -> Value
arr = |items| Value.arr_with(items, Value.unlimited) ?? failed("NotAnArray")

rec : List((Str, Value)) -> Value
rec = |fields| Value.rec_with(fields, Value.unlimited) ?? failed("NotARecord")

variant : Str, List(Value) -> Value
variant = |name, args| Value.tag_with(name, args, Value.unlimited) ?? failed("NotATag")

failed : Str -> Value
failed = |what| Value.tag(what, []) ?? Value.bool(False)

bytes_of : List(U8) -> Value
bytes_of = |b| Value.bytes(b) ?? failed("TooLong")

expect Encode.to_str(rec([("name", text("Ada")), ("pt-BR", num("1"))])) == "{ name: \"Ada\", \"pt-BR\": 1 }"
expect Encode.to_str(variant("Shipped", [rec([("tracking", text("DE-4711"))])])) == "Shipped { tracking: \"DE-4711\" }"
expect Encode.to_str(variant("Money", [num("44.40"), variant("EUR", [])])) == "Money(44.40, EUR)"
expect Encode.to_str(arr([bytes_of([0x0b, 0xff]), rec([]), arr([]), variant("A", [rec([])]), variant("P", [rec([]), arr([num("1")])])])) == "[x\"0bff\", {}, [], A {}, P({}, [1])]"
expect Encode.to_str(text("a\"b\\\n\u(202E)")) == "\"a\\\"b\\\\\\n\\u{202E}\""
expect Encode.stream([variant("A", []), num("1")]) == "A,\n1,\n" and Encode.stream([]) == ""
expect Int.from_str("340282366920938463463374607431768211457").map_ok(|n| written(n, Encode.int)) == Ok(Ok("340282366920938463463374607431768211457"))
expect written({ a: 1.I32, b: Missing }, |r, e| Encode.record(e, [("a", Present(|inner| Encode.number(r.a.to_str(), inner))), ("b", Encode.optional(r.b, Encode.str))])) == Ok("{ a: 1 }")
expect written({ a: "x", b: Present("y") }, |r, e| Encode.record(e, [("a", Encode.required(r.a, Encode.str)), ("b", Encode.optional(r.b, Encode.str))])) == Ok("{ a: \"x\", b: \"y\" }")
expect Encode.to_str(text("\u(1B)\u(7F)\u(85)")) == "\"\\u{1B}\\u{7F}\\u{85}\""
# U+2028 and U+2029 are escaped too, so a line never ends inside a string (spec §11).
expect Encode.to_str(text("a\u(2028)b\u(2029)\u(2027)\u(202F)")) == "\"a\\u{2028}b\\u{2029}\u(2027)\u(202F)\""

## `x` encoded with `encode` and written.
written : a, (a, Encode.Encoder -> Try(Encode.Encoded(Value), Encode.Error)) -> Try(Str, Encode.Error)
written = |x, encode| Ok(Encode.to_str(Encode.value(x, encode)?))

# The minimised layout (spec §11): compact without the whitespace between tokens.
person : Str, Str, Str -> Value
person = |name, age, kind| variant("Person", [rec([("name", text(name)), ("age", num(age)), ("type", variant(kind, []))])])

expect Encode.minimised(person("John Doe", "30", "Engineer")) == "Person{name:\"John Doe\",age:30,type:Engineer}"
expect Encode.stream_minimised([person("John Doe", "30", "Engineer"), person("Jane Smith", "28", "Designer")]) == "Person{name:\"John Doe\",age:30,type:Engineer},\nPerson{name:\"Jane Smith\",age:28,type:Designer},\n"
expect Encode.minimised(arr([num("1"), variant("Pair", [num("1E5"), text("a b")]), rec([]), arr([]), bytes_of([0x0b, 0xff]), variant("None", [])])) == "[1,Pair(1e5,\"a b\"),{},[],x\"0bff\",None]"
expect Encode.minimised(rec([("pt-BR", rec([("a", arr([num("1"), num("2")]))])), ("b", variant("Circle", [rec([("r", num("1"))])]))])) == "{\"pt-BR\":{a:[1,2]},b:Circle{r:1}}"
# Strings as in compact: never across lines.
expect Encode.minimised(text("two\nlines\t\u(2028)\u(202E)")) == "\"two\\nlines\\t\\u{2028}\\u{202E}\""

# Minimised and compact differ only in spaces, both parse back to the value,
# and the minimised text and the canonical form have the length of the value.
expect {
	texts = ["Order { id: 0xFF, lines: [Line(1, \"A 1\"), Line(2, \"B\")], note: \"\"\"\n  a\n  b\n  \"\"\", \"x-y\": {}, e: [] }", "Some(Circle { r: 1.50 })", "[x\"00 ff\", -0x0, 1_000]", "${"[".repeat(256)}${"]".repeat(256)}", "0x${"f".repeat(829)}", "-0x${"F".repeat(829)}", "1e6144", "-0", "A { a: [1, B(2)] }"]
	characters = |s| s.to_utf8().count_if(|c| c < 0x80 or c >= 0xC0)
	texts.all(
		|t| match Value.parse(t) {
			Ok(v) =>
				[Encode.minimised(v), Encode.to_str(v), Encode.canonical(v)].all(|w| Value.parse(w).map_ok(Encode.canonical) == Ok(Encode.canonical(v)))
					and characters(Encode.minimised(v)) == Value.length(v)
					and characters(Encode.canonical(v)) == Value.length(v)
			Err(_) => False
		},
	)
}
# The pieces of a text are the text (spec §7.1), about 64 KiB each.
expect {
	v = arr(List.repeat(rec([("b", text("é".repeat(9))), ("a", variant("P", [num("1"), arr([])]))]), 5000))
	pieces = |layout| {
		var $writer = Encode.writer(v, layout)
		var $pieces = []
		while $pieces.len() < 100 {
			match Encode.next($writer) {
				Done => return $pieces
				Piece(bytes, rest) => {
					$pieces = $pieces.append(bytes)
					$writer = rest
				}
			}
		}
		$pieces
	}
	[(Compact, Encode.to_str(v)), (Minimised, Encode.minimised(v)), (Canonical, Encode.canonical(v))].all(
		|(layout, whole)| pieces(layout).join() == whole.to_utf8() and pieces(layout).len() > 2 and pieces(layout).all(|p| p.len() < 66_000),
	)
}
expect match Encode.next(Encode.writer(num("1"), Compact)) {
	Piece(['1'], rest) =>
		match Encode.next(rest) {
			Done => True
			_ => False
		}
	_ => False
}

# Floats in their one spelling (spec §15).
expect [1.0, 100.0, 123000.0, 1.5, 12.25, 0.1, 0.000001, 1e-7, 1.5e-7, 1e20, 1e21, -1.5, 0.30000000000000004, 5e-324, 1.7976931348623157e308].map(|x| written(x, Encode.f64) ?? "") == ["1", "100", "123000", "1.5", "12.25", "0.1", "0.000001", "1e-7", "1.5e-7", "100000000000000000000", "1e21", "-1.5", "0.30000000000000004", "5e-324", "1.7976931348623157e308"]
expect [0.0, -0.0, 0.0 / 0.0, 1.0 / 0.0, -1.0 / 0.0].map(|x| written(x, Encode.f64) ?? "") == ["0", "-0", "NaN", "Infinity", "NegInfinity"]
expect [0.1.F32, 16777216.0, 1.0000001, 3.4028235e38, 1e21, -0.0].map(|x| written(x, Encode.f32) ?? "") == ["0.1", "16777216", "1.0000001", "3.4028235e38", "1e21", "-0"]
# Exactly half way between the two closest shortest candidates: the even one, like JavaScript.
expect [1690060720831323.25, -1690060720831323.25].map(|x| written(x, Encode.f64) ?? "") == ["1690060720831323.2", "-1690060720831323.2"]
expect [2097152.25.F32, 2097152.75, 1048576.125, 4498.53125].map(|x| written(x, Encode.f32) ?? "") == ["2097152.2", "2097152.8", "1048576.1", "4498.5312"]

# The canonical form (spec §12): the same cases as the TypeScript and Rust bindings.
parsed : Str -> Value
parsed = |src| Value.parse(src) ?? failed("NotOneValue")

canonical_of : Str -> Str
canonical_of = |src| Encode.canonical(parsed(src))

equal_texts : Str, Str -> Bool
equal_texts = |a, b| Encode.equals(parsed(a), parsed(b))

expect canonical_of("Order { total: 19.90, id: 0xFF, \"x-y\": 1e+5, p: Point(1, 2) }") == "Order{id:255,p:Point(1,2),total:19.90,\"x-y\":1e5}"
expect canonical_of("{ b: [1_000, 0b11], /* c */ a: Tag({ x: x\"0B 34\" }) }") == "{a:Tag{x:x\"0b34\"},b:[1000,3]}"
expect equal_texts("{ b: [1_000, 0b11], /* c */ a: Tag({ x: x\"0B 34\" }) }", "{a:Tag{x:x\"0b34\"},b:[1000,3]}")
expect !equal_texts("1.0", "1") and !equal_texts("{}", "{ x: None }") and !equal_texts("-0", "0")
expect !equal_texts("\"caf\\u{E9}\"", "\"cafe\\u{301}\"") and !equal_texts("-0x0", "0")
# `-0x0` is `-0` (spec §2): equal, the same canonical form and hash.
expect equal_texts("-0x0", "-0") and equal_texts("-0b0", "-0") and canonical_of("[-0x0, -0b0, 0x0]") == "[-0,-0,0]"
# U+2028 and U+2029 are escaped (spec §12), as some software splits lines at them; their neighbours are not.
expect canonical_of("\"a\\u{2028}b\\u{2029}\\u{2027}\\u{202F}\"") == "\"a\\u{2028}b\\u{2029}\u(2027)\u(202F)\""
expect canonical_of("{ \"\\u{2028}\": 1 }") == "{\"\\u{2028}\":1}"
expect canonical_of("\"tab\\tquote\\\" \\u{41} \\u{1b} \\u{202e} café 😀\"") == "\"tab\\tquote\\\" A \\u{1B} \\u{202E} café 😀\""
expect canonical_of("\"\"\"\n  two\n  lines\n  \"\"\"") == "\"two\\nlines\""
expect canonical_of("{ \"😀\": 1, \"\u(FFFD)\": 2, a: 3, \"Z\": 4 }") == "{\"Z\":4,a:3,\"\u(FFFD)\":2,\"😀\":1}"
expect canonical_of("[None, Some(1), Circle({ r: 1 }), Pair({ a: 1 }, 2)]") == "[None,Some(1),Circle{r:1},Pair({a:1},2)]"
# Always decimal: the longest hex literal (829 digits) is 999 decimal digits.
expect {
	form = canonical_of("0x${"f".repeat(829)}")
	form.starts_with("16423496480701302824") and form.ends_with("5554113535") and form.count_utf8_bytes() == 999 and canonical_of("-0x${"f".repeat(829)}") == "-${form}"
}
expect match Value.parse_all("9, 10, [], \"😀\", { b: 1, a: 2 }, Some(1), -1") {
	Ok(vs) => vs.sort_with(Encode.compare).map(Encode.canonical) == ["\"😀\"", "-1", "10", "9", "Some(1)", "[]", "{a:2,b:1}"]
	_ => False
}
expect Encode.compare(parsed("{ b: 1, a: 2 }"), parsed("{ a: 2, b: 1 }")) == Same and Encode.compare(parsed("1.0"), parsed("1")) == After
# Hashing (spec §12): SHA-256 of the canonical form; a list joins the forms with `,`.
expect Encode.hash(parsed("{ a: 1 }")) == "f09a9231c12685ac5f0b6f0b06c9154f13dc3a5b3548db5142c19bde1383f261"
expect Encode.hash_all([]) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
# A value built in code is a haus value (spec §11), its numbers normalized when
# built, so equal values hash alike.
expect Encode.canonical(num("1e+05")) == "1e5" and Encode.canonical(num("0xFF")) == "255" and Encode.canonical(num("1_000")) == "1000"
expect Encode.hash(num("1E+05")) == Encode.hash(num("1e5"))
expect Encode.canonical(num("1e9999999999999999999")) == "1e9999999999999999999" and Encode.canonical(variant("Point", [num("1E+05"), num("0xFF")])) == "Point(1e5,255)"
expect Encode.canonical(rec([("b", num("1E+05")), ("a", variant("Some", [rec([("z", bytes_of([0xAB])), ("pt-BR", arr([]))])]))])) == "{a:Some{\"pt-BR\":[],z:x\"ab\"},b:1e5}"
expect Encode.equals(rec([("a", num("0x10")), ("b", Value.bool(True))]), rec([("b", Value.bool(True)), ("a", num("16"))]))
expect match (Value.parse_all("{ b: 1, a: 0x2 }, \"x\", [None]"), Value.parse_all("{a:2,b:1},\"x\",[None]")) {
	(Ok(vs), Ok(same)) => {
		joined = Crypto.SHA256.hash("{a:2,b:1},\"x\",[None]".to_utf8()).to_hex()
		one = vs.take_first(1)
		Encode.hash_all(vs) == joined and Encode.hash_all(same) == joined and Encode.hash_all(one) == Encode.hash_all(same.take_first(1)) and one.map(Encode.hash) == [Encode.hash_all(one)]
	}
	_ => False
}

# Encoders build values as the constructors do (spec §11): a tag that isn't a tag
# name, a key used twice, and a number type's text that isn't a number literal fail.
expect Encode.value({}, |_, e| Encode.tag("lower", e)).map_ok(|_| {}) == Err({ code: "invalid-tag", reason: "invalid tag 'lower': a tag is A to Z, then letters, digits and _", path: "" })
expect Encode.value([text("a")], |args, e| Encode.unknown("Hexagon", args, e)).map_ok(Encode.canonical) == Ok("Hexagon(\"a\")")
expect Encode.value([], |args, e| Encode.unknown("hexagon", args, e)).map_err(|e| e.code).map_ok(|_| {}) == Err("invalid-tag") and Encode.value(Bare("x"), Encode.any_tag).map_err(|e| e.code).map_ok(|_| {}) == Err("invalid-tag")
expect Encode.value(Some(1.I32), |m, e| Encode.maybe(m, e, |_, e1| Encode.tag("no", e1))).map_err(|e| (e.code, e.path)).map_ok(|_| {}) == Err(("invalid-tag", "(Some)[0]"))
expect Encode.value("19.9O", Encode.number).map_err(|e| (e.code, e.reason)).map_ok(|_| {}) == Err(("cannot-encode", "invalid number '19.9O': not a number literal"))
expect Encode.value({}, |_, e| Encode.record(e, [("a", Encode.required("x", Encode.str)), ("a", Encode.required("y", Encode.str))])).map_err(|e| (e.code, e.reason)).map_ok(|_| {}) == Err(("duplicate-key", "duplicate key 'a'"))
expect Encode.value([("a", 1.I32), ("a", 2)], |m, e| Encode.map(m, e, whole)).map_err(|e| (e.code, e.path)).map_ok(|_| {}) == Err(("duplicate-key", ".a"))
expect Encode.value(["1", "1e7000"], |l, e| Encode.list(l, e, Encode.number)).map_ok(|_| {}).map_err(Encode.error_json) == Err("{\"code\":\"exponent-too-large\",\"message\":\"exponent larger than 6144\",\"path\":\"$[1]\",\"hint\":\"${ErrorCode.hint("exponent-too-large")}\",\"docs\":\"https://haus-fmt.org/docs/errors#exponent-too-large\"}")
# A long key is cut in the message, and whole in the path (spec §15).
expect {
	long = "a".repeat(50)
	match Encode.value([(long, "x")], |m, e| Encode.map(m, e, Encode.number)) {
		Err(e) => e.path == ".${long}" and Encode.message(e) == ".${"a".repeat(39)}…: invalid number 'x': not a number literal"
		Ok(_) => False
	}
}

whole : I32, Encode.Encoder -> Try(Encode.Encoded(Value), Encode.Error)
whole = |n, e| Encode.number(n.to_str(), e)

at_depth : U64 -> Value.Limits
at_depth = |d| { ..Value.default_limits, max_depth: d }

# An empty record, array or record payload is a level (spec §7).
expect {
	code = |encode, d| Encode.value_with({}, encode, at_depth(d)).map_ok(|_| {}).map_err(|e| e.code)
	deep = Err("nesting-too-deep")
	code(|_, e| Encode.list([], e, whole), 0) == deep
		and code(|_, e| Encode.record(e, []), 0) == deep
		and code(|_, e| Encode.tagged_record("A", e, []), 0) == deep
		and code(|_, e| Encode.tagged_record("A", e, []), 1) == Ok({})
		and code(|_, e| Encode.map([], e, whole), 0) == deep
		and code(|_, e| Encode.list([1], e, whole), 2000) == Err("unsupported-depth")
}

# Encoding native values (spec §9.8): checked as each value is encoded.
Login : { user : Str, creds : Secret(List((Str, Value))) }

encode_login : Login, Encode.Encoder -> Try(Encode.Encoded(Value), Encode.Error)
encode_login = |l, e| Encode.record(e, [("user", Encode.required(l.user, Encode.str)), ("creds", Present(|inner| Encode.secret(l.creds, "Secret (Map Any)", inner, |m, e1| Encode.map(m, e1, Encode.any))))])

login : Value -> Login
login = |v| { user: "ada", creds: Secret.new([("ok", text("fine")), ("alice-pw", v)]) }

nested_in : U64, Value, (Value -> Value) -> Value
nested_in = |n, inner, wrap| {
	var $v = inner
	var $i = 0
	while $i < n {
		$v = wrap($v)
		$i = $i + 1
	}
	$v
}

in_arrays : U64 -> Value
in_arrays = |n| nested_in(n, num("1"), |v| arr([v]))

# An error inside a Secret is at the secret, and says nothing of the value: not the
# map key, not where in the Any (spec §15), whatever went wrong in it.
expect {
	shown = Encode.value_with(login(in_arrays(5)), Encode.reveal_secrets(encode_login), at_depth(4)).map_ok(|_| {})
	twice = { user: "ada", creds: Secret.new([("alice-pw", num("1")), ("alice-pw", num("2"))]) }
	hidden = Err({ code: "invalid-secret", reason: "not a valid Secret (Map Any) (the value is hidden)", path: ".creds" })
	shown == hidden and Encode.value(twice, Encode.reveal_secrets(encode_login)).map_ok(|_| {}) == hidden
}
expect Encode.value(login(num("1")), Encode.reveal_secrets(encode_login)).map_ok(Encode.canonical) == Ok("{creds:{\"alice-pw\":1,ok:\"fine\"},user:\"ada\"}")
# Without `reveal_secrets` a secret is refused, at the secret, whatever it holds (spec §15).
expect Encode.value(login(num("1")), encode_login).map_ok(|_| {}) == Err({ code: "cannot-encode", reason: "a Secret (Map Any) is written only by an encoder that reveals secrets (Encode.reveal_secrets)", path: ".creds" })
expect Encode.value(Some(login(num("1"))), |m, e| Encode.maybe(m, e, encode_login)).map_ok(|_| {}).map_err(|e| (e.code, e.path)) == Err(("cannot-encode", "(Some)[0].creds"))
# Revealing reaches the encoder it wraps, and no other.
expect {
	both = |(a, b), e| Encode.tagged_args("Pair", e, [|inner| encode_login(a, inner), |inner| Encode.reveal_secrets(encode_login)(b, inner)])
	Encode.value((login(num("1")), login(num("2"))), both).map_ok(|_| {}).map_err(|e| (e.code, e.path)) == Err(("cannot-encode", "(Pair)[0].creds"))
}
# A tag's argument is its first one, a record too (`Ok a` with a record for
# `a`); the fields of a record case are right inside the tag (spec §15).
expect {
	one = |e| Encode.record(e, [("w", Encode.required("1e7000", Encode.number))])
	path = |r| r.map_ok(|_| {}).map_err(|e| e.path)
	path(Encode.tagged("Ok", Encode.top, one)) == Err("(Ok)[0].w")
		and path(Encode.record_case("Wrap", Encode.top, one)) == Err("(Wrap).w")
		and path(Encode.tagged_record("Wrap", Encode.top, [("w", Encode.required("1e7000", Encode.number))])) == Err("(Wrap).w")
}
# An `Any` nests within the depth limit where it is, `Tag { … }` one level.
expect {
	in_list = |v, e| Encode.list([v], e, Encode.any)
	code = |v, encode, d| Encode.value_with(v, encode, at_depth(d)).map_ok(|_| {}).map_err(|e| (e.code, e.reason, e.path))
	wrap = |v, e| Encode.record_case("A", e, |inner| Encode.any(v, inner))
	code(in_arrays(2), in_list, 3) == Ok({}) and code(in_arrays(3), in_list, 3) == Err(("nesting-too-deep", "nesting deeper than 3 levels", "[0][0][0]"))
		and code(rec([("a", arr([]))]), wrap, 2) == Ok({}) and code(rec([("a", arr([]))]), wrap, 1) == Err(("nesting-too-deep", "nesting deeper than 1 levels", "(A).a"))
		and code(num("1"), in_list, 1025).map_err(|(c, _, _)| c) == Err("unsupported-depth")
}

# A native value wrapped far deeper than any limit: the encoder stops at the
# limit, without recursing on. (Encoding all of a chain of 150,000 links, then
# checking the depth, overflows the stack of `roc test`; Roc can't drop a
# chain of 250,000, so 200,000 it is.)
Chain := [End, Link(Chain)]

encode_chain : Chain, Encode.Encoder -> Try(Encode.Encoded(Value), Encode.Error)
encode_chain = |c, e| match c {
	End => Encode.tag("End", e)
	Link(next) => Encode.tagged("Link", e, |inner| encode_chain(next, inner))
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

expect {
	deep = Encode.value(chain(200_000), encode_chain)
	deep.map_err(|e| (e.code, e.reason, e.path.count_utf8_bytes())).map_ok(|_| {}) == Err(("nesting-too-deep", "nesting deeper than 256 levels", 256 * "(Link)[0]".count_utf8_bytes()))
}
expect [0, 1, 3, 256, 1024].all(|d| Encode.value_with(chain(d), encode_chain, at_depth(d)).is_ok() and Encode.value_with(chain(d + 1), encode_chain, at_depth(d)).is_err())

# A native value whose parts are shared (a DAG): each level holds the level
# below twice, so `levels` levels are 2^levels times as long when written out.
Dag := [Leaf, Two(Dag, Dag)]

encode_dag : Dag, Encode.Encoder -> Try(Encode.Encoded(Value), Encode.Error)
encode_dag = |d, e| match d {
	Leaf => Encode.list([], e, encode_dag)
	Two(a, b) => Encode.list([a, b], e, encode_dag)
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

at_most : U64 -> Value.Limits
at_most = |n| { ..Value.default_limits, max_text_length: n }

# It stops when as much is written as the limit allows, at the value given.
expect Encode.value_with(dag(40), encode_dag, at_most(10_000)).map_ok(|_| {}) == Err({ code: "text-too-long", reason: "a value written with more than 10000 characters", path: "" })

# A DAG Value built with `Value.unlimited` fails `text-too-long` in `Encode.any`
# before `numbers_within` walks it, and an unlimited number still checks default limits.
expect {
	var $v = Value.arr_with([], Value.unlimited) ?? Value.bool(Bool.False)
	var $i = 0
	while $i < 60 {
		$v = Value.arr_with([$v, $v], Value.unlimited) ?? $v
		$i = $i + 1
	}
	stricter = { ..Value.default_limits, max_number_length: 10 }
	big_num = Value.num_with("1".repeat(1001), Value.unlimited) ?? Value.bool(Bool.False)
	Encode.value_with($v, Encode.any, stricter).map_ok(|_| {}).map_err(|e| e.code) == Err("text-too-long")
		and Encode.value(big_num, Encode.any).map_ok(|_| {}).map_err(|e| e.code) == Err("number-too-long")
}

# The length counted while encoding is that of the value (spec §7.2), exactly.
expect {
	exact = |x, encode| match Encode.value(x, encode) {
		Ok(v) => {
			n = Value.length(v) + 2
			Encode.value_with(x, encode, at_most(n)).is_ok()
				and encode(x, Encode.top).map_ok(|o| o.length) == Ok(n)
				and Encode.value_with(x, encode, at_most(n - 1)).map_ok(|_| {}).map_err(|e| (e.code, e.path)) == Err(("text-too-long", ""))
		}
		Err(_) => False
	}
	two = |e| Encode.record(e, [("a", Encode.required("é\n", Encode.str)), ("B", Encode.optional(Missing, Encode.str)), ("C", Encode.required([1], |l, e1| Encode.list(l, e1, whole)))])
	exact(dag(5), encode_dag)
		and exact([("k", 1), ("K", 22)], |m, e| Encode.map(m, e, whole))
		and exact({}, |_, e| two(e))
		and exact({}, |_, e| Encode.record_case("Wrap", e, two))
		and exact({}, |_, e| Encode.tagged("Some", e, two))
		and exact({}, |_, e| Encode.tagged("Some", e, |e1| Encode.str("x", e1)))
		and exact({}, |_, e| Encode.tagged_args("Pair", e, [two, |e1| Encode.bytes([1, 2], e1)]))
		and exact(rec([("a", num("1"))]), |v, e| Encode.tagged("Some", e, |e1| Encode.any(v, e1)))
		and exact([text("a"), rec([])], |args, e| Encode.unknown("U", args, e))
		and exact(Some(2.5), |m, e| Encode.maybe(m, e, Encode.f64))
}
# An error of length inside a secret is the whole value's too.
expect Encode.value_with(login(text("x".repeat(100))), Encode.reveal_secrets(encode_login), at_most(50)).map_ok(|_| {}).map_err(|e| (e.code, e.path)) == Err(("text-too-long", ""))

# What a rule reads of a value: so many levels, and the lengths of what is in the last one.
expect {
	encode = |_, e| Encode.tagged_args(
		"T",
		e,
		[
			|e1| Encode.str("a", e1),
			|e1| Encode.list([dag(9), dag(9)], e1, encode_dag),
			|e1| Encode.map([("k", dag(9))], e1, encode_dag),
			|e1| Encode.tagged("U", e1, |e2| Encode.tagged("V", e2, |e3| Encode.str("b", e3))),
			|e1| Encode.secret(Secret.new("s"), "Secret String", e1, Encode.str),
			|e1| Encode.ruled(e1, Encode.tag("Bad", e1), "m#Bad", |_| Err(Rejected("no"))),
		],
	)
	read = |levels| Encode.read_by_rule({}, levels, encode).map_ok(Encode.canonical)
	read(1) == Ok("T(\"a\",[True,True],{k:True},True,\"s\",Bad)") and read(2) == Ok("T(\"a\",[[True,True],[True,True]],{k:[True,True]},U(True),\"s\",Bad)")
}
expect Encode.value({}, |_, e| Encode.ruled(e, Encode.tag("Bad", e), "m#Bad", |_| Err(Rejected("no")))).map_ok(|_| {}) == Err({ code: "cannot-encode", reason: "no (the rule of m#Bad)", path: "" })
