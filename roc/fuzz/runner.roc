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
## `--write minimised` (the formatter fuzzer, `main.ts --format`), each value
## goes through the value writer, `Encode.to_str` or `Encode.minimised`, and
## all of them through the stream writer, `Encode.stream` or
## `Encode.stream_minimised`: `ok {"values": [<line>, …], "stream": …}`, as
## JSON strings; an encoding error is `err 0 0 <code> <reason>`. `--write
## STYLE --stream` (the file is a stream, spec §11) prints the same: the
## stream writers put a comma after every value, a single one too.
##
## `runner --build FILE` (the fuzzer of values built in code, `main.ts
## --build`) reads build instructions, a case a line (see `build`), builds
## each value with the constructors `Value.num`, `text`, `bytes`, `arr`, `rec`
## and `tag`, and prints `err <code>` if one refuses it, else `ok C H W`: the
## canonical form (`Encode.canonical`, as hex), the hash (`Encode.hash`) and
## the compact writer's text (`Encode.to_str`, as hex), each `!<code>` if it
## fails; `na` for text that isn't UTF-8 (a lone surrogate), which a `Str`
## can't hold.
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
import haus.Streaming
import haus.Value

main! : List(OsStr) => Try({}, _)
main! = |args| {
	match args.map(|a| OsStr.to_str_try(a) ?? "") {
		["--stream-stdin"] => return stream_stdin!()
		["--build", file] => return build_file!(file)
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
	Ok(values) => "ok [${Str.join_with(values.map(|v| Value.to_test_json(Value.text(Encode.canonical(v) ?? "(no canonical form)"))), ",")}]"
	Err(e) => line(Err(e))
}

## With `--write`: each value through `write` (`Encode.to_str` or
## `Encode.minimised`), and all of them through `stream` (`Encode.stream` or
## `Encode.stream_minimised`), as JSON strings.
write_line : Try(List(Value), Value.ParseError), (Value -> Try(Str, Encode.Error)), (List(Value) -> Try(Str, Encode.Error)) -> Str
write_line = |result, write, stream| match result {
	Ok(values) =>
		match (write_all(values, write), stream(values)) {
			(Ok(lines), Ok(text)) => {
				written = Str.join_with(lines.map(|l| Value.to_test_json(Value.text(l))), ",")
				"ok {\"values\":[${written}],\"stream\":${Value.to_test_json(Value.text(text))}}"
			}
			(Err({ code, reason, path: _ }), _) | (_, Err({ code, reason, path: _ })) => "err 0 0 ${code} ${reason.replace_each("\r", "\\r").replace_each("\n", "\\n")}"
		}
	Err(e) => line(Err(e))
}

write_all : List(Value), (Value -> Try(Str, Encode.Error)) -> Try(List(Str), Encode.Error)
write_all = |values, write| {
	var $lines = []
	for v in values {
		$lines = $lines.append(write(v)?)
	}
	Ok($lines)
}

## The chunks of case `i`, the same in every runner: chunk k has size
## sizes[(i + k) % 7], so cuts fall inside escapes, comments and UTF-8 sequences.
chunks : List(U8), U64 -> List(List(U8))
chunks = |bytes, i| {
	sizes = [1, 2, 3, 5, 8, 13, 64]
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
streamed = |bytes, i| {
	var $reader = Streaming.reader(Streaming.defaults)
	var $values = []
	for chunk in chunks(bytes, i) {
		(next, completed) = Streaming.push($reader, chunk)?
		$reader = next
		$values = $values.concat(completed)
	}
	Ok($values.concat(Streaming.finish($reader)?))
}

## `--build FILE`: a line printed for each line of the file.
build_file! : Str => Try({}, _)
build_file! = |file| {
	bytes = Path.unix(file).read_bytes!()?
	var $line = []
	for b in bytes {
		if b == '\n' {
			if $line.len() > 0 {
				Stdout.line!(build_line($line))?
			}
			$line = []
		} else {
			$line = $line.append(b)
		}
	}
	Ok({})
}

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
			c = part(Encode.canonical(v), |s| to_hex(s.to_utf8()))
			h = part(Encode.hash(v), |s| s)
			w = part(Encode.to_str(v), |s| to_hex(s.to_utf8()))
			"ok ${c} ${h} ${w}"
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
		match Value.num(text(field(token, 1))?) {
			Ok(v) => Ok((v, i + 1))
			Err({ code, .. }) => Err(Refused(code))
		}
	} else if kind == 's' {
		Ok((Value.text(text(field(token, 1))?), i + 1))
	} else if kind == 'b' {
		Ok((Value.bytes(unhex(field(token, 1))), i + 1))
	} else if kind == 'a' {
		(items, next) = build_all(tokens, i + 1, count(field(token, 1)))?
		Ok((Value.arr(items), next))
	} else if kind == 'v' {
		name = text(field(token, 1))?
		(args, next) = build_all(tokens, i + 1, count(field(token, 2)))?
		match Value.tag(name, args) {
			Ok(v) => Ok((v, next))
			Err({ code, .. }) => Err(Refused(code))
		}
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
		match Value.rec($fields) {
			Ok(v) => Ok((v, $at))
			Err({ code, .. }) => Err(Refused(code))
		}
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

## A writer's text shown by `show`, or `!<code>`.
part : Try(Str, Encode.Error), (Str -> Str) -> Str
part = |result, show| match result {
	Ok(s) => show(s)
	Err({ code, .. }) => "!${code}"
}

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
