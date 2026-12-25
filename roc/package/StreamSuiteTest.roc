## The stream suite, test-suite/stream/limits.cases.haus (test-suite/README.md,
## "Stream suite"; spec §6, §7): every case read whole, one byte at a time,
## and split in two at every byte, with its text limit and strict mode, gives
## the case's values, or the values `before` the error, its code and its
## place. A case with `whole` parses whole (`Value.parse_bytes`, default
## limits) to those values or with that error. document.cases.haus: single
## documents (`Value.parse`). The typed streams (typed.cases.haus) need
## generated decoders, so they run in schema-test
## (roc/scripts/gen_schema_conformance.py).
import Decode
import Encode
import Streaming
import Value
import "../../test-suite/stream/limits.cases.haus" as stream_suite : List(U8)
import "../../test-suite/stream/document.cases.haus" as document_suite : List(U8)

StreamSuiteTest := [].{}

# At least as many cases as the suite had when this was written, so that it never silently runs none.
expect passes(stream_suite, stream_case, |_| True) >= 63
expect passes(stream_suite, stream_case, |c| field_of(c, "line", Decode.u64).is_ok() and field_of(c, "before", Decode.any).is_ok()) >= 10
expect passes(stream_suite, whole_case, |c| field_of(c, "whole", Decode.any).is_ok()) >= 7
expect passes(document_suite, document_case, |_| True) >= 10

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
	halves = List.repeat(0, text.len()).map_with_index(|_, i| [text.take_first(i), text.drop_first(i)])
	for chunks in [[text], text.map(|b| [b])].concat(halves) {
		got = read(chunks)
		if got != want {
			return Err("${Value.to_test_json(c)} in ${chunks.len().to_str()} pieces, the first of ${(chunks.first() ?? []).len().to_str()} bytes: ${got}, expected ${want}")
		}
	}
	Ok({})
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
