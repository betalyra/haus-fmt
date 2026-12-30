## The fuzzing runner (../../fuzz/README.md): `runner [--stream] DIR N` parses
## DIR/00000.haus … DIR/{N-1}.haus and prints one line each: `ok <values>` in
## the test-suite JSON encoding, or `err <line> <column> <code> <reason>` with
## the error code of spec §17 (invalid UTF-8 at `0 0`, as the other runners
## that report codes give it). With
## `--stream`, each file goes through the stream reader in chunks (see `chunks`);
## with `--stream-stdin`, one stream is read from standard input in chunks and
## each value dropped once counted (`ok COUNT`, the timing suite's flat-memory
## check); with `--canonical`, `ok` is followed by the canonical form of each value
## (spec §12) as a JSON array of strings. With `--write compact` or
## `--write minimised` (the formatter fuzzer, fuzz/README.md, "Formatters"), each value
## goes through the value writer, `Encode.to_str` or `Encode.minimised`, and
## all of them through the stream writer, `Encode.stream` or
## `Encode.stream_minimised`: `ok {"values": [<line>, …], "stream": …}`, as
## JSON strings; an encoding error is `err 0 0 <code> <reason>`. `--write
## STYLE --stream` (the file is a stream, spec §11) prints the same: the
## stream writers put a comma after every value, a single one too.
##
## `runner --build FILE` (the fuzzer of values built in code, `build` in
## fuzz/README.md) reads build instructions, a case a line (see `build`), builds
## each value with the constructors `Value.num`, `text`, `bytes`, `arr`, `rec`
## and `tag`, and prints `err <code>` if one refuses it, else `ok C H W`: the
## canonical form (`Encode.canonical`, as hex), the hash (`Encode.hash`) and
## the compact writer's text (`Encode.to_str`, as hex); `na` for text that isn't UTF-8 (a lone surrogate), which a `Str`
## can't hold.
##
## `runner --limits FILE` (the limits fuzzer, fuzz/README.md, "Limits") reads a case a
## line, each with limits of its own: see `limits_line`.
app [main!] {
	haus: "../package/main.roc",
	pf: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
}

import pf.OsStr
import pf.Path
import pf.Stdin
import pf.Stdout
import haus.Encode
import haus.ErrorCode
import haus.JsonValue
import haus.Streaming
import haus.Value

main! : List(OsStr) => Try({}, _)
main! = |args| {
	match args.map(|a| OsStr.to_str_try(a) ?? "") {
		["--stream-stdin"] => return stream_stdin!()
		["--build", file] => return lines_of!(file, |l, _| build_line(l))
		["--limits", file] => return lines_of!(file, limits_line)
		_ => {}
	}
	(mode, dir, n) = match args.map(|a| OsStr.to_str_try(a) ?? "") {
		["--stream", d, count] => (Stream, d, U64.from_str(count) ?? 0)
		["--canonical", d, count] => (Canonical, d, U64.from_str(count) ?? 0)
		["--write", "compact", d, count] => (WriteCompact, d, U64.from_str(count) ?? 0)
		["--write", "minimised", d, count] => (WriteMinimised, d, U64.from_str(count) ?? 0)
		# The file is a stream (spec §11): the stream writers already put a comma after every value.
		["--write", "compact", "--stream", d, count] => (WriteCompact, d, U64.from_str(count) ?? 0)
		["--write", "minimised", "--stream", d, count] => (WriteMinimised, d, U64.from_str(count) ?? 0)
		[d, count] => (Parse, d, U64.from_str(count) ?? 0)
		_ => (Parse, "", 0)
	}
	var $i = 0
	while $i < n {
		bytes = Path.unix("${dir}/${pad($i)}.haus").read_bytes!()?
		output = match mode {
			Stream => line(streamed(bytes, $i))
			Canonical => canonical_line(Value.parse_bytes(bytes))
			WriteCompact => write_line(Value.parse_bytes(bytes), Encode.to_str, Encode.stream)
			WriteMinimised => write_line(Value.parse_bytes(bytes), Encode.minimised, Encode.stream_minimised)
			Parse => line(Value.parse_bytes(bytes))
		}
		Stdout.line!(output)?
		$i = $i + 1
	}
	Ok({})
}

line : Try(List(Value), Value.ParseError) -> Str
line = |result| match result {
	Ok(values) => "ok [${Str.join_with(values.map(Value.to_test_json), ",")}]"
	Err(e) => error_line(e)
}

error_line : Value.ParseError -> Str
error_line = |{ code, reason, line: l, column }| {
	# One line per case: line breaks in the reason are written as \n.
	place = if (code == ErrorCode.invalid_utf8) "0 0" else "${l.to_str()} ${column.to_str()}"
	"err ${place} ${code} ${reason.replace_each("\r", "\\r").replace_each("\n", "\\n")}"
}

## `--stream-stdin`: one stream from standard input in chunks through the
## stream reader, each value dropped once counted (the timing suite's
## flat-memory check).
stream_stdin! : () => Try({}, _)
stream_stdin! = || {
	var $reader = Streaming.reader(Streaming.defaults)
	var $count = 0
	var $done = False
	while !$done {
		match Stdin.bytes!() {
			Ok(chunk) =>
				match Streaming.push($reader, chunk) {
					Ok((next, values)) => {
						$reader = next
						$count = $count + values.len()
					}
					Err(e) => {
						Stdout.line!(error_line(e))?
						return Ok({})
					}
				}
			Err(Interrupted) => {}
			Err(EndOfInput) => {
				$done = True
			}
			Err(StdinErr(_)) => {
				Stdout.line!("err 0 0 io stdin read error")?
				return Ok({})
			}
		}
	}
	output = match Streaming.finish($reader) {
		Ok(values) => "ok ${($count + values.len()).to_str()}"
		Err(e) => error_line(e)
	}
	Stdout.line!(output)?
	Ok({})
}

## With `--canonical`: the canonical form of each value (spec §12), as JSON strings.
canonical_line : Try(List(Value), Value.ParseError) -> Str
canonical_line = |result| match result {
	Ok(values) => "ok [${Str.join_with(values.map(|v| quoted(Encode.canonical(v))), ",")}]"
	Err(e) => line(Err(e))
}

## A text of any length as a JSON string.
quoted : Str -> Str
quoted = |text| Value.text_with(text, Value.unlimited).map_ok(Value.to_test_json) ?? "\"\""

## With `--write`: each value through `write` (`Encode.to_str` or
## `Encode.minimised`), and all of them through `stream` (`Encode.stream` or
## `Encode.stream_minimised`), as JSON strings.
write_line : Try(List(Value), Value.ParseError), (Value -> Str), (List(Value) -> Str) -> Str
write_line = |result, write, stream| match result {
	Ok(values) => "ok {\"values\":[${Str.join_with(values.map(|v| quoted(write(v))), ",")}],\"stream\":${quoted(stream(values))}}"
	Err(e) => line(Err(e))
}

## The chunks of case `i`, the same in every runner: chunk k has size
## sizes[(i + k) % 7], so cuts fall inside escapes, comments and UTF-8 sequences.
chunks : List(U8), U64 -> List(List(U8))
chunks = |bytes, i| {
	# The pieces of a text over 1 MiB (`--limits`) are of 64 KiB.
	sizes = if (bytes.len() > 1048576) [65536, 65536, 65536, 65536, 65536, 65536, 65536] else [1, 2, 3, 5, 8, 13, 64]
	var $out = []
	var $at = 0
	var $k = 0
	while $at < bytes.len() {
		size = match sizes.get((i + $k) % 7) {
			Ok(s) => s
			Err(_) => 1
		}
		$out = $out.append(bytes.sublist({ start: $at, len: size }))
		$at = $at + size
		$k = $k + 1
	}
	$out
}

streamed : List(U8), U64 -> Try(List(Value), Value.ParseError)
streamed = |bytes, i| streamed_with(bytes, i, Streaming.defaults)

streamed_with : List(U8), U64, Streaming.Options -> Try(List(Value), Value.ParseError)
streamed_with = |bytes, i, options| {
	var $reader = Streaming.reader(options)
	var $values = []
	for chunk in chunks(bytes, i) {
		(next, completed) = Streaming.push($reader, chunk)?
		$reader = next
		$values = $values.concat(completed)
	}
	Ok($values.concat(Streaming.finish($reader)?))
}

## `--build FILE` and `--limits FILE`: what `one` gives for each line of the file and its index, on a line.
lines_of! : Str, (List(U8), U64 -> Str) => Try({}, _)
lines_of! = |file, one| {
	bytes = Path.unix(file).read_bytes!()?
	var $line = []
	var $i = 0
	for b in bytes {
		if b == '\n' {
			if $line.len() > 0 {
				Stdout.line!(one($line, $i))?
			}
			$line = []
			$i = $i + 1
		} else {
			$line = $line.append(b)
		}
	}
	Ok({})
}

## Case `i` of `--limits`, `DEPTH NUMBERLENGTH EXPONENT TEXTLENGTH KIND HEX`,
## with these limits (spec §7). KIND says what is done with the bytes: `parse`
## (one value), `stream` (in pieces), `json-read` and `json-lines`
## (self-describing JSON), `json-import`, or `write`: parsed with the default
## limits, then encoded as an `Any` with the case's. `ok` and the canonical
## forms, a comma between two; or `err PLACE CODE REASON`, PLACE being
## LINE:COLUMN for haus text, else the path, and after it `:LINE:COLUMN` where
## the error has one.
limits_line : List(U8), U64 -> Str
limits_line = |line_bytes, i| match line_bytes.split_on(' ') {
	[depth, number, exponent, length, kind_bytes, hex] => {
		limits = { max_depth: count(depth), max_number_length: count(number), max_exponent: count(exponent), max_text_length: count(length) }
		kind = Str.from_utf8(kind_bytes) ?? ""
		bytes = unhex(hex)
		if kind == "stream" {
			return match streamed_with(bytes, i, { ..Streaming.defaults, limits }) {
				Ok(vs) => forms(vs)
				Err(e) => at_text("", e)
			}
		}
		match Str.from_utf8(bytes) {
			# Only the function that takes bytes can say which error comes first.
			Err(_) if kind == "parse" => match Value.parse_bytes_with(bytes, limits) {
				Ok(vs) => forms(vs)
				Err(e) => at_text("", e)
			}
			Err(_) => "skip the function takes text"
			Ok(s) => match kind {
				"parse" => match Value.parse_with(s, limits) {
					Ok(v) => forms([v])
					Err(e) => at_text("", e)
				}
				"json-read" => json_line(JsonValue.from_haus_json_with(s, limits).map_ok(|v| [v]))
				"json-import" => json_line(JsonValue.import_json_with(s, limits).map_ok(|v| [v]))
				"json-lines" => json_line(JsonValue.from_haus_json_lines_with(s, limits))
				"write" => match Value.parse(s) {
					Err(e) => at_text("", e)
					Ok(v) => match Encode.value_with(v, Encode.any, limits) {
						Ok(built) => forms([built])
						Err(e) => "err ${ErrorCode.place(e.path)} ${e.code} ${one_line(e.reason)}"
					}
				}
				_ => "crash unknown kind ${kind}"
			}
		}
	}
	_ => "crash bad line"
}

forms : List(Value) -> Str
forms = |values| "ok ${Str.join_with(values.map(Encode.canonical), ",")}"

## An error with a place in the text, `before` its line and column.
at_text : Str, Value.ParseError -> Str
at_text = |before, e| "err ${before}${e.line.to_str()}:${e.column.to_str()} ${e.code} ${one_line(e.reason)}"

json_line : Try(List(Value), [Syntax(Value.ParseError), Decode({ code : Str, reason : Str, path : Str, .. })]) -> Str
json_line = |result| match result {
	Ok(vs) => forms(vs)
	Err(Syntax(e)) => at_text("$:", e)
	Err(Decode(e)) => "err ${ErrorCode.place(e.path)} ${e.code} ${one_line(e.reason)}"
}

one_line : Str -> Str
one_line = |s| s.replace_each("\r", " ").replace_each("\n", " ")

## One case: build instructions in prefix order, separated by spaces. `n:HEX`
## a number from the text of a literal, `s:HEX` a string, `b:HEX` a byte
## string, `a:N` an array of the N values that follow, `r:N` a record of N
## fields (`k:HEX` and a value each), `v:HEX:N` a variant and its N
## arguments; text as hex of generalized UTF-8.
build_line : List(U8) -> Str
build_line = |instructions| {
	tokens = words(instructions)
	if tokens.any(non_str) {
		return "na"
	}
	match build(tokens, 0) {
		Ok((v, _)) => {
			"ok ${to_hex(Encode.canonical(v).to_utf8())} ${Encode.hash(v)} ${to_hex(Encode.to_str(v).to_utf8())}"
		}
		Err(Refused(code)) => "err ${code}"
		Err(NotStr) => "na"
		Err(Bad) => "crash bad instructions"
	}
}

## Why a value wasn't built: a constructor's error code, text that isn't UTF-8, or a line that isn't instructions.
BuildErr : [Refused(Str), NotStr, Bad]

## The value whose instructions start at token `i`, and the token after them.
build : List(List(U8)), U64 -> Try((Value, U64), BuildErr)
build = |tokens, i| {
	token = tokens.get(i) ?? []
	kind = at(token, 0)
	if kind == 'n' {
		Ok((refused(Value.num(text(field(token, 1))?))?, i + 1))
	} else if kind == 's' {
		Ok((refused(Value.text(text(field(token, 1))?))?, i + 1))
	} else if kind == 'b' {
		Ok((refused(Value.bytes(unhex(field(token, 1))))?, i + 1))
	} else if kind == 'a' {
		(items, next) = build_all(tokens, i + 1, count(field(token, 1)))?
		Ok((refused(Value.arr(items))?, next))
	} else if kind == 'v' {
		name = text(field(token, 1))?
		(args, next) = build_all(tokens, i + 1, count(field(token, 2)))?
		Ok((refused(Value.tag(name, args))?, next))
	} else if kind == 'r' {
		n = count(field(token, 1))
		var $fields = []
		var $at = i + 1
		var $k = 0
		while $k < n {
			key_token = tokens.get($at) ?? []
			if at(key_token, 0) != 'k' {
				return Err(Bad)
			}
			key = text(field(key_token, 1))?
			(v, next) = build(tokens, $at + 1)?
			$fields = $fields.append((key, v))
			$at = next
			$k = $k + 1
		}
		Ok((refused(Value.rec($fields))?, $at))
	} else {
		Err(Bad)
	}
}

## The `n` values whose instructions start at token `start`, and the token after them.
build_all : List(List(U8)), U64, U64 -> Try((List(Value), U64), BuildErr)
build_all = |tokens, start, n| {
	var $items = []
	var $at = start
	var $k = 0
	while $k < n {
		(v, next) = build(tokens, $at)?
		$items = $items.append(v)
		$at = next
		$k = $k + 1
	}
	Ok(($items, $at))
}

## A value a constructor built, or its code.
refused : Try(Value, Value.ValueError) -> Try(Value, BuildErr)
refused = |built| built.map_err(|{ code, reason: _ }| Refused(code))

## The words of a line.
words : List(U8) -> List(List(U8))
words = |bytes| {
	var $out = []
	var $word = []
	for b in bytes {
		if b == ' ' {
			if $word.len() > 0 {
				$out = $out.append($word)
			}
			$word = []
		} else {
			$word = $word.append(b)
		}
	}
	if $word.len() > 0 {
		$out = $out.append($word)
	}
	$out
}

## Part `i` of a token, its parts separated by `:`.
field : List(U8), U64 -> List(U8)
field = |token, i| {
	var $parts = []
	var $cur = []
	for b in token {
		if b == ':' {
			$parts = $parts.append($cur)
			$cur = []
		} else {
			$cur = $cur.append(b)
		}
	}
	$parts = $parts.append($cur)
	$parts.get(i) ?? []
}

## Whether a token's text isn't UTF-8: a `Str` can't hold it.
non_str : List(U8) -> Bool
non_str = |token| {
	kind = at(token, 0)
	if kind == 'n' or kind == 's' or kind == 'k' or kind == 'v' {
		match Str.from_utf8(unhex(field(token, 1))) {
			Ok(_) => False
			Err(_) => True
		}
	} else {
		False
	}
}

## The text of hex UTF-8.
text : List(U8) -> Try(Str, BuildErr)
text = |hex| match Str.from_utf8(unhex(hex)) {
	Ok(s) => Ok(s)
	Err(_) => Err(NotStr)
}

count : List(U8) -> U64
count = |digits| U64.from_str(Str.from_utf8(digits) ?? "") ?? 0

unhex : List(U8) -> List(U8)
unhex = |hex| {
	var $out = []
	var $i = 0
	while $i + 1 < hex.len() {
		$out = $out.append(nibble(at(hex, $i)) * 16 + nibble(at(hex, $i + 1)))
		$i = $i + 2
	}
	$out
}

nibble : U8 -> U8
nibble = |c| if (c >= 'a') c - 'a' + 10 else c - '0'

to_hex : List(U8) -> Str
to_hex = |bytes| {
	var $out = []
	for b in bytes {
		$out = $out.append(hex_char(b // 16)).append(hex_char(b % 16))
	}
	Str.from_utf8($out) ?? ""
}

hex_char : U8 -> U8
hex_char = |d| if (d < 10) d + '0' else d - 10 + 'a'

at : List(U8), U64 -> U8
at = |s, i| match s.get(i) {
	Ok(b) => b
	Err(_) => 0
}

## 7 → "00007"
pad : U64 -> Str
pad = |i| {
	s = i.to_str()
	"${Str.repeat("0", 5 - s.count_utf8_bytes())}${s}"
}
