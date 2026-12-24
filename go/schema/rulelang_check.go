package schema

import (
	"slices"
	"strconv"
	"unicode/utf8"

	haus "github.com/betalyra/haus-fmt/go"
)

// Loading a schema file's rules (spec/rules.md §8): its definitions in
// source order, each through its steps in order (place, scope and kinds,
// size, intervals, patterns, examples), the first error reported; then the
// functions no definition calls. What passes is compiled for checking
// values (§9).

// ruleEnv is what checking a file's rules needs of its types, once they are
// resolved.
type ruleEnv interface {
	// ruleVariant is the variant type d of the file defines, its spreads
	// resolved, or nil if it didn't resolve.
	ruleVariant(d int) *variantType
	// oneCase is the case of t, a named type defined directly as a closed
	// variant with exactly one case, or nil (§4.2).
	oneCase(t *typ) *caseType
	// undefinedIn is a type name that type d's shape reaches, directly or
	// through the types it names, that no file defines (or a parameter its
	// definition doesn't have), and where it is.
	undefinedIn(d int) (name string, pos int, found bool)
	// fitsShape decodes v with type d's shape, no rule applied (§4.4).
	fitsShape(d int, v haus.Value) error
}

// ruleChecker checks and compiles the rules of one file.
type ruleChecker struct {
	u      int // the file's unit, for errors
	f      *file
	env    ruleEnv
	seen   map[string]bool // the character sets, patterns and functions defined so far
	sets   map[string]*charSet
	pats   map[string]*patInfo
	fns    map[string]*fnInfo
	kinds  map[string]kindResult // a called function's parameters' kinds and its kind
	ranges map[*pat][2]int64     // the evaluated ranges of integer captures
	used   map[string]bool       // the functions some definition calls
	cfns   map[string]*cfn       // compiled function bodies
	rules  map[int]*typeRule     // the compiled rules, by type
	voids  map[*pat]bool         // the parts of patterns without positions or tags (void)
	// budget is the schema's load cost so far (§7.8), saturating: one
	// budget shared by every file a compile loads.
	budget *int64
}

func newRuleChecker(u int, f *file, env ruleEnv, budget *int64) *ruleChecker {
	return &ruleChecker{u: u, f: f, env: env, seen: map[string]bool{}, sets: map[string]*charSet{},
		pats: map[string]*patInfo{}, fns: map[string]*fnInfo{}, kinds: map[string]kindResult{},
		ranges: map[*pat][2]int64{}, used: map[string]bool{}, cfns: map[string]*cfn{}, rules: map[int]*typeRule{},
		budget: budget}
}

// hasRules reports whether a file has anything of the rule language.
func hasRules(f *file) bool {
	if len(f.fns)+len(f.pats)+len(f.charsets) > 0 {
		return true
	}
	for _, d := range f.types {
		if d.rule != nil {
			return true
		}
	}
	return false
}

func (c *ruleChecker) invalid(pos int, format string, args ...any) *fail {
	return failIn(c.u, pos, haus.CodeRuleInvalid, format, args...)
}

// run checks the file's definitions and compiles its rules (§8.1).
func (c *ruleChecker) run() *fail {
	for _, td := range c.f.order {
		var f *fail
		switch td.kind {
		case defChars:
			f = c.charsDef(c.f.charsets[td.idx])
		case defFn:
			f = c.fnDef(c.f.fns[td.idx])
		case defPattern:
			f = c.patDef(c.f.pats[td.idx])
		case defType:
			f = c.typeDef(td.idx)
		}
		if f != nil {
			return f
		}
	}
	for _, d := range c.f.fns {
		if !c.used[d.name] {
			return c.invalid(d.pos, "the function %s is never called", d.name)
		}
	}
	return nil
}

// define is step 1 of a character set, pattern or function: its name not
// defined before (§3.1).
func (c *ruleChecker) define(name string, pos int) *fail {
	if c.seen[name] {
		return c.invalid(pos, "%s is defined twice (character sets, patterns and functions share one namespace)", name)
	}
	c.seen[name] = true
	return nil
}

// ── character sets ───────────────────────────────────────────

func (c *ruleChecker) charsDef(d *charsDef) *fail {
	if f := c.define(d.name, d.pos); f != nil {
		return f
	}
	var ranges []rng
	runs := 0
	for _, it := range d.items {
		switch {
		case it.name != "":
			s := c.namedSet(it.name)
			if s == nil {
				return c.invalid(it.pos, "%s is not a character set defined before", it.name)
			}
			runs += len(s.ranges)
			if runs > maxCharsRuns {
				return c.tooLarge(d.pos, "character set %s expands to more than %d runs", d.name, maxCharsRuns)
			}
			ranges = append(ranges, s.ranges...)
		case it.isRange:
			lo, hi, f := c.charRange(it.lo, it.hi, it.pos)
			if f != nil {
				return f
			}
			runs++
			if runs > maxCharsRuns {
				return c.tooLarge(d.pos, "character set %s expands to more than %d runs", d.name, maxCharsRuns)
			}
			ranges = append(ranges, rng{lo, hi})
		default:
			r, ok := oneChar(it.lo)
			if !ok {
				return c.invalid(it.pos, "an item of a character set is one character, a range or a character set")
			}
			runs++
			if runs > maxCharsRuns {
				return c.tooLarge(d.pos, "character set %s expands to more than %d runs", d.name, maxCharsRuns)
			}
			ranges = append(ranges, rng{r, r})
		}
	}
	c.sets[d.name] = newCharSet(ranges)
	return nil
}

// namedSet is the built-in or defined character set name, or nil.
func (c *ruleChecker) namedSet(name string) *charSet {
	if s, ok := builtinCharSets[name]; ok {
		return s
	}
	return c.sets[name]
}

func oneChar(s string) (rune, bool) {
	r, n := utf8.DecodeRuneInString(s)
	return r, n > 0 && n == len(s)
}

// charRange checks a range of characters (§5.1).
func (c *ruleChecker) charRange(a, b string, pos int) (lo, hi rune, f *fail) {
	lo, ok1 := oneChar(a)
	hi, ok2 := oneChar(b)
	class := func(r rune) int {
		switch {
		case r >= '0' && r <= '9':
			return 1
		case r >= 'a' && r <= 'z':
			return 2
		case r >= 'A' && r <= 'Z':
			return 3
		case r >= 0x80:
			return 4
		}
		return 0
	}
	if !ok1 || !ok2 || class(lo) == 0 || class(lo) != class(hi) || lo > hi {
		return 0, 0, c.invalid(pos, "a range of characters is two digits, two lowercase or two uppercase ASCII letters, "+
			"or two characters outside ASCII, the first not after the second")
	}
	return lo, hi, nil
}

// ── functions ────────────────────────────────────────────────

type fnInfo struct {
	def    *fnDef
	params map[string]int
	form   eform
}

func (c *ruleChecker) fnDef(d *fnDef) *fail {
	if f := c.define(d.name, d.pos); f != nil {
		return f
	}
	params := map[string]int{}
	for i, p := range d.params {
		if _, dup := params[p.name]; dup {
			return c.invalid(p.pos, "the parameter %s is written twice", p.name)
		}
		params[p.name] = i
	}
	if f := c.fnBody(d.body, params); f != nil {
		return f
	}
	if len(d.params) > maxFnParams {
		return c.tooLarge(d.pos, "function %s has more than %d parameters", d.name, maxFnParams)
	}
	c.fns[d.name] = &fnInfo{def: d, params: params, form: c.form(d.body, params, len(d.params))}
	return nil
}

// fnBody checks what a function's body may hold (§6.4): its parameters,
// len, functions defined before it, and the literals of *, div and mod.
func (c *ruleChecker) fnBody(e *expr, params map[string]int) *fail {
	switch e.kind {
	case eName:
		if _, ok := params[e.name]; !ok {
			return c.invalid(e.pos, "%s is not a parameter of the function: a body uses its parameters only", e.name)
		}
	case eHas, eDefault:
		return c.invalid(e.pos, "has and ?? apply to captures, which a function's body has none of")
	case eLen:
		if len(e.kids) != 1 {
			return c.invalid(e.pos, "len takes one argument")
		}
	case eCall:
		fn := c.fns[e.name]
		if fn == nil {
			return c.invalid(e.pos, "%s is not a function defined before", e.name)
		}
		if len(fn.def.params) != len(e.kids) {
			return c.invalid(e.pos, "%s takes %d argument(s), found %d", e.name, len(fn.def.params), len(e.kids))
		}
		c.used[e.name] = true
	case eTerm:
		if f := c.termLiterals(e); f != nil {
			return f
		}
	case eSet:
		return c.fnBody(e.kids[0], params)
	}
	for _, k := range e.kids {
		if f := c.fnBody(k, params); f != nil {
			return f
		}
	}
	return nil
}

// termLiterals checks the literals of *, div and mod (§6.2): a * b with one
// of them a number literal, a div k and a mod k with k a positive literal,
// grouped to the left.
func (c *ruleChecker) termLiterals(e *expr) *fail {
	for i, op := range e.ops {
		b := e.kids[i+1]
		switch op {
		case '*':
			if (i != 0 || !e.kids[0].isLit()) && !b.isLit() {
				return c.invalid(b.pos, "* needs a number literal on one side (written as a number, not in parentheses)")
			}
		default:
			if b.kind != eNum || b.neg || isZero(b.num) {
				return c.invalid(b.pos, "div and mod take a positive number literal")
			}
		}
	}
	return nil
}

func isZero(digits string) bool { return digits == "0" }

// ── named patterns ───────────────────────────────────────────

// patInfo is a named pattern, summed up where it is defined.
type patInfo struct {
	def   *patDef
	props pprops
	caps  []*capInfo // its own captures, in source order
	stats pstats     // as a reference counts it (§7)
	conds []*ccond   // its compiled conditions
	nslot int
}

func (c *ruleChecker) patDef(d *patDef) *fail {
	if f := c.define(d.name, d.pos); f != nil {
		return f
	}
	np := &patInfo{def: d}
	// 2. Scope and kinds.
	x := &pctx{bound: map[string]bool{}}
	props, f := c.scopePat(d.body, x, false, false)
	if f != nil {
		return f
	}
	np.caps = x.caps
	np.props = props
	np.props.caps = props.caps || len(d.conds) > 0
	sc := c.capScope(nil, x.caps)
	for _, cd := range d.conds {
		if cd.subject != "" {
			return c.invalid(cd.pos, "a named pattern's conditions are expressions: an is has no place there")
		}
		if f := c.wantCond(cd.expr, sc); f != nil {
			return f
		}
		if f := c.textChars(cd.other, cd.pos); f != nil {
			return f
		}
	}
	// 3. Size, as if the pattern were used alone (§7.6).
	st, f := c.patStats(d.body)
	if f != nil {
		return f
	}
	for _, cd := range d.conds {
		nodes, f := c.condLimits(cd.expr)
		if f != nil {
			return f
		}
		st.condNodes = sadd(st.condNodes, nodes)
	}
	if len(d.conds) > 0 {
		st.captures = sadd(st.captures, 1)
		st.tagged = true
	}
	if f := c.patLimits(st, d.pos); f != nil {
		return f
	}
	// Its definition is a use (§7.8): built for the ambiguity check below.
	if f := c.addCost(st, d.pos); f != nil {
		return f
	}
	for _, cd := range d.conds {
		if f := c.textLen(cd.other, cd.pos); f != nil {
			return f
		}
	}
	if d.body.kind == pCapture {
		st.bound = minBound(st.bound, lenBound(d.conds, d.body.name))
	}
	np.stats = st
	// 4. Intervals.
	if f := c.evalRanges(d.body); f != nil {
		return f
	}
	sc = c.capScope(nil, x.caps)
	for _, cd := range d.conds {
		if _, _, f := c.interval(cd.expr, sc); f != nil {
			return f
		}
	}
	// 5. Ambiguity, with its own marker if it has conditions.
	np.nslot = len(x.caps)
	slots := map[string]int{}
	kinds := make([]rkind, len(x.caps))
	for i, cp := range x.caps {
		slots[cp.name] = i
		kinds[i] = capKind(cp)
	}
	for _, cd := range d.conds {
		np.conds = append(np.conds, c.compileCond(cd, slots, kinds, nil))
	}
	if _, f := c.automaton(d.body, np); f != nil {
		return f
	}
	c.pats[d.name] = np
	return nil
}

// ── scope of patterns ────────────────────────────────────────

// pprops are what step 2 needs of a pattern: whether it has captures, or
// named patterns with captures or conditions, in it; whether it reads
// digits only, as written; whether it accepts the empty text.
type pprops struct {
	caps, digits, nullable bool
}

// pctx is the scope of the captures of one pattern.
type pctx struct {
	taken map[string]bool // names of the clause: binder names, earlier captures
	bound map[string]bool // captures of the pattern
	caps  []*capInfo
}

// capInfo is a capture of a pattern (§5.4).
type capInfo struct {
	name    string
	node    *pat
	integer bool
	absent  bool // it may be absent
}

// scopePat checks step 2 of a pattern (§8.2): names, ranges, counts,
// captures and integer captures; inRep is set inside a repetition,
// optional inside an option or alternative of the pattern.
func (c *ruleChecker) scopePat(p *pat, x *pctx, inRep, optional bool) (pprops, *fail) {
	switch p.kind {
	case pLit:
		return pprops{digits: allDigits(p.text) || p.text == "", nullable: p.text == ""}, nil
	case pRange:
		lo, hi, f := c.charRange(p.text, p.hi, p.pos)
		return pprops{digits: lo >= '0' && hi <= '9'}, f
	case pName:
		if s := c.namedSet(p.name); s != nil {
			return pprops{digits: s.digitsOnly()}, nil
		}
		np := c.pats[p.name]
		if np == nil {
			return pprops{}, c.invalid(p.pos, "%s is not a character set or pattern defined before", p.name)
		}
		if inRep && np.props.caps {
			return pprops{}, c.invalid(p.pos, "the pattern %s has captures or conditions, so it can't stand in a repetition", p.name)
		}
		return np.props, nil
	case pSeq, pAlt:
		out := pprops{digits: true, nullable: p.kind == pSeq}
		for _, k := range p.kids {
			kp, f := c.scopePat(k, x, inRep, optional || p.kind == pAlt)
			if f != nil {
				return out, f
			}
			out.caps = out.caps || kp.caps
			out.digits = out.digits && kp.digits
			if p.kind == pSeq {
				out.nullable = out.nullable && kp.nullable
			} else {
				out.nullable = out.nullable || kp.nullable
			}
		}
		return out, nil
	case pOpt:
		kp, f := c.scopePat(p.kids[0], x, inRep, true)
		kp.nullable = true
		return kp, f
	case pStar:
		kp, f := c.scopePat(p.kids[0], x, true, optional)
		kp.nullable = true
		return kp, f
	case pCount:
		if p.m >= 0 && p.m < p.n {
			return pprops{}, c.invalid(p.pos, "a count's last end is below its first")
		}
		kp, f := c.scopePat(p.kids[0], x, true, optional)
		kp.nullable = kp.nullable || p.n == 0
		return kp, f
	case pGroup:
		return c.scopePat(p.kids[0], x, inRep, optional)
	case pCapture:
		if inRep {
			return pprops{}, c.invalid(p.pos, "a capture can't stand in a repetition")
		}
		if x.taken[p.name] || x.bound[p.name] {
			return pprops{}, c.invalid(p.pos, "%s is bound twice", p.name)
		}
		x.bound[p.name] = true
		x.caps = append(x.caps, &capInfo{name: p.name, node: p, integer: p.integer(), absent: optional})
		kp, f := c.scopePat(p.kids[0], x, inRep, optional)
		if f != nil {
			return kp, f
		}
		if p.integer() {
			if !kp.digits || kp.nullable {
				return kp, c.invalid(p.pos, "an integer capture reads digits only, and not the empty text")
			}
			for _, end := range []*expr{p.lo, p.up} {
				if f := c.wantKind(end, constScope, kdInt, "a capture's range is constant integer expressions"); f != nil {
					return kp, f
				}
			}
		}
		kp.caps = true
		return kp, nil
	}
	return pprops{}, nil
}

// ── kinds ────────────────────────────────────────────────────

// kindT is the kind of an expression (§6.1).
type kindT uint8

const (
	kdInt kindT = iota + 1
	kdText
	kdBytes
	kdCond
	kdCInt // compared-only numbers, one kind per type (§6.6)
	kdCUInt64
	kdCDecimal
	kdCFloat32
	kdCFloat64
)

func (k kindT) comparedOnly() bool { return k >= kdCInt }

// kindResult is a function's parameters' kinds, fixed at its first call,
// and its body's kind with them, or why it has none (§6.4).
type kindResult struct {
	params []kindT
	kind   kindT
	fail   *fail
}

// kvar is a name of a scope: a binder name or a capture.
type kvar struct {
	kind    kindT
	capture bool
	absent  bool
	lo, hi  int64 // an integer's interval
	float   bool  // a binder name of a float type (§6.6, NaN)
}

// kscope is what names mean where an expression is: binder names and
// captures (vars), or a function's parameters at a call (params).
type kscope struct {
	vars     map[string]*kvar
	paramIdx map[string]int
	params   []kindT
	ivals    []ival // the parameters' intervals, for intervals
}

// constScope is the scope of a capture's range: no names (§5.4).
var constScope = &kscope{}

// capScope adds captures to vars, for kinds, with their evaluated ranges.
func (c *ruleChecker) capScope(vars map[string]*kvar, caps []*capInfo) *kscope {
	out := map[string]*kvar{}
	for k, v := range vars {
		out[k] = v
	}
	for _, cp := range caps {
		v := &kvar{kind: kdText, capture: true, absent: cp.absent}
		if cp.integer {
			v.kind = kdInt
			if r, ok := c.ranges[cp.node]; ok {
				v.lo, v.hi = r[0], r[1]
			}
		}
		out[cp.name] = v
	}
	return &kscope{vars: out}
}

func (c *ruleChecker) wantCond(e *expr, sc *kscope) *fail {
	return c.wantKind(e, sc, kdCond, "a condition is a comparison, in, has, not, and or or")
}

func (c *ruleChecker) wantKind(e *expr, sc *kscope, want kindT, why string) *fail {
	k, f := c.kindOf(e, sc)
	if f != nil {
		return f
	}
	if k != want {
		return c.invalid(e.pos, "%s", why)
	}
	return nil
}

// kindOf is the kind of e (§6.1, §6.2), or why it has none.
func (c *ruleChecker) kindOf(e *expr, sc *kscope) (kindT, *fail) {
	all := func(want kindT, what string) *fail {
		for _, k := range e.kids {
			if f := c.wantKind(k, sc, want, what); f != nil {
				return f
			}
		}
		return nil
	}
	switch e.kind {
	case eNum:
		return kdInt, nil
	case eStr:
		return kdText, nil
	case eName:
		if sc.paramIdx != nil {
			if j, ok := sc.paramIdx[e.name]; ok {
				return sc.params[j], nil
			}
		}
		v := sc.vars[e.name]
		if v == nil {
			return 0, c.invalid(e.pos, "%s is not a binder name or a capture defined before", e.name)
		}
		if v.absent {
			return 0, c.invalid(e.pos, "the capture %s may be absent: use has(%s) or %s ?? default", e.name, e.name, e.name)
		}
		return v.kind, nil
	case eParen:
		return c.kindOf(e.kids[0], sc)
	case eNeg, eSum:
		return kdInt, all(kdInt, "arithmetic takes integers")
	case eTerm:
		if f := all(kdInt, "arithmetic takes integers"); f != nil {
			return 0, f
		}
		return kdInt, c.termLiterals(e)
	case eNot, eAnd, eOr:
		return kdCond, all(kdCond, "not, and and or take conditions")
	case eCmp:
		return kdCond, c.cmpKinds(e, sc)
	case eRange:
		k, f := c.kindOf(e.kids[0], sc)
		if f != nil {
			return 0, f
		}
		for _, end := range e.kids[1:] {
			switch {
			case k == kdInt:
				if f := c.wantKind(end, sc, kdInt, "the ends of in a..b are integers"); f != nil {
					return 0, f
				}
			case k.comparedOnly():
				if !end.isLit() {
					return 0, c.invalid(end.pos, "the ends of in a..b on a number of this type are number literals")
				}
				if f := c.floatLit(k, end); f != nil {
					return 0, f
				}
			default:
				return 0, c.invalid(e.pos, "in a..b takes an integer or a number")
			}
		}
		return kdCond, nil
	case eSet:
		k, f := c.kindOf(e.kids[0], sc)
		if f != nil {
			return 0, f
		}
		for _, l := range e.kids[1:] {
			switch {
			case k == kdText && l.kind == eStr, k == kdInt && l.kind == eNum:
			case k.comparedOnly() && l.kind == eNum:
				if f := c.floatLit(k, l); f != nil {
					return 0, f
				}
			default:
				return 0, c.invalid(l.pos, "the elements of a set are literals of the kind of what is in it")
			}
		}
		return kdCond, nil
	case eIf:
		if f := c.wantCond(e.kids[0], sc); f != nil {
			return 0, f
		}
		a, f := c.kindOf(e.kids[1], sc)
		if f != nil {
			return 0, f
		}
		b, f := c.kindOf(e.kids[2], sc)
		if f != nil {
			return 0, f
		}
		if a != b || a != kdInt && a != kdCond {
			return 0, c.invalid(e.pos, "the branches of if are two integers or two conditions")
		}
		return a, nil
	case eLen:
		if len(e.kids) != 1 {
			return 0, c.invalid(e.pos, "len takes one argument")
		}
		k, f := c.kindOf(e.kids[0], sc)
		if f != nil {
			return 0, f
		}
		if k != kdText && k != kdBytes {
			return 0, c.invalid(e.pos, "len takes a text or bytes")
		}
		return kdInt, nil
	case eHas:
		if len(e.kids) != 1 || e.kids[0].kind != eName {
			return 0, c.invalid(e.pos, "has takes a capture")
		}
		v := sc.vars[e.kids[0].name]
		if v == nil || !v.capture || sc.paramIdx != nil {
			return 0, c.invalid(e.pos, "has takes a capture")
		}
		return kdCond, nil
	case eDefault:
		v := sc.vars[e.name]
		if v == nil || !v.capture || sc.paramIdx != nil {
			return 0, c.invalid(e.pos, "?? takes a capture")
		}
		l := e.kids[0]
		if v.kind == kdInt && l.kind != eNum || v.kind == kdText && l.kind != eStr {
			return 0, c.invalid(l.pos, "the default after ?? is a literal of the capture's kind")
		}
		return v.kind, nil
	case eCall:
		fn := c.fns[e.name]
		if fn == nil {
			return 0, c.invalid(e.pos, "%s is not a function defined before", e.name)
		}
		if len(fn.def.params) != len(e.kids) {
			return 0, c.invalid(e.pos, "%s takes %d argument(s), found %d", e.name, len(fn.def.params), len(e.kids))
		}
		c.used[e.name] = true
		kinds := make([]kindT, len(e.kids))
		for i, a := range e.kids {
			k, f := c.kindOf(a, sc)
			if f != nil {
				return 0, f
			}
			kinds[i] = k
		}
		return c.callKind(fn, kinds, e.pos)
	}
	return 0, c.invalid(e.pos, "an expression of no kind")
}

// callKind is the kind of a call to fn with arguments of the kinds (§6.4).
// Its first call fixes its parameters' kinds and checks its body for kinds,
// once; every later call passes arguments of the same kinds.
func (c *ruleChecker) callKind(fn *fnInfo, kinds []kindT, pos int) (kindT, *fail) {
	if r, ok := c.kinds[fn.def.name]; ok {
		switch {
		case !slices.Equal(r.params, kinds):
			return 0, c.invalid(pos, "%s is called with arguments of other kinds than at its first call", fn.def.name)
		case r.fail != nil:
			return 0, c.invalid(pos, "%s", r.fail.msg)
		}
		return r.kind, nil
	}
	k, f := c.kindOf(fn.def.body, &kscope{paramIdx: fn.params, params: kinds})
	c.kinds[fn.def.name] = kindResult{kinds, k, f}
	if f != nil {
		return 0, c.invalid(pos, "in %s: %s", fn.def.name, f.msg)
	}
	return k, nil
}

// cmpKinds checks a comparison (§6.2, §6.6).
func (c *ruleChecker) cmpKinds(e *expr, sc *kscope) *fail {
	a, b := e.kids[0], e.kids[1]
	ka, f := c.kindOf(a, sc)
	if f != nil {
		return f
	}
	kb, f := c.kindOf(b, sc)
	if f != nil {
		return f
	}
	switch {
	case ka == kdInt && kb == kdInt:
		return nil
	case ka == kdText && kb == kdText:
		if e.op != "==" && e.op != "!=" {
			return c.invalid(e.pos, "texts compare with == and != only")
		}
		return nil
	case ka.comparedOnly() && kb == ka:
		return nil
	case ka.comparedOnly() && b.isLit():
		return c.floatLit(ka, b)
	case kb.comparedOnly() && a.isLit():
		return c.floatLit(kb, a)
	}
	return c.invalid(e.pos, "a comparison of two integers, two texts, two numbers of one type, or a number and a literal")
}

// floatLit checks that a float type holds a literal compared with it
// exactly (§6.6).
func (c *ruleChecker) floatLit(k kindT, l *expr) *fail {
	limit := uint64(0)
	switch k {
	case kdCFloat64:
		limit = 1 << 53
	case kdCFloat32:
		limit = 1 << 24
	default:
		return nil
	}
	v, err := strconv.ParseUint(l.num, 10, 64)
	if err != nil || v > limit {
		return c.invalid(l.pos, "a literal compared with a float is at most %d in magnitude, so the float holds it exactly", limit)
	}
	return nil
}

// ── intervals ────────────────────────────────────────────────

// ival is an interval of integers (§6.5).
type ival struct{ lo, hi int64 }

// interval checks that e and every integer expression in it fit 64 bits
// (§6.5), and returns e's interval if it is an integer.
func (c *ruleChecker) interval(e *expr, sc *kscope) (ival, bool, *fail) {
	over := func() (ival, bool, *fail) {
		return ival{}, false, c.invalid(e.pos, "an integer expression that may not fit 64 bits")
	}
	switch e.kind {
	case eNum:
		v, ok := e.litValue()
		if !ok {
			return over()
		}
		return ival{v, v}, true, nil
	case eStr, eHas:
		return ival{}, false, nil
	case eName:
		if sc.paramIdx != nil {
			if j, ok := sc.paramIdx[e.name]; ok {
				if sc.params[j] == kdInt {
					return sc.ivals[j], true, nil
				}
				return ival{}, false, nil
			}
		}
		v := sc.vars[e.name]
		if v != nil && v.kind == kdInt {
			return ival{v.lo, v.hi}, true, nil
		}
		return ival{}, false, nil
	case eParen:
		return c.interval(e.kids[0], sc)
	case eNeg:
		a, _, f := c.interval(e.kids[0], sc)
		if f != nil {
			return a, false, f
		}
		if a.lo == minInt64 {
			return over()
		}
		return ival{-a.hi, -a.lo}, true, nil
	case eSum, eTerm:
		acc, _, f := c.interval(e.kids[0], sc)
		if f != nil {
			return acc, false, f
		}
		for i, op := range e.ops {
			b, _, f := c.interval(e.kids[i+1], sc)
			if f != nil {
				return b, false, f
			}
			var ok bool
			switch op {
			case '+':
				acc, ok = addIval(acc, b)
			case '-':
				acc, ok = subIval(acc, b)
			case '*':
				acc, ok = mulIval(acc, b)
			case 'd':
				acc, ok = ival{floorDiv(acc.lo, b.lo), floorDiv(acc.hi, b.lo)}, true
			case 'm':
				acc, ok = ival{0, b.lo - 1}, true
			}
			if !ok {
				return over()
			}
		}
		return acc, true, nil
	case eLen:
		if _, _, f := c.interval(e.kids[0], sc); f != nil {
			return ival{}, false, f
		}
		return ival{0, 16777216}, true, nil
	case eDefault:
		v := sc.vars[e.name]
		l := e.kids[0]
		if v == nil || v.kind != kdInt {
			return ival{}, false, nil
		}
		d, ok := l.litValue()
		if !ok {
			return ival{}, false, c.invalid(l.pos, "an integer expression that may not fit 64 bits")
		}
		return ival{min(v.lo, d), max(v.hi, d)}, true, nil
	case eSet:
		_, _, f := c.interval(e.kids[0], sc)
		return ival{}, false, f
	case eIf:
		if _, _, f := c.interval(e.kids[0], sc); f != nil {
			return ival{}, false, f
		}
		a, isInt, f := c.interval(e.kids[1], sc)
		if f != nil {
			return a, false, f
		}
		b, _, f := c.interval(e.kids[2], sc)
		if f != nil {
			return b, false, f
		}
		return ival{min(a.lo, b.lo), max(a.hi, b.hi)}, isInt, nil
	case eCall:
		fn := c.fns[e.name]
		inner := &kscope{paramIdx: fn.params, params: make([]kindT, len(e.kids)), ivals: make([]ival, len(e.kids))}
		for i, a := range e.kids {
			v, isInt, f := c.interval(a, sc)
			if f != nil {
				return v, false, f
			}
			inner.ivals[i] = v
			inner.params[i] = kdText // anything but an integer
			if isInt {
				inner.params[i] = kdInt
			}
		}
		return c.interval(fn.def.body, inner)
	}
	// Conditions: their parts.
	for _, k := range e.kids {
		if _, _, f := c.interval(k, sc); f != nil {
			return ival{}, false, f
		}
	}
	return ival{}, false, nil
}

const minInt64 = -1 << 63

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
	if p/b != a || (a == -1 && b == minInt64) || (b == -1 && a == minInt64) {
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

// evalRanges evaluates the ranges of p's own integer captures (§5.4),
// which fit 64 bits and are not empty.
func (c *ruleChecker) evalRanges(p *pat) *fail {
	if p.integer() {
		var ends [2]int64
		for i, e := range []*expr{p.lo, p.up} {
			if _, _, f := c.interval(e, constScope); f != nil {
				return f
			}
			ends[i] = c.evalConst(e)
		}
		if ends[0] > ends[1] {
			return c.invalid(p.pos, "an empty range: %d is above %d", ends[0], ends[1])
		}
		c.ranges[p] = ends
	}
	for _, k := range p.kids {
		if f := c.evalRanges(k); f != nil {
			return f
		}
	}
	return nil
}

// evalConst evaluates a constant integer expression.
func (c *ruleChecker) evalConst(e *expr) int64 {
	x := c.compileExpr(e, nil, nil)
	return evalExpr(x, nil).i
}

// ── types ────────────────────────────────────────────────────

// clauseInfo is what the steps learn of a clause.
type clauseInfo struct {
	binds []bindSpec
	sc    *kscope         // the scope after all its conditions (captures included)
	caps  map[*cond]*pctx // the captures of each is
	stats map[*pat]pstats // the size of each is pattern
	autos map[*pat]*automaton
}

// bindSpec is a name a binder binds: its argument's path and kind.
type bindSpec struct {
	name   string
	path   []int
	kind   kindT
	lo, hi int64
}

func (c *ruleChecker) typeDef(d int) *fail {
	def := c.f.types[d]
	for _, other := range c.f.types[:d] {
		if other.name == def.name {
			return c.invalid(def.pos, "the type %s is defined twice", def.name)
		}
	}
	r := def.rule
	if r == nil {
		return nil
	}
	infos := make([]*clauseInfo, len(r.clauses))
	for i := range infos {
		infos[i] = &clauseInfo{caps: map[*cond]*pctx{}, stats: map[*pat]pstats{}, autos: map[*pat]*automaton{}}
	}
	steps := []func() *fail{
		func() *fail { return c.place(d, infos) },
		func() *fail { return c.typeKinds(r, infos) },
		func() *fail { return c.typeSize(r, infos) },
		func() *fail { return c.typeIntervals(r, infos) },
		func() *fail { return c.typePatterns(r, infos) },
		func() *fail { return c.typeExamples(d, r) },
	}
	for _, step := range steps {
		if f := step(); f != nil {
			return f
		}
	}
	c.rules[d] = c.compileRule(r, infos)
	return nil
}

// place is step 1 of a type with a rule (§8.2).
func (c *ruleChecker) place(d int, infos []*clauseInfo) *fail {
	def := c.f.types[d]
	r := def.rule
	t := def.ty
	switch {
	case t.kind != tyVariant || t.paren:
		return c.invalid(r.pos, "a rule stands only on a variant written directly as the type's definition")
	case len(def.params) > 0:
		return c.invalid(r.pos, "a rule can't stand on a type with parameters")
	case t.closed && len(t.cases) == 0 && len(t.spreads) == 0:
		return c.invalid(r.pos, "closed < > has no values for a rule to speak of")
	case len(r.clauses) == 0:
		return c.invalid(r.pos, "by without a clause")
	}
	if name, pos, ok := c.env.undefinedIn(d); ok {
		return c.invalid(pos, "the shape reaches %s, which the file doesn't define", name)
	}
	var ok, bad bool
	for _, ex := range r.examples {
		ok, bad = ok || ex.ok, bad || !ex.ok
	}
	if !ok || !bad {
		return c.invalid(r.pos, "a rule has at least one ok and one bad example")
	}
	vt := c.env.ruleVariant(d)
	if vt == nil {
		return c.invalid(r.pos, "the type's shape doesn't resolve")
	}
	written := map[string]bool{}
	for _, cs := range t.cases {
		written[cs.tag] = true
	}
	clauses := map[string]bool{}
	tagClause := false
	for i, cl := range r.clauses {
		if cl.tag {
			if tagClause {
				return c.invalid(cl.pos, "a type has at most one tag clause")
			}
			tagClause = true
			continue
		}
		b := cl.binder
		if !written[b.tag] {
			return c.invalid(b.pos, "%s is not a case written in the variant", b.tag)
		}
		if clauses[b.tag] {
			return c.invalid(b.pos, "a second clause for the case %s", b.tag)
		}
		clauses[b.tag] = true
		names := map[string]bool{}
		if f := c.fit(b, vt.caseOf(b.tag), nil, names, &infos[i].binds); f != nil {
			return f
		}
	}
	return nil
}

// caseArgs are the arguments of a case: a record case has one.
func caseArgs(ct *caseType) []*typ {
	switch ct.payload {
	case payloadNone:
		return nil
	case payloadRecord:
		return []*typ{{kind: kRecord, rec: ct.rec}}
	case payloadNamed:
		return []*typ{ct.named}
	}
	return ct.items
}

// fit checks that binder b fits case ct (§4.2), and notes the names it binds.
func (c *ruleChecker) fit(b *binder, ct *caseType, path []int, names map[string]bool, out *[]bindSpec) *fail {
	args := caseArgs(ct)
	if len(b.subs) != len(args) {
		return c.invalid(b.pos, "%s has %d argument(s), and the binder %d", b.tag, len(args), len(b.subs))
	}
	for i, s := range b.subs {
		at := append(append([]int(nil), path...), i)
		switch {
		case s.skip:
		case s.nested != nil:
			inner := c.env.oneCase(args[i])
			if inner == nil || inner.tag != s.nested.tag {
				return c.invalid(s.pos, "a nested binder stands for a type defined as a closed variant with one case, %s", s.nested.tag)
			}
			if f := c.fit(s.nested, inner, at, names, out); f != nil {
				return f
			}
		default:
			k, lo, hi, ok := scalarKind(args[i])
			if !ok {
				return c.invalid(s.pos, "%s names an argument that is no String, Bytes or number: skip it with _", s.name)
			}
			if names[s.name] {
				return c.invalid(s.pos, "the binder binds %s twice", s.name)
			}
			names[s.name] = true
			*out = append(*out, bindSpec{name: s.name, path: at, kind: k, lo: lo, hi: hi})
		}
	}
	return nil
}

// scalarKind is the kind of an argument whose type is written as String,
// Bytes or a number type of the prelude, and an integer's range.
func scalarKind(t *typ) (k kindT, lo, hi int64, ok bool) {
	switch t.kind {
	case kString:
		return kdText, 0, 0, true
	case kBytes:
		return kdBytes, 0, 0, true
	case kInt8, kInt16, kInt32, kInt64:
		bits := ranges[t.kind].bits
		return kdInt, -1 << (bits - 1), 1<<(bits-1) - 1, true
	case kUInt8, kUInt16, kUInt32:
		return kdInt, 0, 1<<ranges[t.kind].bits - 1, true
	case kInt:
		return kdCInt, 0, 0, true
	case kUInt64:
		return kdCUInt64, 0, 0, true
	case kDecimal:
		return kdCDecimal, 0, 0, true
	case kFloat32:
		return kdCFloat32, 0, 0, true
	case kFloat64:
		return kdCFloat64, 0, 0, true
	}
	return 0, 0, 0, false
}

// typeKinds is step 2 of a type with a rule.
func (c *ruleChecker) typeKinds(r *ruleSpec, infos []*clauseInfo) *fail {
	// The by's characters first, then the clauses in source order (§4.1).
	if f := c.textChars(&r.by, r.pos); f != nil {
		return f
	}
	for i, cl := range r.clauses {
		info := infos[i]
		if cl.tag {
			x := &pctx{bound: map[string]bool{}}
			if _, f := c.scopePat(cl.pat, x, false, false); f != nil {
				return f
			}
			if f := c.textChars(cl.other, cl.pos); f != nil {
				return f
			}
			continue
		}
		vars := map[string]*kvar{}
		taken := map[string]bool{}
		for _, b := range info.binds {
			vars[b.name] = &kvar{kind: b.kind, lo: b.lo, hi: b.hi, float: b.kind == kdCFloat32 || b.kind == kdCFloat64}
			taken[b.name] = true
		}
		sc := &kscope{vars: vars}
		for _, cd := range cl.conds {
			if cd.subject == "" {
				if f := c.wantCond(cd.expr, sc); f != nil {
					return f
				}
				if f := c.textChars(cd.other, cd.pos); f != nil {
					return f
				}
				continue
			}
			v := sc.vars[cd.subject]
			if v == nil || v.capture || v.kind != kdText {
				return c.invalid(cd.pos, "is stands on a binder name of a String")
			}
			x := &pctx{taken: taken, bound: map[string]bool{}}
			if _, f := c.scopePat(cd.pat, x, false, false); f != nil {
				return f
			}
			if f := c.textChars(cd.other, cd.pos); f != nil {
				return f
			}
			info.caps[cd] = x
			sc = c.capScope(sc.vars, x.caps)
			for _, cp := range x.caps {
				taken[cp.name] = true
			}
		}
		info.sc = sc
	}
	return nil
}

// typeSize is step 3 of a type with a rule.
func (c *ruleChecker) typeSize(r *ruleSpec, infos []*clauseInfo) *fail {
	// The by's length first (§4.1).
	if f := c.textLen(&r.by, r.pos); f != nil {
		return f
	}
	for i, cl := range r.clauses {
		info := infos[i]
		if cl.tag {
			st, f := c.patStats(cl.pat)
			if f != nil {
				return f
			}
			if f := c.patLimits(st, cl.pat.pos); f != nil {
				return f
			}
			if f := c.addCost(st, cl.pat.pos); f != nil {
				return f
			}
			if f := c.textLen(cl.other, cl.pos); f != nil {
				return f
			}
			info.stats[cl.pat] = st
			continue
		}
		if binderDepth(cl.binder) > maxRuleNesting {
			return c.tooLarge(cl.binder.pos, "binder nested deeper than %d levels", maxRuleNesting)
		}
		total := int64(0)
		isCount := 0
		for _, cd := range cl.conds {
			if cd.subject == "" {
				nodes, f := c.condLimits(cd.expr)
				if f != nil {
					return f
				}
				if f := c.textLen(cd.other, cd.pos); f != nil {
					return f
				}
				total = sadd(total, nodes)
				continue
			}
			isCount++
			if isCount > maxIsPerClause {
				return c.tooLarge(cd.pos, "more than %d 'is' conditions in one clause", maxIsPerClause)
			}
			st, f := c.patStats(cd.pat)
			if f != nil {
				return f
			}
			if f := c.patLimits(st, cd.pat.pos); f != nil {
				return f
			}
			if f := c.addCost(st, cd.pat.pos); f != nil {
				return f
			}
			if f := c.textLen(cd.other, cd.pos); f != nil {
				return f
			}
			info.stats[cd.pat] = st
			total = sadd(total, st.condNodes)
		}
		if total > maxConditionNodes {
			return c.tooLarge(cl.pos, "a clause's conditions of more than %d nodes", maxConditionNodes)
		}
	}
	oks, bads := 0, 0
	for _, ex := range r.examples {
		if ex.ok {
			oks++
		} else {
			bads++
		}
		if oks > maxExamples || bads > maxExamples {
			return c.tooLarge(ex.pos, "more than %d examples of one kind", maxExamples)
		}
	}
	return nil
}

// typeIntervals is step 4 of a type with a rule.
func (c *ruleChecker) typeIntervals(r *ruleSpec, infos []*clauseInfo) *fail {
	for i, cl := range r.clauses {
		info := infos[i]
		if cl.tag {
			if f := c.evalRanges(cl.pat); f != nil {
				return f
			}
			continue
		}
		vars := map[string]*kvar{}
		for _, b := range info.binds {
			vars[b.name] = &kvar{kind: b.kind, lo: b.lo, hi: b.hi}
		}
		sc := &kscope{vars: vars}
		for _, cd := range cl.conds {
			if cd.subject == "" {
				if _, _, f := c.interval(cd.expr, sc); f != nil {
					return f
				}
				continue
			}
			if f := c.evalRanges(cd.pat); f != nil {
				return f
			}
			sc = c.capScope(sc.vars, info.caps[cd].caps)
		}
		info.sc = sc
	}
	return nil
}

// typePatterns is step 5 of a type with a rule: ambiguity, and a tag
// clause's pattern accepts only tags.
func (c *ruleChecker) typePatterns(r *ruleSpec, infos []*clauseInfo) *fail {
	for i, cl := range r.clauses {
		info := infos[i]
		if cl.tag {
			a, f := c.automaton(cl.pat, nil)
			if f != nil {
				return f
			}
			if !a.onlyTags() {
				return c.invalid(cl.pat.pos, "a tag clause's pattern accepts only tags, [A-Z][A-Za-z0-9_]*, and not the empty text")
			}
			info.autos[cl.pat] = a
			continue
		}
		for _, cd := range cl.conds {
			if cd.subject == "" {
				continue
			}
			a, f := c.automaton(cd.pat, nil)
			if f != nil {
				return f
			}
			info.autos[cd.pat] = a
		}
	}
	return nil
}

// typeExamples is step 6 of a type with a rule: each example is a value of
// the type's shape (§4.4); they are not run.
func (c *ruleChecker) typeExamples(d int, r *ruleSpec) *fail {
	for _, ex := range r.examples {
		if err := c.env.fitsShape(d, ex.value); err != nil {
			return c.invalid(ex.pos, "the example is no value of the type: %s", messageOf(err))
		}
	}
	return nil
}
