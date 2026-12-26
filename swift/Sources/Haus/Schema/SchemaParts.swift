/// The parts of a container that decode one level deeper, each at a step of
/// the path, and how the decoded parts make the container's value. A class,
/// so that the frames of the recursion that pass it on hold a reference.
final class Parts {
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
        /// A type per part: the arguments of a case, the fields of a record;
        /// nil for a field that is dropped.
        case each([SchemaNode?])
    }

    /// What the decoded parts make.
    enum Result {
        case array
        /// A record of the fields kept.
        case record
        /// The variant `tag` with the parts as its arguments.
        case variant(HausTag)
        /// The variant `tag` with the fields kept as its record payload.
        case payload(HausTag)
    }

    /// The steps of the parts in the path.
    enum Steps {
        /// `[i]` for items, `.key` for fields.
        case natural
        /// The one part's step instead: `"value"` in JSON.
        case member(PathStep)
        /// No step for the one part: the JSON of a `Maybe` that writes `None` as `null`.
        case none
    }

    let source: Source
    let types: Types
    let result: Result
    let steps: Steps
    /// A step before the parts' own: the `"values"` of a payload in JSON.
    let prefix: PathStep?

    init(
        _ source: Source, _ types: Types, _ result: Result, steps: Steps = .natural, prefix: PathStep? = nil
    ) {
        self.source = source
        self.types = types
        self.result = result
        self.steps = steps
        self.prefix = prefix
    }

    var count: Int {
        switch source {
        case .items(let items): items.count
        case .fields(let r): r.count
        }
    }

    func step(_ i: Int) -> PathStep? {
        switch (steps, source) {
        case (.member(let step), _): step
        case (.none, _): nil
        case (.natural, .items): .index(i)
        case (.natural, .fields(let r)): .key(r[i].key)
        }
    }

    /// The type of part `i`; nil if it is dropped.
    func type(_ i: Int) -> SchemaNode? {
        switch types {
        case .all(let t): t
        case .each(let types): types[i]
        }
    }

    func item(_ i: Int) -> HausValue {
        switch source {
        case .items(let items): items[i]
        case .fields(let r): r[i].value
        }
    }

    /// The parts' values as given.
    private var values: [HausValue] {
        switch source {
        case .items(let items): items
        case .fields(let r): r.fields.map(\.value)
        }
    }

    /// Sets the result of part `i`, starting the results as the parts' values.
    @inline(never)
    func set(_ results: inout [HausValue]?, _ i: Int, _ y: HausValue) {
        if results == nil { results = values }
        results?[i] = y
    }

    /// The container's value from the decoded parts (nil where a part is
    /// unchanged), or nil if it is the input, unchanged: nothing decoded to
    /// another value, nothing dropped, and not `fresh` (read from JSON).
    @inline(never)
    func assemble(_ results: [HausValue]?, fresh: Bool) -> HausValue? {
        let dropsSome = if case .each(let types) = types { types.contains { $0 == nil } } else { false }
        if results == nil && !dropsSome && !fresh { return nil }
        let values = results ?? self.values
        func record() -> HausRecord {
            guard case .fields(let r) = source else { return HausRecord() }
            guard dropsSome else { return HausRecord(keysOf: r, values: values) }
            return HausRecord(distinct: r.indices.filter { type($0) != nil }.map { (r[$0].key, values[$0]) })
        }
        switch result {
        case .array: return .unchecked(values)
        case .record: return .record(record())
        case .variant(let tag): return .unchecked(tag, values)
        case .payload(let tag): return .unchecked(tag, [.record(record())])
        }
    }
}
