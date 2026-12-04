package schema

import (
	"slices"
	"strconv"
	"strings"
	"unicode/utf8"
)

// Patterns as position automata (spec/rules.md §5.5): Glushkov's
// construction on a pattern's expansion, with the tags of captures and of
// named patterns with conditions crossed on its edges; the exact check that
// no text has two readings; and matching in one pass, one path per position
// (§9.6).

// ── character sets ───────────────────────────────────────────

// rng is a range of code points, both ends included.
type rng struct{ lo, hi rune }

// charSet is a set of code points: sorted, disjoint, non-adjacent ranges.
type charSet struct {
	ranges []rng
	ascii  [2]uint64 // the code points below 128, as a bitmap
}

func newCharSet(rs []rng) *charSet {
	rs = slices.Clone(rs)
	slices.SortFunc(rs, func(a, b rng) int { return int(a.lo - b.lo) })
	var out []rng
	for _, r := range rs {
		if n := len(out); n > 0 && r.lo <= out[n-1].hi+1 {
			out[n-1].hi = max(out[n-1].hi, r.hi)
			continue
		}
		out = append(out, r)
	}
	s := &charSet{ranges: out}
	for _, r := range out {
		for c := r.lo; c <= r.hi && c < 128; c++ {
			s.ascii[c>>6] |= 1 << (c & 63)
		}
	}
	return s
}

func (s *charSet) has(r rune) bool {
	if r < 128 {
		return s.ascii[r>>6]&(1<<(r&63)) != 0
	}
	for _, x := range s.ranges {
		if r < x.lo {
			return false
		}
		if r <= x.hi {
			return true
		}
	}
	return false
}

// within reports whether every code point of s is one of t's.
func (s *charSet) within(t *charSet) bool {
	for _, r := range s.ranges {
		ok := false
		for _, x := range t.ranges {
			if x.lo <= r.lo && r.hi <= x.hi {
				ok = true
				break
			}
		}
		if !ok {
			return false
		}
	}
	return true
}

func (s *charSet) digitsOnly() bool { return s.within(builtinCharSets["digit"]) }

var (
	setUpper = newCharSet([]rng{{'A', 'Z'}})
	setWord  = newCharSet([]rng{{'A', 'Z'}, {'a', 'z'}, {'0', '9'}, {'_', '_'}})
)

// builtinCharSets are the built-in character sets (§5.1).
var builtinCharSets = map[string]*charSet{
	"digit": newCharSet([]rng{{'0', '9'}}),
	"upper": newCharSet([]rng{{'A', 'Z'}}),
	"lower": newCharSet([]rng{{'a', 'z'}}),
	"alpha": newCharSet([]rng{{'A', 'Z'}, {'a', 'z'}}),
	"alnum": newCharSet([]rng{{'0', '9'}, {'A', 'Z'}, {'a', 'z'}}),
}

// ── the automaton ────────────────────────────────────────────

// automaton is a pattern's position automaton. State 0 is the start; every
// other state is a position, which reads one character of its set.
type automaton struct {
	sets  []*charSet // by state; nil for the start
	edges [][]aedge  // by state, sorted by target
	final []int32    // by state: the tags crossed after it at the end, or -1
	seqs  [][]int32  // tag sequences: a tag t opens as 2t, closes as 2t+1
	tags  []tagInfo
	post  []int32 // the tags, innermost first and left to right (§9.2)
}

type aedge struct{ to, seq int32 }

// tagInfo is a capture, or a use of a named pattern with conditions.
type tagInfo struct {
	capture bool
	node    *pat // a capture
	integer bool
	lo, hi  int64
	np      *patInfo // a use of a named pattern with conditions
	owner   int32    // the use whose captures it is: -1 the pattern's own, -2 nobody's
	caps    []int32  // a use: the tag of each of the named pattern's captures
}

// gent is a position entered or left, with the tags crossed in between.
type gent struct{ pos, seq int32 }

// frag is what Glushkov's construction knows of a part: the positions it
// can start and end at, and its readings of the empty text.
type frag struct {
	first, last []gent
	empty       []int32
}

type gbuild struct {
	c     *ruleChecker
	a     *automaton
	seqID map[string]int32
	cat   map[[2]int32]int32
	owner int32
}

func (b *gbuild) seqOf(s []int32) int32 {
	key := string(int32Bytes(s))
	if id, ok := b.seqID[key]; ok {
		return id
	}
	id := int32(len(b.a.seqs))
	b.a.seqs = append(b.a.seqs, s)
	b.seqID[key] = id
	return id
}

func int32Bytes(s []int32) []byte {
	out := make([]byte, 0, 4*len(s))
	for _, x := range s {
		out = append(out, byte(x), byte(x>>8), byte(x>>16), byte(x>>24))
	}
	return out
}

func (b *gbuild) concat(x, y int32) int32 {
	switch {
	case x == 0:
		return y
	case y == 0:
		return x
	}
	k := [2]int32{x, y}
	if id, ok := b.cat[k]; ok {
		return id
	}
	id := b.seqOf(append(slices.Clone(b.a.seqs[x]), b.a.seqs[y]...))
	b.cat[k] = id
	return id
}

func (b *gbuild) position(s *charSet) frag {
	id := int32(len(b.a.sets))
	b.a.sets = append(b.a.sets, s)
	b.a.edges = append(b.a.edges, nil)
	e := []gent{{id, 0}}
	return frag{first: e, last: e}
}

func (b *gbuild) edge(from, to, seq int32) {
	b.a.edges[from] = append(b.a.edges[from], aedge{to, seq})
}

func uniqGents(g []gent) []gent {
	slices.SortFunc(g, func(x, y gent) int {
		if x.pos != y.pos {
			return int(x.pos - y.pos)
		}
		return int(x.seq - y.seq)
	})
	return slices.Compact(g)
}

func uniqSeqs(s []int32) []int32 {
	slices.Sort(s)
	return slices.Compact(s)
}

var emptyFrag = frag{empty: []int32{0}}

func (b *gbuild) seq(x, y frag) frag {
	for _, l := range x.last {
		for _, f := range y.first {
			b.edge(l.pos, f.pos, b.concat(l.seq, f.seq))
		}
	}
	out := frag{first: slices.Clone(x.first), last: slices.Clone(y.last)}
	for _, e := range x.empty {
		for _, f := range y.first {
			out.first = append(out.first, gent{f.pos, b.concat(e, f.seq)})
		}
	}
	for _, l := range x.last {
		for _, e := range y.empty {
			out.last = append(out.last, gent{l.pos, b.concat(l.seq, e)})
		}
	}
	for _, e := range x.empty {
		for _, f := range y.empty {
			out.empty = append(out.empty, b.concat(e, f))
		}
	}
	out.first, out.last, out.empty = uniqGents(out.first), uniqGents(out.last), uniqSeqs(out.empty)
	return out
}

func alt(parts []frag) frag {
	var out frag
	for _, p := range parts {
		out.first = append(out.first, p.first...)
		out.last = append(out.last, p.last...)
		out.empty = append(out.empty, p.empty...)
	}
	out.first, out.last, out.empty = uniqGents(out.first), uniqGents(out.last), uniqSeqs(out.empty)
	return out
}

func opt(x frag) frag {
	return frag{first: x.first, last: x.last, empty: uniqSeqs(append(slices.Clone(x.empty), 0))}
}

func (b *gbuild) star(x frag) frag {
	for _, l := range x.last {
		for _, f := range x.first {
			b.edge(l.pos, f.pos, b.concat(l.seq, f.seq))
		}
	}
	return opt(x)
}

func (b *gbuild) wrap(x frag, t int32) frag {
	open, closing := b.seqOf([]int32{2 * t}), b.seqOf([]int32{2*t + 1})
	out := frag{}
	for _, f := range x.first {
		out.first = append(out.first, gent{f.pos, b.concat(open, f.seq)})
	}
	for _, l := range x.last {
		out.last = append(out.last, gent{l.pos, b.concat(l.seq, closing)})
	}
	for _, e := range x.empty {
		out.empty = append(out.empty, b.concat(b.concat(open, e), closing))
	}
	out.first, out.last, out.empty = uniqGents(out.first), uniqGents(out.last), uniqSeqs(out.empty)
	return out
}

// build is the fragment of p's expansion (§5.5): named patterns inlined,
// counts copied.
func (b *gbuild) build(p *pat) frag {
	switch p.kind {
	case pLit:
		out := emptyFrag
		for i, r := range []rune(p.text) {
			x := b.position(newCharSet([]rng{{r, r}}))
			if i == 0 {
				out = x
			} else {
				out = b.seq(out, x)
			}
		}
		return out
	case pRange:
		lo, _ := utf8.DecodeRuneInString(p.text)
		hi, _ := utf8.DecodeRuneInString(p.hi)
		return b.position(newCharSet([]rng{{lo, hi}}))
	case pName:
		if s := b.c.namedSet(p.name); s != nil {
			return b.position(s)
		}
		return b.use(b.c.pats[p.name])
	case pSeq:
		out := b.build(p.kids[0])
		for _, k := range p.kids[1:] {
			out = b.seq(out, b.build(k))
		}
		return out
	case pAlt:
		parts := make([]frag, len(p.kids))
		for i, k := range p.kids {
			parts[i] = b.build(k)
		}
		return alt(parts)
	case pOpt:
		return opt(b.build(p.kids[0]))
	case pStar:
		return b.star(b.build(p.kids[0]))
	case pGroup:
		return b.build(p.kids[0])
	case pCapture:
		t := b.tag(tagInfo{capture: true, node: p, integer: p.integer(), owner: b.owner})
		if r, ok := b.c.ranges[p]; ok {
			b.a.tags[t].lo, b.a.tags[t].hi = r[0], r[1]
		}
		out := b.wrap(b.build(p.kids[0]), t)
		b.a.post = append(b.a.post, t)
		return out
	case pCount:
		n, m := int(p.n), int(p.m)
		var out frag
		have := false
		add := func(x frag) {
			if have {
				out = b.seq(out, x)
			} else {
				out, have = x, true
			}
		}
		for range n {
			add(b.build(p.kids[0]))
		}
		switch {
		case m < 0:
			add(b.star(b.build(p.kids[0])))
		case m > n:
			copies := make([]frag, m-n)
			for i := range copies {
				copies[i] = b.build(p.kids[0])
			}
			tail := opt(copies[len(copies)-1])
			for i := len(copies) - 2; i >= 0; i-- {
				tail = opt(b.seq(copies[i], tail))
			}
			add(tail)
		}
		if !have {
			return emptyFrag
		}
		return out
	}
	return emptyFrag
}

// use is the fragment of a use of a named pattern: its body, inside a tag
// if it has conditions; its captures are its own.
func (b *gbuild) use(np *patInfo) frag {
	saved := b.owner
	defer func() { b.owner = saved }()
	if len(np.def.conds) == 0 {
		b.owner = -2
		return b.build(np.def.body)
	}
	t := b.tag(tagInfo{np: np, owner: saved})
	b.owner = t
	out := b.wrap(b.build(np.def.body), t)
	b.a.post = append(b.a.post, t)
	return out
}

func (b *gbuild) tag(t tagInfo) int32 {
	b.a.tags = append(b.a.tags, t)
	return int32(len(b.a.tags) - 1)
}

// automaton builds the automaton of p, or of the named pattern np's body
// as if used alone, and checks that no text has two readings.
func (c *ruleChecker) automaton(p *pat, np *patInfo) (*automaton, *fail) {
	a := &automaton{sets: []*charSet{nil}, edges: [][]aedge{nil}, seqs: [][]int32{nil}}
	b := &gbuild{c: c, a: a, seqID: map[string]int32{"": 0}, cat: map[[2]int32]int32{}, owner: -1}
	var root frag
	if np != nil {
		root = b.use(np)
	} else {
		root = b.build(p)
	}
	for _, f := range root.first {
		b.edge(0, f.pos, f.seq)
	}
	a.final = make([]int32, len(a.sets))
	for i := range a.final {
		a.final[i] = -1
	}
	ambiguous := func() (*automaton, *fail) {
		return nil, c.invalid(p.pos, "an ambiguous pattern: some text has two readings")
	}
	if len(root.empty) > 1 {
		return ambiguous()
	}
	if len(root.empty) == 1 {
		a.final[0] = root.empty[0]
	}
	for _, l := range root.last {
		if a.final[l.pos] >= 0 {
			return ambiguous()
		}
		a.final[l.pos] = l.seq
	}
	for s := range a.edges {
		es := a.edges[s]
		slices.SortFunc(es, func(x, y aedge) int {
			if x.to != y.to {
				return int(x.to - y.to)
			}
			return int(x.seq - y.seq)
		})
		a.edges[s] = slices.Compact(es)
	}
	for i := range a.tags {
		t := &a.tags[i]
		if t.np != nil {
			t.caps = make([]int32, len(t.np.caps))
			for j := range t.caps {
				t.caps[j] = -1
			}
		}
	}
	for i, t := range a.tags {
		if !t.capture || t.owner < 0 {
			continue
		}
		m := &a.tags[t.owner]
		for j, cp := range m.np.caps {
			if cp.node == t.node {
				m.caps[j] = int32(i)
			}
		}
	}
	if a.ambiguous() {
		return ambiguous()
	}
	return a, nil
}

// ── ambiguity ────────────────────────────────────────────────

// ambiguous decides whether some text has two readings (§5.5): a state
// with two final tag sequences (checked while building), two edges from
// one state to one position with different tags, or two edges from one
// state to two positions that read a common character, from which both
// can go on reading one text to the end.
func (a *automaton) ambiguous() bool {
	n := int64(len(a.sets))
	dead := map[int64]bool{}
	targets := make([][]int32, len(a.sets))
	for s, es := range a.edges {
		for i, e := range es {
			if i > 0 && es[i-1].to == e.to {
				return true // one target, two tag sequences
			}
			targets[s] = append(targets[s], e.to)
		}
	}
	key := func(p, q int32) int64 {
		if p > q {
			p, q = q, p
		}
		return int64(p)*n + int64(q)
	}
	// coReach reports whether p and q can both read one text to the end.
	coReach := func(p, q int32) bool {
		stack := [][2]int32{{p, q}}
		visited := map[int64]bool{key(p, q): true}
		found := false
		for len(stack) > 0 && !found {
			top := stack[len(stack)-1]
			stack = stack[:len(stack)-1]
			x, y := top[0], top[1]
			if x == y || a.final[x] >= 0 && a.final[y] >= 0 {
				found = true
				break
			}
			a.overlapping(targets[x], targets[y], func(u, v int32) bool {
				if u == v {
					found = true
					return false
				}
				k := key(u, v)
				if !dead[k] && !visited[k] {
					visited[k] = true
					stack = append(stack, [2]int32{u, v})
				}
				return true
			})
		}
		if !found {
			for k := range visited {
				dead[k] = true
			}
		}
		return found
	}
	for s := range a.edges {
		amb := false
		a.overlapping(targets[s], targets[s], func(u, v int32) bool {
			if u < v && !dead[key(u, v)] && coReach(u, v) {
				amb = true
				return false
			}
			return true
		})
		if amb {
			return true
		}
	}
	return false
}

// overlapping calls f with every pair (u, v), u of xs and v of ys, whose
// sets share a character, until f returns false.
func (a *automaton) overlapping(xs, ys []int32, f func(u, v int32) bool) {
	if len(xs) == 0 || len(ys) == 0 {
		return
	}
	type ev struct {
		lo, hi rune
		state  int32
		side   uint8
	}
	var evs []ev
	for _, x := range xs {
		for _, r := range a.sets[x].ranges {
			evs = append(evs, ev{r.lo, r.hi, x, 0})
		}
	}
	for _, y := range ys {
		for _, r := range a.sets[y].ranges {
			evs = append(evs, ev{r.lo, r.hi, y, 1})
		}
	}
	slices.SortFunc(evs, func(p, q ev) int { return int(p.lo - q.lo) })
	seen := map[[2]int32]bool{}
	var active []ev
	for _, e := range evs {
		kept := active[:0]
		for _, o := range active {
			if o.hi >= e.lo {
				kept = append(kept, o)
			}
		}
		active = kept
		for _, o := range active {
			if o.side == e.side {
				continue
			}
			u, v := o.state, e.state
			if o.side == 1 {
				u, v = v, u
			}
			if seen[[2]int32{u, v}] {
				continue
			}
			seen[[2]int32{u, v}] = true
			if !f(u, v) {
				return
			}
		}
		active = append(active, e)
	}
}

// onlyTags reports whether the automaton accepts tags only (§4.3): no
// empty text, a first character of [A-Z], then [A-Za-z0-9_].
func (a *automaton) onlyTags() bool {
	if a.final[0] >= 0 {
		return false
	}
	for s, es := range a.edges {
		for _, e := range es {
			want := setWord
			if s == 0 {
				want = setUpper
			}
			if !a.sets[e.to].within(want) {
				return false
			}
		}
	}
	return true
}

// ── matching ─────────────────────────────────────────────────

type thread struct {
	state int32
	caps  []int32 // per tag: where it opens and closes, byte offsets; -1 unset
}

// run matches text in one pass (§9.2, the match): the tags' offsets of its
// one reading, and whether the pattern accepts it.
func (a *automaton) run(text string) ([]int32, bool) {
	var start []int32
	if len(a.tags) > 0 {
		start = make([]int32, 2*len(a.tags))
		for i := range start {
			start[i] = -1
		}
	}
	cur := []thread{{0, start}}
	var next []thread
	seen := make([]int, len(a.sets))
	step := 0
	for i, r := range text {
		step++
		next = next[:0]
		for _, th := range cur {
			for _, e := range a.edges[th.state] {
				if seen[e.to] == step || !a.sets[e.to].has(r) {
					continue
				}
				seen[e.to] = step
				caps := th.caps
				if e.seq != 0 {
					caps = a.apply(slices.Clone(caps), e.seq, int32(i))
				}
				next = append(next, thread{e.to, caps})
			}
		}
		cur, next = next, cur
		if len(cur) == 0 {
			return nil, false
		}
	}
	for _, th := range cur {
		if f := a.final[th.state]; f >= 0 {
			caps := th.caps
			if f != 0 {
				caps = a.apply(slices.Clone(caps), f, int32(len(text)))
			}
			return caps, true
		}
	}
	return nil, false
}

func (a *automaton) apply(caps []int32, seq, at int32) []int32 {
	for _, ev := range a.seqs[seq] {
		caps[ev] = at
	}
	return caps
}

// took reports whether tag t took part in the reading.
func tookPart(caps []int32, t int32) bool { return caps[2*t+1] >= 0 }

func capText(text string, caps []int32, t int32) string { return text[caps[2*t]:caps[2*t+1]] }

// postOrder runs the checks after the match (§9.2): each capture's range and
// each named pattern's conditions that took part, innermost first; isMsg is
// the is condition's otherwise.
func (a *automaton) postOrder(text string, caps []int32, isMsg *string) (string, bool) {
	for _, t := range a.post {
		if !tookPart(caps, t) {
			continue
		}
		tg := &a.tags[t]
		if tg.capture {
			if !tg.integer {
				continue
			}
			v, _ := strconv.ParseInt(capText(text, caps, t), 10, 64)
			if v < tg.lo || v > tg.hi {
				return messageOr(isMsg, "a capture is out of its range"), true
			}
			continue
		}
		env := make([]rval, tg.np.nslot)
		for j, ct := range tg.caps {
			env[j] = capValue(text, caps, ct, tg.np.caps[j].integer)
		}
		for _, cd := range tg.np.conds {
			if !evalExpr(cd.expr, env).b {
				if cd.other != nil {
					return *cd.other, true
				}
				return messageOr(isMsg, "a condition does not hold"), true
			}
		}
	}
	return "", false
}

// capValue is a capture's value: absent if it took no part.
func capValue(text string, caps []int32, t int32, integer bool) rval {
	if t < 0 || !tookPart(caps, t) {
		return rval{}
	}
	s := capText(text, caps, t)
	if integer {
		v, _ := strconv.ParseInt(s, 10, 64)
		return rval{k: rInt, i: v}
	}
	return rval{k: rText, s: s}
}

func messageOr(m *string, def string) string {
	if m != nil {
		return *m
	}
	return def
}

// longerThan reports whether text has more than n code points, counting no
// further than n+1.
func longerThan(text string, n int64) bool {
	if int64(len(text)) <= n {
		return false
	}
	count := int64(0)
	for range text {
		count++
		if count > n {
			return true
		}
	}
	return false
}

var _ = strings.Compare
