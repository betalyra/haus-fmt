// The load cost of a schema (spec §14, "The load cost"): its entries, and
// the pairs of positions of its patterns. Each part is paid before the work
// it stands for, which isn't done when it would bring the cost over the
// budget. And the meter of that work (spec §14, "A meter for loading").

/// The most a schema may cost to load.
let maxLoadCost = 1 << 24

/// What one entry costs.
let entryCost = 32

/// The message of `schema-too-large`.
let tooCostly =
    "the schema costs more than \(maxLoadCost) to load: \(entryCost) for each type, member, instance and node of its "
    + "rules, and P × (P + R) for each pattern of P positions"

/// The most steps that loading takes for each byte of the schema's files and
/// each unit of its load cost: over twice the most measured, 3.8, of patterns
/// of 30 wide ranges and a set of 9,000 runs in all of them.
private let stepsPerUnit = 8

/// Steps that any schema may take besides.
private let freeSteps = 65_536

/// The message of `step-budget`.
let tooManySteps =
    "loading took more steps than this schema may take: a mistake in the binding, please report it"

/// What a schema costs to load: the entries of its types and rules, and the
/// sum of P × (P + R) over the uses of patterns (spec/rules.md §7.3); and the
/// steps that loading it took.
final class LoadCost {
    private(set) var entries = 0
    private(set) var pairs = 0
    /// The length of the schema's files.
    let bytes: Int
    private(set) var steps = 0
    /// Whether loading took more steps than any schema needs: it stops.
    private(set) var isOver = false
    /// The steps allowed when that was last worked out.
    private var most: Int
    /// Whether that many are allowed, whatever the schema: for tests.
    private let isFixed: Bool

    init(bytes: Int, allowing fixed: Int? = nil) {
        self.bytes = bytes
        most = fixed ?? 0
        isFixed = fixed != nil
    }

    var total: Int { satAdd(satMul(entryCost, entries), pairs) }

    /// Adds entries and pairs, unless the budget doesn't allow them.
    func pay(_ entries: Int, pairs: Int = 0) -> Bool {
        let more = (entries: satAdd(self.entries, entries), pairs: satAdd(self.pairs, pairs))
        guard satAdd(satMul(entryCost, more.entries), more.pairs) <= maxLoadCost else { return false }
        (self.entries, self.pairs) = more
        return true
    }

    /// Counts turns of the loops that load; false once there are too many,
    /// which is a mistake in this package.
    @discardableResult
    func step(_ turns: Int) -> Bool {
        steps += turns
        guard steps > most else { return true }
        if !isFixed { most = stepsPerUnit * (bytes + total) + freeSteps }
        if steps > most { isOver = true }
        return !isOver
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
