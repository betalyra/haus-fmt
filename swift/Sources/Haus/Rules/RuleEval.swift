// Checking a value with its type's rule (spec/rules.md §9): the operations
// of a clause (§7.2), each done at most once for a value, on slots that live
// on the stack.

/// What an operation compares or works on.
enum RuleDomain: UInt8, Sendable {
    /// Integers and conditions.
    case integer
    case text
    /// `Int`, `UInt64` and `Decimal`.
    case decimal
    /// `Float32` and `Float64`, their bits among the integers.
    case float
}

/// An operation of a clause. An operand is a slot of its domain, or the
/// constant ~i of the clause.
struct RuleInstruction: Sendable {
    let op: ExprOp
    let domain: RuleDomain
    /// Whether it is on integers and conditions only: one of ``ExprOp/result(_:_:_:)``.
    let isPlain: Bool
    /// The operands; those it doesn't have are the first one again.
    let a: Int32
    let b: Int32
    let c: Int32
    /// The slot of the result, of the integers or, for a text, of the texts.
    let result: Int32
    /// Its set, among the clause's.
    let set: Int32

    init(
        _ op: ExprOp, _ domain: RuleDomain, _ a: Int32, _ b: Int32? = nil, _ c: Int32? = nil, set: Int32 = -1,
        to result: Int32
    ) {
        self.op = op
        self.domain = domain
        switch op {
        case .inSet, .len, .has, .orElse: isPlain = false
        default: isPlain = domain == .integer
        }
        (self.a, self.b, self.c, self.set, self.result) = (a, b ?? a, c ?? a, set, result)
    }
}

/// A text while a value is checked: a part of a string.
struct TextSlot: Sendable {
    var string = ""
    /// Its bytes in the string.
    var bytes = 0..<0
    /// Its length in characters; -1 until it is counted.
    var length = -1
    /// The literal of the schema that it is, or -1.
    var literal: Int32 = -1

    init() {}

    init(_ string: String, length: Int = -1, literal: Int32 = -1) {
        self.string = string
        bytes = 0..<string.utf8.count
        self.length = length
        self.literal = literal
    }

    init(part bytes: Range<Int>, of string: String, length: Int) {
        self.string = string
        self.bytes = bytes
        self.length = length
    }

    func withBytes<R>(_ body: (Bytes) -> R) -> R {
        withUTF8(string) { body(Bytes(rebasing: $0[bytes])) }
    }

    func isSame(as other: TextSlot) -> Bool {
        if literal >= 0 && other.literal >= 0 { return literal == other.literal }
        guard bytes.count == other.bytes.count else { return false }
        return withBytes { a in other.withBytes { b in sameBytes(a, b) } }
    }

    /// Whether it has more than `n` characters, counting no further than that.
    func isLonger(than n: Int) -> Bool {
        guard bytes.count > n else { return false }
        return withBytes { b in
            var count = 0
            for c in b where !isContinuation(c) {
                count += 1
                if count > n { return true }
            }
            return false
        }
    }
}

/// The set of an `in { … }`, for one domain, sorted.
struct LookupSet: Sendable {
    let integers: [Int64]
    let floats: [Double]
    let decimals: [ExactDecimal]
    let texts: [String]
    /// The literals of `texts`.
    let literals: Set<Int32>

    init(_ elements: [(id: Int32, entry: RuleLiterals.Entry)], _ domain: RuleDomain) {
        // One beyond 64 bits matches no integer (§6.5).
        integers = domain == .integer ? elements.filter(\.entry.fits).map(\.entry.int).sorted() : []
        floats = domain == .float ? elements.map { Double($0.entry.int) }.sorted() : []
        decimals = domain == .decimal ? elements.map(\.entry.decimal).sorted { $0.compare($1) < 0 } : []
        texts = domain == .text ? elements.compactMap(\.entry.text).sorted(by: precedes) : []
        literals = domain == .text ? Set(elements.map(\.id)) : []
    }

    /// Whether a sorted array has an element that `order` compares as 0;
    /// `order` is below 0 for the elements before it.
    private static func has<T>(_ sorted: [T], _ order: (T) -> Int) -> Bool {
        let i = sorted.partitioningIndex { order($0) >= 0 }
        return i < sorted.count && order(sorted[i]) == 0
    }

    func contains(_ x: Int64) -> Bool { Self.has(integers) { $0 < x ? -1 : $0 == x ? 0 : 1 } }
    func contains(_ x: Double) -> Bool { Self.has(floats) { $0 < x ? -1 : $0 == x ? 0 : 1 } }
    func contains(_ x: ExactDecimal) -> Bool { Self.has(decimals) { $0.compare(x) } }

    func contains(_ x: TextSlot) -> Bool {
        if x.literal >= 0 { return literals.contains(x.literal) }
        return x.withBytes { b in
            Self.has(texts) { s in
                withUTF8(s) { a in a.lexicographicallyPrecedes(b) ? -1 : b.lexicographicallyPrecedes(a) ? 1 : 0 }
            }
        }
    }
}

/// An `s is p` as it is checked.
struct CompiledMatch: Sendable {
    /// A text capture that something reads.
    struct Capture: Sendable {
        let tag: Int
        /// The slot of its text, or -1.
        let slot: Int32
        /// The slot of whether it took part, or -1.
        let present: Int32
    }

    /// A check after the match (§9.2).
    enum After: Sendable {
        /// Of an integer capture's range, with its slots as in ``Capture``.
        case range(Capture, RuleInterval)
        /// Of the conditions of a named pattern that took part.
        case conditions(tag: Int, [CompiledCondition])
    }

    /// The slot of s.
    let text: Int32
    let matcher: PatternMatcher
    /// The bound of length first.
    let bound: TextBound
    let captures: [Capture]
    let after: [After]
}

struct CompiledCondition: Sendable {
    /// Its operations, among the clause's.
    var code = 0..<0
    /// The slot or constant of its result.
    var result: Int32 = 0
    /// The slots of the float arguments named in it: a NaN fails it (§6.6).
    var floats: [Int32] = []
    var otherwise: String?
    /// Or an `is`.
    var match: CompiledMatch?
}

/// A clause, compiled.
final class CompiledClause: Sendable {
    /// Where a name's value is: the argument of the value of a nested binder,
    /// by its place in `nests` plus 1, or of the value itself, 0.
    struct Place: Sendable {
        let of: Int
        let arg: Int
    }

    struct Bind: Sendable {
        let place: Place
        let kind: RuleKind
        /// The slot of its value; of bytes and collections, of their length.
        let slot: Int32
        /// What the clause takes for each character of it (§7.5).
        let steps: Int64
    }

    /// How many slots of each domain a check needs, and the constants.
    struct Slots: Sendable {
        var integers = 0
        var texts = 0
        var decimals = 0
        var constantIntegers: [Int64] = []
        var constantTexts: [TextSlot] = []
        var constantDecimals: [ExactDecimal] = []
    }

    /// The nested binders that something reads, each after the one it is in.
    let nests: [Place]
    let binds: [Bind]
    let conditions: [CompiledCondition]
    /// Its operations for one value (§7.4).
    let operations: Int64
    let slots: Slots
    private let code: FixedArray<RuleInstruction>
    private let constantIntegers: FixedArray<Int64>
    private let sets: [LookupSet]

    init(
        nests: [Place], binds: [Bind], conditions: [CompiledCondition], operations: Int64, slots: Slots,
        code: [RuleInstruction], sets: [LookupSet]
    ) {
        self.nests = nests
        self.binds = binds
        self.conditions = conditions
        self.operations = operations
        self.slots = slots
        self.code = FixedArray(code)
        constantIntegers = FixedArray(slots.constantIntegers)
        self.sets = sets
    }

    /// The slots of one check.
    struct Frame {
        /// The slots of integers and conditions, and one more: whether a
        /// length was more than the 64-bit check counts with.
        let integers: UnsafeMutableBufferPointer<Int64>
        let texts: UnsafeMutableBufferPointer<TextSlot>
        let decimals: UnsafeMutableBufferPointer<ExactDecimal>
        /// The integers beyond 64 bits by their slot, in a check with such a length.
        var wide: WideSlots?

        var hasLongLength: Bool { integers[integers.count - 1] != 0 }
        func noteLongLength() { integers[integers.count - 1] = 1 }
    }

    /// Integers beyond 64 bits, by their slot.
    final class WideSlots {
        var values: [Int32: WideInteger] = [:]
    }

    /// Runs `body` with fresh slots.
    func withFrame(_ body: (Frame) -> String?) -> String? {
        var decimals = [ExactDecimal](repeating: ExactDecimal("0"), count: slots.decimals)
        return withUnsafeTemporaryAllocation(of: Int64.self, capacity: slots.integers + 1) { integers in
            integers.initialize(repeating: 0)
            return withUnsafeTemporaryAllocation(of: TextSlot.self, capacity: slots.texts) { texts in
                texts.initialize(repeating: TextSlot())
                defer { texts.deinitialize() }
                return decimals.withUnsafeMutableBufferPointer { decimals in
                    body(Frame(integers: integers, texts: texts, decimals: decimals))
                }
            }
        }
    }

    /// Why the clause rejects a value of its case; nil if it accepts it. It
    /// adds what the check takes to `steps` (core §15, "The cost of decoding").
    func rejection(of args: HausArguments, _ steps: inout Int64) -> String? {
        steps += operations
        return withFrame { f in
            var inside: [HausArguments] = []
            for n in nests {
                let of = n.of == 0 ? args : inside[n.of - 1]
                // Not a value of the case otherwise: nothing to check.
                guard n.arg < of.count, case .variant(_, let found) = of[n.arg] else { return nil }
                inside.append(found)
            }
            for b in binds {
                let of = b.place.of == 0 ? args : inside[b.place.of - 1]
                guard b.place.arg < of.count, bind(b, of[b.place.arg], f) else { return nil }
                steps += b.steps * characters(of[b.place.arg])
            }
            return check(f)
        }
    }

    /// Puts the argument that a binder name stands for in its slot.
    private func bind(_ b: Bind, _ v: HausValue, _ f: Frame) -> Bool {
        let slot = Int(b.slot)
        switch (b.kind, v) {
        case (.text, .string(let s)): f.texts[slot] = TextSlot(s)
        case (.bytes, .bytes(let bytes)): f.integers[slot] = Int64(bytes.count)
        case (.collection, .array(let items)): f.integers[slot] = Int64(items.count)
        case (.collection, .record(let r)): f.integers[slot] = Int64(r.count)
        case (.integer, .number(let n)):
            guard let x = Int64(n.literal) else { return false }
            f.integers[slot] = x
        case (.int, .number(let n)), (.uint64, .number(let n)), (.decimal, .number(let n)):
            f.decimals[slot] = ExactDecimal(n.literal)
        case (.float32, _), (.float64, _):
            guard let x = float(v, b.kind) else { return false }
            f.integers[slot] = Int64(bitPattern: x.bitPattern)
        default: return false
        }
        return true
    }

    private func float(_ v: HausValue, _ kind: RuleKind) -> Double? {
        switch v {
        case .number(let n): kind == .float32 ? Float(n.literal).map(Double.init) : Double(n.literal)
        case .variant("NaN", _): .nan
        case .variant("Infinity", _): .infinity
        case .variant("NegInfinity", _): -.infinity
        default: nil
        }
    }

    /// Checks the conditions (§9.1): again with integers of any size when a
    /// length is more than the 64-bit check counts with (§6.5).
    func check(_ f: Frame) -> String? {
        let message = checkConditions(f)
        guard f.hasLongLength else { return message }
        var f = f
        f.wide = WideSlots()
        return checkConditions(f)
    }

    /// Checks the conditions in source order.
    private func checkConditions(_ f: Frame) -> String? {
        for c in conditions {
            guard let match = c.match else {
                if holds(c, f) { continue }
                return c.otherwise ?? "a condition does not hold"
            }
            if let n = match.bound, f.texts[Int(match.text)].isLonger(than: n) { return "longer than \(n) characters" }
            if let message = check(match, c.otherwise, f) { return message }
        }
        return nil
    }

    /// Checks an `is` after the length first (§9.2): the match, then each
    /// capture's range and each named pattern's conditions that took part,
    /// innermost first.
    func check(_ m: CompiledMatch, _ otherwise: String?, _ f: Frame) -> String? {
        let text = f.texts[Int(m.text)]  // the whole string of an argument
        return withUnsafeTemporaryAllocation(of: TextMark.self, capacity: 2 * m.matcher.tags) { marks in
            marks.initialize(repeating: TextMark())
            guard text.withBytes({ m.matcher.match($0, marks) }) else { return otherwise ?? "does not match" }
            for c in m.captures {
                let (open, closed) = (marks[2 * c.tag], marks[2 * c.tag + 1])
                if c.present >= 0 { f.integers[Int(c.present)] = closed.isSet ? 1 : 0 }
                if closed.isSet && c.slot >= 0 {
                    f.texts[Int(c.slot)] = TextSlot(
                        part: open.at..<closed.at, of: text.string, length: closed.char - open.char)
                }
            }
            for after in m.after {
                switch after {
                case .range(let c, let range):
                    let (open, closed) = (marks[2 * c.tag], marks[2 * c.tag + 1])
                    if c.present >= 0 { f.integers[Int(c.present)] = closed.isSet ? 1 : 0 }
                    guard closed.isSet else { continue }
                    let x = text.withBytes { digits(Bytes(rebasing: $0[open.at..<closed.at])) }
                    guard range.low <= x && x <= range.high else {
                        return otherwise ?? "a capture is out of its range"
                    }
                    if c.slot >= 0 { f.integers[Int(c.slot)] = x }
                case .conditions(let tag, let conditions):
                    guard marks[2 * tag + 1].isSet else { continue }
                    for c in conditions where !holds(c, f) {
                        return c.otherwise ?? otherwise ?? "a condition does not hold"
                    }
                }
            }
            return nil
        }
    }

    /// The value of an integer capture's text: at most 18 decimal digits.
    private func digits(_ text: Bytes) -> Int64 {
        text.reduce(0) { $0 &* 10 &+ Int64($1 &- ASCII.zero) }
    }

    // ── operations ──────────────────────────────────────────────

    /// Does the operations of a condition; a NaN named in it fails it.
    private func holds(_ c: CompiledCondition, _ f: Frame) -> Bool {
        for s in c.floats where Double(bitPattern: UInt64(bitPattern: f.integers[Int(s)])).isNaN { return false }
        for i in c.code {
            let x = code[i]
            if let wide = f.wide, x.domain == .integer, x.op != .len, x.op != .has {
                wide.values[x.result] = result(x, f, wide)
            } else if x.isPlain {
                f.integers[Int(x.result)] = x.op.result(integer(x.a, f), integer(x.b, f), integer(x.c, f))
            } else if x.op == .orElse && x.domain == .text {
                f.texts[Int(x.result)] = text(f.integers[Int(x.c)] != 0 ? x.a : x.b, f)
            } else {
                f.integers[Int(x.result)] = result(x, f)
            }
        }
        return integer(c.result, f) != 0
    }

    /// Does an operation on integers of any size: puts the result in its slot
    /// if it fits 64 bits, and returns it otherwise.
    private func result(_ x: RuleInstruction, _ f: Frame, _ wide: WideSlots) -> WideInteger? {
        let value = { (i: Int32) in wide.values[i] ?? WideInteger(self.integer(i, f)) }
        let result: WideInteger =
            switch x.op {
            case .orElse: value(f.integers[Int(x.c)] != 0 ? x.a : x.b)
            // A literal of a set beyond 64 bits matches no integer.
            case .inSet: WideInteger(value(x.a).int64.map(sets[Int(x.set)].contains) == true ? 1 : 0)
            default: x.op.result(value(x.a), value(x.b), value(x.c))
            }
        guard let small = result.int64 else { return result }
        f.integers[Int(x.result)] = small
        return nil
    }

    @inline(__always)
    private func integer(_ i: Int32, _ f: Frame) -> Int64 {
        i >= 0 ? f.integers[Int(i)] : constantIntegers[Int(~i)]
    }

    private func float(_ i: Int32, _ f: Frame) -> Double { Double(bitPattern: UInt64(bitPattern: integer(i, f))) }

    private func text(_ i: Int32, _ f: Frame) -> TextSlot {
        i >= 0 ? f.texts[Int(i)] : slots.constantTexts[Int(~i)]
    }

    private func decimal(_ i: Int32, _ f: Frame) -> ExactDecimal {
        i >= 0 ? f.decimals[Int(i)] : slots.constantDecimals[Int(~i)]
    }

    /// The result of an operation that isn't on integers only.
    private func result(_ x: RuleInstruction, _ f: Frame) -> Int64 {
        switch x.op {
        case .has: return f.integers[Int(x.a)]
        case .orElse: return integer(f.integers[Int(x.c)] != 0 ? x.a : x.b, f)  // c: whether the capture took part
        case .len: return length(x, f)
        case .inSet:
            let set = sets[Int(x.set)]
            let isIn =
                switch x.domain {
                case .integer: set.contains(integer(x.a, f))
                case .text: set.contains(text(x.a, f))
                case .decimal: set.contains(decimal(x.a, f))
                case .float: set.contains(float(x.a, f))
                }
            return isIn ? 1 : 0
        case .inRange:
            if x.domain == .float { return float(x.b, f) <= float(x.a, f) && float(x.a, f) <= float(x.c, f) ? 1 : 0 }
            let v = decimal(x.a, f)
            return decimal(x.b, f).compare(v) <= 0 && v.compare(decimal(x.c, f)) <= 0 ? 1 : 0
        default:
            let holds: Bool
            switch x.domain {
            case .text: holds = text(x.a, f).isSame(as: text(x.b, f)) == (x.op == .eq)
            case .float:
                let (a, b) = (float(x.a, f), float(x.b, f))
                holds = x.op.holds(a < b ? -1 : a == b ? 0 : 1)
            default: holds = x.op.holds(decimal(x.a, f).compare(decimal(x.b, f)))
            }
            return holds ? 1 : 0
        }
    }

    /// The length of a text, counted once; of bytes and collections, their slot's.
    private func length(_ x: RuleInstruction, _ f: Frame) -> Int64 {
        let n: Int64
        if x.domain != .text {
            n = integer(x.a, f)
        } else if x.a < 0 {
            n = Int64(text(x.a, f).length)
        } else {
            if f.texts[Int(x.a)].length < 0 {
                f.texts[Int(x.a)].length = f.texts[Int(x.a)].withBytes { codePoints($0, from: 0, to: $0.count) }
            }
            n = Int64(f.texts[Int(x.a)].length)
        }
        if n > maxRuleLength { f.noteLongLength() }
        return n
    }
}

/// A type's rule, compiled.
final class CompiledRule: Sendable {
    /// What a clause for a case without payload says: the same for all of
    /// its values, worked out when the schema is loaded (§7.4).
    enum Case: Sendable {
        case clause(CompiledClause)
        /// Rejects them with the message, or accepts them.
        case verdict(String?)
    }

    /// The tag clause, whose one condition is its `is`.
    private let tagClause: CompiledClause?
    private let cases: [String: Case]

    init(tagClause: CompiledClause?, cases: [String: Case]) {
        self.tagClause = tagClause
        self.cases = cases
    }

    /// Why the rule rejects a value of the type, decoded by its shape (§9.1);
    /// nil if it accepts it. It adds what the check takes to `steps`.
    func rejection(of v: HausValue, _ steps: inout Int64) -> String? {
        guard case .variant(let tag, let args) = v else { return nil }
        if let tagClause {
            steps += tagClause.operations + Int64(maxRuleSteps * tag.name.utf8.count)
            guard args.isEmpty else { return tagClause.conditions[0].otherwise ?? "does not match" }
            if let message = rejection(ofTag: tag.name) { return message }
        }
        switch cases[tag.name] {
        case .clause(let clause): return clause.rejection(of: args, &steps)
        case .verdict(let message): return message
        case nil: return nil
        }
    }

    /// Why the rule rejects the value `tag(text)`; nil if it accepts it.
    func rejection(of text: String, tag: String) -> String? {
        if let tagClause { return tagClause.conditions[0].otherwise ?? "does not match" }
        guard case .clause(let clause)? = cases[tag] else { return nil }
        return clause.withFrame { f in
            for b in clause.binds where b.kind == .text { f.texts[Int(b.slot)] = TextSlot(text) }  // at most the one
            return clause.check(f)
        }
    }

    /// Why the tag clause rejects a value without payload whose tag is `tag`,
    /// without length first (§4.3); nil if it accepts it, or there is none.
    func rejection(ofTag tag: String) -> String? {
        guard let clause = tagClause, let match = clause.conditions[0].match else { return nil }
        return clause.withFrame { f in
            f.texts[Int(match.text)] = TextSlot(tag)
            return clause.check(match, clause.conditions[0].otherwise, f)
        }
    }
}
