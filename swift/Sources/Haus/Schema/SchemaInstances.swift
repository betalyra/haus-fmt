// From the types as they are written (``SchemaGraph``) to the types of the
// schema: the instances of every definition, their members after spreads, and
// where names lead (spec §14, "The compiled schema").
//
// An instance has the nodes of its definition again, the arguments in place
// of the parameters, and pays for them before it is made. Its types refer to
// those of its arguments, and a member copied by a spread to the types it has
// where it is written: nothing else is copied. Two arguments are the same
// type when they are the same node: a type written in an argument is looked
// up among those there are, by the numbers of its parts.

/// How many Secrets may stand directly around one another (spec §14).
let maxSecrets = 4

/// What a type in an argument is, by the numbers of its parts: two that are
/// equal are one type.
private struct Term: Hashable {
    enum Kind: Hashable {
        /// A definition applied to arguments.
        case applied(Int32)
        case wrap(Wrapper)
        case result
        /// A record or variant, by its node: the place where it is written.
        case written(Int32)
    }

    let kind: Kind
    /// Its arguments, or what the parameters that occur in it stand for.
    let parts: [Int32]
}

/// Makes the types of a schema. Every definition pays for its entries before
/// anything is made, and every instance before it is.
struct TypeMaker {
    private typealias Node = SchemaGraph.Node

    private let g: SchemaGraph
    /// The types made: the instance of definition d is the d-th (for a
    /// generic one its template, of which only the errors matter); those of
    /// generic types come after.
    let types = SchemaTypes()
    /// What the standard modules cost, which doesn't count.
    private let standardCost = LoadCost(bytes: 0)
    /// By definition: the entries paid for, those of its instances included.
    private var paid: [Int]
    /// The definition of each instance.
    private(set) var definitionOf: [Int32] = []
    private var made: [Bool] = []
    private var terms: [Term: SchemaNode] = [:]
    private var applied: [Term: Instance] = [:]
    // The prelude's types without parameters and those of std/time, one of each.
    private var builtins: [Builtin: SchemaNode] = [:]
    private var times: [Int32: SchemaNode] = [:]
    private var maybes: [SchemaNode] = []
    /// By node: whether it stands in an argument of a definition, not below a
    /// record or variant there.
    private var inArgument: [Bool] = []
    /// For the records and variants that do, the parameters that occur in them.
    private var occurring: [Int32: [Int32]] = [:]
    /// By type in an argument: the Secrets directly around one another at its top.
    private var secretsAtTop: [Int32: Int32] = [:]
    /// By key or tag: the record or variant it was last seen in.
    private var seen: [Int32]
    private var shapes: Int32 = 0
    /// How many `.positional` payloads there are.
    private var payloads: Int32 = 0

    init(_ graph: SchemaGraph) throws(LoadFailure) {
        g = graph
        paid = Array(repeating: 0, count: graph.defs.count)
        seen = Array(repeating: 0, count: graph.names.list.count)
        for d in g.defs.indices { try pay(Int32(d), at: Int32(d), Int32(g.defs[d].source.pos)) }
        try findArguments()
        for (d, def) in g.defs.enumerated() {
            _ = addInstance(Int32(d), def.source.params.map { types.add(.param($0)) })
        }
        // Each after the types it spreads, whose members it copies.
        for d in g.order {
            try make(Int(d))
            if !g.defs[Int(d)].isGeneric { try lead(Int(d)) }
        }
        var i = g.defs.count
        while i < types.instances.count {
            try make(i)
            i += 1
        }
        for i in types.instances.indices { try lead(i) }
        markJSONNull(maybes, count: types.nodes.count)
        try warn()
    }

    /// Pays the entries of the definition `d`, used in the definition `at`.
    private mutating func pay(_ d: Int32, at: Int32, _ pos: Int32) throws(LoadFailure) {
        let def = g.defs[Int(d)]
        let cost = def.standard ? standardCost : g.cost
        cost.enter(def.source.name, type: d, before: satMul(entryCost, paid[Int(d)]))
        guard cost.pay(def.entries) else { throw g.fail(at, pos, .schemaTooLarge, cost.tooLarge) }
        paid[Int(d)] += def.entries
    }

    /// Finds the nodes in arguments, and what occurs in the records and
    /// variants among them.
    private mutating func findArguments() throws(LoadFailure) {
        inArgument = Array(repeating: false, count: g.nodes.count)
        // From the whole to its parts, which come before it.
        for n in g.nodes.indices.reversed() {
            let node = g.nodes[n]
            try g.step(2 * (1 + node.args.count) + node.members.count, node.def)  // here and below
            let passesOn =
                switch node.kind {
                case .named: true
                case .wrap, .result: inArgument[n]
                default: false
                }
            if passesOn { for i in node.args { inArgument[Int(g.arguments[Int(i)])] = true } }
        }
        // Where the nodes of each expression start: they are one run.
        var first = g.nodes.indices.map(Int32.init)
        var lastIn: [Int32: Int32] = [:]  // by parameter, the node it was last found in
        for n in g.nodes.indices {
            let node = g.nodes[n]
            for i in node.args { first[n] = min(first[n], first[Int(g.arguments[Int(i)])]) }
            for m in node.members {
                for i in g.members[Int(m)].args { first[n] = min(first[n], first[Int(g.arguments[Int(i)])]) }
            }
            guard inArgument[n], node.kind == .record || node.kind == .variant, g.defs[Int(node.def)].isGeneric else {
                continue
            }
            var occurs: [Int32] = []
            try g.step(n - Int(first[n]), node.def)
            for k in Int(first[n])..<n {
                if case .param(let p) = g.nodes[k].kind, lastIn[p] != Int32(n) {
                    lastIn[p] = Int32(n)
                    occurs.append(p)
                }
            }
            occurring[Int32(n)] = occurs
        }
    }

    /// Adds an instance of the definition `d`, whose body is made later.
    private mutating func addInstance(_ d: Int32, _ args: [SchemaNode]) -> Instance {
        let def = g.defs[Int(d)]
        definitionOf.append(d)
        made.append(false)
        return types.addInstance(name: def.source.name, id: def.id, args: args, stream: def.source.isStream)
    }

    /// The definition `d` applied to `args`: the instance there is, or a new
    /// one, whose entries are paid first.
    private mutating func apply(
        _ d: Int32, _ args: [SchemaNode], at: Int32, _ pos: Int32
    ) throws(LoadFailure) -> Instance {
        let term = Term(kind: .applied(d), parts: args.map(\.id))
        if let inst = applied[term] { return inst }
        try pay(d, at: at, pos)
        let inst = addInstance(d, args)
        applied[term] = inst
        return inst
    }

    /// Makes the body of the instance `i`: a type for each node of its
    /// definition, in order. The instances it applies are made later.
    private mutating func make(_ i: Int) throws(LoadFailure) {
        guard !made[i] else { return }
        made[i] = true
        let (d, inst) = (definitionOf[i], types.instances[i])
        let def = g.defs[Int(d)]
        let isTemplate = i < g.defs.count && def.isGeneric
        guard !def.nodes.isEmpty else { return }  // left out: it keeps its reference to itself
        try g.step(def.nodes.count, d)
        var body = Body(first: def.nodes.lowerBound)
        body.types.reserveCapacity(def.nodes.count)
        for n in def.nodes {
            let made = try type(n, d, inst, body, isTemplate: isTemplate)
            if !isTemplate { try countSecrets(n, d, inst, made) }
            body.types.append(made)
        }
        inst.body = body[def.root]
    }

    /// The types made for the nodes of a definition, from the node `first` on.
    private struct Body {
        let first: Int32
        var types: [SchemaNode] = []

        subscript(_ n: Int32) -> SchemaNode { types[Int(n - first)] }
    }

    /// The type of the node `n` of the definition `d` in the instance `inst`.
    private mutating func type(
        _ n: Int32, _ d: Int32, _ inst: Instance, _ body: Body, isTemplate: Bool
    ) throws(LoadFailure) -> SchemaNode {
        let node = g.nodes[Int(n)]
        let parts = node.args.map { body[g.arguments[Int($0)]] }
        // In an argument, equal types are one.
        let shared = inArgument[Int(n)] && !isTemplate
        switch node.kind {
        case .param(let p):
            return inst.args[Int(p)]
        case .builtin(let b):
            if let t = builtins[b] { return t }
            let t = types.add(.builtin(b))
            builtins[b] = t
            return t
        case .time(let i):
            if let t = times[i] { return t }
            let t = types.add(.time(timeTypes[Int(i)]))
            times[i] = t
            return t
        case .stream:
            return inst.reference
        case .named(let of):
            if !g.defs[Int(of)].isGeneric { return types.instances[Int(of)].reference }
            if isTemplate { return .unmade }  // nothing reads it
            return try apply(of, parts, at: d, node.pos).reference
        case .wrap(let wrapper):
            let term = Term(kind: .wrap(wrapper), parts: shared ? parts.map(\.id) : [])
            if shared, let t = terms[term] { return t }
            let t = types.add(wrapper.around(parts[0]))
            if wrapper == .maybe { maybes.append(t) }
            if shared { terms[term] = t }
            return t
        case .result:
            let term = Term(kind: .result, parts: shared ? parts.map(\.id) : [])
            if shared, let t = terms[term] { return t }
            let t = types.add(.variant(result(parts)))
            if shared { terms[term] = t }
            return t
        case .record, .variant:
            let term = Term(kind: .written(n), parts: shared ? (occurring[n] ?? []).map { inst.args[Int($0)].id } : [])
            if shared, let t = terms[term] { return t }
            let shape: SchemaNode.Kind =
                node.kind == .record ? .record(try record(n, d, body)) : .variant(try variant(n, d, body))
            let t = types.add(shape)
            if shared { terms[term] = t }
            return t
        }
    }

    /// Allows at most ``maxSecrets`` Secrets directly around one another,
    /// from the node `n`, whose type is `t`, through names and the argument
    /// that a parameter stands for.
    private mutating func countSecrets(_ n: Int32, _ d: Int32, _ inst: Instance, _ t: SchemaNode) throws(LoadFailure) {
        let end = g.secrets[Int(n)]
        var secrets = end.secrets
        if end.param >= 0 { secrets += secretsAtTop[inst.args[Int(end.param)].id] ?? 0 }
        if secrets > maxSecrets {
            throw g.fail(d, .typeTooDeep, "more than \(maxSecrets) Secrets directly around one another")
        }
        if secrets > 0 && inArgument[Int(n)] { secretsAtTop[t.id] = secrets }
    }

    /// `Result e a`: `closed < Err e | Ok a >`.
    private mutating func result(_ args: [SchemaNode]) -> VariantShape {
        let cases = zip(["Err", "Ok"], args).map { tag, arg in
            CaseType(tag: tag, name: -1, payload: .positional([arg]), payloadID: nextPayload(), deprecated: nil)
        }
        return VariantShape(open: false, cases: cases, names: nil)
    }

    private mutating func nextPayload() -> Int32 {
        payloads += 1
        return payloads - 1
    }

    /// Whether the key or tag is in the record or variant being made already.
    private mutating func isTwice(_ name: Int32) -> Bool {
        let before = seen[Int(name)]
        seen[Int(name)] = shapes
        return before == shapes
    }

    private func deprecation(_ m: SchemaGraph.Member) -> Deprecation? {
        m.deprecated >= 0 ? g.deprecations[Int(m.deprecated)] : nil
    }

    /// The record at the node `n`, its spreads copied in. A key that is there
    /// twice, also one copied in, is an error.
    private mutating func record(_ n: Int32, _ d: Int32, _ body: Body) throws(LoadFailure) -> RecordShape {
        shapes += 1
        var fields: [FieldType] = []
        let made = g.shapes[Int(n)]
        try g.step(made.members, d)
        fields.reserveCapacity(made.members)
        for i in made.own {
            let m = g.members[Int(i)]
            let from = fields.count
            switch m.kind {
            case .spread(let of):
                // Made already: it comes before in the order.
                if case .record(let shape) = types.instances[Int(of)].resolved.kind { fields += shape.fields }
            case .field(let optional):
                fields.append(
                    FieldType(
                        key: g.names.list[Int(m.name)], name: m.name, optional: optional,
                        type: body[g.arguments[Int(m.args.lowerBound)]], deprecated: deprecation(m)))
            case .tag:
                break
            }
            for k in from..<fields.count where isTwice(fields[k].name) {
                throw g.fail(d, m.pos, .duplicateField, "duplicate field \(quoteKey(fields[k].key))")
            }
        }
        return RecordShape(closed: g.nodes[Int(n)].closed, fields: fields, names: g.names)
    }

    /// The variant at the node `n`, its spreads copied in.
    private mutating func variant(_ n: Int32, _ d: Int32, _ body: Body) throws(LoadFailure) -> VariantShape {
        shapes += 1
        var cases: [CaseType] = []
        let made = g.shapes[Int(n)]
        try g.step(made.members, d)
        cases.reserveCapacity(made.members)
        for i in made.own {
            let m = g.members[Int(i)]
            let from = cases.count
            switch m.kind {
            case .spread(let of):
                if case .variant(let shape) = types.instances[Int(of)].resolved.kind { cases += shape.cases }
            case .tag:
                let (takes, id) = payload(m, body)
                cases.append(
                    CaseType(
                        tag: g.names.list[Int(m.name)], name: m.name, payload: takes, payloadID: id,
                        deprecated: deprecation(m)))
            case .field:
                break
            }
            for k in from..<cases.count where isTwice(cases[k].name) {
                throw g.fail(d, m.pos, .duplicateTag, "duplicate tag \(quoteForMessage(cases[k].tag))")
            }
        }
        return VariantShape(open: !g.nodes[Int(n)].closed, cases: cases, names: g.names)
    }

    /// What a case takes, and its number.
    private mutating func payload(_ m: SchemaGraph.Member, _ body: Body) -> (Payload, Int32) {
        if m.args.isEmpty { return (.none, -1) }
        if let arg = g.oneArgument(m) {
            let record = body[arg]
            if g.nodes[Int(arg)].kind == .record, case .record(let shape) = record.kind {
                return (.record(shape), record.id)
            }
            if g.isRecord(arg) { return (.named(record), record.id) }
        }
        return (.positional(m.args.map { body[g.arguments[Int($0)]] }), nextPayload())
    }

    /// Finds where the names of the instance `i` lead: each hop taken once,
    /// whatever chains it is in, and an instance on the way made if it isn't yet.
    private mutating func lead(_ i: Int) throws(LoadFailure) {
        var way: [Instance] = []
        var at = types.instances[i]
        while !at.isResolved {
            try make(at.index)
            way.append(at)
            guard case .ref(let next) = at.body.kind, next !== at else { break }
            at = next
        }
        try g.step(1 + way.count, definitionOf[i])
        for inst in way { inst.lead(to: at.last) }
    }

    // ── what to point out ───────────────────────────────────────

    /// Finds what to point out in the files once their types are made (spec
    /// §14, §16.3): a standard module's files are haus's own.
    private func warn() throws(LoadFailure) {
        for (u, unit) in g.units.enumerated() where !unit.isStandard {
            for a in unit.file.unknown {
                g.notices.add(u, a.pos, .unknownAttribute) {
                    "unknown attribute @\(quoteForMessage(a.name)): this version of haus ignores it"
                }
            }
        }
        for d in g.defs.indices where !g.defs[d].standard {
            let unit = g.defs[d].unit
            for n in g.defs[d].nodes {
                try g.step(1 + g.nodes[Int(n)].members.count, Int32(d))
                for i in g.nodes[Int(n)].members {
                    let m = g.members[Int(i)]
                    if case .spread(let of) = m.kind {
                        // A type with a rule, also through an alias of it.
                        let head = g.nodes[Int(g.ends[Int(g.defs[Int(of)].root)].node)].def
                        guard g.defs[Int(head)].source.rule != nil else { continue }
                        g.notices.add(unit, Int(m.pos), .spreadDropsRule) {
                            "the rule of \(g.name(head)) doesn't apply to the tags copied here: to keep it, use the "
                                + "type in a payload"
                        }
                    } else if let arg = g.oneArgument(m), g.isRecord(arg) {
                        let reserved = g.shapes[Int(g.ends[Int(arg)].node)].reserved
                        guard reserved >= 0 else { continue }
                        g.notices.add(unit, Int(m.pos), .noJsonForm) {
                            "\(quoteForMessage(g.names.list[Int(m.name)])) has a field named "
                                + "\(g.names.list[Int(reserved)]), so it has no schema-based JSON form"
                        }
                    }
                }
            }
        }
        for d in try uninhabited() where !g.defs[Int(d)].standard {
            let def = g.defs[Int(d)]
            g.notices.add(def.unit, def.source.pos, .uninhabitedType) {
                "no finite value has the type \(g.name(d)): each holds another one of it"
            }
        }
    }

    // ── types without a value ───────────────────────────────────

    /// The definitions without a value that lead back to themselves (spec
    /// §14, "Types without a value"), looked at in the definitions without
    /// parameters and the instances, each once. It also marks the types that
    /// have a Secret below them, since it goes from each to its parts.
    ///
    /// A least fixed point: each type waits for as many others as it needs a
    /// value of, and has one when the last of them does. A payload that
    /// spreads copied is looked at once.
    private func uninhabited() throws(LoadFailure) -> [Int32] {
        var walk = ValueWalk(types: types.nodes.count, payloads: Int(payloads))
        let looked = types.instances.filter { $0.index >= g.defs.count || !g.defs[$0.index].isGeneric }
        for inst in looked { _ = walk.vertex(of: inst.body) }
        while let v = walk.pending.popLast() {
            walk.look(at: v, types.nodes)
            try g.step(3 * (1 + walk.leads[Int(v)].count), 0)  // here and in the passes below
        }
        walk.markSecrets()
        let has = walk.withValue()
        let empty = looked.filter { !has[Int(walk.vertex(of: $0.body))] }
        guard !empty.isEmpty else { return [] }
        let component = components(walk.leads)
        var size = [Int32](repeating: 0, count: walk.leads.count)
        for c in component { size[Int(c)] += 1 }
        var told = Set<Int32>()
        return empty.compactMap { inst in
            let v = walk.vertex(of: inst.body)
            let back = size[Int(component[Int(v)])] > 1 || walk.leads[Int(v)].contains(v)
            let d = definitionOf[inst.index]
            return back && told.insert(d).inserted ? d : nil
        }
    }
}

/// The search for the types without a value: a vertex for each type and each
/// `.positional` payload.
private struct ValueWalk {
    /// By vertex: its type; nil for a payload.
    private var types: [SchemaNode?] = []
    /// How many others it needs a value of.
    private var waits: [Int32] = []
    /// Those that wait for it.
    private var waiting: [[Int32]] = []
    /// Its parts.
    private(set) var leads: [[Int32]] = []
    /// Those that have a value.
    private var have: [Int32] = []
    /// Those to look at.
    var pending: [Int32] = []
    private var ofType: [Int32]
    private var ofPayload: [Int32]

    init(types: Int, payloads: Int) {
        ofType = Array(repeating: -1, count: types)
        ofPayload = Array(repeating: -1, count: payloads)
    }

    private mutating func add(_ type: SchemaNode?) -> Int32 {
        types.append(type)
        waits.append(0)
        waiting.append([])
        leads.append([])
        return Int32(types.count - 1)
    }

    mutating func vertex(of type: SchemaNode) -> Int32 {
        let known = ofType[Int(type.id)]
        guard known < 0 else { return known }
        let v = add(type)
        ofType[Int(type.id)] = v
        pending.append(v)
        return v
    }

    /// Notes that `v` has no value unless `w` has one.
    private mutating func need(_ v: Int32, _ w: Int32) {
        waits[Int(v)] += 1
        waiting[Int(w)].append(v)
        leads[Int(v)].append(w)
    }

    /// Looks at the parts of the type `v`; `nodes` are the schema's types.
    mutating func look(at v: Int32, _ nodes: [SchemaNode]) {
        guard let type = types[Int(v)] else { return }
        switch type.kind {
        case .ref(let inst): need(v, vertex(of: inst.body))
        case .secret(let item): need(v, vertex(of: item))
        case .array(let item), .map(let item), .maybe(let item): leads[Int(v)].append(vertex(of: item))
        case .record(let shape):
            for f in shape.fields {
                let w = vertex(of: f.type)
                if f.optional { leads[Int(v)].append(w) } else { need(v, w) }
            }
        case .variant(let shape):
            var hasPlain = shape.open  // some case needs no value of another type
            for c in shape.cases {
                guard let w = payload(of: c, nodes) else {
                    hasPlain = true
                    continue
                }
                waiting[Int(w)].append(v)
                leads[Int(v)].append(w)
            }
            waits[Int(v)] = 1  // a value of any case
            if hasPlain { have.append(v) }
            return
        case .builtin, .time, .param: break
        }
        if waits[Int(v)] == 0 { have.append(v) }
    }

    /// The vertex of a case's payload; nil if it has none.
    private mutating func payload(of c: CaseType, _ nodes: [SchemaNode]) -> Int32? {
        switch c.payload {
        case .none: return nil
        case .record, .named: return vertex(of: nodes[Int(c.payloadID)])
        case .positional(let items):
            let known = ofPayload[Int(c.payloadID)]
            guard known < 0 else { return known }
            let v = add(nil)
            ofPayload[Int(c.payloadID)] = v
            for item in items { need(v, vertex(of: item)) }
            return v
        }
    }

    /// Whether each vertex has a value.
    mutating func withValue() -> [Bool] {
        var has = [Bool](repeating: false, count: types.count)
        while let v = have.popLast() {
            guard !has[Int(v)] else { continue }
            has[Int(v)] = true
            for w in waiting[Int(v)] {
                waits[Int(w)] -= 1
                if waits[Int(w)] == 0 { have.append(w) }
            }
        }
        return has
    }

    /// Marks the types with a Secret below them, going up from each Secret.
    func markSecrets() {
        var up = types.indices.filter { if case .secret? = types[$0]?.kind { true } else { false } }
        guard !up.isEmpty else { return }
        var above = [[Int32]](repeating: [], count: types.count)
        for (v, parts) in leads.enumerated() {
            for w in parts { above[Int(w)].append(Int32(v)) }
        }
        var marked = [Bool](repeating: false, count: types.count)
        while let v = up.popLast() {
            guard !marked[v] else { continue }
            marked[v] = true
            types[v]?.isMarkedSecret = true
            up += above[v].map(Int.init)
        }
    }
}
