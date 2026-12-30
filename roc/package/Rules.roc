## Rules of the rule language (spec/rules.md), compiled, and checking a
## value with them (§9): the rule engine of the Roc binding.
##
## Roc loads no schema at run time: `haus-gen` (part of `haus-fmt-build`)
## runs every load check of §8 when it generates a module, and writes the
## rules of the module's file as a `Program` in bytes (Rust's
## `haus::rules::Program::to_bytes`). The module reads them with `load_hex`
## and its decoders and encoders check its types with `check`. A program is
## plain data: the automaton of each pattern, proven unambiguous when it was
## compiled, and for each clause one list of operations, which its conditions
## share (§7.2). Checking a value is linear in its length (§9.6): one pass
## over its text for each pattern, each operation run once, and none that can
## fail.
##
##     program = Rules.load(bytes) ?? Rules.empty
##     Rules.check(program, 0, value)   # Ok({}), or Err(Rejected("the latitude is out of range"))
import BigInt
import Value

Rules := [].{

	## The rules of one schema file, compiled: the messages of its conditions
	## and its literals, each once, and the rule of each type by its index.
	Program : { messages : List(Str), literals : Literals, types : List(TypeRule) }

	## The literals of a file's rules, prepared once: each string's bytes and
	## its characters, each number taken apart, each set sorted.
	Literals : { texts : List(Text), numbers : List(NumberLiteral), sets : List(LiteralSet) }

	Text : { bytes : List(U8), chars : U64 }

	## A number literal compared with a compared-only number (§6.6): its
	## digits, and as a float, which holds one compared with a float exactly.
	NumberLiteral : { parts : Parts, float : F64 }

	## A decimal number (`-12.50e-3`): its sign, its significant digits (no
	## leading or trailing zeros; none for zero) and the power of ten of its
	## last digit.
	Parts : { neg : Bool, digits : List(U8), exp : I128 }

	## The elements of `in { … }`, each kind in its own order, searched by halves.
	## The texts are there twice: for a text of the value, and, by their indexes,
	## for one that is itself a literal.
	LiteralSet : [Ints(List(I128)), Texts({ bytes : List(List(U8)), literals : List(U64) }), Numbers(List(NumberLiteral))]

	## A type's rule: its tag clause (§4.3) and its case clauses (§4.2), in the order of their tags.
	TypeRule : { tag : [None, Some(Clause)], cases : List(CaseClause) }

	## `where Tag(…): conditions`: the case's tag, the binders nested in its
	## binder, and what each binder name that the conditions read is bound to.
	CaseClause : { tag : Str, nested : List(Place), binds : List(Bind), clause : Clause }

	## An argument: at `index` of the payload `of`, 0 the case's own and
	## `i + 1` that of the `i`-th nested binder.
	Place : { of : U64, index : U64 }

	Bind : { at : Place, kind : [Text, Bytes, Int, Exact, Float, Collection, UInt64] }

	## The conditions of a clause in source order, the operations they share,
	## where the captures these read are, and how many operations they are (§7.4).
	## A tag clause has one condition, an `is` on the bind 0, the tag.
	Clause : { conditions : List(Condition), ops : List(Op), captures : List(Located), operations : U64 }

	## A condition: `s is p` on the bound text `bind`, or an expression.
	Condition : { test : [Is({ bind : U64, matcher : Matcher }), Holds(Holds)], otherwise : [None, Some(U64)] }

	## An expression: the operations `from` up to `to` of its clause, which no
	## condition before it ran, and its result. `nan` are the binder names of
	## floats written in it: a NaN among them fails it (§6.6). `otherwise` is
	## the index of its message.
	Holds : { from : U64, to : U64, result : Operand, otherwise : [None, Some(U64)], nan : List(U64) }

	## A pattern as an `is` checks it (§9.2): length first (the bound N, if
	## it has one), the match, then the checks after it, in post-order.
	Matcher : { automaton : Automaton, checks : List(Check), bound : [None, Some(U64)] }

	## A check after a match, of what stands at `slot`, where it took part: an
	## integer capture's range, or the conditions of a use of a named pattern.
	Check : [Range({ slot : U64, lo : I128, hi : I128 }), Conditions({ slot : U64, conditions : List(Holds) })]

	## Where a capture is: in the text of the binder name `bind`, its slot
	## counted over those of all matches of the clause.
	Located : { bind : U64, slot : U64, int : Bool }

	## The position automaton of a pattern (§5.5): state 0 is the start, the
	## others are the positions, each reading one character of its set. The
	## code points are cut where a set begins or ends; `reads` has a row of
	## bits for each piece, one bit for each state that reads it, `words`
	## words long, and `successors` one for each entry of `follow`, the states it
	## leads to. The states that read the next character are found with an
	## `and` of two rows (§9.6).
	Automaton : {
		words : U64,

		## Per ASCII character, where its row in `reads` begins.
		ascii : List(U64),

		## The first code point of each piece, in order.
		pieces : List(U64),
		reads : List(U64),

		## Per state, which successors it has.
		follow : List(U64),
		successors : List(U64),

		## Beside `successors`: the edges that cross openings and closings of
		## captures, by their target, in order, and which of `marks` they cross.
		crossing : List(List((U64, U64))),
		marks : List(List(Mark)),

		## Per state, what is crossed when the text ends there, if it may.
		finals : List([None, Some(List(Mark))]),
		slots : U64,
	}

	## A capture's opening or closing, by its slot.
	Mark : [Open(U64), Close(U64)]

	## What an operation works on: a literal, the value of a binder name, a
	## capture (by its index in the clause), or the result of an operation before it.
	Operand : [Bool(Bool), Int(I128), Text(U64), Number(U64), Arg(U64), Capture(U64), Op(U64)]

	## One operation of a clause (§7.4). `Skip(c, when, n)` leaves out the `n`
	## operations after it unless `c` is `when`: only one side of an `if`, `and`
	## or `or` needs them.
	Op : [
		Neg(Operand),
		Add(Operand, Operand),
		Sub(Operand, Operand),
		Mul(Operand, Operand),
		Div(Operand, I128),
		Mod(Operand, I128),
		Len(Operand),
		Has(U64),
		Default(U64, Operand),
		Compare(Comparison, Operand, Operand),
		InRange(Operand, Operand, Operand),
		InSet(Operand, U64),
		Not(Operand),
		And(Operand, Operand),
		Or(Operand, Operand),
		If(Operand, Operand, Operand),
		Skip(Operand, Bool, U64),
	]

	Comparison : [Eq, Ne, Lt, Le, Gt, Ge]

	## Why a value isn't accepted: its rule rejects it, with the message of
	## the first failure (§9.3), or the check took more steps than a rule that
	## loads can (spec §9.8), a mistake of this binding.
	Failure : [Rejected(Str), StepBudget]

	## What a failure says to people.
	reason : Failure -> Str
	reason = |failure| match failure {
		Rejected(why) => why
		StepBudget => "the check of a rule took more steps than its limits allow: a mistake in this binding"
	}

	## No rules.
	empty : Program
	empty = { messages: [], literals: { texts: [], numbers: [], sets: [] }, types: [] }

	## The program in `bytes`, as `haus::rules::Program::to_bytes` writes
	## it; `BadProgram` for anything else.
	load : List(U8) -> Try(Program, [BadProgram])
	load = |bytes| {
		if bytes.first() != Ok(version) {
			return Err(BadProgram)
		}
		(program, end) = program_at(bytes, 1)?
		if (end == bytes.len() and is_whole(program)) Ok(program) else Err(BadProgram)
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
	## A type without a rule accepts every value.
	check : Program, U64, Value -> Try({}, Failure)
	check = |program, index, value| {
		rule = match program.types.get(index) {
			Ok(r) => r
			Err(_) => return Ok({})
		}
		(tag, args) = match value.view() {
			Tag(t, a) => (t, a)
			_ => return Err(Rejected(no_match))
		}
		match rule.tag {
			Some(clause) => {
				# A value with a payload is no tag (§4.3), even `T {}`.
				if !args.is_empty() {
					otherwise = clause.conditions.first().map_ok(|c| c.otherwise) ?? None
					return Err(rejected(program, otherwise, no_match))
				}
				check_tag_clause(program, clause, tag)?
			}
			None => {}
		}
		match find_case(rule.cases, tag) {
			Ok(case) => check_case(program, case, args)
			Err(_) => Ok({})
		}
	}

	## Checks the value without payload whose tag is `tag` with the tag
	## clause of the type at `index` alone (test-suite/rules/formats.md, Appendix A, `@TYPE`
	## lines); a type without one accepts it.
	check_tag : Program, U64, Str -> Try({}, Failure)
	check_tag = |program, index, tag| match program.types.get(index) {
		Ok({ tag: Some(clause), cases: _ }) => check_tag_clause(program, clause, tag)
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

rejected : Rules.Program, [None, Some(U64)], Str -> Rules.Failure
rejected = |program, otherwise, fixed| match otherwise {
	Some(i) => Rejected(program.messages.get(i) ?? fixed)
	None => Rejected(fixed)
}

## The clause of the case `tag`, searched by halves.
find_case : List(Rules.CaseClause), Str -> Try(Rules.CaseClause, [NotFound])
find_case = |cases, tag| {
	wanted = tag.to_utf8()
	search(cases, |case| compare_bytes(case.tag.to_utf8(), wanted))
}

## The element of the sorted `list` that `order` finds equal, searched by halves.
search : List(a), (a -> [Less, Equal, Greater]) -> Try(a, [NotFound])
search = |list, order| {
	var $from = 0
	var $to = list.len()
	while $from < $to {
		middle = ($from + $to) // 2
		x = list.get(middle).map_err(|_| NotFound)?
		match order(x) {
			Less => {
				$from = middle + 1
			}
			Equal => return Ok(x)
			Greater => {
				$to = middle
			}
		}
	}
	Err(NotFound)
}

## A value that operations work on. An integer is within 64 bits for every
## text within the default limits (§6.5); `Big` is one beyond them, which only
## the length of a longer text leads to.
V : [
	Bool(Bool),
	Int(I128),
	Big(BigInt.Big),

	## A text's bytes, and its characters where they are known: those of a
	## literal, and of a capture, whose place says them. A literal has its index
	## too: each text of the schema is there once, so two of them are equal when
	## they are the same one, however long they are (§7.2).
	Text({ bytes : List(U8), chars : [Known(U64), Unknown], literal : [None, Some(U64)] }),

	## The bytes of a byte string, the parts of an array or a map: how many.
	Count(U64),

	## A number of `Int`, `UInt64` or `Decimal`, its characters, and the steps
	## that a comparison of it takes: none for a `UInt64` (§7.5).
	Exact({ parts : Rules.Parts, characters : U64, steps : U64 }),
	Number(Rules.NumberLiteral),
	Float(F64),
]

## Where a match opened and closed a slot: the byte offsets, and the
## characters before each. `from` is `absent` where the slot took no part.
Span : { from : U64, to : U64, chars_from : U64, chars_to : U64 }

absent : U64
absent = 18_446_744_073_709_551_615

nowhere : Span
nowhere = { from: absent, to: absent, chars_from: 0, chars_to: 0 }

## The check of one clause so far: the slots of its matches in order, the
## value of each integer capture by its slot, the results of the operations
## by their index, and the steps taken (spec §15, "The cost of decoding").
State : { spans : List(Span), ints : List(I128), done : List(V), steps : U64 }

## What a clause's conditions read, and the steps they may take.
Env : { program : Rules.Program, clause : Rules.Clause, args : List(V), allowed : U64 }

## The tag checked as `s is p` checks a string, without length first (§4.3).
check_tag_clause : Rules.Program, Rules.Clause, Str -> Try({}, Rules.Failure)
check_tag_clause = |program, clause, tag| check_clause(program, clause, [text_value(tag)])

check_case : Rules.Program, Rules.CaseClause, List(Value) -> Try({}, Rules.Failure)
check_case = |program, case, payload| {
	var $payloads = [payload]
	for place in case.nested {
		match argument($payloads, place).map_ok(|x| x.view()) {
			Ok(Tag(_, args)) => {
				$payloads = $payloads.append(args)
			}
			_ => return Err(Rejected(no_match))
		}
	}
	var $args = []
	for b in case.binds {
		x = argument($payloads, b.at).map_err(|_| Rejected(no_match))?
		$args = $args.append(bound(b.kind, x).map_err(|_| Rejected(no_match))?)
	}
	check_clause(program, case.clause, $args)
}

argument : List(List(Value)), Rules.Place -> Try(Value, [OutOfBounds])
argument = |payloads, { of, index }| payloads.get(of)?.get(index)

## The value of a binder name bound to `v`, as a value of its kind.
bound : [Text, Bytes, Int, Exact, Float, Collection, UInt64], Value -> Try(V, [Shape])
bound = |kind, v| match (kind, v.view()) {
	(Text, Text(s)) => Ok(text_value(s))
	(Bytes, Bytes(bytes)) => Ok(Count(bytes.len()))
	(Collection, Arr(items)) => Ok(Count(items.len()))
	(Collection, Rec(fields)) => Ok(Count(fields.len()))
	(Int, Num(n)) => I128.from_str(n).map_ok(|x| Int(x)).map_err(|_| Shape)
	(Exact, Num(n)) => Ok(Exact({ parts: parts(n), characters: n.count_utf8_bytes(), steps: n.count_utf8_bytes() }))
	(UInt64, Num(n)) => Ok(Exact({ parts: parts(n), characters: n.count_utf8_bytes(), steps: 0 }))
	(Float, Num(n)) => F64.from_str(n).map_ok(|x| Float(x)).map_err(|_| Shape)
	(Float, Tag("NaN", [])) => Ok(Float(nan))
	(Float, Tag("Infinity", [])) => Ok(Float(infinity))
	(Float, Tag("NegInfinity", [])) => Ok(Float(-infinity))
	_ => Err(Shape)
}

text_value : Str -> V
text_value = |s| Text({ bytes: s.to_utf8(), chars: Unknown, literal: None })

check_clause : Rules.Program, Rules.Clause, List(V) -> Try({}, Rules.Failure)
check_clause = |program, clause, args| {
	characters = args.fold(
		0,
		|n, v| match v {
			Text({ bytes, chars: _, literal: _ }) => n + bytes.len()
			Exact(x) => n + x.characters
			_ => n
		},
	)
	# 96 steps for the value and 64 for each character it reads (§7.4, §7.5), and
	# the fixed number more that spec §9.8 allows.
	env = { program, clause, args, allowed: 1024 + 96 + 64 * characters }
	var $state = {
		spans: [],
		ints: [],
		done: List.repeat(Bool(Bool.False), clause.ops.len()),
		# A clause that reads nothing was worked out when it was compiled (§7.4).
		steps: if (args.is_empty()) 0 else clause.operations,
	}
	for c in clause.conditions {
		match c.test {
			Is({ bind, matcher }) => {
				$state = check_is(env, matcher, bind, c.otherwise, $state)?
			}
			Holds(test) => {
				(holds, next) = check_holds(env, test, $state)
				$state = next
				if !holds {
					return Err(rejected(program, test.otherwise, not_holding))
				}
			}
		}
		if $state.steps > env.allowed {
			return Err(StepBudget)
		}
	}
	Ok({})
}

## Whether a condition that is no `is` holds, once its operations have run.
check_holds : Env, Rules.Holds, State -> (Bool, State)
check_holds = |env, test, state| {
	is_nan = |i| match arg_at(env, i) {
		Float(x) => x != x
		_ => Bool.False
	}
	if test.nan.any(is_nan) {
		return (Bool.False, state)
	}
	next = run_operations(env, test.from, test.to, state)
	(is_true(value(env, next, test.result)), next)
}

## `s is p` (§9.2), `s` the text of the binder name at `bind`: length first,
## the match, then the checks after it, innermost first.
check_is : Env, Rules.Matcher, U64, [None, Some(U64)], State -> Try(State, Rules.Failure)
check_is = |env, m, bind, otherwise, state| {
	text = match arg_at(env, bind) {
		Text({ bytes, chars: _, literal: _ }) => bytes
		_ => return Err(Rejected(no_match))
	}
	match m.bound {
		Some(n) if too_long(text, n) => return Err(Rejected("longer than ${n.to_str()} characters"))
		_ => {}
	}
	(spans, steps) = match run(m.automaton, text) {
		Match(s, n) => (s, n)
		NoMatch => return Err(rejected(env.program, otherwise, no_match))
	}
	first = state.spans.len()
	var $state = {
		..state,
		spans: state.spans.concat(spans),
		ints: state.ints.concat(List.repeat(0, spans.len())),
		steps: state.steps + steps,
	}
	for check in m.checks {
		match check {
			Range({ slot, lo, hi }) => {
				span = spans.get(slot) ?? nowhere
				if span.from != absent {
					n = digits(text.sublist({ start: span.from, len: span.to - span.from }))
					if n < lo or n > hi {
						return Err(rejected(env.program, otherwise, out_of_range))
					}
					$state = { ..$state, ints: $state.ints.set(first + slot, n) ?? $state.ints }
				}
			}
			Conditions({ slot, conditions }) =>
				if (spans.get(slot) ?? nowhere).from != absent {
					for c in conditions {
						(holds, next) = check_holds(env, c, $state)
						$state = next
						if !holds {
							# Without a message of its own, the `is` condition's, else the fixed text.
							own = match c.otherwise {
								Some(i) => Some(i)
								None => otherwise
							}
							return Err(rejected(env.program, own, not_holding))
						}
					}
				}
		}
	}
	Ok($state)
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

nan : F64
nan = 0.0.F64 / 0.0.F64

infinity : F64
infinity = 1.0.F64 / 0.0.F64

at_u64 : List(U64), U64 -> U64
at_u64 = |list, i| list.get(i) ?? 0

## The value of an integer capture: at most 18 digits (§5.4), so it fits.
digits : List(U8) -> I128
digits = |text| text.fold(0, |n, b| n * 10 + (b - '0').to_i128())

# ── matching ─────────────────────────────────────────────────

## The edges with captures' openings and closings that a path took, the last
## first: which `marks`, and where. Paths share what they have in common, and
## no capture stands in a repetition (§5.4), so each path has few.
Path := [Start, Crossed({ before : Path, marks : U64, byte : U64, chars : U64 })]

## Runs `a` over `text` (UTF-8) in one pass, at most one path for each
## position: where each slot is on the accepted path, and the steps taken (one
## for each live path looked up and one for each entered, §7.5); or NoMatch.
run : Rules.Automaton, List(U8) -> [Match(List(Span), U64), NoMatch]
run = |a, text| {
	var $live = [(0, Path.Start)]
	var $steps = 0
	var $at = 0
	var $chars = 0
	while $at < text.len() {
		(c, width) = code_point(text, $at)
		row = row_of(a, c)
		var $next = []
		for (state, path) in $live {
			follow = at_u64(a.follow, state)
			var $word = 0
			while $word < a.words {
				var $both = at_u64(a.successors, follow * a.words + $word).bitwise_and(at_u64(a.reads, row + $word))
				while $both != 0 {
					target = $word * 64 + $both.count_trailing_zero_bits().to_u64()
					taken = match search(a.crossing.get(follow) ?? [], |(to, _)| compare(to, target)) {
						Ok((_, marks)) => Path.Crossed({ before: path, marks, byte: $at, chars: $chars })
						Err(_) => path
					}
					$next = $next.append((target, taken))
					$both = $both.bitwise_and($both - 1)
				}
				$word = $word + 1
			}
		}
		$steps = $steps + $live.len() + $next.len()
		# More paths than states enter only a pattern that is ambiguous, which none that loaded is.
		if $next.is_empty() or $next.len() > a.follow.len() {
			return NoMatch
		}
		$live = $next
		$at = $at + width
		$chars = $chars + 1
	}
	for (state, path) in $live {
		match a.finals.get(state) {
			Ok(Some(marks)) => return Match(spans_of(a, path, marks, $at, $chars), $steps)
			_ => {}
		}
	}
	NoMatch
}

## Where each slot is on the path `path`, which ends at `byte` crossing `marks`.
spans_of : Rules.Automaton, Path, List(Rules.Mark), U64, U64 -> List(Span)
spans_of = |a, path, marks, byte, chars| {
	var $spans = mark(List.repeat(nowhere, a.slots), marks, byte, chars)
	var $path = path
	while Bool.True {
		match $path {
			Crossed(edge) => {
				$spans = mark($spans, a.marks.get(edge.marks) ?? [], edge.byte, edge.chars)
				$path = edge.before
			}
			Start => return $spans
		}
	}
}

mark : List(Span), List(Rules.Mark), U64, U64 -> List(Span)
mark = |spans, marks, byte, chars| marks.fold(
	spans,
	|out, m| {
		(slot, opens) = match m {
			Open(s) => (s, Bool.True)
			Close(s) => (s, Bool.False)
		}
		span = out.get(slot) ?? nowhere
		out.set(slot, if (opens) { ..span, from: byte, chars_from: chars } else { ..span, to: byte, chars_to: chars }) ?? out
	},
)

## Where the row of the states that read `c` begins.
row_of : Rules.Automaton, U64 -> U64
row_of = |a, c| if (c < 128) at_u64(a.ascii, c) else piece_of(a.pieces, c) * a.words

## The last of the sorted `pieces` that begins at or before `c`; the first begins at 0.
piece_of : List(U64), U64 -> U64
piece_of = |pieces, c| {
	var $from = 1
	var $to = pieces.len()
	while $from < $to {
		middle = ($from + $to) // 2
		if at_u64(pieces, middle) <= c {
			$from = middle + 1
		} else {
			$to = middle
		}
	}
	$from - 1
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

## An automaton as the program's bytes have it, with what a match looks up:
## `classes` are the sets, as ranges of code points, `reads` the set of each
## position (state 1 on), `follows` the successors that states share.
automaton : List(List((U64, U64))), List(U64), List({ successors : List(U64), crossing : List((U64, U64)) }), List(U64), List(List(Rules.Mark)), List([None, Some(List(Rules.Mark))]), U64 -> Rules.Automaton
automaton = |classes, reads, follows, follow, marks, finals, slots| {
	words = reads.len() // 64 + 1
	pieces = distinct(classes.fold([0], |all, runs| runs.fold(all, |out, (lo, hi)| out.append(lo).append(hi + 1))).sort_with(compare_ascending))
	# The states that read each set, then those that read each piece.
	var $members = List.repeat(0, classes.len() * words)
	var $state = 1
	for class in reads {
		$members = with_bit($members, class * words, $state)
		$state = $state + 1
	}
	var $rows = List.repeat(0, pieces.len() * words)
	var $class = 0
	for runs in classes {
		for (lo, hi) in runs {
			var $piece = piece_of(pieces, lo)
			last = piece_of(pieces, hi)
			while $piece <= last {
				var $word = 0
				while $word < words {
					i = $piece * words + $word
					$rows = $rows.set(i, at_u64($rows, i).bitwise_or(at_u64($members, $class * words + $word))) ?? $rows
					$word = $word + 1
				}
				$piece = $piece + 1
			}
		}
		$class = $class + 1
	}
	var $successors = List.repeat(0, follows.len() * words)
	var $follow = 0
	for f in follows {
		for target in f.successors {
			$successors = with_bit($successors, $follow * words, target)
		}
		$follow = $follow + 1
	}
	{
		words,
		ascii: List.repeat(0, 128).map_with_index(|_, c| piece_of(pieces, c) * words),
		pieces,
		reads: $rows,
		follow,
		successors: $successors,
		crossing: follows.map(|f| f.crossing),
		marks,
		finals,
		slots,
	}
}

## `rows` with the bit of `state` set in the row that begins at `row`.
with_bit : List(U64), U64, U64 -> List(U64)
with_bit = |rows, row, state| {
	i = row + state // 64
	rows.set(i, at_u64(rows, i).bitwise_or((1.U64).shl_wrap((state % 64).to_u8_wrap()))) ?? rows
}

compare_ascending : U64, U64 -> [Before, Same, After]
compare_ascending = |a, b| if (a < b) Before else if (a > b) After else Same

## The sorted `list`, each number once.
distinct : List(U64) -> List(U64)
distinct = |list| list.fold([], |out, x| if (out.last() == Ok(x)) out else out.append(x))

# ── conditions ───────────────────────────────────────────────

arg_at : Env, U64 -> V
arg_at = |env, i| env.args.get(i) ?? Bool(Bool.False)

is_true : V -> Bool
is_true = |v| match v {
	Bool(b) => b
	_ => Bool.False
}

## The integer `n`, of any size.
integer : I128 -> V
integer = |n| if (BigInt.fits(n)) Int(n) else Big(BigInt.from(n))

of_big : BigInt.Big -> V
of_big = |x| match BigInt.small(x) {
	Ok(n) => Int(n)
	Err(TooBig) => Big(x)
}

big : V -> BigInt.Big
big = |v| match v {
	Int(n) => BigInt.from(n)
	Big(x) => x
	_ => BigInt.from(0)
}

# Two integers of 64 bits have a sum, a difference and a product of 128.

plus : V, V -> V
plus = |v, w| match (v, w) {
	(Int(x), Int(y)) => integer(x + y)
	_ => of_big(BigInt.add(big(v), big(w)))
}

subtract : V, V -> V
subtract = |v, w| match (v, w) {
	(Int(x), Int(y)) => integer(x - y)
	_ => of_big(BigInt.sub(big(v), big(w)))
}

times : V, V -> V
times = |v, w| match (v, w) {
	(Int(x), Int(y)) => integer(x * y)
	_ => of_big(BigInt.mul(big(v), big(w)))
}

## Division by a positive literal, rounding down, and what is left.
divide : V, I128 -> (V, V)
divide = |v, k| match v {
	Int(x) => (Int(floor_div(x, k)), Int(floor_mod(x, k)))
	_ => {
		(quotient, left) = BigInt.div_mod(big(v), k)
		(of_big(quotient), Int(left))
	}
}

## Runs the operations `from` up to `to` of the clause, each once: a loop
## over at most 64 (§7.4), however deep a condition nests.
run_operations : Env, U64, U64, State -> State
run_operations = |env, from, to, state| {
	var $state = state
	var $i = from
	while $i < to {
		match env.clause.ops.get($i) {
			Ok(Skip(c, when, n)) => {
				$i = if (is_true(value(env, $state, c)) == when) $i else $i + n
			}
			Ok(op) => {
				(result, steps) = apply(env, $state, op)
				$state = { ..$state, done: $state.done.set($i, result) ?? $state.done, steps: $state.steps + steps }
			}
			Err(_) => {}
		}
		$i = $i + 1
	}
	$state
}

## The value of an operand. A capture is read only where it took part in the
## match: the load checks say so (§6.3).
value : Env, State, Rules.Operand -> V
value = |env, state, x| match x {
	Bool(b) => Bool(b)
	Int(n) => Int(n)
	Text(i) => {
		text = env.program.literals.texts.get(i) ?? { bytes: [], chars: 0 }
		Text({ bytes: text.bytes, chars: Known(text.chars), literal: Some(i) })
	}
	Number(i) => Number(env.program.literals.numbers.get(i) ?? { parts: parts("0"), float: 0.0 })
	Arg(i) => arg_at(env, i)
	Op(i) => state.done.get(i) ?? Bool(Bool.False)
	Capture(i) => {
		at = env.clause.captures.get(i) ?? { bind: 0, slot: absent, int: Bool.False }
		span = state.spans.get(at.slot) ?? nowhere
		match arg_at(env, at.bind) {
			_ if at.int => Int(state.ints.get(at.slot) ?? 0)
			Text({ bytes, chars: _, literal: _ }) if span.from != absent =>
				Text({ bytes: bytes.sublist({ start: span.from, len: span.to - span.from }), chars: Known(span.chars_to - span.chars_from), literal: None })
			_ => Bool(Bool.False)
		}
	}
}

## Whether a capture took part in the match.
is_present : Env, State, U64 -> Bool
is_present = |env, state, i| match env.clause.captures.get(i) {
	Ok({ slot, bind: _, int: _ }) => (state.spans.get(slot) ?? nowhere).from != absent
	Err(_) => Bool.False
}

## The result of an operation, and the steps it takes for the characters it reads (§7.5).
apply : Env, State, Rules.Op -> (V, U64)
apply = |env, state, op| {
	at = |x| value(env, state, x)
	b = |x| is_true(at(x))
	match op {
		Neg(x) => (subtract(Int(0), at(x)), 0)
		Add(x, y) => (plus(at(x), at(y)), 0)
		Sub(x, y) => (subtract(at(x), at(y)), 0)
		Mul(x, y) => (times(at(x), at(y)), 0)
		Div(x, k) => (divide(at(x), k).0, 0)
		Mod(x, k) => (divide(at(x), k).1, 0)
		Len(x) =>
			match at(x) {
				Text({ bytes: _, chars: Known(count), literal: _ }) => (Int(count.to_i128()), 0)
				Text({ bytes, chars: Unknown, literal: _ }) => (Int(code_points(bytes).to_i128()), bytes.len())
				Count(count) => (Int(count.to_i128()), 0)
				_ => (Int(0), 0)
			}
		Has(c) => (Bool(is_present(env, state, c)), 0)
		Default(c, d) => (at(if (is_present(env, state, c)) Capture(c) else d), 0)
		Compare(c, x, y) => {
			(v, w) = (at(x), at(y))
			# An argument compared with itself is read once (§7.5).
			(Bool(holds(c, order(v, w))), read_by(v) + (if (x == y) 0 else read_by(w)))
		}
		InRange(x, lo, hi) => {
			v = at(x)
			(Bool(holds(Le, order(at(lo), v)) and holds(Le, order(v, at(hi)))), read_by(v))
		}
		InSet(x, set) => member(at(x), env.program.literals.sets.get(set) ?? Ints([]))
		Not(x) => (Bool(!b(x)), 0)
		And(x, y) => (Bool(b(x) and b(y)), 0)
		Or(x, y) => (Bool(b(x) or b(y)), 0)
		If(c, x, y) => (at(if (b(c)) x else y), 0)
		Skip(_, _, _) => (Bool(Bool.False), 0)
	}
}

## The steps a comparison takes for the characters of `v`: none for a literal, whose length the schema fixes.
read_by : V -> U64
read_by = |v| match v {
	Text({ bytes, chars: _, literal: None }) => bytes.len()
	Exact(x) => x.steps
	_ => 0
}

code_points : List(U8) -> U64
code_points = |text| text.fold(0, |n, b| if (b < 0x80 or b >= 0xC0) n + 1 else n)

## Division by a positive literal, rounding down; its remainder, `0..k−1`.
floor_div : I128, I128 -> I128
floor_div = |a, k| if (a % k < 0) a // k - 1 else a // k

floor_mod : I128, I128 -> I128
floor_mod = |a, k| if (a % k < 0) a % k + k else a % k

Order : [Less, Equal, Greater, Unordered]

holds : Rules.Comparison, Order -> Bool
holds = |c, o| match (c, o) {
	(_, Unordered) => Bool.False
	(Eq, _) => o == Equal
	(Ne, _) => o != Equal
	(Lt, _) => o == Less
	(Le, _) => o != Greater
	(Gt, _) => o == Greater
	(Ge, _) => o != Less
}

## How two values of one kind compare (§6.2, §6.6): integers, texts by their
## bytes, compared-only numbers by value (a float as its value, a NaN with nothing).
order : V, V -> Order
order = |a, b| match (a, b) {
	(Int(x), Int(y)) => widen(if (x < y) Less else if (x > y) Greater else Equal)
	(Big(_), Int(_)) => widen(BigInt.compare(big(a), big(b)))
	(Int(_), Big(_)) => widen(BigInt.compare(big(a), big(b)))
	(Big(x), Big(y)) => widen(BigInt.compare(x, y))
	(Text(x), Text(y)) => match (x.literal, y.literal) {
		(Some(i), Some(j)) => widen(compare(i, j))
		_ => widen(compare_texts(x.bytes, y.bytes))
	}
	(Exact(x), Exact(y)) => widen(compare_decimals(x.parts, y.parts))
	(Exact(x), Number(y)) => widen(compare_decimals(x.parts, y.parts))
	(Number(x), Exact(y)) => widen(compare_decimals(x.parts, y.parts))
	(Number(x), Number(y)) => widen(compare_decimals(x.parts, y.parts))
	(Float(x), Float(y)) => compare_floats(x, y)
	(Float(x), Number(y)) => compare_floats(x, y.float)
	(Number(x), Float(y)) => compare_floats(x.float, y)
	_ => Unordered
}

widen : [Less, Equal, Greater] -> Order
widen = |o| match o {
	Less => Less
	Equal => Equal
	Greater => Greater
}

compare : U64, U64 -> [Less, Equal, Greater]
compare = |x, y| if (x < y) Less else if (x > y) Greater else Equal

compare_floats : F64, F64 -> Order
compare_floats = |x, y| if (x < y) Less else if (x > y) Greater else if (x == y) Equal else Unordered

## The shorter first, then byte by byte: a text is read only beside one as
## long as it is. Rules compare texts for equality only (§6.2).
compare_texts : List(U8), List(U8) -> [Less, Equal, Greater]
compare_texts = |x, y| match compare(x.len(), y.len()) {
	Equal => compare_bytes(x, y)
	other => other
}

## Byte by byte, which is code point by code point in UTF-8.
compare_bytes : List(U8), List(U8) -> [Less, Equal, Greater]
compare_bytes = |x, y| {
	var $i = 0
	while $i < x.len() and $i < y.len() {
		(a, b) = (x.get($i) ?? 0, y.get($i) ?? 0)
		if a != b {
			return if (a < b) Less else Greater
		}
		$i = $i + 1
	}
	compare(x.len(), y.len())
}

## Whether `v` is in the set, searched by halves, and the steps that takes:
## for each character, one and one for each halving (§7.5).
member : V, Rules.LiteralSet -> (V, U64)
member = |v, set| {
	steps = |characters, count| characters * (1 + halvings(count))
	(found, taken) = match (v, set) {
		(Int(x), Ints(list)) => (search(list, |n| if (n < x) Less else if (n > x) Greater else Equal).is_ok(), 0)
		(Text(x), Texts(texts)) => match x.literal {
			Some(i) => (search(texts.literals, |l| compare(l, i)).is_ok(), 0)
			None => (search(texts.bytes, |t| compare_texts(t, x.bytes)).is_ok(), steps(x.bytes.len(), texts.bytes.len()))
		}
		(Exact(x), Numbers(list)) => (search(list, |n| compare_decimals(n.parts, x.parts)).is_ok(), steps(x.characters, list.len()))
		# Never a NaN: it fails the condition first (§6.6).
		(Float(x), Numbers(list)) => (search(list, |n| if (n.float < x) Less else if (n.float > x) Greater else Equal).is_ok(), 0)
		_ => (Bool.False, 0)
	}
	(Bool(found), taken)
}

## How often a list of `k` elements is halved: ⌈log₂ k⌉.
halvings : U64 -> U64
halvings = |k| if (k <= 1) 0 else 64 - (k - 1).count_leading_zero_bits().to_u64()

parts : Str -> Rules.Parts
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
	rest = all.drop_first(all.find_first_index(|c| c != '0') ?? all.len())
	kept = rest.find_last_index(|c| c != '0').map_ok(|i| i + 1) ?? 0
	{ neg, digits: rest.take_first(kept), exp: exp - frac.len().to_i128() + (rest.len() - kept).to_i128() }
}

## Two decimal numbers compared by value, in the length of their digits:
## `19.90` equals `19.9`, `-0` equals `0`.
compare_decimals : Rules.Parts, Rules.Parts -> [Less, Equal, Greater]
compare_decimals = |x, y| {
	# 0 for a negative number, 1 for zero, 2 for a positive one.
	sign = |p| if (p.digits.is_empty()) 1 else if (p.neg) 0 else 2
	(sx, sy) = (sign(x), sign(y))
	if sx != sy or sx == 1 {
		return compare(sx, sy)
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
	match magnitude {
		Less if sx == 0 => Greater
		Greater if sx == 0 => Less
		other => other
	}
}

# ── the program's bytes ──────────────────────────────────────

# Integers are LEB128 (signed ones zigzagged), strings and lists their
# length first, an option a byte 0 or 1 and then its value: Rust's
# `haus::rules::wire`. Each reader takes the bytes and where to start, and
# gives what it read and where it stopped.

## The format's version, the first byte: a program written by another version isn't read.
version : U8
version = 3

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
		# The tenth byte has the last of the 64 bits.
		if $i == at + 10 and b > 1 {
			return Err(BadProgram)
		}
		$n = $n + (b % 0x80).to_u64() * $scale
		if b < 0x80 {
			return Ok(($n, $i))
		}
		$scale = $scale * 0x80
	}
	Err(BadProgram)
}

int_at : List(U8), U64 -> Read(I128)
int_at = |bytes, at| {
	(n, next) = u64_at(bytes, at)?
	half = (n // 2).to_i128()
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
	if n > bytes.len() - start {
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

numbers_at : List(U8), U64 -> Read(List(U64))
numbers_at = |bytes, at| list_at(bytes, at, u64_at)

option_at : List(U8), U64, (List(U8), U64 -> Read(a)) -> Read([None, Some(a)])
option_at = |bytes, at, item| match bool_at(bytes, at)? {
	(Bool.False, next) => Ok((None, next))
	(_, next) => {
		(x, end) = item(bytes, next)?
		Ok((Some(x), end))
	}
}

pair_at : List(U8), U64 -> Read((U64, U64))
pair_at = |bytes, at| {
	(a, a1) = u64_at(bytes, at)?
	(b, a2) = u64_at(bytes, a1)?
	Ok(((a, b), a2))
}

program_at : List(U8), U64 -> Read(Rules.Program)
program_at = |bytes, at| {
	(messages, a1) = list_at(bytes, at, str_at)?
	(texts, a2) = list_at(bytes, a1, str_at)?
	(numerals, a3) = list_at(bytes, a2, str_at)?
	(sets, a4) = list_at(bytes, a3, |b, i| list_at(b, i, operand_at))?
	(types, a5) = list_at(bytes, a4, type_rule_at)?
	literals = {
		texts: texts.map(
			|s| {
				text = s.to_utf8()
				{ bytes: text, chars: code_points(text) }
			},
		),
		numbers: numerals.map(|s| { parts: parts(s), float: F64.from_str(s) ?? nan }),
		sets: [],
	}
	if !sets.all(|elements| elements.all(|x| is_literal(literals, x))) {
		return Err(BadProgram)
	}
	Ok(({ messages, literals: { ..literals, sets: sets.map(|elements| set_of(elements, literals)) }, types }, a5))
}

is_literal : Rules.Literals, Rules.Operand -> Bool
is_literal = |literals, x| match x {
	Bool(_) => Bool.True
	Int(_) => Bool.True
	Text(i) => i < literals.texts.len()
	Number(i) => i < literals.numbers.len()
	_ => Bool.False
}

## Whether everything the program names is there: each message, literal,
## argument, capture and slot, and of the operations those before the one
## that reads them. What each automaton names is checked as it is read.
is_whole : Rules.Program -> Bool
is_whole = |program| program.types.all(
	|rule| {
		tag_clause = match rule.tag {
			Some(clause) => is_whole_clause(program, clause, 1)
			None => Bool.True
		}
		tag_clause
			and rule.cases.all(
				|case| {
					var $nested = 0
					var $in_order = Bool.True
					for place in case.nested {
						# In the case's payload, or that of a nested binder before it.
						$in_order = $in_order and place.of <= $nested
						$nested = $nested + 1
					}
					$in_order
						and case.binds.all(|b| b.at.of <= case.nested.len())
						and is_whole_clause(program, case.clause, case.binds.len())
				},
			)
	},
)

is_whole_clause : Rules.Program, Rules.Clause, U64 -> Bool
is_whole_clause = |program, clause, args| {
	slots = clause.conditions.fold(
		0,
		|n, c| match c.test {
			Is({ bind: _, matcher }) => n + matcher.automaton.slots
			Holds(_) => n
		},
	)
	known = |x, ops| match x {
		Arg(i) => i < args
		Capture(i) => i < clause.captures.len()
		Op(i) => i < ops
		_ => is_literal(program.literals, x)
	}
	said = |otherwise| match otherwise {
		Some(i) => i < program.messages.len()
		None => Bool.True
	}
	holds_whole = |test|
		test.from <= test.to
			and test.to <= clause.ops.len()
			and known(test.result, test.to)
			and said(test.otherwise)
			and test.nan.all(|i| i < args)
	condition = |c| match c.test {
		Is({ bind, matcher }) =>
			bind < args
				and said(c.otherwise)
				and matcher.checks.all(
					|check| match check {
						Range({ slot, lo: _, hi: _ }) => slot < matcher.automaton.slots
						Conditions({ slot, conditions }) => slot < matcher.automaton.slots and conditions.all(holds_whole)
					},
				)
		Holds(test) => holds_whole(test)
	}
	operation = |op, at| {
		reads = |x| known(x, at)
		match op {
			Neg(x) => reads(x)
			Add(x, y) => reads(x) and reads(y)
			Sub(x, y) => reads(x) and reads(y)
			Mul(x, y) => reads(x) and reads(y)
			Div(x, k) => reads(x) and k > 0
			Mod(x, k) => reads(x) and k > 0
			Len(x) => reads(x)
			Has(c) => c < clause.captures.len()
			Default(c, d) => c < clause.captures.len() and reads(d)
			Compare(_, x, y) => reads(x) and reads(y)
			InRange(x, lo, hi) => reads(x) and reads(lo) and reads(hi)
			InSet(x, set) => reads(x) and set < program.literals.sets.len()
			Not(x) => reads(x)
			And(x, y) => reads(x) and reads(y)
			Or(x, y) => reads(x) and reads(y)
			If(c, x, y) => reads(c) and reads(x) and reads(y)
			Skip(c, _, n) => reads(c) and n < clause.ops.len() - at
		}
	}
	var $at = 0
	for op in clause.ops {
		if !operation(op, $at) {
			return Bool.False
		}
		$at = $at + 1
	}
	clause.conditions.all(condition) and clause.captures.all(|c| c.slot < slots and c.bind < args)
}

## The set of the literals `elements`, all of one kind, sorted.
set_of : List(Rules.Operand), Rules.Literals -> Rules.LiteralSet
set_of = |elements, literals| {
	sorted = |list, by| list.sort_with(
		|x, y| match by(x, y) {
			Less => Before
			Equal => Same
			Greater => After
		},
	)
	match elements.first() {
		Ok(Text(_)) =>
			Texts({
				bytes: sorted(
					elements.map(
						|x| match x {
							Text(i) => (literals.texts.get(i) ?? { bytes: [], chars: 0 }).bytes
							_ => []
						},
					),
					compare_texts,
				),
				literals: sorted(
					elements.map(
						|x| match x {
							Text(i) => i
							_ => 0
						},
					),
					compare,
				),
			})
		Ok(Number(_)) =>
			Numbers(
				elements.map(
					|x| match x {
						Number(i) => literals.numbers.get(i) ?? { parts: parts("0"), float: 0.0 }
						_ => { parts: parts("0"), float: 0.0 }
					},
				).sort_with(
					|x, y| match compare_decimals(x.parts, y.parts) {
						Less => Before
						Equal => Same
						Greater => After
					},
				),
			)
		_ => Ints(
			elements.map(
				|x| match x {
					Int(n) => n
					_ => 0
				},
			).sort_with(|x, y| if (x < y) Before else if (x > y) After else Same),
		)
	}
}

type_rule_at : List(U8), U64 -> Read(Rules.TypeRule)
type_rule_at = |bytes, at| {
	(tag, a1) = option_at(bytes, at, clause_at)?
	(cases, a2) = list_at(bytes, a1, case_clause_at)?
	Ok(({ tag, cases }, a2))
}

case_clause_at : List(U8), U64 -> Read(Rules.CaseClause)
case_clause_at = |bytes, at| {
	(tag, a1) = str_at(bytes, at)?
	(nested, a2) = list_at(bytes, a1, place_at)?
	(binds, a3) = list_at(bytes, a2, bind_at)?
	(clause, a4) = clause_at(bytes, a3)?
	Ok(({ tag, nested, binds, clause }, a4))
}

place_at : List(U8), U64 -> Read(Rules.Place)
place_at = |bytes, at| {
	((of, index), next) = pair_at(bytes, at)?
	Ok(({ of, index }, next))
}

bind_at : List(U8), U64 -> Read(Rules.Bind)
bind_at = |bytes, at| {
	(place, a1) = place_at(bytes, at)?
	(k, a2) = byte_at(bytes, a1)?
	kind = match k {
		0 => Text
		1 => Bytes
		2 => Int
		3 => Exact
		4 => Float
		5 => Collection
		6 => UInt64
		_ => return Err(BadProgram)
	}
	Ok(({ at: place, kind }, a2))
}

clause_at : List(U8), U64 -> Read(Rules.Clause)
clause_at = |bytes, at| {
	(conditions, a1) = list_at(bytes, at, condition_at)?
	(ops, a2) = list_at(bytes, a1, op_at)?
	(captures, a3) = list_at(bytes, a2, located_at)?
	(operations, a4) = u64_at(bytes, a3)?
	Ok(({ conditions, ops, captures, operations }, a4))
}

condition_at : List(U8), U64 -> Read(Rules.Condition)
condition_at = |bytes, at| match byte_at(bytes, at)? {
	(0, a1) => {
		(bind, a2) = u64_at(bytes, a1)?
		(matcher, a3) = matcher_at(bytes, a2)?
		(otherwise, a4) = option_at(bytes, a3, u64_at)?
		(_, a5) = numbers_at(bytes, a4)?
		Ok(({ test: Is({ bind, matcher }), otherwise }, a5))
	}
	_ => {
		(test, next) = holds_at(bytes, at)?
		Ok(({ test: Holds(test), otherwise: test.otherwise }, next))
	}
}

## A condition that is no `is`, the only kind that a named pattern has (§3.3).
holds_at : List(U8), U64 -> Read(Rules.Holds)
holds_at = |bytes, at| {
	(test, a1) = byte_at(bytes, at)?
	if test != 1 {
		return Err(BadProgram)
	}
	((from, to), a2) = pair_at(bytes, a1)?
	(result, a3) = operand_at(bytes, a2)?
	(otherwise, a4) = option_at(bytes, a3, u64_at)?
	(nan_binds, a5) = numbers_at(bytes, a4)?
	Ok(({ from, to, result, otherwise, nan: nan_binds }, a5))
}

matcher_at : List(U8), U64 -> Read(Rules.Matcher)
matcher_at = |bytes, at| {
	(pattern, a1) = automaton_at(bytes, at)?
	(checks, a2) = list_at(bytes, a1, check_at)?
	(bound_at, a3) = option_at(bytes, a2, u64_at)?
	Ok(({ automaton: pattern, checks, bound: bound_at }, a3))
}

check_at : List(U8), U64 -> Read(Rules.Check)
check_at = |bytes, at| {
	(t, a1) = byte_at(bytes, at)?
	(slot, a2) = u64_at(bytes, a1)?
	match t {
		0 => {
			(lo, a3) = int_at(bytes, a2)?
			(hi, a4) = int_at(bytes, a3)?
			Ok((Range({ slot, lo, hi }), a4))
		}
		1 => {
			(conditions, a3) = list_at(bytes, a2, holds_at)?
			Ok((Conditions({ slot, conditions }), a3))
		}
		_ => Err(BadProgram)
	}
}

located_at : List(U8), U64 -> Read(Rules.Located)
located_at = |bytes, at| {
	((bind, slot), a1) = pair_at(bytes, at)?
	(int_capture, a2) = bool_at(bytes, a1)?
	Ok(({ bind, slot, int: int_capture }, a2))
}

automaton_at : List(U8), U64 -> Read(Rules.Automaton)
automaton_at = |bytes, at| {
	(classes, a1) = list_at(bytes, at, |b, i| list_at(b, i, pair_at))?
	(reads, a2) = numbers_at(bytes, a1)?
	(follows, a3) = list_at(bytes, a2, follow_at)?
	(follow, a4) = numbers_at(bytes, a3)?
	(marks, a5) = list_at(bytes, a4, marks_at)?
	(finals, a6) = list_at(bytes, a5, |b, i| option_at(b, i, marks_at))?
	(slots, a7) = u64_at(bytes, a6)?
	# Whether each state has its successors, and everything named is there.
	states = reads.len() + 1
	marked = |list| list.all(
		|m| match m {
			Open(slot) => slot < slots
			Close(slot) => slot < slots
		},
	)
	whole =
		follow.len() == states
			and finals.len() == states
			# Each slot has an opening and a closing in the bytes.
			and slots <= bytes.len()
			and classes.all(|runs| runs.all(|(lo, hi)| lo <= hi and hi <= 0x10FFFF))
			and reads.all(|i| i < classes.len())
			and follow.all(|i| i < follows.len())
			and follows.all(|f| f.successors.all(|to| to < states) and f.crossing.all(|(to, i)| to < states and i < marks.len()))
			and marks.all(marked)
			and finals.all(
				|end| match end {
					Some(list) => marked(list)
					None => Bool.True
				},
			)
	if (whole) Ok((automaton(classes, reads, follows, follow, marks, finals, slots), a7)) else Err(BadProgram)
}

follow_at : List(U8), U64 -> Read({ successors : List(U64), crossing : List((U64, U64)) })
follow_at = |bytes, at| {
	(successors, a1) = numbers_at(bytes, at)?
	(crossing, a2) = list_at(bytes, a1, pair_at)?
	Ok(({ successors, crossing }, a2))
}

marks_at : List(U8), U64 -> Read(List(Rules.Mark))
marks_at = |bytes, at| list_at(bytes, at, mark_at)

mark_at : List(U8), U64 -> Read(Rules.Mark)
mark_at = |bytes, at| {
	(close, a1) = bool_at(bytes, at)?
	(slot, a2) = u64_at(bytes, a1)?
	Ok((if (close) Close(slot) else Open(slot), a2))
}

operand_at : List(U8), U64 -> Read(Rules.Operand)
operand_at = |bytes, at| {
	(code, a1) = byte_at(bytes, at)?
	match code {
		0 => bool_at(bytes, a1).map_ok(|(b, a2)| (Bool(b), a2))
		1 => int_at(bytes, a1).map_ok(|(n, a2)| (Int(n), a2))
		2 => u64_at(bytes, a1).map_ok(|(i, a2)| (Text(i), a2))
		3 => u64_at(bytes, a1).map_ok(|(i, a2)| (Number(i), a2))
		4 => u64_at(bytes, a1).map_ok(|(i, a2)| (Arg(i), a2))
		5 => u64_at(bytes, a1).map_ok(|(i, a2)| (Capture(i), a2))
		6 => u64_at(bytes, a1).map_ok(|(i, a2)| (Op(i), a2))
		_ => Err(BadProgram)
	}
}

op_at : List(U8), U64 -> Read(Rules.Op)
op_at = |bytes, at| {
	(code, a1) = byte_at(bytes, at)?
	match code {
		7 => return u64_at(bytes, a1).map_ok(|(c, a2)| (Has(c), a2))
		8 => {
			(c, a2) = u64_at(bytes, a1)?
			(d, a3) = operand_at(bytes, a2)?
			return Ok((Default(c, d), a3))
		}
		9 => {
			(c, a2) = byte_at(bytes, a1)?
			comparison = match c {
				0 => Eq
				1 => Ne
				2 => Lt
				3 => Le
				4 => Gt
				5 => Ge
				_ => return Err(BadProgram)
			}
			(x, a3) = operand_at(bytes, a2)?
			(y, a4) = operand_at(bytes, a3)?
			return Ok((Compare(comparison, x, y), a4))
		}
		_ => {}
	}
	(x, a2) = operand_at(bytes, a1)?
	two = |op| operand_at(bytes, a2).map_ok(|(y, a3)| (op(x, y), a3))
	three = |op| {
		(y, a3) = operand_at(bytes, a2)?
		(z, a4) = operand_at(bytes, a3)?
		Ok((op(x, y, z), a4))
	}
	match code {
		0 => Ok((Neg(x), a2))
		1 => two(|a, b| Add(a, b))
		2 => two(|a, b| Sub(a, b))
		3 => two(|a, b| Mul(a, b))
		4 => int_at(bytes, a2).map_ok(|(k, a3)| (Div(x, k), a3))
		5 => int_at(bytes, a2).map_ok(|(k, a3)| (Mod(x, k), a3))
		6 => Ok((Len(x), a2))
		10 => three(|a, b, c| InRange(a, b, c))
		11 => u64_at(bytes, a2).map_ok(|(set, a3)| (InSet(x, set), a3))
		12 => Ok((Not(x), a2))
		13 => two(|a, b| And(a, b))
		14 => two(|a, b| Or(a, b))
		15 => three(|a, b, c| If(a, b, c))
		16 => {
			(when, a3) = bool_at(bytes, a2)?
			(n, a4) = u64_at(bytes, a3)?
			Ok((Skip(x, when, n), a4))
		}
		_ => Err(BadProgram)
	}
}

# ── tests ────────────────────────────────────────────────────

# `type T = closed < T String >` with `where T(s): s is {d: digit*2 in 10..20}
# otherwise "m", d != 15 otherwise "n"`, as Rust's load side compiles it.
two_digits : Rules.Program
two_digits = Rules.load_hex("0302016d016e00000001000101540001000000020000010130390200000301010101000102000000030001020101000003000001010100010100001428010201000001000106000101000109010500011e0100000104") ?? Rules.empty

t : Str -> Value
t = |s| match Value.text(s) {
	Ok(string) => Value.tag("T", [string]) ?? string
	Err(_) => Value.bool(Bool.False)
}

expect two_digits != Rules.empty
expect Rules.check(two_digits, 0, t("12")) == Ok({})
expect Rules.check(two_digits, 0, t("15")) == Err(Rejected("n"))
# The capture's range, with the `is` condition's message; the match; length first.
expect Rules.check(two_digits, 0, t("21")) == Err(Rejected("m"))
expect Rules.check(two_digits, 0, t("1x")) == Err(Rejected("m"))
expect Rules.check(two_digits, 0, t("123")) == Err(Rejected("longer than 2 characters"))
# Another case, or a type without a rule, is not checked.
expect Rules.check(two_digits, 0, Value.bool(Bool.True)) == Ok({})
expect Rules.check(two_digits, 1, t("x")) == Ok({})
expect Rules.check_tag(two_digits, 0, "T") == Ok({})
expect Rules.load_hex("0301016d") == Err(BadProgram)
expect Rules.load_hex("0x") == Err(BadProgram)

# A damaged program: cut after each byte, and each byte replaced by 0x7F. It
# is refused, except where any value may stand: the two messages and the
# tag, an argument's index, the end of a range of characters, a capture's
# range, the bound, a number in a condition and the number of operations.
expect {
	hex = "0302016d016e00000001000101540001000000020000010130390200000301010101000102000000030001020101000003000001010100010100001428010201000001000106000101000109010500011e0100000104".to_utf8()
	at = List.repeat(0, hex.len() // 2).map_with_index(|_, i| 2 * i)
	refused = |bytes| Rules.load_hex(Str.from_utf8(bytes) ?? "") == Err(BadProgram)
	cut = at.all(|i| refused(hex.take_first(i)))
	read = at.keep_if(|i| !refused(hex.take_first(i).concat(['7', 'f']).concat(hex.drop_first(i + 2))))
	cut and read.map(|i| i // 2) == [3, 5, 13, 17, 25, 59, 60, 62, 80, 85]
}
# Numbers of more than 64 bits.
expect u64_at(List.repeat(0xFF, 9).append(0x01), 0) == Ok((18_446_744_073_709_551_615, 10))
expect u64_at(List.repeat(0xFF, 9).append(0x02), 0) == Err(BadProgram)
expect u64_at(List.repeat(0x80, 11), 0) == Err(BadProgram)

# The code points cut where a set begins or ends, and the row of each piece.
expect {
	letters = automaton([[(97, 99), (1000, 1010)], [(98, 98), (1005, 2000)]], [0, 1, 1], [{ successors: [1, 2], crossing: [] }], [0, 0, 0, 0], [], [None, Some([]), None, None], 0)
	row = |c| at_u64(letters.reads, row_of(letters, c))
	(row(96), row(97), row(98), row(99), row(100)) == (0, 2, 14, 2, 0)
		and (row(999), row(1000), row(1004), row(1005), row(1010), row(1011), row(2000), row(2001)) == (0, 2, 2, 14, 14, 12, 12, 0)
}
# A set of 5,000 runs, and positions in more than one word.
expect {
	evens = List.repeat(0, 5000).map_with_index(|_, i| (1000 + 2 * i, 1000 + 2 * i))
	many = automaton([evens], List.repeat(0, 100), [{ successors: [100], crossing: [] }], List.repeat(0, 101), [], List.repeat(None, 101), 0)
	reads = |c| at_u64(many.reads, row_of(many, c) + 1) != 0
	many.words == 2 and reads(1000) and reads(10998) and reads(5000) and !reads(5001) and !reads(999) and !reads(11000)
}
expect floor_div(-7, 2) == -4 and floor_mod(-7, 2) == 1 and floor_div(7, 2) == 3 and floor_mod(7, 2) == 1
expect floor_div(-8, 4) == -2 and floor_mod(-8, 4) == 0
expect [1, 2, 3, 4, 5, 180, 4000].map(halvings) == [0, 1, 2, 2, 3, 8, 12]
expect code_point("é€😀".to_utf8(), 0) == (0xE9, 2) and code_point("é€😀".to_utf8(), 2) == (0x20AC, 3) and code_point("é€😀".to_utf8(), 5) == (0x1F600, 4)
expect code_points("é€😀a".to_utf8()) == 4
expect too_long("ééé".to_utf8(), 3) == Bool.False and too_long("éééé".to_utf8(), 3)
expect int_at([3], 0) == Ok((-2, 1)) and int_at([4], 0) == Ok((2, 1)) and u64_at([0xAC, 0x02], 0) == Ok((300, 2))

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
	cases.all(|(a, b, want)| compare_decimals(parts(a), parts(b)) == want and compare_decimals(parts(b), parts(a)) == reversed(want))
}

# ── integers of any size (§6.5) ──

## A clause of the operations `ops` on the length of a text, the last of them its condition.
on_length : List(Rules.Op), U64 -> Try({}, Rules.Failure)
on_length = |ops, characters| {
	last = ops.len() - 1
	test = { from: 0, to: ops.len(), result: Op(last), otherwise: None, nan: [] }
	check_clause(Rules.empty, { conditions: [{ test: Holds(test), otherwise: None }], ops, captures: [], operations: ops.len() }, [Count(characters)])
}

max64 : I128
max64 = 9_223_372_036_854_775_807

## `((len(s) div 16777217) * (2^63 - 1))`, and that three times more: 2^252 for a text of 16,777,217.
huge : List(Rules.Op)
huge = [Len(Arg(0)), Div(Op(0), 16_777_217), Mul(Op(1), Int(max64)), Mul(Op(2), Int(max64)), Mul(Op(3), Int(max64)), Mul(Op(4), Int(max64))]

expect on_length(huge.append(Compare(Gt, Op(5), Int(0))), 16_777_217) == Ok({})
expect on_length(huge.append(Compare(Gt, Op(5), Int(0))), 16_777_216).is_err()
expect on_length(huge.concat([Neg(Op(5)), Compare(Lt, Op(6), Int(-max64))]), 16_777_217) == Ok({})
expect on_length(huge.concat([Mod(Op(5), max64), Compare(Eq, Op(6), Int(0))]), 16_777_217) == Ok({})
expect on_length(huge.concat([Add(Op(5), Int(5)), Mod(Op(6), max64), Compare(Eq, Op(7), Int(5))]), 16_777_217) == Ok({})
expect on_length(huge.concat([Div(Op(5), max64), Compare(Gt, Op(6), Int(max64))]), 16_777_217) == Ok({})
expect on_length(huge.concat([Div(Op(5), max64), Div(Op(6), max64), Div(Op(7), max64), Compare(Eq, Op(8), Int(max64))]), 16_777_217) == Ok({})
expect on_length(huge.concat([InRange(Op(5), Int(0), Int(max64)), Not(Op(6))]), 16_777_217) == Ok({})
expect on_length(huge.concat([Sub(Op(5), Op(5)), Compare(Eq, Op(6), Int(0))]), 16_777_217) == Ok({})
expect on_length([Len(Arg(0)), Mul(Op(0), Int(536_870_911)), Mod(Op(1), 2), Compare(Eq, Op(2), Int(1))], 16_777_217) == Ok({})

# q·k + r is the number again, with 0 <= r < k.
expect {
	numbers = [0, 1, -1, 4_294_967_295, 4_294_967_296, -4_294_967_296, max64, -max64 - 1, max64 * max64, -max64 * 12_345_678_901]
	divisors = [1, 2, 4_294_967_296, 12_345_678_901, max64]
	products = numbers.fold(numbers.map(BigInt.from), |all, n| all.concat(numbers.map(|m| BigInt.mul(BigInt.from(n), BigInt.from(m)))))
	products.all(
		|x| divisors.all(
			|k| {
				(q, left) = BigInt.div_mod(x, k)
				again = BigInt.add(BigInt.mul(q, BigInt.from(k)), BigInt.from(left))
				again == x and left >= 0 and left < k and BigInt.compare(again, x) == Equal and BigInt.sub(x, again) == BigInt.from(0)
			},
		),
	)
}
expect BigInt.small(BigInt.from(-max64 - 1)) == Ok(-max64 - 1) and BigInt.small(BigInt.from(max64)) == Ok(max64)
expect BigInt.small(BigInt.from(-max64 - 2)) == Err(TooBig) and BigInt.small(BigInt.from(max64 + 1)) == Err(TooBig)

# Two literals are compared by their indexes, in no steps; a text of the value by its length first.
expect {
	text = |literal| Text({ bytes: List.repeat('x', 1000), chars: Known(1000), literal })
	set = set_of([Text(1), Text(0)], { texts: [{ bytes: List.repeat('x', 1000), chars: 1000 }, { bytes: ['y'], chars: 1 }], numbers: [], sets: [] })
	(order(text(Some(3)), text(Some(3))), order(text(Some(3)), text(Some(4))), order(text(Some(3)), text(None))) == (Equal, Less, Equal)
		and (read_by(text(Some(3))), read_by(text(None))) == (0, 1000)
		and member(text(Some(0)), set) == (Bool(Bool.True), 0)
		and member(text(Some(7)), set) == (Bool(Bool.False), 0)
		and member(text(None), set) == (Bool(Bool.True), 2000)
}
