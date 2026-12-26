package schema

import (
	"math/bits"
	"slices"
	"unicode/utf8"
)

// Patterns (spec/rules.md §5): what they cost, counted without expanding
// them (§7.3); their expansion (§5.5), in which a named pattern is a copy of
// what it expanded to where it was defined, so that nothing here follows
// references on the call stack; and the check that no text has two readings,
// on rows of bits (§9.6).

// ── character sets ───────────────────────────────────────────

// rng is a range of code points, both ends included.
type rng struct{ lo, hi rune }

// charSet is a set of code points: sorted, disjoint, non-adjacent ranges.
type charSet []rng

// newCharSet merges ranges, which it may reorder.
func newCharSet(rs []rng) charSet {
	slices.SortFunc(rs, func(a, b rng) int { return int(a.lo - b.lo) })
	var out charSet
	for _, r := range rs {
		if n := len(out); n > 0 && r.lo <= out[n-1].hi+1 {
			out[n-1].hi = max(out[n-1].hi, r.hi)
			continue
		}
		out = append(out, r)
	}
	return out
}

// within reports whether every code point of s is one of t's, which has few
// ranges.
func (s charSet) within(t charSet) bool {
	for _, r := range s {
		if !slices.ContainsFunc(t, func(x rng) bool { return x.lo <= r.lo && r.hi <= x.hi }) {
			return false
		}
	}
	return true
}

var (
	setDigit = charSet{{'0', '9'}}
	setUpper = charSet{{'A', 'Z'}}
	setWord  = charSet{{'0', '9'}, {'A', 'Z'}, {'_', '_'}, {'a', 'z'}}
)

// builtinCharSets are the built-in character sets (§5.1).
var builtinCharSets = map[string]charSet{
	"digit": setDigit,
	"upper": setUpper,
	"lower": {{'a', 'z'}},
	"alpha": {{'A', 'Z'}, {'a', 'z'}},
	"alnum": {{'0', '9'}, {'A', 'Z'}, {'a', 'z'}},
}

// ── what a pattern costs ─────────────────────────────────────

// none is the longest text or bound of a pattern that has none.
const none = int64(-1)

// patSum is what is known of a pattern without expanding it.
type patSum struct {
	nodes, positions, runs int64 // N, P and R (§7.3)
	// operations are those of its captures, their ranges, and its uses of
	// named patterns with conditions (§7.4), without the conditions'.
	operations int64
	// entries are those of the ranges and conditions of the named patterns
	// it uses (§7.2).
	entries        int64
	longest, bound int64 // characters of its longest text; and of the length first (§9.2)
	tagged         bool  // it has a capture, or uses a named pattern with captures or conditions
	digits         bool  // it reads digits only, as written
	empty          bool  // it accepts the empty text
}

// pairs is what a use adds to the load cost as it is: P × (P + R).
func (s *patSum) pairs() int64 { return smul(s.positions, sadd(s.positions, s.runs)) }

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

func timesOrNone(n, x int64) int64 {
	if n == 0 {
		return 0
	}
	if x == none {
		return none
	}
	return smul(n, x)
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

func starBound(longest int64) int64 {
	if longest == 0 {
		return 0
	}
	return none
}

// capInfo is a capture of a pattern (§5.4).
type capInfo struct {
	name    string
	integer bool
	absent  bool     // it may be absent
	ends    [2]*flat // the range of an integer capture, as written
	lo, hi  int64    // and worked out
	pos     int
	index   int32 // its place among the captures of its pattern
}

// captures is what the scope step collects of one pattern as written: its
// own captures, and the first integer capture of too many digits, which is
// an error of the step after it (§8.2).
type captures struct {
	taken    map[string]bool // the names bound in the clause so far, these included
	list     []*capInfo
	tooLarge *fail
}

// maxDigits is the most digits of an integer capture (§5.4).
const maxDigits = 18

// sumPattern checks the scope and kinds of a pattern (§8.2) and sums it up.
// inRep is set inside a repetition, optional inside an option or alternative
// of the pattern. It recurses only as deep as the pattern nests (§7.6).
func (c *ruleChecker) sumPattern(p *pat, x *captures, inRep, optional bool) (patSum, *fail) {
	if f := c.step(p.pos, 1); f != nil {
		return patSum{}, f
	}
	switch p.kind {
	case pLit:
		n := int64(utf8.RuneCountInString(p.text))
		return patSum{nodes: 1 + n, positions: n, runs: n, longest: n, bound: n, digits: p.text == "" || allDigits(p.text), empty: n == 0}, nil
	case pRange:
		lo, _, f := c.charRange(p.text, p.hi, p.pos)
		return patSum{nodes: 1, positions: 1, runs: 1, longest: 1, bound: 1, digits: lo >= '0' && lo <= '9'}, f
	case pName:
		if s, ok := c.charSetOf(p.name); ok {
			return patSum{nodes: 1, positions: 1, runs: int64(len(s)), longest: 1, bound: 1, digits: s.within(setDigit)}, nil
		}
		np := c.pats[p.name]
		if np == nil {
			return patSum{}, c.invalid(p.pos, "%s is not a character set or pattern defined before", quote(p.name))
		}
		if inRep && np.sum.tagged {
			return patSum{}, c.invalid(p.pos, "the pattern %s has captures or conditions, so it can't stand in a repetition", quote(p.name))
		}
		return np.sum, nil
	case pSeq, pAlt:
		s := patSum{nodes: 1, digits: true, empty: p.kind == pSeq}
		for i, k := range p.kids {
			ks, f := c.sumPattern(k, x, inRep, optional || p.kind == pAlt)
			if f != nil {
				return s, f
			}
			s.nodes, s.positions, s.runs = sadd(s.nodes, ks.nodes), sadd(s.positions, ks.positions), sadd(s.runs, ks.runs)
			s.operations, s.entries = sadd(s.operations, ks.operations), sadd(s.entries, ks.entries)
			s.tagged, s.digits = s.tagged || ks.tagged, s.digits && ks.digits
			switch {
			case p.kind == pSeq:
				s.empty = s.empty && ks.empty
				s.longest, s.bound = sumOrNone(s.longest, ks.longest), sumOrNone(s.bound, ks.bound)
			case i == 0:
				s.empty, s.longest, s.bound = ks.empty, ks.longest, ks.bound
			default:
				s.empty = s.empty || ks.empty
				s.longest, s.bound = maxOrNone(s.longest, ks.longest), maxOrNone(s.bound, ks.bound)
			}
		}
		return s, nil
	case pGroup:
		return c.sumPattern(p.kids[0], x, inRep, optional)
	case pOpt:
		s, f := c.sumPattern(p.kids[0], x, inRep, true)
		s.nodes, s.empty = sadd(s.nodes, 1), true
		return s, f
	case pStar:
		s, f := c.sumPattern(p.kids[0], x, true, optional)
		s.nodes, s.empty = sadd(s.nodes, 1), true
		s.longest = starBound(s.longest)
		s.bound = s.longest
		return s, f
	case pCount:
		if p.m >= 0 && p.m < p.n {
			return patSum{}, c.invalid(p.pos, "a count's last end is below its first")
		}
		s, f := c.sumPattern(p.kids[0], x, true, optional)
		k := s
		copies := p.m
		if p.m < 0 { // p*n..: n copies, then a star of one more
			copies = sadd(p.n, 1)
			s.nodes = sadd(sadd(1, smul(p.n, k.nodes)), sadd(1, k.nodes))
			s.longest = starBound(k.longest)
			s.bound = s.longest
		} else { // p*n..m: m copies, the last m − n in options
			copies = max(copies, 1) // p*0 counts like p*1: what it repeats is written
			s.nodes = sadd(sadd(1, smul(copies, k.nodes)), p.m-p.n)
			s.longest, s.bound = timesOrNone(p.m, k.longest), timesOrNone(p.m, k.bound)
		}
		s.positions, s.runs = smul(copies, k.positions), smul(copies, k.runs)
		s.empty = k.empty || p.n == 0
		return s, f
	}
	return c.sumCapture(p, x, inRep, optional)
}

func (c *ruleChecker) sumCapture(p *pat, x *captures, inRep, optional bool) (patSum, *fail) {
	if inRep {
		return patSum{}, c.invalid(p.pos, "a capture can't stand in a repetition")
	}
	if x.taken[p.name] {
		return patSum{}, c.invalid(p.pos, "%s is bound twice", quote(p.name))
	}
	x.taken[p.name] = true
	cp := &capInfo{name: p.name, integer: p.integer(), absent: optional, pos: p.pos, index: int32(len(x.list))}
	p.cap = cp
	x.list = append(x.list, cp)
	s, f := c.sumPattern(p.kids[0], x, inRep, optional)
	if f != nil {
		return s, f
	}
	if cp.integer {
		if !s.digits || s.empty {
			return s, c.invalid(p.pos, "an integer capture reads digits only, and not the empty text")
		}
		if (s.longest == none || s.longest > maxDigits) && x.tooLarge == nil {
			x.tooLarge = c.tooLarge(p.pos, "an integer capture of more than %d digits", maxDigits)
		}
		for i, e := range []*expr{p.lo, p.up} {
			if cp.ends[i], f = c.flatten(e, &scope{}); f != nil {
				return s, f
			}
			k, f := c.kindOf(cp.ends[i], nil)
			if f == nil && k != kdInt {
				f = c.invalid(e.pos, "a capture's range is constant integer expressions")
			}
			if f != nil {
				return s, f
			}
		}
		s.operations = sadd(s.operations, 1)
	}
	s.operations = sadd(s.operations, 1)
	s.nodes = sadd(s.nodes, 1)
	s.tagged = true
	return s, nil
}

// ── the expansion ────────────────────────────────────────────

// maxTags is the most tags (captures, and uses of named patterns with
// conditions) that are told apart: each is an operation of the clause that
// uses the pattern.
const maxTags = maxCaseOperations

// tagSet is a set of tags, a bit for each number.
type tagSet [2]uint64

const _ = uint(128 - maxTags) // a tagSet has a bit for each tag

// oneTag is the set of the tag n, or empty from maxTags on.
func oneTag(n int) (s tagSet) {
	if n < maxTags {
		s[n>>6] = 1 << (n & 63)
	}
	return s
}

func (s tagSet) or(t tagSet) tagSet  { return tagSet{s[0] | t[0], s[1] | t[1]} }
func (s tagSet) and(t tagSet) tagSet { return tagSet{s[0] & t[0], s[1] & t[1]} }

// shift is the set of the tags with n added to their numbers.
func (s tagSet) shift(n int) tagSet {
	if n >= 64 {
		return tagSet{0, s[0] << (n - 64)}
	}
	return tagSet{s[0] << n, s[1]<<n | s[0]>>(64-n)}
}

// events are the tags opened and closed at one place of a text.
type events struct{ open, closed tagSet }

func (e events) or(f events) events { return events{e.open.or(f.open), e.closed.or(f.closed)} }

// shift is the events of the tags with n added to their numbers.
func (e events) shift(n int) events { return events{e.open.shift(n), e.closed.shift(n)} }

type partKind uint8

const (
	partPos  partKind = iota // the position a
	partNone                 // no position: the empty text, with tags
	partSeq                  // a, then b
	partAlt                  // a or b
	partOpt                  // a?
	partStar                 // a*
	partTag                  // the tag b around a
)

// part is a node of an expansion. One without positions or tags is no node:
// noPart.
type part struct {
	kind   partKind
	empty  bool // it accepts the empty text
	tagged bool // and crosses tags then: ev, else empty
	a, b   int32
	ev     events
}

const noPart = int32(-1)

// tagInfo is a capture, or a use of a named pattern with conditions. Their
// numbers go innermost first and left to right, as they are checked (§9.2).
type tagInfo struct {
	cap   *capInfo // a capture
	named *patInfo // or a named pattern
	// owner is the use whose captures it is one of: ownTag for a capture of
	// the pattern itself, or noTag for one that nothing sees.
	owner int32
}

const (
	ownTag = int32(-1)
	noTag  = int32(-2)
)

// expansion is a pattern's expansion (§5.5): its parts, each after those
// inside it, the last its own, or none at all for the empty text.
type expansion struct {
	parts []part
	root  int32
	sets  []charSet // by position
	tags  []tagInfo // the first maxTags
	count int       // how many tags there are; past maxTags, only their number counts
	// ambiguous is set where two readings are found: a part with two
	// different empty readings (§9.6, "At most one empty reading per node").
	ambiguous bool
}

func (x *expansion) add(p part) int32 {
	x.parts = append(x.parts, p)
	return int32(len(x.parts) - 1)
}

// empty is the empty reading of a part, if it has one.
func (x *expansion) empty(p int32) (ev events, tagged, ok bool) {
	if p == noPart {
		return events{}, false, true
	}
	n := &x.parts[p]
	return n.ev, n.tagged, n.empty
}

func (x *expansion) seq(a, b int32) int32 {
	switch {
	case a == noPart:
		return b
	case b == noPart:
		return a
	}
	ea, ta, oka := x.empty(a)
	eb, tb, okb := x.empty(b)
	p := part{kind: partSeq, a: a, b: b, empty: oka && okb}
	if p.empty {
		p.ev, p.tagged = ea.or(eb), ta || tb
	}
	if x.parts[a].kind == partNone && x.parts[b].kind == partNone {
		p.kind = partNone
	}
	return x.add(p)
}

// alt is a or b. The parts of an alternative cross different tags, so two
// empty readings are one only when neither crosses any.
func (x *expansion) alt(a, b int32) int32 {
	ea, ta, oka := x.empty(a)
	eb, tb, okb := x.empty(b)
	if oka && okb && (ta || tb) {
		x.ambiguous = true
	}
	switch {
	case a == noPart && b == noPart:
		return noPart
	case a == noPart:
		return x.opt(b)
	case b == noPart:
		return x.opt(a)
	}
	p := part{kind: partAlt, a: a, b: b, empty: oka || okb}
	if p.empty {
		p.ev, p.tagged = ea.or(eb), ta || tb // of the one that has it
	}
	if x.parts[a].kind == partNone && x.parts[b].kind == partNone {
		p.kind = partNone
	}
	return x.add(p)
}

func (x *expansion) opt(a int32) int32 {
	if a == noPart {
		return noPart
	}
	_, tagged, ok := x.empty(a)
	x.ambiguous = x.ambiguous || ok && tagged
	if ok {
		return a
	}
	return x.add(part{kind: partOpt, a: a, empty: true})
}

func (x *expansion) star(a int32) int32 {
	if a == noPart || x.parts[a].kind == partStar {
		return a
	}
	_, tagged, ok := x.empty(a)
	x.ambiguous = x.ambiguous || ok && tagged
	return x.add(part{kind: partStar, a: a, empty: true})
}

// tag puts a new tag around a.
func (x *expansion) tag(t tagInfo, a int32) int32 {
	n := x.count
	x.count++
	if n < maxTags {
		x.tags = append(x.tags, t)
	}
	ev, _, ok := x.empty(a)
	p := part{kind: partTag, a: a, b: int32(n), empty: ok, tagged: ok}
	if ok {
		p.ev = ev.or(events{oneTag(n), oneTag(n)})
	}
	if a == noPart || x.parts[a].kind == partNone {
		p.kind = partNone
	}
	return x.add(p)
}

func (x *expansion) position(s charSet) int32 {
	x.sets = append(x.sets, s)
	return x.add(part{kind: partPos, a: int32(len(x.sets) - 1)})
}

// copyParts appends a copy of parts, with positions and tags of its own, and
// gives the copy of root.
func (x *expansion) copyParts(parts []part, root, base, positions int32, tags int) int32 {
	delta := int32(len(x.parts)) - base
	for _, p := range parts {
		switch p.kind {
		case partPos:
			p.a += positions
		case partTag:
			p.a += delta
			p.b += int32(tags)
		case partSeq, partAlt:
			p.a += delta
			p.b += delta
		case partOpt, partStar:
			p.a += delta
		}
		if tags != 0 {
			p.ev = p.ev.shift(tags)
		}
		x.parts = append(x.parts, p)
	}
	return root + delta
}

// expand appends the expansion of p. It recurses only as deep as the pattern
// nests as written: a named pattern is copied.
//
// Once the steps are used up it copies nothing more; the caller looks at the
// budget when it is done.
func (c *ruleChecker) expand(x *expansion, p *pat) int32 {
	c.budget.step(1)
	switch p.kind {
	case pLit:
		c.budget.step(len(p.text))
		out := noPart
		for _, r := range p.text {
			out = x.seq(out, x.position(c.single(rng{r, r})))
		}
		return out
	case pRange:
		lo, _ := utf8.DecodeRuneInString(p.text)
		hi, _ := utf8.DecodeRuneInString(p.hi)
		return x.position(c.single(rng{lo, hi}))
	case pName:
		if s, ok := c.charSetOf(p.name); ok {
			return x.position(s)
		}
		np := c.pats[p.name]
		if !c.budget.step(len(np.expansion.parts) + len(np.expansion.tags)) {
			return noPart
		}
		return x.use(np)
	case pSeq:
		out := noPart
		for _, k := range p.kids {
			out = x.seq(out, c.expand(x, k))
		}
		return out
	case pAlt:
		out := c.expand(x, p.kids[0])
		for _, k := range p.kids[1:] {
			out = x.alt(out, c.expand(x, k))
		}
		return out
	case pGroup:
		return c.expand(x, p.kids[0])
	case pOpt:
		return x.opt(c.expand(x, p.kids[0]))
	case pStar:
		return x.star(c.expand(x, p.kids[0]))
	case pCount:
		return c.expandCount(x, p)
	}
	inner := c.expand(x, p.kids[0])
	return x.tag(tagInfo{cap: p.cap, owner: ownTag}, inner)
}

// expandCount expands p*n, p*n..m or p*n..: the first copy is made, and the
// others copied from it. There are no tags in it.
func (c *ruleChecker) expandCount(x *expansion, p *pat) int32 {
	copies, first := p.m, len(x.parts)
	if p.m < 0 {
		copies = p.n + 1
	}
	if copies == 0 {
		return noPart
	}
	positions := len(x.sets)
	one := c.expand(x, p.kids[0])
	if one == noPart {
		return noPart // whatever the count
	}
	if !c.budget.step(int(copies) * (len(x.parts) - first)) {
		return noPart
	}
	parts, sets := slices.Clone(x.parts[first:]), slices.Clone(x.sets[positions:])
	next := func() int32 {
		moved := int32(len(x.sets) - positions)
		x.sets = append(x.sets, sets...)
		return x.copyParts(parts, one, int32(first), moved, 0)
	}
	all := []int32{one}
	for int64(len(all)) < copies {
		all = append(all, next())
	}
	out := noPart
	for _, k := range all[:p.n] {
		out = x.seq(out, k)
	}
	rest := all[p.n:]
	switch {
	case p.m < 0:
		return x.seq(out, x.star(rest[0]))
	case len(rest) > 0:
		tail := x.opt(rest[len(rest)-1])
		for i := len(rest) - 2; i >= 0; i-- {
			tail = x.opt(x.seq(rest[i], tail))
		}
		return x.seq(out, tail)
	}
	return out
}

// use is a use of a named pattern: a copy of its expansion, inside a tag if
// it has conditions. Its captures are its own.
func (x *expansion) use(np *patInfo) int32 {
	of := np.expansion
	base := x.count
	root := noPart
	if of.root != noPart {
		moved := int32(len(x.sets))
		x.sets = append(x.sets, of.sets...)
		root = x.copyParts(of.parts, of.root, 0, moved, min(base, maxTags))
	}
	x.count += of.count
	owner := noTag
	if len(np.conds) > 0 {
		owner = int32(x.count) // the tag made below
	}
	for _, t := range of.tags {
		if len(x.tags) == maxTags {
			break
		}
		if t.owner == ownTag {
			t.owner = owner
		} else if t.owner != noTag {
			t.owner += int32(base)
		}
		x.tags = append(x.tags, t)
	}
	if len(np.conds) == 0 {
		return root
	}
	return x.tag(tagInfo{named: np, owner: noTag}, root)
}

// ── rows ─────────────────────────────────────────────────────

// bitRows are rows of bits over the states of an automaton, 64 to a word.
type bitRows struct {
	words int
	bits  []uint64
}

func newBitRows(count, n int) bitRows {
	words := (n + 63) / 64
	return bitRows{words, make([]uint64, count*words)}
}

func (r bitRows) set(row int, i int32) { r.bits[row*r.words+int(i>>6)] |= 1 << (i & 63) }

func (r bitRows) row(i int) []uint64 { return r.bits[i*r.words : (i+1)*r.words] }

// wordSpan is the words from to to (exclusive) of a row.
type wordSpan struct{ from, to int }

// spans gives for each row the words between the first and the last that
// aren't zero.
func (r bitRows) spans() []wordSpan {
	out := make([]wordSpan, len(r.bits)/r.words)
	for i := range out {
		row := r.row(i)
		s := wordSpan{0, len(row)}
		for s.to > 0 && row[s.to-1] == 0 {
			s.to--
		}
		for s.from < s.to && row[s.from] == 0 {
			s.from++
		}
		out[i] = s
	}
	return out
}

func has(row []uint64, i int32) bool { return row[i>>6]&(1<<(i&63)) != 0 }

// automaton is a pattern's position automaton (§5.5). State 0 is the start;
// state i+1 the position i, which reads one character of its set.
type automaton struct {
	states  int
	targets bitRows  // by state, the states after it
	final   []uint64 // the states that may end the text
	// The code points are cut into classes at the ends of the sets' runs:
	// bounds are the code points where one starts, from 0, and reads gives by
	// class the states that read it.
	bounds []rune
	reads  bitRows
	// What a match needs besides.
	tags    []tagInfo
	crossed []int32 // by state and state after it, the index in events of the tags crossed; nil without tags
	atEnd   []int32 // by state, those crossed after it at the end of the text
	events  []events
	dfa     *dfa
}

// build builds the automaton of an expansion.
func (x *expansion) build(budget *loadBudget) *automaton {
	n := len(x.sets) + 1
	a := &automaton{states: n, targets: newBitRows(n, n), final: make([]uint64, (n+63)/64), tags: x.tags}
	if budget.step(2 * len(x.parts)) { // bottom up, and top down
		a.links(x)
		a.classes(x.sets, budget)
	}
	return a
}

// links finds the states after each state (§9.6's note, the first part):
// bottom up the row of the first positions of each part, then top down the
// row of the positions that may follow its end, with a flag for the end of
// the text. A row that is another's is shared.
func (a *automaton) links(x *expansion) {
	if x.root == noPart {
		a.final[0] = 1
		return
	}
	words := a.targets.words
	or := func(p, q []uint64) []uint64 {
		switch {
		case p == nil:
			return q
		case q == nil:
			return p
		}
		out := make([]uint64, words)
		for w := range out {
			out[w] = p[w] | q[w]
		}
		return out
	}
	first := make([][]uint64, len(x.parts))
	for i := range x.parts {
		p := &x.parts[i]
		switch p.kind {
		case partPos:
			first[i] = make([]uint64, words)
			first[i][(p.a+1)>>6] |= 1 << ((p.a + 1) & 63)
		case partSeq:
			first[i] = first[p.a]
			if x.parts[p.a].empty {
				first[i] = or(first[p.a], first[p.b])
			}
		case partAlt:
			first[i] = or(first[p.a], first[p.b])
		case partOpt, partStar, partTag:
			first[i] = first[p.a]
		}
	}
	after := make([][]uint64, len(x.parts))
	ends := make([]bool, len(x.parts))
	ends[x.root] = true
	for i := x.root; i >= 0; i-- {
		p := &x.parts[i]
		switch p.kind {
		case partPos:
			copy(a.targets.row(int(p.a+1)), after[i])
			if ends[i] {
				a.final[(p.a+1)>>6] |= 1 << ((p.a + 1) & 63)
			}
		case partSeq:
			after[p.b], ends[p.b] = after[i], ends[i]
			after[p.a] = first[p.b]
			if x.parts[p.b].empty {
				after[p.a], ends[p.a] = or(first[p.b], after[i]), ends[i]
			}
		case partAlt:
			after[p.a], ends[p.a] = after[i], ends[i]
			after[p.b], ends[p.b] = after[i], ends[i]
		case partOpt, partTag:
			after[p.a], ends[p.a] = after[i], ends[i]
		case partStar:
			after[p.a], ends[p.a] = or(first[p.a], after[i]), ends[i]
		}
	}
	copy(a.targets.row(0), first[x.root])
	if x.parts[x.root].empty {
		a.final[0] |= 1
	}
}

// classes cuts the code points into classes, and finds the states that read
// each.
func (a *automaton) classes(sets []charSet, budget *loadBudget) {
	seen := map[*rng]bool{} // a set is the same by where it is
	var distinct []charSet
	runs := 0
	for _, s := range sets {
		if !seen[&s[0]] {
			seen[&s[0]] = true
			distinct = append(distinct, s)
			runs += len(s)
		}
	}
	budget.step(runs)
	a.bounds = append(make([]rune, 0, 1+2*runs), 0)
	for _, s := range distinct {
		for _, r := range s {
			a.bounds = append(a.bounds, r.lo, r.hi+1)
		}
	}
	slices.Sort(a.bounds)
	a.bounds = slices.Compact(a.bounds)
	a.reads = newBitRows(len(a.bounds), a.states)
	for i, s := range sets {
		read := func(from, to int) {
			for class := from; class < to; class++ {
				a.reads.set(class, int32(i+1))
			}
		}
		if !budget.step(a.classesOf(s, read)) {
			return
		}
	}
}

// classesOf calls f with the classes of each run of a set, from one to
// another (exclusive), and gives how many there are.
func (a *automaton) classesOf(s charSet, f func(from, to int)) (n int) {
	to := 0
	for _, r := range s {
		from := a.classFrom(to, r.lo)
		to = a.classFrom(from+1, r.hi+1)
		f(from, to)
		n += to - from
	}
	return n
}

// classFrom is the class that starts at the code point r, one of the bounds
// or the end of them all, given that it is not before the class at. It is
// often one of the next two, as the runs of a set are in order.
func (a *automaton) classFrom(at int, r rune) int {
	for end := min(at+2, len(a.bounds)); at < end; at++ {
		if a.bounds[at] >= r {
			return at
		}
	}
	next, _ := slices.BinarySearch(a.bounds[at:], r)
	return at + next
}

// ── ambiguity ────────────────────────────────────────────────

// meetRows gives, for each position, the row of the positions whose sets
// meet its own: one row per distinct set, of[x] the row of position x
// (§9.6's note, the second part): the or of the rows of its classes.
func (a *automaton) meetRows(sets []charSet, budget *loadBudget) (rows bitRows, of []int) {
	numbers := map[*rng]int{}
	of = make([]int, a.states)
	var distinct []charSet
	for i, s := range sets {
		n, ok := numbers[&s[0]]
		if !ok {
			n = len(distinct)
			numbers[&s[0]] = n
			distinct = append(distinct, s)
		}
		of[i+1] = n
	}
	meets := newBitRows(len(distinct), a.states)
	for n, s := range distinct {
		row := meets.row(n)
		or := func(from, to int) {
			for class := from; class < to; class++ {
				for w, word := range a.reads.row(class) {
					row[w] |= word
				}
			}
		}
		if !budget.step(a.classesOf(s, or)) {
			break
		}
	}
	return meets, of
}

// width decides whether some text has two readings (§5.5), and gives the
// pattern's width (§7.5): neither, if the steps are used up.
func (a *automaton) width(sets []charSet, budget *loadBudget) (width int64, ambiguous bool) {
	if len(sets) == 0 {
		return 1, false
	}
	meets, of := a.meetRows(sets, budget)
	final := make([]bool, a.states)
	for s := range final {
		final[s] = has(a.final, int32(s))
	}
	seen, ambiguous := pairSearch(a.states, a.targets, meets, of, final, budget)
	if seen == nil {
		return 0, ambiguous
	}
	return degeneracy(a.states, bitRows{a.targets.words, seen}, budget) + 1, false
}

// pairSearch is the pair search of §9.6's note (the third part), on rows of
// bits: targets has the row T(s) of each state s (0 the start, then the
// positions), meets at row of[x] the positions whose sets meet position
// x's, final whether each state may end the text. It reports whether two
// different readings of one text exist: two different states reached by one
// text step into one state (two paths meet), or both may end it. If none do,
// seen has for each position the row of those that some text reaches with it.
//
// From each pair (p, q), started at (start, start), the new pairs are
// (x, y) for x in T(p) and y in T(q) ∧ meets(x); a pair of one state twice
// is one path so far. The pairs found from (p, q) through x don't depend on
// p, so the rows taken[q] (the x already taken for q) and seen[x] (the y
// already paired with x) make each (x, q) row taken once and each pair
// found once: at most 2(P + 1)² row operations. The only stop that depends
// on p, x = y with p ≠ q, is the test T(p) ∧ T(q), made for every pair. Every
// position reads some character and reaches the end, so stopping where two
// paths meet is exact. A row operation looks only at the words between the
// first and the last of T(p) or T(q) that aren't zero: in most patterns a state
// is followed by few others, near each other.
//
// Its steps, a pair or an x taken each, are counted a few thousand at a time;
// it stops, without seen, when they are used up.
//
// This function is the whole search: the Lean model proves the method
// (spec/lean, Proofs/MaskedSearch.lean), and a change to it changes only
// this function.
func pairSearch(n int, targets, meets bitRows, of []int, final []bool, budget *loadBudget) (seen []uint64, ambiguous bool) {
	words := targets.words
	spans := targets.spans()
	taken := make([]uint64, n*words)
	seen = make([]uint64, n*words)
	stack := []int32{0, 0}
	steps := 0
	for len(stack) > 0 {
		steps++
		if steps >= 4096 {
			if !budget.step(steps) {
				return nil, false
			}
			steps = 0
		}
		p, q := stack[len(stack)-2], stack[len(stack)-1]
		stack = stack[:len(stack)-2]
		tp, tq := targets.row(int(p)), targets.row(int(q))
		inP, inQ := spans[p], spans[q]
		if p != q {
			for w := max(inP.from, inQ.from); w < min(inP.to, inQ.to); w++ {
				if tp[w]&tq[w] != 0 {
					return nil, true // two paths meet
				}
			}
		}
		tk := taken[int(q)*words : (int(q)+1)*words]
		for w := inP.from; w < inP.to; w++ {
			xs := tp[w] &^ tk[w]
			tk[w] |= xs
			steps += bits.OnesCount64(xs)
			for ; xs != 0; xs &= xs - 1 {
				x := int32(w*64 + bits.TrailingZeros64(xs))
				m := meets.row(of[x])
				sx := seen[int(x)*words : (int(x)+1)*words]
				for v := inQ.from; v < inQ.to; v++ {
					for ys := tq[v] & m[v] &^ sx[v]; ys != 0; ys &= ys - 1 {
						y := int32(v*64 + bits.TrailingZeros64(ys))
						sx[v] |= 1 << (y & 63)
						seen[int(y)*words+int(x>>6)] |= 1 << (x & 63)
						if x != y && final[x] && final[y] {
							return nil, true // two paths that may both end
						}
						stack = append(stack, x, y)
					}
				}
			}
		}
	}
	if !budget.step(steps) {
		return nil, false
	}
	return seen, false
}

// degeneracy takes away, again and again, a vertex with the fewest
// neighbours left, and gives the largest number of neighbours any had then.
// graph has the row of each vertex's neighbours; itself doesn't count.
func degeneracy(n int, graph bitRows, budget *loadBudget) int64 {
	degree := make([]int, n)
	byDegree := make([][]int32, n+1) // where each vertex was put; it moved on if its degree is another
	for v := range n {
		for _, w := range graph.row(v) {
			degree[v] += bits.OnesCount64(w)
		}
		if has(graph.row(v), int32(v)) {
			degree[v]--
		}
		byDegree[degree[v]] = append(byDegree[degree[v]], int32(v))
		if !budget.step(1 + degree[v]) {
			return 0
		}
	}
	gone := make([]bool, n)
	most := 0
	for d := 0; d < len(byDegree); {
		if len(byDegree[d]) == 0 {
			d++
			continue
		}
		v := byDegree[d][len(byDegree[d])-1]
		byDegree[d] = byDegree[d][:len(byDegree[d])-1]
		if gone[v] || degree[v] != d {
			continue
		}
		gone[v] = true
		most = max(most, d)
		for i, word := range graph.row(int(v)) {
			for ; word != 0; word &= word - 1 {
				w := i*64 + bits.TrailingZeros64(word)
				if !gone[w] {
					degree[w]--
					byDegree[degree[w]] = append(byDegree[degree[w]], int32(w))
				}
			}
		}
		if d > 0 {
			d--
		}
	}
	return int64(most)
}

// onlyTags reports whether a pattern accepts tags only (§4.3): no empty
// text, a first character of [A-Z], then [A-Za-z0-9_].
func (a *automaton) onlyTags(sets []charSet) bool {
	if has(a.final, 0) {
		return false
	}
	for i, s := range sets {
		if !s.within(setWord) || has(a.targets.row(0), int32(i+1)) && !s.within(setUpper) {
			return false
		}
	}
	return true
}
