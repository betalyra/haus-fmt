package schema

// The load cost of a schema (spec §14, "The load cost"): its entries, and
// the pairs of positions of its patterns. Each part is paid before the work
// it stands for, which isn't done when it would bring the cost over the
// budget.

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
