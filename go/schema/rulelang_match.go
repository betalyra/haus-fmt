package schema

import (
	"encoding/binary"
	"math/bits"
	"slices"
	"unicode/utf8"
)

// Matching a text with a pattern's automaton in one pass, one path for each
// live position (spec/rules.md §9.6). For a live state and a character, the
// states after it that read the character are the and of two rows. Sets of
// live states are cached as the states of a DFA, made when the schema is
// loaded, if all of them fit a bound that the pattern's cost gives; else the
// text is matched on the rows.

// mark is a place in a text: its byte, and how many characters are before it.
type mark struct{ at, char int }

var noMark = mark{-1, -1}

// marksOnStack is how many marks a match keeps on the stack: two for each tag.
const marksOnStack = 40

func resetMarks(marks []mark, tags int) []mark {
	if n := 2 * tags; n <= cap(marks) {
		marks = marks[:n]
	} else {
		marks = make([]mark, n)
	}
	for i := range marks {
		marks[i] = noMark
	}
	return marks
}

// ── the tags crossed ─────────────────────────────────────────

// entered is a state entered, with the tags crossed on the way to it.
type entered struct{ state, events int32 }

// cross finds the tags crossed between each state and those after it, as
// links finds the states: no tag stands in a repetition, so they are the
// same however the one leads to the other (§9.6). Only those of wanted
// count.
func (a *automaton) cross(x *expansion, wanted events, budget *loadBudget) {
	if len(a.tags) == 0 || wanted == (events{}) {
		return
	}
	a.events = []events{{}}
	numbers := map[events]int32{{}: 0}
	number := func(e events) int32 {
		e = events{e.open.and(wanted.open), e.closed.and(wanted.closed)}
		n, ok := numbers[e]
		if !ok {
			n = int32(len(a.events))
			numbers[e] = n
			a.events = append(a.events, e)
		}
		return n
	}
	// behind is the states l, with the tags e crossed before.
	behind := func(e events, l []entered) []entered {
		if number(e) == 0 {
			return l
		}
		budget.step(len(l))
		out := make([]entered, len(l))
		last, joined := int32(-1), int32(0)
		for i, y := range l {
			if y.events != last {
				last, joined = y.events, number(e.or(a.events[y.events]))
			}
			out[i] = entered{y.state, joined}
		}
		return out
	}
	mark, stamp := make([]int32, a.states), int32(0)
	or := func(p, q []entered) []entered {
		switch {
		case len(p) == 0:
			return q
		case len(q) == 0:
			return p
		}
		budget.step(len(p) + len(q))
		stamp++
		for _, y := range p {
			mark[y.state] = stamp
		}
		out := append(make([]entered, 0, len(p)+len(q)), p...)
		for _, y := range q {
			if mark[y.state] != stamp {
				out = append(out, y)
			}
		}
		return out
	}
	first := make([][]entered, len(x.parts))
	budget.step(2 * len(x.parts)) // bottom up, and top down
	for i := range x.parts {
		p := &x.parts[i]
		switch p.kind {
		case partPos:
			first[i] = []entered{{p.a + 1, 0}}
		case partSeq:
			first[i] = first[p.a]
			if x.parts[p.a].empty {
				first[i] = or(first[p.a], behind(x.parts[p.a].ev, first[p.b]))
			}
		case partAlt:
			first[i] = or(first[p.a], first[p.b])
		case partOpt, partStar:
			first[i] = first[p.a]
		case partTag:
			first[i] = behind(events{open: oneTag(int(p.b))}, first[p.a])
		}
	}
	a.crossed = make([]int32, a.states*a.states)
	a.atEnd = make([]int32, a.states)
	after := make([][]entered, len(x.parts))
	ends := make([]int32, len(x.parts)) // the tags crossed to the end of the text; -1 if it can't end there
	for i := range ends {
		ends[i] = -1
	}
	ends[x.root] = 0
	atEnd := func(e events, end int32) int32 {
		if end < 0 {
			return end
		}
		return number(e.or(a.events[end]))
	}
	for i := x.root; i >= 0; i-- {
		p := &x.parts[i]
		switch p.kind {
		case partPos:
			budget.step(len(after[i]))
			for _, y := range after[i] {
				a.crossed[(int(p.a)+1)*a.states+int(y.state)] = y.events
			}
			a.atEnd[p.a+1] = max(ends[i], 0)
		case partSeq:
			after[p.b], ends[p.b] = after[i], ends[i]
			after[p.a] = first[p.b]
			if b := &x.parts[p.b]; b.empty {
				after[p.a], ends[p.a] = or(first[p.b], behind(b.ev, after[i])), atEnd(b.ev, ends[i])
			}
		case partAlt:
			after[p.a], ends[p.a] = after[i], ends[i]
			after[p.b], ends[p.b] = after[i], ends[i]
		case partOpt:
			after[p.a], ends[p.a] = after[i], ends[i]
		case partStar:
			after[p.a], ends[p.a] = or(first[p.a], after[i]), ends[i]
		case partTag:
			closing := events{closed: oneTag(int(p.b))}
			after[p.a], ends[p.a] = behind(closing, after[i]), atEnd(closing, ends[i])
		}
	}
	for _, y := range first[x.root] {
		a.crossed[y.state] = y.events
	}
	if x.parts[x.root].empty {
		a.atEnd[0] = number(x.parts[x.root].ev)
	}
}

// ── the DFA ──────────────────────────────────────────────────

// dfa is an automaton's DFA. State 0 is the start.
type dfa struct {
	ascii   [128]int32 // the class of each ASCII character
	classes int
	// By state and class (state × classes + class): the next state, times
	// classes, or -1 if no position reads the character; and the step's
	// index in backs, when there are tags.
	next, step []int32
	// backs gives, for each state of a step's next set, the index of the one
	// it comes from in the set before, and the tags crossed.
	backs [][]back
	// By state: the index in its set of the state that may end the text, -1
	// if none; and the tags crossed at the end.
	final, atEnd []int32
	// forward is set when every state is one position: by state and class,
	// the next state and the tags crossed.
	forward []dfaStep
}

type back struct{ from, events int32 }

type dfaStep struct{ next, events int32 }

// class is the class of a character, by its code point.
func (a *automaton) class(r rune) int {
	i, found := slices.BinarySearch(a.bounds, r)
	if !found {
		i--
	}
	return i
}

// maxDFAEntries is the most entries of a DFA's table.
const maxDFAEntries = 1 << 16

// makeDFA makes the DFA, unless its table has more entries, or takes more
// steps to make, than cost.
func (a *automaton) makeDFA(cost int64, budget *loadBudget) {
	d := &dfa{classes: len(a.bounds)}
	most := int(min(cost, maxDFAEntries))
	if d.classes > most {
		return
	}
	budget.step(len(d.ascii))
	for r := range d.ascii {
		d.ascii[r] = int32(a.class(rune(r)))
	}
	words := a.targets.words
	numbers := map[string]int32{}
	var sets [][]int32
	key := make([]byte, 0, 8*words)
	add := func(row []uint64) int32 {
		key = key[:0]
		for _, w := range row {
			key = binary.LittleEndian.AppendUint64(key, w)
		}
		if n, ok := numbers[string(key)]; ok {
			return n
		}
		n := int32(len(sets))
		numbers[string(key)] = n
		var set []int32
		for w, word := range row {
			for ; word != 0; word &= word - 1 {
				set = append(set, int32(w*64+bits.TrailingZeros64(word)))
			}
		}
		sets = append(sets, set)
		return n
	}
	row := make([]uint64, words)
	row[0] = 1
	add(row)
	single := true
	work := int64(0)
	for s := 0; s < len(sets); s++ {
		if len(sets)*d.classes > most {
			return
		}
		set := sets[s]
		single = single && len(set) == 1
		final, atEnd := int32(-1), int32(0)
		for i, p := range set {
			if has(a.final, p) {
				final = int32(i)
				if a.atEnd != nil {
					atEnd = a.atEnd[p]
				}
			}
		}
		d.final, d.atEnd = append(d.final, final), append(d.atEnd, atEnd)
		for class := range d.classes {
			if work += int64(len(set) * words); work > 4*cost {
				return
			}
			if !budget.step(1 + len(set)) {
				return
			}
			clear(row)
			read := uint64(0)
			for _, p := range set {
				for w, word := range a.targets.row(int(p)) {
					row[w] |= word & a.reads.row(class)[w]
					read |= row[w]
				}
			}
			if read == 0 {
				d.next = append(d.next, -1)
				continue
			}
			next := add(row)
			work += int64(len(sets[next]))
			d.next = append(d.next, next*int32(d.classes))
		}
	}
	a.dfa = d
	if a.crossed == nil {
		return
	}
	// The tags: in an unambiguous pattern each state is entered from one of
	// the set before.
	place := make([]int32, a.states) // where a state is in the set after the step
	for i, next := range d.next {
		s, class := i/d.classes, i%d.classes
		if next < 0 {
			d.step = append(d.step, -1)
			if single {
				d.forward = append(d.forward, dfaStep{-1, 0})
			}
			continue
		}
		to := sets[next/int32(d.classes)]
		if !budget.step(1 + len(to) + len(sets[s])) {
			return
		}
		b := make([]back, len(to))
		for j, q := range to {
			place[q] = int32(j)
		}
		reads := a.reads.row(class)
		for k, p := range sets[s] {
			for w, word := range a.targets.row(int(p)) {
				for word &= reads[w]; word != 0; word &= word - 1 {
					q := w*64 + bits.TrailingZeros64(word)
					b[place[q]] = back{int32(k), a.crossed[int(p)*a.states+q]}
				}
			}
		}
		if single {
			d.forward = append(d.forward, dfaStep{next, b[0].events})
			continue
		}
		d.step = append(d.step, int32(len(d.backs)))
		d.backs = append(d.backs, b)
	}
}

// ── matching ─────────────────────────────────────────────────

// run matches text in one pass (§9.2, the match): whether the pattern
// accepts it, and the marks of the tags of its one reading, two for each: where
// it opens and where it closes.
func (a *automaton) run(text string, marks []mark) ([]mark, bool) {
	switch {
	case a.dfa == nil:
		return a.simulate(text, marks)
	case a.crossed == nil:
		return resetMarks(marks, len(a.tags)), a.accepts(text)
	case a.dfa.forward != nil:
		return a.runForward(text, marks)
	}
	return a.runBack(text, marks)
}

// setMarks notes the place where the tags e are crossed.
func setMarks(marks []mark, e events, m mark) {
	for i := range e.open {
		for w := e.open[i]; w != 0; w &= w - 1 {
			marks[2*(i*64+bits.TrailingZeros64(w))] = m
		}
		for w := e.closed[i]; w != 0; w &= w - 1 {
			marks[2*(i*64+bits.TrailingZeros64(w))+1] = m
		}
	}
}

func (a *automaton) accepts(text string) bool {
	d := a.dfa
	s, at := int32(0), 0
	for ; at < len(text) && text[at] < utf8.RuneSelf; at++ {
		if s = d.next[s+d.ascii[text[at]]]; s < 0 {
			return false
		}
	}
	for at < len(text) {
		class, size := a.classAt(text, at)
		if s = d.next[s+class]; s < 0 {
			return false
		}
		at += size
	}
	return d.final[s/int32(d.classes)] >= 0
}

// classAt is the class of the character at text[at], and its size.
func (a *automaton) classAt(text string, at int) (class int32, size int) {
	if b := text[at]; b < utf8.RuneSelf {
		return a.dfa.ascii[b], 1
	}
	r, size := utf8.DecodeRuneInString(text[at:])
	return int32(a.class(r)), size
}

// runForward is run for a DFA whose states are single positions: the one
// reading is the path walked.
func (a *automaton) runForward(text string, marks []mark) ([]mark, bool) {
	d := a.dfa
	marks = resetMarks(marks, len(a.tags))
	s, at := int32(0), 0
	// A byte a character up to the first beyond ASCII, then by characters.
	for ; at < len(text) && text[at] < utf8.RuneSelf; at++ {
		t := d.forward[s+d.ascii[text[at]]]
		if s = t.next; s < 0 {
			return nil, false
		}
		if t.events != 0 {
			setMarks(marks, a.events[t.events], mark{at, at})
		}
	}
	char := at
	for ; at < len(text); char++ {
		class, size := a.classAt(text, at)
		t := d.forward[s+class]
		if s = t.next; s < 0 {
			return nil, false
		}
		if t.events != 0 {
			setMarks(marks, a.events[t.events], mark{at, char})
		}
		at += size
	}
	s /= int32(d.classes)
	if d.final[s] < 0 {
		return nil, false
	}
	setMarks(marks, a.events[d.atEnd[s]], mark{at, char})
	return marks, true
}

// runBack is run for any DFA: the reading is followed back from the end.
func (a *automaton) runBack(text string, marks []mark) ([]mark, bool) {
	d := a.dfa
	// The entries of the table the match took, for the way back: room for more
	// only as the text is read, since most texts that don't match end early.
	var buf [64]int32
	taken := buf[:0]
	s := int32(0)
	for at := 0; at < len(text); {
		class, size := a.classAt(text, at)
		i := s + class
		if s = d.next[i]; s < 0 {
			return nil, false
		}
		if len(taken) == cap(taken) {
			taken = slices.Grow(taken, min(max(len(taken), 1024), len(text)-at))
		}
		taken = append(taken, i)
		at += size
	}
	s /= int32(d.classes)
	from := d.final[s]
	if from < 0 {
		return nil, false
	}
	marks = resetMarks(marks, len(a.tags))
	setMarks(marks, a.events[d.atEnd[s]], mark{len(text), len(taken)})
	end := len(text)
	for char := len(taken) - 1; char >= 0; char-- {
		_, size := utf8.DecodeLastRuneInString(text[:end])
		end -= size
		b := d.backs[d.step[taken[char]]][from]
		if b.events != 0 {
			setMarks(marks, a.events[b.events], mark{end, char})
		}
		from = b.from
	}
	return marks, true
}

// acceptsOnRows is accepts without a DFA: the set of live states is a row
// itself.
func (a *automaton) acceptsOnRows(text string) bool {
	words := a.targets.words
	if words == 1 {
		return a.acceptsOnWords(text)
	}
	var bufs [2][16]uint64
	live, next := bufs[0][:], bufs[1][:]
	if words > len(live) {
		live, next = make([]uint64, words), make([]uint64, words)
	}
	live, next = live[:words], next[:words]
	live[0] = 1
	for _, r := range text {
		clear(next)
		for w, word := range live {
			for ; word != 0; word &= word - 1 {
				for i, after := range a.targets.row(w*64 + bits.TrailingZeros64(word)) {
					next[i] |= after
				}
			}
		}
		some := uint64(0)
		for i, reads := range a.reads.row(a.class(r)) {
			next[i] &= reads
			some |= next[i]
		}
		if some == 0 {
			return false
		}
		live, next = next, live
	}
	for i, final := range a.final {
		if live[i]&final != 0 {
			return true
		}
	}
	return false
}

// acceptsOnWords is acceptsOnRows for rows of one word.
func (a *automaton) acceptsOnWords(text string) bool {
	targets := a.targets.bits
	live := uint64(1)
	for _, r := range text {
		next := uint64(0)
		for ; live != 0; live &= live - 1 {
			next |= targets[bits.TrailingZeros64(live)]
		}
		if live = next & a.reads.bits[a.class(r)]; live == 0 {
			return false
		}
	}
	return live&a.final[0] != 0
}

// livePath is a live state, and the last crossing on the way to it.
type livePath struct{ state, last int32 }

// crossing is a place where a path crossed tags, and the one before it (-1
// for none): paths share what they have in common.
type crossing struct {
	before, events int32
	at             mark
}

// trail is the crossings of the live paths, each after the one before it on
// its path. Those of paths that ended are dropped when there are many, so
// it stays in proportion to what the live paths crossed, however long the
// text is (§9.6).
type trail struct {
	log []crossing
	// full is the length at which the crossings of ended paths are dropped.
	full int
}

// minTrail is the fewest crossings kept before any are dropped.
const minTrail = 4096

// compact drops the crossings that no live path took, once there are many: in
// all a constant times the crossings made.
func (t *trail) compact(live []livePath) {
	if len(t.log) < max(t.full, minTrail) {
		return
	}
	// By crossing: its new index and one, or 0 if no live path took it.
	moved := make([]int32, len(t.log))
	for _, p := range live {
		for i := p.last; i >= 0 && moved[i] == 0; i = t.log[i].before {
			moved[i] = 1
		}
	}
	index := func(i int32) int32 {
		if i < 0 {
			return i
		}
		return moved[i] - 1
	}
	kept := t.log[:0]
	for i, c := range t.log {
		if moved[i] != 0 {
			c.before = index(c.before)
			kept = append(kept, c)
			moved[i] = int32(len(kept))
		}
	}
	for i := range live {
		live[i].last = index(live[i].last)
	}
	t.log, t.full = kept, 4*len(kept)
}

// simulate is run on the rows of the automaton: with tags, one path for each
// live state.
func (a *automaton) simulate(text string, marks []mark) ([]mark, bool) {
	if a.crossed == nil {
		return resetMarks(marks, len(a.tags)), a.acceptsOnRows(text)
	}
	var bufs [2][32]livePath // at most as many as the pattern is wide (§7.5)
	live, next := append(bufs[0][:0], livePath{0, -1}), bufs[1][:0]
	var crossed trail
	char := 0
	for at, r := range text {
		reads := a.reads.row(a.class(r))
		next = next[:0]
		for _, p := range live {
			for w, word := range a.targets.row(int(p.state)) {
				for word &= reads[w]; word != 0; word &= word - 1 {
					q := livePath{int32(w*64 + bits.TrailingZeros64(word)), p.last}
					if e := a.crossed[int(p.state)*a.states+int(q.state)]; e != 0 {
						crossed.log = append(crossed.log, crossing{p.last, e, mark{at, char}})
						q.last = int32(len(crossed.log) - 1)
					}
					next = append(next, q)
				}
			}
		}
		if len(next) == 0 {
			return nil, false
		}
		live, next = next, live
		crossed.compact(live)
		char++
	}
	for _, p := range live {
		if !has(a.final, p.state) {
			continue
		}
		marks = resetMarks(marks, len(a.tags))
		setMarks(marks, a.events[a.atEnd[p.state]], mark{len(text), char})
		for i := p.last; i >= 0; i = crossed.log[i].before {
			setMarks(marks, a.events[crossed.log[i].events], crossed.log[i].at)
		}
		return marks, true
	}
	return nil, false
}
