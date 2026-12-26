package schema

import (
	"fmt"
	"slices"
	"strconv"
	"strings"

	haus "github.com/betalyra/haus-fmt/go"
)

// The load cost of a schema (spec §14, "The load cost"): its entries, and
// the pairs of positions of its patterns. Each part is paid before the work
// it stands for, which isn't done when it would bring the cost over the
// budget. And a meter of that work (§14, "A meter for loading"), which no
// schema exceeds unless loading does work that nothing counts.

// maxLoadCost is the most a schema may cost to load, and entryCost what one
// entry costs.
const (
	maxLoadCost = 1 << 24
	entryCost   = 32
)

// loadCost is what a schema costs to load: the entries of its types and
// rules, and the sum of P × (P + R) over the uses of patterns
// (spec/rules.md §7.3).
type loadCost struct{ entries, pairs int64 }

func (c loadCost) total() int64 { return sadd(smul(entryCost, c.entries), c.pairs) }

// with is the cost with entries and pairs more.
func (c loadCost) with(entries, pairs int64) loadCost {
	return loadCost{sadd(c.entries, entries), sadd(c.pairs, pairs)}
}

// paid is a type, named pattern or character set of a file, and what was paid
// for it.
type paid struct {
	unit int
	name string
	cost int64
}

func (p paid) is(o paid) bool { return p.unit == o.unit && p.name == o.name }

// maxDearest is how many of the dearest definitions a message names.
const maxDearest = 3

// grouped is a number for a message, a comma between its thousands.
func grouped(n int64) string {
	s := strconv.FormatInt(n, 10)
	for i := len(s) - 3; i > 0; i -= 3 {
		s = s[:i] + "," + s[i:]
	}
	return s
}

// The steps that loading may take: stepsToLoad for each byte of the schema's
// files and each unit of its cost (over twice the most measured, 4.9, of
// patterns whose DFA is as large as their cost allows), and moreStepsToLoad
// beyond those.
const (
	stepsToLoad     = 16
	moreStepsToLoad = 1 << 16
)

// tooManySteps is the message of a load that step-budget stops.
const tooManySteps = "loading takes more steps than any schema needs: a mistake in this package, please report it"

// loadBudget is what a load has paid so far: the cost of the schema, and that of
// the standard modules it imports, which doesn't count in it; and the steps
// it may still take. Once they are used up, every further step is refused.
type loadBudget struct {
	schema, standard loadCost
	stepsLeft        int64
	steps            int64 // for each byte and each unit of the cost: stepsToLoad, but in tests

	over int64 // the cost that was over the budget, if one was
	now  paid  // the definition that is paid for
	// dearest is the dearest before it, dearest first: one more than a message
	// names, as the one paid for now can be among them.
	dearest []paid
}

// newLoadBudget is the budget of files of so many bytes.
func newLoadBudget(bytes, steps int64) *loadBudget {
	return &loadBudget{stepsLeft: sadd(smul(steps, bytes), moreStepsToLoad), steps: steps}
}

// of is the cost of the schema, or of its standard modules.
func (b *loadBudget) of(standard bool) *loadCost {
	if standard {
		return &b.standard
	}
	return &b.schema
}

// pay adds to a cost before the work that is for, and reports whether the
// budget allows it.
func (b *loadBudget) pay(standard bool, entries, pairs int64) bool {
	cost := b.of(standard)
	more := cost.with(entries, pairs)
	total := more.total()
	if total > maxLoadCost {
		b.over = total
		return false
	}
	added := total - cost.total()
	if !standard {
		b.now.cost += added
	}
	*cost = more
	b.stepsLeft += b.steps * added
	return true
}

// turn says that what is paid from here on is for the definition name of the
// file unit, for which so many entries are paid already.
func (b *loadBudget) turn(unit int, name string, entries int64) {
	next, done := paid{unit, name, smul(entryCost, entries)}, b.now
	if done.is(next) {
		return
	}
	b.now = next
	if n := len(b.dearest); done.cost == 0 || n > maxDearest && done.cost <= b.dearest[n-1].cost {
		return // most definitions
	}
	b.dearest = slices.DeleteFunc(b.dearest, done.is)
	place := slices.IndexFunc(b.dearest, func(p paid) bool { return p.cost < done.cost })
	if place < 0 {
		place = len(b.dearest)
	}
	b.dearest = slices.Insert(b.dearest, place, done)
	b.dearest = b.dearest[:min(len(b.dearest), maxDearest+1)]
}

// tooCostly is the message of schema-too-large.
func (b *loadBudget) tooCostly() string {
	msg := fmt.Sprintf("the schema costs too much to load: %s with %s, at most %s (spec §14)",
		grouped(b.over), quote(b.now.name), grouped(maxLoadCost))
	var others []string
	for _, p := range b.dearest {
		if !p.is(b.now) && len(others) < maxDearest {
			others = append(others, fmt.Sprintf("%s (%s)", quote(p.name), grouped(p.cost)))
		}
	}
	if len(others) == 0 {
		return msg
	}
	return msg + ". The dearest so far: " + strings.Join(others, ", ")
}

// step counts n steps, before they are taken: a turn of a loop each, or an
// operation on a row of a pattern's states (spec/rules.md §9.6). It reports
// whether they are allowed.
func (b *loadBudget) step(n int) bool {
	b.stepsLeft -= int64(n)
	return b.stepsLeft >= 0
}

// exceeded is the error of a load that took too many steps, or nil.
func (b *loadBudget) exceeded(u, pos int) *fail {
	if b.stepsLeft >= 0 {
		return nil
	}
	return failIn(u, pos, haus.CodeStepBudget, "%s", tooManySteps)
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
