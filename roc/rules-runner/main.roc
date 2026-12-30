## The batch runner of the rule language (test-suite/rules/formats.md, Appendix A) on the
## Roc rule engine (haus.Rules): the conformance suite (test-suite/rules)
## and the differential rule fuzzer (fuzz/README.md, "Rules") run it through
## ../scripts/rule-runner.sh.
##
## Roc loads no schema at run time: haus-gen compiles a schema's rules when
## it generates a module. So the Rust helper rule_compile (in
## rust/haus-build/examples) runs the load checks of §8 on each
## DIR/k.rules, and writes on standard output, for each k, one haus value: the
## load error's code, or the compiled program with the index of each type's
## rule (and, for `=TYPE` lines, the file's types as resolved). This runner
## reads them from standard input, and for each k prints `k load ok` or
## `k load err CODE` (the helper's verdict), then answers every line of
## DIR/k.cases with the Roc engine: `k i ok`, `k i no HEX`, `k i at PATH HEX`
## or `k i err CODE`.
##
##   rule_compile DIR N | rules-runner DIR N
app [main!] {
	haus: "../package/main.roc",
	pf: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
}

import pf.OsStr
import pf.Path
import pf.Stdin
import pf.Stdout
import haus.Decode
import haus.Rules
import haus.Value
import Whole

main! : List(OsStr) => Try({}, _)
main! = |args| {
	(dir, n) = match args.map(|a| OsStr.to_str_try(a) ?? "") {
		[d, count] => (d, U64.from_str(count) ?? 0)
		_ => ("", 0)
	}
	input = Str.from_utf8(Stdin.read_to_end!()?) ?? ""
	# The compiled programs can be large: read them without the default limits.
	compiled = Value.parse_all_with(input, Value.unlimited) ?? []
	var $k = 0
	while $k < n {
		key = five($k)
		path : Path
		path = "${dir}/${key}.cases"
		cases = path.read_bytes!()?
		Stdout.write!(file(key, compiled.get($k) ?? Value.bool(Bool.False), cases))?
		$k = $k + 1
	}
	Ok({})
}

## The key of file `k`: five digits.
five : U64 -> Str
five = |k| {
	digits = k.to_str()
	width = digits.count_utf8_bytes()
	if (width < 5) "0".repeat(5 - width).concat(digits) else digits
}

## A file's compiled rules, as the helper writes them.
Loaded : { program : Rules.Program, types : Decode.Fields([None, Some(U64)]), schema : [NotNeeded, Unresolved(Str), Resolved(Whole.Schema)] }

## The output for file `key`: its load line, then a line per case.
file : Str, Value, List(U8) -> Str
file = |key, compiled, cases| {
	loaded = match loaded_of(compiled) {
		Ok(l) => l
		Err(code) => return "${key} load err ${code}\n"
	}
	var $out = "${key} load ok\n"
	var $i = 0.U64
	for line in lines(cases) {
		$out = $out.concat("${key} ${$i.to_str()} ${case(loaded, line)}\n")
		$i = $i + 1
	}
	$out
}

## The counted lines of a cases file: split at line breaks (a `\r` before
## one dropped), lines of only whitespace left out.
lines : List(U8) -> List(List(U8))
lines = |bytes| {
	var $out = []
	var $line = []
	for b in bytes.append('\n') {
		if b == '\n' {
			line = if ($line.last() == Ok('\r')) $line.drop_last(1) else $line
			if !line.all(|c| c == ' ' or c == '\t' or c == '\n' or c == '\r' or c == 0x0C) {
				$out = $out.append(line)
			}
			$line = []
		} else {
			$line = $line.append(b)
		}
	}
	$out
}

not_a_type : Str
not_a_type = "no ${Whole.hex("not a type of these rules")}"

## One case line: `TYPE HEX`, `@TYPE HEX` or `=TYPE HEX`.
case : Loaded, List(U8) -> Str
case = |loaded, line| {
	fields = (Str.from_utf8(line) ?? "").split_on(" ")
	ty = fields.get(0) ?? ""
	h = fields.get(1) ?? ""
	text = match unhex(h) {
		Ok(bytes) =>
			match Str.from_utf8(bytes) {
				Ok(t) => t
				Err(_) => return "err invalid-utf8"
			}
		Err(_) => return "err bad-hex"
	}
	verdict = |r| match r {
		Ok({}) => "ok"
		Err(failure) => "no ${Whole.hex(Rules.reason(failure))}"
	}
	rule_of = |name| Decode.find(loaded.types, name)
	if ty.starts_with("@") {
		match rule_of(ty.drop_prefix("@")) {
			Ok(Some(i)) => verdict(Rules.check_tag(loaded.program, i, text))
			Ok(None) => "ok"
			Err(_) => not_a_type
		}
	} else if ty.starts_with("=") {
		name = ty.drop_prefix("=")
		match (rule_of(name), loaded.schema) {
			(Err(_), _) => not_a_type
			(_, Resolved(schema)) => Whole.decode(schema, name, text)
			(_, Unresolved(code)) => "err ${code}"
			(_, NotNeeded) => "err not-resolved"
		}
	} else {
		match rule_of(ty) {
			Ok(Some(i)) =>
				match value_of(ty, text) {
					Ok(v) => verdict(Rules.check(loaded.program, i, v))
					Err(e) => "no ${Whole.hex(e.reason)}"
				}
			Ok(None) => "ok"
			Err(_) => not_a_type
		}
	}
}

## `ty("text")`.
value_of : Str, Str -> Try(Value, Value.ValueError)
value_of = |ty, text| Value.tag_with(ty, [Value.text_with(text, Value.unlimited)?], Value.unlimited)

## Lowercase hex only: an odd length or another character is no hex.
unhex : Str -> Try(List(U8), [BadHex])
unhex = |h| {
	digit = |c| if (c >= '0' and c <= '9') Ok(c - '0') else if (c >= 'a' and c <= 'f') Ok(c - 'a' + 10) else Err(BadHex)
	b = h.to_utf8()
	if b.len() % 2 != 0 {
		return Err(BadHex)
	}
	var $out = List.with_capacity(b.len() // 2)
	var $i = 0.U64
	while $i < b.len() {
		hi = digit(b.get($i) ?? 'x')?
		lo = digit(b.get($i + 1) ?? 'x')?
		$out = $out.append(hi * 16 + lo)
		$i = $i + 2
	}
	Ok($out)
}

# ── the helper's values ──────────────────────────────────────

## `Failed("CODE")`, or `Loaded { program, types, schema }` (see rule_compile).
loaded_of : Value -> Try(Loaded, Str)
loaded_of = |v| match v.view() {
	Tag("Failed", [code]) => Err(text_of(code))
	Tag("Loaded", [r]) => {
		fs = fields(r)
		program = program_of(field(fs, "program"))
		types = Decode.fields_of(fields(field(fs, "types")).map(|(name, rule)| (name, rule_index(rule))))
		schema = match field(fs, "schema").view() {
			Tag("Unresolved", [code]) => Unresolved(text_of(code))
			Tag("Resolved", [s]) => {
				sf = fields(s)
				named = fields(field(sf, "named")).map(|(name, i)| (name, number_of(i)))
				instances = items(field(sf, "instances")).map(
					|i| {
						f = fields(i)
						{ id: text_of(field(f, "id")), rule: rule_index(field(f, "rule")), body: field(f, "body") }
					},
				)
				Resolved(Whole.schema({ program: program_of(field(sf, "program")), named, instances }))
			}
			_ => NotNeeded
		}
		Ok({ program, types, schema })
	}
	_ => Err("no-compiled-rules")
}

program_of : Value -> Rules.Program
program_of = |v| match v.view() {
	# A file without rules.
	Bytes([]) => Rules.empty
	Bytes(b) => match Rules.load(b) {
		Ok(program) => program
		Err(BadProgram) => crash "the program does not load"
	}
	_ => crash "no program"
}

rule_index : Value -> [None, Some(U64)]
rule_index = |v| match v.view() {
	Tag("Some", [i]) => Some(number_of(i))
	_ => None
}

fields : Value -> List((Str, Value))
fields = |v| match v.view() {
	Rec(fs) => fs
	_ => []
}

field : List((Str, Value)), Str -> Value
field = |fs, key| match fs.find_first(|(k, _)| k == key) {
	Ok((_, x)) => x
	Err(_) => Value.bool(Bool.False)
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

number_of : Value -> U64
number_of = |v| match v.view() {
	Num(n) => U64.from_str(n) ?? 0
	_ => 0
}
