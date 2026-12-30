package schema

import (
	"math"
	"slices"
	"unicode/utf8"

	haus "github.com/betalyra/haus-fmt/go"
)

// Loading a schema file's rules (spec/rules.md §8): its definitions in
// source order, each through its steps in order (place, scope and kinds,
// size, intervals, patterns, examples), the first error reported; then the
// functions no definition calls. What a definition costs is paid before the
// work it stands for, and what a rule takes to check is counted once, here:
// its certificate.

// The limits of a clause (§7.1).
const (
	maxTagOperations  = 32
	maxCaseOperations = 96
	maxSteps          = 64
)

// ruleEnv is what checking a file's rules needs of its types, once they are
// made.
type ruleEnv interface {
	// ruleVariant is the variant type d of the file defines, its spreads
	// resolved, or nil if it didn't resolve.
	ruleVariant(d int) *variantType
	// oneCase is the case of t, a named type defined directly as a closed
	// variant with exactly one case (§4.2), and the number of its
	// definition; or nil.
	oneCase(t *typ) (ct *caseType, def int32)
	// undefined is a type name that type d's shape reaches and no file
	// defines, or a parameter its definition doesn't have, and where it is.
	undefined(d int) (name string, pos int, found bool)
	// paid is the entries paid for type d of the file so far.
	paid(d int) int64
	// fitsShape decodes v with type d's shape, no rule applied (§4.4).
	fitsShape(d int, v haus.Value) error
}

// ruleChecker checks and compiles the rules of one file.
type ruleChecker struct {
	u        int // the file's unit, for errors
	f        *file
	env      ruleEnv
	budget   *loadBudget
	standard bool            // the file is a standard module, whose cost doesn't count
	names    map[string]bool // the character sets, patterns and functions defined so far
	types    map[string]bool // and the types

	charSets map[string]charSet
	singles  map[rng]charSet
	pats     map[string]*patInfo
	fns      map[string]int32
	fnList   []fnInfo
	lits     literals
	sets     []ruleSet
	setOf    map[string]int32
	lookups  map[lookupKey]*lookupSet

	// laterFail is the first error found of the step of intervals (§8.2,
	// step 4) while the steps before it are under way.
	laterFail *fail

	rules map[int]*typeRule
	certs []*certificate
	uses  []patternUse // the definitions of named patterns

	kindList  []kindT
	valueList []int32
}

func newRuleChecker(u int, f *file, env ruleEnv, budget *loadBudget, standard bool) *ruleChecker {
	return &ruleChecker{u: u, f: f, env: env, budget: budget, standard: standard, names: map[string]bool{}, types: map[string]bool{},
		charSets: map[string]charSet{}, singles: map[rng]charSet{}, pats: map[string]*patInfo{}, fns: map[string]int32{},
		setOf: map[string]int32{}, lookups: map[lookupKey]*lookupSet{}, rules: map[int]*typeRule{}}
}

// hasRules reports whether a file has anything of the rule language.
func hasRules(f *file) bool {
	return len(f.fns)+len(f.pats)+len(f.charsets) > 0 || slices.ContainsFunc(f.types, func(d *typeDef) bool { return d.rule != nil })
}

func (c *ruleChecker) invalid(pos int, format string, args ...any) *fail {
	return failIn(c.u, pos, haus.CodeRuleInvalid, format, args...)
}

func (c *ruleChecker) tooLarge(pos int, format string, args ...any) *fail {
	return failIn(c.u, pos, haus.CodeRuleTooLarge, format, args...)
}

// turn says that what is paid from here on is for the definition name, for
// which so many entries are paid already.
func (c *ruleChecker) turn(name string, entries int64) {
	if !c.standard {
		c.budget.turn(c.u, name, entries)
	}
}

// pay pays entries and pairs for what is at pos, before it is made.
func (c *ruleChecker) pay(pos int, entries, pairs int64) *fail {
	if c.budget.pay(c.standard, entries, pairs) {
		return nil
	}
	return failIn(c.u, pos, haus.CodeSchemaTooLarge, "%s", c.budget.tooCostly())
}

// entries is how many entries the file's budget paid so far.
func (c *ruleChecker) entries() int64 { return c.budget.of(c.standard).entries }

// step counts n steps of loading what is at pos.
func (c *ruleChecker) step(pos, n int) *fail {
	if c.budget.step(n) {
		return nil
	}
	return c.budget.exceeded(c.u, pos)
}

func (c *ruleChecker) later(pos int, format string, args ...any) {
	if c.laterFail == nil {
		c.laterFail = c.invalid(pos, format, args...)
	}
}

// run checks the file's definitions and compiles its rules (§8.1).
func (c *ruleChecker) run() *fail {
	for _, td := range c.f.order {
		c.laterFail = nil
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
	for i := range c.fnList {
		if fn := &c.fnList[i]; !fn.called {
			return c.invalid(fn.pos, "the function %s is never called", quote(fn.name))
		}
	}
	return nil
}

// define is the first step of a character set, pattern or function: its name
// not defined before (§3.1).
func (c *ruleChecker) define(name string, pos int) *fail {
	if c.names[name] {
		return c.invalid(pos, "%s is defined twice (character sets, patterns and functions share one namespace)", quote(name))
	}
	c.names[name] = true
	return nil
}

// textFits checks a text, by or otherwise (§4.1): its characters, or with
// length its length, in a later step.
func (c *ruleChecker) textFits(text *string, pos int, length bool) *fail {
	if text == nil {
		return nil
	}
	if length {
		if len(*text) > maxText && utf8.RuneCountInString(*text) > maxText {
			return c.tooLarge(pos, "a text (by, otherwise) has more than %d characters", maxText)
		}
		return nil
	}
	if saysNothing(*text) {
		return c.invalid(pos, "a text (by, otherwise) holds no character other than a space")
	}
	if r, ok := unshowable(*text); ok {
		return c.invalid(pos, "a text (by, otherwise) holds U+%04X: %s", r, notShown)
	}
	return nil
}

// ── character sets ───────────────────────────────────────────

func (c *ruleChecker) charsDef(d *charsDef) *fail {
	c.turn(d.name, 0)
	if f := c.define(d.name, d.pos); f != nil {
		return f
	}
	var ranges []rng
	for _, it := range d.items {
		var item charSet
		switch {
		case it.name != "":
			s, ok := c.charSetOf(it.name)
			if !ok {
				return c.invalid(it.pos, "%s is not a character set defined before", quote(it.name))
			}
			item = s
		case it.isRange:
			lo, hi, f := c.charRange(it.lo, it.hi, it.pos)
			if f != nil {
				return f
			}
			item = charSet{{lo, hi}}
		default:
			r, ok := oneChar(it.lo)
			if !ok {
				return c.invalid(it.pos, "an item of a character set is one character, a range or a character set")
			}
			item = charSet{{r, r}}
		}
		if f := c.pay(d.pos, int64(len(item)), 0); f != nil {
			return f
		}
		if f := c.step(d.pos, 1+len(item)); f != nil {
			return f
		}
		ranges = append(ranges, item...)
	}
	c.charSets[d.name] = newCharSet(ranges)
	return nil
}

// charSetOf is the built-in or defined character set name.
func (c *ruleChecker) charSetOf(name string) (charSet, bool) {
	if s, ok := builtinCharSets[name]; ok {
		return s, true
	}
	s, ok := c.charSets[name]
	return s, ok
}

// single is the set of one range, one for each.
func (c *ruleChecker) single(r rng) charSet {
	s, ok := c.singles[r]
	if !ok {
		s = charSet{r}
		c.singles[r] = s
	}
	return s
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

func (c *ruleChecker) fnDef(d *fnDef) *fail {
	if f := c.define(d.name, d.pos); f != nil {
		return f
	}
	s := &scope{params: make(map[string]int32, len(d.params))}
	for i, p := range d.params {
		if _, twice := s.params[p.name]; twice {
			return c.invalid(p.pos, "the parameter %s is written twice", quote(p.name))
		}
		s.params[p.name] = int32(i)
	}
	body, f := c.flatten(d.body, s)
	if f != nil {
		return f
	}
	c.fns[d.name] = int32(len(c.fnList))
	c.fnList = append(c.fnList, fnInfo{name: d.name, pos: d.pos, params: len(d.params), body: body})
	return nil
}

// ── conditions ───────────────────────────────────────────────

// condition is a condition of a clause or a named pattern, its names
// resolved.
type condition struct {
	expr  *flat
	other *string
	pos   int
	// Or `s is p`:
	subject int32 // the binder name s
	pat     *pat
	sum     patSum
	caps    captures
}

// expression checks an expression condition: its names, its kinds, and the
// characters of its text.
func (c *ruleChecker) expression(cd *cond, s *scope) (condition, *fail) {
	e, f := c.flatten(cd.expr, s)
	if f != nil {
		return condition{}, f
	}
	k, f := c.kindOf(e, s.vars)
	if f == nil && k != kdCond {
		f = c.invalid(cd.pos, "a condition is a comparison, in, has, not, and or or")
	}
	if f == nil {
		f = c.textFits(cd.other, cd.pos, false)
	}
	return condition{expr: e, other: cd.other, pos: cd.pos}, f
}

// addCaptures puts the captures of a pattern in scope.
func (s *scope) addCaptures(caps []*capInfo) {
	for _, cp := range caps {
		k := kdText
		if cp.integer {
			k = kdInt
		}
		s.add(variable{name: cp.name, kind: k, capture: true, absent: cp.absent})
	}
}

// lenBounds are the bounds that conditions written exactly `len(name) <= n`
// give (§9.2), the smallest by name.
func lenBounds(conds []*cond) map[string]int64 {
	var out map[string]int64
	for _, cd := range conds {
		e := cd.expr
		if e == nil || e.kind != eCmp || e.op != "<=" {
			continue
		}
		l, n := e.kids[0], e.kids[1]
		if l.kind != eLen || len(l.kids) != 1 || l.kids[0].kind != eName || n.kind != eNum || n.neg {
			continue
		}
		name, bound := l.kids[0].name, saturated(n.num)
		if out == nil {
			out = map[string]int64{}
		}
		if before, ok := out[name]; !ok || bound < before {
			out[name] = bound
		}
	}
	return out
}

// boundOf is the bound of a pattern whose own is own: if it is a capture as
// a whole, that of a condition on its length too.
func boundOf(p *pat, own int64, bounds map[string]int64) int64 {
	if p.kind == pCapture {
		if n, ok := bounds[p.name]; ok {
			return minBound(own, n)
		}
	}
	return own
}

// ranges pays for the ranges of a pattern's own integer captures, and works
// them out (§5.4).
func (c *ruleChecker) ranges(caps []*capInfo) *fail {
	for _, cp := range caps {
		if !cp.integer {
			continue
		}
		var ends [2]int64
		for i, e := range cp.ends {
			if f := c.pay(cp.pos, e.size, 0); f != nil {
				return f
			}
			b := c.newBuilder()
			v, f := b.compile(e, nil)
			if f != nil {
				return f
			}
			b.checkInt(v, cp.pos)
			ends[i] = b.values[v].result
		}
		if ends[0] > ends[1] {
			c.later(cp.pos, "an empty range: %d is above %d", ends[0], ends[1])
		}
		cp.lo, cp.hi = ends[0], ends[1]
	}
	return nil
}

// ── named patterns ───────────────────────────────────────────

// patInfo is a named pattern, summed up where it is defined.
type patInfo struct {
	name      string
	sum       patSum // as a reference counts it
	caps      []*capInfo
	conds     []condition
	expansion *expansion
}

func (c *ruleChecker) patDef(d *patDef) *fail {
	c.turn(d.name, 0)
	if f := c.define(d.name, d.pos); f != nil {
		return f
	}
	np := &patInfo{name: d.name}
	// 2. Scope and kinds.
	x := captures{taken: map[string]bool{}}
	sum, f := c.sumPattern(d.body, &x, false, false)
	if f != nil {
		return f
	}
	np.caps = x.list
	s := &scope{}
	s.addCaptures(x.list)
	for _, cd := range d.conds {
		if cd.subject != "" {
			return c.invalid(cd.pos, "a named pattern's conditions are expressions: an is has no place there")
		}
		e, f := c.expression(cd, s)
		if f != nil {
			return f
		}
		np.conds = append(np.conds, e)
	}
	// 3. Size, as if the pattern were used alone.
	if x.tooLarge != nil {
		return x.tooLarge
	}
	for _, cd := range d.conds {
		if f := c.textFits(cd.other, cd.pos, true); f != nil {
			return f
		}
	}
	if f := c.pay(d.pos, sum.nodes, sum.pairs()); f != nil {
		return f
	}
	before := c.entries()
	if f := c.pay(d.pos, sum.entries, 0); f != nil {
		return f
	}
	if f := c.ranges(x.list); f != nil {
		return f
	}
	b := c.newBuilder()
	vars := make([]int32, len(x.list))
	for i, cp := range x.list {
		vars[i] = b.add(captureValue(cp, 0))
	}
	for i := range np.conds {
		if f := c.pay(d.pos, np.conds[i].expr.size, 0); f != nil {
			return f
		}
		if _, f := b.compile(np.conds[i].expr, vars); f != nil {
			return f
		}
	}
	use := patternUse{of: d.name, nodes: sum.nodes, positions: sum.positions, runs: sum.runs}
	sum.entries = c.entries() - before
	sum.bound = boundOf(d.body, sum.bound, lenBounds(d.conds))
	if len(d.conds) > 0 {
		sum.tagged = true
		sum.operations = sadd(sum.operations, 1)
	}
	np.sum = sum
	// 4. Intervals.
	if c.laterFail != nil {
		return c.laterFail
	}
	// 5. Ambiguity.
	np.expansion = &expansion{}
	np.expansion.root = c.expand(np.expansion, d.body)
	if f := c.budget.exceeded(c.u, d.body.pos); f != nil {
		return f
	}
	_, width, f := c.automaton(np.expansion, d.body.pos)
	if f != nil {
		return f
	}
	use.width = width
	c.uses = append(c.uses, use)
	c.pats[d.name] = np
	return nil
}

// captureValue is a capture as an operand; owner is the argument it reads.
func captureValue(cp *capInfo, owner int32) value {
	if cp.integer {
		return value{from: fromCapture, kind: kdInt, owner: owner, iv: ival{cp.lo, cp.hi}}
	}
	return value{from: fromCapture, kind: kdText, owner: owner}
}

// automaton builds the automaton of an expansion, and checks that no text
// has two readings.
func (c *ruleChecker) automaton(x *expansion, pos int) (*automaton, int64, *fail) {
	if !x.ambiguous {
		a := x.build(c.budget)
		width, ambiguous := a.width(x.sets, c.budget)
		if f := c.budget.exceeded(c.u, pos); f != nil {
			return nil, 0, f
		}
		if !ambiguous {
			return a, width, nil
		}
	}
	return nil, 0, c.invalid(pos, "an ambiguous pattern: some text has two readings")
}

// ── types ────────────────────────────────────────────────────

// binderNest is a nested binder of a clause: where it is (the argument arg
// of the nest in−1, or of the value itself for 0), and the definition of the
// type it stands for.
type binderNest struct {
	in, arg int32
	def     int32
}

// binderName is a name a binder binds: where, and the kind of its argument.
type binderName struct {
	name    string
	in, arg int32
	kind    kindT
	iv      ival
}

// clauseCheck is what the steps learn of a clause. A tag clause has one
// condition, the is on the tag.
type clauseCheck struct {
	src    *clause
	of     string // its type
	nests  []binderNest
	names  []binderName
	scope  *scope
	conds  []condition
	b      *opBuilder
	vars   []int32 // the values of the names in scope
	parts  []condParts
	ops    int64
	steps  []int64 // by name, or of the tag
	widths []int64
}

// what is the clause, for a message.
func (cl *clauseCheck) what() string {
	if cl.src.tag {
		return "the tag clause of " + quote(cl.of)
	}
	return "the clause of " + quote(cl.src.binder.tag)
}

// tooManyStepsIn is the error of clauses that take so many steps for each
// character of what they read (§7.5).
func tooManyStepsIn(u, pos int, takes string, steps int64, of string) *fail {
	return failIn(u, pos, haus.CodeRuleTooLarge, "%s %d steps for each character of %s, at most %d (rules.md §7.5)",
		takes, steps, of, maxSteps)
}

// condParts is a compiled condition before its operations have slots: the
// operations made for it are among values[from:to].
type condParts struct {
	from, to int32
	result   int32
	// An is:
	expansion *expansion
	auto      *automaton
	tags      []int32 // the value of each capture; of a use, -1
	uses      [][]condParts
}

func (c *ruleChecker) typeDef(d int) *fail {
	def := c.f.types[d]
	if c.types[def.name] {
		return c.invalid(def.pos, "the type %s is defined twice", quote(def.name))
	}
	c.types[def.name] = true
	r := def.rule
	if r == nil {
		return nil
	}
	c.turn(def.name, c.env.paid(d))
	clauses := make([]*clauseCheck, len(r.clauses))
	for i, cl := range r.clauses {
		clauses[i] = &clauseCheck{src: cl, of: def.name, scope: &scope{}}
	}
	// 1. Place.
	if f := c.place(d, clauses); f != nil {
		return f
	}
	// 2. Scope and kinds.
	if f := c.textFits(&r.by, r.pos, false); f != nil {
		return f
	}
	for _, cl := range clauses {
		if f := c.clauseKinds(cl); f != nil {
			return f
		}
	}
	// 3. Size.
	if f := c.textFits(&r.by, r.pos, true); f != nil {
		return f
	}
	for _, cl := range clauses {
		if f := c.clauseSize(cl); f != nil {
			return f
		}
	}
	// 4. Intervals.
	if c.laterFail != nil {
		return c.laterFail
	}
	// 5. Patterns.
	for _, cl := range clauses {
		if f := c.clausePatterns(cl); f != nil {
			return f
		}
	}
	// 6. Steps for each character.
	for _, cl := range clauses {
		if f := c.clauseSteps(cl); f != nil {
			return f
		}
	}
	// 7. Examples: they are not run.
	if f := c.step(r.pos, len(r.examples)); f != nil {
		return f
	}
	for _, ex := range r.examples {
		if err := c.env.fitsShape(d, ex.value); err != nil {
			return c.invalid(ex.pos, "the example is no value of the type: %s", messageOf(err))
		}
	}
	for _, cl := range clauses { // whose values are gone through to give them their slots
		if f := c.step(cl.src.pos, len(cl.b.values)+len(cl.conds)+len(cl.names)); f != nil {
			return f
		}
	}
	c.rules[d] = c.compileRule(clauses)
	if f := c.budget.exceeded(c.u, r.pos); f != nil {
		return f
	}
	c.certs = append(c.certs, certify(d, clauses))
	return nil
}

// place is step 1 of a type with a rule (§8.2).
func (c *ruleChecker) place(d int, clauses []*clauseCheck) *fail {
	def := c.f.types[d]
	r := def.rule
	t := def.ty
	switch {
	case t.kind != tyVariant || t.paren:
		return c.invalid(r.pos, "a rule stands only on a variant written directly as the type's definition; put it on a type of its own, such as `type Email = closed < Email String >`")
	case len(def.params) > 0:
		return c.invalid(r.pos, "a rule can't stand on a type with parameters")
	case t.closed && len(t.cases) == 0 && len(t.spreads) == 0:
		return c.invalid(r.pos, "closed < > has no values for a rule to speak of")
	case len(r.clauses) == 0:
		return c.invalid(r.pos, "by without a clause")
	}
	if name, pos, ok := c.env.undefined(d); ok {
		return c.invalid(pos, "the shape reaches %s, which the file doesn't define", quote(name))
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
	if f := c.step(r.pos, len(t.cases)+len(clauses)); f != nil {
		return f
	}
	written := make(map[string]bool, len(t.cases)) // false once it has a clause
	for _, cs := range t.cases {
		written[cs.tag] = true
	}
	tagged := slices.ContainsFunc(clauses, func(cl *clauseCheck) bool { return cl.src.tag })
	tagClause := false
	for _, cl := range clauses {
		if cl.src.tag {
			if tagClause {
				return c.invalid(cl.src.pos, "a type has at most one tag clause")
			}
			tagClause = true
			continue
		}
		b := cl.src.binder
		free, ok := written[b.tag]
		if !ok {
			return c.invalid(b.pos, "%s is not a case written in the variant", quote(b.tag))
		}
		if !free {
			return c.invalid(b.pos, "a second clause for the case %s", quote(b.tag))
		}
		written[b.tag] = false
		ct := vt.caseOf(b.tag)
		if tagged && ct.payload != payloadNone {
			return c.invalid(b.pos, "%s has a payload, which the tag clause rejects: its clause is never reached", quote(b.tag))
		}
		cl.scope.byName = map[string]int32{}
		if f := c.fit(cl, b, ct, 0); f != nil {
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

// fit checks that the binder b, the nest in−1 of its clause, fits the case
// ct (§4.2), and notes what it binds. It recurses only as deep as binders
// nest (§7.6).
func (c *ruleChecker) fit(cl *clauseCheck, b *binder, ct *caseType, in int32) *fail {
	args := caseArgs(ct)
	if len(b.subs) != len(args) {
		return c.invalid(b.pos, "%s has %d argument(s), and the binder %d", quote(b.tag), len(args), len(b.subs))
	}
	for i, s := range b.subs {
		switch {
		case s.skip:
		case s.nested != nil:
			inner, def := c.env.oneCase(args[i])
			if inner == nil || inner.tag != s.nested.tag {
				return c.invalid(s.pos, "a nested binder stands for a type defined as a closed variant with one case, %s", quote(s.nested.tag))
			}
			cl.nests = append(cl.nests, binderNest{in, int32(i), def})
			if f := c.fit(cl, s.nested, inner, int32(len(cl.nests))); f != nil {
				return f
			}
		default:
			k, iv, ok := scalarKind(args[i])
			if !ok {
				return c.invalid(s.pos, "%s names an argument that is no String, Bytes, number, Array or Map: skip it with _", quote(s.name))
			}
			if _, twice := cl.scope.byName[s.name]; twice {
				return c.invalid(s.pos, "the binder binds %s twice", quote(s.name))
			}
			cl.scope.add(variable{name: s.name, kind: k})
			cl.names = append(cl.names, binderName{name: s.name, in: in, arg: int32(i), kind: k, iv: iv})
		}
	}
	return nil
}

// scalarKind is the kind of an argument whose type is written as String,
// Bytes, a number type of the prelude, an Array or a Map, and an integer's
// range.
func scalarKind(t *typ) (k kindT, iv ival, ok bool) {
	switch t.kind {
	case kString:
		return kdText, iv, true
	case kBytes:
		return kdBytes, iv, true
	case kArray, kMap:
		return kdCollection, iv, true
	case kInt8, kInt16, kInt32, kInt64:
		bits := ranges[t.kind].bits
		return kdInt, ival{-1 << (bits - 1), 1<<(bits-1) - 1}, true
	case kUInt8, kUInt16, kUInt32:
		return kdInt, ival{0, 1<<ranges[t.kind].bits - 1}, true
	case kInt:
		return kdCInt, iv, true
	case kUInt64:
		return kdCUInt64, iv, true
	case kDecimal:
		return kdCDecimal, iv, true
	case kFloat32:
		return kdCFloat32, iv, true
	case kFloat64:
		return kdCFloat64, iv, true
	}
	return 0, iv, false
}

// clauseKinds is step 2 of a clause.
func (c *ruleChecker) clauseKinds(cl *clauseCheck) *fail {
	taken := map[string]bool{}
	is := func(p *pat, subject int32, other *string, pos int) *fail {
		x := condition{subject: subject, pat: p, other: other, pos: pos, caps: captures{taken: taken}}
		var f *fail
		if x.sum, f = c.sumPattern(p, &x.caps, false, false); f != nil {
			return f
		}
		if f := c.textFits(other, pos, false); f != nil {
			return f
		}
		cl.scope.addCaptures(x.caps.list)
		cl.conds = append(cl.conds, x)
		return nil
	}
	if cl.src.tag {
		cl.names = []binderName{{kind: kdText}}
		return is(cl.src.pat, 0, cl.src.other, cl.src.pos)
	}
	for _, n := range cl.names {
		taken[n.name] = true
	}
	for _, cd := range cl.src.conds {
		if cd.subject == "" {
			x, f := c.expression(cd, cl.scope)
			if f != nil {
				return f
			}
			cl.conds = append(cl.conds, x)
			continue
		}
		v, ok := cl.scope.byName[cd.subject]
		if !ok || cl.scope.vars[v].capture || cl.scope.vars[v].kind != kdText {
			return c.invalid(cd.pos, "is stands on a binder name of a String")
		}
		if f := is(cd.pat, v, cd.other, cd.pos); f != nil {
			return f
		}
	}
	return nil
}

// clauseSize is step 3 of a clause: what it costs, and its operations,
// compiled. The error of an interval is kept for step 4.
func (c *ruleChecker) clauseSize(cl *clauseCheck) *fail {
	limit := int64(maxCaseOperations)
	if cl.src.tag {
		limit = maxTagOperations
	}
	cl.ops = int64(len(cl.nests))
	b := c.newBuilder()
	cl.b = b
	for i, n := range cl.names {
		cl.vars = append(cl.vars, b.add(value{from: fromBinder, kind: n.kind, owner: int32(i), iv: n.iv}))
	}
	var results []int32
	for i := range cl.conds {
		x := &cl.conds[i]
		if x.caps.tooLarge != nil {
			return x.caps.tooLarge
		}
		if f := c.textFits(x.other, x.pos, true); f != nil {
			return f
		}
		if x.pat == nil {
			if f := c.pay(x.pos, x.expr.size, 0); f != nil {
				return f
			}
			from := int32(len(b.values))
			v, f := b.compile(x.expr, cl.vars)
			if f != nil {
				return f
			}
			for _, n := range x.expr.names {
				if cl.scope.vars[n].kind.float() {
					b.values[cl.vars[n]].used = true
					cl.ops++
				}
			}
			cl.parts = append(cl.parts, condParts{from: from, to: int32(len(b.values)), result: v})
			results = append(results, v)
			continue
		}
		// The is itself, and the captures and uses in it.
		if cl.ops = sadd(cl.ops, sadd(1, x.sum.operations)); cl.ops > limit {
			return c.tooLarge(cl.src.pos, "%s takes more than %d operations for one value (rules.md §7.4)", cl.what(), limit)
		}
		p, f := c.compileIs(cl, x)
		if f != nil {
			return f
		}
		for _, use := range p.uses {
			for _, cd := range use {
				results = append(results, cd.result)
			}
		}
		cl.parts = append(cl.parts, p)
	}
	b.need(results)
	for i := range b.values {
		if v := &b.values[i]; v.from == fromOp && v.used {
			cl.ops = sadd(cl.ops, b.count(v))
		}
	}
	if cl.ops > limit {
		return c.tooLarge(cl.src.pos, "%s takes %d operations for one value, at most %d (rules.md §7.4)", cl.what(), cl.ops, limit)
	}
	return nil
}

// compileIs pays for an is, expands its pattern, and compiles the conditions
// of the named patterns it uses, each use with operands of its own.
func (c *ruleChecker) compileIs(cl *clauseCheck, x *condition) (condParts, *fail) {
	b := cl.b
	nodes := sadd(x.sum.nodes, x.sum.entries)
	if !cl.src.tag {
		nodes = sadd(nodes, 1) // the is itself
	}
	if f := c.pay(x.pat.pos, nodes, x.sum.pairs()); f != nil {
		return condParts{}, f
	}
	if f := c.ranges(x.caps.list); f != nil {
		return condParts{}, f
	}
	b.values[cl.vars[x.subject]].used = true
	e := &expansion{}
	e.root = c.expand(e, x.pat)
	if f := c.step(x.pat.pos, 1+len(e.tags)); f != nil {
		return condParts{}, f
	}
	p := condParts{expansion: e, tags: make([]int32, len(e.tags)), uses: make([][]condParts, len(e.tags))}
	envs := make([][]int32, len(e.tags))
	own := make([]int32, len(x.caps.list))
	for i, t := range e.tags {
		p.tags[i] = -1
		if t.named != nil {
			envs[i] = make([]int32, len(t.named.caps))
		}
	}
	for i, t := range e.tags {
		if t.cap == nil {
			continue
		}
		v := b.add(captureValue(t.cap, x.subject))
		p.tags[i] = v
		switch {
		case t.owner == ownTag:
			own[t.cap.index] = v
		case t.owner != noTag:
			envs[t.owner][t.cap.index] = v
		}
	}
	cl.vars = append(cl.vars, own...)
	done := b.done
	b.paid = true
	for i, t := range e.tags {
		if t.named == nil {
			continue
		}
		b.done = map[string]int32{} // counted for each use
		for j := range t.named.conds {
			from := int32(len(b.values))
			v, f := b.compile(t.named.conds[j].expr, envs[i])
			if f != nil {
				return p, f
			}
			p.uses[i] = append(p.uses[i], condParts{from: from, to: int32(len(b.values)), result: v})
		}
	}
	b.done, b.paid = done, false
	return p, nil
}

// clausePatterns is step 5 of a clause, for its patterns.
func (c *ruleChecker) clausePatterns(cl *clauseCheck) *fail {
	for i := range cl.conds {
		x := &cl.conds[i]
		if x.pat == nil {
			continue
		}
		p := &cl.parts[i]
		var width int64
		var f *fail
		if p.auto, width, f = c.automaton(p.expansion, x.pat.pos); f != nil {
			return f
		}
		if cl.src.tag && !p.auto.onlyTags(p.expansion.sets) {
			return c.invalid(x.pat.pos, "a tag clause's pattern accepts only tags, [A-Z][A-Za-z0-9_]*, and not the empty text")
		}
		cl.widths = append(cl.widths, width)
	}
	return nil
}

// clauseSteps is step 6 of a clause: what a clause takes by itself for each
// character of its arguments (§7.5).
func (c *ruleChecker) clauseSteps(cl *clauseCheck) *fail {
	cl.steps = make([]int64, len(cl.names))
	add := func(owner int32, steps int64) { cl.steps[owner] = sadd(cl.steps[owner], steps) }
	is := 0
	for i := range cl.conds {
		if x := &cl.conds[i]; x.pat != nil {
			add(x.subject, 2*cl.widths[is])
			is++
		}
	}
	for i := range cl.b.values {
		if v := &cl.b.values[i]; v.from == fromOp && v.used {
			cl.b.steps(v, add)
		}
	}
	for _, steps := range cl.steps {
		if steps > maxSteps {
			of := "an argument"
			if cl.src.tag {
				of = "the tag"
			}
			return tooManyStepsIn(c.u, cl.src.pos, cl.what()+" takes", steps, of)
		}
	}
	return nil
}

// ── the compiled rule ────────────────────────────────────────

// compileRule gives the operations of a checked rule their slots.
func (c *ruleChecker) compileRule(clauses []*clauseCheck) *typeRule {
	out := &typeRule{cases: map[string]*crule{}}
	for _, cl := range clauses {
		r := c.compileClause(cl)
		if cl.src.tag {
			out.tag = &ctag{crule: *r, is: r.conds[0].is, other: cl.src.other}
			continue
		}
		if len(cl.src.binder.subs) == 0 {
			// What it says depends on nothing of a value.
			r = &crule{fixed: true}
			for i, p := range cl.parts {
				if cl.b.values[p.result].result == 0 {
					r.failed, r.message = true, messageOr(cl.conds[i].other, "a condition does not hold")
					break
				}
			}
		}
		out.cases[cl.src.binder.tag] = r
	}
	if len(out.cases) == 1 {
		for tag, cr := range out.cases {
			out.only, out.onlyTag = cr, tag
		}
	}
	return out
}

func (c *ruleChecker) compileClause(cl *clauseCheck) *crule {
	r := &crule{operations: cl.ops}
	values := cl.b.values
	slot := func(n *int) int32 { *n++; return int32(*n - 1) }
	for i := range values {
		v := &values[i]
		v.slot, v.present = -1, -1
		if v.asked && v.from == fromCapture {
			v.present = slot(&r.ints)
		}
		if !v.used || v.constant {
			continue
		}
		switch {
		case v.kind == kdText:
			v.slot = slot(&r.texts)
		case v.kind.comparedOnly() && !v.kind.float():
			v.slot = slot(&r.decimals)
		default:
			v.slot = slot(&r.ints)
		}
	}
	// The arguments, and the nested binders on the way to them.
	nestOf := make([]int32, len(cl.nests)+1)
	var reach func(in int32) int32 // binders nest at most maxRuleNesting deep
	reach = func(in int32) int32 {
		if in > 0 && nestOf[in] == 0 {
			n := cl.nests[in-1]
			from := reach(n.in)
			r.nests = append(r.nests, nest{from, n.arg})
			nestOf[in] = int32(len(r.nests))
		}
		return nestOf[in]
	}
	for i, n := range cl.names {
		if v := &values[cl.vars[i]]; v.used {
			r.binds = append(r.binds, bind{in: reach(n.in), arg: n.arg, kind: n.kind, slot: v.slot, steps: int32(cl.steps[i])})
		}
	}
	expression := func(p condParts, other *string) ccond {
		out := ccond{other: other, from: int32(len(r.code))}
		for i := p.from; i < p.to; i++ {
			if v := &values[i]; v.from == fromOp && v.used && !v.constant {
				r.code = append(r.code, c.instruction(r, values, v))
			}
		}
		out.to = int32(len(r.code))
		out.result = c.operand(r, values, p.result, domInt)
		return out
	}
	bounds := lenBounds(cl.src.conds)
	for i := range cl.conds {
		x, p := &cl.conds[i], &cl.parts[i]
		if x.pat == nil {
			cc := expression(*p, x.other)
			for _, n := range x.expr.names {
				if cl.scope.vars[n].kind.float() {
					cc.nans = append(cc.nans, values[cl.vars[n]].slot)
				}
			}
			r.conds = append(r.conds, cc)
			continue
		}
		is := &cis{text: values[cl.vars[x.subject]].slot, auto: p.auto, bound: boundOf(x.pat, x.sum.bound, bounds)}
		var wanted events
		for t, tag := range p.expansion.tags {
			bit := oneTag(t)
			switch {
			case tag.named != nil:
				wanted.closed = wanted.closed.or(bit)
				check := postCheck{tag: int32(t), slot: -1, present: -1}
				for j, cd := range p.uses[t] {
					check.conds = append(check.conds, expression(cd, tag.named.conds[j].other))
				}
				is.after = append(is.after, check)
			case tag.cap.integer:
				wanted.open = wanted.open.or(bit)
				wanted.closed = wanted.closed.or(bit)
				v := &values[p.tags[t]]
				is.after = append(is.after, postCheck{tag: int32(t), integer: true, lo: tag.cap.lo, hi: tag.cap.hi,
					slot: v.slot, present: v.present})
			default:
				v := &values[p.tags[t]]
				if !v.used && !v.asked {
					continue
				}
				wanted.closed = wanted.closed.or(bit)
				if v.used {
					wanted.open = wanted.open.or(bit)
				}
				is.texts = append(is.texts, captureSlot{tag: int32(t), slot: v.slot, present: v.present, reads: v.used})
			}
		}
		p.auto.cross(p.expansion, wanted, c.budget)
		p.auto.makeDFA(sadd(smul(entryCost, x.sum.nodes), x.sum.pairs()), c.budget)
		r.conds = append(r.conds, ccond{is: is, other: x.other})
	}
	return r
}

// domainOf is what the operation v works on.
func domainOf(values []value, v *value) domain {
	switch v.op {
	case xDefault:
		if v.kind == kdText {
			return domText
		}
		return domInt
	case xLen:
		if values[v.a].kind == kdText {
			return domText
		}
		return domInt
	case xEq, xNe, xLt, xLe, xGt, xGe, xRange, xSet:
		k := values[v.a].kind
		if v.op != xSet && v.op != xRange && !k.comparedOnly() {
			k = max(k, values[v.b].kind) // the literal may come first
		}
		switch {
		case k == kdText:
			return domText
		case k.float():
			return domFloat
		case k.comparedOnly():
			return domDecimal
		}
	}
	return domInt
}

// instruction is the operation v with the slots of its operands.
func (c *ruleChecker) instruction(r *crule, values []value, v *value) inst {
	in := inst{op: v.op, dom: domainOf(values, v), dst: v.slot}
	in.plain = in.dom == domInt && v.op <= xIf && v.op != xSet
	of := func(o int32) int32 { return c.operand(r, values, o, in.dom) }
	switch v.op {
	case xHas:
		in.a = values[v.a].present
	case xDefault:
		in.a, in.c = values[v.a].slot, values[v.a].present
		in.b = c.constant(r, &c.lits.list[v.b], v.b, in.dom)
	case xSet:
		in.a, in.set = of(v.a), c.lookupSet(v.b, in.dom)
	case xNot, xNeg, xLen:
		in.a = of(v.a)
	case xRange:
		in.a, in.b, in.c = of(v.a), of(v.b), of(v.c)
	case xIf:
		in.a, in.b, in.c = of(v.a), of(v.b), of(v.c)
	default:
		in.a, in.b = of(v.a), of(v.b)
	}
	return in
}

// operand is the slot or constant of the value o, for an operation of the
// domain dom.
func (c *ruleChecker) operand(r *crule, values []value, o int32, dom domain) int32 {
	v := &values[o]
	switch {
	case !v.constant:
		return v.slot
	case v.from == fromLiteral:
		return c.constant(r, &c.lits.list[v.a], v.a, dom)
	}
	r.constInts = append(r.constInts, v.result)
	return ^int32(len(r.constInts) - 1)
}

func (c *ruleChecker) constant(r *crule, x *literal, lit int32, dom domain) int32 {
	switch dom {
	case domText:
		r.constTexts = append(r.constTexts, textValue{x.text, int(x.chars), lit})
		return ^int32(len(r.constTexts) - 1)
	case domDecimal:
		r.constDecimals = append(r.constDecimals, x.dec)
		return ^int32(len(r.constDecimals) - 1)
	case domFloat:
		r.constInts = append(r.constInts, int64(math.Float64bits(float64(x.i))))
	default:
		r.constInts = append(r.constInts, x.i)
	}
	return ^int32(len(r.constInts) - 1)
}

type lookupKey struct {
	set int32
	dom domain
}

// lookupSet is a set of the file, made for a domain once.
func (c *ruleChecker) lookupSet(set int32, dom domain) *lookupSet {
	k := lookupKey{set, dom}
	if s, ok := c.lookups[k]; ok {
		return s
	}
	s := &lookupSet{}
	c.lookups[k] = s
	if dom == domText {
		s.texts, s.lits = map[string]struct{}{}, map[int32]struct{}{}
	}
	for _, e := range c.sets[set].elements {
		x := &c.lits.list[e.lit]
		switch dom {
		case domText:
			s.texts[x.text] = struct{}{}
			s.lits[e.lit] = struct{}{}
		case domDecimal:
			s.decimals = append(s.decimals, x.dec)
		case domFloat:
			s.floats = append(s.floats, float64(x.i))
		default:
			n, _ := x.element() // it fits 64 bits, as the operations checked
			s.ints = append(s.ints, n)
		}
	}
	slices.Sort(s.ints)
	slices.Sort(s.floats)
	slices.SortFunc(s.decimals, func(a, b decimal) int { return a.compare(&b) })
	return s
}
