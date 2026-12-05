package schema

import (
	"math"
	"strconv"
	"strings"
	"unicode/utf8"

	haus "github.com/betalyra/haus-fmt/go"
)

// Checking a value with a type's rule (spec/rules.md §9): the rule
// compiled from the checked syntax, its names resolved to slots, and
// evaluated on the value the type's shape decoded. No operation can fail;
// integers are exact in int64, as the 64-bit check proved (§6.5).

// rkind is the kind of a value of the rule language.
type rkind uint8

const (
	rAbsent rkind = iota // a capture that took no part
	rInt
	rText
	rBytes
	rBool
	rDec   // a compared-only Int, UInt64 or Decimal, as its text
	rFloat // a compared-only float
)

type rval struct {
	k   rkind
	big bool   // a number literal beyond 64 bits (in a set)
	i   int64  // an integer; a bool, 0 or 1; a float's bits
	s   string // a text, bytes, a number's text
}

func boolVal(b bool) rval {
	if b {
		return rval{k: rBool, i: 1}
	}
	return rval{k: rBool}
}

func floatVal(f float64) rval { return rval{k: rFloat, i: int64(math.Float64bits(f))} }

// truth is a bool's value.
func (v rval) truth() bool { return v.i != 0 }

// float is a float's value.
func (v rval) float() float64 { return math.Float64frombits(uint64(v.i)) }

// cexpr is a compiled expression.
type cexpr struct {
	op   exprKind
	v    rval // a literal
	slot int  // a name: its slot
	kids []*cexpr
	ops  []byte
	cmp  string
	fn   *cfn
}

// cfn is a compiled function body: its parameters are slots 0…n−1.
type cfn struct {
	body *cexpr
	n    int
}

// ccond is a compiled condition.
type ccond struct {
	is    *cis
	expr  *cexpr
	prog  *prog // expr as a program, if the machine can run it
	nan   []int // the slots of float binder names written in it (§6.6)
	other *string
}

// cis is a compiled `s is p`.
type cis struct {
	subject int
	auto    *automaton
	bound   int64 // length first: none for no bound
	caps    []capSlot
}

// capSlot is where the clause keeps one of an is pattern's captures.
type capSlot struct {
	tag     int32
	slot    int
	integer bool
}

// The captures' offsets and the slots of a check are kept on the stack up to
// these sizes.
const (
	capsOnStack  = 64
	slotsOnStack = 16
	argsOnStack  = 4
)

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
	auto  *automaton
	other *string
}

// crule is a compiled case clause.
type crule struct {
	binds []bindSpec
	nslot int
	conds []*ccond
}

// ── compiling ────────────────────────────────────────────────

// compileExpr compiles e with names in slots; params are those of a body.
func (c *ruleChecker) compileExpr(e *expr, slots, params map[string]int) *cexpr {
	x := &cexpr{op: e.kind, ops: e.ops, cmp: e.op}
	switch e.kind {
	case eNum:
		x.v = numLit(e)
		return x
	case eStr:
		x.v = rval{k: rText, s: e.str}
		return x
	case eName:
		x.slot = nameSlot(e.name, slots, params)
		return x
	case eHas:
		x.slot = nameSlot(e.kids[0].name, slots, params)
		return x
	case eDefault:
		x.slot = nameSlot(e.name, slots, params)
		x.v = rval{k: rText, s: e.kids[0].str}
		if e.kids[0].kind == eNum {
			x.v = numLit(e.kids[0])
		}
		return x
	case eCall:
		x.fn = c.compileFn(e.name)
	}
	for _, k := range e.kids {
		x.kids = append(x.kids, c.compileExpr(k, slots, params))
	}
	return x
}

func nameSlot(name string, slots, params map[string]int) int {
	if j, ok := params[name]; ok {
		return j
	}
	return slots[name]
}

func numLit(e *expr) rval {
	v, ok := e.litValue()
	s := e.num
	if e.neg {
		s = "-" + s
	}
	return rval{k: rInt, i: v, s: s, big: !ok}
}

func (c *ruleChecker) compileFn(name string) *cfn {
	if f, ok := c.cfns[name]; ok {
		return f
	}
	fn := c.fns[name]
	f := &cfn{n: len(fn.def.params)}
	c.cfns[name] = f
	f.body = c.compileExpr(fn.def.body, nil, fn.params)
	return f
}

// compileCond compiles an expression condition; kinds are the kinds of the
// slots.
func (c *ruleChecker) compileCond(cd *cond, slots map[string]int, kinds []rkind, floats map[string]bool) *ccond {
	out := &ccond{expr: c.compileExpr(cd.expr, slots, nil), other: cd.other}
	out.prog = compileProg(out.expr, kinds)
	seen := map[string]bool{}
	var names func(e *expr)
	names = func(e *expr) {
		if e.kind == eName && floats[e.name] && !seen[e.name] {
			seen[e.name] = true
			out.nan = append(out.nan, slots[e.name])
		}
		for _, k := range e.kids {
			names(k)
		}
	}
	names(cd.expr)
	return out
}

// compileRule compiles a checked rule.
func (c *ruleChecker) compileRule(r *ruleSpec, infos []*clauseInfo) *typeRule {
	out := &typeRule{cases: map[string]*crule{}}
	for i, cl := range r.clauses {
		info := infos[i]
		if cl.tag {
			out.tag = &ctag{auto: info.autos[cl.pat], other: cl.other}
			continue
		}
		cr := &crule{binds: info.binds}
		slots := map[string]int{}
		var kinds []rkind
		floats := map[string]bool{}
		for _, b := range info.binds {
			slots[b.name] = len(slots)
			kinds = append(kinds, bindKind(b.kind))
			if b.kind == kdCFloat32 || b.kind == kdCFloat64 {
				floats[b.name] = true
			}
		}
		for _, cd := range cl.conds {
			if cd.subject == "" {
				continue
			}
			for _, cp := range info.caps[cd].caps {
				slots[cp.name] = len(slots)
				kinds = append(kinds, capKind(cp))
			}
		}
		cr.nslot = len(slots)
		for _, cd := range cl.conds {
			if cd.subject == "" {
				cr.conds = append(cr.conds, c.compileCond(cd, slots, kinds, floats))
				continue
			}
			a := info.autos[cd.pat]
			is := &cis{subject: slots[cd.subject], auto: a, bound: info.stats[cd.pat].bound}
			if cd.pat.kind == pCapture {
				is.bound = minBound(is.bound, lenBound(cl.conds, cd.pat.name))
			}
			for _, cp := range info.caps[cd].caps {
				for t, tg := range a.tags {
					if tg.capture && tg.node == cp.node {
						is.caps = append(is.caps, capSlot{tag: int32(t), slot: slots[cp.name], integer: cp.integer})
					}
				}
			}
			cr.conds = append(cr.conds, &ccond{is: is, other: cd.other})
		}
		out.cases[cl.binder.tag] = cr
	}
	if len(out.cases) == 1 {
		for tag, cr := range out.cases {
			out.only, out.onlyTag = cr, tag
		}
	}
	return out
}

// bindKind is the kind of value a binder name of kind k holds; rDec stands
// for the compared-only numbers.
func bindKind(k kindT) rkind {
	switch k {
	case kdInt:
		return rInt
	case kdText:
		return rText
	case kdBytes:
		return rBytes
	}
	return rDec
}

// capKind is the kind of value a capture holds.
func capKind(cp *capInfo) rkind {
	if cp.integer {
		return rInt
	}
	return rText
}

// ── checking ─────────────────────────────────────────────────

// check checks a value of the type, decoded by its shape (§9.1): the
// message of the first failure, and whether there is one.
func (r *typeRule) check(v haus.Value) (string, bool) {
	x, ok := v.(haus.Variant)
	if !ok {
		return "", false
	}
	tag := x.Tag().String()
	if r.tag != nil {
		if x.Len() > 0 {
			return messageOr(r.tag.other, "does not match"), true
		}
		if msg, bad := r.tag.test(tag); bad {
			return msg, true
		}
	}
	cr := r.caseOf(tag)
	if cr == nil {
		return "", false
	}
	return cr.check(x)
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
	var buf [capsOnStack]int32
	caps, ok := t.auto.run(tag, buf[:0])
	if !ok {
		return messageOr(t.other, "does not match"), true
	}
	return t.auto.postOrder(tag, caps, t.other)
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
	return cr.run(func(b bindSpec) (rval, bool) {
		return rval{k: rText, s: text}, len(b.path) == 1 && b.path[0] == 0 && b.kind == kdText
	})
}

func (cr *crule) check(x haus.Variant) (string, bool) {
	return cr.run(func(b bindSpec) (rval, bool) { return bindValue(x, b) })
}

// run checks the value whose binder names bind gives (§9.1).
func (cr *crule) run(bind func(bindSpec) (rval, bool)) (string, bool) {
	var env []rval
	switch {
	case cr.nslot <= argsOnStack:
		var buf [argsOnStack]rval
		env = buf[:cr.nslot]
	case cr.nslot <= slotsOnStack:
		var buf [slotsOnStack]rval
		env = buf[:cr.nslot]
	default:
		env = make([]rval, cr.nslot)
	}
	for i, b := range cr.binds {
		v, ok := bind(b)
		if !ok {
			return "", false // not a value of the case: nothing to check
		}
		env[i] = v
	}
	for _, cd := range cr.conds {
		if cd.is != nil {
			if msg, bad := cd.is.check(env, cd.other); bad {
				return msg, true
			}
			continue
		}
		if !holds(cd, env) {
			return messageOr(cd.other, "a condition does not hold"), true
		}
	}
	return "", false
}

// holds evaluates an expression condition; a NaN named in it fails it.
func holds(cd *ccond, env []rval) bool {
	for _, s := range cd.nan {
		if env[s].k == rFloat && math.IsNaN(env[s].float()) {
			return false
		}
	}
	if cd.prog != nil {
		return cd.prog.holds(env)
	}
	return evalExpr(cd.expr, env).truth()
}

// check checks `s is p` (§9.2): length first, the match, post-order.
func (is *cis) check(env []rval, other *string) (string, bool) {
	text := env[is.subject].s
	if is.bound != none && longerThan(text, is.bound) {
		return "longer than " + strconv.FormatInt(is.bound, 10) + " characters", true
	}
	var buf [capsOnStack]int32
	caps, ok := is.auto.run(text, buf[:0])
	if !ok {
		return messageOr(other, "does not match"), true
	}
	if msg, bad := is.auto.postOrder(text, caps, other); bad {
		return msg, true
	}
	for _, cs := range is.caps {
		env[cs.slot] = capValue(text, caps, cs.tag, cs.integer)
	}
	return "", false
}

// bindValue is the argument a binder name stands for.
func bindValue(x haus.Variant, b bindSpec) (rval, bool) {
	cur := x
	for _, i := range b.path[:len(b.path)-1] {
		if i >= cur.Len() {
			return rval{}, false
		}
		inner, ok := cur.Arg(i).(haus.Variant)
		if !ok {
			return rval{}, false
		}
		cur = inner
	}
	i := b.path[len(b.path)-1]
	if i >= cur.Len() {
		return rval{}, false
	}
	a := cur.Arg(i)
	switch b.kind {
	case kdText:
		s, ok := a.(haus.String)
		return rval{k: rText, s: s.String()}, ok
	case kdBytes:
		s, ok := a.(haus.Bytes)
		if !ok {
			return rval{}, false
		}
		return rval{k: rBytes, s: string(s.Bytes())}, true
	case kdInt:
		n, ok := a.(haus.Number)
		if !ok {
			return rval{}, false
		}
		v, err := strconv.ParseInt(n.String(), 10, 64)
		return rval{k: rInt, i: v}, err == nil
	case kdCInt, kdCUInt64, kdCDecimal:
		n, ok := a.(haus.Number)
		return rval{k: rDec, s: n.String()}, ok
	case kdCFloat32, kdCFloat64:
		if t, ok := a.(haus.Variant); ok && t.Len() == 0 {
			switch t.Tag().String() {
			case "NaN":
				return floatVal(math.NaN()), true
			case "Infinity":
				return floatVal(math.Inf(1)), true
			case "NegInfinity":
				return floatVal(math.Inf(-1)), true
			}
			return rval{}, false
		}
		n, ok := a.(haus.Number)
		if !ok {
			return rval{}, false
		}
		bits := 64
		if b.kind == kdCFloat32 {
			bits = 32
		}
		f, err := strconv.ParseFloat(n.String(), bits)
		return floatVal(f), err == nil
	}
	return rval{}, false
}

// evalExpr evaluates a compiled expression; env holds the names' values.
func evalExpr(e *cexpr, env []rval) rval {
	switch e.op {
	case eNum, eStr:
		return e.v
	case eName:
		return env[e.slot]
	case eParen:
		return evalExpr(e.kids[0], env)
	case eNeg:
		return rval{k: rInt, i: -evalExpr(e.kids[0], env).i}
	case eNot:
		return boolVal(!evalExpr(e.kids[0], env).truth())
	case eAnd:
		for _, k := range e.kids {
			if !evalExpr(k, env).truth() {
				return boolVal(false)
			}
		}
		return boolVal(true)
	case eOr:
		for _, k := range e.kids {
			if evalExpr(k, env).truth() {
				return boolVal(true)
			}
		}
		return boolVal(false)
	case eSum, eTerm:
		acc := evalExpr(e.kids[0], env).i
		for i, op := range e.ops {
			b := evalExpr(e.kids[i+1], env).i
			switch op {
			case '+':
				acc += b
			case '-':
				acc -= b
			case '*':
				acc *= b
			case 'd':
				acc = floorDiv(acc, b)
			case 'm':
				acc = floorMod(acc, b)
			}
		}
		return rval{k: rInt, i: acc}
	case eCmp:
		a, b := evalExpr(e.kids[0], env), evalExpr(e.kids[1], env)
		if a.k == rText {
			eq := a.s == b.s
			return boolVal(eq == (e.cmp == "=="))
		}
		d := compareNum(a, b)
		switch e.cmp {
		case "==":
			return boolVal(d == 0)
		case "!=":
			return boolVal(d != 0)
		case "<":
			return boolVal(d < 0)
		case "<=":
			return boolVal(d <= 0)
		case ">":
			return boolVal(d > 0)
		}
		return boolVal(d >= 0)
	case eRange:
		a := evalExpr(e.kids[0], env)
		lo, hi := evalExpr(e.kids[1], env), evalExpr(e.kids[2], env)
		return boolVal(compareNum(lo, a) <= 0 && compareNum(a, hi) <= 0)
	case eSet:
		a := evalExpr(e.kids[0], env)
		for _, l := range e.kids[1:] {
			if a.k == rText && a.s == l.v.s || a.k != rText && compareNum(a, l.v) == 0 {
				return boolVal(true)
			}
		}
		return boolVal(false)
	case eIf:
		if evalExpr(e.kids[0], env).truth() {
			return evalExpr(e.kids[1], env)
		}
		return evalExpr(e.kids[2], env)
	case eLen:
		a := evalExpr(e.kids[0], env)
		if a.k == rBytes {
			return rval{k: rInt, i: int64(len(a.s))}
		}
		return rval{k: rInt, i: int64(utf8.RuneCountInString(a.s))}
	case eHas:
		return boolVal(env[e.slot].k != rAbsent)
	case eDefault:
		if v := env[e.slot]; v.k != rAbsent {
			return v
		}
		return e.v
	case eCall:
		return call(e, env)
	}
	return rval{}
}

// call evaluates a function's body on its arguments.
func call(e *cexpr, env []rval) rval {
	var buf [argsOnStack]rval
	var frame []rval
	if len(e.kids) <= len(buf) {
		frame = buf[:len(e.kids)]
	} else {
		frame = make([]rval, len(e.kids))
	}
	for i, k := range e.kids {
		frame[i] = evalExpr(k, env)
	}
	return evalExpr(e.fn.body, frame)
}

// compareNum compares two numbers: integers, a compared-only number and
// another of its type or a literal (§6.6).
func compareNum(a, b rval) int {
	switch {
	case a.k == rFloat || b.k == rFloat:
		x, y := a.float(), b.float()
		if a.k == rInt {
			x = float64(a.i)
		}
		if b.k == rInt {
			y = float64(b.i)
		}
		switch {
		case x < y:
			return -1
		case x > y:
			return 1
		}
		return 0
	case a.k == rDec || b.k == rDec || a.big || b.big:
		return decCmp(numText(a), numText(b))
	case a.i < b.i:
		return -1
	case a.i > b.i:
		return 1
	}
	return 0
}

func numText(v rval) string {
	if v.k == rInt && v.s == "" {
		return strconv.FormatInt(v.i, 10)
	}
	return v.s
}

// decCmp compares two decimal numbers written as haus numbers.
func decCmp(a, b string) int {
	an, ad, ap := parseDec(a)
	bn, bd, bp := parseDec(b)
	sa, sb := decSign(an, ad), decSign(bn, bd)
	switch {
	case sa != sb:
		if sa < sb {
			return -1
		}
		return 1
	case sa == 0:
		return 0
	}
	m := 0
	switch {
	case ap != bp:
		m = 1
		if ap < bp {
			m = -1
		}
	default:
		m = strings.Compare(ad, bd)
	}
	return m * sa
}

func decSign(neg bool, digits string) int {
	switch {
	case digits == "":
		return 0
	case neg:
		return -1
	}
	return 1
}

// parseDec reads a number as 0.digits × 10^point, digits without leading or
// trailing zeros ("" for zero).
func parseDec(s string) (neg bool, digits string, point int64) {
	if s != "" && (s[0] == '-' || s[0] == '+') {
		neg = s[0] == '-'
		s = s[1:]
	}
	mant, exp := s, int64(0)
	if i := strings.IndexAny(s, "eE"); i >= 0 {
		mant = s[:i]
		exp, _ = strconv.ParseInt(s[i+1:], 10, 64)
	}
	whole, frac := mant, ""
	if j := strings.IndexByte(mant, '.'); j >= 0 {
		whole, frac = mant[:j], mant[j+1:]
	}
	all := whole + frac
	point = int64(len(whole)) + exp
	k := 0
	for k < len(all) && all[k] == '0' {
		k++
		point--
	}
	all = strings.TrimRight(all[k:], "0")
	if all == "" {
		return false, "", 0
	}
	return neg, all, point
}
