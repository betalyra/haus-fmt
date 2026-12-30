// The types of a schema's files as they are written (spec §14, "The compiled
// schema"): each type expression a node, and what follows from the nodes
// alone, before any instance is made: where names lead, recursion that
// consumes no input (§9.9) or grows (§9.10), types that spread themselves,
// and the entries of each definition.
//
// The nodes of all files are in one list, each after those inside it, so the
// nodes of a definition are one run of it. A written type nests at most 128
// levels deep, and only that is read by recursion: references between
// definitions are followed with lists, each once (§14, "The work of loading").

/// A mistake at an offset of one of a schema's files.
struct LoadFailure: Error {
    let unit: Int
    let pos: Int
    let code: HausError.Code
    let message: String
    /// The type definition it is about, if a graph found it.
    var def: Int32?
}

/// The prelude's types that hold values of one other type.
enum Wrapper: Int32 {
    case array, map, maybe, secret

    init?(_ name: String) {
        switch name {
        case "Array": self = .array
        case "Map": self = .map
        case "Maybe": self = .maybe
        case "Secret": self = .secret
        default: return nil
        }
    }

    func around(_ item: SchemaNode) -> SchemaNode.Kind {
        switch self {
        case .array: .array(item)
        case .map: .map(item)
        case .maybe: .maybe(item)
        case .secret: .secret(item)
        }
    }
}

/// The types of a schema's files.
final class SchemaGraph {
    typealias Unit = SchemaLoader.Unit

    /// A type expression.
    struct Node {
        enum Kind: Equatable {
            /// A prelude type without parameters.
            case builtin(Builtin)
            /// A type of std/time, by its place in ``timeTypes``.
            case time(Int32)
            /// A parameter of the definition, by its place.
            case param(Int32)
            case wrap(Wrapper)
            case result
            /// A definition applied to the arguments.
            case named(Int32)
            case record
            case variant
            /// `Stream`, the whole type of a definition: nothing refers to it.
            case stream
        }

        let kind: Kind
        /// The definition it is in.
        let def: Int32
        let pos: Int32
        var closed = false
        /// Its arguments, among ``arguments``.
        var args: Range<Int32> = 0..<0
        /// Its fields, cases and spreads, among ``members``.
        var members: Range<Int32> = 0..<0
    }

    /// A field, a case or a spread of a record or variant, as written.
    struct Member {
        enum Kind: Equatable {
            case field(optional: Bool)
            case tag
            /// A spread of the definition.
            case spread(Int32)
        }

        let kind: Kind
        /// The number of the field's key or the case's tag.
        var name: Int32 = -1
        /// The field's type or the case's payload, among ``arguments``.
        var args: Range<Int32> = 0..<0
        /// What its `@deprecated` says, among ``deprecations``; -1 without one.
        var deprecated: Int32 = -1
        let pos: Int32
    }

    /// A type definition.
    struct Definition {
        let unit: Int
        /// Its place in its file.
        let place: Int
        let source: TypeDef
        let id: String
        /// Whether it is of a standard module: it adds nothing to the load
        /// cost, and can't be spread.
        let standard: Bool
        var nodes: Range<Int32> = 0..<0
        /// The node of its type; of a `Stream`, of an item.
        var root: Int32 = -1
        /// Its nodes, and the members of its records and variants after their spreads.
        var entries = 0

        var isGeneric: Bool { !source.params.isEmpty }
    }

    /// Where the names from a node lead: a node that is no name, or a
    /// parameter of the definition the node is in, with the Secrets passed on
    /// the way.
    struct End {
        var node: Int32
        var param: Int32 = -1
        var secrets: Int32 = 0
    }

    /// What a record or variant has after its spreads.
    struct Shape {
        var members = 0
        /// Its fields, cases and spreads, among ``SchemaGraph/members``, but
        /// for spreads that copy nothing: no instance looks at those again.
        var own: Range<Int32> = 0..<0
        /// Its first field that schema-based JSON has another use for (spec §16.3).
        var reserved: Int32 = -1
    }

    /// The definitions of the first file that the batch format of
    /// test-suite/rules/formats.md, Appendix A leaves out or takes for `Any`, by their places.
    struct Unresolved {
        var out = Set<Int>()
        var any = Set<Int>()
    }

    let units: [Unit]
    let leave: Unresolved
    let cost: LoadCost
    let names = SchemaNames()
    /// The number of the first definition of each file.
    private(set) var firstOf: [Int] = []
    private(set) var defs: [Definition] = []
    private(set) var nodes: [Node] = []
    private(set) var members: [Member] = []
    private(set) var arguments: [Int32] = []
    private(set) var deprecations: [Deprecation] = []
    /// Where the names from each node lead.
    private(set) var ends: [End] = []
    /// The same through Secrets, which are counted.
    private(set) var secrets: [End] = []
    /// By record and variant node.
    private(set) var shapes: [Shape] = []
    /// The definitions, each after those it spreads and those its names stand for.
    private(set) var order: [Int32] = []
    var notices = Notices()

    /// Reads the types of the files, with every rule of spec §14 that needs
    /// no instance checked.
    init(_ units: [Unit], leaving leave: Unresolved = Unresolved(), _ cost: LoadCost) throws(LoadFailure) {
        self.units = units
        self.leave = leave
        self.cost = cost
        for (u, unit) in units.enumerated() {
            firstOf.append(defs.count)
            for (place, source) in unit.file.types.enumerated() {
                defs.append(
                    Definition(
                        unit: u, place: place, source: source, id: unit.id + "#" + source.name,
                        standard: unit.isStandard))
            }
        }
        for d in defs.indices { try read(Int32(d)) }
        secrets = try follow(throughSecrets: true)
        ends = try follow(throughSecrets: false)
        try checkGrowth()
        order = try spreadOrder()
        try countMembers()
    }

    func fail(_ d: Int32, _ pos: Int32, _ code: HausError.Code, _ message: String) -> LoadFailure {
        LoadFailure(unit: defs[Int(d)].unit, pos: Int(pos), code: code, message: message, def: d)
    }

    /// A mistake about a definition as a whole.
    func fail(_ d: Int32, _ code: HausError.Code, _ message: String) -> LoadFailure {
        fail(d, Int32(defs[Int(d)].source.pos), code, message)
    }

    /// Counts turns of the loops that make the types, at the definition `d`.
    func step(_ turns: Int, _ d: Int32) throws(LoadFailure) {
        guard cost.step(turns) else { throw fail(d, .stepBudget, tooManySteps) }
    }

    func name(_ d: Int32) -> String { quoteForMessage(defs[Int(d)].source.name) }

    // ── reading ─────────────────────────────────────────────────

    /// Makes the nodes of a definition.
    private func read(_ d: Int32) throws(LoadFailure) {
        let (unit, place, source) = (defs[Int(d)].unit, defs[Int(d)].place, defs[Int(d)].source)
        let first = Int32(nodes.count)
        defs[Int(d)].nodes = first..<first
        if unit == 0 && leave.out.contains(place) { return }
        let root: Int32
        if unit == 0 && leave.any.contains(place) {
            root = add(Node(kind: .builtin(.any), def: d, pos: Int32(source.pos)))
        } else {
            let params = Dictionary(zip(source.params, Int32(0)...), uniquingKeysWith: { a, _ in a })
            let reader = Reader(graph: self, def: d, unit: units[unit], params: params)
            if source.isStream {
                try reader.checkArity(source.type, 1)
                root = try reader.type(source.type.args[0])
                _ = add(Node(kind: .stream, def: d, pos: Int32(source.type.pos)))
            } else {
                root = try reader.type(source.type)
            }
        }
        defs[Int(d)].root = root
        defs[Int(d)].nodes = first..<Int32(nodes.count)
        try step(nodes.count - Int(first), d)
    }

    private func add(_ node: Node) -> Int32 {
        nodes.append(node)
        return Int32(nodes.count - 1)
    }

    private func add(arguments list: [Int32]) -> Range<Int32> {
        let first = Int32(arguments.count)
        arguments += list
        return first..<Int32(arguments.count)
    }

    /// Makes the nodes of the type expressions of a definition. Its functions
    /// recurse once per level of nesting, so what they do besides is in
    /// functions of their own.
    private struct Reader {
        let graph: SchemaGraph
        let def: Int32
        let unit: Unit
        let params: [String: Int32]

        /// The node of a type expression, after those inside it.
        func type(_ t: TypeExpr) throws(LoadFailure) -> Int32 {
            if let n = try leaf(t) { return n }
            switch t.form {
            case .record:
                var own: [Member] = []
                for f in t.fields { own.append(field(f, try type(f.type))) }
                return try shape(t, own)
            case .variant:
                var own: [Member] = []
                for c in t.cases {
                    var args: [Int32] = []
                    for p in c.payload { args.append(try type(p)) }
                    own.append(tagged(c, args))
                }
                return try shape(t, own)
            case .name, .param:
                let kind = try applied(t)
                var args: [Int32] = []
                for a in t.args { args.append(try type(a)) }
                return node(t, kind, args)
            }
        }

        func fail(_ pos: Int, _ code: HausError.Code, _ message: String) -> LoadFailure {
            graph.fail(def, Int32(pos), code, message)
        }

        @inline(never)
        private func field(_ f: FieldDef, _ type: Int32) -> Member {
            Member(
                kind: .field(optional: f.optional), name: graph.names.add(f.key),
                args: graph.add(arguments: [type]), deprecated: note(f.deprecated), pos: Int32(f.pos))
        }

        @inline(never)
        private func tagged(_ c: CaseDef, _ args: [Int32]) -> Member {
            Member(
                kind: .tag, name: graph.names.add(c.tag), args: graph.add(arguments: args),
                deprecated: note(c.deprecated), pos: Int32(c.pos))
        }

        private func note(_ deprecated: Deprecation?) -> Int32 {
            guard let deprecated else { return -1 }
            graph.deprecations.append(deprecated)
            return Int32(graph.deprecations.count - 1)
        }

        @inline(never)
        private func node(_ t: TypeExpr, _ kind: Node.Kind, _ args: [Int32]) -> Int32 {
            graph.add(Node(kind: kind, def: def, pos: Int32(t.pos), args: graph.add(arguments: args)))
        }

        /// The node of a record or variant, its spreads at their places among
        /// its own members.
        @inline(never)
        private func shape(_ t: TypeExpr, _ own: [Member]) throws(LoadFailure) -> Int32 {
            let first = Int32(graph.members.count)
            let isRecord = t.form == .record
            var next = 0
            for s in t.spreads {  // in source order, so their places don't go back
                graph.members += own[next..<s.at]
                next = s.at
                let of = try spread(s, isRecord ? "record" : "variant")
                graph.members.append(Member(kind: .spread(of), pos: Int32(s.pos)))
            }
            graph.members += own[next...]
            return graph.add(
                Node(
                    kind: isRecord ? .record : .variant, def: def, pos: Int32(t.pos), closed: t.closed,
                    members: first..<Int32(graph.members.count)))
        }

        /// The definition that a spread names.
        private func spread(_ s: SpreadDef, _ want: String) throws(LoadFailure) -> Int32 {
            guard let d = find(s.name) else {
                if unit.std[s.name] != nil || preludeTypes[s.name] != nil {
                    throw fail(s.pos, .invalidSpread, "\(s.name) is not a \(want), so it can't be spread here")
                }
                throw fail(s.pos, .unknownType, unknownTypeMessage(s.name))
            }
            let of = graph.defs[Int(d)]
            if of.standard {
                throw fail(
                    s.pos, .invalidSpread, "\(s.name) is a type of a standard module, which can't be spread")
            }
            if of.isGeneric {
                throw fail(
                    s.pos, .invalidSpread, "\(s.name) has parameters; only a type without parameters can be spread")
            }
            if of.source.isStream { throw fail(s.pos, .invalidSpread, "\(s.name) is a Stream and can't be spread") }
            used(d, s.pos)
            return d
        }

        /// The definition that `name` stands for in the file.
        private func find(_ name: String) -> Int32? {
            guard let at = unit.scope[name], !(at.unit == 0 && graph.leave.out.contains(at.def)) else { return nil }
            return Int32(graph.firstOf[at.unit] + at.def)
        }

        @inline(never)
        func checkArity(_ t: TypeExpr, _ n: Int) throws(LoadFailure) {
            guard t.args.count != n else { return }
            throw fail(
                t.pos, .wrongArity,
                "\(quoteForMessage(t.name ?? "")) takes \(n) argument(s), found \(t.args.count)")
        }

        /// The node of a type with nothing inside it; nil for one that has.
        @inline(never)
        private func leaf(_ t: TypeExpr) throws(LoadFailure) -> Int32? {
            switch t.form {
            case .record, .variant: return nil
            case .param(let name):
                guard let p = params[name] else {
                    throw fail(t.pos, .unknownParameter, "unknown type parameter \(name)")
                }
                return node(t, .param(p), [])
            case .name(let name):
                return t.args.isEmpty ? node(t, try kind(t, name), []) : nil
            }
        }

        /// What an application applies.
        @inline(never)
        private func applied(_ t: TypeExpr) throws(LoadFailure) -> Node.Kind {
            guard case .name(let name) = t.form else { return .builtin(.any) }  // leaf reads a parameter
            return try kind(t, name)
        }

        /// What a name stands for, with the number of its arguments checked.
        private func kind(_ t: TypeExpr, _ name: String) throws(LoadFailure) -> Node.Kind {
            if let n = genericTypes[name] {
                // Arity first, then where it is: `{ e: Stream }` is wrong-arity.
                try checkArity(t, n)
                if name == "Stream" {
                    throw fail(t.pos, .misplacedStream, "Stream is only allowed as the whole type of a definition")
                }
                return Wrapper(name).map { .wrap($0) } ?? .result
            }
            if let d = find(name) {
                let of = graph.defs[Int(d)].source
                try checkArity(t, of.params.count)
                if of.isStream {
                    throw fail(
                        t.pos, .misplacedStream,
                        "\(quoteForMessage(name)) is a Stream; a stream can only be the whole file, not part of a type")
                }
                used(d, t.pos)
                return .named(d)
            }
            let kind: Node.Kind
            if unit.std[name] != nil, let i = timeTypes.firstIndex(of: name) {
                kind = .time(Int32(i))
            } else if let b = Builtin(rawValue: name) {
                kind = .builtin(b)
            } else {
                throw fail(t.pos, .unknownType, unknownTypeMessage(name))
            }
            try checkArity(t, 0)
            return kind
        }

        /// Warns about a use of a deprecated definition, outside deprecated
        /// types (spec §14).
        private func used(_ d: Int32, _ pos: Int) {
            guard let deprecated = graph.defs[Int(d)].source.deprecated else { return }
            let user = graph.defs[Int(def)]
            guard !user.standard, user.source.deprecated == nil else { return }
            graph.notices.add(user.unit, pos, .deprecated) {
                graph.name(d) + " is deprecated" + (deprecated.why.isEmpty ? "" : ": " + deprecated.why)
            }
        }
    }

    // ── where names lead ────────────────────────────────────────

    /// Finds the end of the names from each node. A name's is that of its
    /// definition's type or, where that is a parameter, that of the argument
    /// given for it. A node that leads back to itself is recursion that
    /// consumes no input (§9.9): `type Q a = Q a`, used or not. Each node is
    /// looked at once, whatever chain it is in.
    private func follow(throughSecrets: Bool) throws(LoadFailure) -> [End] {
        enum State { case new, busy, done }
        let most = Int32(maxSecrets + 1)
        var out = nodes.indices.map { End(node: Int32($0)) }
        var state = [State](repeating: .new, count: nodes.count)
        var stack: [Int32] = []
        for start in nodes.indices where state[start] == .new {
            stack.append(Int32(start))
            state[start] = .busy
            while let n = stack.last {
                let node = nodes[Int(n)]
                try step(1, node.def)
                var end = End(node: n)
                var needed: Int32?  // the node it needs first
                switch node.kind {
                case .param(let p):
                    end.param = p
                case .named(let d):
                    let root = defs[Int(d)].root
                    guard state[Int(root)] == .done else {
                        needed = root
                        break
                    }
                    end = out[Int(root)]
                    guard end.param >= 0 else { break }
                    let arg = arguments[Int(node.args.lowerBound + end.param)]
                    guard state[Int(arg)] == .done else {
                        needed = arg
                        break
                    }
                    let passed = end.secrets
                    end = out[Int(arg)]
                    end.secrets += passed
                case .wrap(.secret) where throughSecrets:
                    let item = arguments[Int(node.args.lowerBound)]
                    guard state[Int(item)] == .done else {
                        needed = item
                        break
                    }
                    end = out[Int(item)]
                    end.secrets += 1
                default:
                    break
                }
                guard let needed else {
                    end.secrets = min(end.secrets, most)
                    out[Int(n)] = end
                    state[Int(n)] = .done
                    stack.removeLast()
                    continue
                }
                if state[Int(needed)] == .busy {
                    let d = nodes[Int(needed)].def
                    throw fail(
                        d, .unguardedRecursion,
                        "type \(name(d)) refers to itself without a record, array or variant in between")
                }
                state[Int(needed)] = .busy
                stack.append(needed)
            }
        }
        return out
    }

    /// Whether `n`, the one argument of a case, makes it a record case (spec
    /// §15), decided where it is written: names are followed to what they
    /// stand for, and a parameter of the definition is no record.
    func isRecord(_ n: Int32) -> Bool {
        let end = ends[Int(n)]
        return end.param < 0 && nodes[Int(end.node)].kind == .record
    }

    /// The one argument of a member, if it is a case that has one.
    func oneArgument(_ m: Member) -> Int32? {
        m.kind == .tag && m.args.count == 1 ? arguments[Int(m.args.lowerBound)] : nil
    }

    // ── the order, and what spreads copy ────────────────────────

    /// The definitions, each after those it spreads and those its names stand
    /// for. One that spreads itself, at any depth and through any names, is
    /// `spread-cycle`.
    private func spreadOrder() throws(LoadFailure) -> [Int32] {
        var edges = [[Int32]](repeating: [], count: defs.count)
        for d in defs.indices where !defs[d].nodes.isEmpty {
            for n in defs[d].nodes {
                try step(1 + nodes[Int(n)].members.count, Int32(d))
                for m in nodes[Int(n)].members {
                    if case .spread(let of) = members[Int(m)].kind { edges[d].append(of) }
                }
            }
            // The names it stands for: that of its type, then those of the
            // argument that one passes through.
            var n = defs[d].root
            while case .named(let of) = nodes[Int(n)].kind {
                edges[d].append(of)
                let p = ends[Int(defs[Int(of)].root)].param
                guard p >= 0 else { break }
                n = arguments[Int(nodes[Int(n)].args.lowerBound + p)]
            }
        }
        if !defs.isEmpty { try step(edges.reduce(edges.count) { $0 + $1.count }, 0) }
        let component = components(edges)
        var size = [Int32](repeating: 0, count: defs.count)
        for c in component { size[Int(c)] += 1 }
        var order = [Int32](repeating: 0, count: defs.count)
        for (d, c) in component.enumerated() {
            if size[Int(c)] > 1 || edges[d].contains(Int32(d)) {
                throw fail(
                    Int32(d), .spreadCycle, "type \(name(Int32(d))) spreads itself (directly or through another type)")
            }
            order[Int(c)] = Int32(d)
        }
        return order
    }

    private func range(_ r: Range<Int32>) -> Range<Int> { Int(r.lowerBound)..<Int(r.upperBound) }

    /// Counts the members of each record and variant after its spreads, and
    /// the entries of each definition.
    private func countMembers() throws(LoadFailure) {
        shapes = [Shape](repeating: Shape(), count: nodes.count)
        for d in order {
            var entries = defs[Int(d)].nodes.count
            for n in defs[Int(d)].nodes where !nodes[Int(n)].members.isEmpty {
                let node = nodes[Int(n)]
                try step(1 + node.members.count, d)
                var shape = Shape()
                var own: [Member] = []
                var idle: [Member] = []  // spreads that copy nothing
                for i in node.members {
                    let m = members[Int(i)]
                    var reserved: Int32 = -1
                    switch m.kind {
                    case .spread(let of):
                        let end = ends[Int(defs[Int(of)].root)].node
                        guard nodes[Int(end)].kind == node.kind, !defs[Int(nodes[Int(end)].def)].standard else {
                            throw fail(
                                d, m.pos, .invalidSpread,
                                "\(name(of)) is not a \(node.kind == .record ? "record" : "variant"), so it can't be "
                                    + "spread here")
                        }
                        shape.members = satAdd(shape.members, shapes[Int(end)].members)
                        reserved = shapes[Int(end)].reserved
                        if shapes[Int(end)].members == 0 {
                            idle.append(m)
                            continue
                        }
                    case .field:
                        shape.members = satAdd(shape.members, 1)
                        if SchemaNames.reserved.contains(m.name) { reserved = m.name }
                    case .tag:
                        shape.members = satAdd(shape.members, 1)
                    }
                    own.append(m)
                    if shape.reserved < 0 { shape.reserved = reserved }
                }
                shape.own = node.members.lowerBound..<(node.members.lowerBound + Int32(own.count))
                if !idle.isEmpty { members.replaceSubrange(range(node.members), with: own + idle) }
                shapes[Int(n)] = shape
                entries = satAdd(entries, shape.members)
            }
            defs[Int(d)].entries = entries
        }
    }
}
