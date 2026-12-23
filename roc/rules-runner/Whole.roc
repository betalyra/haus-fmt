## Whole values (spec/rules.md Appendix A, `=TYPE` lines): a value of any
## type of the rules file, decoded as a schema binding decodes it (core §15),
## with the default limits and no codecs: the shape, the parts' rules inside
## out, then the type's own rule (§9.1).
##
## Generated modules do this for their own types; the runner has a file's
## types as data instead (written by the Rust helper rule_compile, see
## main.roc), so it walks them with the same building blocks generated
## decoders use (`Decode.str`, `Decode.field`, `Decode.arg`, …), which give
## the same codes and places, and checks each type's rule with
## `Decode.ruled`, as generated decoders do, on the value its shape decoded.
import haus.Decode
import haus.Encode
import haus.ErrorCode
import haus.Rules
import haus.Value

Whole := [].{

	## A file's types as resolved: its program, its definitions by name
	## (their instances' indexes), and each named type with its id, the index
	## of its rule, and its body, a type as rule_compile writes it.
	Schema : { program : Rules.Program, named : List((Str, U64)), instances : List({ id : Str, rule : [None, Some(U64)], body : Value }) }

	## The line of the batch format for the haus text `text` decoded as the
	## type `name`: `ok`, `no HEX` (its own rule rejects it), `at PATH HEX`
	## (a part's rule does) or `err CODE`.
	decode : Schema, Str, Str -> Str
	decode = |schema, name, text| {
		index = match schema.named.find_first(|(n, _)| n == name) {
			Ok((_, i)) => i
			Err(_) => return "no ${hex("not a type of these rules")}"
		}
		value = match Value.parse_all(text) {
			Ok([v]) => v
			Ok(_) => return "err ${ErrorCode.not_one_value}"
			Err(e) => return "err ${e.code}"
		}
		own = match schema.instances.get(index) {
			Ok(instance) => instance.id
			Err(_) => ""
		}
		match named(schema, index, value) {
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

## `v` decoded as the type `ty`: the value its shape decoded (a float as its
## one spelling, an integer without `-0`), each rule checked inside out.
walk : Whole.Schema, Value, Value -> Try(Value, Decode.Error)
walk = |schema, ty, v| {
	go = |t, x| walk(schema, t, x)
	match ty.view() {
		Tag("String", []) => Decode.str(v).map_ok(|_| v)
		Tag("Bytes", []) => Decode.bytes(v).map_ok(|_| v)
		Tag("Bool", []) => Decode.bool(v).map_ok(|_| v)
		Tag("Decimal", []) => Decode.decimal(v).map_ok(|_| v)
		Tag("Any", []) => Ok(v)
		Tag("Int", []) => written(Decode.int(v)?, Encode.int)
		Tag("Int8", []) => number(Decode.i8(v)?.to_str())
		Tag("Int16", []) => number(Decode.i16(v)?.to_str())
		Tag("Int32", []) => number(Decode.i32(v)?.to_str())
		Tag("Int64", []) => number(Decode.i64(v)?.to_str())
		Tag("UInt8", []) => number(Decode.u8(v)?.to_str())
		Tag("UInt16", []) => number(Decode.u16(v)?.to_str())
		Tag("UInt32", []) => number(Decode.u32(v)?.to_str())
		Tag("UInt64", []) => number(Decode.u64(v)?.to_str())
		Tag("Float32", []) => written(Decode.f32(v)?, Encode.f32)
		Tag("Float64", []) => written(Decode.f64(v)?, Encode.f64)
		Tag("Time", [name]) =>
			match name.view() {
				Text("Date") => Decode.date(v).map_ok(|_| v)
				Text("Time") => Decode.time(v).map_ok(|_| v)
				Text("DateTime") => Decode.date_time(v).map_ok(|_| v)
				Text("Instant") => Decode.instant(v).map_ok(|_| v)
				Text("ZonedDateTime") => Decode.zoned_date_time(v).map_ok(|_| v)
				Text("Duration") => Decode.duration(v).map_ok(|_| v)
				Text("YearMonth") => Decode.year_month(v).map_ok(|_| v)
				Text("TimeZone") => Decode.time_zone(v).map_ok(|_| v)
				_ => Ok(v)
			}
		Tag("Array", [t]) => Decode.list(v, |x| go(t, x)).map_ok(Value.arr)
		Tag("Map", [t]) => Decode.map(v, |x| go(t, x)).map_ok(|fs| Value.rec(fs) ?? v)
		Tag("Maybe", [t]) =>
			match Decode.maybe(v, |x| go(t, x))? {
				Some(x) => Ok(Value.tag("Some", [x]) ?? v)
				None => Ok(v)
			}
		Tag("Secret", [t]) => Decode.secret(v, "Secret", |x| go(t, x)).map_ok(|s| s.expose())
		Tag("Record", [closed, fields]) => record(schema, closed, fields, Decode.strict_record(v)?)
		Tag("Variant", [open, cases]) => variant(schema, open, cases, v)
		Tag("Ref", [n]) =>
			match n.view() {
				Num(digits) => named(schema, U64.from_str(digits) ?? 0, v)
				_ => Ok(v)
			}
		_ => Ok(v)
	}
}

## `v` decoded as the named type `index`, then checked by its rule, if it
## has one, as generated decoders check it.
named : Whole.Schema, U64, Value -> Try(Value, Decode.Error)
named = |schema, index, v| {
	instance = match schema.instances.get(index) {
		Ok(i) => i
		Err(_) => return Ok(v)
	}
	decoded = walk(schema, instance.body, v)?
	match instance.rule {
		Some(rule) => Decode.ruled(decoded, instance.id, |x| Rules.check(schema.program, rule, x), |x, _| Ok({ value: x, steps: 0 }))
		None => Ok(decoded)
	}
}

## A decoded scalar written back as generated encoders write it.
written : a, (a, Encode.Encoder -> Try(Encode.Encoded(Value), Encode.Error)) -> Try(Value, Decode.Error)
written = |x, encode| encode(x, Encode.top).map_ok(|e| e.value).map_err(|e| Decode.error(e.code, e.reason))

number : Str -> Try(Value, Decode.Error)
number = |text| Value.num(text).map_err(|e| Decode.error(e.code, e.reason))

## `Record(closed, [Field(key, optional, T), …])`, the fields `fs` of a record value.
record : Whole.Schema, Value, Value, List((Str, Value)) -> Try(Value, Decode.Error)
record = |schema, closed, fields, fs| {
	listed = match fields.view() {
		Arr(items) => items
		_ => []
	}
	var $keys = []
	var $out = []
	for f in listed {
		match f.view() {
			Tag("Field", [k, optional, t]) => {
				key = match k.view() {
					Text(s) => s
					_ => ""
				}
				$keys = $keys.append(key)
				if is_true(optional) {
					match Decode.optional_field(fs, key, |x| walk(schema, t, x))? {
						Present(x) => {
							$out = $out.append((key, x))
						}
						Missing => {}
					}
				} else {
					$out = $out.append((key, Decode.field(fs, key, |x| walk(schema, t, x))?))
				}
			}
			_ => {}
		}
	}
	if is_true(closed) {
		Decode.closed(fs, $keys)?
	}
	Ok(Value.rec($out) ?? Value.arr([]))
}

## `Variant(open, [Case(tag, payload), …])`: a case's payload is `NoPayload`,
## `Args([T, …])`, `RecordCase(Record(…))` or `Named(T)` (a record case whose
## record is a named type).
variant : Whole.Schema, Value, Value, Value -> Try(Value, Decode.Error)
variant = |schema, open, cases, v| {
	(tag, args) = match v.view() {
		Tag(t, a) => (t, a)
		_ => return Decode.expected("a variant", v)
	}
	listed = match cases.view() {
		Arr(items) => items
		_ => []
	}
	case_of = |c| match c.view() {
		Tag("Case", [t, p]) => match t.view() {
			Text(s) => (s, p)
			_ => ("", p)
		}
		_ => ("", c)
	}
	payload = match listed.map(case_of).find_first(|(t, _)| t == tag) {
		Ok((_, p)) => p
		Err(_) if is_true(open) => return Ok(v)
		Err(_) => return Decode.unknown_tag(tag, listed.map(|c| case_of(c).0))
	}
	decoded = match (payload.view(), args) {
		(Tag("NoPayload", []), []) => []
		(Tag("NoPayload", []), _) => Decode.arity(tag, 0)?
		(Tag("Args", [ts]), _) => {
			types = match ts.view() {
				Arr(items) => items
				_ => []
			}
			if types.len() != args.len() {
				Decode.arity(tag, types.len())?
			} else {
				var $out = []
				for (x, t) in args.map2(types, |x, t| (x, t)) {
					$out = $out.append(Decode.arg(tag, $out.len(), x, |y| walk(schema, t, y))?)
				}
				$out
			}
		}
		(Tag("RecordCase", [r]), [x]) =>
			match r.view() {
				Tag("Record", [closed, fields]) => [Decode.payload(tag, x, |fs| record(schema, closed, fields, fs))?]
				_ => [x]
			}
		(Tag("Named", [t]), [x]) => [Decode.record_arg(tag, x, |y| walk(schema, t, y))?]
		# A record case with no payload or several values.
		_ => Decode.fail(ErrorCode.wrong_payload, "${tag} takes one argument, a record")?
	}
	Ok(Value.tag(tag, decoded) ?? v)
}

is_true : Value -> Bool
is_true = |b| match b.view() {
	Tag("True", []) => Bool.True
	_ => Bool.False
}
