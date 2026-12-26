## Reading, writing and comparing take time linear in the text however deep it
## is nested (spec §7, §9.8): the same payload takes about as long inside 200
## levels as inside one or three. An operation that copies the rest of the
## value, or of the text, at each level takes many times as long, and only
## here: a document of ordinary depth hides it, and nesting without a payload
## (main.roc) has nothing to copy. Roc's lists are copied by a change unless
## they have one owner, so a reference too many is enough.
##
##   roc run --opt=speed deep_payload.roc    # exits with 1 if an operation takes too long
##
## The typed operations use `Code` and `Tree` of test-suite/schema/types.schema.haus,
## as generated.
app [main!] {
	haus: "../package/main.roc",
	json: "../json-test/main.roc",
	pf: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
}

import pf.Monotonic
import pf.OsStr
import pf.Stdout
import haus.Decode
import haus.Encode
import haus.FromJson
import haus.JsonValue
import haus.Streaming
import haus.ToJson
import haus.Value
import json.TypesJson

## How many times longer the deep value may take. The levels themselves cost a
## little; copying the payload in each gives 15 and more.
most : F64
most = 8

## How many times the two are timed; the best of each counts.
tries : U64
tries = 8

## The least time that counts for the shallow value, in milliseconds: an
## operation that shares its parts takes a few microseconds.
least : F64
least = 0.1

## A payload inside levels of records, arrays and variants: `open` is repeated
## once, or `deep` times.
Nesting : { name : Str, open : Str, close : Str, deep : U64, payload : Str }

## An operation, ready to run on the payload inside so many levels. What a run
## gives stands for its result, so that it is made.
Operation : (Str, (U64 -> Try(({} -> U64), Str)))

ones : Str -> Str
ones = |one| "[${"${one},".repeat(20_000)}${one}]"

## Copying their text costs more than reading it, as for ones copying the items does.
lines : Str, Str -> Str
lines = |before, after| {
	line = "${before}\"${"x".repeat(10_000)}\"${after}"
	"[${"${line},".repeat(100)}${line}]"
}

main! : List(OsStr) => Try({}, _)
main! = |_| {
	arrays = |name, payload| { name, open: "[", close: "]", deep: 199, payload }
	records = |name, payload| { name, open: "{\"a\": ", close: "}", deep: 199, payload }
	codes = { name: "ones in all kinds", open: "Call { f: Num(1), args: [", close: "] }", deep: 99, payload: "Call { f: Num(1), args: ${ones("Num(1)")} }" }
	trees = { name: "lines in records and arrays", open: "{ name: \"\", children: [", close: "] }", deep: 99, payload: "{ name: \"\", children: ${lines("{ name: ", ", children: [] }")} }" }
	all = [
		(arrays("ones in arrays", ones("1")), |n| untyped(n).concat(from_json_text(n))),
		(arrays("lines in arrays", lines("", "")), |n| untyped(n).concat(from_json_text(n))),
		(records("ones in records", ones("1")), |n| untyped(n).concat(from_json_text(n))),
		(codes, |n| untyped(n).concat(typed(n, TypesJson.decode_code, TypesJson.encode_code, TypesJson.to_json_code, TypesJson.from_json_code))),
		(trees, |n| untyped(n).concat(typed(n, TypesJson.decode_tree, TypesJson.encode_tree, TypesJson.to_json_tree, TypesJson.from_json_tree))),
	]
	var $failed = 0
	for (n, operations) in all {
		for (name, prepare) in operations(n) {
			match (prepare(1), prepare(n.deep)) {
				(Ok(shallow), Ok(nested)) => {
					(few, many) = times!(shallow, nested)
					if many >= most * F64.max(few, least) {
						$failed = $failed + 1
						Stdout.line!("FAIL ${name}, ${n.name}: ${few.to_str()} ms, inside 200 levels ${many.to_str()} ms")?
					}
				}
				(Err(why), _) | (_, Err(why)) => {
					$failed = $failed + 1
					Stdout.line!("FAIL ${name}, ${n.name}: ${why}")?
				}
			}
		}
	}
	if ($failed == 0) Stdout.line!("deep payloads: 200 levels take the time of one") else Err(Exit(1))
}

## The best times of both, measured until they are close enough.
times! : ({} -> U64), ({} -> U64) => (F64, F64)
times! = |shallow, nested| {
	var $few = time!(shallow)
	var $many = time!(nested)
	var $i = 1
	while $i < tries and ($i < 2 or $many >= most * F64.max($few, least)) {
		$few = F64.min($few, time!(shallow))
		$many = F64.min($many, time!(nested))
		$i = $i + 1
	}
	($few, $many)
}

time! : ({} -> U64) => F64
time! = |run| {
	start = Monotonic.now!()
	size = run({})
	took = start.elapsed!().to_nanos().to_f64() / 1000000
	# Every result has a size: the comparison uses it.
	if (size == 0) 1.0e9 else took
}

text : Nesting, U64 -> Str
text = |n, levels| "${n.open.repeat(levels)}${n.payload}${n.close.repeat(levels)}"

value : Nesting, U64 -> Try(Value, Str)
value = |n, levels| Value.parse(text(n, levels)).map_err(|e| e.reason)

size : Try(Str, _) -> U64
size = |written| match written {
	Ok(s) => s.count_utf8_bytes()
	Err(_) => 0
}

read : Try(_, _) -> U64
read = |result| if (result.is_ok()) 1 else 0

untyped : Nesting -> List(Operation)
untyped = |n| {
	on_value = |run| |levels| value(n, levels).map_ok(|v| |{}| run(v))
	# Two values of the same content.
	on_two = |run| |levels| {
		a = value(n, levels)?
		b = value(n, levels)?
		Ok(|{}| if (run(a, b)) 1 else 0)
	}
	[
		(
			"parse",
			|levels| {
				t = text(n, levels)
				Ok(|{}| read(Value.parse(t)))
			},
		),
		(
			"stream",
			|levels| {
				bytes = "${text(n, levels)},".to_utf8()
				Ok(|{}| streamed(bytes))
			},
		),
		("write compact", on_value(|v| Encode.to_str(v).count_utf8_bytes())),
		("write minimised", on_value(|v| Encode.minimised(v).count_utf8_bytes())),
		("canonical", on_value(|v| Encode.canonical(v).count_utf8_bytes())),
		("hash", on_value(|v| Encode.hash(v).count_utf8_bytes())),
		("equals", on_two(|a, b| Encode.equals(a, b))),
		("==", on_two(|a, b| a == b)),
		("compare", on_two(|a, b| Encode.compare(a, b) == Same)),
		("write self-describing JSON", on_value(|v| JsonValue.to_haus_json(v).count_utf8_bytes())),
		(
			"read self-describing JSON",
			|levels| {
				t = JsonValue.to_haus_json(value(n, levels)?)
				Ok(|{}| read(JsonValue.from_haus_json(t)))
			},
		),
	]
}

from_json_text : Nesting -> List(Operation)
from_json_text = |n| [
	(
		"import JSON",
		|levels| {
			t = text(n, levels)
			Ok(|{}| read(JsonValue.import_json(t)))
		},
	),
]

## The generated functions of a type.
typed = |n, decode, encode, to_json, from_json| {
	decoded = |levels| decode(value(n, levels)?).map_err(Decode.message)
	[
		("decode", |levels| value(n, levels).map_ok(|v| |{}| read(decode(v)))),
		("encode", |levels| decoded(levels).map_ok(|x| |{}| read(Encode.value(x, encode)))),
		("write JSON", |levels| decoded(levels).map_ok(|x| |{}| size(ToJson.to_str(x, to_json)))),
		(
			"read JSON",
			|levels| {
				t = ToJson.to_str(decoded(levels)?, to_json).map_err(Encode.message)?
				Ok(|{}| read(FromJson.one(t, from_json)))
			},
		),
	]
}

## How many values the text holds, read in chunks of 64 bytes.
streamed : List(U8) -> U64
streamed = |bytes| {
	var $reader = Streaming.reader(Streaming.defaults)
	var $values = 0
	var $start = 0
	while $start < bytes.len() {
		match Streaming.push($reader, bytes.sublist({ start: $start, len: 64 })) {
			Ok((reader, values)) => {
				$reader = reader
				$values = $values + values.len()
				$start = $start + 64
			}
			Err(_) => return 0
		}
	}
	$values
}
