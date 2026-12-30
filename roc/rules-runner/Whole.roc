## Whole values (test-suite/rules/formats.md, Appendix A, `=TYPE` lines): a value of any
## type of the rules file, decoded as a schema binding decodes it (core §15),
## with the default limits and no codecs: the shape, the parts' rules inside
## out, then the type's own rule (§9.1).
##
## Generated modules do this for their own types; the runner has a file's
## types as data instead (written by the Rust helper rule_compile, see
## main.roc). `schema` prepares them once: aliases followed to what they
## stand for, fields and cases sorted, so that decoding a value takes work
## for the value and not for the schema (core §15, "The cost of decoding").
## Then it walks them with the building blocks that generated decoders use
## (`Decode.str`, `Decode.arg`, …), which give the same codes and places.
import haus.Decode
import haus.Encode
import haus.ErrorCode
import haus.Rules
import haus.Value

Whole := [].{

	## A file's types as resolved: its program, its definitions by name
	## (their instances' indexes), and each named type.
	Schema : { program : Rules.Program, named : Decode.Fields(U64), instances : List(Instance) }

	## A named type: its id, the index of its rule, its type, and the first
	## of the types it is a name of that has a rule or a body of its own.
	Instance : { id : Str, rule : [None, Some(U64)], type : Type, stands_for : U64 }

	## A type: a built-in one by its name, or one of the others.
	Type := [
		Builtin(Str),
		Time(Str),
		Array(Type),
		Map(Type),
		Maybe(Type),
		Secret(Type),
		Record(RecordType),
		Variant({ open : Bool, cases : Decode.Fields({ index : U64, payload : Payload }), tags : List(Str) }),
		Named(U64),
	]

	## A record type: its fields in order, each with how many required fields
	## come before it, and the place of each by its key.
	RecordType : { closed : Bool, fields : List({ key : Str, optional : Bool, type : Type, before : U64 }), places : Decode.Fields(U64), required : U64 }

	## What a case takes: a record case is `RecordCase` with its record
	## written in place, `NamedCase` where the record is a named type.
	Payload : [NoPayload, Args(List(Type)), RecordCase(RecordType), NamedCase(Type)]

	## The types as rule_compile writes them (`Resolved`), prepared.
	schema : { program : Rules.Program, named : List((Str, U64)), instances : List({ id : Str, rule : [None, Some(U64)], body : Value }) } -> Schema
	schema = |{ program, named: names, instances }| {
		types = instances.map(|i| type_of(i.body))
		# A name without a rule of its own stands for what it names. Those on
		# the way to it are settled together, so a long chain is followed once.
		next = instances.map_with_index(
			|i, at| match (i.rule, types.get(at)) {
				(None, Ok(Type.Named(to))) => to
				_ => at
			},
		)
		var $stands_for = List.repeat(Err(Open), next.len())
		var $i = 0
		while $i < next.len() {
			var $way = []
			var $at = $i
			while ($stands_for.get($at) ?? Ok(0)).is_err() and next.get($at) != Ok($at) and $way.len() < next.len() {
				$way = $way.append($at)
				$at = next.get($at) ?? $at
			}
			end = ($stands_for.get($at) ?? Ok($at)) ?? $at
			$stands_for = $way.append($at).fold($stands_for, |all, at| all.set(at, Ok(end)) ?? all)
			$i = $i + 1
		}
		{
			program,
			named: Decode.fields_of(names),
			instances: instances.map_with_index(|i, at| { id: i.id, rule: i.rule, type: types.get(at) ?? Type.Builtin("Any"), stands_for: ($stands_for.get(at) ?? Ok(at)) ?? at }),
		}
	}

	## The line of the batch format for the haus text `text` decoded as the
	## type `name`: `ok`, `no HEX` (its own rule rejects it), `at PATH HEX`
	## (a part's rule does) or `err CODE`.
	decode : Schema, Str, Str -> Str
	decode = |types, name, text| {
		index = match Decode.find(types.named, name) {
			Ok(i) => i
			Err(_) => return "no ${hex("not a type of these rules")}"
		}
		value = match Value.parse_all(text) {
			Ok([v]) => v
			Ok(_) => return "err ${ErrorCode.not_one_value}"
			Err(e) => return "err ${e.code}"
		}
		own = types.instances.get(index).map_ok(|i| i.id) ?? ""
		match named(types, index, value) {
			Ok(_) => "ok"
			Err(e) if e.code == ErrorCode.rule_rejected =>
				match (e.path, e.detail) {
					("", Rule({ type })) if type == own => "no ${hex(e.reason)}"
					_ => "at ${ErrorCode.place(e.path)} ${hex(e.reason)}"
				}
			Err(e) => "err ${e.code}"
		}
	}

	## Lowercase hex of the UTF-8 bytes of `s`.
	hex : Str -> Str
	hex = |s| {
		digit = |d| if (d < 10) '0' + d else 'a' + d - 10
		Str.from_utf8(s.to_utf8().fold([], |out, b| out.append(digit(b // 16)).append(digit(b % 16)))) ?? ""
	}
}

# ── the types ────────────────────────────────────────────────

## A type as rule_compile writes it.
type_of : Value -> Whole.Type
type_of = |ty| match ty.view() {
	Tag("Time", [name]) => Whole.Type.Time(text_of(name))
	Tag("Array", [t]) => Whole.Type.Array(type_of(t))
	Tag("Map", [t]) => Whole.Type.Map(type_of(t))
	Tag("Maybe", [t]) => Whole.Type.Maybe(type_of(t))
	Tag("Secret", [t]) => Whole.Type.Secret(type_of(t))
	Tag("Record", [closed, fields]) => Whole.Type.Record(record_type(closed, fields))
	Tag("Variant", [open, cases]) => {
		listed = items(cases).map_with_index(
			|c, index| match c.view() {
				Tag("Case", [t, p]) => (text_of(t), { index, payload: payload_of(p) })
				_ => ("", { index, payload: NoPayload })
			},
		)
		Whole.Type.Variant({ open: is_true(open), cases: Decode.fields_of(listed), tags: listed.map(|(t, _)| t) })
	}
	Tag("Ref", [n]) =>
		match n.view() {
			Num(digits) => Whole.Type.Named(U64.from_str(digits) ?? 0)
			_ => Whole.Type.Builtin("Any")
		}
	Tag(name, _) => Whole.Type.Builtin(name)
	_ => Whole.Type.Builtin("Any")
}

record_type : Value, Value -> Whole.RecordType
record_type = |closed, listed| {
	var $fields = []
	var $required = 0
	for f in items(listed) {
		match f.view() {
			Tag("Field", [k, optional, t]) => {
				$fields = $fields.append({ key: text_of(k), optional: is_true(optional), type: type_of(t), before: $required })
				$required = if (is_true(optional)) $required else $required + 1
			}
			_ => {}
		}
	}
	{ closed: is_true(closed), fields: $fields, places: Decode.fields_of($fields.map_with_index(|f, i| (f.key, i))), required: $required }
}

payload_of : Value -> Whole.Payload
payload_of = |p| match p.view() {
	Tag("Args", [types]) => Args(items(types).map(type_of))
	Tag("RecordCase", [r]) =>
		match r.view() {
			Tag("Record", [closed, fields]) => RecordCase(record_type(closed, fields))
			_ => NoPayload
		}
	Tag("Named", [t]) => NamedCase(type_of(t))
	_ => NoPayload
}

items : Value -> List(Value)
items = |v| match v.view() {
	Arr(xs) => xs
	_ => []
}

text_of : Value -> Str
text_of = |v| match v.view() {
	Text(s) => s
	_ => ""
}

is_true : Value -> Bool
is_true = |b| match b.view() {
	Tag("True", []) => Bool.True
	_ => Bool.False
}

# ── decoding ─────────────────────────────────────────────────

## `v` decoded as the type `ty`: the value its shape decoded (a float as its
## one spelling, an integer without `-0`), each rule checked inside out.
walk : Whole.Schema, Whole.Type, Value -> Try(Value, Decode.Error)
walk = |schema, ty, v| {
	go = |t| |x| walk(schema, t, x)
	match ty {
		Builtin(name) => builtin(name, v)
		Time(name) => time(name, v)
		Array(t) => built(Value.arr_with(Decode.list(v, go(t))?, Value.unlimited))
		Map(t) => built(Value.rec_with(Decode.map(v, go(t))?, Value.unlimited))
		Maybe(t) =>
			match Decode.maybe(v, go(t))? {
				Some(x) => built(Value.tag_with("Some", [x], Value.unlimited))
				None => Ok(v)
			}
		Secret(t) => Decode.secret(v, "Secret", go(t)).map_ok(|s| s.expose())
		Record(r) => record(schema, r, Decode.strict_record(v)?)
		Variant({ open, cases, tags }) => variant(schema, open, cases, tags, v)
		Named(i) => named(schema, i, v)
	}
}

builtin : Str, Value -> Try(Value, Decode.Error)
builtin = |name, v| match name {
	"String" => Decode.str(v).map_ok(|_| v)
	"Bytes" => Decode.bytes(v).map_ok(|_| v)
	"Bool" => Decode.bool(v).map_ok(|_| v)
	"Decimal" => Decode.decimal(v).map_ok(|_| v)
	"Int" => written(Decode.int(v)?, Encode.int)
	"Int8" => number(Decode.i8(v)?.to_str())
	"Int16" => number(Decode.i16(v)?.to_str())
	"Int32" => number(Decode.i32(v)?.to_str())
	"Int64" => number(Decode.i64(v)?.to_str())
	"UInt8" => number(Decode.u8(v)?.to_str())
	"UInt16" => number(Decode.u16(v)?.to_str())
	"UInt32" => number(Decode.u32(v)?.to_str())
	"UInt64" => number(Decode.u64(v)?.to_str())
	"Float32" => written(Decode.f32(v)?, Encode.f32)
	"Float64" => written(Decode.f64(v)?, Encode.f64)
	_ => Ok(v)
}

time : Str, Value -> Try(Value, Decode.Error)
time = |name, v| match name {
	"Date" => Decode.date(v).map_ok(|_| v)
	"Time" => Decode.time(v).map_ok(|_| v)
	"DateTime" => Decode.date_time(v).map_ok(|_| v)
	"Instant" => Decode.instant(v).map_ok(|_| v)
	"ZonedDateTime" => Decode.zoned_date_time(v).map_ok(|_| v)
	"Duration" => Decode.duration(v).map_ok(|_| v)
	"YearMonth" => Decode.year_month(v).map_ok(|_| v)
	"TimeZone" => Decode.time_zone(v).map_ok(|_| v)
	_ => Ok(v)
}

## `v` decoded as the named type `index`, then checked by its rule, if it
## has one, as generated decoders check it.
named : Whole.Schema, U64, Value -> Try(Value, Decode.Error)
named = |schema, index, v| {
	named_as = schema.instances.get(index).map_ok(|i| i.stands_for) ?? index
	instance = match schema.instances.get(named_as) {
		Ok(i) => i
		Err(_) => return Ok(v)
	}
	decoded = walk(schema, instance.type, v)?
	match instance.rule {
		Some(rule) => Decode.ruled(decoded, instance.id, |x| Rules.check(schema.program, rule, x), 1, |x, e| Encode.made(x, e))
		None => Ok(decoded)
	}
}

## A decoded scalar written back as generated encoders write it.
written : a, (a, Encode.Encoder -> Try(Encode.Encoded(Value), Encode.Error)) -> Try(Value, Decode.Error)
written = |x, encode| encode(x, Encode.top).map_ok(|e| e.value).map_err(|e| Decode.error(e.code, e.reason))

number : Str -> Try(Value, Decode.Error)
number = |text| built(Value.num(text))

built : Try(Value, Value.ValueError) -> Try(Value, Decode.Error)
built = |result| result.map_err(|e| Decode.error(e.code, e.reason))

## The fields of a record value, of those `r` lists in its order: only the
## ones that are there are looked at, and a required one that is missing is
## found by counting those before each.
record : Whole.Schema, Whole.RecordType, Decode.Fields(Value) -> Try(Value, Decode.Error)
record = |schema, r, fields| {
	var $there = []
	for (k, x) in fields.in_order {
		match Decode.find(r.places, k) {
			Ok(place) => {
				$there = $there.append((place, x))
			}
			Err(_) if r.closed => return Decode.closed(fields, r.fields.map(|f| f.key)).map_ok(|_| Value.bool(Bool.True))
			Err(_) => {}
		}
	}
	missing = |_| {
		key = r.fields.find_first(|f| !f.optional and Decode.find(fields, f.key).is_err()).map_ok(|f| f.key) ?? ""
		Decode.field(fields, key, |x| Ok(x))
	}
	var $required = 0
	var $out = []
	for (place, x) in $there.sort_with(|(a, _), (b, _)| if (a < b) Before else if (a > b) After else Same) {
		match r.fields.get(place) {
			Ok(f) => {
				if $required < f.before {
					return missing({})
				}
				$required = if (f.optional) $required else $required + 1
				$out = $out.append((f.key, Decode.field(fields, f.key, |_| walk(schema, f.type, x))?))
			}
			Err(_) => {}
		}
	}
	if ($required < r.required) missing({}) else built(Value.rec_with($out, Value.unlimited))
}

variant : Whole.Schema, Bool, Decode.Fields({ index : U64, payload : Whole.Payload }), List(Str), Value -> Try(Value, Decode.Error)
variant = |schema, open, cases, tags, v| {
	(tag, args) = match v.view() {
		Tag(t, a) => (t, a)
		_ => return Decode.expected("a variant", v)
	}
	payload = match Decode.find(cases, tag) {
		Ok(case) => case.payload
		Err(_) if open => return Ok(v)
		Err(_) => return Decode.unknown_tag(tag, tags)
	}
	decoded = match (payload, args) {
		(NoPayload, []) => []
		(NoPayload, _) => Decode.arity(tag, 0)?
		(Args(types), _) =>
			if types.len() != args.len() {
				Decode.arity(tag, types.len())?
			} else {
				var $out = []
				for (x, t) in args.map2(types, |x, t| (x, t)) {
					$out = $out.append(Decode.arg(tag, $out.len(), x, |y| walk(schema, t, y))?)
				}
				$out
			}
		(RecordCase(r), [x]) => [Decode.payload(tag, x, |fields| record(schema, r, fields))?]
		(NamedCase(t), [x]) => [Decode.record_arg(tag, x, |y| walk(schema, t, y))?]
		# A record case with no payload or several values.
		_ => Decode.fail(ErrorCode.wrong_payload, "${tag} takes one argument, a record")?
	}
	built(Value.tag_with(tag, decoded, Value.unlimited))
}
