## The stream suite, test-suite/stream/limits.cases.haus (test-suite/README.md,
## "Stream suite"; spec §6, §7): every case read whole, one byte at a time,
## and split in two at every byte, with its text limit and strict mode, gives
## the case's values, or the values `before` the error, its code and its
## place. A case with `whole` parses whole (`Value.parse_bytes`, default
## limits) to those values or with that error. document.cases.haus: single
## documents (`Value.parse`). The typed streams (typed.cases.haus) need
## generated decoders, so they run in schema-test
## (roc/scripts/gen_schema_conformance.py).
##
## And the limits suite, test-suite/limits/cases.haus (spec §7): each case with
## limits of its own; the head of the file says how one is written.
import Decode
import Encode
import JsonValue
import Streaming
import Value
import "../../test-suite/stream/limits.cases.haus" as stream_suite : List(U8)
import "../../test-suite/stream/document.cases.haus" as document_suite : List(U8)
import "../../test-suite/limits/cases.haus" as limits_suite : List(U8)

StreamSuiteTest := [].{}

# At least as many cases as the suite had when this was written, so that it never silently runs none.
expect passes(stream_suite, stream_case, |_| True) >= 63
expect passes(stream_suite, stream_case, |c| field_of(c, "line", Decode.u64).is_ok() and field_of(c, "before", Decode.any).is_ok()) >= 10
expect passes(stream_suite, whole_case, |c| field_of(c, "whole", Decode.any).is_ok()) >= 7
expect passes(document_suite, document_case, |_| True) >= 10
expect passes(limits_suite, limits_case, |_| True) >= 60
# What the runner doesn't know is no case.
expect Value.parse("{ do: Other, text: \"1\", result: Ok([1]) }").map_ok(limits_case) == Ok(Err("unknown do: Other"))
expect Value.parse("{ do: Parse, maxDeep: 1, text: \"1\", result: Ok([1]) }").map_ok(limits_case) == Ok(Err("unknown field: maxDeep"))

## How many of the cases that `runs` takes pass, or 0 if one fails, which it shows.
passes : List(U8), (Value -> Try({}, Str)), (Value -> Bool) -> U64
passes = |suite, case, runs| {
	cases = (Value.parse_bytes(suite) ?? []).keep_if(runs)
	for c in cases {
		match case(c) {
			Ok({}) => {}
			Err(why) => {
				dbg why
				return 0
			}
		}
	}
	cases.len()
}

## A case of the stream suite: Ok, or the first way of reading it that went wrong.
stream_case : Value -> Try({}, Str)
stream_case = |c| {
	not_a_case = |_| "not a case: ${Value.to_test_json(c)}"
	text = field_of(c, "text", bytes_of).map_err(not_a_case)?
	max = field_of(c, "maxValueLength", Decode.u64).map_err(not_a_case)?
	shown = |values| Str.join_with(values.map(Value.to_test_json), ",")
	want = match field_of(c, "result", |r| Decode.result(r, |v| Decode.list(v, Decode.any), Decode.str)).map_err(not_a_case)? {
		Ok(values) => "[${shown(values)}]"
		Err(code) => {
			before = field_of(c, "before", |v| Decode.list(v, Decode.any)).map_ok(shown) ?? "?"
			line = field_of(c, "line", Decode.u64).map_ok(|n| n.to_str()) ?? "?"
			column = field_of(c, "column", Decode.u64).map_ok(|n| n.to_str()) ?? "?"
			"[${before}] ${code} at ${line}:${column}"
		}
	}
	# What the case leaves open reads `?` in both.
	known = |key, got| if (field_of(c, key, Decode.any).is_ok()) got else "?"
	options = {
		limits: { ..Value.default_limits, max_text_length: max },
		require_terminator: field_of(c, "strict", Decode.bool) == Ok(True),
	}
	read = |chunks| {
		var $state = Streaming.reader(options)
		var $out = []
		failed = |out, e| "[${known("before", shown(out))}] ${e.code} at ${known("line", e.line.to_str())}:${known("column", e.column.to_str())}"
		for chunk in chunks {
			match Streaming.push($state, chunk) {
				Ok((next, values)) => {
					$state = next
					$out = $out.concat(values)
				}
				Err(e) => return failed($out, e)
			}
		}
		match Streaming.finish($state) {
			Ok(last) => "[${shown($out.concat(last))}]"
			Err(e) => failed($out, e)
		}
	}
	for chunks in splits(text) {
		got = read(chunks)
		if got != want {
			return Err("${Value.to_test_json(c)} in ${chunks.len().to_str()} pieces, the first of ${(chunks.first() ?? []).len().to_str()} bytes: ${got}, expected ${want}")
		}
	}
	Ok({})
}

## A text whole, one byte at a time, and split in two at every byte.
splits : List(U8) -> List(List(List(U8)))
splits = |text| {
	halves = List.repeat(0, text.len()).map_with_index(|_, i| [text.take_first(i), text.drop_first(i)])
	[[text], text.map(|b| [b])].concat(halves)
}

## A field of a case, decoded with `decoder`.
field_of : Value, Str, (Value -> Try(a, Decode.Error)) -> Try(a, Decode.Error)
field_of = |c, key, decoder| Decode.field(Decode.strict_record(c)?, key, decoder)

## A text of a case: a string, or a byte string where it isn't UTF-8.
bytes_of : Value -> Try(List(U8), Decode.Error)
bytes_of = |v| match v.view() {
	Text(s) => Ok(s.to_utf8())
	_ => Decode.bytes(v)
}

## `whole`: what `Value.parse_bytes` gives for the text.
whole_case : Value -> Try({}, Str)
whole_case = |c| match (field_of(c, "text", bytes_of), field_of(c, "whole", |w| Decode.result(w, |v| Decode.list(v, Decode.any), Decode.str))) {
	(Ok(text), Ok(want)) => compared(c, Value.parse_bytes(text).map_ok(|vs| vs.map(Encode.canonical)).map_err(|e| e.code), want.map_ok(|vs| vs.map(Encode.canonical)))
	_ => Err("not a case: ${Value.to_test_json(c)}")
}

## A case of document.cases.haus: `Value.parse` gives `Ok(value)`, compared
## as values (spec §2), or fails with `Err("code")`.
document_case : Value -> Try({}, Str)
document_case = |c| match (field_of(c, "text", bytes_of), field_of(c, "result", |r| Decode.result(r, Decode.any, Decode.str))) {
	(Ok(text), Ok(want)) => {
		# `Value.parse` takes a `Str`, so bytes that aren't UTF-8 never reach it.
		got = match Str.from_utf8(text) {
			Ok(s) => Value.parse(s).map_ok(Encode.canonical).map_err(|e| e.code)
			Err(_) => Value.parse_bytes(text).map_ok(|_| "").map_err(|e| e.code)
		}
		compared(c, got, want.map_ok(Encode.canonical))
	}
	_ => Err("not a case: ${Value.to_test_json(c)}")
}

compared : Value, a, a -> Try({}, Str) where [a.is_eq : a, a -> Bool]
compared = |c, got, want| if (got == want) Ok({}) else Err("${Value.to_test_json(c)}: ${Str.inspect(got)}, expected ${Str.inspect(want)}")

limit_fields : List(Str)
limit_fields = ["do", "text", "result", "line", "column", "maxDepth", "maxNumberLength", "maxExponent", "maxTextLength"]

## A case of limits/cases.haus: what its `do` gives, and for `Stream` for every
## way of cutting the text.
limits_case : Value -> Try({}, Str)
limits_case = |c| {
	not_a_case = |_| "not a case: ${Value.to_test_json(c)}"
	match c.view() {
		Rec(fields) =>
			for (key, _) in fields {
				if !limit_fields.contains(key) {
					return Err("unknown field: ${key}")
				}
			}
		_ => return Err(not_a_case({}))
	}
	limit = |key, default| match field_of(c, key, Decode.any) {
		Ok(v) => limit_of(v).map_err(not_a_case)
		Err(_) => Ok(default)
	}
	limits = {
		max_depth: limit("maxDepth", Value.default_limits.max_depth)?,
		max_number_length: limit("maxNumberLength", Value.default_limits.max_number_length)?,
		max_exponent: limit("maxExponent", Value.default_limits.max_exponent)?,
		max_text_length: limit("maxTextLength", Value.default_limits.max_text_length)?,
	}
	text = field_of(c, "text", Decode.str).map_err(not_a_case)?
	place = match (field_of(c, "line", Decode.u64), field_of(c, "column", Decode.u64)) {
		(Ok(line), Ok(column)) => At(line, column)
		(Err(_), Err(_)) => Unknown
		_ => return Err(not_a_case({}))
	}
	want = field_of(c, "result", |r| Decode.result(r, |v| Decode.list(v, Decode.any), Decode.str)).map_err(not_a_case)?.map_ok(canonicals).map_err(|code| (code, place))
	# What the case leaves open is `Unknown` in both.
	placed = |{ code, line, column, .. }| (code, if (place == Unknown) Unknown else At(line, column))
	json_failed = |failed| match failed {
		Syntax(e) => placed(e)
		Decode(e) => (e.code, Unknown)
	}
	one = |v| canonicals([v])
	gives = |got| compared(c, got, want)
	match field_of(c, "do", |v| Ok(v.view())).map_err(not_a_case)? {
		Tag("Parse", []) => gives(Value.parse_with(text, limits).map_ok(one).map_err(placed))
		Tag("Stream", []) => {
			for chunks in splits(text.to_utf8()) {
				gives(read_all(chunks, { ..Streaming.defaults, limits }).map_ok(canonicals).map_err(placed))?
			}
			Ok({})
		}
		Tag("ReadJson", []) => gives(JsonValue.from_haus_json_with(text, limits).map_ok(one).map_err(json_failed))
		Tag("ImportJson", []) => gives(JsonValue.import_json_with(text, limits).map_ok(one).map_err(json_failed))
		Tag("ReadJsonLines", []) => gives(JsonValue.from_haus_json_lines_with(text, limits).map_ok(canonicals).map_err(json_failed))
		Tag("Write", []) => {
			value = Value.parse(text).map_err(not_a_case)?
			gives(Encode.value_with(value, Encode.any, limits).map_ok(one).map_err(|e| (e.code, Unknown)))
		}
		Tag(other, _) => Err("unknown do: ${other}")
		_ => Err(not_a_case({}))
	}
}

## A limit: a number, or `Unsupported`, one more than the binding supports.
limit_of : Value -> Try(U64, Decode.Error)
limit_of = |v| match v.view() {
	Tag("Unsupported", []) => Ok(Value.max_supported_depth + 1)
	_ => Decode.u64(v)
}

canonicals : List(Value) -> List(Str)
canonicals = |values| values.map(Encode.canonical)

read_all : List(List(U8)), Streaming.Options -> Try(List(Value), Value.ParseError)
read_all = |chunks, options| {
	var $state = Streaming.reader(options)
	var $out = []
	for chunk in chunks {
		(next, values) = Streaming.push($state, chunk)?
		$state = next
		$out = $out.concat(values)
	}
	Ok($out.concat(Streaming.finish($state)?))
}
