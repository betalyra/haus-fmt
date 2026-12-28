// Expressions of the rule language (spec/rules.md §6): their literals, their
// names, and their kinds.
//
// An expression is resolved once, where it is written, to a list of nodes,
// inner ones first (``FlatExpr``); its kinds and its operations
// (RuleProgram.swift) are then found by loops over the list. A call is taken
// with a list of the calls under way, not on the call stack, so that a chain
// of functions may be as long as the load cost allows (§7.6).

// ── numbers ─────────────────────────────────────────────────────

/// A number: 0.digits × 10^point. Two compare in time linear in their digits,
/// whatever their exponents.
struct ExactDecimal: Hashable, Sendable {
    private(set) var isNegative = false
    /// ASCII digits without zeros at either end; empty for zero.
    private(set) var digits: [UInt8] = []
    private(set) var point = 0

    static let zero = ExactDecimal("0")

    /// Reads a number in decimal, as it is written: `-12.5e3`.
    init(_ literal: String) {
        var isFraction = false
        var exponent = 0
        var zeros = 0  // read, and not yet known to stand before another digit
        withUTF8(literal) { b in
            digits.reserveCapacity(b.count)
            var i = 0
            if i < b.count, b[i] == ASCII.minus || b[i] == UInt8(ascii: "+") {
                isNegative = b[i] == ASCII.minus
                i = 1
            }
            while i < b.count {
                let c = b[i]
                i += 1
                if c == ASCII.dot {
                    isFraction = true
                } else if c == UInt8(ascii: "e") || c == UInt8(ascii: "E") {
                    let written = String(decoding: Bytes(rebasing: b[i...]), as: UTF8.self)
                    let isDown = i < b.count && b[i] == ASCII.minus
                    exponent = max(-satMax, min(satMax, Int(written) ?? (isDown ? -satMax : satMax)))
                    break
                } else if c != ASCII.zero {
                    if zeros > 0 { digits += repeatElement(ASCII.zero, count: zeros) }
                    zeros = 0
                    digits.append(c)
                    if !isFraction { point += 1 }
                } else if digits.isEmpty {
                    if isFraction { point -= 1 }
                } else {
                    zeros += 1
                    if !isFraction { point += 1 }
                }
            }
        }
        if digits.isEmpty { (isNegative, point) = (false, 0) } else { point += exponent }
    }

    /// The digits of a literal of the rule language, after a minus or not.
    init(_ digits: String, negative: Bool) {
        self.init(digits)
        if !self.digits.isEmpty { isNegative = negative }
    }

    var isPositive: Bool { !digits.isEmpty && !isNegative }

    /// Whether it is a whole number.
    var isWhole: Bool { point >= digits.count }

    private var sign: Int { digits.isEmpty ? 0 : isNegative ? -1 : 1 }

    /// Below 0, 0 or above 0 as it is less than, equal to or more than `other`.
    func compare(_ other: ExactDecimal) -> Int {
        let (s, t) = (sign, other.sign)
        if s != t || s == 0 { return s - t }
        if point != other.point { return point < other.point ? -s : s }
        let common = min(digits.count, other.digits.count)
        for i in 0..<common where digits[i] != other.digits[i] { return digits[i] < other.digits[i] ? -s : s }
        return digits.count == other.digits.count ? 0 : digits.count < other.digits.count ? -s : s
    }
}

// ── literals ────────────────────────────────────────────────────

/// The number and string literals of a file. Equal ones are one (§7.2), so
/// two literals compare by which one they are.
struct RuleLiterals {
    struct Entry {
        /// A string's characters; nil for a number.
        var text: String?
        /// How many there are.
        var length = 0
        var decimal = ExactDecimal("0")
        /// Whether it is a whole number that fits 64 bits before its minus
        /// (§6.5), and its value then.
        var fits = false
        var int: Int64 = 0

        /// Its value in a set of integers, if it has 64 bits: also -2^63,
        /// which doesn't fit before its minus (§6.5).
        var element: Int64? { fits ? int : decimal.compare(Self.least) == 0 ? .min : nil }
        private static let least = ExactDecimal("9223372036854775808", negative: true)

        /// Whether it is a whole number of at most `limit` in magnitude.
        func isAtMost(_ limit: Int64) -> Bool { fits && int <= limit && int >= -limit }
    }

    private(set) var list: [Entry] = []
    private var texts: [CodePointKey: Int32] = [:]
    private var numbers: [ExactDecimal: Int32] = [:]

    subscript(_ i: Int32) -> Entry { list[Int(i)] }

    mutating func add(text: String) -> Int32 {
        let key = CodePointKey(string: text)
        if let i = texts[key] { return i }
        let i = Int32(list.count)
        texts[key] = i
        list.append(Entry(text: text, length: codePoints(in: text.utf8)))
        return i
    }

    /// The literal of digits, with a `.` if it has a fraction.
    mutating func add(number digits: String, negative: Bool) -> Int32 {
        let decimal = ExactDecimal(digits, negative: negative)
        if let i = numbers[decimal] { return i }
        var entry = Entry(decimal: decimal)
        if decimal.isWhole && decimal.point <= 19 {
            let zeros = repeatElement(ASCII.zero, count: decimal.point - decimal.digits.count)
            let written = String(decoding: [ASCII.zero] + decimal.digits + zeros, as: UTF8.self)
            if let value = Int64(written) { (entry.fits, entry.int) = (true, negative ? -value : value) }
        }
        let i = Int32(list.count)
        numbers[decimal] = i
        list.append(entry)
        return i
    }
}

// ── kinds ───────────────────────────────────────────────────────

/// The kind of an expression (§6.1).
enum RuleKind: UInt8, Sendable {
    case integer, text, bytes, collection
    /// A number literal with a fraction.
    case fraction
    case condition
    // Compared-only numbers, one kind per type (§6.6).
    case int, uint64, decimal, float32, float64

    var isComparedOnly: Bool { rawValue >= RuleKind.int.rawValue }
    var isFloat: Bool { self == .float32 || self == .float64 }

    /// Whether a compared-only number of this kind compares with a number
    /// literal: a float must hold it exactly, and only a `Decimal` compares
    /// with a fraction (§6.6).
    func takes(_ x: RuleLiterals.Entry, fraction: Bool) -> Bool {
        switch self {
        case .decimal: true
        case .float64: !fraction && x.isAtMost(1 << 53)
        case .float32: !fraction && x.isAtMost(1 << 24)
        default: !fraction
        }
    }
}

// ── expressions as lists ────────────────────────────────────────

/// What a node of an expression does, with its operands a, b and c.
enum ExprOp: UInt8, Sendable {
    /// The literal a.
    case number, text
    /// The parameter a.
    case param
    /// The name a of the scope.
    case variable
    case paren
    case neg, not
    case add, sub, mul, div, mod
    case and, or
    case eq, ne, lt, le, gt, ge
    /// a in b..c
    case inRange
    /// a in the set b
    case inSet
    /// if a then b else c
    case choose
    case len
    /// Whether the capture a took part.
    case has
    /// The capture a, or the literal b.
    case orElse
    /// The function a, of `args`.
    case call

    init(_ op: BinaryOp) {
        self =
            switch op {
            case .add: .add
            case .sub: .sub
            case .mul: .mul
            case .div: .div
            case .mod: .mod
            case .and: .and
            case .or: .or
            case .eq: .eq
            case .ne: .ne
            case .lt: .lt
            case .le: .le
            case .gt: .gt
            case .ge: .ge
            }
    }
}

/// An expression as a list of nodes, each after its operands, its own the last.
final class FlatExpr {
    struct Node {
        let op: ExprOp
        var a: Int32 = 0
        var b: Int32 = 0
        var c: Int32 = 0
        /// The operands of a call.
        var args: [Int32] = []
        /// Of a number: whether it is written with a fraction.
        var isFraction = false
        let pos: Int
    }

    fileprivate(set) var nodes: [Node] = []
    /// Its nodes as they are written (§7.2).
    fileprivate(set) var size = 0
    /// The names of the scope written in it, each once.
    fileprivate(set) var names: [Int32] = []
}

/// The set of an `in { … }`.
struct RuleSet {
    struct Element {
        let literal: Int32
        let isFraction: Bool
    }

    let elements: [Element]
    /// The first set of the file with the same elements in the same order.
    let same: Int32

    /// What looking a value up in it takes (§7.4).
    var lookupSteps: Int { 1 + (Int.bitWidth - (elements.count - 1).leadingZeroBitCount) }
}

/// A binder name or a capture.
struct RuleVariable {
    let name: String
    let kind: RuleKind
    var isCapture = false
    var mayBeAbsent = false
}

/// What names stand for where an expression is written: the parameters of a
/// function, or the binder names and captures so far.
struct RuleScope {
    /// Nil outside functions.
    var params: [String: Int32]?
    private(set) var variables: [RuleVariable] = []
    private(set) var byName: [String: Int32] = [:]
    /// By variable: the expression it was last found in.
    private var seenIn: [Int] = []
    private var expressions = 0

    init(params: [String: Int32]? = nil) { self.params = params }

    mutating func add(_ v: RuleVariable) {
        byName[v.name] = Int32(variables.count)
        variables.append(v)
        seenIn.append(0)
    }

    mutating func startExpression() { expressions += 1 }

    /// Whether the variable `i` is found for the first time in this expression.
    mutating func isFirstUse(_ i: Int32) -> Bool {
        guard seenIn[Int(i)] != expressions else { return false }
        seenIn[Int(i)] = expressions
        return true
    }
}

/// A function of the file.
struct RuleFunction {
    let name: String
    let pos: Int
    let params: Int
    let body: FlatExpr
    var isCalled = false
    /// Its parameters' kinds, fixed at its first call, and its body's (§6.4).
    var kinds: [RuleKind]?
    var kind = RuleKind.integer
}

extension RuleChecker {
    /// Resolves the names of the expression `root`, and checks what doesn't
    /// need its kinds.
    func flatten(_ root: Int32, _ scope: inout RuleScope) throws(SchemaFailure) -> FlatExpr {
        let exprs = file.rules.exprs
        let start = Int(exprs[Int(root)].start)
        let out = FlatExpr()
        scope.startExpression()
        /// The node of each expression inside, by its place from `start` on.
        var made = [Int32](repeating: -1, count: Int(root) - start + 1)
        for i in start...Int(root) {
            let e = exprs[i]
            // What a node reads itself: the digits of `-5`, the name in `has(x)`.
            if i < Int(root), isPart(Int32(i), of: exprs[i + 1]) { continue }
            func operand(_ k: Int32) -> Int32 { made[Int(k) - start] }
            let node: FlatExpr.Node
            out.size += 1
            switch e.form {
            case .number(let digits): node = number(digits, negative: false, e.pos)
            case .neg(let a):
                if case .number(let digits) = exprs[Int(a)].form {
                    node = number(digits, negative: true, e.pos)
                } else {
                    node = .init(op: .neg, a: operand(a), pos: e.pos)
                }
            case .text(let s): node = .init(op: .text, a: literals.add(text: s), pos: e.pos)
            case .name(let name): node = try variable(name, e.pos, &scope, out)
            case .paren(let a):
                out.size -= 1
                node = .init(op: .paren, a: operand(a), pos: e.pos)
            case .not(let a): node = .init(op: .not, a: operand(a), pos: e.pos)
            case .binary(let op, let a, let b):
                node = .init(op: ExprOp(op), a: operand(a), b: operand(b), pos: e.pos)
                try checkLiteralOperands(node, out)
            case .inRange(let a, let b, let c):
                node = .init(op: .inRange, a: operand(a), b: operand(b), c: operand(c), pos: e.pos)
            case .inSet(let a, let elements):
                out.size += elements.count
                node = .init(op: .inSet, a: operand(a), b: set(elements), pos: e.pos)
            case .ifThen(let a, let b, let c):
                node = .init(op: .choose, a: operand(a), b: operand(b), c: operand(c), pos: e.pos)
            case .call("len", let args):
                guard args.count == 1 else { throw invalid(e.pos, "len takes one argument") }
                node = .init(op: .len, a: operand(args[0]), pos: e.pos)
            case .call("has", let args):
                guard args.count == 1, case .name(let name) = exprs[Int(args[0])].form else {
                    throw invalid(e.pos, "has takes a capture")
                }
                node = .init(op: .has, a: try capture(name, "has", e.pos, scope), pos: e.pos)
            case .call(let name, let args):
                node = .init(op: .call, a: try function(name, args.count, e.pos), args: args.map(operand), pos: e.pos)
            case .coalesce(let name, let literal):
                let a = try capture(name, "??", e.pos, scope)
                node = .init(
                    op: .orElse, a: a, b: try defaultValue(literal, scope.variables[Int(a)].kind, e.pos), pos: e.pos)
            }
            made[i - start] = Int32(out.nodes.count)
            out.nodes.append(node)
        }
        return out
    }

    /// Whether `next` reads the expression `i` itself, as a literal's digits
    /// or a capture's name.
    private func isPart(_ i: Int32, of next: ExprNode) -> Bool {
        switch next.form {
        case .neg(i): if case .number = file.rules.exprs[Int(i)].form { true } else { false }
        case .call("has", let args): args == [i]
        default: false
        }
    }

    private func number(_ digits: String, negative: Bool, _ pos: Int) -> FlatExpr.Node {
        .init(
            op: .number, a: literals.add(number: digits, negative: negative), isFraction: hasFraction(digits),
            pos: pos)
    }

    private func variable(
        _ name: String, _ pos: Int, _ scope: inout RuleScope, _ out: FlatExpr
    ) throws(SchemaFailure) -> FlatExpr.Node {
        if let params = scope.params {
            guard let p = params[name] else {
                throw invalid(
                    pos,
                    "\(quoteForMessage(name)) is not a parameter of the function: a body uses its parameters only")
            }
            return .init(op: .param, a: p, pos: pos)
        }
        guard let i = scope.byName[name] else {
            throw invalid(pos, "\(quoteForMessage(name)) is not a binder name or a capture defined before")
        }
        if scope.variables[Int(i)].mayBeAbsent {
            throw invalid(pos, "the capture \(quoteForMessage(name)) may be absent: use has(…) or … ?? default")
        }
        if scope.isFirstUse(i) { out.names.append(i) }
        return .init(op: .variable, a: i, pos: pos)
    }

    private func capture(_ name: String, _ what: String, _ pos: Int, _ scope: RuleScope) throws(SchemaFailure) -> Int32
    {
        guard let i = scope.byName[name], scope.variables[Int(i)].isCapture else {
            throw invalid(pos, "\(what) takes a capture")
        }
        return i
    }

    private func defaultValue(_ l: RuleLiteral, _ kind: RuleKind, _ pos: Int) throws(SchemaFailure) -> Int32 {
        switch l {
        case .text(let s) where kind == .text: return literals.add(text: s)
        case .number(let negative, let digits) where kind == .integer && !hasFraction(digits):
            return literals.add(number: digits, negative: negative)
        default: throw invalid(pos, "the default after ?? is a literal of the capture's kind")
        }
    }

    private func function(_ name: String, _ args: Int, _ pos: Int) throws(SchemaFailure) -> Int32 {
        guard let f = functionOf[name] else {
            throw invalid(pos, "\(quoteForMessage(name)) is not a function defined before")
        }
        let takes = functions[Int(f)].params
        guard takes == args else {
            throw invalid(pos, "\(quoteForMessage(name)) takes \(takes) argument(s), found \(args)")
        }
        functions[Int(f)].isCalled = true
        return f
    }

    /// Checks that `*`, `div` and `mod` have their number literal (§6.2).
    private func checkLiteralOperands(_ n: FlatExpr.Node, _ out: FlatExpr) throws(SchemaFailure) {
        let (a, b) = (out.nodes[Int(n.a)], out.nodes[Int(n.b)])
        if n.op == .mul && a.op != .number && b.op != .number {
            throw invalid(
                n.pos, "* needs a number literal on one side (written as a number, not in parentheses)")
        }
        if n.op == .div || n.op == .mod, b.op != .number || !literals[b.a].decimal.isPositive {
            throw invalid(b.pos, "div and mod take a positive number literal")
        }
    }

    /// The set of a written `in { … }`.
    private func set(_ list: [RuleLiteral]) -> Int32 {
        let elements = list.map { l in
            switch l {
            case .text(let s): RuleSet.Element(literal: literals.add(text: s), isFraction: false)
            case .number(let negative, let digits):
                RuleSet.Element(
                    literal: literals.add(number: digits, negative: negative), isFraction: hasFraction(digits))
            }
        }
        let n = Int32(sets.count)
        let key = elements.map(\.literal)
        let same = setOf[key] ?? n
        setOf[key] = same
        sets.append(RuleSet(elements: elements, same: same))
        return n
    }

    // ── kinds ───────────────────────────────────────────────────

    /// The kind of an expression (§6.1, §6.2). A function's first call fixes
    /// its parameters' kinds, and has its body looked at, once.
    func kind(of f: FlatExpr, _ variables: [RuleVariable] = []) throws(SchemaFailure) -> RuleKind {
        try step(f.size, at: f.nodes.last?.pos ?? 0)
        struct Call {
            let expr: FlatExpr
            /// The function whose body it is.
            var function: Int32?
            /// Where the kinds of its nodes start in `kinds`.
            let base: Int
            var params: [RuleKind] = []
        }
        var calls = [Call(expr: f, base: 0)]
        var kinds: [RuleKind] = []
        while let x = calls.last {
            let next = kinds.count - x.base
            if next == x.expr.nodes.count {
                let k = kinds[kinds.count - 1]
                guard let fn = x.function else { return k }
                kinds.removeLast(next)
                functions[Int(fn)].kind = k
                calls.removeLast()
                kinds.append(k)
                continue
            }
            let n = x.expr.nodes[next]
            var why: String?
            if n.op == .call {
                let given = n.args.map { kinds[x.base + Int($0)] }
                if given.contains(.fraction) {
                    why = "a number with a fraction is only compared with a Decimal"
                } else if let fixed = functions[Int(n.a)].kinds {
                    if fixed == given {
                        kinds.append(functions[Int(n.a)].kind)
                        continue
                    }
                    why =
                        "\(quoteForMessage(functions[Int(n.a)].name)) is called with arguments of other kinds than "
                        + "at its first call"
                } else {
                    functions[Int(n.a)].kinds = given
                    try step(functions[Int(n.a)].body.size, at: n.pos)
                    calls.append(
                        Call(expr: functions[Int(n.a)].body, function: n.a, base: kinds.count, params: given))
                    continue
                }
            } else {
                // A slice still in use would have `append` copy all kinds.
                let found = kind(n, x.expr, kinds[x.base...], x.params, variables)
                switch found {
                case .success(let k):
                    kinds.append(k)
                    continue
                case .failure(let e): why = e.why
                }
            }
            var message = why ?? ""
            var pos = n.pos
            if let fn = x.function {
                message = "in \(quoteForMessage(functions[Int(fn)].name)): \(message)"
                // The place in the definition itself.
                pos = f.nodes[calls[1].base].pos
            }
            throw invalid(pos, message)
        }
        return .integer
    }

    /// Why an expression has no kind.
    private struct NoKind: Error {
        let why: String

        init(_ why: String) { self.why = why }
    }

    /// The kind of the node `n` of `f`, those of the nodes before it being `own`.
    private func kind(
        _ n: FlatExpr.Node, _ f: FlatExpr, _ own: ArraySlice<RuleKind>, _ params: [RuleKind],
        _ variables: [RuleVariable]
    ) -> Result<RuleKind, NoKind> {
        func of(_ i: Int32) -> RuleKind { own[own.startIndex + Int(i)] }
        func all(_ want: RuleKind, _ operands: Int32...) -> Bool { operands.allSatisfy { of($0) == want } }
        /// Whether the operand is a number literal that a compared-only number of the kind compares with.
        func isLiteral(_ i: Int32, for kind: RuleKind) -> Bool {
            let x = f.nodes[Int(i)]
            return x.op == .number && kind.isComparedOnly && kind.takes(literals[x.a], fraction: x.isFraction)
        }
        func when(_ holds: Bool, _ kind: RuleKind, else why: String) -> Result<RuleKind, NoKind> {
            holds ? .success(kind) : .failure(NoKind(why))
        }
        let arithmetic = "arithmetic takes integers"
        let conditions = "not, and and or take conditions"
        switch n.op {
        case .number: return .success(n.isFraction ? .fraction : .integer)
        case .text: return .success(.text)
        case .param: return .success(params[Int(n.a)])
        case .variable, .orElse: return .success(variables[Int(n.a)].kind)
        case .paren:
            return when(
                of(n.a) != .fraction, of(n.a),
                else: "a number with a fraction is only compared with a Decimal, not in parentheses")
        case .neg: return when(all(.integer, n.a), .integer, else: arithmetic)
        case .add, .sub, .mul, .div, .mod: return when(all(.integer, n.a, n.b), .integer, else: arithmetic)
        case .not: return when(all(.condition, n.a), .condition, else: conditions)
        case .and, .or: return when(all(.condition, n.a, n.b), .condition, else: conditions)
        case .eq, .ne, .lt, .le, .gt, .ge:
            let (a, b) = (of(n.a), of(n.b))
            if a == .text && b == .text {
                return when(n.op == .eq || n.op == .ne, .condition, else: "texts compare with == and != only")
            }
            return when(
                a == b && (a == .integer || a.isComparedOnly) || isLiteral(n.b, for: a) || isLiteral(n.a, for: b),
                .condition,
                else: "a comparison is of two integers, two texts, two numbers of one type, or a number and a literal "
                    + "it can hold")
        case .inRange:
            let a = of(n.a)
            if a == .integer {
                return when(all(.integer, n.b, n.c), .condition, else: "the ends of in a..b are integers")
            }
            return when(
                isLiteral(n.b, for: a) && isLiteral(n.c, for: a), .condition,
                else: "in a..b takes an integer, or a number and two literals it can hold")
        case .inSet:
            let a = of(n.a)
            let fits = sets[Int(n.b)].elements.allSatisfy { e in
                let x = literals[e.literal]
                if x.text != nil { return a == .text }
                return a == .integer ? !e.isFraction : a.isComparedOnly && a.takes(x, fraction: e.isFraction)
            }
            return when(fits, .condition, else: "the elements of a set are literals of the kind of what is in it")
        case .choose:
            let (a, b) = (of(n.b), of(n.c))
            return when(
                of(n.a) == .condition && a == b && (a == .integer || a == .condition), a,
                else: "if takes a condition, then two integers or two conditions")
        case .len:
            return when(
                [.text, .bytes, .collection].contains(of(n.a)), .integer,
                else: "len takes a text, bytes, an array or a map")
        case .has: return .success(.condition)
        case .call: return .failure(NoKind("a call of no kind"))
        }
    }
}
