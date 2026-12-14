## Rules of the rule language (spec/rules.md), compiled, and checking a
## value with them (§9): the rule engine of the Roc binding.
##
## Roc loads no schema at run time: `haus-gen` (part of `haus-fmt-build`)
## runs every load check of §8 when it generates a module, and writes the
## rules of the module's file as a `Program` in bytes (the format of Rust's
## `haus::rules::Program::to_bytes`). The module reads them with `load` and
## its decoders and encoders check its types with `check`. A program is
## plain data: the automaton of each pattern, proven unambiguous when it was
## compiled, and each condition as a flat list of operations with its calls
## inlined. Checking a value is linear in its length (§9.6): one pass over
## its text per pattern, at most one path per position, no backtracking,
## and no operation that can fail.
##
##     program = Rules.load(bytes) ?? Rules.empty
##     Rules.check(program, 0, value)   # Ok({}), or Err("the latitude is out of range")
import Value

Rules := [].{

	## The rules of one schema file, compiled: the rule of each type by its
	## index, and the conditions of each named pattern with conditions.
	Program : { types : List(TypeRule), patterns : List(List(Condition)) }

	## A type's rule: its tag clause (§4.3) and its case clauses (§4.2).
	TypeRule : { tag : [None, Some(TagClause)], clauses : List(CaseClause) }

	## `where tag is PATTERN [otherwise "…"]`.
	TagClause : { matcher : Matcher, otherwise : [None, Some(Str)] }

	## `where Tag(…): conditions`: the case's tag, what each binder name is
	## bound to, the conditions, and the captures they read.
	CaseClause : { tag : Str, binds : List(Bind), conditions : List(Condition), captures : List(CapLoc) }

	## A binder name: the path of its argument in the case's payload (the
	## argument's index, then the index inside each nested binder) and its kind.
	Bind : { path : List(U64), kind : [Text, Bytes, Int, Exact, Float] }

	## A condition of a clause or of a named pattern, with its message, and
	## the binder names of floats written in it: a NaN among them fails it (§6.6).
	Condition : { test : [Is(U64, Matcher), Expr(List(Op))], otherwise : [None, Some(Str)], nan : List(U64) }

	## A pattern as an `is` checks it (§9.2): length first (the bound N, if
	## it has one), the match, then the checks after it, in post-order.
	Matcher : { automaton : Automaton, checks : List(Check), bound : [None, Some(U64)] }

	## A check after a match: an integer capture's range, or a named
	## pattern's conditions where its use (at `slot`) took part.
	Check : [Range({ slot : U64, lo : I64, hi : I64 }), Conditions({ slot : U64, pattern : U64, captures : List(CapLoc) })]

	## Where a capture's text is: in the match of the `run`-th `is` of a
	## clause, at slot `slot`; an integer capture's value is the number its digits spell.
	CapLoc : { run : U64, slot : U64, int : Bool }

	## The position automaton of a pattern (§5.5): state 0 is the start,
	## states 1… are the positions, each reading one character of its class;
	## each edge crosses the openings and closings of captures.
	Automaton : { classes : List(Class), edges : List(List((U64, List(Mark)))), finals : List([None, Some(List(Mark))]), slots : U64 }

	## A set of code points: a table for ASCII, and its code points from 128 on
	## as sorted maximal runs (searched by halves).
	Class : { ascii : List(Bool), wide : List((U64, U64)) }

	## A capture's opening or closing, by its slot.
	Mark : [Open(U64), Close(U64)]

	## One operation of a condition on a stack (Rust's `haus::rules::Op`).
	Op : [
		Int(I64),
		Text(Str),
		Lit(Str),
		Arg(U64),
		Cap(U64),
		Has(U64),
		Default(U64, Literal),
		Len,
		Neg,
		Add,
		Sub,
		Mul,
		Div(I64),
		Mod(I64),
		Cmp([Eq, Ne, Lt, Le, Gt, Ge]),
		InRange,
		InSet(List(Literal)),
		Not,
		And,
		Or,
		Select,
	]

	## A literal of a set or a default: a string, or an integer as its decimal text.
	Literal : [TextLit(Str), NumLit(Str)]

	## No rules.
	empty : Program
	empty = { types: [], patterns: [] }

	## The program in `bytes`, as `haus::rules::Program::to_bytes` writes
	## it; `BadProgram` for anything else.
	load : List(U8) -> Try(Program, [BadProgram])
	load = |bytes| {
		if bytes.first() != Ok(version) {
			return Err(BadProgram)
		}
		(program, end) = program_at(bytes, 1)?
		if (end == bytes.len()) Ok(program) else Err(BadProgram)
	}

	## `load` for the bytes written in lowercase hex, as generated modules carry them.
	load_hex : Str -> Try(Program, [BadProgram])
	load_hex = |hex| {
		digit = |c| if (c >= '0' and c <= '9') Ok(c - '0') else if (c >= 'a' and c <= 'f') Ok(c - 'a' + 10) else Err(BadProgram)
		text = hex.to_utf8()
		if text.len() % 2 != 0 {
			return Err(BadProgram)
		}
		var $bytes = List.with_capacity(text.len() // 2)
		var $i = 0
		while $i < text.len() {
			$bytes = $bytes.append(digit(text.get($i) ?? 'x')? * 16 + digit(text.get($i + 1) ?? 'x')?)
			$i = $i + 2
		}
		load($bytes)
	}

	## Checks the rule of the type at `index` on `value`, the value its
	## shape decoded (§9.1): its tag clause, then the clause of its case.
	## The message of the first failure (§9.3), if any. A type without a
	## rule accepts every value.
	check : Program, U64, Value -> Try({}, Str)
	check = |program, index, value| {
		rule = match program.types.get(index) {
			Ok(r) => r
			Err(_) => return Ok({})
		}
		(tag, args) = match value.view() {
			Tag(t, a) => (t, a)
			_ => return Err(no_match)
		}
		match rule.tag {
			Some(clause) => {
				# A value with a payload is no tag (§4.3), even `T {}`.
				if !args.is_empty() {
					return Err(message(clause.otherwise, no_match))
				}
				check_tag_clause(program, clause, tag)?
			}
			None => {}
		}
		match rule.clauses.find_first(|c| c.tag == tag) {
			Ok(clause) => check_clause(program, clause, args)
			Err(_) => Ok({})
		}
	}

	## Checks the value without payload whose tag is `tag` with the tag
	## clause of the type at `index` alone (spec/rules.md Appendix A, `@TYPE`
	## lines); a type without one accepts it.
	check_tag : Program, U64, Str -> Try({}, Str)
	check_tag = |program, index, tag| match program.types.get(index) {
		Ok({ tag: Some(clause), clauses: _ }) => check_tag_clause(program, clause, tag)
		_ => Ok({})
	}
}

# ── checking ─────────────────────────────────────────────────

## The fixed texts of a failure without `otherwise` (§9.3).
no_match : Str
no_match = "does not match"

out_of_range : Str
out_of_range = "a capture is out of its range"

not_holding : Str
not_holding = "a condition does not hold"

message : [None, Some(Str)], Str -> Str
message = |otherwise, fixed| match otherwise {
	Some(own) => own
	None => fixed
}

## A value on the stack of a condition, or bound to a binder name.
V : [Bool(Bool), Int(I64), Text(Str), Bytes(List(U8)), Exact(Str), Float(F64), Lit(Str)]

## The text an `is` matched, as UTF-8, and each slot's start and end offsets.
Run : { text : List(U8), offsets : List(U64) }

## The offset of a capture that took no part in the match.
absent : U64
absent = 18_446_744_073_709_551_615

## The tag checked as `s is p` checks a string, without length first (§4.3).
check_tag_clause : Rules.Program, Rules.TagClause, Str -> Try({}, Str)
check_tag_clause = |program, clause, tag| {
	_ = check_is(program, clause.matcher, tag, clause.otherwise, [], [], Bool.False)?
	Ok({})
}

check_clause : Rules.Program, Rules.CaseClause, List(Value) -> Try({}, Str)
check_clause = |program, clause, args| {
	var $binds = []
	for b in clause.binds {
		$binds = $binds.append(bind(b, args).map_err(|_| no_match)?)
	}
	var $runs = []
	for c in clause.conditions {
		if c.nan.any(|i| is_nan(at_v($binds, i))) {
			return Err(message(c.otherwise, not_holding))
		}
		match c.test {
			Is(i, matcher) => {
				s = match at_v($binds, i) {
					Text(t) => t
					_ => return Err(no_match)
				}
				$runs = check_is(program, matcher, s, c.otherwise, $binds, $runs, Bool.True)?
			}
			Expr(code) =>
				if !eval(code, { binds: $binds, runs: $runs, captures: clause.captures }) {
					return Err(message(c.otherwise, not_holding))
				}
		}
	}
	Ok({})
}

## `s is p` (§9.2): length first (unless `length_first` is false, for a
## tag), the match, then the checks after it. The runs with this match added.
check_is : Rules.Program, Rules.Matcher, Str, [None, Some(Str)], List(V), List(Run), Bool -> Try(List(Run), Str)
check_is = |program, m, s, otherwise, binds, runs, length_first| {
	text = s.to_utf8()
	match m.bound {
		Some(n) if length_first and too_long(text, n) => return Err("longer than ${n.to_str()} characters")
		_ => {}
	}
	offsets = match run(m.automaton, text) {
		Match(o) => o
		NoMatch => return Err(message(otherwise, no_match))
	}
	all = runs.append({ text, offsets })
	match post_order(program, m, binds, all, offsets, text) {
		Ok({}) => Ok(all)
		# Without a message of its own, the `is` condition's, else the fixed text.
		Err(Range) => Err(message(otherwise, out_of_range))
		Err(Condition(Some(own))) => Err(own)
		Err(Condition(None)) => Err(message(otherwise, not_holding))
	}
}

## The checks of the last match (`offsets` over `text`), innermost first.
post_order : Rules.Program, Rules.Matcher, List(V), List(Run), List(U64), List(U8) -> Try({}, [Range, Condition([None, Some(Str)])])
post_order = |program, m, binds, runs, offsets, text| {
	took_part = |slot| at_u64(offsets, 2 * slot) != absent
	for check in m.checks {
		match check {
			Range({ slot, lo, hi }) if took_part(slot) => {
				start = at_u64(offsets, 2 * slot)
				n = digits(text.sublist({ start, len: at_u64(offsets, 2 * slot + 1) - start }))
				if n < lo or n > hi {
					return Err(Range)
				}
			}
			Conditions({ slot, pattern, captures }) if took_part(slot) => {
				env = { binds, runs, captures }
				for c in program.patterns.get(pattern) ?? [] {
					holds = match c.test {
						Expr(code) => eval(code, env)
						Is(_, _) => Bool.True
					}
					if !holds {
						return Err(Condition(c.otherwise))
					}
				}
			}
			_ => {}
		}
	}
	Ok({})
}

## Whether `text` has more than `n` code points, counting at most `n + 1`.
too_long : List(U8), U64 -> Bool
too_long = |text, n| {
	if text.len() <= n {
		return Bool.False
	}
	var $count = 0
	for b in text {
		if b < 0x80 or b >= 0xC0 {
			$count = $count + 1
			if $count > n {
				return Bool.True
			}
		}
	}
	Bool.False
}

## The value a binder name is bound to: its argument, found by its path in
## the case's payload, as a value of its kind; an error if the payload
## doesn't have the case's shape there.
bind : Rules.Bind, List(Value) -> Try(V, [Shape])
bind = |b, args| {
	var $args = args
	var $v = Err(Shape)
	for i in b.path {
		x = $args.get(i).map_err(|_| Shape)?
		$v = Ok(x)
		$args = match x.view() {
			Tag(_, inner) => inner
			_ => []
		}
	}
	v = $v?
	match (b.kind, v.view()) {
		(Text, Text(s)) => Ok(Text(s))
		(Bytes, Bytes(bs)) => Ok(Bytes(bs))
		(Int, Num(n)) => I64.from_str(n).map_ok(|x| Int(x)).map_err(|_| Shape)
		(Exact, Num(n)) => Ok(Exact(n))
		(Float, Num(n)) => F64.from_str(n).map_ok(|x| Float(x)).map_err(|_| Shape)
		(Float, Tag("NaN", [])) => Ok(Float(nan))
		(Float, Tag("Infinity", [])) => Ok(Float(infinity))
		(Float, Tag("NegInfinity", [])) => Ok(Float(-infinity))
		_ => Err(Shape)
	}
}

nan : F64
nan = 0.0.F64 / 0.0.F64

infinity : F64
infinity = 1.0.F64 / 0.0.F64

is_nan : V -> Bool
is_nan = |v| match v {
	Float(x) => x != x
	_ => Bool.False
}

at_v : List(V), U64 -> V
at_v = |list, i| list.get(i) ?? Bool(Bool.False)

at_u64 : List(U64), U64 -> U64
at_u64 = |list, i| list.get(i) ?? absent

## The value of an integer capture: at most 18 digits (§5.4), so it fits.
digits : List(U8) -> I64
digits = |text| text.fold(0, |n, b| n * 10 + (b - '0').to_i64())

# ── matching ─────────────────────────────────────────────────

## Runs `a` over `text` (UTF-8) in one pass, one path per position: the
## byte offsets of each slot's start and end on the accepting path
## (`absent` where a capture took no part), or NoMatch.
run : Rules.Automaton, List(U8) -> [Match(List(U64)), NoMatch]
run = |a, text| {
	var $live = [(0, List.repeat(absent, 2 * a.slots))]
	# The step at which each state was last entered: a second path into one
	# position, impossible in an unambiguous pattern, is never taken.
	var $stamp = List.repeat(0, a.classes.len())
	var $step = 0
	var $at = 0
	while $at < text.len() {
		(c, width) = code_point(text, $at)
		$step = $step + 1
		var $next = []
		for (src, offsets) in $live {
			for (target, marks) in a.edges.get(src) ?? [] {
				entered = ($stamp.get(target) ?? $step) == $step
				if !entered and contains(a.classes.get(target) ?? { ascii: [], wide: [] }, c) {
					$stamp = $stamp.set(target, $step) ?? $stamp
					$next = $next.append((target, apply(offsets, marks, $at)))
				}
			}
		}
		if $next.is_empty() {
			return NoMatch
		}
		$live = $next
		$at = $at + width
	}
	for (state, offsets) in $live {
		match a.finals.get(state) {
			Ok(Some(marks)) => return Match(apply(offsets, marks, text.len()))
			_ => {}
		}
	}
	NoMatch
}

apply : List(U64), List(Rules.Mark), U64 -> List(U64)
apply = |offsets, marks, at| marks.fold(
	offsets,
	|out, mark| match mark {
		Open(s) => out.set(2 * s, at) ?? out
		Close(s) => out.set(2 * s + 1, at) ?? out
	},
)

## Whether `c` is in the class: the table for ASCII, else a search by halves
## over its runs, in time logarithmic in their number (spec/rules.md §9.6).
contains : Rules.Class, U64 -> Bool
contains = |class, c|
	if c < 128 {
		class.ascii.get(c) ?? Bool.False
	} else {
		# The first run that doesn't end below c.
		var $lo = 0
		var $hi = class.wide.len()
		while $lo < $hi {
			mid = ($lo + $hi) // 2
			match class.wide.get(mid) {
				Ok((_, end)) if end < c => {
					$lo = mid + 1
				}
				_ => {
					$hi = mid
				}
			}
		}
		match class.wide.get($lo) {
			Ok((start, _)) => start <= c
			Err(_) => Bool.False
		}
	}

## The code points of `ranges` from 128 on, as sorted maximal runs.
wide_runs : List((U64, U64)) -> List((U64, U64))
wide_runs = |ranges| {
	wide = ranges.keep_if(|(lo, hi)| hi >= 128 and lo <= hi).map(|(lo, hi)| (if (lo < 128) 128 else lo, hi))
	sorted = wide.sort_with(|(a, _), (b, _)| if (a < b) Before else if (a > b) After else Same)
	sorted.fold(
		[],
		|runs, (lo, hi)| match runs.last() {
			Ok((plo, phi)) if lo <= phi + 1 => runs.drop_last(1).append((plo, if (hi > phi) hi else phi))
			_ => runs.append((lo, hi))
		},
	)
}

## The code point at `at` in valid UTF-8, and its length in bytes.
code_point : List(U8), U64 -> (U64, U64)
code_point = |text, at| {
	byte = |i| (text.get(at + i) ?? 0).to_u64()
	b = byte(0)
	if b < 0x80 {
		(b, 1)
	} else if b < 0xE0 {
		((b % 0x20) * 0x40 + byte(1) % 0x40, 2)
	} else if b < 0xF0 {
		((b % 0x10) * 0x1000 + (byte(1) % 0x40) * 0x40 + byte(2) % 0x40, 3)
	} else {
		((b % 0x08) * 0x40000 + (byte(1) % 0x40) * 0x1000 + (byte(2) % 0x40) * 0x40 + byte(3) % 0x40, 4)
	}
}

# ── conditions ───────────────────────────────────────────────

## What conditions read: the values bound by the binder, the texts the
## `is` conditions matched with their offsets, and the capture table.
Env : { binds : List(V), runs : List(Run), captures : List(Rules.CapLoc) }

## A capture's value, if it took part in the match.
capture : Env, U64 -> Try(V, [Absent])
capture = |env, i| {
	loc = env.captures.get(i).map_err(|_| Absent)?
	r = env.runs.get(loc.run).map_err(|_| Absent)?
	start = at_u64(r.offsets, 2 * loc.slot)
	if start == absent {
		return Err(Absent)
	}
	bytes = r.text.sublist({ start, len: at_u64(r.offsets, 2 * loc.slot + 1) - start })
	if (loc.int) Ok(Int(digits(bytes))) else Ok(Text(Str.from_utf8(bytes) ?? ""))
}

## Evaluates a condition: a loop over at most 4096 operations (§7.4),
## however deep the condition nests; nothing in it can fail (§9.4). The
## intervals of §6.5, checked when the rules were compiled, prove that no
## integer operation overflows.
eval : List(Rules.Op), Env -> Bool
eval = |code, env| {
	var $stack = []
	for op in code {
		v = match op {
			Int(n) => Int(n)
			Text(s) => Text(s)
			Lit(s) => Lit(s)
			Arg(i) => at_v(env.binds, i)
			Cap(i) => capture(env, i) ?? Bool(Bool.False)
			Has(i) => Bool(capture(env, i).is_ok())
			Default(i, d) =>
				match capture(env, i) {
					Ok(x) => x
					Err(_) =>
						match d {
							TextLit(t) => Text(t)
							NumLit(n) => Int(I64.from_str(n) ?? 0)
						}
				}
			Len => {
				(a, rest) = pop($stack)
				$stack = rest
				match a {
					Text(s) => Int(code_points(s.to_utf8()).to_i64_wrap())
					Bytes(b) => Int(b.len().to_i64_wrap())
					_ => Int(0)
				}
			}
			Neg => {
				(a, rest) = pop($stack)
				$stack = rest
				Int(-int(a))
			}
			Div(k) => {
				(a, rest) = pop($stack)
				$stack = rest
				Int(floor_div(int(a), k))
			}
			Mod(k) => {
				(a, rest) = pop($stack)
				$stack = rest
				Int(floor_mod(int(a), k))
			}
			Not => {
				(a, rest) = pop($stack)
				$stack = rest
				Bool(!boolean(a))
			}
			InSet(set) => {
				(a, rest) = pop($stack)
				$stack = rest
				Bool(set.any(|l| member(a, l)))
			}
			Add | Sub | Mul | Cmp(_) | And | Or => {
				(b, rest1) = pop($stack)
				(a, rest2) = pop(rest1)
				$stack = rest2
				match op {
					Add => Int(int(a) + int(b))
					Sub => Int(int(a) - int(b))
					Mul => Int(int(a) * int(b))
					Cmp(c) => Bool(holds(c, order(a, b)))
					And => Bool(boolean(a) and boolean(b))
					_ => Bool(boolean(a) or boolean(b))
				}
			}
			InRange | Select => {
				(c, rest1) = pop($stack)
				(b, rest2) = pop(rest1)
				(a, rest3) = pop(rest2)
				$stack = rest3
				match op {
					# `a in b..c`
					InRange => Bool(holds(Le, order(b, a)) and holds(Le, order(a, c)))
					# `if a then b else c`: both branches evaluated, nothing can fail (§9.4).
					_ => if (boolean(a)) b else c
				}
			}
		}
		$stack = $stack.append(v)
	}
	boolean(pop($stack).0)
}

pop : List(V) -> (V, List(V))
pop = |stack| match stack.last() {
	Ok(v) => (v, stack.drop_last(1))
	Err(_) => (Bool(Bool.False), stack)
}

int : V -> I64
int = |v| match v {
	Int(n) => n
	_ => 0
}

boolean : V -> Bool
boolean = |v| match v {
	Bool(b) => b
	_ => Bool.False
}

code_points : List(U8) -> U64
code_points = |text| text.fold(0, |n, b| if (b < 0x80 or b >= 0xC0) n + 1 else n)

## Division by a positive literal, rounding down; its remainder, `0..k−1`.
floor_div : I64, I64 -> I64
floor_div = |a, k| if (a % k < 0) a // k - 1 else a // k

floor_mod : I64, I64 -> I64
floor_mod = |a, k| if (a % k < 0) a % k + k else a % k

Order : [Less, Equal, Greater, Unordered]

holds : [Eq, Ne, Lt, Le, Gt, Ge], Order -> Bool
holds = |c, o| match (c, o) {
	(_, Unordered) => Bool.False
	(Eq, _) => o == Equal
	(Ne, _) => o != Equal
	(Lt, _) => o == Less
	(Le, _) => o != Greater
	(Gt, _) => o == Greater
	(Ge, _) => o != Less
}

## How two values of one kind compare (§6.2, §6.6): integers, texts (by
## their code points), compared-only numbers by value (a float as its
## value, a NaN with nothing).
order : V, V -> Order
order = |a, b| match (a, b) {
	(Int(x), Int(y)) => compare_i64(x, y)
	(Text(x), Text(y)) => compare_bytes(x.to_utf8(), y.to_utf8())
	(Exact(x), Exact(y)) | (Exact(x), Lit(y)) | (Lit(x), Exact(y)) | (Lit(x), Lit(y)) => decimal_compare(x, y)
	(Float(x), Float(y)) => compare_f64(x, y)
	(Float(x), Lit(y)) => compare_f64(x, literal_f64(y))
	(Lit(x), Float(y)) => compare_f64(literal_f64(x), y)
	_ => Unordered
}

compare_i64 : I64, I64 -> Order
compare_i64 = |x, y| if (x < y) Less else if (x > y) Greater else Equal

compare_f64 : F64, F64 -> Order
compare_f64 = |x, y| if (x < y) Less else if (x > y) Greater else if (x == y) Equal else Unordered

## Byte by byte, which is code point by code point in UTF-8.
compare_bytes : List(U8), List(U8) -> Order
compare_bytes = |x, y| {
	var $i = 0
	while $i < x.len() and $i < y.len() {
		(a, b) = (x.get($i) ?? 0, y.get($i) ?? 0)
		if a != b {
			return if (a < b) Less else Greater
		}
		$i = $i + 1
	}
	compare_i64(x.len().to_i64_wrap(), y.len().to_i64_wrap())
}

## A literal compared with a float: at most 2^53 in magnitude (§6.6), so
## the float holds it exactly.
literal_f64 : Str -> F64
literal_f64 = |s| F64.from_str(s) ?? nan

member : V, Rules.Literal -> Bool
member = |a, l| match (a, l) {
	(Text(x), TextLit(y)) => x == y
	(Int(x), NumLit(y)) => I64.from_str(y) == Ok(x)
	(Exact(_), NumLit(y)) | (Float(_), NumLit(y)) => holds(Eq, order(a, Lit(y)))
	_ => Bool.False
}

## A decimal number literal as normalized (`-12.50e-3`): its sign, its
## significant digits (no leading or trailing zeros; none for zero) and
## the power of ten of its last digit.
Parts : { neg : Bool, digits : List(U8), exp : I128 }

parts : Str -> Parts
parts = |s| {
	b = s.to_utf8()
	neg = b.first() == Ok('-')
	unsigned = if (neg or b.first() == Ok('+')) b.drop_first(1) else b
	(mantissa, exp) = match unsigned.find_first_index(|c| c == 'e' or c == 'E') {
		Ok(at) => (unsigned.take_first(at), I128.from_str(Str.from_utf8(unsigned.drop_first(at + 1)) ?? "0") ?? 0)
		Err(_) => (unsigned, 0)
	}
	(whole, frac) = match mantissa.find_first_index(|c| c == '.') {
		Ok(at) => (mantissa.take_first(at), mantissa.drop_first(at + 1))
		Err(_) => (mantissa, [])
	}
	all = whole.concat(frac)
	lead = count_while(all, |c| c == '0')
	rest = all.drop_first(lead)
	var $kept = rest.len()
	while $kept > 0 and rest.get($kept - 1) == Ok('0') {
		$kept = $kept - 1
	}
	trail = rest.len() - $kept
	{ neg, digits: rest.take_first(rest.len() - trail), exp: exp - frac.len().to_i128() + trail.to_i128() }
}

count_while : List(U8), (U8 -> Bool) -> U64
count_while = |list, pred| list.find_first_index(|c| !pred(c)) ?? list.len()

## Two decimal literals compared by value: `19.90` equals `19.9`, `-0` equals `0`.
decimal_compare : Str, Str -> Order
decimal_compare = |a, b| {
	(x, y) = (parts(a), parts(b))
	sign = |p| if (p.digits.is_empty()) 0 else if (p.neg) -1 else 1
	(sx, sy) = (sign(x), sign(y))
	if sx != sy or sx == 0 {
		return compare_i64(sx, sy)
	}
	lead = |p| p.digits.len().to_i128() + p.exp
	magnitude =
		if lead(x) < lead(y) {
			Less
		} else if lead(x) > lead(y) {
			Greater
		} else {
			# Without trailing zeros, digit by digit, the shorter as if padded with zeros.
			compare_bytes(x.digits, y.digits)
		}
	if sx > 0 {
		magnitude
	} else {
		match magnitude {
			Less => Greater
			Greater => Less
			other => other
		}
	}
}

# ── the program's bytes ──────────────────────────────────────

# Integers are LEB128 (signed ones zigzagged), strings and lists their
# length first, an option a byte 0 or 1 and then its value: Rust's
# `haus::rules::wire`. Each reader takes the bytes and where to start, and
# gives what it read and where it stopped.

## The format's version, the first byte: a program written by another version isn't read.
version : U8
version = 1

Read(a) : Try((a, U64), [BadProgram])

byte_at : List(U8), U64 -> Read(U8)
byte_at = |bytes, at| match bytes.get(at) {
	Ok(b) => Ok((b, at + 1))
	Err(_) => Err(BadProgram)
}

u64_at : List(U8), U64 -> Read(U64)
u64_at = |bytes, at| {
	var $n = 0
	var $scale = 1
	var $i = at
	while $i < at + 10 {
		(b, next) = byte_at(bytes, $i)?
		$i = next
		$n = $n + (b % 0x80).to_u64() * $scale
		if b < 0x80 {
			return Ok(($n, $i))
		}
		$scale = if ($scale < 0x200000000000000) $scale * 0x80 else 0
	}
	Err(BadProgram)
}

i64_at : List(U8), U64 -> Read(I64)
i64_at = |bytes, at| {
	(n, next) = u64_at(bytes, at)?
	half = (n // 2).to_i64_wrap()
	Ok((if (n % 2 == 0) half else -half - 1, next))
}

bool_at : List(U8), U64 -> Read(Bool)
bool_at = |bytes, at| match byte_at(bytes, at)? {
	(0, next) => Ok((Bool.False, next))
	(1, next) => Ok((Bool.True, next))
	_ => Err(BadProgram)
}

str_at : List(U8), U64 -> Read(Str)
str_at = |bytes, at| {
	(n, start) = u64_at(bytes, at)?
	if start + n > bytes.len() {
		return Err(BadProgram)
	}
	s = Str.from_utf8(bytes.sublist({ start, len: n })).map_err(|_| BadProgram)?
	Ok((s, start + n))
}

list_at : List(U8), U64, (List(U8), U64 -> Read(a)) -> Read(List(a))
list_at = |bytes, at, item| {
	(n, start) = u64_at(bytes, at)?
	# Each element takes a byte at least: a length beyond the input is no program.
	if n > bytes.len() - start {
		return Err(BadProgram)
	}
	var $out = List.with_capacity(n)
	var $i = start
	while $out.len() < n {
		(x, next) = item(bytes, $i)?
		$out = $out.append(x)
		$i = next
	}
	Ok(($out, $i))
}

option_at : List(U8), U64, (List(U8), U64 -> Read(a)) -> Read([None, Some(a)])
option_at = |bytes, at, item| match bool_at(bytes, at)? {
	(Bool.False, next) => Ok((None, next))
	(_, next) => {
		(x, end) = item(bytes, next)?
		Ok((Some(x), end))
	}
}

program_at : List(U8), U64 -> Read(Rules.Program)
program_at = |bytes, at| {
	(types, a1) = list_at(bytes, at, type_rule_at)?
	(patterns, a2) = list_at(bytes, a1, |b, i| list_at(b, i, condition_at))?
	Ok(({ types, patterns }, a2))
}

type_rule_at : List(U8), U64 -> Read(Rules.TypeRule)
type_rule_at = |bytes, at| {
	(tag, a1) = option_at(bytes, at, tag_clause_at)?
	(clauses, a2) = list_at(bytes, a1, case_clause_at)?
	Ok(({ tag, clauses }, a2))
}

tag_clause_at : List(U8), U64 -> Read(Rules.TagClause)
tag_clause_at = |bytes, at| {
	(matcher, a1) = matcher_at(bytes, at)?
	(otherwise, a2) = option_at(bytes, a1, str_at)?
	Ok(({ matcher, otherwise }, a2))
}

case_clause_at : List(U8), U64 -> Read(Rules.CaseClause)
case_clause_at = |bytes, at| {
	(tag, a1) = str_at(bytes, at)?
	(binds, a2) = list_at(bytes, a1, bind_at)?
	(conditions, a3) = list_at(bytes, a2, condition_at)?
	(captures, a4) = list_at(bytes, a3, cap_loc_at)?
	Ok(({ tag, binds, conditions, captures }, a4))
}

bind_at : List(U8), U64 -> Read(Rules.Bind)
bind_at = |bytes, at| {
	(path, a1) = list_at(bytes, at, u64_at)?
	(k, a2) = byte_at(bytes, a1)?
	kind = match k {
		0 => Text
		1 => Bytes
		2 => Int
		3 => Exact
		4 => Float
		_ => return Err(BadProgram)
	}
	Ok(({ path, kind }, a2))
}

condition_at : List(U8), U64 -> Read(Rules.Condition)
condition_at = |bytes, at| {
	(t, a1) = byte_at(bytes, at)?
	(test, a2) =
		match t {
			0 => {
				(i, b1) = u64_at(bytes, a1)?
				(matcher, b2) = matcher_at(bytes, b1)?
				(Is(i, matcher), b2)
			}
			1 => {
				(code, b1) = list_at(bytes, a1, op_at)?
				(Expr(code), b1)
			}
			_ => return Err(BadProgram)
		}
	(otherwise, a3) = option_at(bytes, a2, str_at)?
	(nan_binds, a4) = list_at(bytes, a3, u64_at)?
	Ok(({ test, otherwise, nan: nan_binds }, a4))
}

matcher_at : List(U8), U64 -> Read(Rules.Matcher)
matcher_at = |bytes, at| {
	(automaton, a1) = automaton_at(bytes, at)?
	(checks, a2) = list_at(bytes, a1, check_at)?
	(bound, a3) = option_at(bytes, a2, u64_at)?
	Ok(({ automaton, checks, bound }, a3))
}

check_at : List(U8), U64 -> Read(Rules.Check)
check_at = |bytes, at| {
	(t, a1) = byte_at(bytes, at)?
	(slot, a2) = u64_at(bytes, a1)?
	match t {
		0 => {
			(lo, a3) = i64_at(bytes, a2)?
			(hi, a4) = i64_at(bytes, a3)?
			Ok((Range({ slot, lo, hi }), a4))
		}
		1 => {
			(pattern, a3) = u64_at(bytes, a2)?
			(captures, a4) = list_at(bytes, a3, cap_loc_at)?
			Ok((Conditions({ slot, pattern, captures }), a4))
		}
		_ => Err(BadProgram)
	}
}

cap_loc_at : List(U8), U64 -> Read(Rules.CapLoc)
cap_loc_at = |bytes, at| {
	(r, a1) = u64_at(bytes, at)?
	(slot, a2) = u64_at(bytes, a1)?
	(int_capture, a3) = bool_at(bytes, a2)?
	Ok(({ run: r, slot, int: int_capture }, a3))
}

automaton_at : List(U8), U64 -> Read(Rules.Automaton)
automaton_at = |bytes, at| {
	(classes, a1) = list_at(bytes, at, class_at)?
	(edges, a2) = list_at(bytes, a1, |b, i| list_at(b, i, edge_at))?
	(finals, a3) = list_at(bytes, a2, |b, i| option_at(b, i, |b2, i2| list_at(b2, i2, mark_at)))?
	(slots, a4) = u64_at(bytes, a3)?
	Ok(({ classes, edges, finals, slots }, a4))
}

class_at : List(U8), U64 -> Read(Rules.Class)
class_at = |bytes, at| {
	(ranges, next) = list_at(bytes, at, range_at)?
	ascii = List.repeat(0, 128).map_with_index(|_, c| ranges.any(|(lo, hi)| lo <= c and c <= hi))
	Ok(({ ascii, wide: wide_runs(ranges) }, next))
}

range_at : List(U8), U64 -> Read((U64, U64))
range_at = |bytes, at| {
	(lo, a1) = u64_at(bytes, at)?
	(hi, a2) = u64_at(bytes, a1)?
	Ok(((lo, hi), a2))
}

edge_at : List(U8), U64 -> Read((U64, List(Rules.Mark)))
edge_at = |bytes, at| {
	(target, a1) = u64_at(bytes, at)?
	(marks, a2) = list_at(bytes, a1, mark_at)?
	Ok(((target, marks), a2))
}

mark_at : List(U8), U64 -> Read(Rules.Mark)
mark_at = |bytes, at| {
	(close, a1) = bool_at(bytes, at)?
	(slot, a2) = u64_at(bytes, a1)?
	Ok((if (close) Close(slot) else Open(slot), a2))
}

literal_at : List(U8), U64 -> Read(Rules.Literal)
literal_at = |bytes, at| {
	(num, a1) = bool_at(bytes, at)?
	(s, a2) = str_at(bytes, a1)?
	Ok((if (num) NumLit(s) else TextLit(s), a2))
}

op_at : List(U8), U64 -> Read(Rules.Op)
op_at = |bytes, at| {
	(code, a1) = byte_at(bytes, at)?
	simple = |op| Ok((op, a1))
	match code {
		0 => i64_at(bytes, a1).map_ok(|(n, a2)| (Int(n), a2))
		1 => str_at(bytes, a1).map_ok(|(s, a2)| (Text(s), a2))
		2 => str_at(bytes, a1).map_ok(|(s, a2)| (Lit(s), a2))
		3 => u64_at(bytes, a1).map_ok(|(i, a2)| (Arg(i), a2))
		4 => u64_at(bytes, a1).map_ok(|(i, a2)| (Cap(i), a2))
		5 => u64_at(bytes, a1).map_ok(|(i, a2)| (Has(i), a2))
		6 => {
			(i, a2) = u64_at(bytes, a1)?
			(d, a3) = literal_at(bytes, a2)?
			Ok((Default(i, d), a3))
		}
		7 => simple(Len)
		8 => simple(Neg)
		9 => simple(Add)
		10 => simple(Sub)
		11 => simple(Mul)
		12 => i64_at(bytes, a1).map_ok(|(k, a2)| (Div(k), a2))
		13 => i64_at(bytes, a1).map_ok(|(k, a2)| (Mod(k), a2))
		14 => {
			(c, a2) = byte_at(bytes, a1)?
			cmp = match c {
				0 => Eq
				1 => Ne
				2 => Lt
				3 => Le
				4 => Gt
				5 => Ge
				_ => return Err(BadProgram)
			}
			Ok((Cmp(cmp), a2))
		}
		15 => simple(InRange)
		16 => list_at(bytes, a1, literal_at).map_ok(|(set, a2)| (InSet(set), a2))
		17 => simple(Not)
		18 => simple(And)
		19 => simple(Or)
		20 => simple(Select)
		_ => Err(BadProgram)
	}
}

# ── tests ────────────────────────────────────────────────────

# `type T = closed < T String >` with `where T(s): s is {d: digit*2 in 10..20}
# otherwise "m", d != 15 otherwise "n"`, as Rust's load side compiles it.
two_digits : Rules.Program
two_digits = Rules.load_hex("0101000101540101000002000003000130390130390301010100000102000003000001010100010100001428010201016d0001030400001e0e0101016e000100000100") ?? Rules.empty

t : Str -> Value
t = |s| Value.tag("T", [Value.text(s)]) ?? Value.text(s)

expect two_digits != Rules.empty
expect Rules.check(two_digits, 0, t("12")) == Ok({})
expect Rules.check(two_digits, 0, t("15")) == Err("n")
# The capture's range, with the `is` condition's message; the match; length first.
expect Rules.check(two_digits, 0, t("21")) == Err("m")
expect Rules.check(two_digits, 0, t("1x")) == Err("m")
expect Rules.check(two_digits, 0, t("123")) == Err("longer than 2 characters")
# Another case, or a type without a rule, is not checked.
expect Rules.check(two_digits, 0, Value.tag("U", []) ?? t("")) == Ok({})
expect Rules.check(two_digits, 1, t("x")) == Ok({})
expect Rules.check_tag(two_digits, 0, "T") == Ok({})
expect Rules.load_hex("0101000101540101") == Err(BadProgram)
expect Rules.load_hex("0x") == Err(BadProgram)

# A class's runs from 128 on, sorted and merged, searched by halves.
expect wide_runs([(300, 310), (50, 200), (311, 320), (1000, 1000)]) == [(128, 200), (300, 320), (1000, 1000)]
expect {
	evens = List.repeat(0, 5000).map_with_index(|_, i| (1000 + 2 * i, 1000 + 2 * i))
	class = { ascii: List.repeat(Bool.False, 128), wide: wide_runs(evens) }
	contains(class, 1000) and contains(class, 10998) and contains(class, 5000) and !contains(class, 5001) and !contains(class, 999) and !contains(class, 11000)
}
expect floor_div(-7, 2) == -4 and floor_mod(-7, 2) == 1 and floor_div(7, 2) == 3 and floor_mod(7, 2) == 1
expect floor_div(-8, 4) == -2 and floor_mod(-8, 4) == 0
expect code_point("é€😀".to_utf8(), 0) == (0xE9, 2) and code_point("é€😀".to_utf8(), 2) == (0x20AC, 3) and code_point("é€😀".to_utf8(), 5) == (0x1F600, 4)
expect code_points("é€😀a".to_utf8()) == 4
expect too_long("ééé".to_utf8(), 3) == Bool.False and too_long("éééé".to_utf8(), 3)
expect i64_at([3], 0) == Ok((-2, 1)) and i64_at([4], 0) == Ok((2, 1)) and u64_at([0xAC, 0x02], 0) == Ok((300, 2))

# Decimals compare by value (as Rust's `decimal_cmp`).
expect {
	cases = [
		("19.90", "19.9", Equal),
		("-0", "0", Equal),
		("0.000", "0", Equal),
		("1e2", "100", Equal),
		("1.5e1", "15", Equal),
		("100", "1e3", Less),
		("-1", "0", Less),
		("-2", "-1", Less),
		("0.1", "0.09", Greater),
		("18446744073709551615", "18446744073709551614", Greater),
		("99999999999999999999", "9223372036854775807", Greater),
		("1e-3", "0.001", Equal),
		("123.456", "123.4561", Less),
		("1000", "999.9", Greater),
		("10", "1e1", Equal),
		("-1e-2", "-0.02", Greater),
	]
	reversed = |o| match o {
		Less => Greater
		Greater => Less
		other => other
	}
	cases.all(|(a, b, want)| decimal_compare(a, b) == want and decimal_compare(b, a) == reversed(want))
}
