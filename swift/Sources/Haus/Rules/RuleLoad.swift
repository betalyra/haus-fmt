// Where the rule language meets the schema loader: the name check after a
// file is read (spec/rules.md §3.1), the rules of every file a schema loads,
// what they take to check, and the batch runner's files (Appendix A).

/// The names a capture, parameter or binder can't have: those of the
/// file's character sets, named patterns and functions, defined anywhere in
/// it (§3.1, checked once the whole file is read): `schema-syntax`, the
/// first in source order.
func checkRuleNames(_ f: SchemaFile) throws(SchemaFailure) {
    let r = f.rules
    let defined = Set(r.chars.map(\.name) + r.patternDefs.map(\.name) + r.fns.map(\.name))
    guard !defined.isEmpty else { return }
    var names: [(String, Int)] = []
    for n in r.patterns { if case .capture(let name, _, _) = n.form { names.append((name, n.pos)) } }
    for fn in r.fns { names += fn.params.map { ($0.name, $0.pos) } }
    for b in r.binders {
        for case .name(let name, let at) in b.subs ?? [] { names.append((name, at)) }
    }
    if let (name, at) = names.filter({ defined.contains($0.0) }).min(by: { $0.1 < $1.1 }) {
        throw SchemaFailure(
            at, .schemaSyntax,
            "\(name) is the name of a character set, pattern or function of the file: a capture, parameter or binder name can't be"
        )
    }
}

// ── what rules take to check ────────────────────────────────────

/// A use of a pattern: N, P and R (§7.3), and its width (§7.5).
struct PatternUse {
    let nodes: Int
    let positions: Int
    let runs: Int
    let width: Int
}

/// What a clause takes to check a value.
struct ClauseCertificate {
    /// A name of its binder: the argument `arg` of the nest `of` − 1, or of
    /// the value itself for 0; and what its characters take, each.
    struct Name {
        let of: Int
        let arg: Int
        /// In the clause by itself.
        let own: Int
        /// With the clauses of the types inside.
        var total: Int
    }

    /// The case; nil for a tag clause.
    let tag: String?
    let pos: Int
    let operations: Int
    var names: [Name]
    let nests: [ClauseCheck.Nest]
    let uses: [PatternUse]
}

/// What the rule of a type takes to check.
struct RuleCertificate {
    /// The type definition's place in its file.
    let place: Int
    var clauses: [ClauseCertificate]
}

/// What the rules of a file cost to check.
struct FileRules {
    var rules: [RuleCertificate] = []
    /// The definitions of named patterns.
    var patterns: [(name: String, use: PatternUse)] = []
}

/// A clause as the binders around its type lead into it.
private final class ReachedClause {
    struct Place: Hashable {
        let of: Int
        let arg: Int
    }

    /// By place: the nested binder there, plus 1.
    let nests: [Place: Int]
    /// By place: what the clause itself takes for each character of the name there.
    let steps: [Place: Int]

    init(_ c: ClauseCertificate) {
        nests = Dictionary(
            c.nests.enumerated().map { (Place(of: $1.of, arg: $1.arg), $0 + 1) }, uniquingKeysWith: { a, _ in a })
        steps = Dictionary(c.names.map { (Place(of: $0.of, arg: $0.arg), $0.own) }, uniquingKeysWith: max)
    }
}

extension SchemaLoader {
    /// Checks and compiles the rules of every file loaded (§8), gives each
    /// type its rule, and sums up last what several clauses take together.
    func compileRules(leaving leave: SchemaGraph.Unresolved = .init()) throws(LoadFailure) {
        rules = Array(repeating: FileRules(), count: units.count)
        for (u, unit) in units.enumerated() where !unit.file.rules.isEmpty {
            // A standard module doesn't count (spec §14, "The load cost").
            let checker = RuleChecker(
                unit.file, unit: u, self, unit.isStandard ? LoadCost(bytes: unit.text.count) : cost, leaving: leave)
            do throws(SchemaFailure) {
                try checker.run()
            } catch {
                throw LoadFailure(unit: u, pos: error.pos, code: error.code, message: error.message)
            }
            for (d, rule) in checker.rules { template(DefRef(unit: u, def: d)).rule = rule }
            rules[u] = checker.costs
        }
        try sumSteps()
    }

    /// The one case of `t`, a named type defined directly as a closed variant
    /// with exactly one (§4.2), and its definition; nil for any other type.
    func onlyCase(_ t: SchemaNode?) -> (CaseType, Int32)? {
        guard case .ref(let inst)? = t?.kind, inst.index < graph.defs.count else { return nil }
        let source = graph.defs[inst.index].source
        guard source.type.form == .variant, source.type.closed, !source.parenthesized,
            case .variant(let shape) = inst.body.kind, shape.cases.count == 1
        else { return nil }
        return (shape.cases[0], Int32(inst.index))
    }

    /// Adds to the steps of each argument those of the clauses of the types
    /// inside that read it too (§7.5, "Every reader counts").
    private func sumSteps() throws(LoadFailure) {
        /// The case clause of a type that a nested binder can lead into, made
        /// when one does: such a type has one case.
        var clauseOf: [Int32: ClauseCertificate] = [:]
        for (u, file) in rules.enumerated() {
            for rule in file.rules {
                if let c = rule.clauses.first(where: { $0.tag != nil }) {
                    clauseOf[Int32(graph.firstOf[u] + rule.place)] = c
                }
            }
        }
        var reached: [Int32: ReachedClause] = [:]
        func clause(of def: Int32) -> ReachedClause? {
            if let known = reached[def] { return known }
            guard let c = clauseOf[def] else { return nil }
            let made = ReachedClause(c)
            reached[def] = made
            return made
        }
        for u in rules.indices {
            for r in rules[u].rules.indices {
                for k in rules[u].rules[r].clauses.indices where !rules[u].rules[r].clauses[k].nests.isEmpty {
                    let c = rules[u].rules[r].clauses[k]
                    // By nest plus 1, the clauses inside that reach it, and
                    // where: one more at each level, and binders nest at most
                    // 128 levels.
                    var inside: [[(clause: ReachedClause, nest: Int)]] = [[]]
                    for n in c.nests {
                        guard cost.step(1 + inside[n.of].count) else {
                            throw LoadFailure(unit: u, pos: c.pos, code: .stepBudget, message: tooManySteps)
                        }
                        var here = inside[n.of].compactMap { at in
                            at.clause.nests[.init(of: at.nest, arg: n.arg)].map { (clause: at.clause, nest: $0) }
                        }
                        if let own = clause(of: n.def) { here.append((own, 0)) }
                        inside.append(here)
                    }
                    for i in c.names.indices {
                        let n = c.names[i]
                        guard cost.step(1 + inside[n.of].count) else {
                            throw LoadFailure(unit: u, pos: c.pos, code: .stepBudget, message: tooManySteps)
                        }
                        let total = inside[n.of].reduce(n.own) { sum, at in
                            satAdd(sum, at.clause.steps[.init(of: at.nest, arg: n.arg)] ?? 0)
                        }
                        rules[u].rules[r].clauses[k].names[i].total = total
                        if total > maxRuleSteps {
                            throw LoadFailure(
                                unit: u, pos: c.pos, code: .ruleTooLarge,
                                message: "the clause of \(cutID(c.tag ?? "")) and those of the types inside take "
                                    + "\(total) steps for each character of an argument, at most \(maxRuleSteps) "
                                    + "(rules.md §7.5)")
                        }
                    }
                }
            }
        }
    }
}

// ── the batch runner ────────────────────────────────────────────

/// A rules file of a batch runner (test-suite/rules/formats.md, Appendix A), loaded: read
/// as a package's `schema.haus`, with its imports read for their syntax
/// only, and the rest of core §14 left out.
@_spi(RuleRunner)
public struct RuleBatchFile {
    private let loader: SchemaLoader
    /// The first error of core §14, which keeps whole values from being decoded.
    private let coreError: HausError.Code?

    /// Loads a rules file: the code of the first error (§8.1), or the file.
    public static func load(_ bytes: [UInt8]) throws(HausError) -> RuleBatchFile {
        if let bad = bytes.withUnsafeBufferPointer(firstInvalidUTF8) {
            throw HausError(.invalidUtf8, "invalid UTF-8 at byte \(bad)")
        }
        var p = SchemaParser(bytes)
        if bytes.starts(with: byteOrderMark) { p.pos = byteOrderMark.count }
        var file: SchemaFile
        do throws(SchemaFailure) {
            file = try p.file()
            try checkRuleNames(file)
        } catch {
            // The errors of comments, whitespace and strings are `schema-syntax` here.
            let kept: Set<HausError.Code> = [.numberTooLong, .ruleTooLarge]
            throw HausError(kept.contains(error.code) ? error.code : .schemaSyntax, error.message)
        }
        file.imports = []  // a runner resolves none
        var core: HausError.Code?
        do throws(SchemaFailure) { _ = try checkSchemaFile(file) } catch { core = error.code }
        let loader = SchemaLoader(
            options: HausSchema.Options(), sources: HausSources(bytes: bytes),
            registry: try PackageRegistry(given: [], files: SchemaFiles(root: currentDirectory())))
        loader.add(SchemaLoader.Unit(text: bytes, file: file, path: nil, id: "", isPackage: false))
        try loader.resolveImports()
        var leave = SchemaGraph.Unresolved()
        var seen = Set<String>()
        for (d, def) in file.types.enumerated() where !seen.insert(def.name).inserted { leave.out.insert(d) }
        do throws(LoadFailure) {
            let found = try loader.makeTypes(whatResolves: &leave)
            try loader.compileRules(leaving: leave)
            return RuleBatchFile(loader: loader, coreError: core ?? found)
        } catch {
            throw loader.fail(error)
        }
    }

    /// The definition of the type `name`, if the file has one.
    private func definition(_ name: String) -> Int? { loader.units[0].own[name] }

    private func template(_ d: Int) -> Instance { loader.template(.init(unit: 0, def: d)) }

    /// Whether the file defines the type `name`.
    public func hasType(_ name: String) -> Bool { definition(name) != nil }

    private static let notAType = "not a type of these rules"

    /// Checks the value `TYPE(s)` (a `TYPE HEX` line): nil if the rule
    /// accepts it, else the message.
    public func check(type: String, string s: String) -> String? {
        guard let d = definition(type) else { return Self.notAType }
        return template(d).rule?.rejection(of: s, tag: type)
    }

    /// Checks the value without payload whose tag is `s` with the tag clause
    /// of `type` (an `@TYPE HEX` line): nil if accepted, else the message.
    public func check(type: String, tag s: String) -> String? {
        guard let d = definition(type) else { return Self.notAType }
        return template(d).rule?.rejection(ofTag: s)
    }

    /// What decoding a whole value gives (an `=TYPE HEX` line).
    public enum ValueVerdict: Equatable {
        case ok
        /// The type's own rule rejects it, with this message.
        case rejected(String)
        /// The rule of a part rejects it, at the path, with the message.
        case rejectedAt(String, String)
        /// Any other error, by its code.
        case error(String)
    }

    /// Decodes `text`, a document of one value, with `type`, as a schema
    /// binding does (an `=TYPE HEX` line).
    public func check(type: String, text: String) -> ValueVerdict {
        guard let d = definition(type) else { return .rejected(Self.notAType) }
        if let coreError { return .error(coreError.rawValue) }
        guard loader.units[0].file.types[d].params.isEmpty else { return .error(HausError.Code.unknownType.rawValue) }
        let inst = template(d)
        do throws(HausError) {
            _ = try SchemaType(inst, of: loader.types).decode(parse(text))
            return .ok
        } catch {
            guard error.code == .ruleRejected, let path = error.path else { return .error(error.code.rawValue) }
            return error.type == inst.id && path == "$" ? .rejected(error.message) : .rejectedAt(path, error.message)
        }
    }

    /// The output of a batch runner for one rules file and its cases
    /// (Appendix A): `key load ok` and a line per counted case line, or
    /// `key load err CODE`. `cases` reads the cases file, only after `load
    /// ok`; nil when it can't be read, and then the lines so far come with
    /// `false`.
    public static func output(key: String, rules: [UInt8], cases: () -> [UInt8]?) -> (lines: [String], read: Bool) {
        let file: RuleBatchFile
        do throws(HausError) {
            file = try load(rules)
        } catch {
            return (["\(key) load err \(error.code.rawValue)"], true)
        }
        var lines = ["\(key) load ok"]
        guard let bytes = cases() else { return (lines, false) }
        var i = 0
        for raw in String(decoding: bytes, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.hasSuffix("\r") ? raw.dropLast() : raw
            if line.allSatisfy({ $0 == " " || $0 == "\t" }) { continue }
            lines.append("\(key) \(i) " + file.answer(line))
            i += 1
        }
        return (lines, true)
    }

    /// The answer to one case line, after its number: `ok`, `no HEX`, `at PATH HEX` or `err CODE`.
    func answer(_ line: Substring) -> String {
        let fields = line.split(separator: " ", omittingEmptySubsequences: false)
        let first = fields.first.map(String.init) ?? ""
        guard let bytes = unhex(fields.count > 1 ? fields[1] : "") else { return "err bad-hex" }
        let s = String(decoding: bytes, as: UTF8.self)
        guard s.utf8.elementsEqual(bytes) else { return "err invalid-utf8" }
        if first.hasPrefix("=") {
            switch check(type: String(first.dropFirst()), text: s) {
            case .ok: return "ok"
            case .rejected(let message): return "no " + hex(message)
            case .rejectedAt(let path, let message): return "at \(path) " + hex(message)
            case .error(let code): return "err " + code
            }
        }
        let message =
            first.hasPrefix("@") ? check(type: String(first.dropFirst()), tag: s) : check(type: first, string: s)
        return message.map { "no " + hex($0) } ?? "ok"
    }
}

extension SchemaLoader {
    /// Makes the types of a file as the batch format sees them: a type that
    /// reaches one the file doesn't define is left out, one with another
    /// mistake is `Any`. It gives the code of the first error; one that no
    /// type is to blame for ends it.
    fileprivate func makeTypes(
        whatResolves leave: inout SchemaGraph.Unresolved
    ) throws(LoadFailure) -> HausError.Code? {
        var first: HausError.Code?
        while true {
            do throws(LoadFailure) {
                try makeTypes(leaving: leave)
                return first
            } catch {
                guard let def = error.def, error.code != .schemaTooLarge, error.code != .stepBudget else {
                    throw error
                }
                first = first ?? error.code
                let d = Int(def)
                if error.code == .unknownType || error.code == .unknownParameter || leave.any.contains(d) {
                    leave.out.insert(d)
                } else {
                    leave.any.insert(d)
                }
            }
        }
    }
}

/// Lowercase hex of the UTF-8 of `s`.
func hex(_ s: String) -> String {
    let digits = Array("0123456789abcdef".utf8)
    var out: [UInt8] = []
    for b in s.utf8 {
        out.append(digits[Int(b >> 4)])
        out.append(digits[Int(b & 15)])
    }
    return String(decoding: out, as: UTF8.self)
}

/// The bytes that lowercase hex spells, or nil for bad hex (Appendix A).
func unhex(_ s: Substring) -> [UInt8]? {
    let digits = Array(s.utf8)
    guard digits.count % 2 == 0 else { return nil }
    func value(_ c: UInt8) -> UInt8? {
        switch c {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): c - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): c - UInt8(ascii: "a") + 10
        default: nil
        }
    }
    var out: [UInt8] = []
    out.reserveCapacity(digits.count / 2)
    var i = 0
    while i < digits.count {
        guard let a = value(digits[i]), let b = value(digits[i + 1]) else { return nil }
        out.append(a << 4 | b)
        i += 2
    }
    return out
}
