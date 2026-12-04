// Checking a value with its type's rule (spec/rules.md §9): the compiled
// form of a file's rules, and its evaluation. Expressions are compiled to
// programs with every function call inlined (bounded by the node limit of
// §7.4), evaluated in one pass over their operations; no operation can fail.

/// An expression, compiled: operations in post-order, sharing the
/// arguments of inlined calls.
struct Program: Sendable {
    enum Op: Sendable {
        case int(Int64)
        case text(RuleValue)
        /// A name: a slot of the environment.
        case variable(Int32)
        case neg(Int32)
        case not(Int32)
        case add(Int32, Int32)
        case sub(Int32, Int32)
        case mul(Int32, Int32)
        case div(Int32, Int64)
        case mod(Int32, Int64)
        case compare(BinaryOp, Int32, Int32)
        case and(Int32, Int32)
        case or(Int32, Int32)
        case inRange(Int32, Int32, Int32)
        /// `x in { … }`, the literals as values.
        case inSet(Int32, [RuleValue])
        case ifThen(Int32, Int32, Int32)
        case len(Int32)
        /// `has(x)`: whether the capture in a slot took part.
        case has(Int32)
        case coalesce(Int32, RuleValue)
    }

    var ops: [Op] = []
    /// Whether each operation gives a condition.
    private var conditions: [Bool] = []
    /// The program on 64-bit words (conditions are 0 and 1), while every
    /// operation takes integers and conditions only; nil once one doesn't.
    private var words: [Word]? = []
    /// The integers of the sets of `words`.
    private var setWords: [Int64] = []

    /// An operation on 64-bit words: plain data, read without reference counting.
    struct Word: Sendable {
        enum Code: UInt8, Sendable {
            case int, variable, neg, not, add, sub, mul, div, mod
            case eq, ne, lt, le, gt, ge, and, or, inRange, inSet, ifThen, has, coalesce
        }

        var code: Code
        var a: Int32 = 0
        var b: Int32 = 0
        var c: Int32 = 0
        var k: Int64 = 0
    }

    mutating func add(_ op: Op) -> Int32 {
        let (isCondition, word) = wordForm(op)
        ops.append(op)
        conditions.append(isCondition)
        if let word { words?.append(word) } else { words = nil }
        return Int32(ops.count - 1)
    }

    /// Whether `op` gives a condition, and the operation on words it is:
    /// nil if it takes or gives anything but integers and conditions.
    private mutating func wordForm(_ op: Op) -> (Bool, Word?) {
        func integers(_ xs: Int32...) -> Bool { xs.allSatisfy { !conditions[Int($0)] } }
        func held(_ xs: Int32...) -> Bool { xs.allSatisfy { conditions[Int($0)] } }
        switch op {
        case .int(let x): return (false, Word(code: .int, k: x))
        case .variable(let s): return (false, Word(code: .variable, a: s))
        case .coalesce(let s, .int(let x)): return (false, Word(code: .coalesce, a: s, k: x))
        case .neg(let a): return (false, integers(a) ? Word(code: .neg, a: a) : nil)
        case .div(let a, let k): return (false, integers(a) ? Word(code: .div, a: a, k: k) : nil)
        case .mod(let a, let k): return (false, integers(a) ? Word(code: .mod, a: a, k: k) : nil)
        case .add(let a, let b): return (false, integers(a, b) ? Word(code: .add, a: a, b: b) : nil)
        case .sub(let a, let b): return (false, integers(a, b) ? Word(code: .sub, a: a, b: b) : nil)
        case .mul(let a, let b): return (false, integers(a, b) ? Word(code: .mul, a: a, b: b) : nil)
        case .has(let s): return (true, Word(code: .has, a: s))
        case .not(let a): return (true, held(a) ? Word(code: .not, a: a) : nil)
        case .and(let a, let b): return (true, held(a, b) ? Word(code: .and, a: a, b: b) : nil)
        case .or(let a, let b): return (true, held(a, b) ? Word(code: .or, a: a, b: b) : nil)
        case .compare(let op, let a, let b):
            let code: Word.Code? =
                switch op {
                case .eq: .eq
                case .ne: .ne
                case .lt: .lt
                case .le: .le
                case .gt: .gt
                case .ge: .ge
                default: nil
                }
            return (true, integers(a, b) ? code.map { Word(code: $0, a: a, b: b) } : nil)
        case .inRange(let a, let lo, let hi):
            return (true, integers(a, lo, hi) ? Word(code: .inRange, a: a, b: lo, c: hi) : nil)
        case .inSet(let a, let values):
            let ints = values.compactMap { v -> Int64? in if case .int(let x) = v { x } else { nil } }
            guard integers(a), ints.count == values.count else { return (true, nil) }
            let start = Int32(setWords.count)
            setWords += ints
            return (true, Word(code: .inSet, a: a, b: start, c: Int32(setWords.count)))
        case .ifThen(let c, let a, let b):
            let same = held(c) && conditions[Int(a)] == conditions[Int(b)]
            return (conditions[Int(a)], same ? Word(code: .ifThen, a: c, b: a, c: b) : nil)
        case .text, .len, .coalesce: return (false, nil)
        }
    }

    /// Whether the program's value, a condition, holds for the values of
    /// its slots.
    func holds(_ slots: UnsafeBufferPointer<RuleValue>) -> Bool {
        if let words, conditions.last == true, let held = holdsOnWords(words, slots) { return held }
        return run(slots).bool
    }

    /// `holds` on 64-bit words: nil when a slot it reads isn't an integer,
    /// for `run` to answer.
    private func holdsOnWords(_ words: [Word], _ slots: UnsafeBufferPointer<RuleValue>) -> Bool? {
        words.withUnsafeBufferPointer { w in
            setWords.withUnsafeBufferPointer { sets in
                withUnsafeTemporaryAllocation(of: Int64.self, capacity: w.count) { v -> Bool? in
                    func word(_ b: Bool) -> Int64 { b ? 1 : 0 }
                    for i in 0..<w.count {
                        let op = w[i]
                        let (a, b, c) = (Int(op.a), Int(op.b), Int(op.c))
                        let out: Int64
                        switch op.code {
                        case .int: out = op.k
                        case .variable:
                            guard case .int(let x) = slots[a] else { return nil }
                            out = x
                        case .neg: out = -v[a]
                        case .not: out = word(v[a] == 0)
                        case .add: out = v[a] + v[b]
                        case .sub: out = v[a] - v[b]
                        case .mul: out = v[a] * v[b]
                        case .div: out = floorDiv(v[a], op.k)
                        case .mod: out = floorMod(v[a], op.k)
                        case .eq: out = word(v[a] == v[b])
                        case .ne: out = word(v[a] != v[b])
                        case .lt: out = word(v[a] < v[b])
                        case .le: out = word(v[a] <= v[b])
                        case .gt: out = word(v[a] > v[b])
                        case .ge: out = word(v[a] >= v[b])
                        case .and: out = word(v[a] != 0 && v[b] != 0)
                        case .or: out = word(v[a] != 0 || v[b] != 0)
                        case .inRange: out = word(v[b] <= v[a] && v[a] <= v[c])
                        case .inSet: out = word(sets[b..<c].contains(v[a]))
                        case .ifThen: out = v[a] != 0 ? v[b] : v[c]
                        case .has:
                            if case .absent = slots[a] { out = 0 } else { out = 1 }
                        case .coalesce:
                            switch slots[a] {
                            case .absent: out = op.k
                            case .int(let x): out = x
                            default: return nil
                            }
                        }
                        v[i] = out
                    }
                    return v[w.count - 1] != 0
                }
            }
        }
    }
}

/// A pattern of an `is` or a tag clause, compiled.
final class CompiledMatch: Sendable {
    let automaton: Automaton
    /// The bound of length first (§9.2), if the `is` has one.
    let bound: Int?
    /// The automaton's tags as plain data, for the checks after a match.
    let steps: [TagStep]
    /// The tags of the capture slots of the named patterns of `steps`.
    let markerSlots: [Int32]

    /// What is checked at a tag of a reading.
    struct TagStep: Sendable {
        enum Kind: Sendable { case text, integer, marker }
        let kind: Kind
        /// An integer capture's range.
        var range: ClosedRange<Int64> = 0...0
        /// A marker's named pattern, and its slots in `markerSlots`.
        var pattern = 0
        var slots: Range<Int> = 0..<0
    }

    init(automaton: Automaton, bound: Int?) {
        self.automaton = automaton
        self.bound = bound
        var markerSlots: [Int32] = []
        steps = automaton.tags.map { tag in
            switch tag {
            case .capture(_, nil, _): return TagStep(kind: .text)
            case .capture(_, let range?, _): return TagStep(kind: .integer, range: range)
            case .marker(let p, let slots):
                let start = markerSlots.count
                markerSlots += slots
                return TagStep(kind: .marker, pattern: p, slots: start..<markerSlots.count)
            }
        }
        self.markerSlots = markerSlots
    }
}

enum CompiledCondition: Sendable {
    /// An expression, with its message and the slots of the float binder
    /// names written in it (a NaN fails it, §6.6).
    case expr(Program, message: String?, floats: [Int32])
    /// `s is p`: the slot of `s`, the pattern, the message, and the slots its
    /// own captures fill, by tag.
    case match(Int32, CompiledMatch, message: String?, captures: [(tag: Int32, slot: Int32)])
}

/// A clause for a case (§4.2).
struct CompiledClause: Sendable {
    /// The slots its binder fills: the path of each name's argument, one
    /// argument index per binder level.
    let binder: [[Int]]
    /// The kind of each slot.
    let kinds: [Kind]
    let conditions: [CompiledCondition]
}

/// A type's rule, compiled.
struct CompiledTypeRule: Sendable {
    let name: String
    let tagClause: (CompiledMatch, message: String?)?
    let clauses: [String: CompiledClause]
}

/// A file's rules, compiled: by type definition, and the conditions of its
/// named patterns, by pattern.
struct CompiledRules: Sendable {
    var types: [Int: CompiledTypeRule] = [:]
    var namedConditions: [Int: [(Program, String?)]] = [:]
}

// ── compiling ───────────────────────────────────────────────────

extension RuleCompiler {
    /// Compiles expression `root` into a program, with `vars` for its
    /// names. Calls are inlined, their arguments shared, with a stack of the
    /// bodies being inlined, not by recursion.
    func inline(_ root: Int32, vars: [String: (slot: Int32, kind: Kind)]) -> Program {
        struct Frame {
            let root: Int32
            let start: Int
            var at: Int
            var map: [Int32]
            /// The operations of the arguments, by parameter name; nil at the outermost.
            let params: [String: Int32]?
        }
        let e = r.exprs
        func frame(_ root: Int32, _ params: [String: Int32]?) -> Frame {
            let start = Int(e[Int(root)].start)
            return Frame(
                root: root, start: start, at: start, map: Array(repeating: -1, count: Int(root) - start + 1),
                params: params)
        }
        func literal(_ k: Nat) -> Int64 { k.int64 ?? Int64.max }
        var p = Program()
        var stack = [frame(root, nil)]
        var returned: Int32?
        while !stack.isEmpty {
            var f = stack.removeLast()
            func m(_ c: Int32) -> Int32 { f.map[Int(c) - f.start] }
            func name(_ x: String) -> Int32 {
                if let params = f.params { return params[x]! }
                return p.add(.variable(vars[x]!.slot))
            }
            if let r = returned {
                f.map[f.at - f.start] = r
                f.at += 1
                returned = nil
            }
            var call: Frame?
            while f.at <= Int(f.root) {
                let n = e[f.at]
                var out: Int32
                switch n.form {
                case .number(let k): out = p.add(.int(literal(k)))
                case .text(let s): out = p.add(.text(RuleValue(literal: .text(s))))
                case .name(let x): out = name(x)
                case .neg(let a): out = p.add(.neg(m(a)))
                case .paren(let a): out = m(a)
                case .not(let a): out = p.add(.not(m(a)))
                case .binary(let op, let a, let b):
                    switch op {
                    case .add: out = p.add(.add(m(a), m(b)))
                    case .sub: out = p.add(.sub(m(a), m(b)))
                    case .mul: out = p.add(.mul(m(a), m(b)))
                    case .div, .mod:
                        guard case .number(let k) = e[Int(b)].form else { fatalError("checked: div by a literal") }
                        out = p.add(op == .div ? .div(m(a), literal(k)) : .mod(m(a), literal(k)))
                    case .and: out = p.add(.and(m(a), m(b)))
                    case .or: out = p.add(.or(m(a), m(b)))
                    default: out = p.add(.compare(op, m(a), m(b)))
                    }
                case .inRange(let a, let lo, let hi): out = p.add(.inRange(m(a), m(lo), m(hi)))
                case .inSet(let a, let lits): out = p.add(.inSet(m(a), lits.map(RuleValue.init(literal:))))
                case .ifThen(let c, let a, let b): out = p.add(.ifThen(m(c), m(a), m(b)))
                case .call("len", let args): out = p.add(.len(m(args[0])))
                case .call("has", let args):
                    guard case .name(let x) = e[Int(args[0])].form, let v = vars[x] else {
                        fatalError("checked: has(x)")
                    }
                    out = p.add(.has(v.slot))
                case .call(let g, let args):
                    let fn = r.fns[functionIndex[g]!]
                    call = frame(fn.body, Dictionary(zip(fn.params.map(\.name), args.map(m))) { a, _ in a })
                    out = -1
                case .coalesce(let x, let d):
                    guard let v = vars[x] else { fatalError("checked: a capture") }
                    out = p.add(.coalesce(v.slot, RuleValue(literal: d)))
                }
                if call != nil { break }
                f.map[f.at - f.start] = out
                f.at += 1
            }
            if let c = call {
                stack.append(f)
                stack.append(c)
            } else {
                returned = f.map[Int(f.root) - f.start]
            }
        }
        return p
    }

    /// The slots of the float binder names written in expression `root` (§6.6).
    func floatNames(_ root: Int32, _ floats: [String: Int32]) -> [Int32] {
        var out: [Int32] = []
        for i in Int(r.exprs[Int(root)].start)...Int(root) {
            if case .name(let x) = r.exprs[i].form, let s = floats[x], !out.contains(s) { out.append(s) }
        }
        return out
    }

    /// Compiles the rule of type definition `d`, once every step passed.
    func compileType(
        _ d: Int, _ rule: RuleText, _ binders: [Int: [Bound]], _ automata: [Int32: (Automaton, Expansion)]
    ) -> CompiledTypeRule {
        var tagClause: (CompiledMatch, message: String?)?
        var clauses: [String: CompiledClause] = [:]
        for (ci, clause) in rule.clauses.enumerated() {
            switch clause {
            case .tag(let p, let otherwise, _):
                tagClause = (CompiledMatch(automaton: automata[p]!.0, bound: nil), otherwise)
            case .cases(let b, let conditions, _):
                let names = binders[ci]!
                var vars: [String: (slot: Int32, kind: Kind)] = [:]
                var kinds: [Kind] = []
                var floats: [String: Int32] = [:]
                for n in names {
                    vars[n.name] = (Int32(kinds.count), n.kind)
                    if n.type.isFloat { floats[n.name] = Int32(kinds.count) }
                    kinds.append(n.kind)
                }
                var out: [CompiledCondition] = []
                for c in conditions {
                    switch c.form {
                    case .expr(let root):
                        out.append(
                            .expr(inline(root, vars: vars), message: c.otherwise, floats: floatNames(root, floats)))
                    case .match(let name, _, let p):
                        let a = automata[p]!.0
                        var caps: [(tag: Int32, slot: Int32)] = []
                        for (t, tag) in a.tags.enumerated() {
                            guard case .capture(let cname, let range, true) = tag else { continue }
                            let slot = Int32(kinds.count)
                            kinds.append(range == nil ? .text : .integer)
                            vars[cname] = (slot, kinds.last!)
                            caps.append((Int32(t), slot))
                        }
                        let s = summarizePattern(p)
                        var bound = s[Int(p) - Int(r.patterns[Int(p)].start)].bound
                        if let own = lenBound(p, conditions) { bound = min(bound ?? own, own) }
                        out.append(
                            .match(
                                vars[name]!.slot, CompiledMatch(automaton: a, bound: bound), message: c.otherwise,
                                captures: caps))
                    }
                }
                clauses[r.binders[Int(b)].tag] = CompiledClause(
                    binder: names.map(\.path), kinds: kinds, conditions: out)
            }
        }
        return CompiledTypeRule(name: file.types[d].name, tagClause: tagClause, clauses: clauses)
    }
}

// ── evaluating ──────────────────────────────────────────────────

/// A compared-only number (§6.6): an exact decimal (`Int`, `UInt64`,
/// `Decimal`), or a float.
enum Compared: Sendable {
    case decimal(ExactDecimal)
    case float(Double)

    /// Compares with another of the same type, or with an integer literal: <0, 0 or >0.
    func compare(_ other: Compared) -> Int {
        switch (self, other) {
        case (.decimal(let a), .decimal(let b)): return a.compare(b)
        case (.float(let a), .float(let b)): return a < b ? -1 : (a > b ? 1 : 0)
        case (.float(let a), .decimal(let b)): return -Compared.float(b.double).compare(.float(a))
        case (.decimal(let a), .float(let b)): return Compared.float(a.double).compare(.float(b))
        }
    }

    var isNaN: Bool { if case .float(let d) = self { d.isNaN } else { false } }
}

/// An exact decimal number: `digits` × 10^`exponent`, with a sign.
struct ExactDecimal: Sendable {
    let negative: Bool
    /// Without leading zeros; empty for zero.
    let digits: [UInt8]
    let exponent: Int

    init(_ n: Int64) {
        negative = n < 0
        let m = n.magnitude
        digits = m == 0 ? [] : Array(String(m).utf8).map { $0 - 48 }
        exponent = 0
    }

    /// Parses a haus number in decimal (`-12.5e3`), or nil.
    init?(_ literal: String) {
        var s = Substring(literal)
        var negative = false
        if s.first == "-" {
            negative = true
            s = s.dropFirst()
        } else if s.first == "+" {
            s = s.dropFirst()
        }
        var mantissa = s
        var exp = 0
        if let e = s.firstIndex(where: { $0 == "e" || $0 == "E" }) {
            guard let x = Int(s[s.index(after: e)...].replacingOccurrences(of: "+", with: "")) else { return nil }
            exp = x
            mantissa = s[..<e]
        }
        var ds: [UInt8] = []
        var fraction = 0
        var dot = false
        for c in mantissa.utf8 {
            if c == UInt8(ascii: ".") {
                dot = true
            } else if c == UInt8(ascii: "_") {
                continue
            } else if isDigit(c) {
                ds.append(c - 48)
                if dot { fraction += 1 }
            } else {
                return nil
            }
        }
        let lead = ds.firstIndex { $0 != 0 } ?? ds.count
        var trimmed = Array(ds[lead...])
        var e2 = exp - fraction
        while let last = trimmed.last, last == 0 {
            trimmed.removeLast()
            e2 += 1
        }
        self.negative = negative && !trimmed.isEmpty
        self.digits = trimmed
        self.exponent = trimmed.isEmpty ? 0 : e2
    }

    var double: Double {
        Double(
            (negative ? "-" : "") + (digits.isEmpty ? "0" : String(decoding: digits.map { $0 + 48 }, as: UTF8.self))
                + "e\(exponent)") ?? 0
    }

    func compare(_ b: ExactDecimal) -> Int {
        if digits.isEmpty { return b.digits.isEmpty ? 0 : (b.negative ? 1 : -1) }
        if b.digits.isEmpty { return negative ? -1 : 1 }
        if negative != b.negative { return negative ? -1 : 1 }
        let sign = negative ? -1 : 1
        // Magnitudes by their order, then digit by digit.
        let (oa, ob) = (digits.count + exponent, b.digits.count + b.exponent)
        if oa != ob { return oa < ob ? -sign : sign }
        for i in 0..<max(digits.count, b.digits.count) {
            let x = i < digits.count ? digits[i] : 0
            let y = i < b.digits.count ? b.digits[i] : 0
            if x != y { return x < y ? -sign : sign }
        }
        return 0
    }
}

/// A value while a condition is evaluated.
enum RuleValue: Sendable {
    case int(Int64)
    /// A text, compared by its code points; a capture shares the text it is from.
    case text(Substring)
    case bytes([UInt8])
    case bool(Bool)
    case number(Compared)
    /// A capture that took no part.
    case absent

    var bool: Bool { if case .bool(let b) = self { b } else { false } }

    /// A literal's value: an integer, a decimal beyond 64 bits, or a text.
    init(literal l: RuleLiteral) {
        switch l {
        case .number(let neg, let k):
            if let x = k.int64 {
                self = .int(neg ? -x : x)
            } else {
                self = .number(.decimal(ExactDecimal((neg ? "-" : "") + k.digits)!))
            }
        case .text(let s): self = .text(Substring(String(String.UnicodeScalarView(s))))
        }
    }
}

extension Program {
    /// Evaluates the program with the values of its slots: the value of its
    /// last operation. The values of the operations live on the stack.
    func run(_ slots: UnsafeBufferPointer<RuleValue>) -> RuleValue {
        withUnsafeTemporaryAllocation(of: RuleValue.self, capacity: ops.count) { v in
            defer { _ = v.baseAddress!.deinitialize(count: ops.count) }
            func int(_ i: Int32) -> Int64 { if case .int(let x) = v[Int(i)] { x } else { 0 } }
            for (i, op) in ops.enumerated() {
                let out: RuleValue
                switch op {
                case .int(let x): out = .int(x)
                case .text(let s): out = s
                case .variable(let s): out = slots[Int(s)]
                case .neg(let a): out = .int(-int(a))
                case .not(let a): out = .bool(!v[Int(a)].bool)
                case .add(let a, let b): out = .int(int(a) + int(b))
                case .sub(let a, let b): out = .int(int(a) - int(b))
                case .mul(let a, let b): out = .int(int(a) * int(b))
                case .div(let a, let k): out = .int(floorDiv(int(a), k))
                case .mod(let a, let k): out = .int(floorMod(int(a), k))
                case .compare(let op, let a, let b): out = .bool(compareValues(op, v[Int(a)], v[Int(b)]))
                case .and(let a, let b): out = .bool(v[Int(a)].bool && v[Int(b)].bool)
                case .or(let a, let b): out = .bool(v[Int(a)].bool || v[Int(b)].bool)
                case .inRange(let a, let lo, let hi):
                    out = .bool(
                        compareValues(.le, v[Int(lo)], v[Int(a)]) && compareValues(.le, v[Int(a)], v[Int(hi)]))
                case .inSet(let a, let values):
                    let x = v[Int(a)]
                    out = .bool(values.contains { compareValues(.eq, x, $0) })
                case .ifThen(let c, let a, let b): out = v[Int(c)].bool ? v[Int(a)] : v[Int(b)]
                case .len(let a):
                    switch v[Int(a)] {
                    case .text(let s): out = .int(Int64(s.unicodeScalars.count))
                    case .bytes(let b): out = .int(Int64(b.count))
                    default: out = .int(0)
                    }
                case .has(let s):
                    if case .absent = slots[Int(s)] { out = .bool(false) } else { out = .bool(true) }
                case .coalesce(let s, let d):
                    if case .absent = slots[Int(s)] { out = d } else { out = slots[Int(s)] }
                }
                (v.baseAddress! + i).initialize(to: out)
            }
            return v[ops.count - 1]
        }
    }
}

/// `a op b` on two values of kinds the checks allow (§6.2).
func compareValues(_ op: BinaryOp, _ a: RuleValue, _ b: RuleValue) -> Bool {
    let c: Int
    switch (a, b) {
    case (.int(let x), .int(let y)): c = x < y ? -1 : (x > y ? 1 : 0)
    case (.text(let x), .text(let y)): c = x.utf8.elementsEqual(y.utf8) ? 0 : 1
    case (.number(let x), .number(let y)): c = x.compare(y)
    case (.number(let x), .int(let y)): c = x.compare(.decimal(ExactDecimal(y)))
    case (.int(let x), .number(let y)): c = Compared.decimal(ExactDecimal(x)).compare(y)
    // A literal beyond 64 bits in a set matches no integer.
    default: return op == .ne
    }
    switch op {
    case .eq: return c == 0
    case .ne: return c != 0
    case .lt: return c < 0
    case .le: return c <= 0
    case .gt: return c > 0
    default: return c >= 0
    }
}

/// Why a rule rejects a value: its message (§9.3).
struct RuleRejection: Error, Sendable {
    let message: String
}

extension CompiledMatch {
    /// Checks `text` (§9.2): length first, the match, then the captures'
    /// ranges and the named patterns' conditions, innermost first and left
    /// to right. `keep` is handed the values of the tags of the reading.
    func check(
        _ text: Substring, message: String?, lengthFirst: Bool, named: [Int: [(Program, String?)]],
        keep: (UnsafeBufferPointer<RuleValue>) -> Void = { _ in }
    ) throws(RuleRejection) {
        if lengthFirst, let n = bound, text.utf8.count > n, text.unicodeScalars.count > n {
            throw RuleRejection(message: "longer than \(n) characters")
        }
        var contiguous = text
        let rejection = contiguous.withUTF8 { bytes in
            match(automaton, bytes) { caps -> RuleRejection? in
                guard let caps else { return RuleRejection(message: message ?? "does not match") }
                return withUnsafeTemporaryAllocation(of: RuleValue.self, capacity: steps.count) { values in
                    values.initialize(repeating: .absent)
                    defer { values.deinitialize() }
                    if let failed = readTags(text, bytes, caps, values, message: message, named: named) {
                        return failed
                    }
                    keep(UnsafeBufferPointer(values))
                    return nil
                }
            }
        }
        if let rejection { throw rejection }
    }

    /// Reads the tags of a reading of `text` (its bytes, and the tags'
    /// offsets in them) into `values`, checking the captures' ranges and the
    /// named patterns' conditions: the first rejection, or nil.
    private func readTags(
        _ text: Substring, _ bytes: UnsafeBufferPointer<UInt8>, _ caps: UnsafeBufferPointer<Int32>,
        _ values: UnsafeMutableBufferPointer<RuleValue>, message: String?, named: [Int: [(Program, String?)]]
    ) -> RuleRejection? {
        let utf8 = text.utf8
        // Tags are numbered in post-order: innermost first, left to right.
        for (t, step) in steps.enumerated() {
            let (from, to) = (Int(caps[2 * t]), Int(caps[2 * t + 1]))
            guard from >= 0 else { continue }
            switch step.kind {
            case .text:
                let start = utf8.index(utf8.startIndex, offsetBy: from)
                values[t] = .text(Substring(utf8[start..<utf8.index(start, offsetBy: to - from)]))
            case .integer:
                // An integer capture reads digits only.
                var n: Int64 = 0
                for b in bytes[from..<to] { n = n * 10 + Int64(b - UInt8(ascii: "0")) }
                guard step.range.contains(n) else {
                    return RuleRejection(message: message ?? "a capture is out of its range")
                }
                values[t] = .int(n)
            case .marker:
                guard let conditions = named[step.pattern] else { continue }
                let count = step.slots.count
                let failed = withUnsafeTemporaryAllocation(of: RuleValue.self, capacity: count) { env in
                    for (k, slot) in markerSlots[step.slots].enumerated() {
                        (env.baseAddress! + k).initialize(to: values[Int(slot)])
                    }
                    defer { env.deinitialize() }
                    return conditions.first { !$0.0.holds(UnsafeBufferPointer(env)) }
                }
                if let (_, own) = failed {
                    return RuleRejection(message: own ?? message ?? "a condition does not hold")
                }
            }
        }
        return nil
    }
}

extension CompiledRules {
    /// Checks a value of type definition `d` with its rule (§9.1); `value`
    /// is the value its shape decoded.
    func check(_ d: Int, _ value: HausValue) throws(RuleRejection) {
        guard let rule = types[d], case .variant(let tag, let args) = value else { return }
        if let (m, message) = rule.tagClause {
            guard args.isEmpty else { throw RuleRejection(message: message ?? "does not match") }
            try m.check(Substring(tag.name), message: message, lengthFirst: false, named: namedConditions)
        }
        guard let clause = rule.clauses[tag.name] else { return }
        try withSlots(clause) { slots throws(RuleRejection) in
            for (k, path) in clause.binder.enumerated() {
                guard let v = argument(value, path), let rv = ruleValue(v, clause.kinds[k]) else { return }
                slots[k] = rv
            }
            try checkClause(clause, slots)
        }
    }

    /// Runs `body` with the slots of `clause`, absent, on the stack.
    func withSlots(
        _ clause: CompiledClause, _ body: (UnsafeMutableBufferPointer<RuleValue>) throws(RuleRejection) -> Void
    ) throws(RuleRejection) {
        try withUnsafeTemporaryAllocation(of: RuleValue.self, capacity: clause.kinds.count) {
            slots throws(RuleRejection) in
            slots.initialize(repeating: .absent)
            defer { slots.deinitialize() }
            try body(slots)
        }
    }

    /// Checks the conditions of a clause in source order (§9.1).
    func checkClause(_ clause: CompiledClause, _ slots: UnsafeMutableBufferPointer<RuleValue>) throws(RuleRejection) {
        for c in clause.conditions {
            switch c {
            case .expr(let prog, let message, let floats):
                let nan = floats.contains { if case .number(let n) = slots[Int($0)] { n.isNaN } else { false } }
                if nan || !prog.holds(UnsafeBufferPointer(slots)) {
                    throw RuleRejection(message: message ?? "a condition does not hold")
                }
            case .match(let slot, let m, let message, let captures):
                guard case .text(let s) = slots[Int(slot)] else { continue }
                try m.check(s, message: message, lengthFirst: true, named: namedConditions) { values in
                    for (tag, cs) in captures { slots[Int(cs)] = values[Int(tag)] }
                }
            }
        }
    }

    /// Checks the value `TYPE(s)` of a batch line (Appendix A): the tag
    /// clause, then the clause of the case `tag`, its binder given `s`.
    func checkString(_ d: Int, tag: String, _ s: String) throws(RuleRejection) {
        guard let rule = types[d] else { return }
        if let (_, message) = rule.tagClause { throw RuleRejection(message: message ?? "does not match") }
        guard let clause = rule.clauses[tag] else { return }
        try checkString(clause, s)
    }

    /// Checks a string with a clause whose binder gives it to its text slots.
    func checkString(_ clause: CompiledClause, _ s: String) throws(RuleRejection) {
        try withSlots(clause) { slots throws(RuleRejection) in
            for k in clause.binder.indices where clause.kinds[k] == .text { slots[k] = .text(Substring(s)) }
            try checkClause(clause, slots)
        }
    }

    /// Checks the value without payload whose tag is `s` with the tag clause
    /// only (Appendix A, `@TYPE` lines).
    func checkTag(_ d: Int, _ s: String) throws(RuleRejection) {
        guard let (m, message) = types[d]?.tagClause else { return }
        try m.check(Substring(s), message: message, lengthFirst: false, named: namedConditions)
    }
}

/// The argument at `path` of a variant value: one argument index per binder level.
func argument(_ v: HausValue, _ path: [Int]) -> HausValue? {
    var v = v
    for k in path {
        guard case .variant(_, let args) = v, k < args.count else { return nil }
        v = args[k]
    }
    return v
}

/// A decoded value as the rule sees it, for a slot of kind `kind`.
func ruleValue(_ v: HausValue, _ kind: Kind) -> RuleValue? {
    switch (kind, v) {
    case (.text, .string(let s)): return .text(Substring(s))
    case (.bytes, .bytes(let b)): return .bytes(b)
    case (.integer, .number(let n)): return Int64(n.literal).map { .int($0) }
    case (.number(let b), .number(let n)):
        if b.isFloat {
            return (b == .float32 ? Float(n.literal).map(Double.init) : Double(n.literal)).map { .number(.float($0)) }
        }
        return ExactDecimal(n.literal).map { .number(.decimal($0)) }
    case (.number(let b), .variant(let tag, _)) where b.isFloat:
        switch tag.name {
        case "NaN": return .number(.float(.nan))
        case "Infinity": return .number(.float(.infinity))
        case "NegInfinity": return .number(.float(-.infinity))
        default: return nil
        }
    default: return nil
    }
}
