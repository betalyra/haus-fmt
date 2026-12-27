package schema

import (
	"cmp"
	"math"
	"math/big"
	"slices"
	"strconv"
	"unicode/utf8"

	haus "github.com/betalyra/haus-fmt/go"
	"github.com/betalyra/haus-fmt/go/internal/floats"
)

// Checking a value with a type's rule (spec/rules.md §9): the operations of
// a clause (§7.2), each done at most once for a value, on slots that are on
// the stack for most rules.

// domain is what an operation compares or works on.
type domain uint8

const (
	domInt domain = iota // integers and conditions
	domText
	domDecimal // Int, UInt64 and Decimal
	domFloat   // Float32 and Float64, their bits among the integers
)

// inst is an operation of a program. An operand is a slot of its domain, or
// the constant ^i of the clause; dst is the slot of the result.
type inst struct {
	op      nodeOp
	dom     domain
	plain   bool // one of intOp's, on integers and conditions
	a, b, c int32
	dst     int32
	set     *lookupSet
}

// textValue is a text: its length in characters once known (-1 before), and
// the literal of the schema that it is, or -1.
type textValue struct {
	s     string
	chars int
	lit   int32
}

// lookupSet is the set of an `in { … }`, for one domain.
type lookupSet struct {
	ints     []int64 // sorted; the bits of floats are kept in floats
	floats   []float64
	decimals []decimal
	texts    map[string]struct{}
	lits     map[int32]struct{}
}

// typeRule is a type's compiled rule.
type typeRule struct {
	tag   *ctag
	cases map[string]*crule
	// only is the one case clause of a rule that has one, and onlyTag its
	// tag, looked up without the map.
	only    *crule
	onlyTag string
}

// ctag is a compiled tag clause.
type ctag struct {
	crule
	is    *cis
	other *string
}

// crule is a compiled case clause.
type crule struct {
	nests      []nest
	binds      []bind
	conds      []ccond
	code       []inst
	operations int64 // that it does for a value, at most (§7.4)
	// The slots of a check.
	ints, texts, decimals int
	constInts             []int64
	constTexts            []textValue
	constDecimals         []decimal
	// fixed is set for a clause of a case without payload, worked out when
	// the schema is loaded: failed, and why.
	fixed, failed bool
	message       string
}

// nest is a nested binder that something reads: the argument arg of the
// value of the binder it is in (0 the clause's own, i+1 that of nests[i]).
type nest struct{ in, arg int32 }

// bind is a binder name that something reads, and the slot of its value: of
// bytes and collections, their length.
type bind struct {
	in, arg int32
	kind    kindT
	slot    int32
	steps   int32 // what the clause takes for each character of it (§7.5)
}

// ccond is a compiled condition: the operations code[from:to], and its
// result; or an is.
type ccond struct {
	is       *cis
	from, to int32
	result   int32
	nans     []int32 // the slots of the float arguments named in it (§6.6)
	other    *string
}

// cis is a compiled `s is p`.
type cis struct {
	text  int32 // the slot of s
	auto  *automaton
	bound int64 // length first: none for no bound
	texts []captureSlot
	after []postCheck
}

// captureSlot is where a text capture that something reads goes.
type captureSlot struct {
	tag, slot int32
	present   int32 // the slot of whether it took part, or -1
	reads     bool  // its text is read, not only that it took part
}

// postCheck is a check after the match (§9.2): of an integer capture's
// range, or of a named pattern's conditions.
type postCheck struct {
	tag           int32
	integer       bool
	lo, hi        int64
	slot, present int32 // of the integer, or -1
	conds         []ccond
}

// frame is the slots of one check.
type frame struct {
	ints     []int64
	texts    []textValue
	decimals []decimal
	// big is set where a length is over maxLen, which only a text limit
	// above the default allows: integers that the 64-bit check doesn't speak
	// of then are exact in it (§6.5).
	big []*big.Int
}

// The slots of a check are kept on the stack up to these sizes.
const (
	intsOnStack     = 72
	textsOnStack    = 6
	decimalsOnStack = 2
	nestsOnStack    = 4
)

// check checks a value of the type, decoded by its shape (§9.1): the
// message of the first failure, whether there is one, and the steps it took,
// as the meter of a decode counts them. spare is room for slots, which the
// checks of one decode share.
func (r *typeRule) check(v haus.Value, spare *[]int64) (message string, bad bool, steps int64) {
	x, ok := v.(haus.Variant)
	if !ok {
		return "", false, 0
	}
	tag := x.Tag().String()
	if r.tag != nil {
		if x.Len() > 0 {
			return messageOr(r.tag.other, "does not match"), true, 0
		}
		steps = r.tag.operations + maxSteps*int64(len(tag))
		if msg, bad := r.tag.test(tag); bad {
			return msg, true, steps
		}
	}
	cr := r.caseOf(tag)
	switch {
	case cr == nil:
		return "", false, steps
	case cr.fixed:
		return cr.message, cr.failed, steps
	}
	return cr.check(x, spare)
}

// caseOf is the case clause of the tag, nil if none.
func (r *typeRule) caseOf(tag string) *crule {
	if r.only != nil {
		if tag == r.onlyTag {
			return r.only
		}
		return nil
	}
	return r.cases[tag]
}

// test checks a tag with a tag clause, without length first (§4.3).
func (t *ctag) test(tag string) (string, bool) {
	var (
		ints  [intsOnStack]int64
		texts [textsOnStack]textValue
	)
	f := t.frame(ints[:], texts[:], nil)
	f.texts[t.is.text] = textValue{tag, -1, -1}
	return t.match(&f, t.is, t.other)
}

// checkString checks tag(text), a variant of one string, as check checks
// it, without the value.
func (r *typeRule) checkString(tag, text string) (string, bool) {
	if r.tag != nil {
		return messageOr(r.tag.other, "does not match"), true // it has an argument
	}
	cr := r.caseOf(tag)
	if cr == nil {
		return "", false
	}
	var (
		ints  [intsOnStack]int64
		texts [textsOnStack]textValue
	)
	f := cr.frame(ints[:], texts[:], nil)
	for _, b := range cr.binds { // at most the one string
		f.texts[b.slot] = textValue{text, -1, -1}
	}
	return cr.run(&f)
}

func (r *crule) check(x haus.Variant, spare *[]int64) (message string, bad bool, steps int64) {
	var (
		ints     [intsOnStack]int64
		texts    [textsOnStack]textValue
		decimals [decimalsOnStack]decimal
		inside   [nestsOnStack]haus.Variant
	)
	slots := ints[:]
	if r.ints > len(slots) {
		*spare = slices.Grow((*spare)[:0], r.ints)[:r.ints]
		slots = *spare
		clear(slots)
	}
	f := r.frame(slots, texts[:], decimals[:])
	in := inside[:0]
	for _, n := range r.nests {
		of := x
		if n.in > 0 {
			of = in[n.in-1]
		}
		if int(n.arg) >= of.Len() {
			return "", false, 0 // not a value of the case: nothing to check
		}
		v, ok := of.Arg(int(n.arg)).(haus.Variant)
		if !ok {
			return "", false, 0
		}
		in = append(in, v)
	}
	steps = r.operations
	for _, b := range r.binds {
		of := x
		if b.in > 0 {
			of = in[b.in-1]
		}
		if int(b.arg) >= of.Len() {
			return "", false, steps
		}
		a := of.Arg(int(b.arg))
		if !f.bind(b, a) {
			return "", false, steps
		}
		if b.steps > 0 {
			steps += int64(b.steps) * characters(a)
		}
	}
	message, bad = r.run(&f)
	return message, bad, steps
}

// frame is the slots of a check, on the stack's if they are enough.
func (r *crule) frame(ints []int64, texts []textValue, decimals []decimal) frame {
	f := frame{ints: ints, texts: texts, decimals: decimals}
	if r.ints > len(ints) {
		f.ints = make([]int64, r.ints)
	}
	if r.texts > len(texts) {
		f.texts = make([]textValue, r.texts)
	}
	if r.decimals > len(decimals) {
		f.decimals = make([]decimal, r.decimals)
	}
	return f
}

// bind puts the argument a that a binder name stands for in its slot.
func (f *frame) bind(b bind, a haus.Value) bool {
	switch b.kind {
	case kdText:
		s, ok := a.(haus.String)
		f.texts[b.slot] = textValue{s.String(), -1, -1}
		return ok
	case kdBytes:
		s, ok := a.(haus.Bytes)
		f.ints[b.slot] = int64(s.Len())
		return ok
	case kdCollection:
		switch a := a.(type) {
		case haus.Array:
			f.ints[b.slot] = int64(a.Len())
		case haus.Record:
			f.ints[b.slot] = int64(a.Len())
		default:
			return false
		}
		return true
	case kdCFloat32, kdCFloat64:
		x, ok := floatOf(a, b.kind)
		f.ints[b.slot] = int64(math.Float64bits(x))
		return ok
	}
	n, ok := a.(haus.Number)
	if !ok {
		return false
	}
	if b.kind != kdInt {
		f.decimals[b.slot] = decimalOf(n.String())
		return true
	}
	i, err := strconv.ParseInt(n.String(), 10, 64)
	f.ints[b.slot] = i
	return err == nil
}

func floatOf(a haus.Value, kind kindT) (float64, bool) {
	switch a := a.(type) {
	case haus.Variant:
		if a.Len() == 0 {
			switch a.Tag().String() {
			case "NaN":
				return math.NaN(), true
			case "Infinity":
				return math.Inf(1), true
			case "NegInfinity":
				return math.Inf(-1), true
			}
		}
	case haus.Number:
		bits := 64
		if kind == kdCFloat32 {
			bits = 32
		}
		x := floats.Parse(a.String(), bits)
		return x, !math.IsInf(x, 0)
	}
	return 0, false
}

// run checks the clause's conditions in source order (§9.1).
func (r *crule) run(f *frame) (string, bool) {
	for i := range r.conds {
		c := &r.conds[i]
		if c.is != nil {
			if text := &f.texts[c.is.text]; c.is.bound != none && longerThan(text, c.is.bound) {
				return "longer than " + strconv.FormatInt(c.is.bound, 10) + " characters", true
			}
			if msg, bad := r.match(f, c.is, c.other); bad {
				return msg, true
			}
			continue
		}
		if !r.holds(f, c) {
			return messageOr(c.other, "a condition does not hold"), true
		}
	}
	return "", false
}

// match checks `s is p` after the length first (§9.2): the match, then each
// capture's range and each named pattern's conditions that took part,
// innermost first; other is the is condition's otherwise.
func (r *crule) match(f *frame, is *cis, other *string) (string, bool) {
	var onStack [marksOnStack]mark
	text := f.texts[is.text].s
	marks, ok := is.auto.run(text, onStack[:0])
	if !ok {
		return messageOr(other, "does not match"), true
	}
	for _, c := range is.texts {
		open, closed := marks[2*c.tag], marks[2*c.tag+1]
		took := closed != noMark
		if c.present >= 0 {
			f.ints[c.present] = b2i(took)
		}
		if took && c.reads {
			f.texts[c.slot] = textValue{text[open.at:closed.at], closed.char - open.char, -1}
		}
	}
	for i := range is.after {
		p := &is.after[i]
		closed := marks[2*p.tag+1]
		if p.present >= 0 {
			f.ints[p.present] = b2i(closed != noMark)
		}
		if closed == noMark {
			continue
		}
		if p.integer {
			v := digitsValue(text[marks[2*p.tag].at:closed.at])
			if v < p.lo || v > p.hi {
				return messageOr(other, "a capture is out of its range"), true
			}
			if p.slot >= 0 {
				f.ints[p.slot] = v
			}
			continue
		}
		for j := range p.conds {
			if c := &p.conds[j]; !r.holds(f, c) {
				return messageOr(c.other, messageOr(other, "a condition does not hold")), true
			}
		}
	}
	return "", false
}

// holds does the operations of a condition; a NaN named in it fails it.
func (r *crule) holds(f *frame, c *ccond) bool {
	for _, s := range c.nans {
		if math.IsNaN(math.Float64frombits(uint64(f.ints[s]))) {
			return false
		}
	}
	for i := c.from; i < c.to; i++ {
		if in := &r.code[i]; in.plain && f.big == nil { // most are
			f.ints[in.dst] = intOp(in.op, r.int(f, in.a), r.int(f, in.b), r.int(f, in.c))
		} else {
			r.do(f, in)
		}
	}
	return r.int(f, c.result) != 0
}

func (r *crule) int(f *frame, i int32) int64 {
	if i >= 0 {
		return f.ints[i]
	}
	return r.constInts[^i]
}

func (r *crule) text(f *frame, i int32) *textValue {
	if i >= 0 {
		return &f.texts[i]
	}
	return &r.constTexts[^i]
}

func (r *crule) decimal(f *frame, i int32) *decimal {
	if i >= 0 {
		return &f.decimals[i]
	}
	return &r.constDecimals[^i]
}

func (r *crule) float(f *frame, i int32) float64 { return math.Float64frombits(uint64(r.int(f, i))) }

// do does an operation that isn't plain, or on integers that may not fit 64
// bits.
func (r *crule) do(f *frame, in *inst) {
	if in.plain {
		r.doBig(f, in)
		return
	}
	var out int64
	switch in.op {
	case xHas:
		out = f.ints[in.a]
	case xDefault: // c is the slot of whether the capture took part
		took := f.ints[in.c] != 0
		if in.dom == domText {
			if took {
				f.texts[in.dst] = f.texts[in.a]
			} else {
				f.texts[in.dst] = r.constTexts[^in.b]
			}
			return
		}
		if took {
			out = f.ints[in.a]
		} else {
			out = r.constInts[^in.b]
		}
	case xLen:
		if in.dom == domInt {
			out = f.ints[in.a] // the length of bytes or of a collection
		} else {
			t := r.text(f, in.a)
			if t.chars < 0 {
				t.chars = utf8.RuneCountInString(t.s)
			}
			out = int64(t.chars)
		}
		if out > maxLen && f.big == nil {
			f.big = make([]*big.Int, len(f.ints))
		}
	case xSet:
		out = b2i(r.in(f, in))
	case xRange:
		switch in.dom {
		case domDecimal:
			v := r.decimal(f, in.a)
			out = b2i(r.decimal(f, in.b).compare(v) <= 0 && v.compare(r.decimal(f, in.c)) <= 0)
		case domFloat:
			v := r.float(f, in.a)
			out = b2i(r.float(f, in.b) <= v && v <= r.float(f, in.c))
		}
	default:
		switch in.dom {
		case domText:
			a, b := r.text(f, in.a), r.text(f, in.b)
			same := a.lit == b.lit
			if a.lit < 0 || b.lit < 0 {
				same = a.s == b.s // their lengths first
			}
			out = b2i(same == (in.op == xEq))
		case domDecimal:
			out = b2i(holdsFor(in.op, r.decimal(f, in.a).compare(r.decimal(f, in.b))))
		case domFloat:
			out = b2i(holdsFor(in.op, cmp.Compare(r.float(f, in.a), r.float(f, in.b))))
		}
	}
	f.ints[in.dst] = out
	if f.big != nil {
		f.big[in.dst] = nil
	}
}

// in looks a value up in a set.
func (r *crule) in(f *frame, in *inst) bool {
	var ok bool
	switch in.dom {
	case domInt:
		if f.big != nil && in.a >= 0 && f.big[in.a] != nil && !f.big[in.a].IsInt64() {
			return false // the set's integers beyond 64 bits are left out
		}
		_, ok = slices.BinarySearch(in.set.ints, r.int(f, in.a))
	case domText:
		if t := r.text(f, in.a); t.lit >= 0 {
			_, ok = in.set.lits[t.lit]
		} else {
			_, ok = in.set.texts[t.s]
		}
	case domDecimal:
		ok = hasDecimal(in.set.decimals, r.decimal(f, in.a))
	case domFloat:
		_, ok = slices.BinarySearch(in.set.floats, r.float(f, in.a))
	}
	return ok
}

// hasDecimal looks d up in sorted numbers. With slices.BinarySearchFunc, a
// check's slots would be on the heap.
func hasDecimal(sorted []decimal, d *decimal) bool {
	lo, hi := 0, len(sorted)
	for lo < hi {
		mid := (lo + hi) / 2
		switch c := sorted[mid].compare(d); {
		case c == 0:
			return true
		case c < 0:
			lo = mid + 1
		default:
			hi = mid
		}
	}
	return false
}

// doBig does an operation on integers that may not fit 64 bits.
func (r *crule) doBig(f *frame, in *inst) {
	of := func(i int32) *big.Int {
		if i >= 0 && f.big[i] != nil {
			return f.big[i]
		}
		return big.NewInt(r.int(f, i))
	}
	a, b := of(in.a), of(in.b)
	out := new(big.Int)
	switch in.op {
	case xNeg:
		out.Neg(a)
	case xAdd:
		out.Add(a, b)
	case xSub:
		out.Sub(a, b)
	case xMul:
		out.Mul(a, b)
	case xDiv:
		out.Div(a, b) // Euclidean: rounded down, as b is positive
	case xMod:
		out.Mod(a, b)
	case xIf:
		out = b
		if a.Sign() == 0 {
			out = of(in.c)
		}
	case xRange:
		out.SetInt64(b2i(b.Cmp(a) <= 0 && a.Cmp(of(in.c)) <= 0))
	case xNot, xAnd, xOr:
		out.SetInt64(intOp(in.op, a.Int64(), b.Int64(), 0))
	default:
		out.SetInt64(b2i(holdsFor(in.op, a.Cmp(b))))
	}
	f.big[in.dst] = out
	if out.IsInt64() {
		f.ints[in.dst] = out.Int64()
	}
}

// digitsValue is the value of an integer capture's text: decimal digits, at
// most maxDigits of them, which int64 holds.
func digitsValue(s string) int64 {
	v := int64(0)
	for i := 0; i < len(s); i++ {
		v = 10*v + int64(s[i]-'0')
	}
	return v
}

func messageOr(m *string, def string) string {
	if m != nil {
		return *m
	}
	return def
}

// longerThan reports whether a text has more than n characters, counting no
// further than n+1.
func longerThan(t *textValue, n int64) bool {
	if int64(len(t.s)) <= n {
		return false
	}
	count := int64(0)
	for range t.s {
		count++
		if count > n {
			return true
		}
	}
	t.chars = int(count)
	return false
}
