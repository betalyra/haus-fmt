package schema

import (
	"cmp"
	"encoding/binary"
	"math"
	"slices"
	"strconv"
	"strings"
	"unicode/utf8"
)

// Expressions of the rule language (spec/rules.md §6): their names, their
// kinds, and the operations they compile to (§7.2).
//
// An expression is resolved once, where it is written, to a list of nodes,
// inner ones first ([flat]); its kinds and its operations are then found by
// loops over the list. A call is taken with a list of the calls under way,
// not on the call stack, so that a chain of functions may be as long as the
// load cost allows (§7.6).

// ── literals ─────────────────────────────────────────────────

// literal is a number or string literal of a file. Equal ones are one
// (§7.2), so two literals compare by which one they are.
type literal struct {
	isText bool
	text   string
	chars  int64 // a text's length
	dec    decimal
	whole  bool  // a number of integral value
	fits   bool  // a whole number whose digits fit 64 bits before the minus (§6.5)
	i      int64 // its value then
}

type literals struct {
	list    []literal
	texts   map[string]int32
	numbers map[string]int32
}

func (l *literals) text(s string) int32 {
	if i, ok := l.texts[s]; ok {
		return i
	}
	if l.texts == nil {
		l.texts = map[string]int32{}
	}
	i := int32(len(l.list))
	l.texts[s] = i
	l.list = append(l.list, literal{isText: true, text: s, chars: int64(utf8.RuneCountInString(s))})
	return i
}

// number is the literal of digits, with a '.' if it has a fraction.
func (l *literals) number(digits string, neg bool) int32 {
	d := decimalOf(digits)
	d.neg = neg && d.digits != ""
	key := d.digits + "e" + strconv.FormatInt(d.point, 10)
	if d.neg {
		key = "-" + key
	}
	if i, ok := l.numbers[key]; ok {
		return i
	}
	if l.numbers == nil {
		l.numbers = map[string]int32{}
	}
	x := literal{dec: d, whole: d.point >= int64(len(d.digits))}
	if x.whole && d.point <= 19 {
		u, err := strconv.ParseInt("0"+d.digits+strings.Repeat("0", int(d.point)-len(d.digits)), 10, 64)
		x.fits, x.i = err == nil, u
		if neg {
			x.i = -u
		}
	}
	i := int32(len(l.list))
	l.numbers[key] = i
	l.list = append(l.list, x)
	return i
}

// element is the value of a literal in a set of integers, if it is one of 64
// bits: also -2^63, whose digits don't fit before the minus (§6.5).
func (x *literal) element() (int64, bool) {
	if x.dec.neg && x.dec.point == 19 && x.dec.digits == "9223372036854775808" {
		return math.MinInt64, true
	}
	return x.i, x.fits
}

// atMost reports whether a whole literal is at most limit in magnitude.
func (x *literal) atMost(limit int64) bool {
	return x.whole && x.fits && x.i <= limit && x.i >= -limit
}

// ── kinds ────────────────────────────────────────────────────

// kindT is the kind of an expression (§6.1).
type kindT uint8

const (
	kdInt kindT = iota + 1
	kdText
	kdBytes
	kdCollection
	kdFraction
	kdCond
	kdCInt // compared-only numbers, one kind per type (§6.6)
	kdCUInt64
	kdCDecimal
	kdCFloat32
	kdCFloat64
)

func (k kindT) comparedOnly() bool { return k >= kdCInt }

func (k kindT) float() bool { return k == kdCFloat32 || k == kdCFloat64 }

// takes reports whether a compared-only number of kind k compares with the
// literal x, written with a fraction or not: a float must hold it exactly,
// and only a Decimal compares with a fraction (§6.6).
func (k kindT) takes(x *literal, fraction bool) bool {
	switch k {
	case kdCDecimal:
		return true
	case kdCFloat64:
		return !fraction && x.atMost(1<<53)
	case kdCFloat32:
		return !fraction && x.atMost(1<<24)
	}
	return !fraction
}

// ── expressions as lists ─────────────────────────────────────

type nodeOp uint8

const (
	xNum     nodeOp = iota // the literal a
	xText                  // the literal a
	xParam                 // the parameter a
	xVar                   // the name a of the scope
	xParen                 // ( a )
	xNeg                   // -a
	xNot                   // not a
	xAdd                   // a + b
	xSub                   // a - b
	xMul                   // a * b, one of them a number literal
	xDiv                   // a div b, b a positive number literal
	xMod                   // a mod b
	xAnd                   // a and b
	xOr                    // a or b
	xEq                    // a == b
	xNe                    // a != b
	xLt                    // a < b
	xLe                    // a <= b
	xGt                    // a > b
	xGe                    // a >= b
	xRange                 // a in b..c
	xSet                   // a in the set b
	xIf                    // if a then b else c
	xLen                   // len(a)
	xHas                   // has(the name a)
	xDefault               // the name a ?? the literal b
	xCall                  // the function a of args
)

// turns is how many operands, arguments or elements a pass over the node n goes through, and the node.
func (c *ruleChecker) turns(n *flatNode) int {
	if n.op == xSet {
		return 1 + len(c.sets[n.b].elements)
	}
	return 1 + len(n.args)
}

// flatNode is a node of an expression; its operands come before it.
type flatNode struct {
	op       nodeOp
	fraction bool // xNum: written with a fraction
	a, b, c  int32
	args     []int32
	pos      int
}

// flat is an expression as a list of nodes, its own the last.
type flat struct {
	nodes []flatNode
	size  int64   // its nodes as they are written (§7.2)
	names []int32 // the names of the scope written in it, each once
}

// element is an element of a set as it is written.
type element struct {
	lit      int32
	fraction bool
}

// ruleSet is the set of an `in { … }`.
type ruleSet struct {
	elements []element
	same     int32 // the first set of the file with the same elements in the same order
	pos      int
}

// lookupSteps is what looking a value up in the set takes (§7.4).
func (s *ruleSet) lookupSteps() int64 {
	steps := int64(1)
	for n := len(s.elements) - 1; n > 0; n >>= 1 {
		steps++
	}
	return steps
}

// scope is what names stand for where an expression is written: the
// parameters of a function, or the binder names and captures so far.
type scope struct {
	params map[string]int32
	vars   []variable
	byName map[string]int32
	seenIn []int32 // per variable, the expression it was last found in
	exprs  int32
}

// variable is a binder name or a capture.
type variable struct {
	name    string
	kind    kindT
	capture bool
	absent  bool // it may be absent
}

func (s *scope) add(v variable) {
	if s.byName == nil {
		s.byName = map[string]int32{}
	}
	s.byName[v.name] = int32(len(s.vars))
	s.vars = append(s.vars, v)
	s.seenIn = append(s.seenIn, 0)
}

// flatten resolves the names of an expression, and checks what doesn't need
// its kinds. It recurses only as deep as the expression nests (§7.6).
func (c *ruleChecker) flatten(e *expr, s *scope) (*flat, *fail) {
	f := &flat{}
	s.exprs++
	if _, err := c.flattenInto(f, e, s); err != nil {
		return nil, err
	}
	return f, nil
}

func (f *flat) add(n flatNode) int32 {
	f.nodes = append(f.nodes, n)
	return int32(len(f.nodes) - 1)
}

var binaryOps = map[byte]nodeOp{'+': xAdd, '-': xSub, '*': xMul, 'd': xDiv, 'm': xMod}

var comparisons = map[string]nodeOp{"==": xEq, "!=": xNe, "<": xLt, "<=": xLe, ">": xGt, ">=": xGe}

func (c *ruleChecker) flattenInto(f *flat, e *expr, s *scope) (int32, *fail) {
	capture := func(name string, what string) (int32, *fail) {
		i, ok := s.byName[name]
		if !ok || !s.vars[i].capture {
			return 0, c.invalid(e.pos, "%s takes a capture", what)
		}
		return i, nil
	}
	f.size++
	if f := c.step(e.pos, 1+len(e.kids)); f != nil {
		return 0, f
	}
	switch e.kind {
	case eNum:
		return f.add(flatNode{op: xNum, a: c.lits.number(e.num, e.neg), fraction: strings.IndexByte(e.num, '.') >= 0, pos: e.pos}), nil
	case eStr:
		return f.add(flatNode{op: xText, a: c.lits.text(e.str), pos: e.pos}), nil
	case eName:
		if p, ok := s.params[e.name]; ok {
			return f.add(flatNode{op: xParam, a: p, pos: e.pos}), nil
		}
		i, ok := s.byName[e.name]
		switch {
		case !ok && s.params != nil:
			return 0, c.invalid(e.pos, "%s is not a parameter of the function: a body uses its parameters only", quote(e.name))
		case !ok:
			return 0, c.invalid(e.pos, "%s is not a binder name or a capture defined before", quote(e.name))
		case s.vars[i].absent:
			return 0, c.invalid(e.pos, "the capture %s may be absent: use has(…) or … ?? default", quote(e.name))
		}
		if s.seenIn[i] != s.exprs {
			s.seenIn[i] = s.exprs
			f.names = append(f.names, i)
		}
		return f.add(flatNode{op: xVar, a: i, pos: e.pos}), nil
	case eHas:
		if len(e.kids) != 1 || e.kids[0].kind != eName {
			return 0, c.invalid(e.pos, "has takes a capture")
		}
		i, err := capture(e.kids[0].name, "has")
		return f.add(flatNode{op: xHas, a: i, pos: e.pos}), err
	case eDefault:
		i, err := capture(e.name, "??")
		if err != nil {
			return 0, err
		}
		l := e.kids[0]
		want, lit := s.vars[i].kind, int32(0)
		switch {
		case want == kdText && l.kind == eStr:
			lit = c.lits.text(l.str)
		case want == kdInt && l.kind == eNum && strings.IndexByte(l.num, '.') < 0:
			lit = c.lits.number(l.num, l.neg)
		default:
			return 0, c.invalid(l.pos, "the default after ?? is a literal of the capture's kind")
		}
		return f.add(flatNode{op: xDefault, a: i, b: lit, pos: e.pos}), nil
	case eSet:
		a, err := c.flattenInto(f, e.kids[0], s)
		if err != nil {
			return 0, err
		}
		f.size += int64(len(e.kids) - 1)
		return f.add(flatNode{op: xSet, a: a, b: c.set(e), pos: e.pos}), nil
	case eCall:
		fn, ok := c.fns[e.name]
		if !ok {
			return 0, c.invalid(e.pos, "%s is not a function defined before", quote(e.name))
		}
		if x := &c.fnList[fn]; x.params != len(e.kids) {
			return 0, c.invalid(e.pos, "%s takes %d argument(s), found %d", quote(e.name), x.params, len(e.kids))
		}
		c.fnList[fn].called = true
		args, err := c.flattenAll(f, e.kids, s)
		if err != nil {
			return 0, err
		}
		return f.add(flatNode{op: xCall, a: fn, args: args, pos: e.pos}), nil
	case eLen:
		if len(e.kids) != 1 {
			return 0, c.invalid(e.pos, "len takes one argument")
		}
	case eParen:
		f.size--
	case eSum, eTerm, eAnd, eOr:
		f.size += int64(len(e.kids) - 2) // an operator between each two
		a, err := c.flattenInto(f, e.kids[0], s)
		if err != nil {
			return 0, err
		}
		for i, k := range e.kids[1:] {
			b, err := c.flattenInto(f, k, s)
			if err != nil {
				return 0, err
			}
			op := xAnd
			switch e.kind {
			case eOr:
				op = xOr
			case eSum, eTerm:
				op = binaryOps[e.ops[i]]
			}
			y := &f.nodes[b]
			switch {
			case op == xMul && f.nodes[a].op != xNum && y.op != xNum:
				return 0, c.invalid(k.pos, "* needs a number literal on one side (written as a number, not in parentheses)")
			case (op == xDiv || op == xMod) && (y.op != xNum || c.lits.list[y.a].dec.sign() <= 0 || k.neg):
				return 0, c.invalid(k.pos, "div and mod take a positive number literal")
			}
			a = f.add(flatNode{op: op, a: a, b: b, pos: e.pos})
		}
		return a, nil
	}
	args, err := c.flattenAll(f, e.kids, s)
	if err != nil {
		return 0, err
	}
	n := flatNode{pos: e.pos, a: args[0]}
	switch e.kind {
	case eParen:
		n.op = xParen
	case eNeg:
		n.op = xNeg
	case eNot:
		n.op = xNot
	case eLen:
		n.op = xLen
	case eCmp:
		n.op, n.b = comparisons[e.op], args[1]
	case eRange:
		n.op, n.b, n.c = xRange, args[1], args[2]
	case eIf:
		n.op, n.b, n.c = xIf, args[1], args[2]
	}
	return f.add(n), nil
}

func (c *ruleChecker) flattenAll(f *flat, es []*expr, s *scope) ([]int32, *fail) {
	out := make([]int32, len(es))
	for i, e := range es {
		x, err := c.flattenInto(f, e, s)
		if err != nil {
			return nil, err
		}
		out[i] = x
	}
	return out, nil
}

// set is the set of a written `in { … }`.
func (c *ruleChecker) set(e *expr) int32 {
	s := ruleSet{elements: make([]element, len(e.kids)-1), pos: e.pos}
	key := make([]byte, 0, 4*len(s.elements))
	for i, l := range e.kids[1:] {
		x := element{}
		if l.kind == eStr {
			x.lit = c.lits.text(l.str)
		} else {
			x.lit, x.fraction = c.lits.number(l.num, l.neg), strings.IndexByte(l.num, '.') >= 0
		}
		s.elements[i] = x
		key = binary.LittleEndian.AppendUint32(key, uint32(x.lit))
	}
	n := int32(len(c.sets))
	same, ok := c.setOf[string(key)]
	if !ok {
		same = n
		c.setOf[string(key)] = n
	}
	s.same = same
	c.sets = append(c.sets, s)
	return n
}

// ── the kinds ────────────────────────────────────────────────

// fnInfo is a function of the file.
type fnInfo struct {
	name   string
	pos    int
	params int
	body   *flat
	called bool
	// Its parameters' kinds, fixed at its first call, and its body's (§6.4).
	kinds []kindT
	kind  kindT
}

// kindCall is an expression whose kinds are being found: at the node next,
// the kinds of those before it in ruleChecker.kindList, from base on.
type kindCall struct {
	f      *flat
	fn     int32 // the function whose body it is, or -1
	next   int32
	base   int32
	params []kindT
}

// kindOf is the kind of an expression (§6.1, §6.2). A function's first call
// fixes its parameters' kinds, and has its body looked at, once.
func (c *ruleChecker) kindOf(f *flat, vars []variable) (kindT, *fail) {
	calls := []kindCall{{f: f, fn: -1}}
	kinds := c.kindList[:0]
	defer func() { c.kindList = kinds }()
	for {
		x := &calls[len(calls)-1]
		if int(x.next) == len(x.f.nodes) {
			k := kinds[len(kinds)-1]
			kinds = kinds[:x.base]
			if x.fn < 0 {
				return k, nil
			}
			c.fnList[x.fn].kind = k
			calls = calls[:len(calls)-1]
			kinds = append(kinds, k)
			calls[len(calls)-1].next++
			continue
		}
		n := &x.f.nodes[x.next]
		if f := c.step(n.pos, c.turns(n)); f != nil {
			return 0, f
		}
		own := kinds[x.base:]
		var k kindT
		why := ""
		if n.op == xCall {
			fn := &c.fnList[n.a]
			given := make([]kindT, len(n.args))
			for i, a := range n.args {
				given[i] = own[a]
			}
			switch {
			case slices.Contains(given, kdFraction):
				why = "a number with a fraction is only compared with a Decimal"
			case fn.kind == 0:
				fn.kinds = given
				calls = append(calls, kindCall{f: fn.body, fn: n.a, base: int32(len(kinds)), params: given})
				continue
			case !slices.Equal(fn.kinds, given):
				why = quote(fn.name) + " is called with arguments of other kinds than at its first call"
			}
			k = fn.kind
		} else {
			k, why = c.kindAt(n, x.f, own, x.params, vars)
		}
		if why != "" {
			pos := n.pos
			if len(calls) > 1 {
				why = "in " + quote(c.fnList[x.fn].name) + ": " + why
				pos = f.nodes[calls[0].next].pos
			}
			return 0, c.invalid(pos, "%s", why)
		}
		kinds = append(kinds, k)
		x.next++
	}
}

// kindAt is the kind of the node n, those of the nodes before it being own,
// or why it has none.
func (c *ruleChecker) kindAt(n *flatNode, f *flat, own, params []kindT, vars []variable) (kind kindT, why string) {
	const (
		arithmetic = "arithmetic takes integers"
		conditions = "not, and and or take conditions"
	)
	all := func(want kindT, why string, operands ...int32) string {
		for _, o := range operands {
			if own[o] != want {
				return why
			}
		}
		return ""
	}
	// literalOf reports whether operand o is a number literal that a
	// compared-only number of kind k compares with.
	literalOf := func(o int32, k kindT) bool {
		x := &f.nodes[o]
		return x.op == xNum && k.takes(&c.lits.list[x.a], x.fraction)
	}
	switch n.op {
	case xNum:
		if n.fraction {
			return kdFraction, ""
		}
		return kdInt, ""
	case xText:
		return kdText, ""
	case xParam:
		return params[n.a], ""
	case xVar, xDefault:
		return vars[n.a].kind, ""
	case xParen:
		if own[n.a] == kdFraction {
			return 0, "a number with a fraction is only compared with a Decimal, not in parentheses"
		}
		return own[n.a], ""
	case xNeg:
		return kdInt, all(kdInt, arithmetic, n.a)
	case xAdd, xSub, xMul, xDiv, xMod:
		return kdInt, all(kdInt, arithmetic, n.a, n.b)
	case xNot:
		return kdCond, all(kdCond, conditions, n.a)
	case xAnd, xOr:
		return kdCond, all(kdCond, conditions, n.a, n.b)
	case xEq, xNe, xLt, xLe, xGt, xGe:
		a, b := own[n.a], own[n.b]
		switch {
		case a == kdText && b == kdText:
			if n.op != xEq && n.op != xNe {
				return 0, "texts compare with == and != only"
			}
		case a == kdInt && b == kdInt, a.comparedOnly() && a == b,
			a.comparedOnly() && literalOf(n.b, a), b.comparedOnly() && literalOf(n.a, b):
		default:
			return 0, "a comparison is of two integers, two texts, two numbers of one type, or a number and a literal " +
				"it can hold"
		}
		return kdCond, ""
	case xRange:
		a := own[n.a]
		switch {
		case a == kdInt:
			return kdCond, all(kdInt, "the ends of in a..b are integers", n.b, n.c)
		case a.comparedOnly() && literalOf(n.b, a) && literalOf(n.c, a):
			return kdCond, ""
		}
		return 0, "in a..b takes an integer, or a number and two literals it can hold"
	case xSet:
		a := own[n.a]
		for _, e := range c.sets[n.b].elements {
			x := &c.lits.list[e.lit]
			ok := x.isText && a == kdText || !x.isText && (a == kdInt && !e.fraction || a.comparedOnly() && a.takes(x, e.fraction))
			if !ok {
				return 0, "the elements of a set are literals of the kind of what is in it"
			}
		}
		return kdCond, ""
	case xIf:
		a, b := own[n.b], own[n.c]
		if own[n.a] != kdCond || a != b || a != kdInt && a != kdCond {
			return 0, "if takes a condition, then two integers or two conditions"
		}
		return a, ""
	case xLen:
		if k := own[n.a]; k != kdText && k != kdBytes && k != kdCollection {
			return 0, "len takes a text, bytes, an array or a map"
		}
		return kdInt, ""
	case xHas:
		return kdCond, ""
	}
	return 0, "an expression of no kind"
}

// ── the operations ───────────────────────────────────────────

// ival is an interval of integers (§6.5).
type ival struct{ lo, hi int64 }

// maxLen is the largest length in the 64-bit check: the default text limit
// (§6.5).
const maxLen = 16777216

type valueSource uint8

const (
	fromLiteral valueSource = iota // the literal a
	fromBinder                     // the binder name owner
	fromCapture                    // a capture
	fromOp
)

// value is an operand of the operations of a program: an argument, a
// capture, a literal, or the result of an operation.
type value struct {
	from valueSource
	kind kindT
	// owner is the argument whose characters it holds, or -1.
	owner int32
	iv    ival // an integer's interval
	// An operation: its operands, values before it, but for a set (b) and
	// the literal of ?? (b).
	op      nodeOp
	a, b, c int32
	// constant is set when all it depends on is literals of the schema: a
	// condition or an integer whose value is known when the schema is
	// loaded.
	constant bool
	result   int64
	used     bool // the results need it
	asked    bool // or, of a capture, whether it took part
	// The slots a program keeps the two in.
	slot, present int32
}

type opKey struct {
	op      nodeOp
	a, b, c int32
}

// opBuilder compiles the conditions of one clause, of one named pattern, or
// an end of a capture's range, to operations: equal ones are one, and each
// distinct call is compiled once (§7.2).
type opBuilder struct {
	c      *ruleChecker
	values []value
	ops    map[opKey]int32
	lits   map[int32]int32
	// done are the distinct calls so far, and what they gave.
	done map[string]int32
	// paid is set where the calls are paid for already.
	paid bool
	key  []byte
}

func (c *ruleChecker) newBuilder() *opBuilder {
	return &opBuilder{c: c, ops: map[opKey]int32{}, lits: map[int32]int32{}, done: map[string]int32{}}
}

func (b *opBuilder) add(v value) int32 {
	b.values = append(b.values, v)
	return int32(len(b.values) - 1)
}

func (b *opBuilder) literal(lit int32) int32 {
	if v, ok := b.lits[lit]; ok {
		return v
	}
	x := &b.c.lits.list[lit]
	v := value{from: fromLiteral, kind: kdInt, owner: -1, a: lit, constant: true, result: x.i, iv: ival{x.i, x.i}}
	if x.isText {
		v.kind = kdText
	}
	i := b.add(v)
	b.lits[lit] = i
	return i
}

// valueCall is an expression being compiled, as a kindCall.
type valueCall struct {
	f      *flat
	key    string
	next   int32
	base   int32
	params []int32
}

// compile gives the value of an expression, the names of its scope standing
// for the values vars. Each distinct call is paid for before its body is
// compiled.
func (b *opBuilder) compile(f *flat, vars []int32) (int32, *fail) {
	calls := []valueCall{{f: f}}
	vals := b.c.valueList[:0]
	defer func() { b.c.valueList = vals }()
	for {
		x := &calls[len(calls)-1]
		if int(x.next) == len(x.f.nodes) {
			v := vals[len(vals)-1]
			vals = vals[:x.base]
			if len(calls) == 1 {
				return v, nil
			}
			b.done[x.key] = v
			calls = calls[:len(calls)-1]
			vals = append(vals, v)
			calls[len(calls)-1].next++
			continue
		}
		n := &x.f.nodes[x.next]
		own := vals[x.base:]
		at := n.pos // where an error is reported: in the definition itself
		if len(calls) > 1 {
			at = f.nodes[calls[0].next].pos
		}
		if f := b.c.step(at, b.c.turns(n)); f != nil {
			return 0, f
		}
		var v int32
		if n.op == xCall {
			b.key = binary.LittleEndian.AppendUint32(b.key[:0], uint32(n.a))
			for _, a := range n.args {
				b.checkInt(own[a], at)
				b.key = binary.LittleEndian.AppendUint32(b.key, uint32(own[a]))
			}
			known, ok := b.done[string(b.key)]
			if !ok {
				body := b.c.fnList[n.a].body
				if !b.paid {
					if f := b.c.pay(at, body.size, 0); f != nil {
						return 0, f
					}
				}
				params := make([]int32, len(n.args))
				for i, a := range n.args {
					params[i] = own[a]
				}
				calls = append(calls, valueCall{f: body, key: string(b.key), base: int32(len(vals)), params: params})
				continue
			}
			v = known
		} else {
			switch n.op {
			case xNum, xText:
				v = b.literal(n.a)
			case xParam:
				v = x.params[n.a]
			case xVar:
				v = vars[n.a]
			case xParen:
				v = own[n.a]
			case xHas:
				v = b.op(n.op, vars[n.a], 0, 0, at)
			case xDefault:
				v = b.op(n.op, vars[n.a], n.b, 0, at)
			case xSet:
				if b.values[own[n.a]].kind == kdInt {
					b.checkSet(&b.c.sets[n.b], at)
				}
				v = b.op(n.op, own[n.a], b.c.sets[n.b].same, 0, at)
			case xNeg, xNot, xLen:
				v = b.op(n.op, own[n.a], 0, 0, at)
			case xRange, xIf:
				v = b.op(n.op, own[n.a], own[n.b], own[n.c], at)
			default:
				v = b.op(n.op, own[n.a], own[n.b], 0, at)
			}
		}
		vals = append(vals, v)
		x.next++
	}
}

// checkInt notes an integer literal that doesn't fit 64 bits, used as an
// integer at pos.
func (b *opBuilder) checkInt(v int32, pos int) {
	x := &b.values[v]
	if x.from == fromLiteral && x.kind == kdInt && !b.c.lits.list[x.a].fits {
		b.overflows(pos)
	}
}

// checkSet notes an element beyond 64 bits of a set that an integer is
// looked up in at pos (§6.5).
func (b *opBuilder) checkSet(s *ruleSet, pos int) {
	for _, e := range s.elements {
		if _, ok := b.c.lits.list[e.lit].element(); !ok {
			b.c.later(pos, "a literal of a set that doesn't fit 64 bits")
			return
		}
	}
}

func (b *opBuilder) overflows(pos int) {
	b.c.later(pos, "an integer expression that may not fit 64 bits")
}

// op is the operation on the operands: the one there is, or a new one, with
// its interval, and its result if that depends on literals only.
func (b *opBuilder) op(op nodeOp, x, y, z int32, pos int) int32 {
	k := opKey{op, x, y, z}
	if v, ok := b.ops[k]; ok {
		return v
	}
	v := value{from: fromOp, kind: kdCond, owner: -1, op: op, a: x, b: y, c: z}
	var overflow bool
	xs := []int32{x, y, z}
	switch op {
	case xNot, xNeg, xLen, xHas, xDefault, xSet:
		xs = xs[:1]
	case xRange, xIf:
	default:
		xs = xs[:2]
	}
	compared := false
	for _, o := range xs {
		compared = compared || b.values[o].kind.comparedOnly()
	}
	if !compared {
		for _, o := range xs {
			b.checkInt(o, pos)
		}
	}
	iv := func(o int32) ival { return b.values[o].iv }
	switch op {
	case xNeg:
		v.kind = kdInt
		overflow = iv(x).lo == math.MinInt64
		v.iv = ival{-iv(x).hi, -iv(x).lo}
	case xAdd, xSub, xMul:
		v.kind = kdInt
		var ok bool
		switch op {
		case xAdd:
			v.iv, ok = addIval(iv(x), iv(y))
		case xSub:
			v.iv, ok = subIval(iv(x), iv(y))
		default:
			v.iv, ok = mulIval(iv(x), iv(y))
		}
		overflow = !ok
	case xDiv:
		v.kind = kdInt
		if k := iv(y).lo; k > 0 {
			v.iv = ival{floorDiv(iv(x).lo, k), floorDiv(iv(x).hi, k)}
		}
	case xMod:
		v.kind = kdInt
		v.iv = ival{0, iv(y).lo - 1}
	case xLen:
		v.kind = kdInt
		v.iv = ival{0, maxLen}
	case xIf:
		if v.kind = b.values[y].kind; v.kind == kdInt {
			v.iv = ival{min(iv(y).lo, iv(z).lo), max(iv(y).hi, iv(z).hi)}
		}
	case xDefault:
		cp := &b.values[x]
		v.kind, v.owner = cp.kind, cp.owner
		if v.kind == kdInt {
			l := &b.c.lits.list[y]
			overflow = !l.fits
			v.iv = ival{min(cp.iv.lo, l.i), max(cp.iv.hi, l.i)}
		}
	}
	if overflow {
		b.overflows(pos)
		v.iv = ival{}
	}
	if b.c.laterFail == nil {
		b.fold(&v, xs)
	}
	i := b.add(v)
	b.ops[k] = i
	return i
}

// fold works out an operation on literals.
func (b *opBuilder) fold(v *value, xs []int32) {
	for _, o := range xs {
		if !b.values[o].constant {
			return
		}
	}
	v.constant = true
	arg := func(i int) int64 { return b.values[xs[i]].result }
	x := &b.values[xs[0]]
	switch {
	case v.op == xSet:
		// Literals are equal when they are one; an integer worked out, by its value.
		for _, e := range b.c.sets[v.b].elements {
			n, ok := b.c.lits.list[e.lit].element()
			if x.from == fromLiteral && e.lit == x.a || x.from == fromOp && ok && n == x.result {
				v.result = 1
			}
		}
	case v.op == xLen:
		v.result = b.c.lits.list[x.a].chars
	case x.kind == kdText: // == and !=
		v.result = b2i((xs[0] == xs[1]) == (v.op == xEq))
	default:
		var y, z int64
		if len(xs) > 1 {
			y = arg(1)
		}
		if len(xs) > 2 {
			z = arg(2)
		}
		v.result = intOp(v.op, arg(0), y, z)
	}
}

// steps is what the operation v takes for each character of the arguments it
// reads (§7.5).
func (b *opBuilder) steps(v *value, per func(owner int32, steps int64)) {
	xs := []int32{v.a, v.b, v.c}
	steps := int64(1)
	switch v.op {
	case xEq, xNe, xLt, xLe, xGt, xGe:
		xs = xs[:2]
	case xRange:
	case xSet:
		xs, steps = xs[:1], b.c.sets[v.b].lookupSteps()
	case xLen:
		if x := &b.values[v.a]; x.from == fromBinder && x.kind == kdText {
			per(x.owner, 1)
		}
		return
	default:
		return
	}
	for i, o := range xs {
		x := &b.values[o]
		reads := x.owner >= 0 && (x.kind == kdText || x.kind == kdCInt || x.kind == kdCDecimal || x.kind == kdCUInt64 && v.op == xSet)
		for _, before := range xs[:i] {
			reads = reads && b.values[before].owner != x.owner
		}
		if reads {
			per(x.owner, steps)
		}
	}
}

// count is how many operations (§7.4) v is.
func (b *opBuilder) count(v *value) int64 {
	if v.op == xSet {
		return b.c.sets[v.b].lookupSteps()
	}
	return 1
}

// need marks the values that the results need, through all operations.
func (b *opBuilder) need(results []int32) {
	for _, r := range results {
		b.values[r].used = true
	}
	for i := len(b.values) - 1; i >= 0; i-- {
		v := &b.values[i]
		if !v.used || v.from != fromOp {
			continue
		}
		b.values[v.a].asked = b.values[v.a].asked || v.op == xHas || v.op == xDefault
		b.values[v.a].used = b.values[v.a].used || v.op != xHas
		switch v.op {
		case xNot, xNeg, xLen, xHas, xDefault, xSet:
			continue
		case xRange, xIf:
			b.values[v.c].used = true
		}
		b.values[v.b].used = true
	}
}

// ── integers ─────────────────────────────────────────────────

func addIval(a, b ival) (ival, bool) {
	lo, ok1 := add64(a.lo, b.lo)
	hi, ok2 := add64(a.hi, b.hi)
	return ival{lo, hi}, ok1 && ok2
}

func subIval(a, b ival) (ival, bool) {
	lo, ok1 := sub64(a.lo, b.hi)
	hi, ok2 := sub64(a.hi, b.lo)
	return ival{lo, hi}, ok1 && ok2
}

func mulIval(a, b ival) (ival, bool) {
	// One of them is a literal, a single value: each end times it.
	k, x := b, a
	if a.lo == a.hi {
		k, x = a, b
	}
	p, ok1 := mul64(x.lo, k.lo)
	q, ok2 := mul64(x.hi, k.lo)
	return ival{min(p, q), max(p, q)}, ok1 && ok2
}

func add64(a, b int64) (int64, bool) {
	s := a + b
	return s, (s > a) == (b > 0)
}

func sub64(a, b int64) (int64, bool) {
	s := a - b
	return s, (s < a) == (b > 0)
}

func mul64(a, b int64) (int64, bool) {
	if a == 0 || b == 0 {
		return 0, true
	}
	p := a * b
	if p/b != a || (a == -1 && b == math.MinInt64) || (b == -1 && a == math.MinInt64) {
		return 0, false
	}
	return p, true
}

func floorDiv(a, k int64) int64 {
	q := a / k
	if a%k != 0 && (a < 0) != (k < 0) {
		q--
	}
	return q
}

func floorMod(a, k int64) int64 {
	m := a % k
	if m != 0 && (m < 0) != (k < 0) {
		m += k
	}
	return m
}

func b2i(b bool) int64 {
	if b {
		return 1
	}
	return 0
}

// intOp is the result of an operation on integers and conditions (0 or 1).
func intOp(op nodeOp, a, b, c int64) int64 {
	switch op {
	case xNeg:
		return -a
	case xNot:
		return 1 - a
	case xAdd:
		return a + b
	case xSub:
		return a - b
	case xMul:
		return a * b
	case xDiv:
		return floorDiv(a, b)
	case xMod:
		return floorMod(a, b)
	case xAnd:
		return a & b
	case xOr:
		return a | b
	case xEq:
		return b2i(a == b)
	case xNe:
		return b2i(a != b)
	case xLt:
		return b2i(a < b)
	case xLe:
		return b2i(a <= b)
	case xGt:
		return b2i(a > b)
	case xGe:
		return b2i(a >= b)
	case xRange:
		return b2i(b <= a && a <= c)
	}
	if a != 0 { // xIf
		return b
	}
	return c
}

// holdsFor reports whether a comparison holds for operands that compare as
// order (-1, 0 or 1).
func holdsFor(op nodeOp, order int) bool {
	switch op {
	case xEq:
		return order == 0
	case xNe:
		return order != 0
	case xLt:
		return order < 0
	case xLe:
		return order <= 0
	case xGt:
		return order > 0
	}
	return order >= 0
}

// ── decimals ─────────────────────────────────────────────────

// decimal is a number, 0.digits × 10^point, its digits without leading and
// trailing zeros ("" for zero): two compare in time linear in their digits,
// whatever their exponents.
type decimal struct {
	neg    bool
	digits string
	point  int64
}

// decimalOf reads a number as it is written. Its digits are a part of the
// text unless a '.' stands between them.
func decimalOf(s string) decimal {
	var d decimal
	if s != "" && (s[0] == '-' || s[0] == '+') {
		d.neg = s[0] == '-'
		s = s[1:]
	}
	if i := strings.IndexAny(s, "eE"); i >= 0 {
		d.point, _ = strconv.ParseInt(s[i+1:], 10, 64)
		s = s[:i]
	}
	whole, fraction, _ := strings.Cut(s, ".")
	whole = strings.TrimLeft(whole, "0")
	fraction = strings.TrimRight(fraction, "0")
	d.point += int64(len(whole))
	switch {
	case fraction == "":
		d.digits = strings.TrimRight(whole, "0")
	case whole == "":
		d.digits = strings.TrimLeft(fraction, "0")
		d.point -= int64(len(fraction) - len(d.digits))
	default:
		d.digits = whole + fraction
	}
	if d.digits == "" {
		return decimal{}
	}
	return d
}

func (d *decimal) sign() int {
	switch {
	case d.digits == "":
		return 0
	case d.neg:
		return -1
	}
	return 1
}

func (d *decimal) compare(e *decimal) int {
	s := d.sign()
	if t := e.sign(); s != t || s == 0 {
		return cmp.Compare(s, t)
	}
	if d.point != e.point {
		return s * cmp.Compare(d.point, e.point)
	}
	return s * strings.Compare(d.digits, e.digits)
}
