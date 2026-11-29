// Packages' rules, wired when a schema is compiled (spec/packages.md §4, §6,
// §7). A package's manifest says which of its types have a rule
// (`rules: { "Currency": "iso" }`); the rule of a type is checked on every
// value of it that is decoded, checked or encoded, on the value the schema
// decoded, before any codec. A compile fails with `missing-rule` for a
// reached type whose rule the program has no implementation of, unless it
// takes the package shape-only.

extension SchemaLoader {
    /// A type's rule, as its package's manifest gives it.
    struct RuleOf {
        let typeName: String
        let rule: String
        let package: FoundPackage
    }

    /// Checks the `rules` field of each package the schema reaches
    /// (`package-manifest`), gives every instance of a type with a rule the
    /// program's implementation, and fails with `missing-rule` for a type the
    /// application's files reach whose rule the program has no
    /// implementation of.
    func wireRules() throws(HausError) {
        let rules = try packageRules()
        var own: [Int: WiredRule] = [:]
        for inst in instances where inst.args.isEmpty {
            guard let r = rules[inst.id], !r.package.shapeOnly, let check = r.package.rules[r.typeName] else {
                continue
            }
            own[inst.index] = WiredRule(type: inst.id, name: r.rule, check: check)
        }
        if !own.isEmpty {
            for inst in instances {
                var chain: [WiredRule] = []
                var next: Instance? = inst
                while let i = next {
                    if let r = own[i.index] { chain.append(r) }
                    if case .ref(let body) = i.body.kind { next = body } else { next = nil }
                }
                inst.rules = chain
            }
        }
        let missing = reachedIDs().filter { id in
            guard let r = rules[id] else { return false }
            return !r.package.shapeOnly && r.package.rules[r.typeName] == nil
        }.sorted(by: precedes)
        // Every type without its rule, in one error: the program can supply them all at once.
        let list = missing.compactMap { id in rules[id].map { HausError.MissingRule(type: id, rule: $0.rule) } }
        if list.isEmpty { return }
        let each = list.map { m in
            "\(m.type) has the rule \(m.rule), and this program has no implementation of it: add the "
                + "package's rule (HausPackage.with(rule:for:)), or take the package shape-only (HausPackage.shapeOnly())"
        }
        throw HausError.missingRule(list, each.joined(separator: "; "))
    }

    /// The rules of the packages the schema reaches, by type id, with each
    /// package's `rules` field checked (spec/packages.md §4).
    func packageRules() throws(HausError) -> [String: RuleOf] {
        var rules: [String: RuleOf] = [:]
        for name in reached.keys.sorted(by: precedes) {
            let r = reached[name]!
            let p = r.package
            let bad = { (why: String) in
                HausError(.packageManifest, "the rules field of \(quoteFromFile(name)): \(why)")
            }
            let (entries, problem) = rulesField(p.manifestText)
            if let problem { throw bad(problem) }
            guard let u = byPath[CodePointKey(string: r.path)] else { continue }
            let unit = units[u]
            for e in entries {
                guard let rule = e.rule else {
                    throw bad("the rule of \(quoteFromFile(e.type)) is not a string (a type has one rule, its name)")
                }
                guard isRuleName(rule) else {
                    throw bad("\(quoteFromFile(rule)) is not a rule's name, [a-z][a-z0-9-]*")
                }
                guard let d = unit.own[e.type] else { throw bad("its schema defines no type \(quoteFromFile(e.type))") }
                guard unit.file.types[d].params.isEmpty else {
                    throw bad("\(quoteFromFile(e.type)) has parameters: a rule is for a type without them")
                }
                let inst = instances[byKey[templateKey(DefRef(unit: u, def: d))]!]
                if inst.stream {
                    throw bad(
                        "\(quoteFromFile(e.type)) is a Stream, no value of its own: give its items' type the rule")
                }
                if let documents = p.documents, !documents.contains(rule) {
                    throw bad(
                        "the rule \(quoteFromFile(rule)) has no rules/\(quoteFromFile(rule)).md, a regular file in the package's directory"
                    )
                }
                rules[inst.id] = RuleOf(typeName: e.type, rule: rule, package: p)
            }
        }
        return rules
    }

    /// The ids of the named types without parameters that the definitions
    /// of the application's own files (not packages') reach, directly or
    /// through other types (spec/packages.md §7).
    func reachedIDs() -> Set<String> {
        var ids = Set<String>()
        var stack: [SchemaNode] = []
        var seen = Set<ObjectIdentifier>()
        var seenInstances = Set<ObjectIdentifier>()
        func visit(_ inst: Instance) {
            guard seenInstances.insert(ObjectIdentifier(inst)).inserted else { return }
            if inst.args.isEmpty { ids.insert(inst.id) }
            stack.append(inst.body)
        }
        for (u, unit) in units.enumerated() where !unit.isPackage {
            for d in unit.file.types.indices {
                if let i = byKey[templateKey(DefRef(unit: u, def: d))] { visit(instances[i]) }
            }
        }
        // An explicit stack: types nest as deep as schema files allow, and instances form cycles.
        while let t = stack.popLast() {
            guard seen.insert(ObjectIdentifier(t)).inserted else { continue }
            switch t.kind {
            case .ref(let inst): visit(inst)
            case .array(let e), .map(let e), .maybe(let e), .secret(let e): stack.append(e)
            case .record(let shape): stack += shape.fields.map(\.type)
            case .variant(let shape):
                for c in shape.cases {
                    switch c.payload {
                    case .none: break
                    case .record(let r): stack += r.fields.map(\.type)
                    case .named(let n): stack.append(n)
                    case .positional(let items): stack += items
                    }
                }
            case .builtin, .time, .param: break
            }
        }
        return ids
    }

    /// Why a codec can't be set for an id (spec/packages.md §7), by id: the
    /// prelude's generic types, the schema's generic definitions and its
    /// `Stream` definitions.
    func noCodecIDs() -> [String: String] {
        var out: [String: String] = [:]
        for (name, n) in genericTypes {
            out["prelude#" + name] =
                "\(name) takes \(n) type parameter\(n == 1 ? "" : "s"): a codec is for a named type without parameters"
        }
        for (u, unit) in units.enumerated() {
            for (d, def) in unit.file.types.enumerated() {
                let ref = DefRef(unit: u, def: d)
                guard let i = byKey[templateKey(ref)] else { continue }
                let inst = instances[i]
                if !def.params.isEmpty {
                    out[inst.id] = "\(def.name) takes type parameters: a codec is for a named type without parameters"
                } else if inst.stream {
                    var item = "its items' type"
                    if case .ref(let body) = inst.body.kind { item = body.name }
                    out[inst.id] = "\(def.name) is a Stream: set the codec for \(item)"
                }
            }
        }
        return out
    }
}
