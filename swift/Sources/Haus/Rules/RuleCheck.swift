// Loading a schema file's rules (spec/rules.md §8): every definition in
// source order, each through the steps of §8.2, then the functions no
// definition calls; and the rules compiled for checking values (§9).

/// What the checks need of the file's types: their shapes, resolved.
struct RuleShapes {
    /// The instance of type definition `d` of the file, or the error that
    /// keeps the file's types from being resolved.
    let instance: (Int) -> Result<Instance, HausError>
    /// The definition of a schema file an instance stands for.
    let definition: (Instance) -> TypeDef?
    /// Decodes an example with type definition `d`, its rules not applied:
    /// nil if it fits the shape, else the error.
    let decode: (Int, HausValue) -> HausError?
}

/// A named pattern, loaded.
struct NamedInfo {
    /// Its body's summary.
    let summary: PatternSummary
    /// Its bound for length first (§9.2): its body's, or its own `len` bound.
    let bound: Int?
    let conditional: Bool
    /// The nodes of its conditions and of those of the named patterns its body uses (§7.4).
    let conditionNodes: Int
    /// Its body's expansion (without its own marker).
    let expansion: Expansion
    /// Its captures (those of its body, not of the named patterns it uses), by slot.
    let slots: [(name: String, tag: Int32, integer: Bool)]
}

/// A function's counts for the limits (§7.4, §7.5): its nodes and depth as
/// forms over its parameters.
struct FnSummary {
    let nodes: NodeForm
    let depth: DepthForm
}

/// Nodes as a count plus a multiple of each parameter's argument.
struct NodeForm {
    var base: Int
    var coeff: [Int]
}

/// Depth as the deepest of a constant and each parameter's argument at a level.
struct DepthForm {
    var c: Int
    var k: [Int?]
}

/// The most any count is taken to be: counts beyond every limit stay there.
let countCap = 1 << 40

/// The load cost of one schema's patterns (spec/rules.md §7.8): the uses of
/// every file it loads (the entry file, its imports, the standard modules
/// and the packages it reaches, each once) cost at most 2²⁴ together.
let loadBudgetOfSchema = 1 << 24

func capAdd(_ a: Int, _ b: Int) -> Int { min(a + b, countCap) }
func capMul(_ a: Int, _ b: Int) -> Int { a == 0 || b == 0 ? 0 : (a > countCap / b ? countCap : min(a * b, countCap)) }

/// What a pattern reads, from its parts (§7.2, §7.3, §7.5, §9.2).
struct PatternSummary {
    var nodes = 0
    var positions = 0
    /// The runs of its positions' sets, summed (rules.md §7.8's R): a literal's character or a range 1, a set its ranges.
    var runs = 0
    /// A capture, or a use of a named pattern with conditions, anywhere in it (references followed).
    var tagged = false
    var captures = 0
    var depth = 0
    var nullable = false
    var digitsOnly = true
    /// Its longest text; nil if it has none.
    var longest: Int? = 0
    /// Its bound for length first; nil if it has none.
    var bound: Int? = 0
    /// The nodes of the conditions of the named patterns it uses.
    var conditionNodes = 0
}

/// A name a binder binds: its kind, the prelude type of its argument, and
/// the path to the argument (one argument index per binder level).
struct Bound {
    let name: String
    let kind: Kind
    let type: Builtin
    let path: [Int]
}

/// A capture of a pattern, as step 2 found it.
struct CaptureInfo {
    let name: String
    let node: Int32
    let integer: Bool
    let mayBeAbsent: Bool
}

/// An abstract value (§6.5): an expression's kind, its interval if it is
/// an integer, and its value if it is a constant.
struct AV: Hashable {
    var kind: Kind
    var range: ClosedRange<Int64>? = nil
    var value: CV? = nil
}

/// A constant's value.
enum CV: Hashable {
    case int(Int64)
    case bool(Bool)
    case text(Scalars)
}

struct IntervalKey: Hashable {
    let fn: Int
    let args: [AV]
}

/// Checks the rules of one schema file and compiles them.
struct RuleCompiler {
    let file: SchemaFile
    let r: RuleFile
    let shapes: RuleShapes
    /// A batch runner (Appendix A): a type defined twice is `rule-invalid`.
    let runner: Bool

    var setTable: [CodePointSet] = []
    var setIndex: [CodePointSet: Int32] = [:]
    var charsets: [String: CodePointSet] = [:]
    var namedIndex: [String: Int] = [:]
    var named: [Int: NamedInfo] = [:]
    var functionIndex: [String: Int] = [:]
    var fnSummaries: [Int: FnSummary] = [:]
    var defined = Set<String>()
    var typeNames = Set<String>()
    var fnKinds: [Int: FnKinds] = [:]
    var intervalMemo: [IntervalKey: Result<AV, SchemaFailure>] = [:]
    var compiled = CompiledRules()
    /// The schema's load cost so far (§7.8), this file's uses added,
    /// saturating just above the budget.
    var loadCost: Int
    /// The load cost of one schema's patterns (§7.8), every file it loads
    /// together: 2²⁴.
    let loadBudget = loadBudgetOfSchema

    /// A batch runner's index of the file's types by name (``typesByName(_:)``), made once.
    let typeIndex: [String: TypeDef]

    /// A compiler of `file`'s rules; `loadCost` is the load cost of the
    /// schema's files compiled before it (§7.8: one budget per schema).
    init(file: SchemaFile, shapes: RuleShapes, runner: Bool, loadCost: Int = 0) {
        self.file = file
        self.r = file.rules
        self.shapes = shapes
        self.runner = runner
        self.loadCost = loadCost
        self.typeIndex = runner ? typesByName(file) : [:]
    }

    func invalid(_ at: Int, _ message: String) -> SchemaFailure { SchemaFailure(at, .ruleInvalid, message) }
    func tooLarge(_ at: Int, _ message: String) -> SchemaFailure { SchemaFailure(at, .ruleTooLarge, message) }

    // ── the file ────────────────────────────────────────────────

    /// Checks every definition in source order (§8.1), then the functions
    /// no definition calls, and returns the compiled rules.
    mutating func run() throws(SchemaFailure) -> CompiledRules {
        for item in r.items {
            switch item {
            case .chars(let i): try loadChars(i)
            case .pattern(let i): try loadPattern(i)
            case .fn(let i): try loadFunction(i)
            case .type(let i): try loadType(i)
            }
        }
        var called = Set<String>()
        for n in r.exprs { if case .call(let name, _) = n.form { called.insert(name) } }
        if let f = r.fns.first(where: { !called.contains($0.name) }) {
            throw invalid(f.pos, "the function \(f.name) is called by no definition (spec/rules.md §6.4)")
        }
        return compiled
    }

    /// Step 1 of every definition: its name defined twice.
    mutating func define(_ name: String, _ at: Int) throws(SchemaFailure) {
        guard defined.insert(name).inserted else {
            throw invalid(at, "\(name) is defined twice: character sets, patterns and functions share one namespace")
        }
    }

    mutating func setID(_ s: CodePointSet) -> Int32 {
        if let i = setIndex[s] { return i }
        setTable.append(s)
        setIndex[s] = Int32(setTable.count - 1)
        return Int32(setTable.count - 1)
    }

    /// The set of a range `"a".."f"` (§5.1), or why it is no range.
    func rangeSet(_ a: Scalars, _ b: Scalars, _ at: Int) throws(SchemaFailure) -> CodePointSet {
        guard a.count == 1, b.count == 1 else { throw invalid(at, "each end of a range is one character") }
        let (x, y) = (a[0].value, b[0].value)
        func cls(_ c: UInt32) -> Int {
            switch c {
            case 0x30...0x39: 0
            case 0x61...0x7A: 1
            case 0x41...0x5A: 2
            case 0x80...: 3
            default: -1
            }
        }
        guard cls(x) >= 0, cls(x) == cls(y) else {
            throw invalid(
                at,
                "a range's ends are both digits, both lowercase or both uppercase ASCII letters, or both beyond ASCII")
        }
        guard x <= y else { throw invalid(at, "a range's first end is after its second") }
        return CodePointSet([x...y])
    }

    // ── character sets ──────────────────────────────────────────

    mutating func loadChars(_ i: Int) throws(SchemaFailure) {
        let c = r.chars[i]
        try define(c.name, c.pos)
        var set = CodePointSet([])
        var runs = 0
        for item in c.items {
            switch item {
            case .char(let s, let at):
                guard s.count == 1 else { throw invalid(at, "an item of a character set is one character") }
                runs += 1
                if runs > 4096 { throw tooLarge(c.pos, "character set \(c.name) expands to more than 4096 runs") }
                set = set.union(CodePointSet(char: s[0]))
            case .range(let a, let b, let at):
                let rs = try rangeSet(a, b, at)
                runs += 1
                if runs > 4096 { throw tooLarge(c.pos, "character set \(c.name) expands to more than 4096 runs") }
                set = set.union(rs)
            case .name(let n, let at):
                guard let other = CodePointSet.builtin(n) ?? charsets[n] else {
                    throw invalid(at, "\(n) is not a character set defined before")
                }
                runs = capAdd(runs, other.ranges.count)
                if runs > 4096 { throw tooLarge(c.pos, "character set \(c.name) expands to more than 4096 runs") }
                set = set.union(other)
            }
        }
        charsets[c.name] = set
    }

    // ── functions ───────────────────────────────────────────────

    mutating func loadFunction(_ i: Int) throws(SchemaFailure) {
        let f = r.fns[i]
        try define(f.name, f.pos)
        var params: [String: Int] = [:]
        for (k, p) in f.params.enumerated() {
            guard params.updateValue(k, forKey: p.name) == nil else {
                throw invalid(p.pos, "the parameter \(p.name) is written twice")
            }
        }
        // Its body: its parameters, len, and functions defined before, with
        // their numbers of arguments; * div mod with their literals (§6.4).
        let e = r.exprs
        for j in Int(e[Int(f.body)].start)...Int(f.body) {
            let n = e[j]
            switch n.form {
            case .name(let x) where params[x] == nil:
                throw invalid(n.pos, "\(x) is not a parameter of \(f.name)")
            case .coalesce:
                throw invalid(n.pos, "?? applies to captures, which a function's body has none of")
            case .call("has", _):
                throw invalid(n.pos, "has applies to captures, which a function's body has none of")
            case .call("len", let args) where args.count != 1:
                throw invalid(n.pos, "len takes one argument")
            case .call(let g, let args) where g != "len":
                guard let gi = functionIndex[g] else {
                    throw invalid(n.pos, "\(g) is not a function defined before \(f.name)")
                }
                guard args.count == r.fns[gi].params.count else {
                    throw invalid(n.pos, "\(g) takes \(r.fns[gi].params.count) argument(s), found \(args.count)")
                }
            case .binary(.mul, let a, let b):
                guard isLiteral(a) || isLiteral(b) else {
                    throw invalid(n.pos, "* takes a number literal on one side (3 or -3; (3) is no literal)")
                }
            case .binary(let op, _, let b) where op == .div || op == .mod:
                guard case .number(let k) = e[Int(b)].form, k != Nat(digits: "0") else {
                    throw invalid(n.pos, "\(op.symbol) takes a positive number literal on its right")
                }
            default: break
            }
        }
        if f.params.count > 32 {
            throw tooLarge(f.pos, "function \(f.name) has more than 32 parameters")
        }
        functionIndex[f.name] = i
        fnSummaries[i] = summarizeExpr(f.body, params: params)
    }

    /// Whether node `i` is a number literal or a negative literal.
    func isLiteral(_ i: Int32) -> Bool {
        switch r.exprs[Int(i)].form {
        case .number: return true
        case .neg(let a): if case .number = r.exprs[Int(a)].form { return true } else { return false }
        default: return false
        }
    }

    // ── named patterns ──────────────────────────────────────────

    mutating func loadPattern(_ i: Int) throws(SchemaFailure) {
        let p = r.patternDefs[i]
        // 1. Its name.
        try define(p.name, p.pos)
        // 2. Scope and kinds.
        var taken = Set<String>()
        let captures = try checkPatternScope(p.body, taken: &taken)
        let env = captureEnv(captures)
        for c in p.conditions {
            try checkTextKinds(c.otherwise, c.pos)
            guard case .expr(let root) = c.form else {
                throw invalid(c.pos, "a named pattern's conditions are expressions: is stands only in a clause")
            }
            let k = try checkKind(root, env: { env[$0] })
            guard k.kind == .condition else {
                throw invalid(c.pos, "a condition is \(k.kind.described), not a condition")
            }
        }
        // 3. Size, as if used alone.
        let summaries = summarizePattern(p.body)
        let s = summaries[Int(p.body) - Int(r.patterns[Int(p.body)].start)]
        let conditional = !p.conditions.isEmpty
        var whole = s
        whole.tagged = s.tagged || conditional
        whole.captures = s.captures + (conditional ? 1 : 0)
        try checkPatternSize(p.body, whole, summaries, depth: s.depth)
        try addLoadCost(whole, at: r.patterns[Int(p.body)].pos)
        var nodes = s.conditionNodes
        for c in p.conditions {
            try checkTextSize(c.otherwise, c.pos)
            guard case .expr(let root) = c.form else { continue }
            let (n, d) = exprSize(root)
            nodes = capAdd(nodes, n)
            if d > 128 { throw tooLarge(c.pos, "a condition nested deeper than 128 levels") }
        }
        if nodes > 4096 { throw tooLarge(p.pos, "the conditions of \(p.name) have more than 4096 nodes") }
        // 4. Intervals.
        let ranges = try captureRanges(p.body)
        var avs: [String: AV] = [:]
        for c in captures { avs[c.name] = captureAV(c, ranges) }
        for c in p.conditions {
            guard case .expr(let root) = c.form else { continue }
            _ = try evaluate(root, env: { avs[$0] })
        }
        // 5. Ambiguity.
        let x = expand(p.body, ranges: ranges)
        do {
            _ = try buildAutomaton(x, sets: setTable)
        } catch {
            throw invalid(p.pos, "\(p.name): \(error.message)")
        }
        // Loaded.
        let slots = x.tags.enumerated().compactMap { (t, tag) -> (name: String, tag: Int32, integer: Bool)? in
            guard case .capture(let name, let range, true) = tag else { return nil }
            return (name, Int32(t), range != nil)
        }
        var bound = s.bound
        if let own = lenBound(p.body, p.conditions) { bound = min(bound ?? own, own) }
        namedIndex[p.name] = i
        named[i] = NamedInfo(
            summary: s, bound: bound, conditional: conditional, conditionNodes: nodes, expansion: x, slots: slots)
        let slotVars = Dictionary(slots.enumerated().map { ($1.name, (Int32($0), Kind.integerOrText($1.integer))) }) {
            a, _ in a
        }
        compiled.namedConditions[i] = p.conditions.compactMap { c in
            guard case .expr(let root) = c.form else { return nil }
            return (inline(root, vars: slotVars), c.otherwise)
        }
    }

    // ── types ───────────────────────────────────────────────────

    mutating func loadType(_ d: Int) throws(SchemaFailure) {
        let def = file.types[d]
        if runner && !typeNames.insert(def.name).inserted {
            throw invalid(def.pos, "the type \(def.name) is defined twice")
        }
        guard let rule = def.rule else { return }
        // 1. Place.
        guard def.type.form == .variant, !def.parenthesized else {
            throw invalid(
                rule.pos, "a rule stands only on a variant written directly as the type: type T = closed < … >")
        }
        guard def.params.isEmpty else { throw invalid(rule.pos, "a rule stands only on a type without parameters") }
        if runner, let name = undefinedReached(def, byName: typeIndex) {
            throw invalid(rule.pos, "the shape of \(def.name) reaches \(name), which the file doesn't define")
        }
        guard !rule.clauses.isEmpty else { throw invalid(rule.pos, "a rule has at least one clause after by") }
        guard rule.examples.contains(where: \.ok) else { throw invalid(rule.pos, "a rule has at least one ok example") }
        guard rule.examples.contains(where: { !$0.ok }) else {
            throw invalid(rule.pos, "a rule has at least one bad example")
        }
        var tagClause = false
        var clauseFor = Set<String>()
        var binders: [Int: [Bound]] = [:]
        for (ci, clause) in rule.clauses.enumerated() {
            switch clause {
            case .tag(_, _, let at):
                guard !tagClause else { throw invalid(at, "a type has at most one tag clause") }
                tagClause = true
            case .cases(let b, _, let at):
                let tag = r.binders[Int(b)].tag
                guard clauseFor.insert(tag).inserted else {
                    throw invalid(at, "a type has at most one clause per case")
                }
                guard def.type.cases.contains(where: { $0.tag == tag }) else {
                    throw invalid(at, "\(tag) is not a case written in the variant of \(def.name)")
                }
                binders[ci] = try bind(b, d)
            }
        }
        // 2. Scope and kinds.
        try checkTextKinds(rule.by, rule.pos)
        var clauseCaptures: [Int: [[CaptureInfo]]] = [:]
        for (ci, clause) in rule.clauses.enumerated() {
            switch clause {
            case .tag(let p, let otherwise, let at):
                var taken = Set<String>()
                clauseCaptures[ci] = [try checkPatternScope(p, taken: &taken)]
                try checkTextKinds(otherwise, at)
            case .cases(_, let conditions, _):
                var taken = Set(binders[ci]!.map(\.name))
                var env: [String: Var] = Dictionary(binders[ci]!.map { ($0.name, Var(kind: $0.kind)) }) { a, _ in a }
                var all: [[CaptureInfo]] = []
                for c in conditions {
                    try checkTextKinds(c.otherwise, c.pos)
                    switch c.form {
                    case .match(let name, let at, let p):
                        guard env[name]?.kind == .text, !env[name]!.capture else {
                            throw invalid(at, "is stands on a binder name of a String")
                        }
                        let caps = try checkPatternScope(p, taken: &taken)
                        for (k, v) in captureEnv(caps) { env[k] = v }
                        all.append(caps)
                    case .expr(let root):
                        let k = try checkKind(root, env: { env[$0] })
                        guard k.kind == .condition else {
                            throw invalid(c.pos, "a condition is \(k.kind.described), not a condition")
                        }
                    }
                }
                clauseCaptures[ci] = all
            }
        }
        // 3. Size.
        try checkTextSize(rule.by, rule.pos)
        for clause in rule.clauses {
            switch clause {
            case .tag(let p, let otherwise, let at):
                let sums = summarizePattern(p)
                let s = sums[Int(p) - Int(r.patterns[Int(p)].start)]
                try checkPatternSize(p, s, sums, depth: s.depth)
                try addLoadCost(s, at: r.patterns[Int(p)].pos)
                try checkTextSize(otherwise, at)
                if s.conditionNodes > 4096 { throw tooLarge(at, "the clause's conditions have more than 4096 nodes") }
            case .cases(let binder, let conditions, let at):
                func binderDepth(_ b: Int32) -> Int {
                    var best = 0
                    var stack: [(Int32, Int)] = [(b, 0)]
                    while let (id, d) = stack.popLast() {
                        if d > best { best = d }
                        for sub in r.binders[Int(id)].subs ?? [] {
                            if case .binder(let inner) = sub { stack.append((inner, d + 1)) }
                        }
                    }
                    return best
                }
                if binderDepth(binder) > 128 { throw tooLarge(at, "binder nested deeper than 128 levels") }
                var nodes = 0
                var isCount = 0
                for c in conditions {
                    switch c.form {
                    case .match(_, _, let p):
                        isCount += 1
                        if isCount > 256 { throw tooLarge(c.pos, "more than 256 'is' conditions in one clause") }
                        let sums = summarizePattern(p)
                        let s = sums[Int(p) - Int(r.patterns[Int(p)].start)]
                        try checkPatternSize(p, s, sums, depth: s.depth)
                        try addLoadCost(s, at: r.patterns[Int(p)].pos)
                        nodes = capAdd(nodes, s.conditionNodes)
                    case .expr(let root):
                        let (n, dp) = exprSize(root)
                        if dp > 128 { throw tooLarge(c.pos, "a condition nested deeper than 128 levels") }
                        nodes = capAdd(nodes, n)
                    }
                    try checkTextSize(c.otherwise, c.pos)
                }
                if nodes > 4096 { throw tooLarge(at, "the clause's conditions have more than 4096 nodes") }
            }
        }
        if rule.examples.filter(\.ok).count > 64 { throw tooLarge(rule.pos, "more than 64 ok examples") }
        if rule.examples.filter({ !$0.ok }).count > 64 { throw tooLarge(rule.pos, "more than 64 bad examples") }
        // 4. Intervals.
        var ranges: [Int32: ClosedRange<Int64>] = [:]
        for (ci, clause) in rule.clauses.enumerated() {
            switch clause {
            case .tag(let p, _, _):
                ranges.merge(try captureRanges(p)) { a, _ in a }
            case .cases(_, let conditions, _):
                var env: [String: AV] = Dictionary(binders[ci]!.map { ($0.name, binderAV($0)) }) { a, _ in a }
                var m = 0
                for c in conditions {
                    switch c.form {
                    case .match(_, _, let p):
                        let rs = try captureRanges(p)
                        ranges.merge(rs) { a, _ in a }
                        for cap in clauseCaptures[ci]![m] { env[cap.name] = captureAV(cap, rs) }
                        m += 1
                    case .expr(let root):
                        _ = try evaluate(root, env: { env[$0] })
                    }
                }
            }
        }
        // 5. Patterns.
        var automata: [Int32: (Automaton, Expansion)] = [:]
        for clause in rule.clauses {
            switch clause {
            case .tag(let p, _, let at):
                let (a, x) = try automaton(p, ranges, at)
                guard a.finals[0] == nil else { throw invalid(at, "a tag pattern doesn't accept the empty text") }
                for e in a.edges[0] where !a.sets[Int(e.target)].isSubset(of: .upper) {
                    throw invalid(at, "a tag pattern accepts only tags: a tag starts with A-Z")
                }
                for s in a.sets.dropFirst() where !s.isSubset(of: .tagChars) {
                    throw invalid(at, "a tag pattern accepts only tags: [A-Z][A-Za-z0-9_]*")
                }
                automata[p] = (a, x)
            case .cases(_, let conditions, _):
                for c in conditions {
                    guard case .match(_, _, let p) = c.form else { continue }
                    automata[p] = try automaton(p, ranges, c.pos)
                }
            }
        }
        // 6. Examples.
        if case .failure(let e) = shapes.instance(d) { throw SchemaFailure(rule.pos, e.code, e.message) }
        for ex in rule.examples {
            if let e = shapes.decode(d, ex.value) {
                throw invalid(ex.pos, "the example is not a value of \(def.name)'s shape: \(e.message)")
            }
        }
        compiled.types[d] = compileType(d, rule, binders, automata)
    }

    /// The automaton of the pattern `p`, which must be unambiguous.
    mutating func automaton(
        _ p: Int32, _ ranges: [Int32: ClosedRange<Int64>], _ at: Int
    ) throws(SchemaFailure) -> (Automaton, Expansion) {
        let x = expand(p, ranges: ranges)
        do {
            return (try buildAutomaton(x, sets: setTable, pairsChecked: isNamedUse(p)), x)
        } catch {
            throw invalid(at, error.message)
        }
    }

    /// Whether pattern `p` is a use of one named pattern and nothing else:
    /// its expansion is the named pattern's, checked when that loaded, in a
    /// tag if it has conditions.
    func isNamedUse(_ p: Int32) -> Bool {
        switch r.patterns[Int(p)].form {
        case .group(let c): isNamedUse(c)
        case .ref(let name): namedIndex[name] != nil
        default: false
        }
    }

    // ── binders ─────────────────────────────────────────────────

    /// Checks that binder `b` fits its case of type definition `d` (§4.2),
    /// and returns the names it binds, with their kinds and the path to
    /// their argument (indices of arguments, one per binder level).
    func bind(_ b: Int32, _ d: Int) throws(SchemaFailure) -> [Bound] {
        let inst: Instance
        switch shapes.instance(d) {
        case .success(let i): inst = i
        case .failure(let e): throw SchemaFailure(r.binders[Int(b)].pos, e.code, e.message)
        }
        guard case .variant(let shape) = inst.resolved.kind else {
            throw invalid(r.binders[Int(b)].pos, "a rule stands only on a variant")
        }
        var out: [Bound] = []
        var names = Set<String>()
        // A stack of binders to check, each with its case's arguments.
        var stack: [(binder: Int32, args: [SchemaNode]?, path: [Int])] = []
        func args(of c: CaseType) -> [SchemaNode]? {
            switch c.payload {
            case .none: nil
            case .positional(let items): items
            case .record(let shape): [SchemaNode(.record(shape))]
            case .named(let n): [n]
            }
        }
        let tag = r.binders[Int(b)].tag
        guard let c = shape.caseOf(tag) else { throw invalid(r.binders[Int(b)].pos, "\(tag) is not a case") }
        stack.append((b, args(of: c), []))
        while let (bi, cargs, path) = stack.popLast() {
            let node = r.binders[Int(bi)]
            switch (node.subs, cargs) {
            case (nil, nil): continue
            case (nil, _?):
                throw invalid(node.pos, "\(node.tag) has a payload: write a sub for each argument, \(node.tag)(…)")
            case (_?, nil):
                throw invalid(node.pos, "\(node.tag) has no payload: write \(node.tag) without parentheses")
            case (let subs?, let cargs?):
                guard subs.count == cargs.count else {
                    throw invalid(node.pos, "\(node.tag) has \(cargs.count) argument(s), the binder \(subs.count)")
                }
                for (k, (sub, arg)) in zip(subs, cargs).enumerated() {
                    switch sub {
                    case .skip: continue
                    case .name(let n, let at):
                        guard names.insert(n).inserted else { throw invalid(at, "the binder binds \(n) twice") }
                        guard case .builtin(let bt) = arg.kind, let kind = Kind.of(bt) else {
                            throw invalid(
                                at,
                                "\(n) names an argument of \(arg.described): a name binds a String, Bytes or a number of the prelude; write _ to skip it"
                            )
                        }
                        out.append(Bound(name: n, kind: kind, type: bt, path: path + [k]))
                    case .binder(let inner):
                        let ib = r.binders[Int(inner)]
                        guard case .ref(let ii) = arg.kind, let idef = shapes.definition(ii),
                            idef.type.form == .variant, idef.type.closed, !idef.parenthesized, idef.params.isEmpty,
                            case .variant(let ishape) = ii.resolved.kind, ishape.cases.count == 1,
                            ishape.cases[0].tag == ib.tag
                        else {
                            throw invalid(
                                ib.pos,
                                "a nested binder \(ib.tag)(…) is for an argument whose type is defined as a closed variant with the one case \(ib.tag)"
                            )
                        }
                        stack.append((inner, args(of: ishape.cases[0]), path + [k]))
                    }
                }
            }
        }
        return out
    }

    // ── patterns: scope ─────────────────────────────────────────

    /// Step 2 for a pattern (§8.2): its names, ranges, counts, captures and
    /// integer captures. Returns its captures; `taken` holds the names
    /// bound before, and gets its captures.
    mutating func checkPatternScope(_ root: Int32, taken: inout Set<String>) throws(SchemaFailure) -> [CaptureInfo] {
        let ps = r.patterns
        let start = Int(ps[Int(root)].start)
        let end = Int(root)
        var inRepetition = [Bool](repeating: false, count: end - start + 1)
        var optional = [Bool](repeating: false, count: end - start + 1)
        for i in stride(from: end, through: start, by: -1) {
            let n = ps[i]
            var rep = inRepetition[i - start]
            var opt = optional[i - start]
            switch n.form {
            case .star, .count: rep = true
            case .opt, .alt: opt = true
            default: break
            }
            for c in n.children {
                inRepetition[Int(c) - start] = rep
                optional[Int(c) - start] = opt
            }
        }
        var nullable = [Bool](repeating: false, count: end - start + 1)
        var digits = [Bool](repeating: true, count: end - start + 1)
        var captures: [CaptureInfo] = []
        for i in start...end {
            let n = ps[i]
            func ch(_ c: Int32) -> Int { Int(c) - start }
            switch n.form {
            case .literal(let s):
                nullable[i - start] = s.isEmpty
                digits[i - start] = s.allSatisfy { (0x30...0x39).contains($0.value) }
            case .range(let a, let b):
                digits[i - start] = try rangeSet(a, b, n.pos).isSubset(of: .digit)
            case .ref(let name):
                if let set = CodePointSet.builtin(name) ?? charsets[name] {
                    digits[i - start] = set.isSubset(of: .digit)
                } else if let p = namedIndex[name], let info = named[p] {
                    if inRepetition[i - start] && (info.summary.tagged || info.conditional) {
                        throw invalid(
                            n.pos, "the named pattern \(name) has captures or conditions: it can't be repeated")
                    }
                    nullable[i - start] = info.summary.nullable
                    digits[i - start] = info.summary.digitsOnly
                } else {
                    throw invalid(n.pos, "\(name) is not a character set or a named pattern defined before")
                }
            case .seq(let items):
                nullable[i - start] = items.allSatisfy { nullable[ch($0)] }
                digits[i - start] = items.allSatisfy { digits[ch($0)] }
            case .alt(let items):
                nullable[i - start] = items.contains { nullable[ch($0)] }
                digits[i - start] = items.allSatisfy { digits[ch($0)] }
            case .opt(let c), .star(let c):
                nullable[i - start] = true
                digits[i - start] = digits[ch(c)]
            case .count(let c, let lo, let hi, _):
                if let hi, hi < lo { throw invalid(n.pos, "a count's upper bound is below its lower bound") }
                nullable[i - start] = lo == Nat(digits: "0") || nullable[ch(c)]
                digits[i - start] = digits[ch(c)]
            case .group(let c):
                nullable[i - start] = nullable[ch(c)]
                digits[i - start] = digits[ch(c)]
            case .capture(let name, let c, let range):
                if inRepetition[i - start] {
                    throw invalid(n.pos, "a capture can't stand in a repetition: write p for p*1, p? for p*0..1")
                }
                guard taken.insert(name).inserted else { throw invalid(n.pos, "\(name) is bound twice") }
                nullable[i - start] = nullable[ch(c)]
                digits[i - start] = digits[ch(c)]
                if let (lo, hi) = range {
                    guard digits[ch(c)], !nullable[ch(c)] else {
                        throw invalid(n.pos, "an integer capture reads digits 0-9 only, and not the empty text")
                    }
                    for end in [lo, hi] {
                        let k = try checkKind(end, env: { _ in nil })
                        guard k.kind == .integer else {
                            throw invalid(n.pos, "a capture's range ends are integers, not \(k.kind.described)")
                        }
                    }
                }
                captures.append(
                    CaptureInfo(name: name, node: Int32(i), integer: range != nil, mayBeAbsent: optional[i - start]))
            }
        }
        return captures
    }

    /// The names of captures, for the conditions after them.
    func captureEnv(_ captures: [CaptureInfo]) -> [String: Var] {
        Dictionary(
            captures.map {
                ($0.name, Var(kind: $0.integer ? .integer : .text, capture: true, mayBeAbsent: $0.mayBeAbsent))
            }
        ) { a, _ in a }
    }

    // ── patterns: size ──────────────────────────────────────────

    /// The summaries of the nodes of pattern `root`, from its start.
    func summarizePattern(_ root: Int32) -> [PatternSummary] {
        let ps = r.patterns
        let start = Int(ps[Int(root)].start)
        let end = Int(root)
        var out = [PatternSummary](repeating: PatternSummary(), count: end - start + 1)
        for i in start...end {
            let n = ps[i]
            func ch(_ c: Int32) -> PatternSummary { out[Int(c) - start] }
            var s = PatternSummary()
            switch n.form {
            case .literal(let t):
                s.nodes = 1 + t.count
                s.positions = t.count
                s.runs = t.count
                s.nullable = t.isEmpty
                s.digitsOnly = t.allSatisfy { (0x30...0x39).contains($0.value) }
                s.longest = t.count
                s.bound = t.count
            case .range:
                s = PatternSummary(nodes: 1, positions: 1, runs: 1, longest: 1, bound: 1)
            case .ref(let name):
                if let set = CodePointSet.builtin(name) ?? charsets[name] {
                    s = PatternSummary(
                        nodes: 1, positions: 1, runs: set.ranges.count, digitsOnly: set.isSubset(of: .digit),
                        longest: 1, bound: 1)
                } else if let info = namedIndex[name].flatMap({ named[$0] }) {
                    s = info.summary
                    s.depth = info.summary.depth + 1
                    s.bound = info.bound
                    s.conditionNodes = info.conditionNodes
                    if info.conditional {
                        s.tagged = true
                        s.captures = capAdd(s.captures, 1)
                    }
                }
            case .seq(let items):
                s = PatternSummary(nodes: 1, nullable: true, longest: 0, bound: 0)
                for c in items.map(ch) {
                    s.nodes = capAdd(s.nodes, c.nodes)
                    s.positions = capAdd(s.positions, c.positions)
                    s.runs = capAdd(s.runs, c.runs)
                    s.tagged = s.tagged || c.tagged
                    s.captures = capAdd(s.captures, c.captures)
                    s.depth = max(s.depth, c.depth)
                    s.nullable = s.nullable && c.nullable
                    s.digitsOnly = s.digitsOnly && c.digitsOnly
                    s.longest = s.longest.flatMap { a in c.longest.map { capAdd(a, $0) } }
                    s.bound = s.bound.flatMap { a in c.bound.map { capAdd(a, $0) } }
                    s.conditionNodes = capAdd(s.conditionNodes, c.conditionNodes)
                }
            case .alt(let items):
                s = PatternSummary(nodes: 1, nullable: false, longest: 0, bound: 0)
                for c in items.map(ch) {
                    s.nodes = capAdd(s.nodes, c.nodes)
                    s.positions = capAdd(s.positions, c.positions)
                    s.runs = capAdd(s.runs, c.runs)
                    s.tagged = s.tagged || c.tagged
                    s.captures = capAdd(s.captures, c.captures)
                    s.depth = max(s.depth, c.depth)
                    s.nullable = s.nullable || c.nullable
                    s.digitsOnly = s.digitsOnly && c.digitsOnly
                    s.longest = s.longest.flatMap { a in c.longest.map { max(a, $0) } }
                    s.bound = s.bound.flatMap { a in c.bound.map { max(a, $0) } }
                    s.conditionNodes = capAdd(s.conditionNodes, c.conditionNodes)
                }
            case .opt(let c):
                s = ch(c)
                s.nodes = capAdd(s.nodes, 1)
                s.nullable = true
            case .star(let c):
                s = ch(c)
                s.nodes = capAdd(s.nodes, 1)
                s.nullable = true
                s.longest = s.longest == 0 ? 0 : nil
                s.bound = ch(c).longest == 0 ? 0 : nil
            case .count(let c, let lo, let hi, let open):
                let p = ch(c)
                let n = lo.capped(countCap)
                s = p
                s.nullable = n == 0 || p.nullable
                s.captures = capMul(p.captures, max(n, 1))
                if open {
                    // n copies, and a star of one more.
                    s.nodes = capAdd(capAdd(1, capMul(n, p.nodes)), capAdd(1, p.nodes))
                    s.positions = capMul(n + 1, p.positions)
                    s.runs = capMul(n + 1, p.runs)
                    s.longest = p.longest == 0 ? 0 : nil
                    s.bound = p.longest == 0 ? 0 : nil
                } else {
                    let m = (hi ?? lo).capped(countCap)
                    // One sequence of m copies, the last m - n in options.
                    s.nodes = capAdd(capAdd(1, capMul(m, p.nodes)), max(m - n, 0))
                    s.positions = capMul(m, p.positions)
                    s.runs = capMul(m, p.runs)
                    s.longest = m == 0 ? 0 : p.longest.map { capMul(m, $0) }
                    s.bound = m == 0 ? 0 : p.bound.map { capMul(m, $0) }
                    s.conditionNodes = capMul(p.conditionNodes, m)
                }
            case .group(let c):
                s = ch(c)
                s.depth = capAdd(s.depth, 1)
            case .capture(_, let c, let range):
                s = ch(c)
                s.nodes = capAdd(s.nodes, 1)
                s.tagged = true
                s.captures = capAdd(s.captures, 1)
                var depth = s.depth
                if let (lo, hi) = range {
                    // The ends count as condition nodes (§7.4).
                    let (a, b) = (exprSize(lo), exprSize(hi))
                    depth = max(depth, a.depth, b.depth)
                    s.conditionNodes = capAdd(s.conditionNodes, capAdd(a.nodes, b.nodes))
                }
                s.depth = capAdd(depth, 1)
            }
            out[i - start] = s
        }
        return out
    }

    /// Step 3 for a pattern (§7): `whole` is its summary, as the limits see
    /// it, and `depth` its nesting.
    func checkPatternSize(
        _ root: Int32, _ whole: PatternSummary, _ sums: [PatternSummary], depth: Int
    ) throws(SchemaFailure) {
        let ps = r.patterns
        let start = Int(ps[Int(root)].start)
        let at = ps[Int(root)].pos
        for i in start...Int(root) {
            let n = ps[i]
            switch n.form {
            case .count(_, let lo, let hi, _):
                if lo > Nat(255) || (hi.map { $0 > Nat(255) } ?? false) {
                    throw tooLarge(n.pos, "a count is at most 255")
                }
            case .capture(_, let c, _?):
                let longest = sums[Int(c) - start].longest
                guard let l = longest, l <= 18 else {
                    throw tooLarge(n.pos, "an integer capture reads at most 18 digits")
                }
            default: break
            }
        }
        let limit = whole.tagged ? 256 : 1024
        if whole.positions > limit {
            throw tooLarge(
                at,
                "the pattern has more than \(limit) positions\(whole.tagged ? " (it has a capture or a named pattern with conditions)" : "")"
            )
        }
        if whole.nodes > 65536 { throw tooLarge(at, "the pattern has more than 65,536 nodes") }
        if whole.captures > 32 { throw tooLarge(at, "the pattern has more than 32 captures") }
        if depth > 128 { throw tooLarge(at, "the pattern is nested deeper than 128 levels") }
    }

    /// Adds one use's cost, `N + P × (P + R)`, to the schema's load cost
    /// (§7.8), in the size step, before its automaton is built; the use that
    /// brings it above 2²⁴ is `rule-too-large`.
    mutating func addLoadCost(_ s: PatternSummary, at: Int) throws(SchemaFailure) {
        let cost = capAdd(s.nodes, capMul(s.positions, capAdd(s.positions, s.runs)))
        loadCost = min(capAdd(loadCost, cost), loadBudget + 1)
        if loadCost > loadBudget {
            throw tooLarge(at, "the schema's patterns cost more than \(loadBudget) to load (spec/rules.md §7.8)")
        }
    }

    /// The characters of a text, a `by` or an `otherwise` (§4.1), in the
    /// scope and kinds step: no control, bidirectional control, U+2028 or U+2029.
    func checkTextKinds(_ text: String?, _ at: Int) throws(SchemaFailure) {
        guard let text else { return }
        for c in text.unicodeScalars {
            switch c.value {
            case 0...0x1F, 0x7F...0x9F, 0x202A...0x202E, 0x2066...0x2069, 0x2028, 0x2029:
                let hex = String(c.value, radix: 16, uppercase: true)
                throw invalid(
                    at,
                    "a text of a rule (by, otherwise) holds U+\(String(repeating: "0", count: max(0, 4 - hex.count)))\(hex), a control character"
                )
            default: continue
            }
        }
    }

    /// The length of a text (§4.1), in the size step: at most 512 code points.
    func checkTextSize(_ text: String?, _ at: Int) throws(SchemaFailure) {
        if let text, text.unicodeScalars.count > 512 {
            throw tooLarge(at, "a text of a rule (by, otherwise) has more than 512 characters")
        }
    }

    // ── expressions: size ───────────────────────────────────────

    /// The nodes and depth of an expression of a definition (§7.4, §7.5).
    func exprSize(_ root: Int32) -> (nodes: Int, depth: Int) {
        let s = summarizeExpr(root, params: [:])
        return (s.nodes.base, s.depth.c)
    }

    /// The nodes and depth of an expression as forms over `params` (§7.4, §7.5).
    func summarizeExpr(_ root: Int32, params: [String: Int]) -> FnSummary {
        let e = r.exprs
        let start = Int(e[Int(root)].start)
        let end = Int(root)
        let np = params.count
        var nodes = [NodeForm](repeating: NodeForm(base: 0, coeff: []), count: end - start + 1)
        var depth = [DepthForm](repeating: DepthForm(c: 0, k: []), count: end - start + 1)
        let zeroN = NodeForm(base: 0, coeff: Array(repeating: 0, count: np))
        let zeroD = DepthForm(c: 0, k: Array(repeating: nil, count: np))
        func one() -> NodeForm { NodeForm(base: 1, coeff: zeroN.coeff) }
        func add(_ forms: [NodeForm], _ extra: Int) -> NodeForm {
            var f = NodeForm(base: extra, coeff: zeroN.coeff)
            for g in forms {
                f.base = capAdd(f.base, g.base)
                for j in 0..<np { f.coeff[j] = capAdd(f.coeff[j], g.coeff[j]) }
            }
            return f
        }
        func scale(_ g: NodeForm, _ u: Int) -> NodeForm {
            NodeForm(base: capMul(g.base, u), coeff: g.coeff.map { capMul($0, u) })
        }
        func deepest(_ forms: [DepthForm], plus: Int) -> DepthForm {
            var f = zeroD
            for g in forms {
                f.c = max(f.c, g.c)
                for j in 0..<np {
                    if let x = g.k[j] { f.k[j] = max(f.k[j] ?? x, x) }
                }
            }
            f.c = capAdd(f.c, plus)
            f.k = f.k.map { $0.map { capAdd($0, plus) } }
            return f
        }
        for i in start...end {
            let n = e[i]
            func N(_ c: Int32) -> NodeForm { nodes[Int(c) - start] }
            func D(_ c: Int32) -> DepthForm { depth[Int(c) - start] }
            var nf = one()
            var df = zeroD
            switch n.form {
            case .number, .text, .coalesce:
                break
            case .name(let x):
                if let j = params[x] {
                    nf = zeroN
                    nf.coeff[j] = 1
                    df.k[j] = 0
                }
            case .neg(let a):
                if case .number = e[Int(a)].form { break }
                nf = add([N(a)], 1)
                df = deepest([D(a)], plus: 1)
            case .paren(let a):
                nf = N(a)
                df = deepest([D(a)], plus: 1)
            case .not(let a):
                nf = add([N(a)], 1)
                df = deepest([D(a)], plus: 1)
            case .binary(_, let a, let b):
                nf = add([N(a), N(b)], 1)
                df = deepest([D(a), D(b)], plus: 0)
            case .inRange(let a, let lo, let hi):
                nf = add([N(a), N(lo), N(hi)], 1)
                df = deepest([D(a), D(lo), D(hi)], plus: 0)
            case .inSet(let a, let lits):
                nf = add([N(a)], 1 + lits.count)
                df = D(a)
            case .ifThen(let c, let a, let b):
                nf = add([N(c), N(a), N(b)], 1)
                df = deepest([D(c), D(a), D(b)], plus: 1)
            case .call("has", _):
                break
            case .call("len", let args):
                nf = add(args.map(N), 1)
                df = deepest(args.map(D), plus: 1)
            case .call(let f, let args):
                guard let fi = functionIndex[f], let fs = fnSummaries[fi], args.count == fs.nodes.coeff.count else {
                    nf = add(args.map(N), 1)
                    df = deepest(args.map(D), plus: 1)
                    break
                }
                // The body with each parameter replaced by its argument; an
                // argument whose parameter is unused counts once, at the call.
                var parts = [NodeForm(base: fs.nodes.base, coeff: zeroN.coeff)]
                var inner = [DepthForm(c: fs.depth.c, k: zeroD.k)]
                for (j, a) in args.enumerated() {
                    let u = fs.nodes.coeff[j]
                    parts.append(u > 0 ? scale(N(a), u) : N(a))
                    let dj = fs.depth.k[j] ?? 0
                    inner.append(deepest([D(a)], plus: dj))
                }
                nf = add(parts, 0)
                df = deepest(inner, plus: 1)
            }
            nodes[i - start] = nf
            depth[i - start] = df
        }
        return FnSummary(nodes: nodes[end - start], depth: depth[end - start])
    }

    // ── intervals ───────────────────────────────────────────────

    /// The abstract value of a binder name: its kind, and for an integer the range of its type.
    func binderAV(_ b: Bound) -> AV {
        guard b.kind == .integer, let (bits, signed) = b.type.range else { return AV(kind: b.kind) }
        if bits == 64 { return AV(kind: .integer, range: Int64.min...Int64.max) }
        let half = Int64(1) << (bits - 1)
        return AV(kind: .integer, range: signed ? -half...(half - 1) : 0...(Int64(1) << bits) - 1)
    }

    /// The abstract value of a capture.
    func captureAV(_ c: CaptureInfo, _ ranges: [Int32: ClosedRange<Int64>]) -> AV {
        c.integer ? AV(kind: .integer, range: ranges[c.node]) : AV(kind: .text)
    }

    /// Evaluates the range ends of the integer captures of pattern `root`
    /// (§5.4, §6.5): constants, within 64 bits, not empty.
    mutating func captureRanges(_ root: Int32) throws(SchemaFailure) -> [Int32: ClosedRange<Int64>] {
        var out: [Int32: ClosedRange<Int64>] = [:]
        let ps = r.patterns
        for i in Int(ps[Int(root)].start)...Int(root) {
            guard case .capture(_, _, let (lo, hi)?) = ps[i].form else { continue }
            let a = try evaluate(lo, env: { _ in nil })
            let b = try evaluate(hi, env: { _ in nil })
            guard case .int(let x)? = a.value, case .int(let y)? = b.value else {
                throw invalid(ps[i].pos, "a capture's range ends are constant integer expressions")
            }
            guard x <= y else { throw invalid(ps[i].pos, "the capture's range \(x)..\(y) is empty") }
            out[Int32(i)] = x...y
        }
        return out
    }

    /// Step 4 for an expression (§6.5): every integer it evaluates gets an
    /// interval, which must lie within 64 bits; constants get their value.
    /// The calls it needs are worked out first, with a stack, not by recursion.
    mutating func evaluate(_ root: Int32, env: (String) -> AV?) throws(SchemaFailure) -> AV {
        while true {
            switch try abstract(root, env: env, memo: intervalMemo) {
            case .done(let av): return av
            case .needs(let key): resolveAV(key)
            }
        }
    }

    /// Works out the abstract value of a call, and those of the calls it needs first.
    mutating func resolveAV(_ wanted: IntervalKey) {
        var stack = [wanted]
        while let top = stack.last {
            if intervalMemo[top] != nil {
                stack.removeLast()
                continue
            }
            let fn = r.fns[top.fn]
            let params = Dictionary(fn.params.enumerated().map { ($1.name, $0) }) { a, _ in a }
            let memo = intervalMemo
            let outcome: Result<Abstract, SchemaFailure> = Result { () throws(SchemaFailure) in
                try abstract(fn.body, env: { params[$0].map { top.args[$0] } }, memo: memo)
            }
            switch outcome {
            case .success(.needs(let key)): stack.append(key)
            case .success(.done(let av)): intervalMemo[top] = .success(av)
            case .failure(let failure): intervalMemo[top] = .failure(failure)
            }
        }
    }

    /// What evaluating an expression gave: its value, or a call to work out first.
    enum Abstract {
        case done(AV)
        case needs(IntervalKey)
    }

    func abstract(
        _ root: Int32, env: (String) -> AV?, memo: [IntervalKey: Result<AV, SchemaFailure>]
    ) throws(SchemaFailure) -> Abstract {
        let e = r.exprs
        let start = Int(e[Int(root)].start)
        let end = Int(root)
        var avs = [AV](repeating: AV(kind: .condition), count: end - start + 1)
        func v(_ c: Int32) -> AV { avs[Int(c) - start] }
        for i in start...end {
            let n = e[i]
            let over = invalid(n.pos, "an integer here may not fit 64 bits (spec/rules.md §6.5)")
            var out = AV(kind: .condition)
            switch n.form {
            case .number(let k):
                guard let x = k.int64 else { throw invalid(n.pos, "the number \(k) doesn't fit 64 bits") }
                out = AV(kind: .integer, range: x...x, value: .int(x))
            case .text(let s):
                out = AV(kind: .text, value: .text(s))
            case .name(let x):
                guard let a = env(x) else { throw invalid(n.pos, "\(x) is not defined here") }
                out = a
            case .neg(let a):
                guard let ra = v(a).range else { throw invalid(n.pos, "- takes an integer") }
                guard ra.lowerBound != Int64.min else { throw over }
                out = AV(kind: .integer, range: (-ra.upperBound)...(-ra.lowerBound))
                if case .int(let x)? = v(a).value { out.value = .int(-x) }
            case .paren(let a):
                out = v(a)
            case .not(let a):
                out = AV(kind: .condition)
                if case .bool(let x)? = v(a).value { out.value = .bool(!x) }
            case .binary(let op, let a, let b):
                out = try binaryAV(op, v(a), v(b), at: n.pos)
            case .inRange(let a, let lo, let hi):
                try checkFloatLiteral(v(a), v(lo), n.pos)
                try checkFloatLiteral(v(a), v(hi), n.pos)
                out = AV(kind: .condition)
                if case .int(let x)? = v(a).value, case .int(let l)? = v(lo).value, case .int(let h)? = v(hi).value {
                    out.value = .bool(l <= x && x <= h)
                }
            case .inSet(let a, let lits):
                if case .number(let b) = v(a).kind, b.isFloat {
                    for case .number(_, let k) in lits where !floatHolds(k, b) {
                        throw invalid(n.pos, "the literal \(k) is beyond what \(b.rawValue) holds exactly")
                    }
                }
                out = AV(kind: .condition)
                switch v(a).value {
                case .int(let x)?:
                    out.value = .bool(
                        lits.contains {
                            if case .number(let neg, let k) = $0, let y = k.int64 { (neg ? -y : y) == x } else { false }
                        })
                case .text(let s)?:
                    out.value = .bool(lits.contains { if case .text(let t) = $0 { t == s } else { false } })
                default: break
                }
            case .ifThen(let c, let a, let b):
                if let ra = v(a).range, let rb = v(b).range {
                    out = AV(
                        kind: .integer, range: min(ra.lowerBound, rb.lowerBound)...max(ra.upperBound, rb.upperBound))
                } else {
                    out = AV(kind: v(a).kind)
                }
                if case .bool(let x)? = v(c).value { out.value = x ? v(a).value : v(b).value }
            case .call("len", let args):
                out = AV(kind: .integer, range: 0...16_777_216)
                if case .text(let s)? = v(args[0]).value { out.value = .int(Int64(s.count)) }
            case .call("has", _):
                out = AV(kind: .condition)
            case .call(let f, let args):
                guard let fi = functionIndex[f] else { throw invalid(n.pos, "\(f) is not a function defined before") }
                let key = IntervalKey(fn: fi, args: args.map(v))
                guard let known = memo[key] else { return .needs(key) }
                out = try known.get()
            case .coalesce(let x, let d):
                guard let a = env(x) else { throw invalid(n.pos, "\(x) is not defined here") }
                if case .number(let neg, let k) = d {
                    guard let y = k.int64, let r = a.range else {
                        throw invalid(n.pos, "the default \(k) doesn't fit 64 bits")
                    }
                    let dv = neg ? -y : y
                    out = AV(kind: .integer, range: min(r.lowerBound, dv)...max(r.upperBound, dv))
                } else {
                    out = AV(kind: .text)
                }
            }
            avs[i - start] = out
        }
        return .done(avs[end - start])
    }

    /// Whether a float type holds the integer `k` exactly by the rule of
    /// §6.6: at most 2⁵³ in magnitude for a `Float64`, 2²⁴ for a `Float32`.
    func floatHolds(_ k: Nat, _ b: Builtin) -> Bool {
        guard let x = k.int64 else { return false }
        return x <= (b == .float64 ? 1 << 53 : 1 << 24)
    }

    /// Checks a literal compared with a float (§6.6).
    func checkFloatLiteral(_ a: AV, _ b: AV, _ at: Int) throws(SchemaFailure) {
        for (x, y) in [(a, b), (b, a)] {
            guard case .number(let t) = x.kind, t.isFloat, case .int(let k)? = y.value else { continue }
            let m = k == Int64.min ? UInt64(1) << 63 : UInt64(abs(k))
            if m > (t == .float64 ? 1 << 53 : 1 << 24) {
                throw invalid(at, "the literal \(k) is beyond what \(t.rawValue) holds exactly")
            }
        }
    }

    func binaryAV(_ op: BinaryOp, _ a: AV, _ b: AV, at: Int) throws(SchemaFailure) -> AV {
        let over = invalid(at, "an integer here may not fit 64 bits (spec/rules.md §6.5)")
        func ck(_ r: (partialValue: Int64, overflow: Bool)) throws(SchemaFailure) -> Int64 {
            if r.overflow { throw over }
            return r.partialValue
        }
        func iv(_ x: CV?) -> Int64? { if case .int(let v)? = x { v } else { nil } }
        func bv(_ x: CV?) -> Bool? { if case .bool(let v)? = x { v } else { nil } }
        switch op {
        case .add, .sub, .mul:
            guard let ra = a.range, let rb = b.range else { throw invalid(at, "\(op.symbol) takes integers") }
            let range: ClosedRange<Int64>
            switch op {
            case .add:
                range =
                    try ck(
                        ra.lowerBound.addingReportingOverflow(rb.lowerBound))...ck(
                        ra.upperBound.addingReportingOverflow(rb.upperBound))
            case .sub:
                range =
                    try ck(
                        ra.lowerBound.subtractingReportingOverflow(rb.upperBound))...ck(
                        ra.upperBound.subtractingReportingOverflow(rb.lowerBound))
            default:
                var ps: [Int64] = []
                for x in [ra.lowerBound, ra.upperBound] {
                    for y in [rb.lowerBound, rb.upperBound] { ps.append(try ck(x.multipliedReportingOverflow(by: y))) }
                }
                range = ps.min()!...ps.max()!
            }
            var out = AV(kind: .integer, range: range)
            if let x = iv(a.value), let y = iv(b.value) {
                switch op {
                case .add: out.value = .int(x + y)
                case .sub: out.value = .int(x - y)
                default: out.value = .int(x * y)
                }
            }
            return out
        case .div, .mod:
            guard let ra = a.range, let k = iv(b.value), k > 0 else {
                throw invalid(at, "\(op.symbol) takes an integer and a positive literal")
            }
            var out =
                op == .div
                ? AV(kind: .integer, range: floorDiv(ra.lowerBound, k)...floorDiv(ra.upperBound, k))
                : AV(kind: .integer, range: 0...(k - 1))
            if let x = iv(a.value) { out.value = .int(op == .div ? floorDiv(x, k) : floorMod(x, k)) }
            return out
        case .eq, .ne, .lt, .le, .gt, .ge:
            try checkFloatLiteral(a, b, at)
            var out = AV(kind: .condition)
            if let x = iv(a.value), let y = iv(b.value) {
                out.value = .bool(compare(op, x, y))
            } else if case .text(let x)? = a.value, case .text(let y)? = b.value {
                out.value = .bool(op == .eq ? x == y : x != y)
            }
            return out
        case .and, .or:
            var out = AV(kind: .condition)
            if let x = bv(a.value), let y = bv(b.value) { out.value = .bool(op == .and ? x && y : x || y) }
            return out
        }
    }

    // ── length first ────────────────────────────────────────────

    /// The `len` bound of conditions over the capture that spans the whole
    /// text of pattern `root` (§9.2): conditions written exactly `len(c) <= n`.
    func lenBound(_ root: Int32, _ conditions: [RuleCondition]) -> Int? {
        guard case .capture(let c, _, _) = r.patterns[Int(root)].form else { return nil }
        var bound: Int?
        for cond in conditions {
            guard case .expr(let e) = cond.form, case .binary(.le, let a, let b) = r.exprs[Int(e)].form,
                case .call("len", let args) = r.exprs[Int(a)].form, args.count == 1,
                case .name(let x) = r.exprs[Int(args[0])].form, x == c,
                case .number(let n) = r.exprs[Int(b)].form
            else { continue }
            let v = n.capped(countCap)
            bound = min(bound ?? v, v)
        }
        return bound
    }

    // ── expansions ──────────────────────────────────────────────

    /// The expansion of pattern `root` (§5.5): sets and ranges as positions,
    /// named patterns as their bodies (in a tag if they have conditions),
    /// counts as copies; integer captures with their ranges.
    mutating func expand(_ root: Int32, ranges: [Int32: ClosedRange<Int64>]) -> Expansion {
        let ps = r.patterns
        let start = Int(ps[Int(root)].start)
        var x = Expansion()
        var map = [Int32](repeating: -1, count: Int(root) - start + 1)
        func m(_ c: Int32) -> Int32 { map[Int(c) - start] }
        for i in start...Int(root) {
            var out: Int32
            switch ps[i].form {
            case .literal(let s):
                if s.isEmpty {
                    out = x.add(.empty)
                } else {
                    let positions = s.map { c in x.add(.pos(setID(CodePointSet(char: c)))) }
                    out = positions.count == 1 ? positions[0] : x.add(.seq(positions))
                }
            case .range(let a, let b):
                out = x.add(.pos(setID(CodePointSet([a[0].value...b[0].value]))))
            case .ref(let name):
                if let set = CodePointSet.builtin(name) ?? charsets[name] {
                    out = x.add(.pos(setID(set)))
                } else {
                    let p = namedIndex[name]!
                    let info = named[p]!
                    let t = Int32(x.tags.count)
                    out = x.append(info.expansion.nodes, 0, info.expansion.root, tags: info.expansion.tags)
                    if info.conditional {
                        x.tags.append(.marker(p, slots: info.slots.map { $0.tag + t }))
                        out = x.add(.tag(Int32(x.tags.count - 1), out))
                    }
                }
            case .seq(let items):
                out = x.add(.seq(items.map(m)))
            case .alt(let items):
                out = x.add(.alt(items.map(m)))
            case .opt(let c):
                out = x.add(.opt(m(c)))
            case .star(let c):
                out = x.add(.star(m(c)))
            case .count(let c, let lo, let hi, let open):
                // The child's expansion is the last one appended: take it out, and copy it.
                let root = m(c)
                let first = x.nodes[Int(root)].start
                let slice = x.nodes[Int(first)...Int(root)].map { $0.moved(by: -first, tags: 0) }
                x.nodes.removeLast(x.nodes.count - Int(first))
                // A part without positions or tags reads the empty text one way
                // and nothing else, as "" does: its copies are one "" (§9.6:
                // what loading builds stays within the use's cost).
                let bare = !slice.contains { n in
                    switch n.form {
                    case .pos, .tag: true
                    default: false
                    }
                }
                if bare {
                    map[i - start] = x.add(.empty)
                    continue
                }
                let n = lo.capped(255)
                let total = open ? n + 1 : (hi ?? lo).capped(255)
                var copies: [Int32] = []
                for _ in 0..<total { copies.append(x.append(slice, 0, Int32(slice.count - 1))) }
                var tail: Int32?
                if open {
                    tail = x.add(.star(copies.removeLast()))
                } else if total > n {
                    // p*n..m: the last m - n copies nested in options: (p (p)?)?
                    let optional = Array(copies[n...])
                    copies.removeLast(total - n)
                    var inner = x.add(.opt(optional.last!))
                    for c in optional.dropLast().reversed() { inner = x.add(.opt(x.add(.seq([c, inner])))) }
                    tail = inner
                }
                let parts = copies + (tail.map { [$0] } ?? [])
                out = parts.isEmpty ? x.add(.empty) : parts.count == 1 ? parts[0] : x.add(.seq(parts))
            case .group(let c):
                out = m(c)
            case .capture(let name, let c, _):
                x.tags.append(.capture(name, range: ranges[Int32(i)], own: true))
                out = x.add(.tag(Int32(x.tags.count - 1), m(c)))
            }
            map[i - start] = out
        }
        return x
    }
}

extension Kind {
    static func integerOrText(_ integer: Bool) -> Kind { integer ? .integer : .text }
}

/// `a div k`, rounded down (§6.2), for `k` > 0.
func floorDiv(_ a: Int64, _ k: Int64) -> Int64 {
    let q = a / k
    return (a % k != 0 && a < 0) ? q - 1 : q
}

/// `a mod k`, in `0..k-1` (§6.2), for `k` > 0.
func floorMod(_ a: Int64, _ k: Int64) -> Int64 {
    let m = a % k
    return m < 0 ? m + k : m
}

func compare(_ op: BinaryOp, _ x: Int64, _ y: Int64) -> Bool {
    switch op {
    case .eq: x == y
    case .ne: x != y
    case .lt: x < y
    case .le: x <= y
    case .gt: x > y
    default: x >= y
    }
}

/// The names of types that the shape of `def` names and that neither `file`
/// nor the prelude defines (a batch runner resolves no import, Appendix A),
/// and the parameters it names that `def` doesn't have (`closed < T tring >`).
func undefinedNames(_ def: TypeDef, in file: SchemaFile) -> [String] {
    let defined = Set(file.types.map(\.name))
    return undefinedNames(def) { defined.contains($0) }
}

/// ``undefinedNames(_:in:)`` with a test of the file's type names: a caller
/// that asks for each type makes its index once (one per type would take
/// time quadratic in the types).
func undefinedNames(_ def: TypeDef, defined: (String) -> Bool) -> [String] {
    var out: [String] = []
    def.type.walk { t in
        if let n = t.name, preludeTypes[n] == nil, !defined(n) { out.append(n) }
        if case .param(let p) = t.form, !def.params.contains(p) { out.append(p) }
        for sp in t.spreads where !defined(sp.name) && preludeTypes[sp.name] == nil { out.append(sp.name) }
    }
    return out
}

/// The file's types by name, the first of each: the index of
/// ``undefinedReached(_:byName:)``.
func typesByName(_ file: SchemaFile) -> [String: TypeDef] {
    Dictionary(file.types.map { ($0.name, $0) }) { a, _ in a }
}

/// The first type the shape of `def` reaches, directly or through the
/// file's types it names (`byName`, ``typesByName(_:)``), that neither the
/// file nor the prelude defines.
func undefinedReached(_ def: TypeDef, byName: [String: TypeDef]) -> String? {
    var seen: Set<String> = [def.name]
    var stack = [def]
    while let d = stack.popLast() {
        if let missing = undefinedNames(d, defined: { byName[$0] != nil }).first { return missing }
        var named: [String] = []
        d.type.walk { t in
            if let n = t.name { named.append(n) }
            named += t.spreads.map(\.name)
        }
        for n in named where seen.insert(n).inserted {
            if let next = byName[n] { stack.append(next) }
        }
    }
    return nil
}
