// Loading a schema file's rules (spec/rules.md §8): its definitions in
// source order, each through its steps in order (place, scope and kinds,
// size, intervals, patterns, examples), the first error reported; then the
// functions no definition calls. What a definition costs is paid before the
// work it stands for, and what a rule takes to check is counted once, here:
// its certificate.

/// The limits of a clause (§7.1).
private let maxTagOperations = 32
let maxCaseOperations = 96
let maxRuleSteps = 64

/// A named pattern, summed up where it is defined.
struct NamedPattern {
    /// As a reference counts it.
    let sum: PatternSum
    let captures: [CaptureInfo]
    let conditions: [ConditionCheck]
    let expansion: Expansion
}

/// A condition of a clause or a named pattern, its names resolved: an
/// expression, or `s is p`.
struct ConditionCheck {
    var expr: FlatExpr?
    let otherwise: String?
    let pos: Int
    /// The binder name s.
    var subject: Int32 = 0
    /// The node of p, or -1.
    var pattern: Int32 = -1
    var sum = PatternSum()
    var captures = PatternCaptures()
}

/// What the steps learn of a clause. A tag clause has one name, the tag, and
/// one condition, the `is` on it.
final class ClauseCheck {
    /// A nested binder: the argument `arg` of the nest `of` − 1, or of the
    /// value itself for 0, and the definition of the type it stands for.
    struct Nest {
        let of: Int
        let arg: Int
        let def: Int32
    }

    /// A name a binder binds: where, and the kind of its argument.
    struct Name {
        let of: Int
        let arg: Int
        let kind: RuleKind
        var interval = RuleInterval(low: 0, high: 0)
    }

    let source: RuleClause
    var nests: [Nest] = []
    var names: [Name] = []
    var scope = RuleScope()
    var conditions: [ConditionCheck] = []
    let builder: OperationBuilder
    /// The values of the names in scope.
    var values: [Int32] = []
    /// By condition, what it compiles to.
    var parts: [ConditionPart] = []
    var operations = 0
    /// By name: what the clause takes for each character of it.
    var steps: [Int] = []
    /// By `is`: the width of its pattern.
    var widths: [Int] = []

    init(_ source: RuleClause, _ builder: OperationBuilder) {
        self.source = source
        self.builder = builder
    }

    var isTagClause: Bool { if case .tag = source { true } else { false } }
}

/// A condition as operations that have no slots yet: those made for it are
/// among the values `made`.
struct ConditionPart {
    var made = 0..<0
    var result: Int32 = 0
    // Of an `is`:
    var expansion = Expansion()
    var automaton: PositionAutomaton?
    /// By tag: the value of a capture, or -1.
    var captured: [Int32] = []
    /// By tag: the conditions of the named pattern whose use it is.
    var uses: [[ConditionPart]] = []
}

/// Checks and compiles the rules of one file.
final class RuleChecker {
    let file: SchemaFile
    private unowned let loader: SchemaLoader
    private let unit: Int
    /// The definitions that the batch format leaves out (Appendix A).
    private let leave: SchemaGraph.Unresolved
    let cost: LoadCost

    // What the file defines so far.
    private var names = Set<String>()
    private var typeNames = Set<String>()
    var charSets = CharSet.builtin.map(\.set)
    private(set) var charSetOf = Dictionary(uniqueKeysWithValues: zip(CharSet.builtin.map(\.name), Int32(0)...))
    /// The set of each range written in a pattern.
    var rangeSets: [CharRange: Int32] = [:]
    private(set) var patterns: [NamedPattern] = []
    private(set) var patternOf: [String: Int32] = [:]
    var functions: [RuleFunction] = []
    private(set) var functionOf: [String: Int32] = [:]
    var literals = RuleLiterals()
    var sets: [RuleSet] = []
    var setOf: [[Int32]: Int32] = [:]

    private struct LookupKey: Hashable {
        let set: Int32
        let domain: RuleDomain
    }

    private var lookups: [LookupKey: LookupSet] = [:]

    /// The first error found of the step of intervals (§8.2, step 4) while
    /// the steps before it are under way.
    private(set) var laterFailure: SchemaFailure?

    /// By type definition.
    private(set) var rules: [Int: CompiledRule] = [:]
    private(set) var costs = FileRules()

    init(_ file: SchemaFile, unit: Int, _ loader: SchemaLoader, _ cost: LoadCost, leaving leave: SchemaGraph.Unresolved)
    {
        self.file = file
        self.unit = unit
        self.loader = loader
        self.cost = cost
        self.leave = leave
    }

    func invalid(_ pos: Int, _ message: String) -> SchemaFailure { SchemaFailure(pos, .ruleInvalid, message) }
    func tooLarge(_ pos: Int, _ message: String) -> SchemaFailure { SchemaFailure(pos, .ruleTooLarge, message) }

    /// Pays for a part of the rules, before it is made.
    func pay(_ entries: Int, pairs: Int = 0, at pos: Int) throws(SchemaFailure) {
        guard cost.pay(entries, pairs: pairs) else { throw SchemaFailure(pos, .schemaTooLarge, cost.tooLarge) }
    }

    /// Counts turns of the loops that check and compile.
    func step(_ turns: Int, at pos: Int) throws(SchemaFailure) {
        guard cost.step(turns) else { throw SchemaFailure(pos, .stepBudget, tooManySteps) }
    }

    /// Notes an integer that may not fit 64 bits (§6.5), an error of a later step.
    func overflows(_ pos: Int) { later(pos, "an integer expression that may not fit 64 bits") }

    private func later(_ pos: Int, _ message: String) {
        if laterFailure == nil { laterFailure = invalid(pos, message) }
    }

    /// Checks the file's definitions and compiles its rules (§8.1).
    func run() throws(SchemaFailure) {
        for item in file.rules.items {
            laterFailure = nil
            switch item {
            case .chars(let i):
                cost.enter(file.rules.chars[i].name)
                try define(file.rules.chars[i])
            case .fn(let i): try define(file.rules.fns[i])
            case .pattern(let i):
                cost.enter(file.rules.patternDefs[i].name)
                try define(file.rules.patternDefs[i])
            case .type(let d): try defineType(d)
            }
        }
        if let f = functions.first(where: { !$0.isCalled }) {
            throw invalid(f.pos, "the function \(quoteForMessage(f.name)) is never called")
        }
    }

    /// The first step of a character set, pattern or function: its name not
    /// defined before (§3.1).
    private func define(_ name: String, _ pos: Int) throws(SchemaFailure) {
        guard names.insert(name).inserted else {
            throw invalid(
                pos,
                "\(quoteForMessage(name)) is defined twice (character sets, patterns and functions share one namespace)"
            )
        }
    }

    /// Checks the characters of a text, a `by` or an `otherwise` (§4.1).
    private func checkCharacters(_ text: String?, _ pos: Int) throws(SchemaFailure) {
        if let c = text.flatMap(unshowable) {
            throw invalid(pos, "a text (by, otherwise) holds \(codePointName(c.value)): \(notShown)")
        }
        if let text, isBlankText(text) {
            throw invalid(pos, "a text (by, otherwise) is empty: it holds at least one character other than a space")
        }
    }

    /// Checks its length, in a later step.
    private func checkLength(_ text: String?, _ pos: Int) throws(SchemaFailure) {
        if let text, isTooLongText(text) {
            throw tooLarge(pos, "a text (by, otherwise) has more than \(maxTextLength) characters")
        }
    }

    // ── character sets ──────────────────────────────────────────

    private func define(_ d: CharsDef) throws(SchemaFailure) {
        try define(d.name, d.pos)
        var ranges: [CharRange] = []
        for item in d.items {
            let held: [CharRange]
            switch item {
            case .name(let name, let pos):
                guard let s = charSetOf[name] else {
                    throw invalid(pos, "\(quoteForMessage(name)) is not a character set defined before")
                }
                held = charSets[Int(s)].ranges
            case .range(let a, let b, let pos): held = [try charRange(a, b, pos)]
            case .char(let s, let pos):
                guard let c = onlyCharacter(s) else {
                    throw invalid(pos, "an item of a character set is one character, a range or a character set")
                }
                held = [CharRange(low: c, high: c)]
            }
            try pay(held.count, at: d.pos)
            ranges += held
        }
        try step(ranges.count * (Int.bitWidth - ranges.count.leadingZeroBitCount), at: d.pos)  // they are sorted
        charSetOf[d.name] = Int32(charSets.count)
        charSets.append(CharSet(ranges))
    }

    /// The code point of a text of one.
    private func onlyCharacter(_ s: String) -> UInt32? {
        let c = s.unicodeScalars
        return c.dropFirst().isEmpty ? c.first?.value : nil
    }

    /// Checks a range of characters (§5.1).
    func charRange(_ a: String, _ b: String, _ pos: Int) throws(SchemaFailure) -> CharRange {
        func kind(_ c: UInt32) -> Int {
            switch c {
            case 0x30...0x39: 1
            case 0x61...0x7A: 2
            case 0x41...0x5A: 3
            case 0x80...: 4
            default: 0
            }
        }
        guard let low = onlyCharacter(a), let high = onlyCharacter(b), low <= high, kind(low) > 0,
            kind(low) == kind(high)
        else {
            throw invalid(
                pos,
                "a range of characters is two digits, two lowercase or two uppercase ASCII letters, or two characters "
                    + "outside ASCII, the first not after the second")
        }
        return CharRange(low: low, high: high)
    }

    // ── functions ───────────────────────────────────────────────

    private func define(_ d: FnDef) throws(SchemaFailure) {
        try define(d.name, d.pos)
        var params: [String: Int32] = [:]
        for (i, p) in d.params.enumerated() {
            guard params.updateValue(Int32(i), forKey: p.name) == nil else {
                throw invalid(p.pos, "the parameter \(quoteForMessage(p.name)) is written twice")
            }
        }
        var scope = RuleScope(params: params)
        let body = try flatten(d.body, &scope)
        functionOf[d.name] = Int32(functions.count)
        functions.append(RuleFunction(name: d.name, pos: d.pos, params: d.params.count, body: body))
    }

    // ── conditions ──────────────────────────────────────────────

    /// Checks an expression condition: its names, its kinds, and the
    /// characters of its text.
    private func condition(
        _ c: RuleCondition, _ root: Int32, _ scope: inout RuleScope
    ) throws(SchemaFailure) -> ConditionCheck {
        let e = try flatten(root, &scope)
        guard try kind(of: e, scope.variables) == .condition else {
            throw invalid(c.pos, "a condition is a comparison, in, has, not, and or or")
        }
        try checkCharacters(c.otherwise, c.pos)
        return ConditionCheck(expr: e, otherwise: c.otherwise, pos: c.pos)
    }

    private func add(_ captures: PatternCaptures, to scope: inout RuleScope) {
        for c in captures.list {
            scope.add(
                RuleVariable(
                    name: c.name, kind: c.isInteger ? .integer : .text, isCapture: true, mayBeAbsent: c.mayBeAbsent))
        }
    }

    /// The bounds that conditions written exactly `len(name) <= n` give
    /// (§9.2), the smallest by name.
    private func lengthBounds(_ conditions: [RuleCondition]) -> [String: Int] {
        let exprs = file.rules.exprs
        var out: [String: Int] = [:]
        for c in conditions {
            guard case .expr(let root) = c.form, case .binary(.le, let a, let b) = exprs[Int(root)].form,
                case .call("len", let args) = exprs[Int(a)].form, args.count == 1,
                case .name(let name) = exprs[Int(args[0])].form, case .number(let digits) = exprs[Int(b)].form
            else { continue }
            out[name] = min(out[name] ?? .max, saturated(digits))
        }
        return out
    }

    /// The bound of the pattern `p` whose own is `own`: if it is a capture as
    /// a whole, that of a condition on its length too.
    private func bound(of p: Int32, _ own: TextBound, _ bounds: [String: Int]) -> TextBound {
        guard case .capture(let name, _, _) = file.rules.patterns[Int(p)].form else { return own }
        return smallerBound(own, bounds[name])
    }

    /// Pays for the ranges of a pattern's own integer captures, and works
    /// them out (§5.4).
    private func workOutRanges(_ captures: inout PatternCaptures) throws(SchemaFailure) {
        for i in captures.list.indices where captures.list[i].isInteger {
            let c = captures.list[i]
            var ends: [Int64] = []
            for e in c.ends {
                try pay(e.size, at: c.pos)
                let builder = OperationBuilder(self)
                let v = try builder.compile(e)
                builder.checkFits(v, c.pos)
                ends.append(builder.values[Int(v)].result)
            }
            if ends[0] > ends[1] { later(c.pos, "an empty range: \(ends[0]) is above \(ends[1])") }
            captures.list[i].range = RuleInterval(low: ends[0], high: ends[1])
        }
    }

    /// A capture as an operand; `owner` is the argument it reads.
    private func value(of c: PatternTag.Kind, owner: Int32) -> RuleValue {
        guard case .capture(_, let range?) = c else { return RuleValue(source: .capture, kind: .text, owner: owner) }
        return RuleValue(source: .capture, kind: .integer, owner: owner, interval: range)
    }

    // ── named patterns ──────────────────────────────────────────

    private func define(_ d: PatternDef) throws(SchemaFailure) {
        try define(d.name, d.pos)
        // 2. Scope and kinds.
        var taken = Set<String>()
        var (sum, captures) = try sum(d.body, taken: &taken)
        var scope = RuleScope()
        add(captures, to: &scope)
        var conditions: [ConditionCheck] = []
        for c in d.conditions {
            guard case .expr(let root) = c.form else {
                throw invalid(c.pos, "a named pattern's conditions are expressions: an is has no place there")
            }
            conditions.append(try condition(c, root, &scope))
        }
        // 3. Size, as if the pattern were used alone.
        if let failure = captures.tooLarge { throw failure }
        for c in d.conditions { try checkLength(c.otherwise, c.pos) }
        try pay(sum.nodes, pairs: sum.pairs, at: d.pos)
        let before = cost.entries
        try pay(sum.entries, at: d.pos)
        try workOutRanges(&captures)
        let builder = OperationBuilder(self)
        let values = captures.list.map { c in
            builder.add(value(of: .capture(0, c.isInteger ? c.range : nil), owner: 0))
        }
        for c in conditions {
            guard let e = c.expr else { continue }
            try pay(e.size, at: d.pos)
            _ = try builder.compile(e, values)
        }
        let (nodes, positions, runs) = (sum.nodes, sum.positions, sum.runs)
        sum.entries = cost.entries - before
        sum.bound = bound(of: d.body, sum.bound, lengthBounds(d.conditions))
        if !conditions.isEmpty {
            sum.isTagged = true
            sum.operations = satAdd(sum.operations, 1)
        }
        // 4. Intervals.
        if let laterFailure { throw laterFailure }
        // 5. Ambiguity.
        let expansion = try expand(d.body, captures)
        let (_, width) = try automaton(expansion, file.rules.patterns[Int(d.body)].pos)
        costs.patterns.append((d.name, PatternUse(nodes: nodes, positions: positions, runs: runs, width: width)))
        patternOf[d.name] = Int32(patterns.count)
        patterns.append(
            NamedPattern(sum: sum, captures: captures.list, conditions: conditions, expansion: expansion))
    }

    // ── types ───────────────────────────────────────────────────

    private func defineType(_ d: Int) throws(SchemaFailure) {
        let def = file.types[d]
        guard typeNames.insert(def.name).inserted else {
            throw invalid(def.pos, "the type \(quoteForMessage(def.name)) is defined twice")
        }
        guard let rule = def.rule else { return }
        let number = loader.graph.firstOf[unit] + d
        cost.enter(def.name, type: Int32(number), before: satMul(entryCost, loader.graph.defs[number].entries))
        let clauses = rule.clauses.map { ClauseCheck($0, OperationBuilder(self)) }
        // 1. Place.
        try checkPlace(d, def, rule, clauses)
        // 2. Scope and kinds.
        try checkCharacters(rule.by, rule.pos)
        for c in clauses { try checkKinds(c) }
        // 3. Size.
        try checkLength(rule.by, rule.pos)
        for c in clauses { try checkSize(c, of: def) }
        // 4. Intervals.
        if let laterFailure { throw laterFailure }
        // 5. Patterns, of every clause.
        for c in clauses { try checkPatterns(c) }
        // 6. The steps for each character, of every clause.
        for c in clauses { try checkSteps(c, of: def) }
        // 7. Examples: they are not run.
        let type = SchemaType(loader.template(.init(unit: unit, def: d)), of: loader.types)
        for e in rule.examples {
            try step(1, at: e.pos)  // decoding it has a meter of its own
            do throws(HausError) {
                _ = try type.run(e.value, limits: Limits(), encoding: false, path: [], rules: false)
            } catch {
                throw invalid(e.pos, "the example is no value of the type: \(error.message)")
            }
        }
        rules[d] = compile(clauses)
        costs.rules.append(RuleCertificate(place: d, clauses: clauses.map(certify)))
    }

    /// Step 1 of a type with a rule (§8.2).
    private func checkPlace(
        _ d: Int, _ def: TypeDef, _ rule: RuleText, _ clauses: [ClauseCheck]
    ) throws(SchemaFailure) {
        guard def.type.form == .variant, !def.parenthesized else {
            throw invalid(
                rule.pos,
                "a rule stands only on a variant written directly as the type's definition; put it on a type of its own, such as `type Email = closed < Email String >`"
            )
        }
        guard def.params.isEmpty else { throw invalid(rule.pos, "a rule can't stand on a type with parameters") }
        guard !(def.type.closed && def.type.cases.isEmpty && def.type.spreads.isEmpty) else {
            throw invalid(rule.pos, "closed < > has no values for a rule to speak of")
        }
        guard !rule.clauses.isEmpty else { throw invalid(rule.pos, "by without a clause") }
        guard !leave.out.contains(d) else {
            throw invalid(def.pos, "the type's shape reaches a type that the file doesn't define")
        }
        guard rule.examples.contains(where: \.ok), rule.examples.contains(where: { !$0.ok }) else {
            throw invalid(rule.pos, "a rule has at least one ok and one bad example")
        }
        guard case .variant(let shape) = loader.template(.init(unit: unit, def: d)).body.kind else {
            throw invalid(rule.pos, "the type's shape doesn't resolve")
        }
        let written = Set(def.type.cases.map(\.tag))
        var seen = Set<String>()
        var hasTagClause = false
        for c in clauses {
            switch c.source {
            case .tag(_, _, let pos):
                guard !hasTagClause else { throw invalid(pos, "a type has at most one tag clause") }
                hasTagClause = true
            case .cases(let b, _, _):
                let binder = file.rules.binders[Int(b)]
                guard written.contains(binder.tag), let of = shape.caseOf(binder.tag) else {
                    throw invalid(
                        binder.pos, "\(quoteForMessage(binder.tag)) is not a case written in the variant")
                }
                guard seen.insert(binder.tag).inserted else {
                    throw invalid(binder.pos, "a second clause for the case \(quoteForMessage(binder.tag))")
                }
                try fit(c, binder, of)
            }
        }
        guard hasTagClause else { return }
        // The tag clause rejects every value with a payload (§4.3).
        for c in clauses {
            guard case .cases(let b, _, _) = c.source else { continue }
            let binder = file.rules.binders[Int(b)]
            guard (binder.subs ?? []).isEmpty else {
                throw invalid(
                    binder.pos,
                    "the clause for \(quoteForMessage(binder.tag)) is never reached: beside a tag clause, "
                        + "every value with a payload is rejected")
            }
        }
    }

    /// Checks that a binder fits its case (§4.2), and notes what it binds.
    private func fit(_ c: ClauseCheck, _ binder: BinderNode, _ of: CaseType) throws(SchemaFailure) {
        /// The binders to look at: each, its case, and its nest plus 1.
        var next = [(binder, of, 0)]
        while let (b, of, nest) = next.popLast() {
            let args = arguments(of)
            try step(1 + args.count, at: b.pos)
            let subs = b.subs ?? []
            guard subs.count == args.count else {
                throw invalid(
                    b.pos, "\(quoteForMessage(b.tag)) has \(args.count) argument(s), and the binder \(subs.count)")
            }
            for (i, sub) in subs.enumerated() {
                switch sub {
                case .skip: break
                case .binder(let n):
                    let inner = file.rules.binders[Int(n)]
                    guard let (only, def) = loader.onlyCase(args[i]), only.tag == inner.tag else {
                        throw invalid(
                            inner.pos,
                            "a nested binder stands for a type defined as a closed variant with one case, "
                                + quoteForMessage(inner.tag))
                    }
                    c.nests.append(.init(of: nest, arg: i, def: def))
                    next.append((inner, only, c.nests.count))
                case .name(let name, let pos):
                    guard let (kind, interval) = scalar(args[i]) else {
                        throw invalid(
                            pos,
                            "\(quoteForMessage(name)) names an argument that is no String, Bytes, number, Array or Map: "
                                + "skip it with _")
                    }
                    guard c.scope.byName[name] == nil else {
                        throw invalid(pos, "the binder binds \(quoteForMessage(name)) twice")
                    }
                    c.scope.add(RuleVariable(name: name, kind: kind))
                    c.names.append(.init(of: nest, arg: i, kind: kind, interval: interval))
                }
            }
        }
    }

    /// The arguments of a case; nil for a record, which only `_` stands for.
    private func arguments(_ c: CaseType) -> [SchemaNode?] {
        switch c.payload {
        case .none: []
        case .record: [nil]
        case .named(let t): [t]
        case .positional(let items): items
        }
    }

    /// The kind of an argument whose type is written as `String`, `Bytes`, a
    /// number type of the prelude, an `Array` or a `Map`, and an integer's range.
    private func scalar(_ t: SchemaNode?) -> (RuleKind, RuleInterval)? {
        let none = RuleInterval(low: 0, high: 0)
        switch t?.kind {
        case .array, .map: return (.collection, none)
        case .builtin(let b):
            switch b {
            case .string: return (.text, none)
            case .bytes: return (.bytes, none)
            case .int: return (.int, none)
            case .uint64: return (.uint64, none)
            case .decimal: return (.decimal, none)
            case .float32: return (.float32, none)
            case .float64: return (.float64, none)
            case .int8: return (.integer, RuleInterval(low: Int64(Int8.min), high: Int64(Int8.max)))
            case .int16: return (.integer, RuleInterval(low: Int64(Int16.min), high: Int64(Int16.max)))
            case .int32: return (.integer, RuleInterval(low: Int64(Int32.min), high: Int64(Int32.max)))
            case .int64: return (.integer, RuleInterval(low: .min, high: .max))
            case .uint8: return (.integer, RuleInterval(low: 0, high: Int64(UInt8.max)))
            case .uint16: return (.integer, RuleInterval(low: 0, high: Int64(UInt16.max)))
            case .uint32: return (.integer, RuleInterval(low: 0, high: Int64(UInt32.max)))
            case .bool, .any: return nil
            }
        default: return nil
        }
    }

    /// Step 2 of a clause.
    private func checkKinds(_ c: ClauseCheck) throws(SchemaFailure) {
        var taken = Set<String>()
        func addMatch(_ p: Int32, _ subject: Int32, _ otherwise: String?, _ pos: Int) throws(SchemaFailure) {
            var x = ConditionCheck(otherwise: otherwise, pos: pos, subject: subject, pattern: p)
            (x.sum, x.captures) = try sum(p, taken: &taken)
            try checkCharacters(otherwise, pos)
            add(x.captures, to: &c.scope)
            c.conditions.append(x)
        }
        switch c.source {
        case .tag(let p, let otherwise, let pos):
            c.names = [.init(of: 0, arg: 0, kind: .text)]
            try addMatch(p, 0, otherwise, pos)
        case .cases(_, let conditions, _):
            taken = Set(c.scope.variables.map(\.name))
            for x in conditions {
                switch x.form {
                case .expr(let root): c.conditions.append(try condition(x, root, &c.scope))
                case .match(let name, let pos, let p):
                    guard let s = c.scope.byName[name], !c.scope.variables[Int(s)].isCapture,
                        c.scope.variables[Int(s)].kind == .text
                    else { throw invalid(pos, "is stands on a binder name of a String") }
                    try addMatch(p, s, x.otherwise, x.pos)
                }
            }
        }
    }

    /// A clause of the type `def`, for a message.
    private func shown(_ c: ClauseCheck, of def: TypeDef) -> String {
        switch c.source {
        case .tag: "the tag clause of \(cutID(def.name))"
        case .cases(let b, _, _): "the clause of \(cutID(file.rules.binders[Int(b)].tag))"
        }
    }

    /// Step 3 of a clause: what it costs, and its operations, compiled.
    private func checkSize(_ c: ClauseCheck, of def: TypeDef) throws(SchemaFailure) {
        let limit = c.isTagClause ? maxTagOperations : maxCaseOperations
        let b = c.builder
        c.operations = c.nests.count
        for (i, n) in c.names.enumerated() {
            c.values.append(
                b.add(RuleValue(source: .binder, kind: n.kind, owner: Int32(i), interval: n.interval)))
        }
        var results: [Int32] = []
        for i in c.conditions.indices {
            let x = c.conditions[i]
            if let failure = x.captures.tooLarge { throw failure }
            try checkLength(x.otherwise, x.pos)
            guard let e = x.expr else {
                // The is itself, and the captures and uses in it.
                c.operations = satAdd(c.operations, satAdd(1, x.sum.operations))
                guard c.operations <= limit else {
                    throw tooLarge(
                        c.source.pos,
                        "\(shown(c, of: def)) takes more than \(limit) operations for one value (rules.md §7.4)")
                }
                let part = try compileMatch(c, i)
                results += part.uses.joined().map(\.result)
                c.parts.append(part)
                continue
            }
            try pay(e.size, at: x.pos)
            let from = b.values.count
            let v = try b.compile(e, c.values)
            for n in e.names where c.scope.variables[Int(n)].kind.isFloat {
                b.values[Int(c.values[Int(n)])].isUsed = true
                c.operations = satAdd(c.operations, 1)
            }
            c.parts.append(ConditionPart(made: from..<b.values.count, result: v))
            results.append(v)
        }
        try step(3 * b.values.count, at: c.source.pos)  // here, for the steps, and for the slots
        b.need(results)
        for v in b.values {
            if case .operation = v.source, v.isUsed { c.operations = satAdd(c.operations, b.count(v)) }
        }
        guard c.operations <= limit else {
            throw tooLarge(
                c.source.pos,
                "\(shown(c, of: def)) takes \(c.operations) operations for one value, at most \(limit) (rules.md §7.4)")
        }
    }

    /// Pays for an `is`, expands its pattern, and compiles the conditions of
    /// the named patterns it uses, each use with operands of its own.
    private func compileMatch(_ c: ClauseCheck, _ i: Int) throws(SchemaFailure) -> ConditionPart {
        let b = c.builder
        let x = c.conditions[i]
        let pos = file.rules.patterns[Int(x.pattern)].pos
        try pay(satAdd(x.sum.nodes, x.sum.entries), pairs: x.sum.pairs, at: pos)
        if !c.isTagClause { try pay(1, at: pos) }
        try workOutRanges(&c.conditions[i].captures)
        b.values[Int(c.values[Int(x.subject)])].isUsed = true
        var part = ConditionPart()
        part.expansion = try expand(x.pattern, c.conditions[i].captures)
        let tags = part.expansion.tags
        part.captured = Array(repeating: -1, count: tags.count)
        part.uses = Array(repeating: [], count: tags.count)
        // The values that the names of each named pattern's conditions, and
        // of the clause's, stand for.
        var inside: [[Int32]] = tags.map { t in
            guard case .use(let n) = t.kind else { return [] }
            return Array(repeating: 0, count: patterns[Int(n)].captures.count)
        }
        var own = [Int32](repeating: 0, count: x.captures.list.count)
        for (t, tag) in tags.enumerated() {
            guard case .capture(let place, _) = tag.kind else { continue }
            let v = b.add(value(of: tag.kind, owner: x.subject))
            part.captured[t] = v
            switch tag.owner {
            case .own: own[place] = v
            case .use(let k) where k < inside.count: inside[k][place] = v
            case .use, .none: break
            }
        }
        c.values += own
        for (t, tag) in tags.enumerated() {
            guard case .use(let n) = tag.kind else { continue }
            var parts: [ConditionPart] = []
            try b.withPaidCalls { () throws(SchemaFailure) in  // paid with the use
                for condition in patterns[Int(n)].conditions {
                    guard let e = condition.expr else { continue }
                    let from = b.values.count
                    let v = try b.compile(e, inside[t])
                    parts.append(ConditionPart(made: from..<b.values.count, result: v))
                }
            }
            part.uses[t] = parts
        }
        return part
    }

    /// Step 5 of a clause, for its patterns.
    private func checkPatterns(_ c: ClauseCheck) throws(SchemaFailure) {
        for i in c.conditions.indices where c.conditions[i].pattern >= 0 {
            let pos = file.rules.patterns[Int(c.conditions[i].pattern)].pos
            let (a, width) = try automaton(c.parts[i].expansion, pos)
            if c.isTagClause && !a.acceptsOnlyTags {
                throw invalid(
                    pos, "a tag clause's pattern accepts only tags, [A-Z][A-Za-z0-9_]*, and not the empty text")
            }
            c.parts[i].automaton = a
            c.widths.append(width)
        }
    }

    /// Step 6 of a clause: what a clause takes by itself for each character
    /// of its arguments (§7.5).
    private func checkSteps(_ c: ClauseCheck, of def: TypeDef) throws(SchemaFailure) {
        var steps = [Int](repeating: 0, count: c.names.count)
        func add(_ owner: Int32, _ n: Int) { steps[Int(owner)] = satAdd(steps[Int(owner)], n) }
        for (x, width) in zip(c.conditions.filter { $0.pattern >= 0 }, c.widths) { add(x.subject, 2 * width) }
        for v in c.builder.values {
            if case .operation = v.source, v.isUsed { c.builder.steps(v, add) }
        }
        if let most = steps.max(), most > maxRuleSteps {
            throw tooLarge(
                c.source.pos,
                "\(shown(c, of: def)) takes \(most) steps for each character of "
                    + "\(c.isTagClause ? "the tag" : "an argument"), at most \(maxRuleSteps) (rules.md §7.5)")
        }
        c.steps = steps
    }

    private func certify(_ c: ClauseCheck) -> ClauseCertificate {
        let uses = zip(c.conditions.lazy.filter { $0.pattern >= 0 }, c.widths).map { x, width in
            PatternUse(nodes: x.sum.nodes, positions: x.sum.positions, runs: x.sum.runs, width: width)
        }
        let names = zip(c.names, c.steps).filter { $1 > 0 }.map { n, steps in
            ClauseCertificate.Name(of: n.of, arg: n.arg, own: steps, total: steps)
        }
        let tag: String? =
            if case .cases(let b, _, _) = c.source { file.rules.binders[Int(b)].tag } else { nil }
        return ClauseCertificate(
            tag: tag, pos: c.source.pos, operations: c.operations, names: names, nests: c.nests, uses: uses)
    }

    // ── the compiled rule ───────────────────────────────────────

    /// Gives the operations of a checked rule their slots.
    private func compile(_ clauses: [ClauseCheck]) -> CompiledRule {
        var tagClause: CompiledClause?
        var cases: [String: CompiledRule.Case] = [:]
        for c in clauses {
            guard case .cases(let b, let conditions, _) = c.source else {
                tagClause = compile(c, [:])
                continue
            }
            let binder = file.rules.binders[Int(b)]
            if (binder.subs ?? []).isEmpty {
                // What it says depends on nothing of a value.
                let failed = c.parts.firstIndex { c.builder.values[Int($0.result)].result == 0 }
                cases[binder.tag] = .verdict(
                    failed.map { c.conditions[$0].otherwise ?? "a condition does not hold" })
            } else {
                cases[binder.tag] = .clause(compile(c, lengthBounds(conditions)))
            }
        }
        return CompiledRule(tagClause: tagClause, cases: cases)
    }

    /// The slots of a clause's values, and its operations with them.
    private struct Layout {
        let values: [RuleValue]
        /// By value: its slot, and that of whether it took part; -1 for none.
        var slot: [Int32]
        var present: [Int32]
        var slots = CompiledClause.Slots()
        var code: [RuleInstruction] = []
        var sets: [LookupSet] = []

        init(_ values: [RuleValue]) {
            self.values = values
            slot = Array(repeating: -1, count: values.count)
            present = slot
            func next(_ n: inout Int) -> Int32 {
                n += 1
                return Int32(n - 1)
            }
            for (i, v) in values.enumerated() {
                if case .capture = v.source, v.isAsked { present[i] = next(&slots.integers) }
                guard v.isUsed, !v.isConstant else { continue }
                switch v.kind {
                case .text: slot[i] = next(&slots.texts)
                case .int, .uint64, .decimal: slot[i] = next(&slots.decimals)
                default: slot[i] = next(&slots.integers)
                }
            }
        }
    }

    private func compile(_ c: ClauseCheck, _ bounds: [String: Int]) -> CompiledClause {
        var layout = Layout(c.builder.values)
        // The arguments that something reads, and the nested binders on the way to them.
        var isOnWay = [Bool](repeating: false, count: c.nests.count + 1)
        for (n, v) in zip(c.names, c.values) where c.builder.values[Int(v)].isUsed {
            var nest = n.of
            while nest > 0, !isOnWay[nest] {
                isOnWay[nest] = true
                nest = c.nests[nest - 1].of
            }
        }
        var nests: [CompiledClause.Place] = []
        var placeOf = [Int](repeating: 0, count: c.nests.count + 1)
        for (i, n) in c.nests.enumerated() where isOnWay[i + 1] {
            nests.append(.init(of: placeOf[n.of], arg: n.arg))
            placeOf[i + 1] = nests.count
        }
        var binds: [CompiledClause.Bind] = []
        for ((n, v), steps) in zip(zip(c.names, c.values), c.steps) where layout.slot[Int(v)] >= 0 {
            binds.append(
                .init(
                    place: .init(of: placeOf[n.of], arg: n.arg), kind: n.kind, slot: layout.slot[Int(v)],
                    steps: Int64(steps)))
        }
        var conditions: [CompiledCondition] = []
        for (x, part) in zip(c.conditions, c.parts) {
            if let e = x.expr {
                var compiled = compile(part, x.otherwise, &layout)
                compiled.floats = e.names.filter { c.scope.variables[Int($0)].kind.isFloat }
                    .map { layout.slot[Int(c.values[Int($0)])] }
                conditions.append(compiled)
            } else if let a = part.automaton {
                let text = layout.slot[Int(c.values[Int(x.subject)])]
                let match = compile(
                    part, a, text: text, bound: bound(of: x.pattern, x.sum.bound, bounds),
                    cost: satAdd(satMul(entryCost, x.sum.nodes), x.sum.pairs), &layout)
                conditions.append(CompiledCondition(otherwise: x.otherwise, match: match))
            }
        }
        return CompiledClause(
            nests: nests, binds: binds, conditions: conditions, operations: Int64(c.operations), slots: layout.slots,
            code: layout.code, sets: layout.sets)
    }

    /// An `is` with its slots.
    private func compile(
        _ part: ConditionPart, _ a: PositionAutomaton, text: Int32, bound: TextBound, cost: Int, _ layout: inout Layout
    ) -> CompiledMatch {
        var wanted = TagEvents()
        var captures: [CompiledMatch.Capture] = []
        var after: [CompiledMatch.After] = []
        for (t, tag) in part.expansion.tags.enumerated() {
            let bit = TagSet(t)
            switch tag.kind {
            case .use(let n):
                wanted.closed |= bit
                let conditions = zip(patterns[Int(n)].conditions, part.uses[t]).map { x, p in
                    compile(p, x.otherwise, &layout)
                }
                after.append(.conditions(tag: t, conditions))
            case .capture(_, let range):
                let v = Int(part.captured[t])
                let capture = CompiledMatch.Capture(tag: t, slot: layout.slot[v], present: layout.present[v])
                if let range {
                    (wanted.open, wanted.closed) = (wanted.open | bit, wanted.closed | bit)
                    after.append(.range(capture, range))
                } else if capture.slot >= 0 || capture.present >= 0 {
                    wanted.closed |= bit
                    if capture.slot >= 0 { wanted.open |= bit }
                    captures.append(capture)
                }
            }
        }
        return CompiledMatch(
            text: text, matcher: PatternMatcher(a, part.expansion, wanted: wanted, cost: cost), bound: bound,
            captures: captures, after: after)
    }

    /// An expression with its slots.
    private func compile(_ part: ConditionPart, _ otherwise: String?, _ layout: inout Layout) -> CompiledCondition {
        let from = layout.code.count
        for i in part.made {
            let v = layout.values[i]
            guard case .operation = v.source, v.isUsed, !v.isConstant else { continue }
            layout.code.append(instruction(v, to: layout.slot[i], &layout))
        }
        let result = operand(part.result, .integer, &layout)
        return CompiledCondition(code: from..<layout.code.count, result: result, otherwise: otherwise)
    }

    /// What an operation works on.
    private func domain(_ v: RuleValue, _ values: [RuleValue]) -> RuleDomain {
        let a = values[Int(v.a)].kind
        let kind: RuleKind
        switch v.op {
        case .orElse, .len: return a == .text ? .text : .integer
        case .inRange, .inSet: kind = a
        // The literal may come first.
        case _ where v.op.isComparison: kind = a.isComparedOnly ? a : values[Int(v.b)].kind
        default: return .integer
        }
        if kind == .text { return .text }
        return kind.isFloat ? .float : kind.isComparedOnly ? .decimal : .integer
    }

    /// The operation v with the slots of its operands.
    private func instruction(_ v: RuleValue, to result: Int32, _ layout: inout Layout) -> RuleInstruction {
        let domain = domain(v, layout.values)
        switch v.op {
        case .has: return RuleInstruction(.has, domain, layout.present[Int(v.a)], to: result)
        case .orElse:
            return RuleInstruction(
                .orElse, domain, layout.slot[Int(v.a)], constant(v.b, domain, &layout), layout.present[Int(v.a)],
                to: result)
        case .inSet:
            layout.sets.append(lookupSet(v.b, domain))
            return RuleInstruction(
                .inSet, domain, operand(v.a, domain, &layout), set: Int32(layout.sets.count - 1), to: result)
        default:
            let of = v.operands.map { operand($0, domain, &layout) }
            return RuleInstruction(
                v.op, domain, of[0], of.count > 1 ? of[1] : nil, of.count > 2 ? of[2] : nil, to: result)
        }
    }

    /// The slot or constant of the value i, for an operation of the domain.
    private func operand(_ i: Int32, _ domain: RuleDomain, _ layout: inout Layout) -> Int32 {
        let v = layout.values[Int(i)]
        guard v.isConstant else { return layout.slot[Int(i)] }
        if case .literal = v.source { return constant(v.a, domain, &layout) }
        layout.slots.constantIntegers.append(v.result)
        return ~Int32(layout.slots.constantIntegers.count - 1)
    }

    /// The constant of a literal, for an operation of the domain.
    private func constant(_ literal: Int32, _ domain: RuleDomain, _ layout: inout Layout) -> Int32 {
        let x = literals[literal]
        switch domain {
        case .text:
            layout.slots.constantTexts.append(TextSlot(x.text ?? "", length: x.length, literal: literal))
            return ~Int32(layout.slots.constantTexts.count - 1)
        case .decimal:
            layout.slots.constantDecimals.append(x.decimal)
            return ~Int32(layout.slots.constantDecimals.count - 1)
        case .float:
            layout.slots.constantIntegers.append(Int64(bitPattern: Double(x.int).bitPattern))
        case .integer:
            layout.slots.constantIntegers.append(x.int)
        }
        return ~Int32(layout.slots.constantIntegers.count - 1)
    }

    /// A set of the file, made for a domain once.
    private func lookupSet(_ set: Int32, _ domain: RuleDomain) -> LookupSet {
        let key = LookupKey(set: set, domain: domain)
        if let s = lookups[key] { return s }
        let s = LookupSet(sets[Int(set)].elements.map { ($0.literal, literals[$0.literal]) }, domain)
        lookups[key] = s
        return s
    }
}
