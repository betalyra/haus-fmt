/// The parts of a container that decode one level deeper, each at a step of
/// the path, and how the decoded parts make the container's value.
struct Parts {
    /// Where the parts are.
    enum Source {
        /// Elements or arguments, at `[i]`.
        case items([HausValue])
        /// The fields of a record (or JSON object), at `.key`.
        case fields(HausRecord)
    }

    /// The type of each part.
    enum Types {
        /// One type for all: the elements of an array, the entries of a map.
        case all(SchemaNode)
        /// A type per part: the arguments of a case.
        case each([SchemaNode])
        /// The type of each field of a record by its place in the shape; -1
        /// for one that is dropped, if some are.
        case fields(RecordShape, [Int32], dropsSome: Bool)
    }

    /// The steps of the parts in the path.
    enum Steps {
        /// `[i]` for items, `.key` for fields.
        case natural
        /// `.value` for the one part, a member in JSON.
        case value
        /// `.values[i]`, in JSON.
        case values
        /// No step for the one part: the JSON of a `Maybe` that writes `None`
        /// as `null`, and what a `Secret` holds.
        case none
    }

    let source: Source
    let types: Types
    /// What the decoded parts make: without a tag an array or a record of
    /// the fields kept, with one the variant that has them as its arguments
    /// or its record payload.
    let tag: HausTag?
    let steps: Steps

    init(_ source: Source, _ types: Types, tag: HausTag? = nil, steps: Steps = .natural) {
        self.source = source
        self.types = types
        self.tag = tag
        self.steps = steps
    }

    var count: Int {
        switch source {
        case .items(let items): items.count
        case .fields(let r): r.count
        }
    }

    /// The step to item or field `i`.
    func step(_ i: Int) -> PathStep {
        switch source {
        case .items: .index(i)
        case .fields(let r): .key(r[i].key)
        }
    }

    /// The steps of the path to part `i`.
    func path(_ i: Int) -> [PathStep] {
        switch steps {
        case .natural: [step(i)]
        case .value: [.key("value")]
        case .values: [.key("values"), step(i)]
        case .none: []
        }
    }

    /// The type of part `i`; nil if it is dropped.
    func type(_ i: Int) -> SchemaNode? {
        switch types {
        case .all(let t): t
        case .each(let types): types[i]
        case .fields(let shape, let places, _): places[i] < 0 ? nil : shape.fields[Int(places[i])].type
        }
    }

    /// Whether some parts are dropped.
    private var dropsSome: Bool { if case .fields(_, _, true) = types { true } else { false } }

    /// Whether there is a part that isn't dropped.
    var keepsSome: Bool { (0..<count).contains { type($0) != nil } }

    func item(_ i: Int) -> HausValue {
        switch source {
        case .items(let items): items[i]
        case .fields(let r): r[i].value
        }
    }

    /// Whether they are one argument, which decodes to a record if it is
    /// valid: in JSON the type says so, or an `Any`'s `{"_rec": …}`.
    func holdOnlyRecord(json: Bool) -> Bool {
        guard tag != nil, case .items(let items) = source, items.count == 1, case .record(let r) = items[0] else {
            return false
        }
        guard json, var type = type(0)?.resolved else { return true }
        while case .secret(let item) = type.kind { type = item.resolved }
        return switch type.kind {
        case .record, .map: true
        case .builtin(.any): r["_rec"] != nil
        default: false
        }
    }

    /// The parts' values as given.
    fileprivate var values: [HausValue] {
        switch source {
        case .items(let items): items
        case .fields(let r): r.fields.map(\.value)
        }
    }

    /// The container's value from the decoded parts (nil where a part is
    /// unchanged), or nil if it is the input, unchanged: nothing decoded to
    /// another value, nothing dropped, and not `fresh` (read from JSON).
    @inline(never)
    func assemble(_ results: [HausValue]?, fresh: Bool) -> HausValue? {
        let dropsSome = self.dropsSome
        if results == nil && !dropsSome && !fresh { return nil }
        let values = results ?? self.values
        switch source {
        case .items:
            return tag.map { .unchecked($0, values) } ?? .unchecked(values)
        case .fields(let r):
            let kept =
                dropsSome
                ? HausRecord(distinct: r.indices.filter { type($0) != nil }.map { (r[$0].key, values[$0]) })
                : HausRecord(keysOf: r, values: values)
            return tag.map { .unchecked($0, [.record(kept)]) } ?? .record(kept)
        }
    }
}

/// A container whose parts are being decoded.
struct OpenParts {
    let parts: Parts
    /// The part being decoded.
    var at = 0
    /// The parts' values decoded so far, and as given after them; nil while
    /// all are unchanged.
    private(set) var results: [HausValue]?

    /// The levels it adds (spec §7.3): 1, or 0 around the record of `Tag { … }`.
    let levels: Int
    /// The container's type, if it has a rule to check.
    let ruled: Instance?
    /// For the value of a `Secret`, its one part: the type inside.
    let secret: SchemaNode?

    init(_ parts: Parts, ruled: Instance?, levels: Int, secret: SchemaNode? = nil) {
        self.parts = parts
        self.ruled = ruled
        self.levels = levels
        self.secret = secret
    }

    /// The steps of the path to the part being decoded.
    var path: [PathStep] { parts.path(at) }

    /// Sets the value of the part being decoded.
    mutating func set(_ y: HausValue) {
        if results == nil { results = parts.values }
        results?[at] = y
    }
}
