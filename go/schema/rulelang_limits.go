package schema

import (
	"unicode/utf8"

	haus "github.com/betalyra/haus-fmt/go"
)

// The limits of the rule language (spec/rules.md §7), counted without
// expanding anything: named patterns and functions are summed up once, where
// they are defined, and every count saturates at satMax.

// The limits (§7.1).
const (
	maxPositions       = 1024
	maxTaggedPositions = 256
	maxCount           = 255
	maxPatternNodes    = 65536
	maxCaptures        = 32
	maxDigits          = 18
	maxConditionNodes  = 4096
	maxIsPerClause     = 256
	maxFnParams        = 32
	maxCharsRuns       = 4096
	maxRuleNesting     = 128
	maxExamples        = 64
	maxText            = 512     // characters of a text, by or otherwise, after escapes (§4.1)
	maxLoadCost        = 1 << 24 // the load cost of one schema (§7.8)
)

// binderDepth is the nesting depth of a binder (0 for a flat binder, +1 per nested binder, §7.5).
func binderDepth(b *binder) int {
	if b == nil {
		return 0
	}
	d := 0
	for _, s := range b.subs {
		if s.nested != nil {
			if nd := 1 + binderDepth(s.nested); nd > d {
				d = nd
			}
		}
	}
	return d
}

// satMax is where counts stop growing: far above every limit.
const satMax = int64(1) << 60

// sadd and smul add and multiply counts (not negative), saturating at satMax.
func sadd(a, b int64) int64 {
	if a >= satMax-b {
		return satMax
	}
	return a + b
}

func smul(a, b int64) int64 {
	if a == 0 || b == 0 {
		return 0
	}
	if a >= satMax/b {
		return satMax
	}
	return a * b
}

// none is the longest text or bound of a pattern that has none.
const none = int64(-1)

func sumOrNone(a, b int64) int64 {
	if a == none || b == none {
		return none
	}
	return sadd(a, b)
}

func maxOrNone(a, b int64) int64 {
	if a == none || b == none {
		return none
	}
	return max(a, b)
}

// minBound is the smaller of two bounds, none being no bound.
func minBound(a, b int64) int64 {
	switch {
	case a == none:
		return b
	case b == none:
		return a
	}
	return min(a, b)
}

// ── expressions ──────────────────────────────────────────────

// eform is the size of an expression as a function of its parameters'
// arguments (§7.4, §7.5): it has base + Σ mult(j) × nodes(argⱼ) nodes,
// where mult(j) is occ[j], or 1 for a parameter it doesn't use; and depth
// max(depth, max over j of (lv[j] + depth(argⱼ))), lv[j] the deepest level
// of parameter j in it (none if it doesn't use it).
type eform struct {
	base  int64
	occ   []int64
	depth int64
	lv    []int64
}

func newForm(params int) eform {
	f := eform{occ: make([]int64, params), lv: make([]int64, params)}
	for j := range f.lv {
		f.lv[j] = none
	}
	return f
}

// join adds g's nodes to f, and takes the deeper of the two.
func (f *eform) join(g eform) {
	f.base = sadd(f.base, g.base)
	f.depth = max(f.depth, g.depth)
	for j := range f.occ {
		f.occ[j] = sadd(f.occ[j], g.occ[j])
		f.lv[j] = max(f.lv[j], g.lv[j])
	}
}

// level puts f one level deeper.
func (f *eform) level() {
	f.depth = sadd(f.depth, 1)
	for j, l := range f.lv {
		if l != none {
			f.lv[j] = sadd(l, 1)
		}
	}
}

// form is the size of e, whose names params are parameters (by index);
// any other name is a leaf.
func (c *ruleChecker) form(e *expr, params map[string]int, n int) eform {
	f := newForm(n)
	switch e.kind {
	case eNum, eStr, eHas, eDefault:
		f.base = 1
	case eName:
		if j, ok := params[e.name]; ok {
			f.occ[j], f.lv[j] = 1, 0
		} else {
			f.base = 1
		}
	case eParen:
		f = c.form(e.kids[0], params, n)
		f.level()
	case eNeg, eNot, eLen, eIf:
		for _, k := range e.kids {
			f.join(c.form(k, params, n))
		}
		f.base = sadd(f.base, 1)
		f.level()
	case eSum, eTerm, eAnd, eOr:
		for _, k := range e.kids {
			f.join(c.form(k, params, n))
		}
		f.base = sadd(f.base, int64(len(e.kids)-1))
	case eCmp, eRange:
		for _, k := range e.kids {
			f.join(c.form(k, params, n))
		}
		f.base = sadd(f.base, 1)
	case eSet:
		f = c.form(e.kids[0], params, n)
		f.base = sadd(f.base, int64(len(e.kids)))
	case eCall:
		fn := c.fns[e.name]
		if fn == nil || len(fn.def.params) != len(e.kids) {
			f.base = 1 // reported as rule-invalid before the size is counted
			return f
		}
		f.base = fn.form.base
		f.depth = fn.form.depth
		for k, a := range e.kids {
			g := c.form(a, params, n)
			mult, at := fn.form.occ[k], fn.form.lv[k]
			if mult == 0 {
				mult = 1
			}
			if at == none {
				at = 0
			}
			f.base = sadd(f.base, smul(mult, g.base))
			f.depth = max(f.depth, sadd(at, g.depth))
			for j := range f.occ {
				f.occ[j] = sadd(f.occ[j], smul(mult, g.occ[j]))
				if g.lv[j] != none {
					f.lv[j] = max(f.lv[j], sadd(at, g.lv[j]))
				}
			}
		}
		f.level()
	}
	return f
}

// size is the nodes and depth of an expression without parameters.
func (c *ruleChecker) size(e *expr) (nodes, depth int64) {
	f := c.form(e, nil, 0)
	return f.base, f.depth
}

// ── patterns ─────────────────────────────────────────────────

// pstats is the size of a pattern (§7.2, §7.3, §7.5) and its bound (§9.2).
type pstats struct {
	positions, nodes, captures, depth, condNodes int64
	tagged                                       bool  // a capture or a named pattern with conditions in it
	longest, bound                               int64 // none if it has none
	// ranges is R of the load cost (§7.8): the sum over its positions of the
	// ranges (maximal runs) of each position's set.
	ranges int64
}

// cost is the load cost of a use (§7.8): N + P × (P + R), saturating.
func (s pstats) cost() int64 { return sadd(s.nodes, smul(s.positions, sadd(s.positions, s.ranges))) }

// patStats counts p, with the named patterns it uses as their summaries,
// and reports a count over 255 or an integer capture of too many digits.
func (c *ruleChecker) patStats(p *pat) (pstats, *fail) {
	switch p.kind {
	case pLit:
		n := int64(utf8.RuneCountInString(p.text))
		return pstats{positions: n, nodes: 1 + n, longest: n, bound: n, ranges: n}, nil
	case pRange:
		return pstats{positions: 1, nodes: 1, longest: 1, bound: 1, ranges: 1}, nil
	case pName:
		np := c.pats[p.name]
		if np == nil {
			// A character set: its maximal runs (its ranges are merged when it is made).
			runs := int64(1)
			if s := c.namedSet(p.name); s != nil {
				runs = int64(len(s.ranges))
			}
			return pstats{positions: 1, nodes: 1, longest: 1, bound: 1, ranges: runs}, nil
		}
		s := np.stats
		s.depth = sadd(s.depth, 1)
		return s, nil
	case pSeq, pAlt:
		s := pstats{nodes: 1}
		for i, k := range p.kids {
			ks, f := c.patStats(k)
			if f != nil {
				return s, f
			}
			s.positions = sadd(s.positions, ks.positions)
			s.ranges = sadd(s.ranges, ks.ranges)
			s.nodes = sadd(s.nodes, ks.nodes)
			s.captures = sadd(s.captures, ks.captures)
			s.condNodes = sadd(s.condNodes, ks.condNodes)
			s.depth = max(s.depth, ks.depth)
			s.tagged = s.tagged || ks.tagged
			switch {
			case i == 0:
				s.longest, s.bound = ks.longest, ks.bound
			case p.kind == pSeq:
				s.longest, s.bound = sumOrNone(s.longest, ks.longest), sumOrNone(s.bound, ks.bound)
			default:
				s.longest, s.bound = maxOrNone(s.longest, ks.longest), maxOrNone(s.bound, ks.bound)
			}
		}
		return s, nil
	case pOpt, pGroup:
		s, f := c.patStats(p.kids[0])
		if p.kind == pOpt {
			s.nodes = sadd(s.nodes, 1)
		} else {
			s.depth = sadd(s.depth, 1)
		}
		return s, f
	case pStar:
		s, f := c.patStats(p.kids[0])
		s.nodes = sadd(s.nodes, 1)
		s.longest, s.bound = starBound(s.longest), starBound(s.longest)
		return s, f
	case pCount:
		if p.n > maxCount || p.m > maxCount {
			return pstats{}, c.tooLarge(p.pos, "a count over %d", maxCount)
		}
		s, f := c.patStats(p.kids[0])
		if f != nil {
			return s, f
		}
		k := s
		if p.m < 0 { // p*n..: n copies, then a star of one more
			s.nodes = sadd(sadd(1, smul(p.n, k.nodes)), sadd(1, k.nodes))
			s.positions = smul(p.n+1, k.positions)
			s.ranges = smul(p.n+1, k.ranges)
			s.longest, s.bound = starBound(k.longest), starBound(k.longest)
		} else { // p*n..m: m copies, the last m − n in options
			s.nodes = sadd(sadd(1, smul(p.m, k.nodes)), p.m-p.n)
			s.positions = smul(p.m, k.positions)
			s.ranges = smul(p.m, k.ranges)
			s.longest, s.bound = 0, 0
			if p.m > 0 {
				s.longest = timesOrNone(p.m, k.longest)
				s.bound = timesOrNone(p.m, k.bound)
			}
		}
		return s, nil
	case pCapture:
		s, f := c.patStats(p.kids[0])
		if f != nil {
			return s, f
		}
		if p.integer() && (s.longest == none || s.longest > maxDigits) {
			return s, c.tooLarge(p.pos, "an integer capture of more than %d digits", maxDigits)
		}
		s.nodes = sadd(s.nodes, 1)
		s.captures = sadd(s.captures, 1)
		s.tagged = true
		s.depth = sadd(s.depth, 1)
		if p.integer() {
			ln, ld := c.size(p.lo)
			un, ud := c.size(p.up)
			s.depth = max(s.depth, sadd(ld, 1), sadd(ud, 1))
			s.condNodes = sadd(s.condNodes, sadd(ln, un))
		}
		return s, nil
	}
	return pstats{}, nil
}

func starBound(longest int64) int64 {
	if longest == 0 {
		return 0
	}
	return none
}

func timesOrNone(n, x int64) int64 {
	if x == none {
		return none
	}
	return smul(n, x)
}

// patLimits checks the limits of a pattern used where it is written, or of
// a named pattern at its definition (§7.6).
func (c *ruleChecker) patLimits(s pstats, pos int) *fail {
	limit := int64(maxPositions)
	if s.tagged {
		limit = maxTaggedPositions
	}
	switch {
	case s.positions > limit:
		return c.tooLarge(pos, "a pattern of more than %d positions", limit)
	case s.nodes > maxPatternNodes:
		return c.tooLarge(pos, "a pattern of more than %d nodes", maxPatternNodes)
	case s.captures > maxCaptures:
		return c.tooLarge(pos, "a pattern of more than %d captures", maxCaptures)
	case s.depth > maxRuleNesting:
		return c.tooLarge(pos, "a pattern nested deeper than %d levels", maxRuleNesting)
	case s.condNodes > maxConditionNodes:
		return c.tooLarge(pos, "conditions of more than %d nodes", maxConditionNodes)
	}
	return nil
}

// condLimits checks one condition's nesting, and returns its nodes.
func (c *ruleChecker) condLimits(e *expr) (int64, *fail) {
	nodes, depth := c.size(e)
	if depth > maxRuleNesting {
		return nodes, c.tooLarge(e.pos, "an expression nested deeper than %d levels", maxRuleNesting)
	}
	return nodes, nil
}

// lenBound is the smallest bound n that a condition among conds written
// exactly `len(name) <= n` gives (§9.2), or none.
func lenBound(conds []*cond, name string) int64 {
	b := none
	for _, cd := range conds {
		e := cd.expr
		if e == nil || e.kind != eCmp || e.op != "<=" {
			continue
		}
		l, n := e.kids[0], e.kids[1]
		if l.kind == eLen && len(l.kids) == 1 && l.kids[0].kind == eName && l.kids[0].name == name && n.kind == eNum && !n.neg {
			b = minBound(b, saturated(n.num))
		}
	}
	return b
}

// addCost adds the cost of a use (§7.8), s, to the schema's load cost: the
// use that brings it above maxLoadCost is rule-too-large.
func (c *ruleChecker) addCost(s pstats, pos int) *fail {
	*c.budget = sadd(*c.budget, s.cost())
	if *c.budget > maxLoadCost {
		return c.tooLarge(pos, "the patterns of this schema cost more than %d to load (§7.8: each use costs its "+
			"nodes + positions × (positions + ranges)); this one costs %d", maxLoadCost, s.cost())
	}
	return nil
}

// textChars checks the characters of a text, by or otherwise (§4.1), in
// step 2: after escapes, no control character (C0, DEL, C1), no
// bidirectional control, neither U+2028 nor U+2029.
func (c *ruleChecker) textChars(text *string, pos int) *fail {
	if text == nil {
		return nil
	}
	for _, r := range *text {
		if r < 0x20 || (r >= 0x7F && r <= 0x9F) || (r >= 0x202A && r <= 0x202E) || (r >= 0x2066 && r <= 0x2069) ||
			r == 0x2028 || r == 0x2029 {
			return c.invalid(pos, "a text (by, otherwise) holds U+%04X: no control or bidirectional control "+
				"character, nor U+2028 or U+2029", r)
		}
	}
	return nil
}

// textLen checks the length of a text (§4.1), in step 3: at most maxText
// characters, code points after escapes.
func (c *ruleChecker) textLen(text *string, pos int) *fail {
	if text != nil && utf8.RuneCountInString(*text) > maxText {
		return c.tooLarge(pos, "a text (by, otherwise) has more than %d characters", maxText)
	}
	return nil
}

func (c *ruleChecker) tooLarge(pos int, format string, args ...any) *fail {
	return failIn(c.u, pos, haus.CodeRuleTooLarge, format, args...)
}
