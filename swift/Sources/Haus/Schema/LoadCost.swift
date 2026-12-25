// The load cost of a schema (spec §14, "The load cost"): its entries, and
// the pairs of positions of its patterns. Each part is paid before the work
// it stands for, which isn't done when it would bring the cost over the
// budget.

/// The most a schema may cost to load.
let maxLoadCost = 1 << 24

/// What one entry costs.
let entryCost = 32

/// The message of `schema-too-large`.
let tooCostly =
    "the schema costs more than \(maxLoadCost) to load: \(entryCost) for each type, member, instance and node of its "
    + "rules, and P × (P + R) for each pattern of P positions"

/// What a schema costs to load: the entries of its types and rules, and the
/// sum of P × (P + R) over the uses of patterns (spec/rules.md §7.3).
struct LoadCost: Sendable {
    private(set) var entries = 0
    private(set) var pairs = 0

    var total: Int { satAdd(satMul(entryCost, entries), pairs) }

    /// Adds entries and pairs, unless the budget doesn't allow them.
    mutating func pay(_ entries: Int, pairs: Int = 0) -> Bool {
        var more = self
        more.entries = satAdd(more.entries, entries)
        more.pairs = satAdd(more.pairs, pairs)
        guard more.total <= maxLoadCost else { return false }
        self = more
        return true
    }
}

/// Where counts stop growing: far above every limit.
let satMax = 1 << 60

/// The sum of two counts (not negative), at most ``satMax``.
func satAdd(_ a: Int, _ b: Int) -> Int { a >= satMax - b ? satMax : a + b }

/// The product of two counts (not negative), at most ``satMax``.
func satMul(_ a: Int, _ b: Int) -> Int {
    if a == 0 || b == 0 { return 0 }
    return a >= satMax / b ? satMax : a * b
}
