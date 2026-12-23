// Where the rule language meets the schema loader: the name check after a
// file is read (spec/rules.md §3.1), the shapes the rule checks need, the
// rules of every file a schema loads, and the batch runner's files
// (Appendix A).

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

extension SchemaLoader {
    /// The shapes of the types of file `u`, for its rules.
    func ruleShapes(unit u: Int) -> RuleShapes {
        RuleShapes(
            instance: { d in .success(self.template(DefRef(unit: u, def: d))) },
            definition: { inst in self.definition(self.definitionOf[inst.index]) },
            decode: { d, v in
                let inst = self.template(DefRef(unit: u, def: d))
                let t = SchemaType(node: SchemaNode(.ref(inst)), name: inst.name, isStream: inst.stream, codecs: [:])
                do throws(HausError) {
                    _ = try t.run(v, limits: Limits(), encoding: false, path: [], rules: false)
                    return nil
                } catch {
                    return error
                }
            })
    }

    /// The instance of a definition without its parameters applied.
    func template(_ ref: DefRef) -> Instance { instances[byKey[templateKey(ref)]!] }

    /// Checks the rules of every file loaded (§8), keeps them compiled, and
    /// gives each instance the rules its values are checked with. One load
    /// cost (§7.8) counts the uses of every file, each once, and std/time's
    /// once, at the first file that imports it; a use that passes the budget
    /// in an imported file, std/uuid's included, is reported at the import.
    func compileRules() throws(HausError) {
        var timeCounted = false
        for (u, unit) in units.enumerated() {
            if !timeCounted, let imp = unit.file.imports.first(where: { $0.module == "std/time" }) {
                timeCounted = true
                loadCost = min(capAdd(loadCost, standardTimeCost), loadBudgetOfSchema + 1)
                if loadCost > loadBudgetOfSchema {
                    throw fail(
                        u, imp.pos, .ruleTooLarge,
                        "std/time brings the schema's patterns above a load cost of \(loadBudgetOfSchema) (spec/rules.md §7.8)"
                    )
                }
            }
            guard !unit.file.rules.isEmpty else { continue }
            var c = RuleCompiler(file: unit.file, shapes: ruleShapes(unit: u), runner: false, loadCost: loadCost)
            do throws(SchemaFailure) {
                unit.rules = try c.run()
            } catch {
                throw fail(u, error.pos, error.code, error.message)
            }
            loadCost = c.loadCost
        }
        wireTypeRules()
    }

    /// Gives each instance the rules of its type and of the types it is
    /// defined as (`type A = Pos`), outermost first.
    func wireTypeRules() {
        var own: [Int: TypeRule] = [:]
        for (u, unit) in units.enumerated() {
            guard let rules = unit.rules else { continue }
            for d in rules.types.keys {
                let inst = template(DefRef(unit: u, def: d))
                own[inst.index] = TypeRule(type: inst.id, rules: rules, def: d)
            }
        }
        guard !own.isEmpty else { return }
        for inst in instances {
            var chain: [TypeRule] = []
            var next: Instance? = inst
            var seen = Set<Int>()
            while let i = next, seen.insert(i.index).inserted {
                if let r = own[i.index] { chain.append(r) }
                if case .ref(let body) = i.body.kind { next = body } else { next = nil }
            }
            inst.typeRules = chain
        }
    }
}

// ── the batch runner ────────────────────────────────────────────

/// A rules file of a batch runner (spec/rules.md Appendix A), loaded: read
/// as a package's `schema.haus`, with its imports read for their syntax
/// only, and the rest of core §14 left out.
@_spi(RuleRunner)
public struct RuleBatchFile {
    let file: SchemaFile
    let rules: CompiledRules
    /// The loader of the file's types, or the core error that keeps them from resolving.
    let loader: Result<SchemaLoader, HausError>

    /// Loads a rules file: the code of the first error (§8.1), or the file.
    /// Errors of comments, whitespace and strings are `schema-syntax`
    /// (Appendix A allows it, and the suite expects it).
    public static func load(_ bytes: [UInt8]) throws(HausError) -> RuleBatchFile {
        if let bad = bytes.withUnsafeBufferPointer(firstInvalidUTF8) {
            throw HausError(.invalidUtf8, "invalid UTF-8 at byte \(bad)")
        }
        var p = SchemaParser(bytes)
        if bytes.starts(with: byteOrderMark) { p.pos = byteOrderMark.count }
        if p.hasPrefix("#haus", at: p.pos) {
            throw HausError(
                .versionDirective, "the file starts with a version directive: it needs a newer version of haus",
                position: bytes.withUnsafeBufferPointer { sourcePosition(of: p.pos, in: $0) })
        }
        let file: SchemaFile
        do throws(SchemaFailure) {
            file = try p.file()
            try checkRuleNames(file)
        } catch {
            // A number of the rule language over 1000 characters keeps its code (§3.2).
            throw HausError(error.code == .numberTooLong ? .numberTooLong : .schemaSyntax, error.message)
        }
        // The file's types, its imports left out (a runner resolves none).
        var plain = file
        plain.imports = []
        // For the rules' steps, a type whose shape names a type the file
        // doesn't define stands for any value: no error of core §14 at load.
        var shapesFile = plain
        let defined = Set(plain.types.map(\.name))
        for (d, def) in plain.types.enumerated() where !undefinedNames(def, defined: { defined.contains($0) }).isEmpty {
            shapesFile.types[d] = anyType(def)
        }
        func resolve(_ f: SchemaFile) -> Result<SchemaLoader, HausError> {
            Result { () throws(HausError) in
                let l = SchemaLoader(
                    options: HausSchema.Options(), sources: HausSources(bytes: bytes),
                    registry: try PackageRegistry(given: [], files: SchemaFiles(root: currentDirectory())))
                try l.load(parsed: f, text: bytes, path: nil, id: "", isPackage: false, origin: nil)
                try l.evaluateAll()
                return l
            }
        }
        // Types without a rule that don't resolve (`type R = R`) stand for any
        // value too: first one at a time, then all of them.
        var loader = resolve(shapesFile)
        if case .failure = loader {
            let unruled = shapesFile.types.indices.filter { shapesFile.types[$0].rule == nil }
            let tries =
                unruled.map { d -> SchemaFile in
                    var f = shapesFile
                    f.types[d] = anyType(f.types[d])
                    return f
                } + [unruled.reduce(into: shapesFile) { f, d in f.types[d] = anyType(f.types[d]) }]
            for f in tries {
                let attempt = resolve(f)
                if case .success = attempt {
                    loader = attempt
                    break
                }
            }
        }
        let shapes: RuleShapes
        switch loader {
        case .success(let l): shapes = l.ruleShapes(unit: 0)
        case .failure(let e):
            shapes = RuleShapes(instance: { _ in .failure(e) }, definition: { _ in nil }, decode: { _, _ in e })
        }
        var c = RuleCompiler(file: file, shapes: shapes, runner: true)
        let rules: CompiledRules
        do throws(SchemaFailure) {
            rules = try c.run()
        } catch {
            throw HausError(error.code, error.message)
        }
        // Decoding needs the file's types resolved, and core §14 kept (Appendix A).
        let decoder: Result<SchemaLoader, HausError> = resolve(plain).flatMap { l in
            do throws(SchemaFailure) {
                _ = try checkSchemaFile(plain)
            } catch {
                return .failure(HausError(error.code, error.message))
            }
            l.units[0].rules = rules
            l.wireTypeRules()
            return .success(l)
        }
        return RuleBatchFile(file: file, rules: rules, loader: decoder)
    }

    /// The definition of the type `name`, if the file has one.
    func definition(_ name: String) -> Int? { file.types.firstIndex { $0.name == name } }

    /// Whether the file defines the type `name`.
    public func hasType(_ name: String) -> Bool { definition(name) != nil }

    /// Checks the value `TYPE(s)` (a `TYPE HEX` line): nil if the rule
    /// accepts it, else the message.
    public func check(type: String, string s: String) -> String? {
        guard let d = definition(type) else { return "not a type of these rules" }
        do throws(RuleRejection) {
            try rules.checkString(d, tag: type, s)
            return nil
        } catch {
            return error.message
        }
    }

    /// Checks the value without payload whose tag is `s` with the tag clause
    /// of `type` (an `@TYPE HEX` line): nil if accepted, else the message.
    public func check(type: String, tag s: String) -> String? {
        guard let d = definition(type) else { return "not a type of these rules" }
        do throws(RuleRejection) {
            try rules.checkTag(d, s)
            return nil
        } catch {
            return error.message
        }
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
        guard let d = definition(type) else { return .rejected("not a type of these rules") }
        let l: SchemaLoader
        switch loader {
        case .success(let ok): l = ok
        case .failure(let e): return .error(e.code.rawValue)
        }
        let inst = l.template(SchemaLoader.DefRef(unit: 0, def: d))
        let t = SchemaType(node: SchemaNode(.ref(inst)), name: inst.name, isStream: inst.stream, codecs: [:])
        do throws(HausError) {
            _ = try t.decode(parse(text))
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

/// `def` standing for any value, its rule kept: for the steps of a runner's
/// rules, a type whose shape doesn't resolve (Appendix A).
func anyType(_ def: TypeDef) -> TypeDef {
    var any = TypeDef(
        name: def.name, params: def.params, type: TypeExpr(.name("Any"), pos: def.type.pos), pos: def.pos, attrs: [])
    any.rule = def.rule
    return any
}
