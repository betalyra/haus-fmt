## Every path that recurses once per level of nesting, at a depth given on
## the command line: ../scripts/small_stack.py runs it at the default depth
## and at the deepest one the binding supports, `Value.max_supported_depth`,
## on the stacks the README documents (spec §7, limits.depth.small-stack-tested).
##
##   main PATH DEPTH    # ok PATH DEPTH, or what went wrong
##   main               # the names of the paths, a line each
##
## The typed paths use `Expr` of test-suite/schema/types.schema.haus, as
## generated, whose values nest a level per `Neg { of: … }`.
app [main!] {
	haus: "../package/main.roc",
	json: "../json-test/main.roc",
	pf: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
}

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

main! : List(OsStr) => Try({}, _)
main! = |args| match args.map(|a| OsStr.to_str_try(a) ?? "") {
	[name, digits] => {
		depth = U64.from_str(digits) ?? 0
		result = match paths.find_first(|(n, _)| n == name) {
			Ok((_, run)) => run(depth)
			Err(_) => Err("no such path")
		}
		match result {
			Ok({}) => Stdout.line!("ok ${name} ${digits}")
			Err(why) => Stdout.line!("${name} ${digits}: ${why}")
		}
	}
	_ => Stdout.line!(Str.join_with(paths.map(|(name, _)| name), "\n"))
}

## The paths by name: each builds a text or a value `depth` levels deep and reads or writes it.
paths : List((Str, (U64 -> Try({}, Str))))
paths = [
	("parse-arrays", |d| parsed("[", "1", "]", d).map_ok(|_| {})),
	("parse-records", |d| parsed("{ a: ", "1", " }", d).map_ok(|_| {})),
	("parse-variants", |d| parsed("A(", "1", ")", d).map_ok(|_| {})),
	("parse-record-variants", |d| neg(d).map_ok(|_| {})),
	(
		"stream",
		|d| {
			reader = Streaming.reader({ ..Streaming.defaults, limits: limits(d) })
			(_, values) = Streaming.push(reader, "${nested("A { a: ", "1", " }", d)},".to_utf8()).map_err(|e| e.reason)?
			if (values.len() == 1) Ok({}) else Err("not one value")
		},
	),
	("write", |d| if (Encode.to_str(neg(d)?).is_empty()) Err("nothing") else Ok({})),
	("canonical", |d| if (Encode.canonical(neg(d)?).is_empty()) Err("nothing") else Ok({})),
	("build", |d| if (Value.depth(built(d)?) == d) Ok({}) else Err("another depth")),
	("equals", |d| if (neg(d)? == neg(d)?) Ok({}) else Err("not equal")),
	("inspect", |d| if (Str.inspect(neg(d)?).is_empty()) Err("nothing") else Ok({})),
	("decode", |d| expr(d).map_ok(|_| {})),
	("encode", |d| Encode.value_with(expr(d)?, TypesJson.encode_expr, limits(d)).map_ok(|_| {}).map_err(Encode.message)),
	("import-json", |d| JsonValue.import_json_with(nested("{\"a\":", "1", "}", d), limits(d)).map_ok(|_| {}).map_err(read_error)),
	("write-haus-json", |d| if (JsonValue.to_haus_json(neg(d)?).is_empty()) Err("nothing") else Ok({})),
	(
		"read-haus-json",
		|d| {
			JsonValue.from_haus_json_with(JsonValue.to_haus_json(neg(d)?), limits(d)).map_ok(|_| {}).map_err(read_error)
		},
	),
	("write-json", |d| expr_json(d).map_ok(|_| {})),
	(
		"read-json",
		|d| {
			read = |j| FromJson.within_limits(j, TypesJson.read_json_expr, TypesJson.encode_expr, limits(d))
			FromJson.one_with(expr_json(d)?, limits(d), read).map_ok(|_| {}).map_err(read_error)
		},
	),
]

limits : U64 -> Value.Limits
limits = |depth| { ..Value.default_limits, max_depth: depth }

nested : Str, Str, Str, U64 -> Str
nested = |open, inside, close, depth| "${open.repeat(depth)}${inside}${close.repeat(depth)}"

parsed : Str, Str, Str, U64 -> Try(Value, Str)
parsed = |open, inside, close, depth| Value.parse_with(nested(open, inside, close, depth), limits(depth)).map_err(|e| e.reason)

## `Neg { of: Neg { of: … Num(1) } }`, `depth` levels.
neg : U64 -> Try(Value, Str)
neg = |depth| Value.parse_with(nested("Neg { of: ", "Num(1)", " }", depth - 1), limits(depth)).map_err(|e| e.reason)

## `[[…[]…]]`, `depth` levels, built from the inside out.
built : U64 -> Try(Value, Str)
built = |depth| {
	var $v = Value.arr([]).map_err(|e| e.reason)?
	while Value.depth($v) < depth {
		$v = Value.arr_with([$v], limits(depth)).map_err(|e| e.reason)?
	}
	Ok($v)
}

expr : U64 -> Try(TypesJson.Expr, Str)
expr = |depth| Decode.within_limits(neg(depth)?, TypesJson.read_value_expr, limits(depth)).map_err(Decode.message)

expr_json : U64 -> Try(Str, Str)
expr_json = |depth| ToJson.to_str_with(expr(depth)?, TypesJson.to_json_expr, limits(depth)).map_err(Encode.message)

read_error : [Syntax(Value.ParseError), Decode(Decode.Error)] -> Str
read_error = |e| match e {
	Syntax(p) => p.reason
	Decode(d) => Decode.message(d)
}
