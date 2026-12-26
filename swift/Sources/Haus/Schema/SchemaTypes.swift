// Resolved types: what a schema means once its names are looked up, its
// imports loaded and its generic types applied (spec §14, §15). Named types
// are instances, shared by every use; a reference to one is a node of kind
// `.ref`, which decoding follows to the instance's resolved body in one step.
//
// The nodes are classes: types refer to themselves through instances, and
// what the loader decides about a node (`jsonNull`) is kept on it. They are
// only changed while the schema loads, and immutable after. ``SchemaTypes``
// owns them all: who keeps a node keeps that too.

/// The prelude's types without parameters.
enum Builtin: String, CaseIterable, Sendable {
    case string = "String"
    case bytes = "Bytes"
    case bool = "Bool"
    case decimal = "Decimal"
    case int = "Int"
    case int8 = "Int8"
    case int16 = "Int16"
    case int32 = "Int32"
    case int64 = "Int64"
    case uint8 = "UInt8"
    case uint16 = "UInt16"
    case uint32 = "UInt32"
    case uint64 = "UInt64"
    case float32 = "Float32"
    case float64 = "Float64"
    case any = "Any"

    /// The bits and signedness of a fixed-size integer type; nil for the others.
    var range: (bits: Int, signed: Bool)? {
        switch self {
        case .int8: (8, true)
        case .int16: (16, true)
        case .int32: (32, true)
        case .int64: (64, true)
        case .uint8: (8, false)
        case .uint16: (16, false)
        case .uint32: (32, false)
        case .uint64: (64, false)
        default: nil
        }
    }

    var isInteger: Bool { self == .int || range != nil }
    var isFloat: Bool { self == .float32 || self == .float64 }
}

/// The types and instances of a schema, whose nodes refer to one another in
/// cycles and in chains of any length. Freeing it takes the references apart
/// one by one, so that nothing is freed by recursion and no cycle stays.
///
/// `@unchecked Sendable`: only the thread that loads the schema adds to it,
/// before any `HausSchema` that holds it exists.
final class SchemaTypes: @unchecked Sendable {
    /// Every node, by its ``SchemaNode/id``.
    private(set) var nodes: [SchemaNode] = []
    private(set) var instances: [Instance] = []

    func add(_ kind: SchemaNode.Kind) -> SchemaNode {
        let node = SchemaNode(kind, id: Int32(nodes.count))
        nodes.append(node)
        return node
    }

    /// An instance, its body and the type that refers to it a reference to itself.
    func addInstance(name: String, id: String, args: [SchemaNode], stream: Bool) -> Instance {
        let inst = Instance(name: name, id: id, args: args, stream: stream, index: instances.count)
        instances.append(inst)
        inst.reference = add(.ref(inst))
        inst.body = inst.reference
        return inst
    }

    deinit {
        for node in nodes { node.clear() }
        for inst in instances { inst.clear() }
    }
}

/// A resolved type.
///
/// `@unchecked Sendable`: its `var`s are set while `SchemaLoader` builds the
/// schema, on the loading thread, before any `HausSchema` holding the node
/// exists; after that the node is not changed until ``SchemaTypes`` is freed,
/// so threads may share it.
final class SchemaNode: @unchecked Sendable {
    enum Kind: Sendable {
        case builtin(Builtin)
        /// A std/time type, by name.
        case time(String)
        case array(SchemaNode)
        case map(SchemaNode)
        case maybe(SchemaNode)
        case secret(SchemaNode)
        case record(RecordShape)
        /// A variant (`Result` too, as `closed < Err e | Ok a >`).
        case variant(VariantShape)
        /// A named type.
        case ref(Instance)
        /// A type parameter, only in the template of a generic type.
        case param(String)
    }

    private(set) var kind: Kind
    /// Its place among the schema's nodes: two types that are the same are one node.
    let id: Int32
    /// For a `Maybe` whose schema-based JSON writes `None` as `null`
    /// (spec §16.3); see `markJSONNull`.
    var jsonNull = false
    /// Whether a `Secret` stands in it, as it was marked when the schema was
    /// loaded; a reference needn't be.
    var isMarkedSecret = false

    /// Whether it is a `Secret`, or one stands in it, at any depth and through
    /// names (spec §15, "Secrets").
    var holdsSecret: Bool { resolved.isMarkedSecret }

    init(_ kind: Kind, id: Int32 = -1) {
        self.kind = kind
        self.id = id
    }

    /// What an instance refers to before its body is made, and once it is taken apart.
    static let unmade = SchemaNode(.builtin(.any), id: -1)

    fileprivate func clear() { kind = .builtin(.any) }

    /// The type a reference stands for; the node itself otherwise.
    var resolved: SchemaNode {
        if case .ref(let inst) = kind { return inst.resolved }
        return self
    }

    /// Whether this node is `std/uuid#Uuid` (directly or through aliases).
    var isStdUuid: Bool {
        if case .ref(let inst) = kind { return inst.isStdUuid }
        return false
    }

    /// The element of an array, map, maybe or secret.
    var element: SchemaNode? {
        switch kind {
        case .array(let e), .map(let e), .maybe(let e), .secret(let e): e
        default: nil
        }
    }
}

/// The keys and tags of a schema, each with a number: a name is hashed once,
/// where it is written, and records and variants find their members by number.
///
/// `@unchecked Sendable`: only the thread that loads the schema adds to it.
final class SchemaNames: @unchecked Sendable {
    private var numbers: [CodePointKey: Int32] = [:]
    private(set) var list: [String] = []

    /// The numbers of the field names that schema-based JSON has another use
    /// for (spec §16.3).
    static let reserved: Range<Int32> = 0..<2

    init() {
        _ = add("_tag")
        _ = add("_args")
    }

    func add(_ name: String) -> Int32 {
        let key = CodePointKey(string: name)
        if let n = numbers[key] { return n }
        let n = Int32(list.count)
        numbers[key] = n
        list.append(name)
        return n
    }

    func number(_ name: String) -> Int32? { numbers[CodePointKey(string: name)] }
}

/// Where a record's fields or a variant's cases are, by name.
private struct NameLookup: Sendable {
    let names: SchemaNames
    let places: [Int32: Int32]

    /// A lookup for the members with these names, in order; nil if they are
    /// few enough to go through.
    init?(_ names: SchemaNames?, _ members: some Collection<Int32>) {
        guard let names, members.count > 8 else { return nil }
        self.names = names
        places = Dictionary(zip(members, 0...), uniquingKeysWith: { a, _ in a })
    }

    func find(_ name: String) -> Int? { names.number(name).flatMap { places[$0] }.map(Int.init) }
}

/// `{ … }` or `closed { … }`.
final class RecordShape: Sendable {
    let closed: Bool
    let fields: [FieldType]
    /// The first field with a name that schema-based JSON has another use
    /// for (spec §16.3).
    let reserved: String?
    /// How many fields are required.
    let required: Int
    private let lookup: NameLookup?

    init(closed: Bool, fields: [FieldType], names: SchemaNames) {
        self.closed = closed
        self.fields = fields
        required = fields.count { !$0.optional }
        reserved = fields.first { SchemaNames.reserved.contains($0.name) }?.key
        lookup = NameLookup(names, fields.lazy.map(\.name))
    }

    /// The field `key`, or nil.
    func field(_ key: String) -> FieldType? { place(key).map { fields[$0] } }

    /// Where the field `key` is, or nil. It is looked for from `likely` on
    /// first, the place after the field before it: in a record written in this
    /// order it is there, or after a few optional fields that are left out.
    func place(_ key: String, likely: Int = 0) -> Int? {
        for i in likely..<min(likely + 8, fields.count) where sameCodePoints(fields[i].key, key) { return i }
        guard let lookup else { return fields.firstIndex { sameCodePoints($0.key, key) } }
        return lookup.find(key)
    }
}

struct FieldType: Sendable {
    let key: String
    /// The key's number among the schema's names.
    let name: Int32
    let optional: Bool
    let type: SchemaNode
    let deprecated: Deprecation?
}

/// `@deprecated` or `@deprecated("why")` (spec §14).
struct Deprecation: Sendable {
    let why: String
}

/// `< … >` or `closed < … >`.
final class VariantShape: Sendable {
    let open: Bool
    let cases: [CaseType]
    private let lookup: NameLookup?
    /// A closed variant whose tags have no payload: its schema-based JSON is
    /// the tag as a string (spec §16.3).
    let isEnum: Bool
    /// Whether a tag starts with two capitals (`URL`), see ``caseName(_:)``.
    let hasCapitals: Bool

    /// `names` are the schema's; nil for `Result`, whose tags have no number.
    init(open: Bool, cases: [CaseType], names: SchemaNames?) {
        self.open = open
        self.cases = cases
        isEnum = !open && cases.allSatisfy { if case .none = $0.payload { true } else { false } }
        hasCapitals = cases.contains { $0.tag.utf8.prefix(2).allSatisfy(isUpper) && $0.tag.utf8.count > 1 }
        lookup = NameLookup(names, cases.lazy.map(\.name))
    }

    /// The case of `tag`, or nil: dispatch is one lookup (§9.8).
    func caseOf(_ tag: String) -> CaseType? {
        guard let lookup else { return cases.first { sameCodePoints($0.tag, tag) } }
        return lookup.find(tag).map { cases[$0] }
    }
}

/// What a tag takes (spec §15, "Variants").
enum Payload: Sendable {
    /// `Tag`
    case none
    /// `Tag { … }`: one record.
    case record(RecordShape)
    /// `Tag R`, `R` a named type that is a record: a record case too.
    case named(SchemaNode)
    /// `Tag A B`: exactly these values.
    case positional([SchemaNode])
}

struct CaseType: Sendable {
    let tag: String
    /// The tag's number among the schema's names; -1 in `Result`.
    let name: Int32
    let payload: Payload
    /// What tells its payload from others, the same in every copy of the
    /// case: the record's node of a `.record`, a number of the schema's
    /// `.positional` payloads.
    let payloadID: Int32
    let deprecated: Deprecation?

    /// The tag in a value: the schema's reader read it as one.
    var hausTag: HausTag { HausTag(valid: tag) }

    /// The record of a record case, or nil.
    var record: RecordShape? {
        switch payload {
        case .record(let r): r
        case .named(let t): if case .record(let r) = t.resolved.kind { r } else { nil }
        case .none, .positional: nil
        }
    }

    /// `_tag` or `_args`, if a record case has such a field: then it has no
    /// schema-based JSON form (§16.3).
    var reservedField: String? { record?.reserved }
}

/// A named type applied to arguments: its body with the parameters replaced.
///
/// `@unchecked Sendable`: its `var`s are set while `SchemaLoader` builds the
/// schema, on the loading thread, before any `HausSchema` holding the
/// instance exists; after that the instance is not changed until
/// ``SchemaTypes`` is freed, so threads may share it.
final class Instance: @unchecked Sendable {
    let name: String
    /// The type's id (spec §13.3): `@haus-fmt/money@1#Money`, `Order`.
    let id: String
    private(set) var args: [SchemaNode]
    /// Set for `type Events = Stream Event`: a file of bodies.
    let stream: Bool
    /// Its index among the schema's instances.
    let index: Int
    /// The type that refers to it.
    fileprivate(set) var reference = SchemaNode.unmade
    var body = SchemaNode.unmade
    /// The body with references followed, never a `.ref`; nil until it is found.
    private(set) var found: SchemaNode?
    /// The instance whose body that is; nil for this one.
    private var end: Instance?
    /// Whether it is `std/uuid#Uuid`, or defined as it.
    private(set) var isStdUuid = false
    /// Its type's rule in the rule language (spec/rules.md), compiled.
    var rule: CompiledRule?

    init(name: String, id: String, args: [SchemaNode], stream: Bool, index: Int) {
        self.name = name
        self.id = id
        self.args = args
        self.stream = stream
        self.index = index
    }

    var isResolved: Bool { found != nil }

    /// The body with references followed.
    var resolved: SchemaNode { found ?? body }

    /// The instance whose body ``resolved`` is: only that one can have a
    /// rule, which is written with a variant (spec/rules.md §2.2).
    var last: Instance { end ?? self }

    /// Notes that the names from its body lead to the body of `last`.
    func lead(to last: Instance) {
        found = last.body
        end = last === self ? nil : last
        isStdUuid = last.id == "std/uuid#Uuid"
    }

    fileprivate func clear() {
        args = []
        (reference, body, found, end) = (.unmade, .unmade, nil, nil)
    }
}

// ── descriptions, for messages ──────────────────────────────────

extension SchemaNode {
    /// A short description, as in a schema: `Array Line`, `Maybe Int`, `one
    /// of A, B`. Arguments nested deeper than a few levels are left out
    /// (`P (P (P … …) …) …`): they can be shared, so written in full they
    /// could double at every level.
    var described: String { describe(depth: 0) }

    func describe(depth: Int) -> String {
        switch kind {
        case .builtin(let b): return b.rawValue
        case .time(let name), .param(let name): return name
        case .array(let e): return "Array " + e.atom(depth)
        case .map(let e): return "Map " + e.atom(depth)
        case .maybe(let e): return "Maybe " + e.atom(depth)
        case .secret(let e): return "Secret " + e.atom(depth)
        case .record: return "a record"
        case .variant(let v): return v.tagList
        case .ref(let inst):
            guard !inst.args.isEmpty else { return inst.name }
            let args = inst.args.map { depth < 2 ? $0.atom(depth + 1) : "…" }
            let s = ([inst.name] + args).joined(separator: " ")
            return s.count > 80 ? inst.name + " …" : s
        }
    }

    func atom(_ depth: Int) -> String {
        let d = describe(depth: depth)
        let bare = !d.contains(" ") || d.hasPrefix("one of") || d == "a record" || d == "any tag"
        return bare ? d : "(\(d))"
    }
}

extension VariantShape {
    /// The tags, for messages: `one of A, B`, or `any tag` for `< >`.
    var tagList: String {
        guard !cases.isEmpty else { return "any tag" }
        let names = cases.prefix(6).map(\.tag) + (cases.count > 6 ? ["…"] : [])
        return "one of " + names.joined(separator: ", ")
    }
}
