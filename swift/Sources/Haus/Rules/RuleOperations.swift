// The operations that the conditions of a clause compile to (spec/rules.md
// §7.2): equal ones are one, each distinct call is compiled once, and what
// the 64-bit check finds of an integer (§6.5) is found when its operation is
// made.

/// An interval of integers (§6.5).
struct RuleInterval: Hashable, Sendable {
    var low: Int64
    var high: Int64
}

/// The largest length in the 64-bit check: the default text limit (§6.5).
let maxRuleLength: Int64 = 16_777_216

/// A value of a clause: an argument, a capture, a literal, or the result of
/// an operation on values before it.
struct RuleValue {
    enum Source {
        /// The literal a.
        case literal
        /// The binder name `owner`.
        case binder
        case capture
        case operation
    }

    let source: Source
    var kind: RuleKind
    /// The argument whose characters it holds, or -1.
    var owner: Int32 = -1
    /// An integer's interval.
    var interval = RuleInterval(low: 0, high: 0)

    // An operation: its operands, but for a set and the literal of `??`, which are b.
    var op = ExprOp.number
    var a: Int32 = 0
    var b: Int32 = 0
    var c: Int32 = 0

    /// Whether all it depends on is literals of the schema: a condition or an
    /// integer whose value, `result`, is known when the schema is loaded.
    var isConstant = false
    var result: Int64 = 0
    /// Whether a condition's result needs it.
    var isUsed = false
    /// Whether one needs to know if it, a capture, took part.
    var isAsked = false

    /// Its operands that are values.
    var operands: ArraySlice<Int32> { [a, b, c].prefix(op.values) }
}

extension ExprOp {
    /// How many operands of the operation are values.
    var values: Int {
        switch self {
        case .not, .neg, .len, .has, .orElse, .inSet: 1
        case .inRange, .choose: 3
        default: 2
        }
    }

    var isComparison: Bool { (ExprOp.eq.rawValue...ExprOp.ge.rawValue).contains(rawValue) }

    /// Whether a comparison holds for operands that compare as `order`:
    /// below 0, 0 or above 0.
    @inline(__always)
    func holds(_ order: Int) -> Bool {
        switch self {
        case .eq: order == 0
        case .ne: order != 0
        case .lt: order < 0
        case .le: order <= 0
        case .gt: order > 0
        default: order >= 0
        }
    }

    /// The result of an operation on integers and conditions (0 or 1), which
    /// the 64-bit check has shown to fit.
    @inline(__always)
    func result(_ a: Int64, _ b: Int64, _ c: Int64) -> Int64 {
        switch self {
        case .neg: 0 &- a
        case .not: 1 &- a
        case .add: a &+ b
        case .sub: a &- b
        case .mul: a &* b
        case .div: floorDiv(a, b)
        case .mod: floorMod(a, b)
        case .and: a & b
        case .or: a | b
        case .eq: a == b ? 1 : 0
        case .ne: a != b ? 1 : 0
        case .lt: a < b ? 1 : 0
        case .le: a <= b ? 1 : 0
        case .gt: a > b ? 1 : 0
        case .ge: a >= b ? 1 : 0
        case .inRange: b <= a && a <= c ? 1 : 0
        default: a != 0 ? b : c
        }
    }
}

/// `a` divided by `k`, a positive literal, rounded down.
@inline(__always)
func floorDiv(_ a: Int64, _ k: Int64) -> Int64 {
    guard k > 0 else { return 0 }
    let q = a / k
    return a % k < 0 ? q - 1 : q
}

@inline(__always)
func floorMod(_ a: Int64, _ k: Int64) -> Int64 {
    guard k > 0 else { return 0 }
    let m = a % k
    return m < 0 ? m + k : m
}

/// Compiles the conditions of one clause, of one named pattern, or an end of
/// a capture's range, to operations.
final class OperationBuilder {
    private struct Key: Hashable {
        let op: ExprOp
        let a: Int32
        let b: Int32
        let c: Int32
    }

    private struct CallKey: Hashable {
        let function: Int32
        let args: [Int32]
    }

    private unowned let checker: RuleChecker
    var values: [RuleValue] = []
    private var operations: [Key: Int32] = [:]
    private var literals: [Int32: Int32] = [:]
    /// The distinct calls so far, and what they gave.
    private var calls: [CallKey: Int32] = [:]
    /// Whether calls are paid for: not where they were already.
    private var pays = true

    init(_ checker: RuleChecker) { self.checker = checker }

    func add(_ v: RuleValue) -> Int32 {
        values.append(v)
        return Int32(values.count - 1)
    }

    /// Runs `body` with distinct calls of its own, which are paid for already.
    func withPaidCalls(_ body: () throws(SchemaFailure) -> Void) throws(SchemaFailure) {
        let before = calls
        (calls, pays) = ([:], false)
        defer { (calls, pays) = (before, true) }
        try body()
    }

    private func literal(_ i: Int32) -> Int32 {
        if let v = literals[i] { return v }
        let x = checker.literals[i]
        let v = add(
            RuleValue(
                source: .literal, kind: x.text == nil ? .integer : .text,
                interval: RuleInterval(low: x.int, high: x.int), a: i, isConstant: true, result: x.int))
        literals[i] = v
        return v
    }

    /// The value of an expression, the names of its scope standing for the
    /// values `variables`. Each distinct call is paid for before its body is
    /// compiled.
    func compile(_ f: FlatExpr, _ variables: [Int32] = []) throws(SchemaFailure) -> Int32 {
        struct Call {
            let expr: FlatExpr
            var key: CallKey?
            /// Where the values of its nodes start in `made`.
            let base: Int
            var params: [Int32] = []
        }
        try checker.step(f.size, at: f.nodes.last?.pos ?? 0)
        var under = [Call(expr: f, base: 0)]
        var made: [Int32] = []
        while let x = under.last {
            let next = made.count - x.base
            if next == x.expr.nodes.count {
                let v = made[made.count - 1]
                guard let key = x.key else { return v }
                calls[key] = v
                made.removeLast(next)
                made.append(v)
                under.removeLast()
                continue
            }
            let n = x.expr.nodes[next]
            // Where an error is reported: in the definition itself.
            let pos = under.count > 1 ? f.nodes[under[1].base].pos : n.pos
            func of(_ i: Int32) -> Int32 { made[x.base + Int(i)] }
            let v: Int32
            switch n.op {
            case .number, .text: v = literal(n.a)
            case .param: v = x.params[Int(n.a)]
            case .variable: v = variables[Int(n.a)]
            case .paren: v = of(n.a)
            case .has: v = operation(.has, variables[Int(n.a)], 0, 0, pos)
            case .orElse: v = operation(.orElse, variables[Int(n.a)], n.b, 0, pos)
            case .inSet: v = operation(.inSet, of(n.a), checker.sets[Int(n.b)].same, 0, pos)
            case .call:
                let args = n.args.map(of)
                for a in args { checkFits(a, pos) }
                let key = CallKey(function: n.a, args: args)
                guard let known = calls[key] else {
                    let body = checker.functions[Int(n.a)].body
                    if pays { try checker.pay(body.size, at: pos) }
                    try checker.step(body.size, at: pos)
                    under.append(Call(expr: body, key: key, base: made.count, params: args))
                    continue
                }
                v = known
            default:
                let count = n.op.values
                v = operation(n.op, of(n.a), count > 1 ? of(n.b) : 0, count > 2 ? of(n.c) : 0, pos)
            }
            made.append(v)
        }
        return 0
    }

    /// Notes an integer literal that doesn't fit 64 bits, used as an integer.
    func checkFits(_ v: Int32, _ pos: Int) {
        let x = values[Int(v)]
        if case .literal = x.source, x.kind == .integer, !checker.literals[x.a].fits { checker.overflows(pos) }
    }

    /// The operation on the operands: the one there is, or a new one, with its
    /// interval, and its result if that depends on literals only.
    private func operation(_ op: ExprOp, _ a: Int32, _ b: Int32, _ c: Int32, _ pos: Int) -> Int32 {
        let key = Key(op: op, a: a, b: b, c: c)
        if let v = operations[key] { return v }
        var v = RuleValue(source: .operation, kind: .condition, op: op, a: a, b: b, c: c)
        if !v.operands.contains(where: { values[Int($0)].kind.isComparedOnly }) {
            for o in v.operands { checkFits(o, pos) }
            if op == .inSet, values[Int(a)].kind == .integer,
                checker.sets[Int(b)].elements.contains(where: { checker.literals[$0.literal].element == nil })
            {
                checker.overflows(pos)
            }
        }
        func interval(_ i: Int32) -> RuleInterval { values[Int(i)].interval }
        let x = interval(a)
        var found: RuleInterval? = RuleInterval(low: 0, high: 0)
        switch op {
        case .neg:
            v.kind = .integer
            found = x.low == .min ? nil : RuleInterval(low: -x.high, high: -x.low)
        case .add:
            v.kind = .integer
            let y = interval(b)
            found = RuleInterval(x.low.addingReportingOverflow(y.low), x.high.addingReportingOverflow(y.high))
        case .sub:
            v.kind = .integer
            let y = interval(b)
            found = RuleInterval(
                x.low.subtractingReportingOverflow(y.high), x.high.subtractingReportingOverflow(y.low))
        case .mul:
            v.kind = .integer
            // One of them is a literal, a single value: each end times it.
            let y = interval(b)
            let (k, ends) = x.low == x.high ? (x.low, y) : (y.low, x)
            found = RuleInterval(
                ends.low.multipliedReportingOverflow(by: k), ends.high.multipliedReportingOverflow(by: k))
        case .div:
            v.kind = .integer
            let k = interval(b).low
            found = RuleInterval(low: floorDiv(x.low, k), high: floorDiv(x.high, k))
        case .mod:
            v.kind = .integer
            found = RuleInterval(low: 0, high: max(interval(b).low, 1) - 1)
        case .len:
            v.kind = .integer
            found = RuleInterval(low: 0, high: maxRuleLength)
        case .choose:
            v.kind = values[Int(b)].kind
            found = interval(b).hull(interval(c))
        case .orElse:
            v.kind = values[Int(a)].kind
            v.owner = values[Int(a)].owner
            if v.kind == .integer {
                let l = checker.literals[b]
                found = l.fits ? x.hull(RuleInterval(low: l.int, high: l.int)) : nil
            }
        default:
            break
        }
        if let found { v.interval = found } else { checker.overflows(pos) }
        if checker.laterFailure == nil { fold(&v) }
        let i = add(v)
        operations[key] = i
        return i
    }

    /// Works out an operation on literals.
    private func fold(_ v: inout RuleValue) {
        let operands = v.operands.map { values[Int($0)] }
        guard operands.allSatisfy(\.isConstant) else { return }
        v.isConstant = true
        let x = operands[0]
        switch v.op {
        case .inSet:
            // Literals are equal when they are one.
            v.result =
                checker.sets[Int(v.b)].elements.contains { e in
                    if case .literal = x.source { return e.literal == x.a }
                    return checker.literals[e.literal].element == x.result
                } ? 1 : 0
        case .len:
            v.result = Int64(checker.literals[x.a].length)
        case _ where x.kind == .text:  // == and !=
            v.result = (v.a == v.b) == (v.op == .eq) ? 1 : 0
        default:
            v.result = v.op.result(
                x.result, operands.count > 1 ? operands[1].result : 0, operands.count > 2 ? operands[2].result : 0)
        }
    }

    // ── what operations take ────────────────────────────────────

    /// How many operations (§7.4) `v` is.
    func count(_ v: RuleValue) -> Int { v.op == .inSet ? checker.sets[Int(v.b)].lookupSteps : 1 }

    /// Calls `add` with what the operation `v` takes for each character of an
    /// argument it reads (§7.5).
    func steps(_ v: RuleValue, _ add: (_ owner: Int32, _ steps: Int) -> Void) {
        if v.op == .len {
            let x = values[Int(v.a)]
            if case .binder = x.source, x.kind == .text { add(x.owner, 1) }
            return
        }
        guard v.op.isComparison || v.op == .inRange || v.op == .inSet else { return }
        var read: [Int32] = []
        for o in v.operands {
            let x = values[Int(o)]
            let isRead =
                switch x.kind {
                case .text, .int, .decimal: true
                case .uint64: v.op == .inSet
                default: false
                }
            guard isRead, x.owner >= 0, !read.contains(x.owner) else { continue }
            read.append(x.owner)
            add(x.owner, count(v))
        }
    }

    /// Marks the values that the results need, through all operations.
    func need(_ results: [Int32]) {
        for r in results { values[Int(r)].isUsed = true }
        for i in values.indices.reversed() {
            let v = values[i]
            guard v.isUsed, case .operation = v.source else { continue }
            if v.op == .has || v.op == .orElse { values[Int(v.a)].isAsked = true }
            if v.op != .has { for o in v.operands { values[Int(o)].isUsed = true } }
        }
    }
}

extension RuleInterval {
    /// The interval with these ends, in any order; nil if one overflowed.
    fileprivate init?(_ a: (partialValue: Int64, overflow: Bool), _ b: (partialValue: Int64, overflow: Bool)) {
        guard !a.overflow, !b.overflow else { return nil }
        self.init(low: min(a.partialValue, b.partialValue), high: max(a.partialValue, b.partialValue))
    }

    fileprivate func hull(_ other: RuleInterval) -> RuleInterval {
        RuleInterval(low: min(low, other.low), high: max(high, other.high))
    }
}
