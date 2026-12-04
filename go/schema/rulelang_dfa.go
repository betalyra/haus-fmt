package schema

import (
	"slices"
	"sync"
	"unicode/utf8"
)

// The states of a position automaton, cached as a DFA (spec/rules.md §9.6,
// "A binding MAY cache automaton states"): each state of the DFA is a set of
// positions that one text reaches, and a match takes one step of a table per
// character. The captures then come from the one reading, followed back from
// the end: in an unambiguous pattern each position on it has one predecessor
// in the set before. The DFA is built the first time the automaton matches,
// within a bound on its size and on the work; a pattern whose DFA would be
// larger matches with the simulation of the automaton instead.

// Bounds on a DFA: its states, its table's entries, and the edges looked at
// while building it.
const (
	maxDFAStates  = 1024
	maxDFAEntries = 1 << 16
	maxDFAWork    = 1 << 20
)

// dfa is an automaton's DFA, immutable once built. State 0 is the start.
type dfa struct {
	once   sync.Once
	ok     bool        // it was built within the bounds
	bounds []rune      // the code points where a character class starts, from 0
	ascii  [128]uint16 // the class of each ASCII character
	nclass int
	// By state and class (state × nclass + class): the next state, times
	// nclass, or -1 if no position reads the character; and the step's index
	// in backs.
	next, step []int32
	// backs gives, for each position of a step's next set, the index of its
	// predecessor in the set before and the tags crossed on the edge.
	backs [][]dback
	// By state: the index in its set of the position that may end the
	// text, -1 if none; and the tags crossed at the end.
	final, finalSeq []int32
	// single is set when every state is one position; seq then gives, by
	// entry, the tags crossed on its step.
	single bool
	seq    []int32
}

type dback struct{ from, seq int32 }

// class is the character class of r, by its code point.
func (d *dfa) class(r rune) int {
	i, found := slices.BinarySearch(d.bounds, r)
	if !found {
		i--
	}
	return i
}

// build builds the DFA of a, unless it exceeds the bounds. Two characters of
// a class are read by the same positions: the code points are cut into
// classes at the boundaries of the automaton's character sets.
func (d *dfa) build(a *automaton) {
	bounds := []rune{0}
	for _, s := range a.sets[1:] {
		for _, r := range s.ranges {
			bounds = append(bounds, r.lo, r.hi+1)
		}
	}
	slices.Sort(bounds)
	d.bounds = slices.Compact(bounds)
	d.nclass = len(d.bounds)
	if d.nclass > maxDFAEntries {
		return
	}
	for c := range d.ascii {
		d.ascii[c] = uint16(d.class(rune(c)))
	}
	ids := map[string]int32{}
	var sets [][]int32
	add := func(set []int32) int32 {
		key := string(int32Bytes(set))
		if id, ok := ids[key]; ok {
			return id
		}
		id := int32(len(sets))
		ids[key] = id
		sets = append(sets, set)
		return id
	}
	add([]int32{0})
	backIDs := map[string]int32{}
	work := 0
	type entry struct {
		to int32
		b  dback
	}
	var next []entry
	seen := make([]bool, len(a.sets))
	for s := 0; s < len(sets); s++ {
		if len(sets) > maxDFAStates || len(sets)*d.nclass > maxDFAEntries {
			return
		}
		set := sets[s]
		final, finalSeq := int32(-1), int32(0)
		for i, p := range set {
			if a.final[p] >= 0 {
				final, finalSeq = int32(i), a.final[p]
				break
			}
		}
		d.final, d.finalSeq = append(d.final, final), append(d.finalSeq, finalSeq)
		for c := range d.nclass {
			r := d.bounds[c]
			next = next[:0]
			for i, p := range set {
				work += len(a.edges[p])
				for _, e := range a.edges[p] {
					if seen[e.to] || !a.sets[e.to].has(r) {
						continue
					}
					seen[e.to] = true
					next = append(next, entry{e.to, dback{int32(i), e.seq}})
				}
			}
			if work > maxDFAWork {
				return
			}
			if len(next) == 0 {
				d.next, d.step, d.seq = append(d.next, -1), append(d.step, -1), append(d.seq, 0)
				continue
			}
			slices.SortFunc(next, func(x, y entry) int { return int(x.to - y.to) })
			to := make([]int32, len(next))
			back := make([]dback, len(next))
			for i, e := range next {
				to[i], back[i] = e.to, e.b
				seen[e.to] = false
			}
			key := string(int32Bytes(slices.Concat(to, backWords(back))))
			id, ok := backIDs[key]
			if !ok {
				id = int32(len(d.backs))
				backIDs[key] = id
				d.backs = append(d.backs, back)
			}
			d.next, d.step = append(d.next, add(to)*int32(d.nclass)), append(d.step, id)
			d.seq = append(d.seq, back[0].seq)
		}
	}
	d.ok = true
	d.single = !slices.ContainsFunc(sets, func(s []int32) bool { return len(s) > 1 })
}

func backWords(b []dback) []int32 {
	out := make([]int32, 0, 2*len(b))
	for _, x := range b {
		out = append(out, x.from, x.seq)
	}
	return out
}

// run matches text in one pass (§9.2, the match): the tags' offsets of its
// one reading in caps (2 per tag, which it fills), and whether the pattern
// accepts the text.
func (a *automaton) run(text string, caps []int32) ([]int32, bool) {
	d := &a.dfa
	d.once.Do(func() { d.build(a) })
	switch {
	case !d.ok:
		return a.simulate(text, caps)
	case len(a.tags) == 0:
		_, ok := d.walk(text)
		return caps[:0], ok
	case d.single:
		return a.runForward(text, caps)
	}
	return a.runBack(text, caps)
}

// walk walks the DFA over text: the state it ends in, times nclass, and
// whether it may end there.
func (d *dfa) walk(text string) (int32, bool) {
	next := d.next
	s := int32(0)
	for _, r := range text {
		if s = next[s+int32(d.charClass(r))]; s < 0 {
			return 0, false
		}
	}
	return s, d.final[s/int32(d.nclass)] >= 0
}

func (d *dfa) charClass(r rune) int {
	if r < 128 {
		return int(d.ascii[r])
	}
	return d.class(r)
}

// resetCaps returns caps with 2 entries per tag, each -1.
func (a *automaton) resetCaps(caps []int32) []int32 {
	if n := 2 * len(a.tags); cap(caps) < n {
		caps = make([]int32, n)
	} else {
		caps = caps[:n]
	}
	for i := range caps {
		caps[i] = -1
	}
	return caps
}

// runForward is run for a DFA whose states are single positions: the one
// reading is the path walked, and a tag crossed again overwrites its offset.
func (a *automaton) runForward(text string, caps []int32) ([]int32, bool) {
	d := &a.dfa
	caps = a.resetCaps(caps)
	next, seqs := d.next, d.seq
	s := int32(0)
	for at, r := range text {
		i := s + int32(d.charClass(r))
		if s = next[i]; s < 0 {
			return nil, false
		}
		if seq := seqs[i]; seq != 0 {
			for _, ev := range a.seqs[seq] {
				caps[ev] = int32(at)
			}
		}
	}
	s /= int32(d.nclass)
	if d.final[s] < 0 {
		return nil, false
	}
	for _, ev := range a.seqs[d.finalSeq[s]] {
		caps[ev] = int32(len(text))
	}
	return caps, true
}

// runBack is run for any DFA: the reading is followed back from the end,
// and the last time a tag is crossed is the one kept.
func (a *automaton) runBack(text string, caps []int32) ([]int32, bool) {
	d := &a.dfa
	// The entries of the table the match took, for the way back.
	var buf [64]int32
	taken := buf[:0]
	if len(text) > len(buf) {
		taken = make([]int32, 0, len(text))
	}
	ascii := true
	s := int32(0) // a state times nclass
	for _, r := range text {
		ascii = ascii && r < 128
		i := s + int32(d.charClass(r))
		if s = d.next[i]; s < 0 {
			return nil, false
		}
		taken = append(taken, i)
	}
	s /= int32(d.nclass)
	at := d.final[s]
	if at < 0 {
		return nil, false
	}
	caps = a.resetCaps(caps)
	mark := func(seq, offset int32) {
		for _, ev := range a.seqs[seq] {
			if caps[ev] < 0 {
				caps[ev] = offset
			}
		}
	}
	mark(d.finalSeq[s], int32(len(text)))
	end := len(text)
	for k := len(taken) - 1; k >= 0; k-- {
		if ascii {
			end--
		} else {
			_, size := utf8.DecodeLastRuneInString(text[:end])
			end -= size
		}
		b := d.backs[d.step[taken[k]]][at]
		mark(b.seq, int32(end))
		at = b.from
	}
	return caps, true
}
