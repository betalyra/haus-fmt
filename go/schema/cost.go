package schema

import haus "github.com/betalyra/haus-fmt/go"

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

// pay adds entries and pairs, and reports whether the budget allows them.
func (c *loadCost) pay(entries, pairs int64) bool {
	more := loadCost{sadd(c.entries, entries), sadd(c.pairs, pairs)}
	if more.total() > maxLoadCost {
		return false
	}
	*c = more
	return true
}

// tooCostly is the message of schema-too-large.
const tooCostly = "the schema costs more than 16777216 to load: 32 for each type, member, instance and node of its rules, " +
	"and P × (P + R) for each pattern of P positions"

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
	before := cost.total()
	if !cost.pay(entries, pairs) {
		return false
	}
	b.stepsLeft += b.steps * (cost.total() - before)
	return true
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
