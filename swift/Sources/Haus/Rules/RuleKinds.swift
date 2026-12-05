// Kinds (spec/rules.md §6.1, §6.2, step 2 of §8.2): what every expression
// is. A function's parameters take the kinds of its first call, where its
// body is checked once (§6.4); it is never inlined.

/// The kind of an expression (§6.1).
enum Kind: Hashable, Sendable {
    case integer
    /// A compared-only number of a type: `Int`, `UInt64`, `Decimal`, `Float32`, `Float64` (§6.6).
    case number(Builtin)
    case text
    case bytes
    case condition

    var described: String {
        switch self {
        case .integer: "an integer"
        case .number(let b): "a number of type \(b.rawValue), which is only compared"
        case .text: "a text"
        case .bytes: "bytes"
        case .condition: "a condition"
        }
    }

    /// The kind of a binder name for an argument of the prelude type `b`, or nil (§4.2).
    static func of(_ b: Builtin) -> Kind? {
        switch b {
        case .string: .text
        case .bytes: .bytes
        case .int8, .int16, .int32, .int64, .uint8, .uint16, .uint32: .integer
        case .int, .uint64, .decimal, .float32, .float64: .number(b)
        case .bool, .any: nil
        }
    }
}

/// A kind, and whether the expression is a number literal (`3`, `-3`,
/// not `(3)`): `*` takes one, and compared-only numbers compare with them.
struct AKind: Hashable, Sendable {
    var kind: Kind
    var literal = false
}

/// What a name stands for where an expression is checked.
struct Var: Sendable {
    var kind: Kind
    /// A capture (`has` and `??` apply to it).
    var capture = false
    var mayBeAbsent = false
    var literal = false
}

/// What a call of a function gives, while the kinds of the functions'
/// bodies are being worked out: a kind, or the first call of a function,
/// whose body is to be checked first.
enum CallKind {
    case known(Result<AKind, SchemaFailure>)
    case needs(FnCall)
}

/// A function and the kinds of its arguments.
struct FnCall: Hashable {
    let fn: Int
    let args: [Kind]
}

/// A function's kinds, fixed at its first call (§6.4): its parameters'
/// and what its body gives (or the error in its body).
struct FnKinds {
    let params: [Kind]
    let result: Result<AKind, SchemaFailure>
}

extension RuleCompiler {
    /// The kind of the expression `root` (§6.1), with `env` for its names,
    /// and `call` for the functions it calls. In a function's body
    /// (`inBody`), `has` and `??` are already rejected.
    func kindOf(
        _ root: Int32, env: (String) -> Var?, call: (Int, [AKind], Int) -> CallKind
    ) throws(SchemaFailure) -> CallKind {
        let e = r.exprs
        let start = Int(e[Int(root)].start)
        let end = Int(root)
        var kinds = [AKind](repeating: AKind(kind: .condition), count: end - start + 1)
        func k(_ i: Int32) -> AKind { kinds[Int(i) - start] }
        // The names that are the argument of a `has`: there a capture that may be absent is allowed.
        var hasArgument = Set<Int32>()
        for i in start...end {
            if case .call("has", let args) = e[i].form, args.count == 1 { hasArgument.insert(args[0]) }
        }
        for i in start...end {
            let n = e[i]
            let bad = { (why: String) in SchemaFailure(n.pos, .ruleInvalid, why) }
            var out = AKind(kind: .condition)
            switch n.form {
            case .number:
                out = AKind(kind: .integer, literal: true)
            case .text:
                out = AKind(kind: .text)
            case .name(let name):
                guard let v = env(name) else { throw bad("\(quoteForMessage(name)) is not defined here") }
                if v.mayBeAbsent && !hasArgument.contains(Int32(i)) {
                    throw bad(
                        "the capture \(name) may be absent: use it as has(\(name)) or \(name) ?? default (spec/rules.md §6.3)"
                    )
                }
                out = AKind(kind: v.kind, literal: v.literal)
            case .neg(let a):
                guard k(a).kind == .integer else { throw bad("- takes an integer, not \(k(a).kind.described)") }
                if case .number = e[Int(a)].form {
                    out = AKind(kind: .integer, literal: true)
                } else {
                    out = AKind(kind: .integer)
                }
            case .paren(let a):
                out = AKind(kind: k(a).kind)
            case .not(let a):
                guard k(a).kind == .condition else { throw bad("not takes a condition, not \(k(a).kind.described)") }
            case .binary(let op, let a, let b):
                out = try binaryKind(op, k(a), k(b), right: e[Int(b)], at: n.pos)
            case .inRange(let a, let lo, let hi):
                switch (k(a).kind, k(lo), k(hi)) {
                case (.integer, let l, let h) where l.kind == .integer && h.kind == .integer: break
                case (.number, let l, let h) where l.literal && h.literal: break
                default:
                    throw bad(
                        "in a..b takes an integer and integer ends, or a compared-only number and number literals")
                }
            case .inSet(let a, let lits):
                let numbers = lits.allSatisfy { if case .number = $0 { true } else { false } }
                let texts = lits.allSatisfy { if case .text = $0 { true } else { false } }
                switch k(a).kind {
                case .integer, .number: guard numbers else { throw bad("in { … } on a number takes number literals") }
                case .text: guard texts else { throw bad("in { … } on a text takes string literals") }
                default: throw bad("in { … } takes an integer, a text or a compared-only number")
                }
            case .ifThen(let c, let a, let b):
                guard k(c).kind == .condition else { throw bad("if takes a condition") }
                guard k(a).kind == k(b).kind, k(a).kind == .integer || k(a).kind == .condition else {
                    throw bad("the branches of an if are two integers or two conditions")
                }
                out = AKind(kind: k(a).kind)
            case .call(let name, let args):
                switch name {
                case "len":
                    guard args.count == 1 else { throw bad("len takes one argument") }
                    guard k(args[0]).kind == .text || k(args[0]).kind == .bytes else {
                        throw bad("len takes a text or bytes, not \(k(args[0]).kind.described)")
                    }
                    out = AKind(kind: .integer)
                case "has":
                    guard args.count == 1, case .name(let x) = e[Int(args[0])].form, env(x)?.capture == true else {
                        throw bad("has takes a capture: has(x)")
                    }
                default:
                    guard let f = functionIndex[name] else { throw bad("\(name) is not a function defined before") }
                    guard args.count == r.fns[f].params.count else {
                        throw bad("\(name) takes \(r.fns[f].params.count) argument(s), found \(args.count)")
                    }
                    switch call(f, args.map(k), n.pos) {
                    // A call is never a literal, whatever its body (§6.2).
                    case .known(.success(let kind)): out = AKind(kind: kind.kind)
                    case .known(.failure(let failure)): throw failure
                    case .needs(let need): return .needs(need)
                    }
                }
            case .coalesce(let x, let d):
                guard let v = env(x), v.capture else { throw bad("?? applies to a capture: x ?? default") }
                switch (v.kind, d) {
                case (.integer, .number), (.text, .text): out = AKind(kind: v.kind)
                default: throw bad("the default after ?? is of the capture's kind")
                }
            }
            kinds[i - start] = out
        }
        return .known(.success(kinds[end - start]))
    }

    /// The kind of `a op b` (§6.2).
    func binaryKind(
        _ op: BinaryOp, _ a: AKind, _ b: AKind, right: ExprNode, at: Int
    ) throws(SchemaFailure) -> AKind {
        func bad(_ why: String) -> SchemaFailure { SchemaFailure(at, .ruleInvalid, why) }
        switch op {
        case .add, .sub:
            guard a.kind == .integer && b.kind == .integer else { throw bad("\(op.symbol) takes two integers") }
            return AKind(kind: .integer)
        case .mul:
            guard a.kind == .integer && b.kind == .integer else { throw bad("* takes two integers") }
            guard a.literal || b.literal else {
                throw bad("* takes a number literal on one side (3 or -3; (3) is no literal)")
            }
            return AKind(kind: .integer)
        case .div, .mod:
            guard a.kind == .integer else { throw bad("\(op.symbol) takes an integer") }
            guard case .number(let k) = right.form else {
                throw bad("\(op.symbol) takes a positive number literal on its right, not negated, not in parentheses")
            }
            guard k != Nat(digits: "0") else { throw bad("\(op.symbol) 0: there is no division by zero") }
            return AKind(kind: .integer)
        case .eq, .ne, .lt, .le, .gt, .ge:
            switch (a.kind, b.kind) {
            case (.integer, .integer): break
            case (.text, .text) where op == .eq || op == .ne: break
            case (.number(let x), .number(let y)) where x == y: break
            case (.number, .integer) where b.literal: break
            case (.integer, .number) where a.literal: break
            default:
                throw bad("\(op.symbol) can't compare \(a.kind.described) with \(b.kind.described)")
            }
            return AKind(kind: .condition)
        case .and, .or:
            guard a.kind == .condition && b.kind == .condition else { throw bad("\(op.symbol) takes two conditions") }
            return AKind(kind: .condition)
        }
    }

    /// What a call of the function `g` with arguments of these kinds gives
    /// (§6.4): what its body gives, if the kinds are those of its first
    /// call; `rule-invalid` at the call if not; and if this is its first
    /// call, that its body is to be checked.
    func callKind(_ fixed: [Int: FnKinds], _ g: Int, _ args: [AKind], at: Int) -> CallKind {
        let kinds = args.map(\.kind)
        guard let known = fixed[g] else { return .needs(FnCall(fn: g, args: kinds)) }
        guard kinds == known.params else {
            let fn = r.fns[g]
            let first = known.params.map(\.described).joined(separator: ", ")
            return .known(
                .failure(
                    invalid(
                        at,
                        "\(fn.name) takes \(first), the kinds of its first call: a function's parameters take one kind (spec/rules.md §6.4)"
                    )))
        }
        return .known(known.result)
    }

    /// Checks the body of a function at its first call (§6.4), its
    /// parameters taking the kinds of the arguments there (a parameter is
    /// never a literal). The first calls in that body are worked out first,
    /// with a stack, not by recursion.
    mutating func resolveCall(_ wanted: FnCall) {
        var stack = [wanted]
        while let top = stack.last {
            if fnKinds[top.fn] != nil {
                stack.removeLast()
                continue
            }
            let fn = r.fns[top.fn]
            let params = Dictionary(fn.params.enumerated().map { ($1.name, $0) }, uniquingKeysWith: { a, _ in a })
            let fixed = fnKinds
            let outcome: Result<CallKind, SchemaFailure> = Result { () throws(SchemaFailure) in
                try kindOf(
                    fn.body,
                    env: { name in params[name].map { Var(kind: top.args[$0]) } },
                    call: { g, gargs, at in callKind(fixed, g, gargs, at: at) })
            }
            switch outcome {
            case .success(.needs(let key)): stack.append(key)
            case .success(.known(let result)): fnKinds[top.fn] = FnKinds(params: top.args, result: result)
            case .failure(let failure): fnKinds[top.fn] = FnKinds(params: top.args, result: .failure(failure))
            }
        }
    }

    /// The kind of an expression of a definition (not of a function's
    /// body), with `env` for its names: the bodies of the functions it
    /// calls are worked out as they are needed.
    mutating func checkKind(_ root: Int32, env: (String) -> Var?) throws(SchemaFailure) -> AKind {
        while true {
            let fixed = fnKinds
            let result = try kindOf(
                root, env: env,
                call: { g, gargs, at in callKind(fixed, g, gargs, at: at) })
            switch result {
            case .known(let k): return try k.get()
            case .needs(let need): resolveCall(need)
            }
        }
    }
}
