package schema

import (
	"slices"
	"unicode/utf8"
)

// Conditions compiled to programs (spec/rules.md §9.6 leaves how a binding
// evaluates a rule to it): a condition on integers, conditions and texts
// becomes a short program for a stack machine, with functions inlined and
// constants folded. A program runs on the check's slots with its stack on
// the Go stack, so a check allocates nothing. A condition the machine has no
// instructions for (compared-only numbers, number literals beyond 64 bits)
// keeps the tree it was compiled to, which evalExpr evaluates.

type opcode uint8

const (
	opConst     opcode = iota // push x
	opLoad                    // push env[a].i: an integer or a condition
	opReg                     // push frame[a], a register
	opStore                   // frame[a] = pop
	opHas                     // push whether env[a] took part
	opDefault                 // push env[a].i, or x if it took no part
	opLen                     // push the length of env[a], a text or bytes
	opTextEq                  // push whether the text operands a and x are equal, == y
	opTextSet                 // push whether env[a] is in textSets[x]
	opNeg                     // negate the top
	opNot                     // not the top
	opAdd                     // pop b; top + b
	opSub                     // pop b; top − b
	opMulK                    // top × x
	opDivK                    // top div x
	opModK                    // top mod x
	opEq                      // pop b; push top == b
	opNe                      // pop b; push top != b
	opLt                      // pop b; push top < b
	opLe                      // pop b; push top <= b
	opGt                      // pop b; push top > b
	opGe                      // pop b; push top >= b
	opEqK                     // top == x
	opNeK                     // top != x
	opLtK                     // top < x
	opLeK                     // top <= x
	opGtK                     // top > x
	opGeK                     // top >= x
	opRange                   // pop hi, lo; push lo <= top <= hi
	opRangeK                  // push x <= top <= y
	opRangeLoK                // pop hi; push x <= top <= hi
	opSelect                  // x if the top holds, else y
	opSet                     // whether the top is in sets[x]
	opJump                    // pc += a
	opJumpIf                  // pop; if it holds, pc += a
	opJumpIfNot               // pop; unless it holds, pc += a
	opAndJump                 // unless the top holds, pc += a, keeping it; else pop
	opOrJump                  // if the top holds, pc += a, keeping it; else pop

	// An instruction on an integer slot fused with its load: the slot is
	// env[a].
	opSlotEqK      // push slot == x
	opSlotNeK      // push slot != x
	opSlotLtK      // push slot < x
	opSlotLeK      // push slot <= x
	opSlotGtK      // push slot > x
	opSlotGeK      // push slot >= x
	opSlotRangeK   // push x <= slot <= y
	opSlotRangeLoK // x <= slot <= top
	opSlotSet      // push whether slot is in sets[x]
	opAddSlot      // top + slot
	opSubSlot      // top − slot
)

// slotForms are the fused forms of the instructions on the top, and
// slotRights those of the instructions on two values, the second loaded.
var (
	slotForms = map[opcode]opcode{
		opEqK: opSlotEqK, opNeK: opSlotNeK, opLtK: opSlotLtK, opLeK: opSlotLeK,
		opGtK: opSlotGtK, opGeK: opSlotGeK, opRangeK: opSlotRangeK, opSet: opSlotSet,
	}
	slotRights = map[opcode]opcode{opAdd: opAddSlot, opSub: opSubSlot}
)

// inst is an instruction: a slot, register, index or jump in a, and up to
// two integers.
type inst struct {
	op   opcode
	a    int32
	x, y int64
}

// progFrame bounds a program's stack and registers, which share a frame:
// the stack at the bottom, the registers above it. A condition that needs
// more is evaluated as a tree.
const progFrame = 16

// prog is a compiled condition.
type prog struct {
	code     []inst
	texts    []string  // text literals: a text operand -1-i
	sets     [][]int64 // integer sets
	textSets [][]rval  // text sets
}

// holds runs the program on env: whether the condition holds.
func (p *prog) holds(env []rval) bool {
	var stack [progFrame]int64
	sp := 0
	code := p.code
	for pc := 0; pc < len(code); pc++ {
		in := &code[pc]
		switch in.op {
		case opConst:
			stack[sp] = in.x
			sp++
		case opLoad:
			stack[sp] = env[in.a].i
			sp++
		case opReg:
			stack[sp] = stack[in.a]
			sp++
		case opStore:
			sp--
			stack[in.a] = stack[sp]
		case opHas:
			stack[sp] = b2i(env[in.a].k != rAbsent)
			sp++
		case opDefault:
			v := in.x
			if env[in.a].k != rAbsent {
				v = env[in.a].i
			}
			stack[sp] = v
			sp++
		case opLen:
			v := env[in.a]
			n := len(v.s)
			if v.k != rBytes {
				n = utf8.RuneCountInString(v.s)
			}
			stack[sp] = int64(n)
			sp++
		case opTextEq:
			eq := textEq(p.operand(in.a, env), p.operand(int32(in.x), env))
			stack[sp] = b2i(eq == (in.y != 0))
			sp++
		case opTextSet:
			stack[sp] = b2i(inSet(env[in.a], p.textSets[in.x]))
			sp++
		case opNeg:
			stack[sp-1] = -stack[sp-1]
		case opNot:
			stack[sp-1] = b2i(stack[sp-1] == 0)
		case opAdd:
			sp--
			stack[sp-1] += stack[sp]
		case opSub:
			sp--
			stack[sp-1] -= stack[sp]
		case opMulK:
			stack[sp-1] *= in.x
		case opDivK:
			stack[sp-1] = floorDiv(stack[sp-1], in.x)
		case opModK:
			stack[sp-1] = floorMod(stack[sp-1], in.x)
		case opEq:
			sp--
			stack[sp-1] = b2i(stack[sp-1] == stack[sp])
		case opNe:
			sp--
			stack[sp-1] = b2i(stack[sp-1] != stack[sp])
		case opLt:
			sp--
			stack[sp-1] = b2i(stack[sp-1] < stack[sp])
		case opLe:
			sp--
			stack[sp-1] = b2i(stack[sp-1] <= stack[sp])
		case opGt:
			sp--
			stack[sp-1] = b2i(stack[sp-1] > stack[sp])
		case opGe:
			sp--
			stack[sp-1] = b2i(stack[sp-1] >= stack[sp])
		case opEqK:
			stack[sp-1] = b2i(stack[sp-1] == in.x)
		case opNeK:
			stack[sp-1] = b2i(stack[sp-1] != in.x)
		case opLtK:
			stack[sp-1] = b2i(stack[sp-1] < in.x)
		case opLeK:
			stack[sp-1] = b2i(stack[sp-1] <= in.x)
		case opGtK:
			stack[sp-1] = b2i(stack[sp-1] > in.x)
		case opGeK:
			stack[sp-1] = b2i(stack[sp-1] >= in.x)
		case opRange:
			sp -= 2
			v := stack[sp-1]
			stack[sp-1] = b2i(stack[sp] <= v && v <= stack[sp+1])
		case opRangeK:
			v := stack[sp-1]
			stack[sp-1] = b2i(in.x <= v && v <= in.y)
		case opRangeLoK:
			sp--
			v := stack[sp-1]
			stack[sp-1] = b2i(in.x <= v && v <= stack[sp])
		case opSelect:
			v := in.y
			if stack[sp-1] != 0 {
				v = in.x
			}
			stack[sp-1] = v
		case opSet:
			stack[sp-1] = b2i(slices.Contains(p.sets[in.x], stack[sp-1]))
		case opJump:
			pc += int(in.a)
		case opJumpIf:
			sp--
			if stack[sp] != 0 {
				pc += int(in.a)
			}
		case opJumpIfNot:
			sp--
			if stack[sp] == 0 {
				pc += int(in.a)
			}
		case opAndJump:
			if stack[sp-1] == 0 {
				pc += int(in.a)
			} else {
				sp--
			}
		case opOrJump:
			if stack[sp-1] != 0 {
				pc += int(in.a)
			} else {
				sp--
			}
		case opSlotEqK:
			stack[sp] = b2i(env[in.a].i == in.x)
			sp++
		case opSlotNeK:
			stack[sp] = b2i(env[in.a].i != in.x)
			sp++
		case opSlotLtK:
			stack[sp] = b2i(env[in.a].i < in.x)
			sp++
		case opSlotLeK:
			stack[sp] = b2i(env[in.a].i <= in.x)
			sp++
		case opSlotGtK:
			stack[sp] = b2i(env[in.a].i > in.x)
			sp++
		case opSlotGeK:
			stack[sp] = b2i(env[in.a].i >= in.x)
			sp++
		case opSlotRangeK:
			v := env[in.a].i
			stack[sp] = b2i(in.x <= v && v <= in.y)
			sp++
		case opSlotRangeLoK:
			v := env[in.a].i
			stack[sp-1] = b2i(in.x <= v && v <= stack[sp-1])
		case opSlotSet:
			stack[sp] = b2i(slices.Contains(p.sets[in.x], env[in.a].i))
			sp++
		case opAddSlot:
			stack[sp-1] += env[in.a].i
		case opSubSlot:
			stack[sp-1] -= env[in.a].i
		}
	}
	return stack[0] != 0
}

func b2i(b bool) int64 {
	if b {
		return 1
	}
	return 0
}

// operand is the value of a text operand: a slot, or a literal (−1−i).
func (p *prog) operand(o int32, env []rval) rval {
	if o >= 0 {
		return env[o]
	}
	return rval{k: rText, s: p.texts[-1-o]}
}

// textEq is == on texts as evalExpr has it.
func textEq(a, b rval) bool {
	if a.k == rText {
		return a.s == b.s
	}
	return compareNum(a, b) == 0
}

// inSet is `a in { … }` as evalExpr has it.
func inSet(a rval, set []rval) bool {
	for _, l := range set {
		if a.k == rText && a.s == l.s || a.k != rText && compareNum(a, l) == 0 {
			return true
		}
	}
	return false
}

// ── compiling ────────────────────────────────────────────────

// piece is a compiled expression: the code that pushes an integer or a
// condition, with the stack it needs, or a text operand, which pushes
// nothing.
type piece struct {
	code  []inst
	depth int
	kind  rkind // rInt, rBool, or rText and rBytes for an operand
	text  int32 // an operand: a slot, or a literal (−1−i)
}

func (x piece) isConst() bool { return len(x.code) == 1 && x.code[0].op == opConst }

func (x piece) value() int64 { return x.code[0].x }

func (x piece) isLoad() bool { return len(x.code) == 1 && x.code[0].op == opLoad }

func constPiece(kind rkind, v int64) piece {
	return piece{code: []inst{{op: opConst, x: v}}, depth: 1, kind: kind}
}

// progBuilder compiles one condition; kinds are its slots' kinds.
type progBuilder struct {
	p     *prog
	kinds []rkind
	regs  int
}

// compileProg compiles a condition to a program, or nil if the machine has
// no instructions for it; kinds are the kinds of the slots, rDec for one it
// can't read.
func compileProg(e *cexpr, kinds []rkind) *prog {
	b := &progBuilder{p: &prog{}, kinds: kinds}
	x, ok := b.compile(e, nil)
	if !ok || x.kind != rBool && x.kind != rInt || x.depth+b.regs > progFrame {
		return nil
	}
	for i, in := range x.code {
		if in.op == opReg || in.op == opStore {
			x.code[i].a += int32(x.depth) // the registers sit above the stack
		}
	}
	b.p.code = x.code
	return b.p
}

// compile compiles e; params bind a function body's parameters, each to the
// piece of one instruction or an operand that replaces it.
func (b *progBuilder) compile(e *cexpr, params []piece) (piece, bool) {
	switch e.op {
	case eNum:
		if e.v.big {
			return piece{}, false
		}
		return constPiece(rInt, e.v.i), true
	case eStr:
		return b.textLit(e.v.s), true
	case eName:
		if params != nil {
			return params[e.slot], true
		}
		return b.slot(e.slot)
	case eParen:
		return b.compile(e.kids[0], params)
	case eNeg:
		x, ok := b.compile(e.kids[0], params)
		if !ok || x.kind != rInt {
			return piece{}, false
		}
		if x.isConst() {
			return constPiece(rInt, -x.value()), true
		}
		return unary(x, rInt, inst{op: opNeg}), true
	case eNot:
		x, ok := b.compile(e.kids[0], params)
		if !ok || x.kind != rBool {
			return piece{}, false
		}
		if x.isConst() {
			return constPiece(rBool, b2i(x.value() == 0)), true
		}
		return unary(x, rBool, inst{op: opNot}), true
	case eAnd, eOr:
		return b.logic(e, params)
	case eSum, eTerm:
		return b.arith(e, params)
	case eCmp:
		return b.cmp(e, params)
	case eRange:
		return b.inRange(e, params)
	case eSet:
		return b.inSet(e, params)
	case eIf:
		return b.ifThen(e, params)
	case eLen:
		x, ok := b.compile(e.kids[0], params)
		if !ok || x.kind != rText && x.kind != rBytes {
			return piece{}, false
		}
		if x.text < 0 {
			return constPiece(rInt, int64(utf8.RuneCountInString(b.p.texts[-1-x.text]))), true
		}
		return piece{code: []inst{{op: opLen, a: x.text}}, depth: 1, kind: rInt}, true
	case eHas:
		return piece{code: []inst{{op: opHas, a: int32(e.slot)}}, depth: 1, kind: rBool}, true
	case eDefault:
		if b.kinds[e.slot] != rInt || e.v.k != rInt || e.v.big {
			return piece{}, false
		}
		return piece{code: []inst{{op: opDefault, a: int32(e.slot), x: e.v.i}}, depth: 1, kind: rInt}, true
	case eCall:
		return b.call(e, params)
	}
	return piece{}, false
}

func (b *progBuilder) slot(s int) (piece, bool) {
	switch k := b.kinds[s]; k {
	case rInt, rBool:
		return piece{code: []inst{{op: opLoad, a: int32(s)}}, depth: 1, kind: k}, true
	case rText, rBytes:
		return piece{kind: k, text: int32(s)}, true
	}
	return piece{}, false
}

func (b *progBuilder) textLit(s string) piece {
	b.p.texts = append(b.p.texts, s)
	return piece{kind: rText, text: int32(-len(b.p.texts))}
}

// unary is x, then in; in on a loaded slot takes its fused form.
func unary(x piece, kind rkind, in inst) piece {
	if f, ok := slotForms[in.op]; ok && x.isLoad() {
		in.op, in.a = f, x.code[0].a
		return piece{code: []inst{in}, depth: 1, kind: kind}
	}
	return piece{code: append(x.code[:len(x.code):len(x.code)], in), depth: x.depth, kind: kind}
}

// binary is x, then y, then in; in on a loaded y takes its fused form.
func binary(x, y piece, kind rkind, in inst) piece {
	if f, ok := slotRights[in.op]; ok && y.isLoad() {
		in.op, in.a = f, y.code[0].a
		return unary(x, kind, in)
	}
	code := make([]inst, 0, len(x.code)+len(y.code)+1)
	code = append(append(append(code, x.code...), y.code...), in)
	return piece{code: code, depth: max(x.depth, y.depth+1), kind: kind}
}

// call inlines a function's body: an argument of one instruction or an
// operand replaces its parameter, any other is kept in a register.
func (b *progBuilder) call(e *cexpr, params []piece) (piece, bool) {
	args := make([]piece, len(e.kids))
	var pre []inst
	depth := 0
	for i, k := range e.kids {
		x, ok := b.compile(k, params)
		if !ok {
			return piece{}, false
		}
		if len(x.code) > 1 {
			if x.kind != rInt && x.kind != rBool {
				return piece{}, false
			}
			r := b.regs
			b.regs++
			depth = max(depth, x.depth)
			pre = append(append(pre, x.code...), inst{op: opStore, a: int32(r)})
			x = piece{code: []inst{{op: opReg, a: int32(r)}}, depth: 1, kind: x.kind}
		}
		args[i] = x
	}
	body, ok := b.compile(e.fn.body, args)
	if !ok {
		return piece{}, false
	}
	if len(pre) == 0 {
		return body, true
	}
	if body.kind != rInt && body.kind != rBool {
		return piece{}, false
	}
	return piece{code: append(pre, body.code...), depth: max(depth, body.depth), kind: body.kind}, true
}

// logic compiles and and or, short-circuit: a kid that decides the result
// jumps to its end.
func (b *progBuilder) logic(e *cexpr, params []piece) (piece, bool) {
	and := e.op == eAnd
	var kids []piece
	for _, k := range e.kids {
		x, ok := b.compile(k, params)
		if !ok || x.kind != rBool {
			return piece{}, false
		}
		if x.isConst() {
			if (x.value() != 0) != and {
				return constPiece(rBool, b2i(!and)), true // it decides
			}
			continue // it doesn't count
		}
		kids = append(kids, x)
	}
	switch len(kids) {
	case 0:
		return constPiece(rBool, b2i(and)), true
	case 1:
		return kids[0], true
	}
	decide := opAndJump
	if !and {
		decide = opOrJump
	}
	// Each kid but the last, then a jump to the end with the result if it
	// decides it; the last kid's value is the result otherwise.
	size := 0
	for _, x := range kids {
		size += len(x.code) + 1
	}
	code := make([]inst, 0, size-1)
	depth := 0
	for i, x := range kids {
		depth = max(depth, x.depth)
		code = append(code, x.code...)
		if i < len(kids)-1 {
			code = append(code, inst{op: decide, a: int32(size - 1 - len(code) - 1)})
		}
	}
	return piece{code: code, depth: depth, kind: rBool}, true
}

// arith compiles a sum or a term; * has a literal on one side, div and mod
// a positive literal (§6.2).
func (b *progBuilder) arith(e *cexpr, params []piece) (piece, bool) {
	acc, ok := b.compile(e.kids[0], params)
	if !ok || acc.kind != rInt {
		return piece{}, false
	}
	for i, op := range e.ops {
		y, ok := b.compile(e.kids[i+1], params)
		if !ok || y.kind != rInt {
			return piece{}, false
		}
		if acc.isConst() && y.isConst() {
			acc = constPiece(rInt, arithOp(op, acc.value(), y.value()))
			continue
		}
		switch op {
		case '+':
			acc = binary(acc, y, rInt, inst{op: opAdd})
		case '-':
			acc = binary(acc, y, rInt, inst{op: opSub})
		case '*':
			if acc.isConst() {
				acc, y = y, acc
			}
			if !y.isConst() {
				return piece{}, false
			}
			acc = unary(acc, rInt, inst{op: opMulK, x: y.value()})
		case 'd', 'm':
			if !y.isConst() || y.value() <= 0 {
				return piece{}, false
			}
			in := inst{op: opDivK, x: y.value()}
			if op == 'm' {
				in.op = opModK
			}
			acc = unary(acc, rInt, in)
		default:
			return piece{}, false
		}
	}
	return acc, true
}

func arithOp(op byte, a, b int64) int64 {
	switch op {
	case '+':
		return a + b
	case '-':
		return a - b
	case '*':
		return a * b
	case 'd':
		return floorDiv(a, b)
	}
	return floorMod(a, b)
}

// cmpOps are the instructions of each comparison: of two integers, and of
// an integer and a literal.
var cmpOps = map[string][2]opcode{
	"==": {opEq, opEqK}, "!=": {opNe, opNeK}, "<": {opLt, opLtK},
	"<=": {opLe, opLeK}, ">": {opGt, opGtK}, ">=": {opGe, opGeK},
}

func (b *progBuilder) cmp(e *cexpr, params []piece) (piece, bool) {
	x, ok1 := b.compile(e.kids[0], params)
	y, ok2 := b.compile(e.kids[1], params)
	if !ok1 || !ok2 {
		return piece{}, false
	}
	if x.kind == rText || x.kind == rBytes {
		if x.kind != rText || y.kind != rText || e.cmp != "==" && e.cmp != "!=" {
			return piece{}, false
		}
		in := inst{op: opTextEq, a: x.text, x: int64(y.text), y: b2i(e.cmp == "==")}
		return piece{code: []inst{in}, depth: 1, kind: rBool}, true
	}
	ops, known := cmpOps[e.cmp]
	if !known || x.kind != rInt || y.kind != rInt {
		return piece{}, false
	}
	switch {
	case x.isConst() && y.isConst():
		return constPiece(rBool, b2i(compareOp(ops[0], x.value(), y.value()))), true
	case y.isConst():
		return unary(x, rBool, inst{op: ops[1], x: y.value()}), true
	}
	return binary(x, y, rBool, inst{op: ops[0]}), true
}

func compareOp(op opcode, a, b int64) bool {
	switch op {
	case opEq:
		return a == b
	case opNe:
		return a != b
	case opLt:
		return a < b
	case opLe:
		return a <= b
	case opGt:
		return a > b
	}
	return a >= b
}

func (b *progBuilder) inRange(e *cexpr, params []piece) (piece, bool) {
	var xs [3]piece
	for i, k := range e.kids[:3] {
		x, ok := b.compile(k, params)
		if !ok || x.kind != rInt {
			return piece{}, false
		}
		xs[i] = x
	}
	v, lo, hi := xs[0], xs[1], xs[2]
	switch {
	case v.isConst() && lo.isConst() && hi.isConst():
		return constPiece(rBool, b2i(lo.value() <= v.value() && v.value() <= hi.value())), true
	case lo.isConst() && hi.isConst():
		return unary(v, rBool, inst{op: opRangeK, x: lo.value(), y: hi.value()}), true
	case lo.isConst() && v.isLoad():
		return unary(hi, rBool, inst{op: opSlotRangeLoK, a: v.code[0].a, x: lo.value()}), true
	case lo.isConst():
		return binary(v, hi, rBool, inst{op: opRangeLoK, x: lo.value()}), true
	}
	code := make([]inst, 0, len(v.code)+len(lo.code)+len(hi.code)+1)
	code = append(append(append(append(code, v.code...), lo.code...), hi.code...), inst{op: opRange})
	return piece{code: code, depth: max(v.depth, lo.depth+1, hi.depth+2), kind: rBool}, true
}

// inSet compiles `a in { literals }`: an integer's literals all within 64
// bits, or a text slot's literals.
func (b *progBuilder) inSet(e *cexpr, params []piece) (piece, bool) {
	x, ok := b.compile(e.kids[0], params)
	if !ok {
		return piece{}, false
	}
	switch {
	case x.kind == rInt:
		set := make([]int64, 0, len(e.kids)-1)
		for _, l := range e.kids[1:] {
			if l.v.k != rInt || l.v.big {
				return piece{}, false
			}
			set = append(set, l.v.i)
		}
		b.p.sets = append(b.p.sets, set)
		return unary(x, rBool, inst{op: opSet, x: int64(len(b.p.sets) - 1)}), true
	case x.kind == rText && x.text >= 0:
		set := make([]rval, 0, len(e.kids)-1)
		for _, l := range e.kids[1:] {
			if l.v.k != rText {
				return piece{}, false
			}
			set = append(set, l.v)
		}
		b.p.textSets = append(b.p.textSets, set)
		in := inst{op: opTextSet, a: x.text, x: int64(len(b.p.textSets) - 1)}
		return piece{code: []inst{in}, depth: 1, kind: rBool}, true
	}
	return piece{}, false
}

// ifThen compiles `if c then a else b` on integers or conditions.
func (b *progBuilder) ifThen(e *cexpr, params []piece) (piece, bool) {
	c, ok := b.compile(e.kids[0], params)
	if !ok || c.kind != rBool {
		return piece{}, false
	}
	x, ok1 := b.compile(e.kids[1], params)
	y, ok2 := b.compile(e.kids[2], params)
	if !ok1 || !ok2 || x.kind != y.kind || x.kind != rInt && x.kind != rBool {
		return piece{}, false
	}
	switch {
	case c.isConst() && c.value() != 0:
		return x, true
	case c.isConst():
		return y, true
	case x.isConst() && y.isConst():
		return unary(c, x.kind, inst{op: opSelect, x: x.value(), y: y.value()}), true
	}
	code := make([]inst, 0, len(c.code)+len(x.code)+len(y.code)+2)
	code = append(code, c.code...)
	code = append(code, inst{op: opJumpIfNot, a: int32(len(x.code) + 1)})
	code = append(code, x.code...)
	code = append(code, inst{op: opJump, a: int32(len(y.code))})
	code = append(code, y.code...)
	return piece{code: code, depth: max(c.depth, x.depth, y.depth), kind: x.kind}, true
}
