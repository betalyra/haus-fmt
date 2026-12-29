#!/usr/bin/env python3
"""Generate roc/json-test/ from the JSON suite (test-suite/json, spec §16).

`haus-gen roc --json` writes SchemaBased.roc for
test-suite/json/schema-based.schema.haus, and JsonTest.roc gets one `expect`
per case of schema-based.cases.haus, self-describing.cases.haus and
import.cases.haus, and one per valid/NAME.jsonl of the conformance suite
(each a self-describing case: JSON Lines, one envelope per value of the
file). The cases files are embedded as they are and parsed by the
test. Each schema of test-suite/schema is also generated with JSON
(NAMEJson.roc), so that the JSON code of every kind of type compiles. Needs
Rust (cargo) for haus-gen. Re-run after changing test-suite/ or roc.rs:

    python3 roc/scripts/gen_json_conformance.py
    cd roc/json-test && roc test main.roc
"""
import re
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SUITE = ROOT / "test-suite"
OUT = ROOT / "roc" / "json-test"


def pascal(s: str) -> str:
    return "".join(w[:1].upper() + w[1:] for w in re.split(r"[^A-Za-z0-9]+", s) if w)


def snake(s: str) -> str:
    """Like `snake` in rust/haus-build/src/roc.rs: `IntPair` → `int_pair`."""
    out = ""
    for i, c in enumerate(s):
        if c.isascii() and c.isupper():
            if i > 0 and not out.endswith("_"):
                out += "_"
            out += c.lower()
        elif c.isascii() and c.isalnum():
            out += c
        elif out and not out.endswith("_"):
            out += "_"
    return out


def roc_str(s: str) -> str:
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"').replace("$", "\\$") + '"'


def haus_gen(*args: str) -> str:
    """The module haus-gen writes for these arguments."""
    return subprocess.run(
        ["cargo", "run", "-q", "--manifest-path", str(ROOT / "rust" / "Cargo.toml"), "-p", "haus-fmt-build", "--bin", "haus-gen", "--", *args],
        check=True,
        stdout=subprocess.PIPE,
        encoding="utf-8",
    ).stdout


def cases(path: Path) -> list[str]:
    """The cases of a file, one per line in the suite, each with an `expect`
    that shows it. The cases after them, added since the module was generated
    or spread over several lines, run too, in one `expect` (`cases_after`),
    which fails if there are fewer cases than there were."""
    return [l.strip() for l in path.read_text(encoding="utf-8").splitlines() if re.match(r"\s*(Ok|Err|Read)\s*\{", l)]


OUT.mkdir(exist_ok=True)
modules = ["SchemaBased"]
schema_based = SUITE / "json" / "schema-based.schema.haus"
(OUT / "SchemaBased.roc").write_text(haus_gen("roc", str(schema_based), "--module", "SchemaBased", "--json"), encoding="utf-8")
# Every kind of type, with JSON: these only have to compile.
# many-types.schema.haus (10,001 types) is left out, as in gen_schema_conformance.py, and so is
# compiled.schema.haus: with its chain of 300 generic types and their JSON functions in one module,
# Roc's compiler (0.1.0) takes the type variable of a later declaration for an undeclared one.
LEFT_OUT = {"many-types.schema.haus", "compiled.schema.haus"}
for schema in sorted(s for s in (SUITE / "schema").glob("*.schema.haus") if s.name not in LEFT_OUT):
    module = pascal(schema.name.removesuffix(".schema.haus")) + "Json"
    modules.append(module)
    (OUT / f"{module}.roc").write_text(haus_gen("roc", str(schema), "--module", module, "--json"), encoding="utf-8")

types = [t for t in re.findall(r"^type\s+([A-Z][A-Za-z0-9_]*)\s*=", schema_based.read_text(encoding="utf-8"), re.M)]
write_arms = "".join(f"\t{roc_str(t)} => writings(SchemaBased.decode_{snake(t)}(v), SchemaBased.to_json_{snake(t)})\n" for t in types)
read_arms = "".join(
    f"\t{roc_str(t)} => encoded(SchemaBased.from_json_{snake(t)}(j), SchemaBased.encode_{snake(t)})\n" for t in types
)

imports, tests = [], []
for name, kind in [("schema-based", "schema_based"), ("self-describing", "self_describing"), ("import", "imported")]:
    path = SUITE / "json" / f"{name}.cases.haus"
    src = f"{name.replace('-', '_')}_cases"
    imports.append(f'import "../../test-suite/json/{path.name}" as {src} : Str')
    lines = cases(path)
    tests.append(f"# json/{path.name}: at least {len(lines)} cases\nexpect JsonTest.cases_after({src}, {len(lines)}, JsonTest.{kind})")
    tests.extend(f"# {line}\nexpect JsonTest.{kind}({src}, {i})" for i, line in enumerate(lines))
# The depth of the value read from schema-based JSON (spec §16, "Limits"): `Loop`
# is a level per `Some`; `OptLoop` (`Maybe Loop`) one more, as its own `Some`
# is the `Loop` itself.
for ty, n in [("Loop", 256), ("OptLoop", 255)]:
    tests.append(
        f"# {ty}: {n} nested Somes read, {n + 1} don't\n"
        f'expect JsonTest.somes("{ty}", {n}) == Ok({{}})\n'
        f'expect JsonTest.somes("{ty}", {n + 1}) == Err("nesting deeper than 256 levels")'
    )
# A record case is the same inline (`ParenBox`), by name (`Boxed`), through an
# alias (`AliasBox`) or an applied generic type (`Found`), spec §15: the same JSON,
# and the same Roc record in the case. A type parameter (`GenRec`) is not one.
tests.append(
    """# record cases: the same JSON and Roc record, however the record is written
expect {
	v = parsed("Box { w: 1 }")
	json = written(SchemaBased.decode_boxed(v), SchemaBased.to_json_boxed)
	other_forms = written(SchemaBased.decode_paren_box(v), SchemaBased.to_json_paren_box) == json and written(SchemaBased.decode_alias_box(v), SchemaBased.to_json_alias_box) == json
	json == Ok("{\\"_tag\\":\\"Box\\",\\"w\\":1}") and other_forms
}
expect {
	v = parsed("Box { w: 1 }")
	boxed = match SchemaBased.decode_boxed(v) {
		Ok(Box(r)) => Ok(r)
		_ => Err({})
	}
	paren = match SchemaBased.decode_paren_box(v) {
		Ok(Box(r)) => Ok(r)
		_ => Err({})
	}
	alias = match SchemaBased.decode_alias_box(v) {
		Ok(Box(r)) => Ok(r)
		_ => Err({})
	}
	boxed == Ok({ w: 1 }) and paren == boxed and alias == boxed
}
expect written(SchemaBased.decode_found(parsed("Found { items: [1] }")), SchemaBased.to_json_found) == Ok("{\\"_tag\\":\\"Found\\",\\"items\\":[1]}")
expect written(SchemaBased.decode_gen_rec(parsed("Box { w: 1 }")), SchemaBased.to_json_gen_rec) == Ok("{\\"_tag\\":\\"Box\\",\\"value\\":{\\"w\\":1}}")
# by name, any payload but one record is the wrong payload, as inline
expect [SchemaBased.decode_boxed(parsed("Box(1)")), SchemaBased.decode_boxed(parsed("Box")), SchemaBased.decode_boxed(parsed("Box(1, 2)"))].map(|r| r.map_ok(|_| {}).map_err(|e| e.code)) == [Err("wrong-payload"), Err("wrong-payload"), Err("wrong-payload")]"""
)
# JSON Lines of self-describing JSON (lines.cases.haus): every case in one
# `expect`, which reports each failing case, so the file can change without
# regenerating this module.
imports.append('import "../../test-suite/json/lines.cases.haus" as lines_cases : Str')
tests.append("# json/lines.cases.haus\nexpect JsonTest.lines(lines_cases)")
for path in sorted((SUITE / "valid").glob("*.haus")):
    name = "valid_" + re.sub(r"[^a-z0-9]", "_", path.stem.lower())
    imports.append(f'import "../../test-suite/valid/{path.name}" as {name} : List(U8)')
    imports.append(f'import "../../test-suite/valid/{path.stem}.jsonl" as {name}_jsonl : List(U8)')
    tests.append(f"# valid/{path.stem}.jsonl\nexpect JsonTest.valid({name}, {name}_jsonl)")

(OUT / "main.roc").write_text(
    "# GENERATED by roc/scripts/gen_json_conformance.py. Do not edit.\n"
    f"package [JsonTest, {', '.join(modules)}] {{ haus: \"../package/main.roc\" }}\n",
    encoding="utf-8",
)
(OUT / "JsonTest.roc").write_text(
    "# GENERATED by roc/scripts/gen_json_conformance.py from test-suite/json/. Do not edit.\n"
    "import haus.Value\n"
    "import haus.Decode\n"
    "import haus.Encode\n"
    "import haus.ErrorCode\n"
    "import haus.JsonValue\n"
    "import haus.ToJson\n"
    "import SchemaBased\n"
    + "\n".join(imports)
    + """

JsonTest := [].{
	## A cases file has at least `known` cases, and those after them pass `check`.
	cases_after : Str, U64, (Str, U64 -> Bool) -> Bool
	cases_after = |cases, known, check| {
		n = Value.parse_all(cases).map_ok(|values| values.len()) ?? 0
		var $ok = known > 0 and n >= known
		var $i = known
		while $i < n {
			$ok = check(cases, $i) and $ok
			$i = $i + 1
		}
		$ok
	}

	## Case `i` of schema-based.cases.haus (spec §16.3): `Ok { type, input,
	## json, output?, secrets? }` writes the decoded `input` as `json`, its
	## secrets revealed, and reading `json` gives a value that encodes to
	## `output` (or `input`); writing without revealing them fails at one of
	## `secrets`, or gives `json` if there are none; `Read { type, json,
	## output }` reads `json` as `output`; `Err { type, json, code }`
	## doesn't read, and fails with the error code `code` (spec §17), at the
	## place `path` in the JSON when the case gives one (§16.3 "Places");
	## `Err { type, input, code, path }`: `input` decodes, and can't be written.
	schema_based : Str, U64 -> Bool
	schema_based = |cases, i| report(schema_based_case(cases, i))

	## Case `i` of self-describing.cases.haus (spec §16.2): `Ok { input, json }`
	## writes `input` as `json` and reads it back; `Err { json, code }` doesn't
	## read, with the error code `code`.
	self_describing : Str, U64 -> Bool
	self_describing = |cases, i| report(self_describing_case(cases, i))

	## Case `i` of import.cases.haus (spec §16.1): `Read { json, output }`
	## reads `json` as `output`; `Err { json, code }` doesn't read, with the
	## error code `code`.
	imported : Str, U64 -> Bool
	imported = |cases, i| report(import_case(cases, i))

	## A valid file of the conformance suite and its NAME.jsonl: its values
	## as self-describing JSON Lines, both ways.
	valid : List(U8), List(U8) -> Bool
	valid = |haus, jsonl| report(valid_case(haus, jsonl))

	## Every case of lines.cases.haus (spec §16, "Streams"), read with
	## `JsonValue.from_haus_json_lines`: `Ok { json, output }` reads the
	## values `output`; `Err { json, code, path? }` fails with `code`, at
	## `path` when the case gives one (starting with the line's index).
	lines : Str -> Bool
	lines = |cases| match Value.parse_all(cases) {
		Ok(all) => {
			failures = all.keep_oks(
				|c| match lines_case(c) {
					Ok({}) => Err({})
					Err(reason) => Ok("${form(c)}: ${reason}")
				},
			)
			if failures.is_empty() {
				!all.is_empty()
			} else {
				dbg failures
				False
			}
		}
		Err(e) => {
			dbg e.reason
			False
		}
	}

	## Reading `n` nested `{"_tag": "Some", "value": …}` around
	## `{"_tag": "None"}` with the type `ty` (`Loop`, `OptLoop`). The haus
	## value must nest at most 256 levels (spec §16, "Limits").
	somes : Str, U64 -> Try({}, Str)
	somes = |ty, n| {
		some = "{\\"_tag\\":\\"Some\\",\\"value\\":"
		close = "}"
		json = "${some.repeat(n)}{\\"_tag\\":\\"None\\"}${close.repeat(n)}"
		read(ty, JsonValue.parse(json).map_err(|e| e.reason)?).map_ok(|_| {}).map_err(Decode.message)
	}
}

schema_based_case : Str, U64 -> Try({}, Str)
schema_based_case = |cases, i| {
	(tag, fields) = case(cases, i)?
	ty = text(fields, "type")?
	if tag == "Err" and value(fields, "json").is_err() {
		return unwritable(write(ty, value(fields, "input")?)?, fields)
	}
	json = text(fields, "json")?
	match tag {
		"Ok" => {
			input = value(fields, "input")?
			got = write(ty, input)?
			revealed = got.revealed.map_err(|e| "can't write it: ${Encode.message(e)}")?
			if same_json(revealed, json)? {
				secrets_refused(got, fields)?
				read_as(ty, json, value(fields, "output") ?? input)
			} else {
				Err("wrote ${revealed}")
			}
		}
		"Read" => read_as(ty, json, value(fields, "output")?)
		_ => {
			match JsonValue.parse(json) {
				Ok(j) => match read(ty, j) {
					Ok(v) => Err("read as ${form(v)}")
					Err(e) => rejected(Err(Decode(e)), fields)
				}
				Err(e) => rejected(Err(Syntax(e)), fields)
			}
		}
	}
}

self_describing_case : Str, U64 -> Try({}, Str)
self_describing_case = |cases, i| {
	(tag, fields) = case(cases, i)?
	json = text(fields, "json")?
	match tag {
		"Ok" => {
			input = value(fields, "input")?
			got = JsonValue.to_haus_json(input)
			if same_json(got, json)? reads_back(json, input) else Err("wrote ${got}")
		}
		_ => rejected(JsonValue.from_haus_json(json), fields)
	}
}

import_case : Str, U64 -> Try({}, Str)
import_case = |cases, i| {
	(tag, fields) = case(cases, i)?
	json = text(fields, "json")?
	match (tag, JsonValue.import_json(json)) {
		("Read", Ok(v)) => {
			want = value(fields, "output")?
			if same(v, want) Ok({}) else Err("read as ${form(v)}")
		}
		("Read", Err(_)) => Err("can't read it")
		(_, result) => rejected(result, fields)
	}
}

## Reading failed with the case's error `code` (spec §17), and at its `path`,
## the place in the JSON (§16.3 "Places"), if the case gives one: an error in
## the JSON text has a line and column, and is at `$` (§8).
rejected : Try(Value, [Syntax(Value.ParseError), Decode(Decode.Error)]), List((Str, Value)) -> Try({}, Str)
rejected = |result, fields| {
	code = text(fields, "code")?
	path = text(fields, "path")
	match result {
		Ok(v) => Err("read as ${form(v)}")
		Err(Syntax(e)) =>
			match path {
				Ok(p) if p != "$" => Err("failed in the JSON text (${e.code} at ${e.line.to_str()}:${e.column.to_str()}), expected ${code} at ${p}")
				_ => same_code(code, e.code, e.reason)
			}
		Err(Decode(e)) => {
			same_code(code, e.code, Decode.message(e))?
			match path {
				Ok(p) if ErrorCode.place(e.path) != p => Err("failed at ${ErrorCode.place(e.path)}, expected ${p}: ${Decode.message(e)}")
				_ => Ok({})
			}
		}
	}
}

same_code : Str, Str, Str -> Try({}, Str)
same_code = |want, got, message| if (got == want) Ok({}) else Err("failed with ${got}, expected ${want}: ${message}")

lines_case : Value -> Try({}, Str)
lines_case = |c| match case_of(c) {
	Ok((tag, fields)) => {
		json = text(fields, "json")?
		# `maxTextLength`: the reader's text limit, for each line.
		limits = match value(fields, "maxTextLength").map_ok(Value.view) {
			Ok(Num(n)) => { ..Value.default_limits, max_text_length: U64.from_str(n).map_err(|_| "a limit that is no number")? }
			_ => Value.default_limits
		}
		read_lines = JsonValue.from_haus_json_lines_with(json, limits)
		match (tag, read_lines) {
			("Ok", Ok(got)) => {
				output = value(fields, "output")?
				want = match output.view() {
					Arr(items) => items
					_ => return Err("a case whose output isn't an array")
				}
				if got.len() == want.len() and got.map2(want, same).all(|equal| equal) {
					Ok({})
				} else {
					Err("read as [${Str.join_with(got.map(form), ", ")}]")
				}
			}
			("Ok", Err(Syntax(e))) => Err("failed with ${e.code} at ${e.line.to_str()}:${e.column.to_str()}")
			("Ok", Err(Decode(e))) => Err("failed with ${e.code} at ${ErrorCode.place(e.path)}")
			(_, result) => rejected(result.map_ok(|values| Value.arr(values) ?? Value.bool(False)), fields)
		}
	}
	Err(_) => Err("not a case")
}

valid_case : List(U8), List(U8) -> Try({}, Str)
valid_case = |haus, jsonl| {
	values = Value.parse_bytes(haus).map_err(|e| e.reason)?
	want = Str.from_utf8(jsonl).map_err(|_| "the JSON Lines aren't UTF-8")?
	got = JsonValue.to_haus_json_lines(values)
	want_lines = JsonValue.lines(want).map_err(|e| "${want}: ${e.reason}")?
	got_lines = JsonValue.lines(got).map_err(|e| "${got}: ${e.reason}")?
	if want_lines.map(sorted) != got_lines.map(sorted) {
		return Err("wrote ${got}")
	}
	match JsonValue.from_haus_json_lines(want) {
		Ok(back) if back.len() == values.len() and back.map2(values, same).all(|equal| equal) => Ok({})
		Ok(back) => Err("read as ${Str.join_with(back.map(form), ", ")}")
		Err(_) => Err("can't read it")
	}
}

## Reading the self-describing `json` gives a value equal to `want`.
reads_back : Str, Value -> Try({}, Str)
reads_back = |json, want| match JsonValue.from_haus_json(json) {
	Ok(v) if same(v, want) => Ok({})
	Ok(v) => Err("read as ${form(v)}")
	Err(_) => Err("can't read it")
}

## Decode `v` with the type `ty` of schema-based.schema.haus, and write the result as schema-based JSON.
write : Str, Value -> Try(Writings, Str)
write = |ty, v| match ty {
"""
    + write_arms
    + """	_ => Err("no type ${ty}")
}

## Read `j` with the type `ty` of schema-based.schema.haus, and encode the result.
read : Str, JsonValue -> Try(Value, Decode.Error)
read = |ty, j| match ty {
"""
    + read_arms
    + """	_ => Decode.fail("no-type", "no type ${ty}")
}

form : Value -> Str
form = Encode.canonical

## Whether two values are equal (spec §2).
same : Value, Value -> Bool
same = Encode.equals

## The value read, encoded as haus.
encoded : Try(a, Decode.Error), (a, Encode.Encoder -> Try(Encode.Encoded(Value), Encode.Error)) -> Try(Value, Decode.Error)
encoded = |read_value, encode| Encode.value(read_value?, Encode.reveal_secrets(encode)).map_err(|e| { code: e.code, reason: e.reason, path: e.path, detail: None })

## A value written as JSON text, revealing its secrets (spec §15, "Encoding a secret"), and not.
Writings : { revealed : Try(Str, Encode.Error), refusing : Try(Str, Encode.Error) }

writings : Try(a, Decode.Error), (a, Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)) -> Try(Writings, Str)
writings = |decoded, to_json| {
	x = decoded.map_err(|e| "can't decode the input: ${Decode.message(e)}")?
	Ok({ revealed: ToJson.to_str(x, Encode.reveal_secrets(to_json)), refusing: ToJson.to_str(x, to_json) })
}

## Writing failed with the case's `code`, at its `path` in the haus value.
unwritable : Writings, List((Str, Value)) -> Try({}, Str)
unwritable = |got, fields| {
	want = "${text(fields, "code")?} at ${text(fields, "path")?}"
	match got.revealed {
		Ok(json) => Err("wrote ${json}, expected ${want}")
		Err(e) => {
			failed = "${e.code} at ${ErrorCode.place(e.path)}"
			if failed == want Ok({}) else Err("failed with ${failed}, expected ${want}: ${Encode.message(e)}")
		}
	}
}

## Writing without revealing secrets: `cannot-encode` at one of the case's
## `secrets`, or, if the value holds none, the same JSON.
secrets_refused : Writings, List((Str, Value)) -> Try({}, Str)
secrets_refused = |got, fields| {
	secrets = value(fields, "secrets").map_ok(|v| Decode.list(v, Decode.str)) ?? Ok([])
	match (secrets, got.refusing) {
		(Ok([]), Ok(json)) if Ok(json) == got.revealed.map_err(|_| {}) => Ok({})
		(Ok([]), Err(e)) => Err("holds no secret, but failed with ${Encode.message(e)}")
		(Ok(places), Err(e)) if e.code == ErrorCode.cannot_encode and places.contains(ErrorCode.place(e.path)) => Ok({})
		(Ok(places), Err(e)) => Err("failed with ${e.code} at ${ErrorCode.place(e.path)}, expected cannot-encode at ${Str.join_with(places, " or ")}")
		(Ok(_), Ok(json)) => Err("wrote ${json} without revealing its secrets")
		(Err(_), _) => Err("a case whose secrets aren't a list of places")
	}
}

## The decoded value written as JSON text.
written : Try(a, Decode.Error), (a, Encode.Encoder -> Try(Encode.Encoded(JsonValue), Encode.Error)) -> Try(Str, Str)
written = |decoded, to_json| match decoded {
	Ok(x) => match ToJson.value(x, to_json) {
		Ok(j) => JsonValue.to_str(j).map_err(Encode.message)
		Err(e) => Err("can't write it: ${Encode.message(e)}")
	}
	Err(e) => Err("can't decode the input: ${Decode.message(e)}")
}

## Reading `json` with `ty` gives a value equal to `want`.
read_as : Str, Str, Value -> Try({}, Str)
read_as = |ty, json, want| {
	j = JsonValue.parse(json).map_err(|e| "can't parse the JSON: ${e.reason}")?
	got = read(ty, j).map_err(Decode.message)?
	if same(got, want) Ok({}) else Err("read as ${form(got)}")
}

## Whether two JSON texts are the same data: member order and whitespace
## don't matter, numbers compare by their text.
same_json : Str, Str -> Try(Bool, Str)
same_json = |a, b| {
	x = JsonValue.parse(a).map_err(|e| "${a}: ${e.reason}")?
	y = JsonValue.parse(b).map_err(|e| "${b}: ${e.reason}")?
	Ok(sorted(x) == sorted(y))
}

## JSON with every object's members sorted by name.
sorted : JsonValue -> JsonValue
sorted = |j| match j {
	Array(items) => Array(items.map(sorted))
	Object(members) => Object(members.map(|(k, v)| (k, sorted(v))).sort_with(|(a, _), (b, _)| compare(a.to_utf8(), b.to_utf8())))
	other => other
}

compare : List(U8), List(U8) -> [Before, Same, After]
compare = |a, b| {
	var $i = 0
	while $i < a.len() and $i < b.len() {
		x = a.get($i) ?? 0
		y = b.get($i) ?? 0
		if x < y {
			return Before
		}
		if x > y {
			return After
		}
		$i = $i + 1
	}
	if (a.len() < b.len()) Before else if (a.len() > b.len()) After else Same
}

## Case `i` of a cases file: its tag and fields.
case : Str, U64 -> Try((Str, List((Str, Value))), Str)
case = |cases, i| match Value.parse_all(cases) {
	Ok(values) => match values.get(i).map_ok(case_of) {
		Ok(Ok(found)) => Ok(found)
		_ => Err("no case ${i.to_str()}")
	}
	Err(e) => Err("the cases don't parse: ${e.reason}")
}

value : List((Str, Value)), Str -> Try(Value, Str)
value = |fields, key| match fields.find_first(|(k, _)| k == key) {
	Ok((_, v)) => Ok(v)
	Err(_) => Err("a case without ${key}")
}

## A case, `Ok { … }` or `Err { … }`: its tag and its fields.
case_of : Value -> Try((Str, List((Str, Value))), [NotACase])
case_of = |c| match c.view() {
	Tag(tag, [payload]) => match payload.view() {
		Rec(fields) => Ok((tag, fields))
		_ => Err(NotACase)
	}
	_ => Err(NotACase)
}

## The one value of a text.
parsed : Str -> Value
parsed = |source| Value.parse(source) ?? Value.bool(False)

text : List((Str, Value)), Str -> Try(Str, Str)
text = |fields, key| {
	v = value(fields, key)?
	match v.view() {
		Text(s) => Ok(s)
		_ => Err("a case whose ${key} isn't a string")
	}
}

report : Try({}, Str) -> Bool
report = |result| match result {
	Ok({}) => True
	Err(reason) => {
		dbg reason
		False
	}
}

"""
    + "\n\n".join(tests)
    + "\n",
    encoding="utf-8",
)
for f in [OUT / "main.roc", OUT / "JsonTest.roc", *(OUT / f"{m}.roc" for m in modules)]:
    subprocess.run(["roc", "fmt", str(f)], check=True, capture_output=True)
print(f"wrote {OUT.relative_to(ROOT)}: {len(modules)} modules, {len(tests)} expects")
