package schema

import (
	"math/bits"
	"slices"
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

// has reports whether r is in s: a binary search over its ranges, in time
// logarithmic in their number (spec/rules.md §9.6).
func (s *charSet) has(r rune) bool {
	if r < 128 {
		return s.ascii[r>>6]&(1<<(r&63)) != 0
	}
	// The first range that doesn't end below r.
	i, _ := slices.BinarySearchFunc(s.ranges, r, func(x rng, r rune) int {
		if x.hi < r {
			return -1
		}
		return 1
	})
	return i < len(s.ranges) && s.ranges[i].lo <= r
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
	// post are the tags checked after the match, innermost first and left
	// to right (§9.2): integer captures, and uses of named patterns with
	// conditions.
	post []int32
	dfa  dfa // its states, cached as texts reach them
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

// gent is a position entered, with the tags crossed before it.
type gent struct{ pos, seq int32 }

// The expansion (§5.5) is built first, as a tree: named patterns inlined,
// counts copied, each copy with its own positions. Loading a use takes
// O(N + P² + P × R) row operations (§9.6): the tree is normalized in one
// pass (a part without positions becomes its one empty reading, sequences
// and alternatives are flattened, options and stars around options and
// stars merge), which leaves O(P + tags) nodes, every one with a position
// below it; then each node's first positions are found bottom up and the
// positions that may follow its end top down (§9.6's note, the first part),
// each a list of at most P positions.

// xkind is the kind of a node of the expansion.
type xkind uint8

const (
	xEps  xkind = iota // the empty text; normalized, a part without positions: its empty reading
	xPos               // a position
	xSeq               // a sequence (normalized: of two or more parts)
	xAlt               // an alternative (normalized: of two or more parts)
	xOpt               // p?
	xStar              // p*
	xTag               // a tag around a part
)

// xnode is a node of the expansion: v is the position of xPos, the tag of
// xTag.
type xnode struct {
	kind xkind
	v    int32
	kids []int32
}

// nnode is a node of the normalized expansion, with its empty reading (a
// tag sequence; -1 when it doesn't read the empty text) and its first
// positions, each with its one tag sequence from the node's start. A
// position is in one node's subtree only once, so first holds each once.
type nnode struct {
	kind  xkind
	v     int32
	kids  []int32
	null  int32
	first []gent
}

type gbuild struct {
	c     *ruleChecker
	a     *automaton
	seqID map[string]int32
	cat   map[[2]int32]int32
	owner int32
	xs    []xnode // the expansion; node 0 is the empty text
	ns    []nnode // the normalized expansion
	// amb is set where building finds two readings of one text: a node with
	// two different empty readings, or two ways to one target with
	// different tags (§9.6, "at most one empty reading per node").
	amb   bool
	mark  []int32 // per state, the stamp of the union that saw it, and with which tags
	tags  []int32
	stamp int32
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

// ── building the expansion ───────────────────────────────────
//
// Each node a combinator returns is used once: a sequence or alternative
// may grow in place when it is extended.

func (b *gbuild) node(kind xkind, v int32, kids ...int32) int32 {
	b.xs = append(b.xs, xnode{kind: kind, v: v, kids: kids})
	return int32(len(b.xs) - 1)
}

func (b *gbuild) position(s *charSet) int32 {
	id := int32(len(b.a.sets))
	b.a.sets = append(b.a.sets, s)
	b.a.edges = append(b.a.edges, nil)
	return b.node(xPos, id)
}

func (b *gbuild) seq(x, y int32) int32 {
	switch {
	case b.xs[x].kind == xEps:
		return y
	case b.xs[y].kind == xEps:
		return x
	}
	add := []int32{y}
	if b.xs[y].kind == xSeq {
		add = b.xs[y].kids
	}
	if b.xs[x].kind == xSeq {
		b.xs[x].kids = append(b.xs[x].kids, add...)
		return x
	}
	return b.node(xSeq, 0, append([]int32{x}, add...)...)
}

func (b *gbuild) alt(parts []int32) int32 {
	var kids []int32
	for _, p := range parts {
		if b.xs[p].kind == xAlt {
			kids = append(kids, b.xs[p].kids...)
		} else {
			kids = append(kids, p)
		}
	}
	return b.node(xAlt, 0, kids...)
}

func (b *gbuild) opt(x int32) int32  { return b.node(xOpt, 0, x) }
func (b *gbuild) star(x int32) int32 { return b.node(xStar, 0, x) }

func (b *gbuild) wrap(x, t int32) int32 { return b.node(xTag, t, x) }

// build is the expansion of p (§5.5): named patterns inlined, counts
// copied. A part without positions or tags is the empty text, not expanded.
func (b *gbuild) build(p *pat) int32 {
	if b.c.void(p) {
		return 0
	}
	switch p.kind {
	case pLit:
		out := int32(0)
		for _, r := range p.text {
			out = b.seq(out, b.position(newCharSet([]rng{{r, r}})))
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
		parts := make([]int32, len(p.kids))
		for i, k := range p.kids {
			parts[i] = b.build(k)
		}
		return b.alt(parts)
	case pOpt:
		return b.opt(b.build(p.kids[0]))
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
		if p.integer() {
			b.a.post = append(b.a.post, t) // a range to check
		}
		return out
	case pCount:
		n, m := int(p.n), int(p.m)
		out := int32(0)
		for range n {
			out = b.seq(out, b.build(p.kids[0]))
		}
		switch {
		case m < 0:
			out = b.seq(out, b.star(b.build(p.kids[0])))
		case m > n:
			copies := make([]int32, m-n)
			for i := range copies {
				copies[i] = b.build(p.kids[0])
			}
			tail := b.opt(copies[len(copies)-1])
			for i := len(copies) - 2; i >= 0; i-- {
				tail = b.opt(b.seq(copies[i], tail))
			}
			out = b.seq(out, tail)
		}
		return out
	}
	return 0
}

// void reports whether p has neither positions nor tags: its expansion
// reads only the empty text, with no tag. Remembered per node, so a part
// like `(""*255)*255` is looked at once, not once per copy.
func (c *ruleChecker) void(p *pat) bool {
	if v, ok := c.voids[p]; ok {
		return v
	}
	v := false
	switch p.kind {
	case pLit:
		v = p.text == ""
	case pName:
		if np := c.pats[p.name]; np != nil && c.namedSet(p.name) == nil {
			v = len(np.def.conds) == 0 && c.void(np.def.body)
		}
	case pSeq, pAlt, pOpt, pStar, pGroup:
		v = true
		for _, k := range p.kids {
			if !c.void(k) {
				v = false
				break
			}
		}
	case pCount:
		v = p.m == 0 || c.void(p.kids[0])
	}
	if c.voids == nil {
		c.voids = map[*pat]bool{}
	}
	c.voids[p] = v
	return v
}

// use is the expansion of a use of a named pattern: its body, inside a tag
// if it has conditions; its captures are its own.
func (b *gbuild) use(np *patInfo) int32 {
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

// ── normalizing, bottom up ───────────────────────────────────

func (b *gbuild) mk(n nnode) int32 {
	b.ns = append(b.ns, n)
	return int32(len(b.ns) - 1)
}

// null is a part without positions, its empty reading s.
func (b *gbuild) null(s int32) int32 { return b.mk(nnode{kind: xEps, null: s}) }

// prefix puts the tag sequence s before each entry's.
func (b *gbuild) prefix(s int32, l []gent) []gent {
	if s == 0 || len(l) == 0 {
		return l
	}
	out := make([]gent, len(l))
	for i, e := range l {
		out[i] = gent{e.pos, b.concat(s, e.seq)}
	}
	return out
}

// mkOpt is k?; around an empty reading with tags, the empty text has two
// readings.
func (b *gbuild) mkOpt(k int32) int32 {
	kn := &b.ns[k]
	switch kn.kind {
	case xEps:
		b.amb = b.amb || kn.null != 0
		return k
	case xOpt, xStar:
		return k
	}
	b.amb = b.amb || kn.null > 0
	return b.mk(nnode{kind: xOpt, kids: []int32{k}, null: 0, first: kn.first})
}

// norm normalizes the expansion below x, finding each node's empty reading
// and first positions.
func (b *gbuild) norm(x int32) int32 {
	n := b.xs[x]
	switch n.kind {
	case xEps:
		return b.null(0)
	case xPos:
		return b.mk(nnode{kind: xPos, v: n.v, null: -1, first: []gent{{n.v, 0}}})
	case xTag:
		k := b.norm(n.kids[0])
		open, closing := b.seqOf([]int32{2 * n.v}), b.seqOf([]int32{2*n.v + 1})
		kn := b.ns[k]
		null := int32(-1)
		if kn.null >= 0 {
			null = b.concat(b.concat(open, kn.null), closing)
		}
		if kn.kind == xEps {
			return b.null(null)
		}
		return b.mk(nnode{kind: xTag, v: n.v, kids: []int32{k}, null: null, first: b.prefix(open, kn.first)})
	case xSeq:
		var kids []int32
		var add func(k int32)
		add = func(k int32) {
			kn := b.ns[k]
			switch {
			case kn.kind == xSeq:
				for _, kk := range kn.kids {
					add(kk)
				}
			case kn.kind == xEps && kn.null == 0:
			case kn.kind == xEps && len(kids) > 0 && b.ns[kids[len(kids)-1]].kind == xEps:
				kids[len(kids)-1] = b.null(b.concat(b.ns[kids[len(kids)-1]].null, kn.null))
			default:
				kids = append(kids, k)
			}
		}
		for _, c := range n.kids {
			add(b.norm(c))
		}
		switch len(kids) {
		case 0:
			return b.null(0)
		case 1:
			return kids[0]
		}
		pre := int32(0)
		var first []gent
		for _, k := range kids {
			kn := b.ns[k]
			first = append(first, b.prefix(pre, kn.first)...)
			if kn.null < 0 {
				pre = -1
				break
			}
			pre = b.concat(pre, kn.null)
		}
		return b.mk(nnode{kind: xSeq, kids: kids, null: pre, first: first})
	case xAlt:
		var items []int32
		for _, c := range n.kids {
			k := b.norm(c)
			if b.ns[k].kind == xAlt {
				items = append(items, b.ns[k].kids...)
			} else {
				items = append(items, k)
			}
		}
		empty := int32(-1) // the one part without positions, if any
		var others []int32
		for _, k := range items {
			switch {
			case b.ns[k].kind != xEps:
				others = append(others, k)
			case empty < 0:
				empty = k
			default:
				b.amb = b.amb || b.ns[k].null != b.ns[empty].null
			}
		}
		switch {
		case len(others) == 0:
			return empty
		case len(others) == 1 && empty < 0:
			return others[0]
		case len(others) == 1 && b.ns[empty].null == 0:
			return b.mkOpt(others[0])
		}
		kids := others
		if empty >= 0 {
			kids = append([]int32{empty}, others...)
		}
		null := int32(-1)
		var first []gent
		for _, k := range kids {
			kn := b.ns[k]
			if kn.null >= 0 {
				if null >= 0 && null != kn.null {
					b.amb = true
				} else {
					null = kn.null
				}
			}
			first = append(first, kn.first...)
		}
		return b.mk(nnode{kind: xAlt, kids: kids, null: null, first: first})
	case xOpt:
		return b.mkOpt(b.norm(n.kids[0]))
	case xStar:
		k := b.norm(n.kids[0])
		kn := b.ns[k]
		switch kn.kind {
		case xEps:
			b.amb = b.amb || kn.null != 0
			return b.null(0)
		case xOpt, xStar:
			k = kn.kids[0]
		}
		b.amb = b.amb || b.ns[k].null > 0
		return b.mk(nnode{kind: xStar, kids: []int32{k}, null: 0, first: b.ns[k].first})
	}
	return b.null(0)
}

// ── the edges, top down ──────────────────────────────────────

// union is l1 and l2 with each target once: a target in both is one edge
// when its tags are the same, else two readings.
func (b *gbuild) union(l1, l2 []gent) []gent {
	if len(l2) == 0 {
		return l1
	}
	if len(l1) == 0 {
		return l2
	}
	b.stamp++
	for _, e := range l1 {
		b.mark[e.pos], b.tags[e.pos] = b.stamp, e.seq
	}
	out := make([]gent, len(l1), len(l1)+len(l2))
	copy(out, l1)
	for _, e := range l2 {
		if b.mark[e.pos] == b.stamp {
			b.amb = b.amb || b.tags[e.pos] != e.seq
			continue
		}
		out = append(out, e)
	}
	return out
}

// down gives each position below n its edges, after: the positions that may
// follow n's end, each with the tags crossed, and flag the tags crossed to
// the end of the text (-1 when the text can't end there).
func (b *gbuild) down(n int32, after []gent, flag int32) {
	nn := b.ns[n]
	switch nn.kind {
	case xPos:
		es := make([]aedge, len(after))
		for i, e := range after {
			es[i] = aedge{e.pos, e.seq}
		}
		b.a.edges[nn.v] = es
		b.a.final[nn.v] = flag
	case xSeq:
		for i := len(nn.kids) - 1; i >= 0; i-- {
			k := nn.kids[i]
			b.down(k, after, flag)
			kn := b.ns[k]
			if kn.null < 0 {
				after, flag = kn.first, -1
				continue
			}
			after = b.union(kn.first, b.prefix(kn.null, after))
			if flag >= 0 {
				flag = b.concat(kn.null, flag)
			}
		}
	case xAlt, xOpt:
		for _, k := range nn.kids {
			b.down(k, after, flag)
		}
	case xStar:
		k := nn.kids[0]
		b.down(k, b.union(b.ns[k].first, after), flag)
	case xTag:
		closing := b.seqOf([]int32{2*nn.v + 1})
		if flag >= 0 {
			flag = b.concat(closing, flag)
		}
		b.down(nn.kids[0], b.prefix(closing, after), flag)
	}
}

// automaton builds the automaton of p, or of the named pattern np's body
// as if used alone, and checks that no text has two readings.
func (c *ruleChecker) automaton(p *pat, np *patInfo) (*automaton, *fail) {
	a := &automaton{sets: []*charSet{nil}, edges: [][]aedge{nil}, seqs: [][]int32{nil}}
	b := &gbuild{c: c, a: a, seqID: map[string]int32{"": 0}, cat: map[[2]int32]int32{}, owner: -1, xs: []xnode{{kind: xEps}}}
	var root int32
	if np != nil {
		root = b.use(np)
	} else {
		root = b.build(p)
	}
	ambiguous := func() (*automaton, *fail) {
		return nil, c.invalid(p.pos, "an ambiguous pattern: some text has two readings")
	}
	top := b.norm(root)
	b.xs = nil
	a.final = make([]int32, len(a.sets))
	for i := range a.final {
		a.final[i] = -1
	}
	b.mark, b.tags = make([]int32, len(a.sets)), make([]int32, len(a.sets))
	b.down(top, nil, 0)
	tn := b.ns[top]
	a.edges[0] = make([]aedge, len(tn.first))
	for i, e := range tn.first {
		a.edges[0][i] = aedge{e.pos, e.seq}
	}
	a.final[0] = tn.null
	b.ns = nil
	if b.amb {
		return ambiguous()
	}
	for s := range a.edges {
		slices.SortFunc(a.edges[s], func(x, y aedge) int { return int(x.to - y.to) })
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

// bitRows are rows of bits over the states, 64 to a word.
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

// meetRows gives, for each position, the row of the positions whose sets
// meet its own: one row per distinct set, of[x] the row of position x
// (§9.6's note, the second part). Built from the alphabet cut into classes
// at the boundaries of the sets' runs: a set's row is the or of its
// classes' rows, and a class's row the positions whose sets hold it.
func (a *automaton) meetRows() (rows bitRows, of []int) {
	ids := map[string]int{}
	var sets []*charSet
	var members [][]int32
	of = make([]int, len(a.sets))
	for x := 1; x < len(a.sets); x++ {
		s := a.sets[x]
		ends := make([]int32, 0, 2*len(s.ranges))
		for _, r := range s.ranges {
			ends = append(ends, r.lo, r.hi)
		}
		key := string(int32Bytes(ends))
		id, ok := ids[key]
		if !ok {
			id = len(sets)
			ids[key] = id
			sets = append(sets, s)
			members = append(members, nil)
		}
		members[id] = append(members[id], int32(x))
		of[x] = id
	}
	var bounds []rune
	for _, s := range sets {
		for _, r := range s.ranges {
			bounds = append(bounds, r.lo, r.hi+1)
		}
	}
	slices.Sort(bounds)
	bounds = slices.Compact(bounds)
	at := func(b rune) int { i, _ := slices.BinarySearch(bounds, b); return i } // every end is a boundary
	// classesOf calls f with each class of set c: a range lo..hi is the
	// classes from lo's boundary to hi+1's.
	classesOf := func(c int, f func(t int)) {
		for _, r := range sets[c].ranges {
			for t := at(r.lo); t < at(r.hi+1); t++ {
				f(t)
			}
		}
	}
	classes := newBitRows(len(bounds), len(a.sets))
	for c := range sets {
		classesOf(c, func(t int) {
			for _, y := range members[c] {
				classes.set(t, y)
			}
		})
	}
	meets := newBitRows(len(sets), len(a.sets))
	for c := range sets {
		row := meets.row(c)
		classesOf(c, func(t int) {
			for w, word := range classes.row(t) {
				row[w] |= word
			}
		})
	}
	return meets, of
}

// ambiguous decides whether some text has two readings (§5.5), once
// building found none in the edges: the rows of the states' targets and
// the meets rows, then the pair search.
func (a *automaton) ambiguous() bool {
	n := len(a.sets)
	targets := newBitRows(n, n)
	for s, es := range a.edges {
		for _, e := range es {
			targets.set(s, e.to)
		}
	}
	meets, of := a.meetRows()
	final := make([]bool, n)
	for s, f := range a.final {
		final[s] = f >= 0
	}
	return pairSearch(n, targets, meets, of, final)
}

// pairSearch is the pair search of §9.6's note (the third part), on rows of
// bits: targets has the row T(s) of each state s (0 the start, then the
// positions), meets at row of[x] the positions whose sets meet position
// x's, final whether each state may end the text. It reports whether two
// different readings of one text exist: two different states reached by one
// text step into one state (two paths meet), or both may end it.
//
// From each pair (p, q), started at (start, start), the new pairs are
// (x, y) for x in T(p) and y in T(q) ∧ meets(x); a pair of one state twice
// is one path so far. The pairs found from (p, q) through x don't depend on
// p, so the rows taken[q] (the x already taken for q) and seen[x] (the y
// already paired with x) make each (x, q) row taken once and each pair
// found once: at most 2(P + 1)² row operations. The only stop that depends
// on p, x = y with p ≠ q, is the test T(p) ∧ T(q), made for every pair. Every
// position reads some character and reaches the end, so stopping where two
// paths meet is exact.
//
// This function is the whole search: the Lean model proves the method
// (spec/lean, Proofs/MaskedSearch.lean), and a change to it changes only
// this function.
func pairSearch(n int, targets, meets bitRows, of []int, final []bool) bool {
	words := targets.words
	taken := make([]uint64, n*words)
	seen := make([]uint64, n*words)
	stack := []int32{0, 0}
	for len(stack) > 0 {
		p, q := stack[len(stack)-2], stack[len(stack)-1]
		stack = stack[:len(stack)-2]
		tp, tq := targets.row(int(p)), targets.row(int(q))
		if p != q {
			for w := range words {
				if tp[w]&tq[w] != 0 {
					return true // two paths meet
				}
			}
		}
		tk := taken[int(q)*words : (int(q)+1)*words]
		for w := range words {
			xs := tp[w] &^ tk[w]
			tk[w] |= xs
			for ; xs != 0; xs &= xs - 1 {
				x := int32(w*64 + bits.TrailingZeros64(xs))
				m := meets.row(of[x])
				sx := seen[int(x)*words : (int(x)+1)*words]
				for v := range words {
					for ys := tq[v] & m[v] &^ sx[v]; ys != 0; ys &= ys - 1 {
						y := int32(v*64 + bits.TrailingZeros64(ys))
						sx[v] |= 1 << (y & 63)
						seen[int(y)*words+int(x>>6)] |= 1 << (x & 63)
						if x != y && final[x] && final[y] {
							return true // two paths that may both end
						}
						stack = append(stack, x, y)
					}
				}
			}
		}
	}
	return false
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

// simulate matches text in one pass (§9.2, the match), one path per
// position, for a text the DFA's cache has no room for: the tags' offsets of
// its one reading in caps, and whether the pattern accepts it.
func (a *automaton) simulate(text string, caps []int32) ([]int32, bool) {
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
			out := th.caps
			if f != 0 {
				out = a.apply(slices.Clone(out), f, int32(len(text)))
			}
			return append(caps[:0], out...), true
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
	// The values of the integer captures that took part, by tag, each read
	// once: a capture comes before the use of a named pattern it is in.
	var buf [capsOnStack / 2]int64
	var ints []int64
	if len(a.tags) <= len(buf) {
		ints = buf[:len(a.tags)]
	} else {
		ints = make([]int64, len(a.tags))
	}
	var envBuf [argsOnStack]rval // the captures of a use, for its conditions
	for _, t := range a.post {
		if !tookPart(caps, t) {
			continue
		}
		tg := &a.tags[t]
		if tg.capture {
			v := digitsValue(capText(text, caps, t))
			if v < tg.lo || v > tg.hi {
				return messageOr(isMsg, "a capture is out of its range"), true
			}
			ints[t] = v
			continue
		}
		var env []rval
		if tg.np.nslot <= len(envBuf) {
			env = envBuf[:tg.np.nslot]
		} else {
			env = make([]rval, tg.np.nslot)
		}
		for j, ct := range tg.caps {
			switch {
			case ct < 0 || !tookPart(caps, ct):
				env[j] = rval{}
			case a.tags[ct].integer:
				env[j] = rval{k: rInt, i: ints[ct]}
			default:
				env[j] = rval{k: rText, s: capText(text, caps, ct)}
			}
		}
		for _, cd := range tg.np.conds {
			if !holds(cd, env) {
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
		return rval{k: rInt, i: digitsValue(s)}
	}
	return rval{k: rText, s: s}
}

// digitsValue is the value of an integer capture's text: decimal digits, at
// most maxDigits of them (§7), which int64 holds.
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
