## Streams (spec §6): a file of values, each followed by a comma, read as
## the values arrive.
##
## The reader does no I/O: push chunks of bytes, split anywhere, and get
## every value that is complete. Memory holds the current value, not the
## stream. The same reader as the TypeScript and Rust bindings.
##
##     var $reader = Streaming.reader(Streaming.defaults)
##     (next, values) = Streaming.push($reader, chunk)?
##     $reader = next
##     …
##     last = Streaming.finish($reader)?
##
## Values and errors come in the order of the stream, however it is cut into
## chunks: each value as soon as its comma is there, and an error after the
## values before it. Bytes that aren't UTF-8 are an error when the reader
## meets them, not when the value they are in ends.
import ErrorCode
import Value

Streaming := [].{

	## A reader's state. `buf` is the current value's text so far, valid
	## UTF-8; `partial` the start of a character whose last bytes are still
	## to come (at most 3); `open` the closing bracket of each bracket open in
	## it; `failed` the error found after the values that the last `push` gave.
	Reader : {
		buf : List(U8),
		partial : List(U8),
		scanned : U64,
		chars : U64,
		mode : Mode,
		open : List(U8),
		origin : Pos,
		started : Bool,
		failed : Try({}, Value.ParseError),
		options : Options,
	}

	## `limits`: the parser's limits for each value (spec §7, see
	## `Value.Limits`). The text limit counts everything between two commas,
	## whitespace and comments included, so a stream of any length is read.
	## `require_terminator`: a stream that ends without a comma after its last
	## value is reported as cut off (recommended for network streams).
	##
	##     Streaming.reader({ ..Streaming.defaults, limits: { ..Value.default_limits, max_depth: 64 } })
	Options : { limits : Value.Limits, require_terminator : Bool }

	defaults : Options
	defaults = { limits: Value.default_limits, require_terminator: False }

	reader : Options -> Reader
	reader = |options| {
		buf: [],
		partial: [],
		scanned: 0,
		chars: 0,
		mode: Normal,
		open: [],
		origin: { line: 1, column: 1 },
		started: False,
		failed: Ok({}),
		options,
	}

	## Add a chunk; returns the reader and the values the chunk completed: each
	## one whose comma has arrived, without waiting for what follows it. An
	## error after a value doesn't hide the value: `push` gives the values, and
	## the next `push` or `finish` fails with the error (`push(reader, [])`
	## asks for it without waiting for more input).
	## Fails at once if `options.limits` has a deeper `max_depth` than
	## `Value.max_supported_depth`.
	push : Reader, List(U8) -> Try((Reader, List(Value)), Value.ParseError)
	push = |state, chunk| {
		supported(state.options.limits)?
		state.failed?
		(text, rest) = split_utf8(state.partial.concat(chunk))
		partial = match rest {
			Partial(bytes) => bytes
			_ => []
		}
		# Nothing follows the text before an invalid byte.
		(read, values) = read_values(start({ ..state, buf: state.buf.concat(text), partial }), rest == Invalid)
		next = if (rest == Invalid) or_failed(read, invalid_utf8(read)) else read
		match next.failed {
			Err(e) if values.is_empty() => Err(e)
			_ => Ok((next, values))
		}
	}

	## The input is complete: returns the last value, if it had no comma after it.
	finish : Reader -> Try(List(Value), Value.ParseError)
	finish = |state| {
		supported(state.options.limits)?
		state.failed?
		(rest, values) = read_values(state, True)
		rest.failed?
		if !rest.partial.is_empty() {
			return Err(invalid_utf8(rest))
		}
		text = str(rest.buf)
		last = parse_item(rest, text)?
		if !last.is_empty() and rest.options.require_terminator {
			end = after(rest.origin, rest.buf)
			return Err({ code: ErrorCode.stream_truncated, reason: "stream ended without ',' after the last value (truncated?)", line: end.line, column: end.column })
		}
		Ok(values.concat(last))
	}

	## Read a whole input given as chunks.
	all : List(List(U8)) -> Try(List(Value), Value.ParseError)
	all = |chunks| {
		var $state = reader(defaults)
		var $out = []
		for chunk in chunks {
			(next, values) = push($state, chunk)?
			$state = next
			$out = $out.concat(values)
		}
		Ok($out.concat(finish($state)?))
	}
}

## Whether this binding supports `limits` (spec §7), as an error at the start.
supported : Value.Limits -> Try({}, Value.ParseError)
supported = |limits| Value.check_limits(limits).map_err(|reason| { code: ErrorCode.unsupported_depth, reason, line: 1, column: 1 })

## What the scanner is inside of: a string, a byte string, the line of a
## block string's opening quotes, its content, or a comment. It only tracks
## what it needs to find where an item ends (spec §6, "Items"); the parser
## checks everything else.
Mode : [Normal, Text, Bytes, Opening, Block, LineComment, Comment(U64)]

Pos : { line : U64, column : U64 }

## The current value has no more characters than the text limit (spec §7.2).
check_length : Streaming.Reader -> Try({}, Value.ParseError)
check_length = |s| {
	limit = s.options.limits.max_text_length
	if s.chars > limit {
		Err({ code: ErrorCode.text_too_long, reason: "value longer than ${limit.to_str()} characters", line: s.origin.line, column: s.origin.column })
	} else {
		Ok({})
	}
}

## The values in `text`, an item from its start on, whose characters are
## counted already.
parse_item : Streaming.Reader, Str -> Try(List(Value), Value.ParseError)
parse_item = |s, text| Value.parse_rest_with(text, { ..s.options.limits, max_text_length: U64.highest }).map_err(|e| shift(e, s.origin))

## Past a byte order mark at the start of the stream. It is column 1, as in
## the whole-text parser.
start : Streaming.Reader -> Streaming.Reader
start = |s|
	if s.started or s.buf.is_empty() {
		s
	} else if s.buf.starts_with([0xEF, 0xBB, 0xBF]) {
		{ ..s, buf: s.buf.drop_first(3), origin: { ..s.origin, column: 2 }, started: True }
	} else {
		{ ..s, started: True }
	}

## Every value in the buffer whose comma is there, up to the first error, which
## the reader keeps in `failed`. `last`: the input is complete.
read_values : Streaming.Reader, Bool -> (Streaming.Reader, List(Value))
read_values = |state, last| {
	var $s = state
	var $out = []
	while True {
		match next_value($s, last) {
			Ok((s, Complete(value))) => {
				$s = s
				$out = $out.append(value)
			}
			Ok((s, Incomplete)) => return (s, $out)
			Err(e) => return (or_failed($s, e), $out)
		}
	}
}

## `s` failed with `e`, unless it has failed before. A failed reader reads no
## further, so it needs no text.
or_failed : Streaming.Reader, Value.ParseError -> Streaming.Reader
or_failed = |s, e| if (s.failed.is_ok()) { ..s, buf: [], partial: [], failed: Err(e) } else s

## Finds where the current item ends, at the comma after its value or early
## at an error, and parses what is before it.
next_value : Streaming.Reader, Bool -> Try((Streaming.Reader, [Complete(Value), Incomplete]), Value.ParseError)
next_value = |state, last| {
	directive(state)?
	var $s = state
	var $i = $s.scanned
	var $go = True
	while $go and $i < $s.buf.len() {
		b = $s.buf
		c = at(b, $i)
		# `(last or $i + n < b.len())`: is the byte `n` places ahead there (or will it never come)?
		# `Take(n)`: n bytes are part of the value; `Wait` for more input; `Cut`:
		# a comma between values; `End`: an error ends the item early here.
		step = match $s.mode {
			Normal =>
				if c == '/' {
					if !(last or $i + 1 < b.len()) {
						Wait
					} else if at(b, $i + 1) == '/' {
						$s = { ..$s, mode: LineComment }
						Take(2)
					} else if at(b, $i + 1) == '*' {
						$s = { ..$s, mode: Comment(1) }
						Take(2)
					} else {
						Take(1)
					}
				} else if c == '"' {
					if $i > 0 and at(b, $i - 1) == 'x' and !($i > 1 and is_word(at(b, $i - 2))) {
						$s = { ..$s, mode: Bytes }
						Take(1)
					} else if !(last or $i + 2 < b.len()) {
						Wait
					} else if at(b, $i + 1) == '"' and at(b, $i + 2) == '"' {
						$s = { ..$s, mode: Opening }
						Take(3)
					} else {
						$s = { ..$s, mode: Text }
						Take(1)
					}
				} else if c == '{' or c == '[' or c == '(' {
					$s = { ..$s, open: $s.open.append(if (c == '{') '}' else if (c == '[') ']' else ')') }
					Take(1)
				} else if c == '}' or c == ']' or c == ')' {
					if $s.open.last() == Ok(c) {
						$s = { ..$s, open: $s.open.drop_last(1) }
						Take(1)
					} else {
						End
					}
				} else if c == ',' and $s.open.is_empty() {
					Cut
				} else {
					Take(1)
				}
			LineComment => {
				if c == '\n' {
					$s = { ..$s, mode: Normal }
				}
				Take(1)
			}
			Comment(depth) =>
				if (c == '/' or c == '*') and !(last or $i + 1 < b.len()) {
					Wait
				} else if c == '/' and at(b, $i + 1) == '*' {
					$s = { ..$s, mode: Comment(depth + 1) }
					Take(2)
				} else if c == '*' and at(b, $i + 1) == '/' {
					$s = { ..$s, mode: if (depth == 1) Normal else Comment(depth - 1) }
					Take(2)
				} else {
					Take(1)
				}
			Text =>
				if c == '\n' {
					End
				} else if c == '\\' and !(last or $i + 1 < b.len()) {
					Wait
				} else if c == '\\' and at(b, $i + 1) != '\n' {
					Take(1 + character_length(at(b, $i + 1)))
				} else if c == '"' {
					$s = { ..$s, mode: Normal }
					Take(1)
				} else {
					Take(1)
				}
			Bytes =>
				if c == '\n' {
					End
				} else if c == '"' {
					$s = { ..$s, mode: Normal }
					Take(1)
				} else {
					Take(1)
				}
			Opening =>
				if c == ' ' or c == '\t' {
					Take(1)
				} else if c == '\r' and !(last or $i + 1 < b.len()) {
					Wait
				} else if c == '\n' or (c == '\r' and at(b, $i + 1) == '\n') {
					$s = { ..$s, mode: Block }
					Take(if (c == '\n') 1 else 2)
				} else {
					End
				}
			Block =>
				if c == '\\' {
					if ((last or $i + 1 < b.len())) Take(1 + character_length(at(b, $i + 1))) else Wait
				} else if c == '"' {
					if !(last or $i + 2 < b.len()) {
						Wait
					} else if at(b, $i + 1) == '"' and at(b, $i + 2) == '"' {
						$s = { ..$s, mode: Normal }
						Take(3)
					} else {
						Take(1)
					}
				} else {
					Take(1)
				}
		}
		match step {
			Wait => {
				$go = False
			}
			Cut => {
				(next, value) = cut($s, $i)?
				return Ok((next, Complete(value)))
			}
			End => return Err(ended_early($s, $i))
			Take(n) => {
				end = if ($i + n > b.len()) b.len() else $i + n
				starts = b.sublist({ start: $i, len: end - $i }).keep_if(|x| x < 0x80 or x >= 0xC0).len()
				$s = { ..$s, chars: $s.chars + starts }
				check_length($s)?
				$i = end
			}
		}
	}
	Ok(({ ..$s, scanned: $i }, Incomplete))
}

## Parse the value before the comma at `comma`, and drop it from the buffer.
## The comma is parsed too, so that every error is the whole-file parser's:
## `1,,2` is "expected a value, found ','", `1 2,` a missing comma before `2`.
cut : Streaming.Reader, U64 -> Try((Streaming.Reader, Value), Value.ParseError)
cut = |s, comma| {
	piece = s.buf.sublist({ start: 0, len: comma + 1 })
	text = str(piece)
	value = match parse_item(s, text)? {
		[v] => v
		# The only comma at the top level ends the text: there is one value, or an error.
		_ => {
			end = after(s.origin, s.buf.sublist({ start: 0, len: comma }))
			return Err({ code: ErrorCode.expected_value, reason: "expected a value, found ','", line: end.line, column: end.column })
		}
	}
	origin = after(s.origin, piece)
	Ok(({ ..s, buf: s.buf.drop_first(comma + 1), scanned: 0, chars: 0, origin }, value))
}

## The error of the item that ends early at the character at `i`: the
## parser's, there or before it.
ended_early : Streaming.Reader, U64 -> Value.ParseError
ended_early = |s, i| {
	text = str(s.buf.take_first(i + character_length(at(s.buf, i))))
	match parse_item(s, text) {
		Err(e) => e
		Ok(_) => {
			end = after(s.origin, s.buf.take_first(i))
			{ code: ErrorCode.unexpected_closer, reason: "unexpected closing bracket", line: end.line, column: end.column }
		}
	}
}

## Whether `c` is in a word, such as a tag: an `x` after it starts no byte string.
is_word : U8 -> Bool
is_word = |c| (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or (c >= '0' and c <= '9') or c == '_'

## The bytes of the character that starts with the byte `first`.
character_length : U8 -> U64
character_length = |first| if (first < 0x80) 1 else if (first < 0xE0) 2 else if (first < 0xF0) 3 else 4

## A version directive at the start of the stream (spec §10): `#haus 2`. It
## ends the item at its `s`, whatever follows (spec §6), unless the four
## characters before that are over the limit already. The first value starts at
## column 1, or 2 after a byte order mark; any later one after at least a value
## and a comma.
directive : Streaming.Reader -> Try({}, Value.ParseError)
directive = |s|
	if s.origin.line == 1 and s.origin.column <= 2 and s.options.limits.max_text_length >= 4 and s.buf.starts_with(['#', 'h', 'a', 'u', 's']) {
		Err({ code: ErrorCode.version_directive, reason: Value.newer_version_reason, line: s.origin.line, column: s.origin.column })
	} else {
		Ok({})
	}

## `bytes` up to the first character that isn't whole and valid UTF-8, and why
## it stops there: it is all of them, the rest is the start of a character
## (at most 3 bytes) that more input can complete, or no input can.
split_utf8 : List(U8) -> (List(U8), [Whole, Partial(List(U8)), Invalid])
split_utf8 = |bytes| match Str.from_utf8(bytes) {
	Ok(_) => (bytes, Whole)
	Err(BadUtf8({ index, .. })) => {
		rest = bytes.drop_first(index)
		(bytes.take_first(index), if (starts_character(rest)) Partial(rest) else Invalid)
	}
}

## Whether `bytes`, which aren't UTF-8, are the start of a character. Its last
## bytes can be any continuation bytes, except the second one after E0 and F0
## (not below A0 and 90) and after ED and F4 (not above 9F and 8F).
starts_character : List(U8) -> Bool
starts_character = |bytes| {
	first = at(bytes, 0)
	length = if (first < 0xE0) 2 else if (first < 0xF0) 3 else 4
	bytes.len() < length and [0x80, 0xBF].any(|last| Str.from_utf8(bytes.concat(List.repeat(last, length - bytes.len()))).is_ok())
}

## The bytes after the reader's text aren't UTF-8.
invalid_utf8 : Streaming.Reader -> Value.ParseError
invalid_utf8 = |s| {
	end = after(s.origin, s.buf)
	{ code: ErrorCode.invalid_utf8, reason: "invalid UTF-8", line: end.line, column: end.column }
}

## The text of `bytes`, a part of a reader's buffer that ends at a character.
str : List(U8) -> Str
str = |bytes| Str.from_utf8(bytes) ?? ""

## An error in a piece that starts at `origin` of the whole input.
shift : Value.ParseError, Pos -> Value.ParseError
shift = |e, origin| {
	code: e.code,
	reason: e.reason,
	line: origin.line + e.line - 1,
	column: if (e.line == 1) origin.column + e.column - 1 else e.column,
}

## Where the input is after `bytes`, starting at `origin`.
after : Pos, List(U8) -> Pos
after = |origin, bytes| {
	var $p = origin
	for b in bytes {
		if b == '\n' {
			$p = { line: $p.line + 1, column: 1 }
		} else if b < 0x80 or b >= 0xC0 {
			$p = { ..$p, column: $p.column + 1 }
		}
	}
	$p
}

at : List(U8), U64 -> U8
at = |s, i| match s.get(i) {
	Ok(b) => b
	Err(_) => 0
}

# ── tests ────────────────────────────────────────────────────

## All values of `text`, pushed in chunks of `size` bytes.
chunked : Str, U64 -> Try(List(Value), Value.ParseError)
chunked = |text, size| {
	bytes = text.to_utf8()
	var $chunks = []
	var $i = 0
	while $i < bytes.len() {
		$chunks = $chunks.append(bytes.sublist({ start: $i, len: size }))
		$i = $i + size
	}
	Streaming.all($chunks)
}

expect {
	text = "UserCreated { id: 1 },\nHeartbeat,\n\"a,b\", /* , */ Pair(1, 2), // ,\n\"\"\"\n  x,\n  \"\"\",\n\"Olá 😀\""
	json = |r| r.map_ok(|values| values.map(Value.to_test_json))
	whole = json(Value.parse_all(text))
	[1, 2, 3, 5, 7, 1000].all(|size| json(chunked(text, size)) == whole)
}

# Each value as soon as its comma arrives.
# Comments between values: commas, brackets and quotes inside them don't cut.
expect {
	text = "// header, with a comma\nA { x: 1 }, // after A, [unbalanced\n/* block, with } and \" and /* nested, */ */\nB(2),\n\n// before C\nC { s: \"// not a comment\" } /* before the comma */ ,\n// trailing comment, {"
	json = |r| r.map_ok(|values| values.map(Value.to_test_json))
	whole = json(Value.parse_all(text))
	whole.map_ok(|vs| vs.len()) == Ok(3) and [1, 2, 3, 4, 5, 7, 11, 1000].all(|size| json(chunked(text, size)) == whole)
}

expect {
	s0 = Streaming.reader(Streaming.defaults)
	match Streaming.push(s0, "UserCreated { id: 1 ".to_utf8()) {
		Ok((s1, [])) =>
			match Streaming.push(s1, "},\nHeart".to_utf8()) {
				Ok((s2, [_])) => Streaming.finish(s2).map_ok(|vs| vs.map(Value.to_test_json)) == Ok(["{\"tag\":\"Heart\"}"])
				_ => False
			}
		_ => False
	}
}

# Positions in the whole stream.
expect {
	match Streaming.push(Streaming.reader(Streaming.defaults), "A,\nB,\n{ ok: true },".to_utf8()) {
		Ok((s, [_, _])) => Streaming.finish(s).map_ok(|_| {}).map_err(|e| (e.line, e.column)) == Err((3, 7))
		_ => False
	}
}

expect {
	options = { ..Streaming.defaults, require_terminator: True }
	match Streaming.push(Streaming.reader(options), "1000,\n100".to_utf8()) {
		Ok((s, [_])) =>
			match Streaming.finish(s) {
				Err({ reason, .. }) => reason.contains("truncated")
				_ => False
			}
		_ => False
	}
}

expect {
	options = { ..Streaming.defaults, limits: at_most(100) }
	bytes = "[".to_utf8().concat(List.repeat("1, ".to_utf8(), 100).join())
	match Streaming.push(Streaming.reader(options), bytes) {
		Err({ reason, .. }) => reason.contains("value longer than 100")
		_ => False
	}
}

expect chunked("1,, 2,", 1).is_err()
expect chunked("[1, 2,", 2).is_err()
expect chunked("1 ] 2,", 1).is_err()

# A byte order mark is skipped only at the start of the stream, not after a comma (found by fuzz/).
expect {
	Streaming.all(["A,\u(FEFF)".to_utf8()]).is_err() and Streaming.all(["\u(FEFF)A, B".to_utf8()]).is_ok()
}

# Positions after a byte order mark are the whole-text parser's (design review S18):
# the reader skipped it without counting it, so columns on line 1 were one too small.
expect {
	same = |text| match (Value.parse_all(text), chunked(text, 1000)) {
		(Err(whole), Err(e)) => whole.line == 1 and e.line == whole.line and e.column == whole.column
		_ => False
	}
	same("\u(FEFF){ ok: true }") and same("\u(FEFF)\u(001B)") and same("\u(FEFF)\",x")
}

# A version directive at the start (spec §10) needs a newer version of haus.
expect Streaming.all(["#haus 2\n1,\n2,\n".to_utf8()]).map_ok(|vs| vs.len()).map_err(|e| e.reason) == Err("the file starts with a version directive (#haus): it needs a newer version of haus")
expect Streaming.all(["\u(FEFF)#ha".to_utf8(), "us 2\n1,\n".to_utf8()]).map_ok(|vs| vs.len()).map_err(|e| (e.reason, e.column)) == Err(("the file starts with a version directive (#haus): it needs a newer version of haus", 2))
expect Streaming.all(["1,\n#haus 2,\n".to_utf8()]).map_ok(|vs| vs.len()).map_err(|e| e.reason) == Err("expected a value, found '#'")
# A version directive before an unbalanced closer is still the directive (found by the fuzzer).
expect Streaming.all(["#haus}".to_utf8()]).map_ok(|vs| vs.len()).map_err(|e| e.code) == Err("version-directive")

# The parser's limits apply to each value (`Options.limits`), with positions in the whole stream.
expect {
	options = { ..Streaming.defaults, limits: { ..Value.default_limits, max_depth: 3 } }
	read = |text| match Streaming.push(Streaming.reader(options), text.to_utf8()) {
		Ok((s, values)) => Streaming.finish(s).map_ok(|last| values.concat(last).len()).map_err(|e| "${e.reason} at ${e.line.to_str()}:${e.column.to_str()}")
		Err(e) => Err("${e.reason} at ${e.line.to_str()}:${e.column.to_str()}")
	}
	read("[[[1]]],\n\"abcd\",\n") == Ok(2) and read("[[[1]]],\n[[[[1]]]],\n") == Err("nesting deeper than 3 levels at 2:4")
}

# Up to the supported depth; a deeper limit fails at once, naming the maximum.
expect {
	deepest = { ..Streaming.defaults, limits: { ..Value.default_limits, max_depth: Value.max_supported_depth } }
	text = "${"A(".repeat(1024)}1${")".repeat(1024)},"
	Streaming.push(Streaming.reader(deepest), text.to_utf8()).map_ok(|(_, values)| values.len()) == Ok(1)
}
expect {
	too_deep = { ..Streaming.defaults, limits: { ..Value.default_limits, max_depth: 1025 } }
	error = { code: "unsupported-depth", reason: "max_depth 1025 is more than the supported maximum, 1024", line: 1, column: 1 }
	Streaming.push(Streaming.reader(too_deep), []).map_ok(|_| {}) == Err(error)
		and Streaming.finish(Streaming.reader(too_deep)).map_ok(|_| {}) == Err(error)
}

## Limits with a text limit of `n` characters.
at_most : U64 -> Value.Limits
at_most = |n| { ..Value.default_limits, max_text_length: n }

# The text limit: a value of exactly the limit is taken, one character more is not.
expect {
	options = { ..Streaming.defaults, limits: at_most(10) }
	push = |text| Streaming.push(Streaming.reader(options), text.to_utf8()).map_ok(|(_, values)| values.len())
	push("1234567890,\n 23456789,") == Ok(2) and push("12345678901,").is_err()
}

# Error codes (spec §17): the stream reader's own, and the parser's in each value.
expect {
	code = |chunks| Streaming.all(chunks.map(Str.to_utf8)).map_ok(|_| {}).map_err(|e| "${e.code} at ${e.line.to_str()}:${e.column.to_str()}")
	code(["1,", ", 2,"]) == Err("expected-value at 1:3")
		and code(["A,\nB\n", "(1),"]) == Err("payload-newline at 3:1")
		and code(["1 ]", ","]) == Err("unexpected-closer at 1:3")
		and code(["[1 2],"]) == Err("missing-comma at 1:4")
		and code(["#haus 2,"]) == Err("version-directive at 1:1")
		and code(["1,\n", "nul", "l,"]) == Err("null-literal at 2:1")
}
# An empty item between commas is the whole-file parser's error (code, message and
# place), also with whitespace or a comment between the commas, in any chunking.
expect {
	same = |text| {
		whole = Value.parse_all(text).map_ok(|_| {})
		bytes = text.to_utf8()
		Streaming.all([bytes]).map_ok(|_| {}) == whole and Streaming.all(bytes.map(|b| [b])).map_ok(|_| {}) == whole
	}
	same("1,,2") and same("1, ,2") and same("1,/*c*/,2") and same(",1") and same("1,\n// c\n,2") and same("1 2,") and same("-,2")
		and Value.parse_all("1,/*c*/,2").map_ok(|_| {}).map_err(|e| (e.code, e.reason, e.column)) == Err(("expected-value", "expected a value, found ','", 8))
}
expect {
	options = { ..Streaming.defaults, require_terminator: True, limits: at_most(3) }
	finished = |text| match Streaming.push(Streaming.reader(options), text.to_utf8()) {
		Ok((s, _)) => Streaming.finish(s).map_ok(|_| {}).map_err(|e| e.code)
		Err(e) => Err(e.code)
	}
	finished("1,\n2") == Err("stream-truncated") and finished("1234,") == Err("text-too-long")
}
expect Streaming.all([[0x31, 0x2C, 0x0A, 0x22], [0xFF, 0x22, 0x2C]]).map_ok(|_| {}).map_err(|e| (e.code, e.line, e.column)) == Err(("invalid-utf8", 2, 2))

# CVE-2026-18401 / 68494: 1-byte chunked streaming numbers respect max_text_length and max_number_length.
expect {
	options = { ..Streaming.defaults, limits: { ..Value.default_limits, max_text_length: 32, max_number_length: 10 } }
	var $r = Streaming.reader(options)
	var $fed = 0.U64
	var $code = ""
	while $fed < 500 and $code == "" {
		$fed = $fed + 1
		match Streaming.push($r, ['9']) {
			Ok((next, _)) => {
				$r = next
			}
			Err(e) => {
				$code = e.code
			}
		}
	}
	num_opts = { ..Streaming.defaults, limits: { ..Value.default_limits, max_text_length: 1000, max_number_length: 10 } }
	one_byte = |text| {
		var $sr = Streaming.reader(num_opts)
		var $err = ""
		for b in text.to_utf8() {
			if $err == "" {
				match Streaming.push($sr, [b]) {
					Ok((next, _)) => {
						$sr = next
					}
					Err(e) => {
						$err = e.code
					}
				}
			}
		}
		if $err == "" {
			match Streaming.finish($sr) {
				Ok(_) => "ok"
				Err(e) => e.code
			}
		} else {
			$err
		}
	}
	$code == "text-too-long" and $fed <= 34
		and one_byte("99999999999,") == "number-too-long"
		and one_byte("99999999999") == "number-too-long"
		and one_byte("0xfffffffffff,") == "number-too-long"
}

# CVE-2026-89425: a huge duplicate key produces a bounded error message.
expect {
	huge = "a".repeat(100_000)
	match Value.parse("{ ${huge}: 1, ${huge}: 2 }") {
		Err(e) => e.code == "duplicate-key" and e.reason.count_utf8_bytes() < 512
		Ok(_) => False
	}
}

## What a consumer sees of a stream read in these chunks: the canonical text
## of every value given, and the error that ends the stream, if one does.
seen : List(List(U8)), Streaming.Options -> (List(Str), Try({}, Str))
seen = |chunks, options| {
	failure = |e| Err("${e.code} at ${e.line.to_str()}:${e.column.to_str()}")
	var $reader = Streaming.reader(options)
	var $values = []
	for chunk in chunks {
		match Streaming.push($reader, chunk) {
			Ok((next, values)) => {
				$reader = next
				$values = $values.concat(values.map(Value.to_test_json))
			}
			Err(e) => return ($values, failure(e))
		}
	}
	match Streaming.finish($reader) {
		Ok(values) => ($values.concat(values.map(Value.to_test_json)), Ok({}))
		Err(e) => ($values, failure(e))
	}
}

## `bytes` whole, byte by byte, and cut in two at every byte.
cuts : List(U8) -> List(List(List(U8)))
cuts = |bytes| {
	var $out = [[bytes], bytes.map(|b| [b])]
	var $i = 1
	while $i < bytes.len() {
		$out = $out.append([bytes.take_first($i), bytes.drop_first($i)])
		$i = $i + 1
	}
	$out
}

# Values come before the error that follows them, and errors in the order of the
# stream, item by item, however it is cut (spec §6).
expect {
	small = { ..Streaming.defaults, limits: at_most(8) }
	one = "{\"num\":\"1\"}"
	cases = [
		("1, [2 3], ".to_utf8().append(0xFF), [one], Err("missing-comma at 1:7")),
		("1, 2 3 ".to_utf8().append(0xFF), [one], Err("invalid-utf8 at 1:8")),
		("1, 2 ] ".to_utf8().append(0xFF), [one], Err("unexpected-closer at 1:6")),
		("1,1,,".to_utf8(), [one, one], Err("expected-value at 1:5")),
		("1,\n\"é".to_utf8().append(0xE9).append('"'), [one], Err("invalid-utf8 at 2:3")),
		("1, 23456789, ".to_utf8().append(0xFF), [one], Err("text-too-long at 1:3")),
		("1,23456789".to_utf8().append(0xFF), [one], Err("invalid-utf8 at 1:11")),
		("1,234567890".to_utf8().append(0xFF), [one], Err("text-too-long at 1:3")),
		("1,1234567 \"".to_utf8().append(0xFF), [one], Err("text-too-long at 1:3")),
		("1,\"é😀\",".to_utf8(), [one, "\"é😀\""], Ok({})),
		# Items that end early (spec §6), at an error of their own, whatever follows.
		("1,[1}23456789".to_utf8(), [one], Err("unexpected-closer at 1:5")),
		("1,[1 2}, 3,".to_utf8(), [one], Err("missing-comma at 1:6")),
		("1,\"a\n2345678".to_utf8(), [one], Err("string-line-break at 1:5")),
		("1,\"a\r\n2345678".to_utf8(), [one], Err("control-character at 1:5")),
		("1,\"a\\\n2345678".to_utf8(), [one], Err("invalid-escape at 1:5")),
		("1,x\"a\n2345678".to_utf8(), [one], Err("bytes-odd-digits at 1:5")),
		("1,\"\"\" é2345678".to_utf8(), [one], Err("block-string-opening at 1:7")),
		("1,\"\"\"\r2345678".to_utf8(), [one], Err("block-string-opening at 1:6")),
		("1,\"\"\"".to_utf8().append(0xFF), [one], Err("invalid-utf8 at 1:6")),
		# A byte string has no escapes, and `x` after a word starts none.
		("x\"\\\",1,\"".to_utf8(), [], Err("bytes-not-hex at 1:3")),
		("Tax\"\\\",12".to_utf8(), [], Err("text-too-long at 1:1")),
		("x\"\"\",1".to_utf8(), [], Err("missing-comma at 1:4")),
		# A version directive ends the item at its `s`.
		("#haus 2 345678".to_utf8(), [], Err("version-directive at 1:1")),
		("\u(FEFF)#haus".to_utf8().append(0xFF), [], Err("version-directive at 1:2")),
		("#hau 2345678".to_utf8(), [], Err("text-too-long at 1:1")),
	]
	cases.all(|(bytes, values, end)| cuts(bytes).all(|chunks| seen(chunks, small) == (values, end)))
}

# A value is given as soon as its comma has arrived, whatever follows it or doesn't.
expect ["1,", "1,\n", "1,\"", "1,/", "\"\",", "[1],", "A,", "1/**/,", "\"\"\"\n\"\"\","].all(
	|text| match Streaming.push(Streaming.reader(Streaming.defaults), text.to_utf8()) {
		Ok((_, [_])) => True
		_ => False
	},
)

# An error after a value is there for the asking: an empty chunk gives it.
expect {
	match Streaming.push(Streaming.reader(Streaming.defaults), "1, [2 3], 4,".to_utf8()) {
		Ok((s, [_])) => Streaming.push(s, []).map_ok(|_| {}).map_err(|e| e.code) == Err("missing-comma")
		_ => False
	}
}

# UTF-8 is checked chunk by chunk (spec §4, §7): a byte that can't be in a
# character is an error at once, in a string and outside, so a run of
# continuation bytes, which are no characters to count, never fills memory.
expect {
	opened = Streaming.push(Streaming.reader(Streaming.defaults), ['"'])
	push = |bytes| match opened {
		Ok((s, _)) => Streaming.push(s, bytes).map_ok(|(next, _)| next.partial).map_err(|e| (e.code, e.column))
		Err(_) => Ok([])
	}
	never = [[0x80], [0xC0], [0xC1], [0xF5], [0xE2, 0x61], [0xE0, 0x80], [0xED, 0xA0], [0xF0, 0x8F], [0xF4, 0x90], [0xF0, 0x9F, 0x98, 0x61], [0xE2, 0x82, 0xE2]]
	started = [[0xC3], [0xE0], [0xE0, 0xA0], [0xED, 0x9F], [0xE2, 0x82], [0xF0, 0x90], [0xF4, 0x8F, 0xBF], [0xF0, 0x9F, 0x98]]
	never.all(|bytes| push(bytes) == Err(("invalid-utf8", 2))) and started.all(|bytes| push(bytes) == Ok(bytes))
}
# The start of a character at the end of the stream, also of a byte order mark.
expect [[0x31, 0xC3], [0xEF, 0xBB]].all(|bytes| Streaming.all([bytes]).map_ok(|_| {}).map_err(|e| e.code) == Err("invalid-utf8"))
