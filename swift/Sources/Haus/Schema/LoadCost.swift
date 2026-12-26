// The load cost of a schema (spec §14, "The load cost"): its entries, and
// the pairs of positions of its patterns. Each part is paid before the work
// it stands for, which isn't done when it would bring the cost over the
// budget. And the meter of that work (spec §14, "A meter for loading").

/// The most a schema may cost to load.
let maxLoadCost = 1 << 24

/// What one entry costs.
let entryCost = 32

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
    /// The cost that was refused, over the budget.
    private var refused = 0

    /// A definition, and what it has cost: a type (`def` is its number) with
    /// all its instances and its rule, a named pattern or a character set.
    private struct Part {
        let def: Int32?
        let name: String
        var cost: Int

        func isSame(_ p: Part) -> Bool { def != nil && def == p.def }
    }

    /// The definition that is being paid for, with what it had cost before,
    /// and the total then.
    private var current = Part(def: nil, name: "", cost: 0)
    private var since = 0
    /// The dearest before it, the dearest first: one more than are named, as
    /// it can be among them.
    private var dearest: [Part] = []
    private static let named = 3

    init(bytes: Int, allowing fixed: Int? = nil) {
        self.bytes = bytes
        most = fixed ?? 0
        isFixed = fixed != nil
    }

    var total: Int { satAdd(satMul(entryCost, entries), pairs) }

    /// What is paid from here on is for the definition `name`, which has cost
    /// `before` already.
    func enter(_ name: String, type def: Int32? = nil, before: Int = 0) {
        current.cost = satAdd(current.cost, total - since)
        if current.cost > 0 { keep(current) }
        current = Part(def: def, name: name, cost: before)
        since = total
    }

    /// Puts a definition among the dearest, if it is one, after those that
    /// cost as much.
    private func keep(_ part: Part) {
        var i = dearest.firstIndex { $0.isSame(part) } ?? dearest.count
        if i < dearest.count {
            dearest[i] = part
        } else if i <= Self.named {
            dearest.append(part)
        } else {
            i -= 1
            guard dearest[i].cost < part.cost else { return }
            dearest[i] = part
        }
        while i > 0, dearest[i - 1].cost < part.cost {
            dearest.swapAt(i - 1, i)
            i -= 1
        }
    }

    /// The message of `schema-too-large`, once ``pay(_:pairs:)`` refused a part.
    var tooLarge: String {
        let before = dearest.filter { !$0.isSame(current) }.prefix(Self.named)
            .map { "\(cutID($0.name)) (\(grouped($0.cost)))" }
        return "the schema costs too much to load: \(grouped(refused)) with \(cutID(current.name)), at most "
            + "\(grouped(maxLoadCost)) (spec §14)"
            + (before.isEmpty ? "" : ". The dearest so far: " + before.joined(separator: ", "))
    }

    /// Adds entries and pairs, unless the budget doesn't allow them.
    func pay(_ entries: Int, pairs: Int = 0) -> Bool {
        let more = (entries: satAdd(self.entries, entries), pairs: satAdd(self.pairs, pairs))
        let cost = satAdd(satMul(entryCost, more.entries), more.pairs)
        guard cost <= maxLoadCost else {
            refused = cost
            return false
        }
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

/// A number (not negative) with `,` between its thousands.
private func grouped(_ n: Int) -> String {
    let digits = String(n)
    return digits.enumerated().reduce(into: "") { out, next in
        if next.offset > 0, (digits.count - next.offset) % 3 == 0 { out.append(",") }
        out.append(next.element)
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
