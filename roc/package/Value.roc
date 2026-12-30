## The haus data model and parser.
##
## A `Value` is a haus value (spec §1): a number, a string, a byte string, an
## array, a record or a variant. Numbers are kept as their normalized literal
## text (`1e5`, `19.90`), variants are generic: applying a schema (decoding
## into your own tag unions) happens afterwards.
##
## `Value.parse_all(text)` parses a whole file: a sequence of top-level
## values. A syntax error is a `ParseError`: its `code` (spec §17, see
## `ErrorCode`), a `reason` for people, and the `line` and `column` where it is.
##
## In code, values are built with the constructors, which build only haus
## values within the limits (spec §7.2, §11 "Values built in code"), and fail
## with a `ValueError` for anything else: a number text that isn't a number
## literal (`invalid-number`), a record with a key twice (`duplicate-key`), a
## tag that isn't a tag name (`invalid-tag`), a value that nests too deep
## (`nesting-too-deep`) or is too long written out (`text-too-long`). A number
## is normalized as the parser reads it. So a value that exists can always be
## written (`Encode`). Each has a form that takes your own limits, `num_with`,
## `text_with` and so on.
##
## `==` on values is structural: the same kinds, texts and tags, a record's
## keys in the same order, numbers as their normalized literal. Haus
## equality (spec §2), where the order of a record's fields doesn't matter,
## is `Encode.equals`.
##
##     point = Value.tag("Point", [Value.num("1E+05")?, Value.num("0xFF")?])?
##     Encode.canonical(point)   # "Point(1e5,255)"
##
## `view` shows the outermost level of a value, to match on:
##
##     match point.view() {
##         Tag(name, args) => "${name} with ${args.len().to_str()} arguments"
##         _ => "something else"
##     }
import ErrorCode

Value :: [
	Num(Str),
	# With its length as written, quotes and escapes included.
	Text(Str, U64),
	Bytes(List(U8)),
	Arr(List(Value), { depth : U64, length : U64 }),
	Rec(List((Str, Value)), { depth : U64, length : U64 }),
	Tag(Str, List(Value), { depth : U64, length : U64 }),
].{

	# ── building and viewing values ─────────────────────────

	## A number from a number literal in any spelling (spec §2), normalized as
	## the parser reads it: `num("1E+05")` is the number `1e5`, `num("0xFF")`
	## `255`, `num("1_000")` `1000`; the scale stays (`19.90`). A text that
	## isn't one number literal (`01`, `NaN`, `1.`, ` 1`, the empty text) is
	## `invalid-number`. The number limits apply to the normalized literal
	## (spec §7, "Values built in code"): one of more than 1000 characters is
	## `number-too-long`, an exponent beyond ±6144 `exponent-too-large`.
	num : Str -> Try(Value, ValueError)
	num = |literal| num_with(literal, default_limits)

	## `num` with your own number limits (`max_number_length`, `max_exponent`).
	num_with : Str, Limits -> Try(Value, ValueError)
	num_with = |literal, limits| {
		src = literal.to_utf8()
		match number_end(src, 0) {
			Ok((end, radix)) if end == src.len() => {
				too_long = Err({ code: ErrorCode.number_too_long, reason: too_long_reason(limits) })
				# Before the conversion, whose work grows with the square of the digits.
				if radix != 10 and radix_too_long(src, radix, limits.max_number_length) {
					return too_long
				}
				normalized = number_text(src, 0, end, radix)
				if normalized.count_utf8_bytes() > limits.max_number_length {
					too_long
				} else if radix == 10 and exponent_larger(src, limits.max_exponent) {
					Err({ code: ErrorCode.exponent_too_large, reason: exponent_reason(limits) })
				} else {
					within(Num(normalized), limits)
				}
			}
			_ => Err({ code: ErrorCode.invalid_number, reason: "invalid number '${ErrorCode.shown(literal)}': not a number literal" })
		}
	}

	## A string.
	text : Str -> Try(Value, ValueError)
	text = |s| text_with(s, default_limits)

	## `text` with your own limits.
	text_with : Str, Limits -> Try(Value, ValueError)
	text_with = |s, limits| within(text_of(s), limits)

	## A byte string: `x"0b34"` is `bytes([0x0B, 0x34])`.
	bytes : List(U8) -> Try(Value, ValueError)
	bytes = |b| bytes_with(b, default_limits)

	## `bytes` with your own limits.
	bytes_with : List(U8), Limits -> Try(Value, ValueError)
	bytes_with = |b, limits| within(Bytes(b), limits)

	## An array.
	arr : List(Value) -> Try(Value, ValueError)
	arr = |items| arr_with(items, default_limits)

	## `arr` with your own limits.
	arr_with : List(Value), Limits -> Try(Value, ValueError)
	arr_with = |items, limits| within(arr_of(items), limits)

	## A record, its fields in order. A key used twice is `duplicate-key`
	## (spec §1: keys are unique).
	rec : List((Str, Value)) -> Try(Value, ValueError)
	rec = |fields| rec_with(fields, default_limits)

	## `rec` with your own limits.
	rec_with : List((Str, Value)), Limits -> Try(Value, ValueError)
	rec_with = |fields, limits| {
		var $keys = List.with_capacity(fields.len())
		for (k, _) in fields {
			$keys = $keys.append((k, $keys.len()))
		}
		match Value.first_repeated($keys) {
			Ok((k, _)) => Err({ code: ErrorCode.duplicate_key, reason: "duplicate key '${ErrorCode.shown(k)}'" })
			Err(_) => within(rec_of(fields), limits)
		}
	}

	## A variant: a tag (`[A-Z][A-Za-z0-9_]*`, else `invalid-tag`) and its
	## arguments: `tag("None", [])`, `tag("Some", [x])`, and
	## `tag("Circle", [r])` for `Circle { … }` when `r` is a record.
	tag : Str, List(Value) -> Try(Value, ValueError)
	tag = |name, args| tag_with(name, args, default_limits)

	## `tag` with your own limits.
	tag_with : Str, List(Value), Limits -> Try(Value, ValueError)
	tag_with = |name, args, limits| {
		b = name.to_utf8()
		if is_upper(at(b, 0)) and b.all(is_ident_char) {
			within(tag_of(name, args), limits)
		} else {
			Err({ code: ErrorCode.invalid_tag, reason: "invalid tag '${ErrorCode.shown(name)}': a tag is A to Z, then letters, digits and _" })
		}
	}

	## `True` or `False` (spec §1: booleans are tags).
	bool : Bool -> Value
	bool = |b| tag_of(if (b) "True" else "False", [])

	## How many levels of arrays, records and payloads `v` nests, as the depth
	## limit counts them (spec §7.3): 0 for `1`, 1 for `[1]` and `Some { a: 1 }`.
	depth : Value -> U64
	depth = |v| match v {
		Arr(_, size) | Rec(_, size) | Tag(_, _, size) => size.depth
		_ => 0
	}

	## The characters of `v` in its canonical form, which the minimised layout
	## has too. The text limit counts two more, for the comma and the line
	## break that may follow it in a file (spec §7.2). Counted up to 2^62.
	length : Value -> U64
	length = |v| match v {
		Num(literal) => literal.count_utf8_bytes()
		Text(_, n) => n
		Bytes(b) => 2 * b.len() + 3
		Arr(_, size) | Rec(_, size) | Tag(_, _, size) => size.length
	}

	## The characters of the record key `k` as written, bare or quoted.
	key_length : Str -> U64
	key_length = |k| code_points(ErrorCode.haus_key(k).to_utf8())

	## The outermost level of a value, to match on: its kind and its parts,
	## which are values again. A record that is a tag's only argument is
	## `Tag(name, [r])`, with `r` viewing as `Rec(fields)`.
	##
	##     match v.view() {
	##         Num(literal) => literal
	##         Tag("Some", [x]) => …
	##         _ => …
	##     }
	view : Value -> View
	view = |v| match v {
		Num(literal) => Num(literal)
		Text(s, _) => Text(s)
		Bytes(b) => Bytes(b)
		Arr(items, _) => Arr(items)
		Rec(fields, _) => Rec(fields)
		Tag(name, args, _) => Tag(name, args)
	}

	## What `view` gives: one level of a value.
	View : [Num(Str), Text(Str), Bytes(List(U8)), Arr(List(Value)), Rec(List((Str, Value))), Tag(Str, List(Value))]

	## `==` is structural, as in Rust: the same kind, text, tag, a record's
	## keys in the same order, numbers with the same normalized literal as
	## stored, and equal parts. It is not haus equality (spec §2), where the
	## order of a record's fields doesn't matter: that is `Encode.equals`, so
	## `{ a: 1, b: 2 }` and `{ b: 2, a: 1 }` differ with `==` and are equal
	## with `Encode.equals`. Compared with a list rather than recursion, so
	## that values of any depth compare.
	is_eq : Value, Value -> Bool
	is_eq = |a, b| {
		# The pairs of parts still to compare.
		var $todo = [(a, b)]
		while True {
			match $todo.last() {
				Err(_) => return True
				Ok((x, y)) => {
					(same, parts) = match (x, y) {
						(Num(p), Num(q)) => (p == q, [])
						(Text(p, _), Text(q, _)) => (p == q, [])
						(Bytes(p), Bytes(q)) => (p == q, [])
						(Arr(p, m), Arr(q, n)) => (m == n and p.len() == q.len(), p.map2(q, |i, j| (i, j)))
						(Rec(p, m), Rec(q, n)) => (m == n and p.len() == q.len() and p.map2(q, |(k, _), (l, _)| k == l).all(|same_key| same_key), p.map2(q, |(_, i), (_, j)| (i, j)))
						(Tag(s, p, m), Tag(t, q, n)) => (m == n and s == t and p.len() == q.len(), p.map2(q, |i, j| (i, j)))
						_ => (False, [])
					}
					if !same {
						return False
					}
					$todo = $todo.drop_last(1).concat(parts)
				}
			}
		}
	}

	# ── parsing ─────────────────────────────────────────────

	## Parse a whole file into its top-level values.
	parse_all : Str -> Try(List(Value), ParseError)
	parse_all = |input| parse_all_with(input, default_limits)

	## `parse_all` with your own limits.
	parse_all_with : Str, Limits -> Try(List(Value), ParseError)
	parse_all_with = |input, limits| {
		check_limits(limits).map_err(unsupported)?
		src = input.to_utf8()
		start = after_mark(src)
		text_within(src, start, limits).map_err(|f| locate(src, f))?
		# Reserved for a version directive (spec §10): `#haus 2`.
		if starts_at(src, start, "#haus") {
			return Err(locate(src, { code: ErrorCode.version_directive, reason: newer_version_reason, pos: start }))
		}
		parse_sequence(src, start, limits).map_err(|f| locate(src, f))
	}

	## The rest of a stream: like `parse_all`, but not at the start of the input,
	## so a byte order mark is not skipped (the stream reader removes the one at
	## the start).
	parse_rest : Str -> Try(List(Value), ParseError)
	parse_rest = |input| parse_rest_with(input, default_limits)

	## `parse_rest` with your own limits.
	parse_rest_with : Str, Limits -> Try(List(Value), ParseError)
	parse_rest_with = |input, limits| {
		check_limits(limits).map_err(unsupported)?
		src = input.to_utf8()
		text_within(src, 0, limits).map_err(|f| locate(src, f))?
		parse_sequence(src, 0, limits).map_err(|f| locate(src, f))
	}

	## The reason of `version-directive`: a file or stream that starts with
	## `#haus` needs a newer version of haus (spec §10).
	newer_version_reason : Str
	newer_version_reason = "the file starts with a version directive (#haus): it needs a newer version of haus"

	## Parse raw bytes, which must be valid UTF-8 (`invalid-utf8` where they
	## aren't, unless more characters than the text limit stand before).
	parse_bytes : List(U8) -> Try(List(Value), ParseError)
	parse_bytes = |input| parse_bytes_with(input, default_limits)

	## `parse_bytes` with your own limits.
	parse_bytes_with : List(U8), Limits -> Try(List(Value), ParseError)
	parse_bytes_with = |input, limits| match Str.from_utf8(input) {
		Ok(decoded) => parse_all_with(decoded, limits)
		Err(BadUtf8({ index, .. })) => {
			check_limits(limits).map_err(unsupported)?
			valid = input.take_first(index)
			text_within(valid, after_mark(valid), limits).map_err(|f| locate(input, f))?
			Err(locate(input, { code: ErrorCode.invalid_utf8, reason: "invalid UTF-8", pos: index }))
		}
	}

	## Parse a text that must contain exactly one value: a single document
	## (`not-one-value` at the end of the input if it has none or several,
	## spec §8).
	parse : Str -> Try(Value, ParseError)
	parse = |input| parse_with(input, default_limits)

	## `parse` with your own limits.
	parse_with : Str, Limits -> Try(Value, ParseError)
	parse_with = |input, limits| {
		values = parse_all_with(input, limits)?
		match values {
			[v] => Ok(v)
			_ => {
				src = input.to_utf8()
				Err(locate(src, { code: ErrorCode.not_one_value, reason: "expected exactly one value, found ${values.len().to_str()}", pos: src.len() }))
			}
		}
	}

	## The JSON form of a parse error (spec §17), on one line:
	## `{"code":"missing-comma","message":"expected ',' or ']', found '2'","line":1,"column":4,"hint":"Add a comma between the two values.","docs":"https://haus-fmt.org/docs/errors#missing-comma"}`.
	error_json : ParseError -> Str
	error_json = |e| ErrorCode.json({ code: e.code, message: e.reason, at: Position(e.line, e.column) })

	## Resource limits (spec §7), enforced while parsing, when a value is built
	## and when a native value is encoded: nesting depth (records, arrays and
	## payloads, at most `max_supported_depth`), characters in one number
	## literal, the largest absolute exponent (6144 allows `1e6144`, not
	## `1e6145`), and the text limit, `max_text_length` (§7.2): the characters
	## (code points) of a text given whole, of each value of a stream, and of
	## a value built in code as it is written out, the comma and the line
	## break after it included (`length` plus 2). What is exactly a limit is
	## accepted.
	##
	## A `Value` may share its parts (`Value.arr([w, w])` holds `w` twice, not
	## a copy), and a shared part counts each time it is written: of values
	## that each hold the one before twice, the first over the text limit is
	## refused where it is built.
	##
	##     Value.parse_all_with(text, { ..Value.default_limits, max_depth: 64 })
	Limits : { max_depth : U64, max_number_length : U64, max_exponent : U64, max_text_length : U64 }

	## The largest `max_depth` this binding supports (spec §7): 1024. The
	## parser, decoding, encoding and the JSON mappings recurse once per level
	## of nesting, so the depth limit bounds the call stack they use. Every
	## function that takes limits fails, before reading or writing anything,
	## if `max_depth` is larger, with an error that names this maximum
	## (see `check_limits`).
	max_supported_depth : U64
	max_supported_depth = 1024

	## `Ok({})` if this binding supports `limits`, or the reason it doesn't:
	## `max_depth 2000 is more than the supported maximum, 1024`. Every
	## function that takes limits checks them so, and fails with the code
	## `unsupported-depth`.
	check_limits : Limits -> Try({}, Str)
	check_limits = |limits|
		if limits.max_depth > max_supported_depth {
			Err("max_depth ${limits.max_depth.to_str()} is more than the supported maximum, ${max_supported_depth.to_str()}")
		} else {
			Ok({})
		}

	## The spec's defaults: depth 256, number literals of 1000 characters,
	## exponents up to 6144, texts of 16 Mi (16,777,216) characters. Every
	## reader must take what is within them.
	default_limits : Limits
	default_limits = { max_depth: 256, max_number_length: 1000, max_exponent: 6144, max_text_length: 16 * 1024 * 1024 }

	## The largest limits this binding supports, for data that has been checked
	## already: only the depth is bounded, by `max_supported_depth`.
	unlimited : Limits
	unlimited = { max_depth: max_supported_depth, max_number_length: U64.highest, max_exponent: U64.highest, max_text_length: U64.highest }

	## `Ok({})` if the numbers of `v`, which may have been built with larger
	## limits, are within the number limits of `limits`.
	numbers_within : Value, Limits -> Try({}, ValueError)
	numbers_within = |v, limits| {
		# A list of what is left rather than recursion, for any depth.
		var $left = [v]
		while !$left.is_empty() {
			x = $left.last() ?? v
			$left = $left.drop_last(1)
			match x {
				Num(n) => {
					_ = num_with(n, { ..limits, max_text_length: U64.highest })?
				}
				Arr(items, _) => {
					$left = $left.concat(items)
				}
				Rec(fields, _) => {
					$left = $left.concat(fields.map(|(_, y)| y))
				}
				Tag(_, args, _) => {
					$left = $left.concat(args)
				}
				_ => {}
			}
		}
		Ok({})
	}

	## `Ok({})` if `v` nests at most `levels` deep, as `depth` counts them;
	## otherwise `nesting-too-deep` at the first container too deep
	## (`[0].items[2]`).
	##
	##     Value.nests_within(Value.parse("[[1]]")?, 256)   # Ok({})
	nests_within : Value, U64 -> Try({}, { code : Str, reason : Str, path : Str })
	nests_within = |v, levels| {
		if depth(v) <= levels {
			return Ok({})
		}
		# Down to the container that is one level too deep.
		var $path = ""
		var $v = v
		var $left = levels
		while $left > 0 {
			$left = $left - 1
			(place, x) = parts_of($v).find_first(|(_, part)| depth(part) > $left) ?? ("", v)
			$path = "${$path}${place}"
			$v = x
		}
		Err({ code: ErrorCode.nesting_too_deep, reason: "nesting deeper than ${levels.to_str()} levels", path: $path })
	}

	## The first of `keys` (each with where it is: an offset or an index)
	## that repeats an earlier one, if any: the key a duplicate-key error
	## names (spec §1). The keys are sorted and neighbours compared, so this
	## takes O(n log n) for any keys (spec §7): a hash table would need a
	## seed attackers can't predict, which Roc's `Dict` doesn't promise.
	first_repeated : List((Str, U64)) -> Try((Str, U64), [NoneRepeated])
	first_repeated = |keys| {
		if keys.len() < 2 {
			return Err(NoneRepeated)
		}
		sorted = keys.map(|(k, pos)| (k.to_utf8(), k, pos)).sort_with(
			|(a, _, i), (b, _, j)| match compare_bytes(a, b) {
				Same => if (i < j) Before else if (i > j) After else Same
				order => order
			},
		)
		var $first = Err(NoneRepeated)
		var $i = 1.U64
		while $i < sorted.len() {
			match (sorted.get($i - 1), sorted.get($i)) {
				(Ok((a, _, _)), Ok((b, k, pos))) if a == b => {
					$first = match $first {
						Ok((_, earlier)) if earlier < pos => $first
						_ => Ok((k, pos))
					}
				}
				_ => {}
			}
			$i = $i + 1
		}
		$first
	}

	## Encode in the conformance suite's JSON form (see test-suite/README.md).
	to_test_json : Value -> Str
	to_test_json = |value| match value {
		Num(t) => "{\"num\":${json_str(t)}}"
		Text(s, _) => json_str(s)
		Bytes(b) => "{\"bytes\":\"${hex_lower(b)}\"}"
		Arr(items, _) => "[${Str.join_with(items.map(to_test_json), ",")}]"
		Rec(fields, _) => {
			parts = fields.map(|(k, v)| "${json_str(k)}:${to_test_json(v)}")
			"{\"rec\":{${Str.join_with(parts, ",")}}}"
		}
		Tag(name, [], _) => "{\"tag\":${json_str(name)}}"
		Tag(name, args, _) => "{\"tag\":${json_str(name)},\"args\":[${Str.join_with(args.map(to_test_json), ",")}]}"
	}

	## A syntax error: its code (spec §17, `ErrorCode`), what is wrong, and where
	## (1-based, columns in code points).
	ParseError : { code : Str, reason : Str, line : U64, column : U64 }

	## Why a constructor didn't build a value: its code (spec §17, `ErrorCode`:
	## `invalid-number`, `number-too-long`, `exponent-too-large`,
	## `invalid-tag`, `duplicate-key`, `nesting-too-deep`, `text-too-long` or
	## `unsupported-depth`) and what is wrong.
	ValueError : { code : Str, reason : Str }
}

Fail : { code : Str, reason : Str, pos : U64 }

## Limits this binding doesn't support, as an error at the start.
unsupported : Str -> ParseError
unsupported = |reason| { code: ErrorCode.unsupported_depth, reason, line: 1, column: 1 }

# ── the size of a value ──────────────────────────────────────

# Every value has its depth and its length as written, so a container's take
# one addition for each part. The parser builds with these functions, without
# a limit: it measures the text it reads.

text_of : Str -> Value
text_of = |s| Text(s, quoted_length(s))

arr_of : List(Value) -> Value
arr_of = |items| Arr(items, size_of(items))

rec_of : List((Str, Value)) -> Value
rec_of = |fields| Rec(
	fields,
	container(
		fields.len(),
		fields.fold({ depth: 0, length: 0 }, |size, (k, x)| with_part({ ..size, length: longer(size.length, Value.key_length(k) + 1) }, x)),
	),
)

tag_of : Str, List(Value) -> Value
tag_of = |name, args| {
	size = match args {
		[] => { depth: 0, length: 0 }
		# `Tag{…}`: the record shares the tag's level and takes no parentheses.
		[Rec(_, record)] => record
		_ => size_of(args)
	}
	Tag(name, args, { ..size, length: longer(size.length, name.count_utf8_bytes()) })
}

Size : { depth : U64, length : U64 }

## The size of an array of `parts`, or of a tag's arguments in parentheses.
size_of : List(Value) -> Size
size_of = |parts| container(parts.len(), parts.fold({ depth: 0, length: 0 }, with_part))

## The size of the parts so far, `size`, and of one more.
with_part : Size, Value -> Size
with_part = |size, x| {
	depth = Value.depth(x)
	{ depth: if (depth > size.depth) depth else size.depth, length: longer(size.length, Value.length(x)) }
}

## The size of a container whose `count` parts have the size `parts` with
## their keys: one level more, a pair of brackets, and commas between them.
container : U64, Size -> Size
container = |count, parts| { depth: parts.depth + 1, length: longer(parts.length, if (count == 0) 2 else count + 1) }

## `a + b`, counted up to 2^62: a value whose parts are shared can be
## longer than any number holds.
longer : U64, U64 -> U64
longer = |a, b| {
	most = 0x4000_0000_0000_0000
	if (a >= most or b >= most - a) most else a + b
}

## The characters of `s` as a string in canonical form, quotes included.
quoted_length : Str -> U64
quoted_length = |s| {
	b = s.to_utf8()
	plain = b.all(|c| c >= 0x20 and c < 0x7F and c != '"' and c != '\\')
	if (plain) b.len() + 2 else code_points(ErrorCode.haus_string(s).to_utf8())
}

## `v`, if it is within the depth and the text limit.
within : Value, Value.Limits -> Try(Value, Value.ValueError)
within = |v, limits| {
	Value.check_limits(limits).map_err(|reason| { code: ErrorCode.unsupported_depth, reason })?
	if Value.depth(v) > limits.max_depth {
		Err({ code: ErrorCode.nesting_too_deep, reason: "nesting deeper than ${limits.max_depth.to_str()} levels" })
	} else if Value.length(v) + 2 > limits.max_text_length {
		Err({ code: ErrorCode.text_too_long, reason: "a value written with more than ${limits.max_text_length.to_str()} characters" })
	} else {
		Ok(v)
	}
}

## The parts of a container, each with where it is, as an error path says
## it: `[0]`, `.a`, `(Some)[0]`, `(Circle).r`.
parts_of : Value -> List((Str, Value))
parts_of = |v| {
	keyed = |before, fields| fields.map(|(k, x)| ("${before}${ErrorCode.path_key(k)}", x))
	match v {
		Arr(items, _) => items.map_with_index(|x, i| ("[${i.to_str()}]", x))
		Rec(fields, _) => keyed("", fields)
		Tag(name, [Rec(fields, _)], _) => keyed("(${name})", fields)
		Tag(name, args, _) => args.map_with_index(|x, i| ("(${name})[${i.to_str()}]", x))
		_ => []
	}
}

code_points : List(U8) -> U64
code_points = |b| b.count_if(|c| c < 0x80 or c >= 0xC0)

## Where the text begins: after a byte order mark.
after_mark : List(U8) -> U64
after_mark = |src| if (src.starts_with([0xEF, 0xBB, 0xBF])) 3 else 0

## `text-too-long`, at `start`, if more characters than the text limit
## follow there (spec §7.2).
text_within : List(U8), U64, Value.Limits -> Try({}, Fail)
text_within = |src, start, limits| {
	if src.len() - start > limits.max_text_length and code_points(src.drop_first(start)) > limits.max_text_length {
		Err({ code: ErrorCode.text_too_long, reason: "text longer than ${limits.max_text_length.to_str()} characters", pos: start })
	} else {
		Ok({})
	}
}

# ── structure ────────────────────────────────────────────────

parse_sequence : List(U8), U64, Value.Limits -> Try(List(Value), Fail)
parse_sequence = |src, start, limits| {
	var $out = []
	var $pos = skip_trivia(src, start)?
	var $done = $pos >= src.len()
	while !$done {
		(value, after) = parse_value(src, $pos, 0, limits)?
		$out = $out.append(value)
		p = skip_trivia(src, after)?
		if p >= src.len() {
			$done = True
		} else if at(src, p) == ',' {
			$pos = skip_trivia(src, p + 1)?
			$done = $pos >= src.len()
		} else {
			return Err(separator(src, p, value, "expected ',' between top-level values"))
		}
	}
	Ok($out)
}

## After `previous`, something other than a comma (or the closing bracket):
## which mistake it is, as the reference parser decides (spec §17). A payload
## `(…)` or `{…}` after a tag without one (a line break or a comment came
## between them), a closing bracket of the wrong kind, or a missing comma.
separator : List(U8), U64, Value, Str -> Fail
separator = |src, pos, previous, expected| {
	c = at(src, pos)
	bare = match previous {
		Tag(_, [], _) => True
		_ => False
	}
	code =
		if (c == '(' or c == '{') and bare {
			ErrorCode.payload_newline
		} else if c == '}' or c == ']' or c == ')' {
			ErrorCode.unexpected_closer
		} else {
			ErrorCode.missing_comma
		}
	{ code, reason: "${expected}, found ${describe(src, pos)}", pos }
}

parse_value : List(U8), U64, U64, Value.Limits -> Try((Value, U64), Fail)
parse_value = |src, pos, depth, limits| {
	c = at(src, pos)
	if c == '{' {
		(fields, after) = parse_record(src, pos, depth, limits)?
		Ok((rec_of(fields), after))
	} else if c == '[' {
		(items, after) = parse_list(src, pos, depth, ']', limits)?
		Ok((arr_of(items), after))
	} else if c == '"' {
		(s, after) = (if (starts_at(src, pos, "\"\"\"")) parse_block_string(src, pos) else parse_basic_string(src, pos))?
		Ok((text_of(s), after))
	} else if c == 'x' and at(src, pos + 1) == '"' {
		(content, after) = parse_bytes_literal(src, pos)?
		Ok((Bytes(content), after))
	} else if c == '-' or is_digit(c) {
		parse_number(src, pos, limits)
	} else if is_upper(c) {
		parse_variant(src, pos, depth, limits)
	} else if is_lower_start(c) {
		(word, _) = read_ident(src, pos)
		(code, hint) =
			if word == "true" or word == "false" {
				(ErrorCode.boolean_literal, " (booleans are the variants True / False)")
			} else if word == "null" {
				(ErrorCode.null_literal, " (use the variant None)")
			} else {
				(ErrorCode.bare_identifier, "")
			}
		Err({ code, reason: "unexpected identifier '${ErrorCode.shown(word)}': lowercase identifiers can only be record keys${hint}", pos })
	} else {
		# `+1` and `.5`: a number written the way other languages allow.
		code = if (c == '+' or c == '.') ErrorCode.invalid_number else ErrorCode.expected_value
		Err({ code, reason: "expected a value, found ${describe(src, pos)}", pos })
	}
}

nesting_error : Value.Limits, U64 -> Fail
nesting_error = |limits, open| { code: ErrorCode.nesting_too_deep, reason: "nesting deeper than ${limits.max_depth.to_str()} levels", pos: open }

unclosed : List(U8), U64 -> Fail
unclosed = |src, open| { code: ErrorCode.unclosed_bracket, reason: "unclosed '${byte_str(at(src, open))}'", pos: open }

parse_record : List(U8), U64, U64, Value.Limits -> Try((List((Str, Value)), U64), Fail)
parse_record = |src, open, depth, limits| {
	if depth + 1 > limits.max_depth {
		return Err(nesting_error(limits, open))
	}
	var $fields = []
	# Each key and where it is, taken as soon as the key is read, before its
	# colon and value. A key that repeats an earlier one is reported at the
	# second key, before any later error (spec §8), so the keys are checked
	# for repeats when the record ends, or before an error after them. Sorted
	# then, so a record takes O(n log n) whatever its keys (spec §7).
	var $keys = []
	var $pos = skip_trivia(src, open + 1)?
	while at(src, $pos) != '}' {
		if $pos >= src.len() {
			return Err(repeated_first($keys, unclosed(src, open)))
		}
		key_pos = $pos
		(key, after_key) = match parse_key(src, $pos) {
			Ok(read) => read
			Err(e) => return Err(repeated_first($keys, e))
		}
		$keys = $keys.append((key, key_pos))
		(value, after_value) = match record_value(src, key, after_key, depth, limits) {
			Ok(entry) => entry
			Err(e) => return Err(repeated_first($keys, e))
		}
		$fields = $fields.append((key, value))
		$pos = match record_next(src, after_value, open, value) {
			Ok(next) => next
			Err(e) => return Err(repeated_first($keys, e))
		}
	}
	match Value.first_repeated($keys) {
		Ok((key, pos)) => Err(duplicate_key(key, pos))
		Err(_) => Ok(($fields, $pos + 1))
	}
}

## After a record's key: its colon, its value, and where the value ends.
record_value : List(U8), Str, U64, U64, Value.Limits -> Try((Value, U64), Fail)
record_value = |src, key, after_key, depth, limits| {
	colon = skip_trivia(src, after_key)?
	if at(src, colon) != ':' {
		return Err({ code: ErrorCode.missing_colon, reason: "expected ':' after key '${ErrorCode.shown(key)}', found ${describe(src, colon)}", pos: colon })
	}
	parse_value(src, skip_trivia(src, colon + 1)?, depth + 1, limits)
}

## After a record's entry: where the next one starts, or the closing `}`.
record_next : List(U8), U64, U64, Value -> Try(U64, Fail)
record_next = |src, after_value, open, value| {
	p = skip_trivia(src, after_value)?
	if at(src, p) == ',' {
		skip_trivia(src, p + 1)
	} else if at(src, p) == '}' {
		Ok(p)
	} else if p >= src.len() {
		Err(unclosed(src, open))
	} else {
		Err(separator(src, p, value, "expected ',' or '}'"))
	}
}

## `e`, unless one of the keys before it repeats an earlier one: reading in
## order, that error comes first.
repeated_first : List((Str, U64)), Fail -> Fail
repeated_first = |keys, e| match Value.first_repeated(keys) {
	Ok((key, pos)) => duplicate_key(key, pos)
	Err(_) => e
}

duplicate_key : Str, U64 -> Fail
duplicate_key = |key, pos| { code: ErrorCode.duplicate_key, reason: "duplicate key '${ErrorCode.shown(key)}'", pos }

parse_key : List(U8), U64 -> Try((Str, U64), Fail)
parse_key = |src, pos| {
	c = at(src, pos)
	if c == '"' {
		if starts_at(src, pos, "\"\"\"") {
			Err({ code: ErrorCode.block_string_key, reason: "block strings can't be record keys", pos })
		} else {
			parse_basic_string(src, pos)
		}
	} else if is_lower_start(c) {
		Ok(read_ident(src, pos))
	} else if is_upper(c) {
		(word, _) = read_ident(src, pos)
		Err({ code: ErrorCode.uppercase_key, reason: "record keys must start with a lowercase letter or '_'; quote it: \"${ErrorCode.shown(word)}\"", pos })
	} else {
		Err({ code: ErrorCode.expected_key, reason: "expected a record key, found ${describe(src, pos)}", pos })
	}
}

## `open value, value, ... close` with an optional trailing comma.
parse_list : List(U8), U64, U64, U8, Value.Limits -> Try((List(Value), U64), Fail)
parse_list = |src, open, depth, close, limits| {
	if depth + 1 > limits.max_depth {
		return Err(nesting_error(limits, open))
	}
	var $items = []
	var $pos = skip_trivia(src, open + 1)?
	while at(src, $pos) != close {
		if $pos >= src.len() {
			return Err(unclosed(src, open))
		}
		(value, after) = parse_value(src, $pos, depth + 1, limits)?
		$items = $items.append(value)
		p = skip_trivia(src, after)?
		if at(src, p) == ',' {
			$pos = skip_trivia(src, p + 1)?
		} else if at(src, p) == close {
			$pos = p
		} else if p >= src.len() {
			return Err(unclosed(src, open))
		} else {
			return Err(separator(src, p, value, "expected ',' or '${byte_str(close)}'"))
		}
	}
	Ok(($items, $pos + 1))
}

parse_variant : List(U8), U64, U64, Value.Limits -> Try((Value, U64), Fail)
parse_variant = |src, pos, depth, limits| {
	(tag_name, after_tag) = read_ident(src, pos)
	# The payload must follow on the same line: only spaces and tabs in between.
	var $p = after_tag
	while at(src, $p) == ' ' or at(src, $p) == '\t' {
		$p = $p + 1
	}
	p = $p
	if at(src, p) == '(' {
		(args, after) = parse_list(src, p, depth, ')', limits)?
		if args.is_empty() {
			Err({ code: ErrorCode.empty_payload, reason: "empty payload: write '${ErrorCode.shown(tag_name)}' without parentheses", pos: p })
		} else {
			Ok((tag_of(tag_name, args), after))
		}
	} else if at(src, p) == '{' {
		(fields, after) = parse_record(src, p, depth, limits)?
		Ok((tag_of(tag_name, [rec_of(fields)]), after))
	} else {
		Ok((tag_of(tag_name, []), after_tag))
	}
}

# ── numbers ──────────────────────────────────────────────────

parse_number : List(U8), U64, Value.Limits -> Try((Value, U64), Fail)
parse_number = |src, start, limits| {
	# Checked in the reference's order: the literal (a linear scan), what
	# follows it, its length, its exponent. Converted only then, so huge
	# literals stay cheap.
	(end, radix) = number_end(src, start)?
	if end - start > limits.max_number_length {
		return Err({ code: ErrorCode.number_too_long, reason: too_long_reason(limits), pos: start })
	}
	# More hex digits would make an integer longer than the limit in decimal (spec §7).
	if radix == 16 {
		digits_start = (if (at(src, start) == '-') start + 1 else start) + 2
		digits = src.sublist({ start: digits_start, len: end - digits_start }).count_if(|b| b != '_')
		# Every limit n allows (n − 1) · 4/5 digits: only above that is the exact limit
		# worked out, which takes long for a very large n. n isn't 0 here.
		if digits > (limits.max_number_length - 1) // 5 * 4 {
			most = max_hex_digits(limits.max_number_length)
			if digits > most {
				return Err({ code: ErrorCode.number_too_long, reason: "hex literal with more than ${most.to_str()} hex digits", pos: start })
			}
		}
	}
	if radix == 10 and exponent_larger(src.sublist({ start, len: end - start }), limits.max_exponent) {
		return Err({ code: ErrorCode.exponent_too_large, reason: exponent_reason(limits), pos: start })
	}
	Ok((Num(number_text(src, start, end, radix)), end))
}

too_long_reason : Value.Limits -> Str
too_long_reason = |limits| "number literal longer than ${limits.max_number_length.to_str()} characters"

exponent_reason : Value.Limits -> Str
exponent_reason = |limits| "exponent larger than ${limits.max_exponent.to_str()}"

## Whether the hex or binary literal `src` is certain to have more than `max`
## characters in decimal, sign included, by its number of digits alone. With
## its first digit that isn't 0 it is at least radix^(digits − 1), which has
## more than (digits − 1) · log₁₀ radix digits; log₁₀ 2 = 0.30102999…, rounded
## down. False near the limit, where the decimal form decides.
radix_too_long : List(U8), U64, U64 -> Bool
radix_too_long = |src, radix, max| {
	neg = src.first() == Ok('-')
	digits = src.drop_first(if (neg) 3 else 2).drop_if(|b| b == '_')
	match digits.find_first_index(|b| b != '0') {
		Ok(first) => {
			bits = (digits.len() - first - 1).to_u128() * (if (radix == 16) 4 else 1)
			bits * 30102 // 100000 + (if (neg) 2 else 1) > max.to_u128()
		}
		Err(_) => False
	}
}

## Where the number literal at `start` ends, and its radix (10, 16 or 2):
## the literal, and nothing that would make it another token after it.
number_end : List(U8), U64 -> Try((U64, U64), Fail)
number_end = |src, start| {
	digits_start = if (at(src, start) == '-') start + 1 else start
	radix = if (starts_at(src, digits_start, "0x")) 16 else if (starts_at(src, digits_start, "0b")) 2 else 10
	is_valid = |b| if (radix == 16) is_hex(b) else b == '0' or b == '1'
	end =
		if radix == 10 {
			decimal_end(src, start, digits_start)?
		} else {
			digit_run(src, digits_start + 2, is_valid).map_err(|_| invalid_number(src, start))?
		}
	next = at(src, end)
	if is_ident_char(next) or next == '.' {
		return Err(invalid_number(src, start))
	}
	Ok((end, radix))
}

## The normalized text (spec §2) of the number literal from `start` to `end`.
number_text : List(U8), U64, U64, U64 -> Str
number_text = |src, start, end, radix| {
	neg = at(src, start) == '-'
	digits_start = if (neg) start + 1 else start
	if (radix == 10) decimal_text(src, start, end) else radix_text(src, digits_start + 2, end, radix, neg)
}

## The most hex digits in one hex literal for the number limit `n` (spec §7):
## the largest h with 16^h ≤ 10^(n − 1), so that every integer that parses has
## a decimal form, sign included, of at most n characters. 829 for 1000.
##
## Exact, never from a literal: ⌊(n − 1) · log₁₆ 10⌋ with two 18-digit bounds
## of log₁₆ 10, which agree for every limit below 10⁷ and almost every larger
## one; where they don't, a power of 16 decides.
max_hex_digits : U64 -> U64
max_hex_digits = |n| {
	if n == 0 {
		return 0
	}
	m = (n - 1).to_u128()
	# log₁₆ 10 = 0.830482023721840586967…
	low = (m * 830482023721840586 // 1000000000000000000).to_u64_wrap()
	high = (m * 830482023721840587 // 1000000000000000000).to_u64_wrap()
	if low == high {
		return low
	}
	# 16^high ≤ 10^(n − 1) exactly when 16^high, never a power of 10, has at most n − 1 digits.
	var $power = [1]
	var $i = 0
	while $i < high {
		$power = mul_add($power, 16, 0)
		$i = $i + 1
	}
	if ($power.len() <= n - 1) high else low
}

## Digits with optional single `_` between them. Returns the end position.
digit_run : List(U8), U64, (U8 -> Bool) -> Try(U64, {})
digit_run = |src, start, is_valid| {
	if !is_valid(at(src, start)) {
		return Err({})
	}
	var $p = start + 1
	var $go = True
	while $go {
		c = at(src, $p)
		if is_valid(c) {
			$p = $p + 1
		} else if c == '_' and is_valid(at(src, $p + 1)) {
			$p = $p + 2
		} else {
			$go = False
		}
	}
	Ok($p)
}

## `invalid number '0x'`, at the start of the literal, like the other bindings.
invalid_number : List(U8), U64 -> Fail
invalid_number = |src, start| {
	var $e = start + 1
	while is_ident_char(at(src, $e)) or at(src, $e) == '.' {
		$e = $e + 1
	}
	{ code: ErrorCode.invalid_number, reason: "invalid number '${ErrorCode.shown(slice_str(src, start, $e))}'", pos: start }
}

## Where the decimal literal at `start` (digits from `digits_start`) ends:
## `int frac? exp?`, each part only if it is complete.
decimal_end : List(U8), U64, U64 -> Try(U64, Fail)
decimal_end = |src, start, digits_start| {
	bad = |_| { code: ErrorCode.invalid_number, reason: "invalid number", pos: start }
	int_end =
		if at(src, digits_start) == '0' {
			digits_start + 1
		} else if is_nonzero_digit(at(src, digits_start)) {
			digit_run(src, digits_start, is_digit).map_err(bad)?
		} else {
			return Err(bad({}))
		}
	frac_end =
		if at(src, int_end) == '.' and is_digit(at(src, int_end + 1)) {
			digit_run(src, int_end + 1, is_digit).map_err(bad)?
		} else {
			int_end
		}
	c = at(src, frac_end)
	if c == 'e' or c == 'E' {
		sign = at(src, frac_end + 1)
		exp_start = if (sign == '+' or sign == '-') frac_end + 2 else frac_end + 1
		Ok(digit_run(src, exp_start, is_digit) ?? frac_end)
	} else {
		Ok(frac_end)
	}
}

## The normalized text of a decimal literal (spec §2): without `_`, the
## exponent as its value.
decimal_text : List(U8), U64, U64 -> Str
decimal_text = |src, start, end| {
	literal = src
		.sublist({ start, len: end - start })
		.keep_if(|b| b != '_')
		.map(|b| if (b == 'E') 'e' else b)
	bytes_to_str(normalize_exponent(literal))
}

## Whether a decimal literal's exponent is larger than `max`.
exponent_larger : List(U8), U64 -> Bool
exponent_larger = |literal, max| match literal.find_first_index(|b| b == 'e' or b == 'E') {
	Err(_) => False
	Ok(i) => {
		var $exp = 0
		for b in literal.drop_first(i + 1) {
			if is_digit(b) {
				digit = (b - '0').to_u64()
				# Compared before the step, which could overflow for a large `max`.
				if digit > max or $exp > (max - digit) // 10 {
					return True
				}
				$exp = $exp * 10 + digit
			}
		}
		False
	}
}

## The exponent of a decimal literal as its value (§2): `1e+05` is `1e5`, `1e-0` is `1e0`.
normalize_exponent : List(U8) -> List(U8)
normalize_exponent = |literal| {
	var $at = 0
	while $at < literal.len() and at(literal, $at) != 'e' {
		$at = $at + 1
	}
	if $at == literal.len() {
		return literal
	}
	mantissa = literal.sublist({ start: 0, len: $at + 1 })
	rest = literal.sublist({ start: $at + 1, len: literal.len() - $at - 1 })
	negative = at(rest, 0) == '-'
	var $p = if (at(rest, 0) == '+' or negative) 1 else 0
	while $p + 1 < rest.len() and at(rest, $p) == '0' {
		$p = $p + 1
	}
	digits = rest.sublist({ start: $p, len: rest.len() - $p })
	sign = if (negative and digits != ['0']) ['-'] else []
	mantissa.concat(sign).concat(digits)
}

## Hex or binary digits from `start` to `end`, converted to a decimal integer of any size.
## The digits go in 32 bits at a time (8 hex digits, 32 binary ones) into limbs
## of nine decimal digits, not one by one into decimal digits: a literal at the
## hex limit takes about a hundred passes over 111 limbs, not 829 over 1000
## digits (spec §7, "Work").
radix_text : List(U8), U64, U64, U64, Bool -> Str
radix_text = |src, start, end, radix, neg| {
	# Little-endian limbs of base 10^9.
	var $limbs = [0]
	var $chunk = 0
	var $scale = 1
	for b in src.sublist({ start, len: end - start }) {
		if b != '_' {
			$chunk = $chunk * radix + hex_value(b)
			$scale = $scale * radix
			if $scale == chunk_scale {
				$limbs = mul_add($limbs, $scale, $chunk)
				$chunk = 0
				$scale = 1
			}
		}
	}
	limbs = if ($scale > 1) mul_add($limbs, $scale, $chunk) else $limbs
	# The most significant limb as is, the others padded to nine digits.
	var $digits = []
	var $i = limbs.len()
	while $i > 0 {
		$i = $i - 1
		text = (limbs.get($i) ?? 0).to_str().to_utf8()
		pad = if ($digits.is_empty()) 0 else 9 - text.len()
		$digits = $digits.concat(List.repeat('0', pad)).concat(text)
	}
	# The sign stays, also on zero: `-0x0` is `-0`, as `-0` is (spec §2).
	sign = if (neg) "-" else ""
	"${sign}${bytes_to_str($digits)}"
}

## 2^32: digits are taken in chunks this large.
chunk_scale : U64
chunk_scale = 4294967296

limb_base : U64
limb_base = 1000000000

## `limbs` (base 10^9, little-endian) times `factor` plus `add`, in place.
## Each limb is below 10^9 and `factor`, `add` at most 2^32: no step overflows.
mul_add : List(U64), U64, U64 -> List(U64)
mul_add = |limbs, factor, add| {
	var $out = limbs
	var $carry = add
	var $i = 0
	while $i < $out.len() {
		v = ($out.get($i) ?? 0) * factor + $carry
		$out = $out.set($i, v % limb_base) ?? $out
		$carry = v // limb_base
		$i = $i + 1
	}
	while $carry > 0 {
		$out = $out.append($carry % limb_base)
		$carry = $carry // limb_base
	}
	$out
}

# ── strings ──────────────────────────────────────────────────

## Raw bidirectional controls (U+202A–U+202E, U+2066–U+2069, "Trojan Source")
## are not allowed outside escapes. In UTF-8: E2 80 AA–AE and E2 81 A6–A9.
bidi_at : List(U8), U64 -> Bool
bidi_at = |src, p|
	if at(src, p) != 0xE2 {
		False
	} else {
		b1 = at(src, p + 1)
		b2 = at(src, p + 2)
		(b1 == 0x80 and b2 >= 0xAA and b2 <= 0xAE) or (b1 == 0x81 and b2 >= 0xA6 and b2 <= 0xA9)
	}

## Raw control characters (C0, DEL, C1: U+0000–U+001F, U+007F, U+0080–U+009F)
## are allowed outside escapes only as tab and line breaks, where the grammar
## says. In UTF-8, C1 is C2 80–9F. The line and paragraph separators, U+2028
## and U+2029, are refused like them.
control_at : List(U8), U64 -> Bool
control_at = |src, p| {
	c = at(src, p)
	c < 0x20 or c == 0x7F or (c == 0xC2 and at(src, p + 1) >= 0x80 and at(src, p + 1) <= 0x9F) or (c == 0xE2 and separator_at(src, p))
}

## U+2028 or U+2029, in UTF-8 E2 80 A8–A9.
separator_at : List(U8), U64 -> Bool
separator_at = |src, p| at(src, p) == 0xE2 and at(src, p + 1) == 0x80 and (at(src, p + 2) == 0xA8 or at(src, p + 2) == 0xA9)

## A control character that is allowed in comments: tab, LF, and CR before LF.
comment_control_ok : List(U8), U64 -> Bool
comment_control_ok = |src, p| {
	c = at(src, p)
	c == '\t' or c == '\n' or (c == '\r' and at(src, p + 1) == '\n')
}

control_error : List(U8), U64, Str -> Fail
control_error = |src, pos, place| {
	what = if (separator_at(src, pos)) "line or paragraph separator" else "control character"
	example = if (separator_at(src, pos)) "2028" else "1B"
	{ code: ErrorCode.control_character, reason: "raw ${what} in ${place} (write it as an escape, e.g. \\u{${example}})", pos }
}

## A control character in a comment that isn't allowed there: a carriage
## return without a line feed, or another control character.
comment_error : List(U8), U64 -> Fail
comment_error = |src, pos|
	if at(src, pos) == '\r' {
		lone_cr(pos)
	} else {
		control_error(src, pos, "comment")
	}

lone_cr : U64 -> Fail
lone_cr = |pos| { code: ErrorCode.lone_carriage_return, reason: "carriage return without a line feed (line breaks are LF or CRLF)", pos }

bidi_error : U64 -> Fail
bidi_error = |pos| { code: ErrorCode.bidi_control, reason: "raw bidirectional control character (write it as an escape, e.g. \\u{202E})", pos }

parse_basic_string : List(U8), U64 -> Try((Str, U64), Fail)
parse_basic_string = |src, open| {
	var $out = []
	var $pos = open + 1
	while at(src, $pos) != '"' {
		if $pos >= src.len() {
			return Err({ code: ErrorCode.unterminated_string, reason: "unterminated string", pos: open })
		}
		c = at(src, $pos)
		if c == '\\' {
			(escaped, after) = read_escape(src, $pos)?
			$out = $out.concat(escaped)
			$pos = after
		} else if c == '\n' {
			return Err({ code: ErrorCode.string_line_break, reason: "line break in string (use \\n or a \"\"\" block string)", pos: $pos })
		} else if c == '\t' {
			return Err({ code: ErrorCode.control_character, reason: "raw tab in string (use \\t)", pos: $pos })
		} else if control_at(src, $pos) {
			return Err(control_error(src, $pos, "string"))
		} else if bidi_at(src, $pos) {
			return Err(bidi_error($pos))
		} else {
			$out = $out.append(c)
			$pos = $pos + 1
		}
	}
	Ok((bytes_to_str($out), $pos + 1))
}

## At a backslash. Returns the escaped bytes and the position after the escape.
read_escape : List(U8), U64 -> Try((List(U8), U64), Fail)
read_escape = |src, start| {
	e = at(src, start + 1)
	if e == '"' {
		Ok((['"'], start + 2))
	} else if e == '\\' {
		Ok((['\\'], start + 2))
	} else if e == 'n' {
		Ok((['\n'], start + 2))
	} else if e == 'r' {
		Ok((['\r'], start + 2))
	} else if e == 't' {
		Ok((['\t'], start + 2))
	} else if e == 'u' {
		# Also `\\u0041` without braces, as JSON writes it.
		bad = { code: ErrorCode.invalid_unicode_escape, reason: "invalid unicode escape: expected \\u{1-6 hex digits}", pos: start }
		if at(src, start + 2) != '{' {
			return Err(bad)
		}
		var $p = start + 3
		var $cp = 0
		while is_hex(at(src, $p)) and $p - (start + 3) < 6 {
			$cp = $cp * 16 + hex_value(at(src, $p))
			$p = $p + 1
		}
		if $p == start + 3 or at(src, $p) != '}' {
			return Err(bad)
		}
		if $cp > 0x10FFFF or ($cp >= 0xD800 and $cp <= 0xDFFF) {
			return Err({ code: ErrorCode.invalid_unicode_escape, reason: "\\u{${ErrorCode.shown(slice_str(src, start + 3, $p))}} is not a Unicode scalar value", pos: start })
		}
		Ok((utf8_encode($cp), $p + 1))
	} else {
		Err({ code: ErrorCode.invalid_escape, reason: "invalid escape '\\${ErrorCode.shown(char_str(src, start + 1))}'", pos: start })
	}
}

parse_block_string : List(U8), U64 -> Try((Str, U64), Fail)
parse_block_string = |src, open| {
	var $p = open + 3
	while at(src, $p) == ' ' or at(src, $p) == '\t' {
		$p = $p + 1
	}
	content_start =
		if starts_at(src, $p, "\r\n") {
			$p + 2
		} else if at(src, $p) == '\n' {
			$p + 1
		} else {
			return Err({ code: ErrorCode.block_string_opening, reason: "opening \"\"\" must be followed by a line break", pos: $p })
		}

	# Find the closing """, skipping escaped characters.
	var $i = content_start
	var $close = src.len()
	while $i < src.len() {
		if at(src, $i) == '\\' {
			$i = $i + 2
		} else if starts_at(src, $i, "\"\"\"") {
			$close = $i
			$i = src.len()
		} else {
			$i = $i + 1
		}
	}
	if $close == src.len() {
		return Err({ code: ErrorCode.unterminated_block_string, reason: "unterminated block string", pos: open })
	}

	# Lines as (start, end) ranges; CR before LF is dropped.
	var $lines = []
	var $line_start = content_start
	var $j = content_start
	while $j < $close {
		if at(src, $j) == '\n' {
			end = if ($j > $line_start and at(src, $j - 1) == '\r') $j - 1 else $j
			$lines = $lines.append(($line_start, end))
			$line_start = $j + 1
		}
		$j = $j + 1
	}
	indent_bytes = src.sublist({ start: $line_start, len: $close - $line_start })
	if !is_blank(indent_bytes) {
		return Err({ code: ErrorCode.block_string_closing, reason: "closing \"\"\" must be on its own line", pos: $close })
	}
	indent_len = indent_bytes.len()

	var $out = []
	var $first = True
	for (s, e) in $lines {
		line = src.sublist({ start: s, len: e - s })
		decoded =
			if line.starts_with(indent_bytes) {
				decode_block_line(src, s + indent_len, e)?
			} else if is_blank(line) {
				[]
			} else {
				return Err({ code: ErrorCode.block_string_indent, reason: "line is indented less than the closing \"\"\"", pos: s })
			}
		$out = if ($first) $out.concat(decoded) else $out.append('\n').concat(decoded)
		$first = False
	}
	Ok((bytes_to_str($out), $close + 3))
}

decode_block_line : List(U8), U64, U64 -> Try(List(U8), Fail)
decode_block_line = |src, start, end| {
	var $out = []
	var $p = start
	while $p < end {
		c = at(src, $p)
		if c == '\\' {
			(escaped, after) = read_escape(src, $p)?
			$out = $out.concat(escaped)
			$p = after
		} else if c != '\t' and control_at(src, $p) {
			return Err(control_error(src, $p, "block string"))
		} else if bidi_at(src, $p) {
			return Err(bidi_error($p))
		} else {
			$out = $out.append(c)
			$p = $p + 1
		}
	}
	Ok($out)
}

# ── byte strings ─────────────────────────────────────────

## `x"9f86 d081"`: two hex digits per byte, spaces and tabs between bytes.
parse_bytes_literal : List(U8), U64 -> Try((List(U8), U64), Fail)
parse_bytes_literal = |src, start| {
	open = start + 1
	var $out = []
	var $pos = open + 1
	while at(src, $pos) != '"' {
		c = at(src, $pos)
		if $pos >= src.len() {
			return Err({ code: ErrorCode.unterminated_bytes, reason: "unterminated byte string", pos: start })
		} else if c == ' ' or c == '\t' {
			$pos = $pos + 1
		} else if c == '\n' or c == '\r' {
			return Err({ code: ErrorCode.bytes_not_hex, reason: "line break in byte string", pos: $pos })
		} else if is_hex(c) {
			d = at(src, $pos + 1)
			if $pos + 1 >= src.len() {
				return Err({ code: ErrorCode.unterminated_bytes, reason: "unterminated byte string", pos: start })
			}
			if !is_hex(d) {
				return Err({ code: ErrorCode.bytes_odd_digits, reason: "incomplete byte in byte string: two hex digits per byte", pos: $pos })
			}
			$out = $out.append((hex_value(c) * 16 + hex_value(d)).to_u8_wrap())
			$pos = $pos + 2
		} else {
			return Err({ code: ErrorCode.bytes_not_hex, reason: "invalid character ${describe(src, $pos)} in byte string (only hex digits, spaces and tabs)", pos: $pos })
		}
	}
	Ok(($out, $pos + 1))
}

hex_lower : List(U8) -> Str
hex_lower = |content| {
	digits = "0123456789abcdef".to_utf8()
	var $out = []
	for b in content {
		$out = $out.append(at(digits, (b // 16).to_u64())).append(at(digits, (b % 16).to_u64()))
	}
	bytes_to_str($out)
}

# ── trivia ───────────────────────────────────────────────────

skip_trivia : List(U8), U64 -> Try(U64, Fail)
skip_trivia = |src, start| {
	var $p = start
	var $go = True
	while $go {
		c = at(src, $p)
		if c == ' ' or c == '\t' or c == '\n' {
			$p = $p + 1
		} else if c == '\r' and at(src, $p + 1) == '\n' {
			$p = $p + 2
		} else if c == '\r' {
			return Err(lone_cr($p))
		} else if c == '/' and at(src, $p + 1) == '/' {
			while $p < src.len() and at(src, $p) != '\n' {
				if bidi_at(src, $p) {
					return Err(bidi_error($p))
				}
				if control_at(src, $p) and !comment_control_ok(src, $p) {
					return Err(comment_error(src, $p))
				}
				$p = $p + 1
			}
		} else if c == '/' and at(src, $p + 1) == '*' {
			$p = skip_block_comment(src, $p)?
		} else if c == '/' {
			return Err({ code: ErrorCode.stray_slash, reason: "unexpected '/' (comments are // or /* */)", pos: $p })
		} else {
			$go = False
		}
	}
	Ok($p)
}

skip_block_comment : List(U8), U64 -> Try(U64, Fail)
skip_block_comment = |src, open| {
	var $depth = 0
	var $p = open
	while $p < src.len() {
		if starts_at(src, $p, "/*") {
			$depth = $depth + 1
			$p = $p + 2
		} else if starts_at(src, $p, "*/") {
			$depth = $depth - 1
			$p = $p + 2
			if $depth == 0 {
				return Ok($p)
			}
		} else if bidi_at(src, $p) {
			return Err(bidi_error($p))
		} else if control_at(src, $p) and !comment_control_ok(src, $p) {
			return Err(comment_error(src, $p))
		} else {
			$p = $p + 1
		}
	}
	Err({ code: ErrorCode.unterminated_comment, reason: "unterminated block comment", pos: open })
}

# ── helpers ──────────────────────────────────────────────────

## The byte at `pos`, or 0 past the end (0 never matches anything we look for).
at : List(U8), U64 -> U8
at = |src, pos| match src.get(pos) {
	Ok(b) => b
	Err(_) => 0
}

starts_at : List(U8), U64, Str -> Bool
starts_at = |src, pos, prefix| {
	expected = prefix.to_utf8()
	src.sublist({ start: pos, len: expected.len() }) == expected
}

read_ident : List(U8), U64 -> (Str, U64)
read_ident = |src, start| {
	var $p = start
	while is_ident_char(at(src, $p)) {
		$p = $p + 1
	}
	(slice_str(src, start, $p), $p)
}

is_digit = |b| b >= '0' and b <= '9'

is_nonzero_digit = |b| b >= '1' and b <= '9'

is_upper = |b| b >= 'A' and b <= 'Z'

is_lower_start = |b| (b >= 'a' and b <= 'z') or b == '_'

is_ident_char = |b| is_digit(b) or is_upper(b) or is_lower_start(b)

is_hex = |b| is_digit(b) or (b >= 'a' and b <= 'f') or (b >= 'A' and b <= 'F')

is_blank = |content| content.all(|b| b == ' ' or b == '\t')

hex_value : U8 -> U64
hex_value = |b|
	if b >= 'a' {
		(b - 'a').to_u64() + 10
	} else if b >= 'A' {
		(b - 'A').to_u64() + 10
	} else {
		(b - '0').to_u64()
	}

utf8_encode : U64 -> List(U8)
utf8_encode = |cp|
	if cp < 0x80 {
		[cp.to_u8_wrap()]
	} else if cp < 0x800 {
		[(0xC0 + cp // 64).to_u8_wrap(), (0x80 + cp % 64).to_u8_wrap()]
	} else if cp < 0x10000 {
		[(0xE0 + cp // 4096).to_u8_wrap(), (0x80 + (cp // 64) % 64).to_u8_wrap(), (0x80 + cp % 64).to_u8_wrap()]
	} else {
		[
			(0xF0 + cp // 262144).to_u8_wrap(),
			(0x80 + (cp // 4096) % 64).to_u8_wrap(),
			(0x80 + (cp // 64) % 64).to_u8_wrap(),
			(0x80 + cp % 64).to_u8_wrap(),
		]
	}

bytes_to_str : List(U8) -> Str
bytes_to_str = |content| match Str.from_utf8(content) {
	Ok(s) => s
	Err(_) => "" # unreachable: input is valid UTF-8 and escapes are encoded correctly
}

slice_str : List(U8), U64, U64 -> Str
slice_str = |src, start, end| bytes_to_str(src.sublist({ start, len: end - start }))

## Byte strings in order: a prefix comes first.
compare_bytes : List(U8), List(U8) -> [Before, Same, After]
compare_bytes = |a, b| {
	var $i = 0
	while $i < a.len() and $i < b.len() {
		x = at(a, $i)
		y = at(b, $i)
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

byte_str : U8 -> Str
byte_str = |b| bytes_to_str([b])

## The whole character that starts at `pos`.
char_str : List(U8), U64 -> Str
char_str = |src, pos| {
	c = at(src, pos)
	len = if (c < 0x80) 1 else if (c < 0xE0) 2 else if (c < 0xF0) 3 else 4
	bytes_to_str(src.sublist({ start: pos, len }))
}

describe : List(U8), U64 -> Str
describe = |src, pos|
	if pos >= src.len() {
		"end of input"
	} else if at(src, pos) == '\n' {
		"line break"
	} else {
		"'${ErrorCode.shown(char_str(src, pos))}'"
	}

## Line and column (1-based, in code points) of a byte position.
locate : List(U8), Fail -> ParseError
locate = |src, { code, reason, pos }| {
	var $line = 1
	var $column = 1
	for b in src.sublist({ start: 0, len: pos }) {
		if b == '\n' {
			$line = $line + 1
			$column = 1
		} else if b < 0x80 or b >= 0xC0 {
			$column = $column + 1
		}
	}
	{ code, reason, line: $line, column: $column }
}

json_str : Str -> Str
json_str = |s| {
	var $out = ['"']
	for b in s.to_utf8() {
		$out =
			if b == '"' {
				$out.concat(['\\', '"'])
			} else if b == '\\' {
				$out.concat(['\\', '\\'])
			} else if b == '\n' {
				$out.concat(['\\', 'n'])
			} else if b == '\r' {
				$out.concat(['\\', 'r'])
			} else if b == '\t' {
				$out.concat(['\\', 't'])
			} else if b < 0x20 {
				# Other C0 controls as JSON writes them: \u001b
				$out.concat(['\\', 'u', '0', '0', hex_digit(b // 16), hex_digit(b % 16)])
			} else {
				$out.append(b)
			}
	}
	bytes_to_str($out.append('"'))
}

hex_digit : U8 -> U8
hex_digit = |n| if (n < 10) '0' + n else 'a' + n - 10

# A version directive (spec §10) needs a newer version of haus; anywhere else `#` is a syntax error.
expect Value.parse_all("#haus 2\n{ a: 1 }").map_ok(|vs| vs.len()) == Err({ code: "version-directive", reason: "the file starts with a version directive (#haus): it needs a newer version of haus", line: 1, column: 1 })
expect Value.parse_all("\u(FEFF)#haus 2\n1").map_ok(|vs| vs.len()) == Err({ code: "version-directive", reason: "the file starts with a version directive (#haus): it needs a newer version of haus", line: 1, column: 2 })
expect Value.parse_all(" #haus 2").map_ok(|vs| vs.len()).map_err(|e| e.reason) == Err("expected a value, found '#'")

# Your own limits (`parse_all_with`): each at the limit, and just past it.
small : Value.Limits
small = { ..Value.default_limits, max_depth: 3, max_number_length: 8, max_exponent: 99 }

within_small : Str -> Try(U64, Str)
within_small = |input| Value.parse_all_with(input, small).map_ok(|vs| vs.len()).map_err(|e| "${e.code}: ${e.reason} at ${e.line.to_str()}:${e.column.to_str()}")

expect within_small("[[[1]]], { a: { b: [] } }, A(B(C(1))), A { b: B { c: [] } }") == Ok(4)
expect within_small("[[[[1]]]]") == Err("nesting-too-deep: nesting deeper than 3 levels at 1:4")
expect within_small("A(B(C(D(1))))") == Err("nesting-too-deep: nesting deeper than 3 levels at 1:8")
expect within_small("{ a: { b: { c: {} } } }") == Err("nesting-too-deep: nesting deeper than 3 levels at 1:16")
expect within_small("12345678, -1234567, 1_234_56, 0xF_FFFF") == Ok(4)
expect within_small("123456789") == Err("number-too-long: number literal longer than 8 characters at 1:1")
# Five hex digits for a limit of 8: -0xFFFFFF would be -16777215, 9 characters.
expect within_small("0xFFFFFF") == Err("number-too-long: hex literal with more than 5 hex digits at 1:1")
# A hex literal has at most 829 hex digits (spec §7): leading zeros count, `_` doesn't.
expect ["0x${"f".repeat(829)}", "-0x${"f".repeat(829)}", "0x${Str.join_with(List.repeat("f".repeat(100), 8), "_")}_${"f".repeat(29)}"].all(|t| Value.parse_all(t).is_ok())
expect ["0x${"f".repeat(830)}", "-0x${"0".repeat(830)}", "[1, 0x${"F".repeat(830)}]"].map(|t| Value.parse_all(t).map_ok(|_| {}).map_err(|e| (e.code, e.reason, e.column))) == [Err(("number-too-long", "hex literal with more than 829 hex digits", 1)), Err(("number-too-long", "hex literal with more than 829 hex digits", 1)), Err(("number-too-long", "hex literal with more than 829 hex digits", 5))]
# 829 hex digits are at most 999 decimal digits; binary literals need no limit of their own.
expect match Value.parse_all("-0x${"f".repeat(829)}, 0b${"1".repeat(998)}") {
	Ok([Num(hex), Num(bin)]) => hex.count_utf8_bytes() == 1000 and bin.count_utf8_bytes() == 301
	_ => False
}

## The reference for the conversion: decimal digits (little-endian), times
## the radix plus the next digit, one digit at a time.
digit_by_digit : List(U8), U64 -> Str
digit_by_digit = |digits, radix| {
	times_add = |decimal, add| {
		var $carry = add
		var $out = []
		for d in decimal {
			v = d * radix + $carry
			$out = $out.append(v % 10)
			$carry = v // 10
		}
		while $carry > 0 {
			$out = $out.append($carry % 10)
			$carry = $carry // 10
		}
		$out
	}
	var $decimal = [0]
	for b in digits {
		$decimal = times_add($decimal, hex_value(b))
	}
	var $text = []
	for d in $decimal {
		$text = [d.to_u8_wrap() + '0'].concat($text)
	}
	bytes_to_str($text)
}

# Hex and binary literals, short and at the hex limit, convert to the decimal
# that a conversion digit by digit gives.
expect {
	hex = "fedcba9876543210f0e1d2c3b4a5968778695a4b3c2d1e0f".repeat(18).to_utf8()
	binary = "1101001110001".repeat(77).to_utf8()
	lengths = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 826, 827, 829, 998]
	lengths.all(
		|len| {
			cases = [(hex.sublist({ start: 0, len }), 16), (List.repeat('f', len), 16), (binary.sublist({ start: 0, len }), 2)]
			cases.all(|(digits, radix)| radix_text(digits, 0, len, radix, False) == digit_by_digit(digits, radix))
		},
	)
}
expect radix_text("0000000000000000000000000001".to_utf8(), 0, 28, 16, True) == "-1"
# The hex digit limit follows the number limit: the largest h with 16^h ≤ 10^(n − 1).
expect [0, 1, 2, 3, 12, 1000, 2000, 1000000].map(max_hex_digits) == [0, 0, 0, 1, 9, 829, 1660, 830481]
expect Value.parse_all_with("0x${"f".repeat(9)}", { ..small, max_number_length: 12 }).is_ok() and Value.parse_all_with("0x${"f".repeat(10)}", { ..small, max_number_length: 12 }).map_ok(|_| {}).map_err(|e| e.reason) == Err("hex literal with more than 9 hex digits")
expect within_small("1e99, 1e-99") == Ok(2)
expect within_small("1e100") == Err("exponent-too-large: exponent larger than 99 at 1:1")
expect Value.parse_with("[[[1]]]", small).is_ok() and Value.parse_with("[[[[1]]]]", small).is_err()
expect Value.parse_bytes_with("12345678".to_utf8(), small).is_ok() and Value.parse_bytes_with("123456789".to_utf8(), small).is_err()

# The text limit (spec §7.2) counts every character of a text but a byte order
# mark, before it is parsed, and before an invalid byte in it.
five : List(U8) -> Str
five = |input| match Value.parse_bytes_with(input, { ..Value.default_limits, max_text_length: 5 }) {
	Ok(values) => "ok ${values.len().to_str()}"
	Err(e) => "${e.code}: ${e.reason} at ${e.line.to_str()}:${e.column.to_str()}"
}

expect ["\"éé\" ", "\n1, 2", "\u(FEFF)12345", "// 😀"].map(|text| five(text.to_utf8())) == ["ok 1", "ok 2", "ok 1", "ok 0"]
expect ["1    2", "[1,,2,3,4]", "#haus 2"].all(|text| five(text.to_utf8()) == "text-too-long: text longer than 5 characters at 1:1")
expect five("\u(FEFF)123456".to_utf8()) == "text-too-long: text longer than 5 characters at 1:2"
expect five("12345".to_utf8().append(0xFF)) == "invalid-utf8: invalid UTF-8 at 1:6" and five("123456".to_utf8().append(0xFF)) == "text-too-long: text longer than 5 characters at 1:1"
# Larger limits than the defaults, up to the supported depth.
expect Value.parse_all_with("${"[".repeat(300)}${"]".repeat(300)}, 1e7000", { ..Value.default_limits, max_depth: 300, max_exponent: 7000 }).is_ok()
deepest : Value.Limits
deepest = { ..Value.default_limits, max_depth: Value.max_supported_depth }
expect Value.parse_with("${"A(".repeat(1024)}1${")".repeat(1024)}", deepest).is_ok()
expect Value.parse_with("${"{ a: ".repeat(1024)}1${" }".repeat(1024)}", deepest).is_ok()
expect Value.parse_with("${"A { a: ".repeat(1024)}1${" }".repeat(1024)}", deepest).is_ok()
expect Value.parse_with("${"[".repeat(1025)}1${"]".repeat(1025)}", deepest).map_ok(|_| {}).map_err(|e| e.reason) == Err("nesting deeper than 1024 levels")
# A deeper limit than this binding supports is an error that names the maximum, at the start.
too_deep : Value.Limits
too_deep = { ..Value.default_limits, max_depth: 1025 }
expect Value.check_limits(deepest) == Ok({}) and Value.check_limits(too_deep) == Err("max_depth 1025 is more than the supported maximum, 1024")
expect Value.parse_all_with("[]", too_deep).map_ok(|_| {}) == Err({ code: "unsupported-depth", reason: "max_depth 1025 is more than the supported maximum, 1024", line: 1, column: 1 })
expect Value.parse_with("", too_deep).is_err() and Value.parse_bytes_with([], too_deep).is_err() and Value.parse_rest_with("1", too_deep).is_err()
expect Value.parse_all("${"[".repeat(256)}${"]".repeat(256)}").is_ok() and Value.parse_all("${"[".repeat(257)}${"]".repeat(257)}").is_err()

# Error codes (spec §17), decided as the reference parser decides.
code_at : Str -> Str
code_at = |input| match Value.parse_all(input) {
	Ok(_) => "ok"
	Err(e) => "${e.code} at ${e.line.to_str()}:${e.column.to_str()}"
}

# After a value: a payload on a later line, a closing bracket, or a missing comma.
expect code_at("Heartbeat\n{ at: 1 }") == "payload-newline at 2:1"
expect code_at("[A /* c */ (1)]") == "payload-newline at 1:12"
expect code_at("[A(1)\n(2)]") == "missing-comma at 2:1"
expect code_at("[1 }") == "unexpected-closer at 1:4" and code_at("{ a: 1 ]") == "unexpected-closer at 1:8" and code_at("1 )") == "unexpected-closer at 1:3"
expect code_at("[1 2]") == "missing-comma at 1:4" and code_at("{ a: 1 b: 2 }") == "missing-comma at 1:8" and code_at("1 2") == "missing-comma at 1:3"
# Where a value should be: `+` and `.` start numbers elsewhere; lowercase words.
expect code_at("+1") == "invalid-number at 1:1" and code_at("[.5]") == "invalid-number at 1:2" and code_at("{ a: }") == "expected-value at 1:6"
expect code_at("null") == "null-literal at 1:1" and code_at("[true]") == "boolean-literal at 1:2" and code_at("false") == "boolean-literal at 1:1" and code_at("{ a: nil }") == "bare-identifier at 1:6"
# Comments and escapes.
expect code_at("/* a\rb */ 1") == "lone-carriage-return at 1:5" and code_at("// a\rb\n1") == "lone-carriage-return at 1:5" and code_at("1 \r") == "lone-carriage-return at 1:3"
expect code_at("/* \u(1B) */ 1") == "control-character at 1:4" and code_at("/* 1") == "unterminated-comment at 1:1" and code_at("1 / 2") == "stray-slash at 1:3"
expect code_at("\"\\u0041\"") == "invalid-unicode-escape at 1:2" and code_at("\"\\u{D800}\"") == "invalid-unicode-escape at 1:2" and code_at("\"\\x\"") == "invalid-escape at 1:2"
# Hex and binary keep the sign, also on zero: `-0x0` is `-0` (spec §2).
expect Value.parse_all("-0x0, -0b0, -0x0_0, 0x0, 0b0, -0, -0xFF").map_ok(|vs| vs.map(Value.to_test_json)) == Ok(["-0", "-0", "-0", "0", "0", "-0", "-255"].map(|n| "{\"num\":\"${n}\"}"))
# Numbers: the literal, what follows it, its length, its exponent.
expect code_at("1.") == "invalid-number at 1:1" and code_at("007") == "invalid-number at 1:1" and code_at("0x") == "invalid-number at 1:1"
expect Value.parse_all_with("123456789x", small).map_ok(|_| {}).map_err(|e| e.code) == Err("invalid-number")
expect Value.parse_all_with("1234567e100", small).map_ok(|_| {}).map_err(|e| e.code) == Err("number-too-long")
expect Value.parse_all_with("1e100", small).map_ok(|_| {}).map_err(|e| e.code) == Err("exponent-too-large") and Value.parse_all_with("0xe100", small).is_ok()
# Byte strings: an odd digit before the closing quote, or the input ending.
expect code_at("x\"abc\"") == "bytes-odd-digits at 1:5" and code_at("x\"ab\nc\"") == "bytes-not-hex at 1:5" and code_at("x\"ag\"") == "bytes-odd-digits at 1:3"
expect code_at("x\"a") == "unterminated-bytes at 1:1" and code_at("x\"ab") == "unterminated-bytes at 1:1"
# Strings, keys, records.
expect code_at("\"a\nb\"") == "string-line-break at 1:3" and code_at("\"a\tb\"") == "control-character at 1:3" and code_at("\"\u(202E)\"") == "bidi-control at 1:2"
expect code_at("\"a\u(2028)\"") == "control-character at 1:3" and code_at("1 // \u(2029)") == "control-character at 1:6" and code_at("/*\u(2028)*/ 1") == "control-character at 1:3" and code_at("\"\"\"\n\u(2029)\n\"\"\"") == "control-character at 2:1" and code_at("[1\u(2028)]") == "missing-comma at 1:3"
expect code_at("{ A: 1 }") == "uppercase-key at 1:3" and code_at("{ 1: 1 }") == "expected-key at 1:3" and code_at("{ a 1 }") == "missing-colon at 1:5"
expect code_at("{ a: 1, a: 2 }") == "duplicate-key at 1:9" and code_at("{ \"\"\"\n\"\"\": 1 }") == "block-string-key at 1:3" and code_at("[1, 2") == "unclosed-bracket at 1:1"
# `block-string-opening` at what follows the opening quotes and their spaces, or at the end of the input.
expect code_at("\"\"\"") == "block-string-opening at 1:4" and code_at("[\"\"\"  ") == "block-string-opening at 1:7"
expect code_at("A()") == "empty-payload at 1:2" and code_at("\"\"\"x\n\"\"\"") == "block-string-opening at 1:4" and code_at("\"\"\"\n  a\n b\"\"\"") == "block-string-closing at 3:3"
# Invalid UTF-8 is reported where it is; exactly one value where one is expected.
expect Value.parse_bytes([0x5B, 0x31, 0x0A, 0x22, 0xFF, 0x22, 0x5D]).map_ok(|_| {}).map_err(|e| (e.code, e.line, e.column)) == Err(("invalid-utf8", 2, 2))
expect Value.parse("1, 2").map_ok(|_| {}).map_err(|e| e.code) == Err("not-one-value") and Value.parse("").map_ok(|_| {}).map_err(|e| e.code) == Err("not-one-value")
# `not-one-value` is at the end of the input (spec §8).
expect ["1, 2", "", "// c\n", "\u(FEFF)1,\n2 "].map(|text| Value.parse(text).map_ok(|_| {}).map_err(|e| (e.code, e.line, e.column))) == [(1, 5), (1, 1), (2, 1), (2, 3)].map(|(l, c)| Err(("not-one-value", l, c)))
expect Value.parse_all("[1 2]").map_ok(|_| {}).map_err(Value.error_json) == Err("{\"code\":\"missing-comma\",\"message\":\"expected ',' or ']', found '2'\",\"line\":1,\"column\":4,\"hint\":\"Add a comma between the two values.\",\"docs\":\"https://haus-fmt.org/docs/errors#missing-comma\"}")

# Duplicate keys (spec §7): keys are sorted and neighbours compared, so a
# record or object with many keys takes O(n log n), whatever the keys are.
expect Value.first_repeated([("b", 0), ("a", 1), ("c", 2), ("a", 3), ("b", 4)]) == Ok(("a", 3))
expect Value.first_repeated([("x", 9), ("x", 2), ("x", 5)]) == Ok(("x", 5)) and Value.first_repeated([("a", 0), ("ab", 1), ("", 2)]) == Err(NoneRepeated)
expect Value.first_repeated([]) == Err(NoneRepeated) and Value.first_repeated([("é", 0), ("e\u(301)", 1)]) == Err(NoneRepeated)
expect {
	n = 100000
	match Value.parse_all(many_keys(n, "")) {
		Ok([Rec(fields, _)]) => fields.len() == n
		_ => Bool.False
	}
}
expect {
	input = many_keys(100000, ", k99999: 0")
	match Value.parse_all(input) {
		Err({ code, column, .. }) => code == "duplicate-key" and column == input.count_utf8_bytes() - 10
		_ => Bool.False
	}
}
# A repeated key is reported at the second key as soon as it is read, before
# its colon and value (spec §8), and so before an error after it, and after
# one before it.
expect code_at("{ a: 1, b: 2, a: 3, c: }") == "duplicate-key at 1:15" and code_at("{ a: 1, a: [ }") == "duplicate-key at 1:9" and code_at("{ a: [, a: 1 }") == "expected-value at 1:7"
expect code_at("{ a: 1, a: \"\\q\" }") == "duplicate-key at 1:9" and code_at("{ a: 1, a: [1 2] }") == "duplicate-key at 1:9" and code_at("{ a: 1,\n  \"a\" 2 }") == "duplicate-key at 2:3"
expect code_at("[Point { x: 1, y: 2, x: \"\"\"\n }]") == "duplicate-key at 1:22" and code_at("Point({ x: 1, x: 1e99999 })") == "duplicate-key at 1:15" and code_at("{ a: 1, a }") == "duplicate-key at 1:9"
expect code_at("{ a: 1, a: 2 x }") == "duplicate-key at 1:9" and code_at("{ a: 1, a: 2") == "duplicate-key at 1:9" and code_at("{ a: { b: 1, b: 2 }, a: 1 }") == "duplicate-key at 1:14"

## `{ k0: 0, k1: 1, … }` with `n` keys, then `more`.
many_keys : U64, Str -> Str
many_keys = |n, more| {
	var $parts = List.with_capacity(n)
	var $i = 0.U64
	while $i < n {
		$parts = $parts.append("k${$i.to_str()}: ${$i.to_str()}")
		$i = $i + 1
	}
	"{ ${Str.join_with($parts, ", ")}${more} }"
}

# Each value's length is that of its canonical form, and its depth the parser's.
expect ["1", "-1.50e-7", "\"é\\u{1B}\\n\"", "x\"\"", "x\"0b34\"", "[]", "[1,[2],[]]", "{}", "{a:1,\"B\":{c:[]}}", "None", "Some(1)", "P{x:1,y:[2]}", "P(1,{a:2})", "P{}"].all(
	|text| match Value.parse(text) {
		Ok(v) => Value.length(v) == code_points(text.to_utf8())
		Err(_) => False
	},
)
expect ["1", "None", "[]", "Some(1)", "P{x:1}", "P({a:[]})", "[[{a:P(1,[])}]]"].map(|text| Value.parse(text).map_ok(Value.depth) ?? 99) == [0, 0, 1, 1, 1, 2, 5]
# What is over a limit isn't built (spec §7.2): the length counts a comma and a line break too.
expect {
	limits = { ..Value.default_limits, max_text_length: 7, max_depth: 2 }
	code = |built| built.map_ok(|_| {}).map_err(|e| e.code)
	one = Num("1")
	deep = arr_of([arr_of([])])
	[
		code(Value.arr_with([one, one], limits)),
		code(Value.arr_with([one, one, one], limits)),
		code(Value.text_with("abc", limits)),
		code(Value.text_with("a\n\n", limits)),
		code(Value.bytes_with([1], limits)),
		code(Value.bytes_with([1, 2], limits)),
		code(Value.num_with("123456", limits)),
		code(Value.tag_with("Abcdef", [], limits)),
		code(Value.rec_with([("a", deep)], limits)),
		code(Value.arr_with([deep], limits)),
	] == [Ok({}), Err("text-too-long"), Ok({}), Err("text-too-long"), Ok({}), Err("text-too-long"), Err("text-too-long"), Err("text-too-long"), Err("nesting-too-deep"), Err("nesting-too-deep")]
}
expect Value.arr_with([], too_deep).map_ok(|_| {}).map_err(|e| e.code) == Err("unsupported-depth")
# Arrays that each hold the one before twice: the first one over the limit is refused where it is built.
doubled : U64 -> Try(Value, Value.ValueError)
doubled = |times| {
	var $v = Value.arr([])?
	var $i = 0
	while $i < times {
		$v = Value.arr([$v, $v])?
		$i = $i + 1
	}
	Ok($v)
}

expect doubled(21).map_ok(Value.length) == Ok(5 * 2097152 - 3) and [22, 100].all(|n| doubled(n).map_ok(|_| {}).map_err(|e| e.code) == Err("text-too-long"))
# Without a limit the length stops at 2^62, whatever is shared.
expect {
	var $v = arr_of([])
	var $i = 0
	while $i < 100 {
		$v = arr_of([$v, $v])
		$i = $i + 1
	}
	Value.length($v) == 0x4000_0000_0000_0000 and Value.depth($v) == 101
}

# The place of the first container that nests too deep.
expect Value.nests_within(arr_of([Num("1")]), 1) == Ok({}) and Value.nests_within(arr_of([]), 0).is_err()
expect match Value.parse("[1, { b: [], \"pt-BR\": A([], [A { c: [] }]) }]") {
	Ok(v) => [6, 5, 4, 1].map(|n| Value.nests_within(v, n).map_err(|e| e.path)) == [Ok({}), Err("[1][\"pt-BR\"](A)[1][0](A).c"), Err("[1][\"pt-BR\"](A)[1][0]"), Err("[1]")]
	Err(_) => False
}

# Values built in code (spec §11): the constructors build only haus values, a
# number normalized as the parser reads it, within the number limits.
expect ["1E+05", "0xFF", "1_000", "-0x0", "1e-0", "19.90", "0b101", "1e+0005", "-1.5E-07"].map(|n| Value.num(n).map_ok(Value.view)) == ["1e5", "255", "1000", "-0", "1e0", "19.90", "5", "1e5", "-1.5e-7"].map(|n| Ok(Num(n)))
expect ["01", "NaN", "", "1.", " 1", "1 ", "1 // c", "+1", ".5", "-", "0x", "1e", "1e5.5", "abc", "--1", "1,", "1e5x"].all(|n| Value.num(n).map_ok(|_| {}).map_err(|e| e.code) == Err("invalid-number"))
expect Value.num("01").map_ok(|_| {}) == Err({ code: "invalid-number", reason: "invalid number '01': not a number literal" })
# The limits are on the normalized literal (spec §7), whatever its spelling.
num_code : Str -> Str
num_code = |literal| match Value.num(literal) {
	Ok(_) => "ok"
	Err(e) => e.code
}
expect ["9".repeat(1000), "-${"9".repeat(999)}", "1${"_0".repeat(999)}", "0x${"0".repeat(5000)}1", "0x${"f".repeat(829)}", "-0b${"1".repeat(3318)}", "1e6144", "1e-6144", "1e${"0".repeat(2000)}5"].all(|n| num_code(n) == "ok")
expect ["9".repeat(1001), "-${"9".repeat(1000)}", "0x${"f".repeat(831)}", "-0x${"f".repeat(830)}", "0b${"1".repeat(3322)}"].all(|n| num_code(n) == "number-too-long")
expect ["1e6145", "1e-6145", "1e99999999999999999999999"].all(|n| num_code(n) == "exponent-too-large")
expect Value.num("9".repeat(1001)).map_ok(|_| {}) == Err({ code: "number-too-long", reason: "number literal longer than 1000 characters" }) and Value.num("1e7000").map_ok(|_| {}) == Err({ code: "exponent-too-large", reason: "exponent larger than 6144" })
expect Value.num_with("9".repeat(2000), { ..Value.default_limits, max_number_length: 2000 }).is_ok() and Value.num_with("1e99", { ..Value.default_limits, max_exponent: 98 }).map_ok(|_| {}).map_err(|e| e.code) == Err("exponent-too-large")
# A hex or binary literal far over the limit is refused by its length, before the
# conversion: that took 16 seconds for 800,000 hex digits, and grows with their square.
expect [("0x", "f", 1_000_000), ("-0x", "1_f", 300_000), ("0b", "10", 500_000)].all(|(prefix, digits, n)| num_code("${prefix}${digits.repeat(n)}") == "number-too-long")
# Refused early only if the decimal form is too long: at every length around the limit
# both ways agree, for the smallest and the largest literal of that length.
expect {
	lengths = |radix| if (radix == 16) [1, 2, 7, 8, 9, 10, 11, 12] else [1, 28, 29, 30, 31, 32, 33, 34, 40]
	limits = { ..Value.default_limits, max_number_length: 10 }
	[(16, "0x", "f"), (2, "0b", "1")].all(
		|(radix, prefix, highest)| lengths(radix).all(
			|n| ["", "-"].all(
				|sign| ["${sign}${prefix}1${"0".repeat(n - 1)}", "${sign}${prefix}${highest.repeat(n)}"].all(
					|literal| {
						b = literal.to_utf8()
						decimal = number_text(b, 0, b.len(), radix).count_utf8_bytes()
						Value.num_with(literal, limits).is_ok() == (decimal <= 10) and (decimal > 10 or !radix_too_long(b, radix, 10))
					},
				),
			),
		),
	)
}
# The largest limits: nothing overflows, and a short hex literal costs nothing.
expect Value.parse_all_with("0xFF, 1e99999999999999999999999", { ..Value.default_limits, max_number_length: U64.highest, max_exponent: U64.highest }).map_ok(|_| {}).map_err(|e| (e.code, e.column)) == Err(("exponent-too-large", 7))
expect ["A", "Z9", "Some_thing", "NaN"].all(|t| Value.tag(t, []).map_ok(Value.view) == Ok(Tag(t, [])))
expect ["lower", "", "_A", "9A", "A-B", "Ä", "A b"].all(|t| Value.tag(t, []).map_ok(|_| {}).map_err(|e| e.code) == Err("invalid-tag"))
expect Value.tag("lower", []).map_ok(|_| {}) == Err({ code: "invalid-tag", reason: "invalid tag 'lower': a tag is A to Z, then letters, digits and _" })
expect Value.rec([("a", text_of("x")), ("b", Value.bool(True)), ("a", arr_of([]))]).map_ok(|_| {}) == Err({ code: "duplicate-key", reason: "duplicate key 'a'" })
expect match Value.rec([("b", text_of("x")), ("a", Bytes([0x0B]))]).map_ok(Value.view) {
	Ok(Rec([("b", x), ("a", y)])) => Value.to_test_json(x) == "\"x\"" and Value.to_test_json(y) == "{\"bytes\":\"0b\"}"
	_ => False
}
expect [Value.bool(True), Value.bool(False)].map(Value.to_test_json) == ["{\"tag\":\"True\"}", "{\"tag\":\"False\"}"]
# A value built in code is the same value parsed.
expect match (Value.num("0x10"), Value.parse("[Point(16, \"a\"), x\"ff\"]")) {
	(Ok(n), Ok(parsed)) =>
		match Value.tag("Point", [n, text_of("a")]) {
			Ok(point) => Value.arr([point, Bytes([0xFF])]).map_ok(|v| v == parsed) == Ok(True)
			Err(_) => False
		}
	_ => False
}
# `==` is structural: keys in the same order (haus equality is `Encode.equals`), and any depth.
expect Value.parse("{ a: 1E5, b: [Some(x\"FF\")] }") == Value.parse("{a:1e5,b:[Some(x\"ff\")]}") and Value.parse("{ a: 1, b: 2 }") != Value.parse("{ b: 2, a: 1 }")
expect Value.parse("[1.0, A(1)]") != Value.parse("[1, A(1)]") and Value.parse("A(1)") != Value.parse("A(1, 2)") and Value.parse("\"a\"") != Value.parse("x\"61\"")
expect nest_arrays(100_000, text_of("a")) == nest_arrays(100_000, text_of("a")) and nest_arrays(100_000, text_of("a")) != nest_arrays(100_000, text_of("b"))

## `leaf` in `n` arrays.
nest_arrays : U64, Value -> Value
nest_arrays = |n, leaf| {
	var $v = leaf
	var $i = 0
	while $i < n {
		$v = arr_of([$v])
		$i = $i + 1
	}
	$v
}
