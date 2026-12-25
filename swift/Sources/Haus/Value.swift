/// A haus value (spec §1).
///
/// `HausValue` is a value type, immutable like Swift's arrays and strings:
/// a value never changes after it is built, so no code can make it contain
/// itself or change under a writer, and values are safe to share between
/// tasks. A ``Secret`` inside one (``secret(_:)``) is not a value of its
/// own: the writers refuse it unless ``FormatOptions/revealSecrets`` is set.
///
/// Equality and hashing are haus equality (spec §2): numbers by their
/// normalized literals, strings by code points (not by Swift's canonical
/// equivalence: `"café"` in NFC and in NFD are different values), records by
/// their keys and values whatever the order, and `Tag { … }` the same as
/// `Tag({ … })`, both a variant with one record argument.
///
/// Every value of this type is a haus value (spec §11, "Values built in
/// code"): a ``HausTag`` is checked when it is built (`invalid-tag`), a
/// ``HausNumber`` from text too (`invalid-number`), a ``HausRecord`` has no
/// key twice (`duplicate-key`), and Swift's strings are always Unicode
/// scalars. Its containers, ``HausArray``, ``HausRecord`` and
/// ``HausArguments``, are within the default limits of spec §7 when they are
/// built: at most 256 levels (`nesting-too-deep`), and at most 64 Mi values
/// written (`too-many-nodes`), a part that stands in several places counting
/// in each. So the canonical form, hashing and equality fail for no value,
/// and their work is bounded by the value written out.
///
/// ``array(_:)``, ``record(_:)``, ``variant(_:_:)`` and ``tag(_:_:_:)`` build
/// them, and throw: data read from elsewhere can be 256 levels deep already,
/// and then nothing can be put around it. One `try` covers a whole expression:
///
/// ```swift
/// let reply = try HausValue.record(["id": 7, "tags": .array(["a", "b"]), "data": data])
/// ```
///
/// String and integer literals are values. There are no array or dictionary
/// literals: a literal can't throw, so one that holds data could only stop the
/// program.
///
/// Equality doesn't recurse, hashing covers the first ``hashedLevels``
/// levels, and ``description`` is the compact layout. Swift releases an enum's
/// payloads itself, once per level of nesting, on the call stack; any stack
/// holds the levels a value can have.
///
/// ```swift
/// let order = try parse(#"{ id: 7, status: Shipped { tracking: "DE-4711" } }"#)
/// if case .variant("Shipped", let args)? = order["status"] {
///     print(args[0]["tracking"]!) // "DE-4711"
/// }
/// ```
public enum HausValue: Sendable {
    /// An exact decimal number, kept as its normalized literal (spec §3).
    case number(HausNumber)
    /// A sequence of Unicode code points (spec §4).
    case string(String)
    /// A sequence of bytes, written `x"0b34ff"`.
    case bytes([UInt8])
    /// An ordered sequence of values.
    case array(HausArray)
    /// Fields with distinct string keys, in the order they were written.
    case record(HausRecord)
    /// A tag with zero or more arguments: `None`, `Some(1)`, `Circle { r: 1 }`
    /// (one record argument).
    case variant(HausTag, HausArguments)
    /// The value of a `Secret` type, hidden (spec §15): no value of the
    /// format, but what ``SchemaType/decode(_:limits:)`` gives for a secret.
    /// It shows as `<redacted>` and is given out by ``Secret/reveal()``;
    /// the writers that don't apply its schema (``stringify(_:_:)``,
    /// ``canonical(_:limits:)``, hashing, self-describing JSON) refuse it with
    /// `cannot-encode`, and it is equal to no value. ``SchemaType/encode(_:limits:)``
    /// writes it in full.
    indirect case secret(Secret<HausValue>)
}

extension HausValue {
    /// The variant without arguments `tag`: `.tag("None")`.
    public static func tag(_ tag: HausTag) -> HausValue { .unchecked(tag, []) }

    /// The variant `tag(first, rest…)`: `try .tag("Some", 1)`. It fails with
    /// `nesting-too-deep` or `too-many-nodes` over the default limits.
    public static func tag(_ tag: HausTag, _ first: HausValue, _ rest: HausValue...) throws(HausError) -> HausValue {
        try .variant(tag, [first] + rest)
    }

    /// The array of `elements`. It fails with `nesting-too-deep` or
    /// `too-many-nodes` over the default limits.
    public static func array(_ elements: [HausValue]) throws(HausError) -> HausValue {
        .array(try HausArray(elements))
    }

    /// The variant of `tag` with the arguments `args`. It fails with
    /// `nesting-too-deep` or `too-many-nodes` over the default limits.
    public static func variant(_ tag: HausTag, _ args: [HausValue]) throws(HausError) -> HausValue {
        .variant(tag, try HausArguments(args))
    }

    /// The record of the fields, in order: `try .record(["id": id])`. It fails
    /// as ``HausRecord/init(_:)`` does.
    public static func record(_ fields: KeyValuePairs<String, HausValue>) throws(HausError) -> HausValue {
        .record(try HausRecord(fields.map { (key: $0.key, value: $0.value) }))
    }

    /// The value of the field `key`, for a record or a variant whose one
    /// argument is a record (`Tag { … }`); nil otherwise.
    public subscript(key: String) -> HausValue? {
        switch self {
        case .record(let r): r[key]
        case .variant(_, let args) where args.count == 1:
            if case .record(let r) = args[0] { r[key] } else { nil }
        default: nil
        }
    }

    /// The element at `index` of an array, or argument of a variant; nil if
    /// there is none.
    public subscript(index: Int) -> HausValue? {
        switch self {
        case .array(let items): items.indices.contains(index) ? items[index] : nil
        case .variant(_, let args): args.indices.contains(index) ? args[index] : nil
        default: nil
        }
    }

    /// Releases the value without recursion, however deep it is, and leaves
    /// the empty array in its place. Swift releases a value it drops one level
    /// per call; this takes the items of each level out first, so that no
    /// level is freed while it still holds the next one. Parts the value
    /// shares with other values are left to them. No value needs it but one of
    /// secrets nested in secrets by the thousand, which are no levels and which
    /// only code builds: any stack holds the levels a value can have.
    public mutating func release() {
        var pending = [self]
        self = .unchecked([])
        while let value = pending.popLast() {
            switch value {
            case .array(let items): pending += items.elements
            case .variant(_, let args): pending += args.elements
            case .record(let r): pending += r.fields.lazy.map(\.value)
            case .secret(let s): pending.append(s.reveal())
            case .number, .string, .bytes: break
            }
            // `value` is freed here: its items are in `pending`, so none of them is.
        }
    }
}

// ── equality (spec §2) ──────────────────────────────────────────

extension HausValue: Hashable {
    /// Haus equality (spec §2). It doesn't recurse: the pairs of values
    /// still to compare are kept in a list.
    public static func == (a: HausValue, b: HausValue) -> Bool {
        var pending = [(a, b)]
        while let (x, y) = pending.popLast() {
            guard x.sameShape(y, adding: &pending) else { return false }
        }
        return true
    }

    /// Whether this value and `other` are the same but for their items, which
    /// are added to `pending` in pairs.
    private func sameShape(_ other: HausValue, adding pending: inout [(HausValue, HausValue)]) -> Bool {
        switch (self, other) {
        case (.number(let x), .number(let y)): return x == y
        case (.string(let x), .string(let y)): return sameCodePoints(x, y)
        case (.bytes(let x), .bytes(let y)): return x == y
        case (.array(let x), .array(let y)): return sameItems(x.elements, y.elements, adding: &pending)
        case (.variant(let t, let x), .variant(let u, let y)):
            return t == u && sameItems(x.elements, y.elements, adding: &pending)
        case (.record(let x), .record(let y)):
            guard x.count == y.count else { return false }
            for (key, value) in x.fields {
                guard let other = y[key] else { return false }
                pending.append((value, other))
            }
            return true
        default: return false
        }
    }

    /// The levels of a value that its hash covers: values that differ only
    /// deeper down hash alike, which keeps hashing linear and flat.
    static let hashedLevels = 4

    public func hash(into hasher: inout Hasher) {
        hash(into: &hasher, levels: Self.hashedLevels)
    }

    /// Hashes this value, and its items down to `levels` levels.
    func hash(into hasher: inout Hasher, levels: Int) {
        switch self {
        case .number(let n):
            hasher.combine(0)
            hasher.combine(n)
        case .string(let s):
            hasher.combine(1)
            hashCodePoints(s, into: &hasher)
        case .bytes(let b):
            hasher.combine(2)
            hasher.combine(b)
        case .array(let items):
            hasher.combine(3)
            hashItems(items.elements, into: &hasher, levels: levels)
        case .record(let r):
            hasher.combine(4)
            r.hash(into: &hasher, levels: levels)
        case .variant(let tag, let args):
            hasher.combine(5)
            hasher.combine(tag)
            hashItems(args.elements, into: &hasher, levels: levels)
        case .secret:
            hasher.combine(6)  // equal to nothing: the value takes no part
        }
    }
}

/// Whether two lists of items have the same length, adding their items to
/// `pending` in pairs unless they are the same storage.
private func sameItems(_ x: [HausValue], _ y: [HausValue], adding pending: inout [(HausValue, HausValue)]) -> Bool {
    guard x.count == y.count else { return false }
    let shared = x.withUnsafeBufferPointer { a in y.withUnsafeBufferPointer { b in a.baseAddress == b.baseAddress } }
    if !shared { pending += zip(x, y) }
    return true
}

/// Hashes the number of items, and the items down to `levels` levels.
func hashItems(_ items: [HausValue], into hasher: inout Hasher, levels: Int) {
    hasher.combine(items.count)
    guard levels > 0 else { return }
    for item in items { item.hash(into: &hasher, levels: levels - 1) }
}

/// Whether two strings are the same code points (spec §2, §4). Swift's `==`
/// compares strings by canonical equivalence, which haus doesn't.
func sameCodePoints(_ a: String, _ b: String) -> Bool {
    a.utf8.count == b.utf8.count && withUTF8(a) { x in withUTF8(b) { y in sameBytes(x, y) } }
}

/// Hashes the code points of a string, consistent with ``sameCodePoints(_:_:)``.
func hashCodePoints(_ s: String, into hasher: inout Hasher) {
    hasher.combine(s.utf8.count)
    withUTF8(s) { hasher.combine(bytes: UnsafeRawBufferPointer($0)) }
}

/// A string compared and hashed by its code points, for dictionaries of
/// record keys.
struct CodePointKey: Hashable, Sendable {
    let string: String

    static func == (a: CodePointKey, b: CodePointKey) -> Bool { sameCodePoints(a.string, b.string) }
    func hash(into hasher: inout Hasher) { hashCodePoints(string, into: &hasher) }
}

// ── tags ────────────────────────────────────────────────────────

/// A tag (spec §4): `[A-Z][A-Za-z0-9_]*`, such as `Some` or `Shipped`. It is
/// checked when it is built, so every tag of a ``HausValue`` can be written.
///
/// ```swift
/// let tag = try HausTag(name)                // invalid-tag if name isn't a tag
/// let none: HausValue = .tag("None")         // a literal: checked when it is made
/// ```
///
/// A string literal is a tag too, for readability (`.tag("None")`,
/// `case .variant("Some", let args)`): it is checked when the literal is
/// made, and a literal that isn't a tag stops the program
/// (`preconditionFailure`), as a mistake in the code. Use the throwing
/// ``init(_:)`` for tags that come from data.
public struct HausTag: Sendable, Hashable, Comparable, CustomStringConvertible, ExpressibleByStringLiteral {
    /// The tag's name: `Some`. It is ASCII, so Swift's `==` compares it exactly.
    public let name: String

    /// The tag `name`. It fails with `invalid-tag` if `name` isn't
    /// `[A-Z][A-Za-z0-9_]*`, and with `tag-too-long` if it is longer than the
    /// default string limit (spec §7).
    public init(_ name: String) throws(HausError) {
        guard isTag(name) else { throw HausError(.invalidTag, invalidTag(name)) }
        let limit = Limits.standard.maxStringLength
        guard name.utf8.count <= limit else {
            throw HausError(.tagTooLong, "a tag longer than the limit of \(limit) characters")
        }
        self.name = name
    }

    /// A tag known to be one: read by a parser, or a schema's.
    init(valid name: String) { self.name = name }

    /// The tag of a string literal, which must be one (see above).
    public init(stringLiteral value: String) {
        do throws(HausError) {
            self = try HausTag(value)
        } catch {
            preconditionFailure("\(error)")
        }
    }

    public var description: String { name }

    /// By code point (spec §12), which for a tag is by its ASCII bytes.
    public static func < (a: HausTag, b: HausTag) -> Bool { precedes(a.name, b.name) }
}

/// The message of `invalid-tag`.
func invalidTag(_ tag: String) -> String {
    "the tag \(quoteForMessage(tag)) isn't [A-Z][A-Za-z0-9_]*"
}

// ── literals ────────────────────────────────────────────────────

extension HausValue: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
}

extension HausValue: ExpressibleByIntegerLiteral {
    public init(integerLiteral value: Int) { self = .number(HausNumber(value)) }
}

extension HausValue: CustomStringConvertible {
    /// The value in the compact layout (spec §11).
    public var description: String {
        do {
            return String(try stringify(self, FormatOptions(layout: .compact)).dropLast())
        } catch {
            return "<\(error)>"
        }
    }
}

// ── records ─────────────────────────────────────────────────────

/// The fields of a record: distinct string keys, in the order they were
/// written. Field order is kept for formatting but doesn't take part in
/// equality (spec §2). Keys are compared by code point (spec §4). A record
/// built in code is within the default limits, as a ``HausArray`` is.
public struct HausRecord: Sendable, Hashable, RandomAccessCollection {
    public typealias Field = (key: String, value: HausValue)

    /// The fields, in order.
    public let fields: [Field]
    /// Where each key is.
    private let index: KeyIndex
    let extent: Extent

    /// A record of the fields, in order. It fails with the code
    /// `duplicate-key` if two fields have the same key, and over the default
    /// limits of spec §7 with `key-too-long`, `nesting-too-deep` or
    /// `too-many-nodes`.
    public init(_ fields: [Field]) throws(HausError) {
        let limit = Limits.standard.maxStringLength
        var builder = RecordBuilder()
        for (key, value) in fields {
            if let n = longerThan(key, limit) {
                throw HausError(.keyTooLong, "a key of \(n) characters, more than the limit of \(limit)")
            }
            guard builder.isNew(key) else {
                throw HausError(.duplicateKey, "the key \(quoteForMessage(key)) is in the record twice")
            }
            builder.append(key, value)
        }
        self = builder.record
        try extent.check()
    }

    /// A record of fields with distinct keys, their index, and their values counted.
    fileprivate init(unique fields: [Field], index: KeyIndex, parts: Extent) {
        self.fields = fields
        self.index = index
        extent = parts.level
    }

    /// A record of fields whose keys are known to be distinct.
    init(distinct fields: [Field]) {
        var builder = RecordBuilder()
        for (key, value) in fields {
            _ = builder.isNew(key)
            builder.append(key, value)
        }
        self = builder.record
    }

    /// The empty record.
    public init() { self.init(unique: [], index: KeyIndex(), parts: .one) }

    /// The record with the keys of `record`, in order, and `values`, one per key.
    init(keysOf record: HausRecord, values: [HausValue]) {
        self.init(
            unique: zip(record.fields, values).map { ($0.key, $1) }, index: record.index, parts: Extent(parts: values))
    }

    /// The value of the field `key`, or nil if there is none.
    public subscript(key: String) -> HausValue? {
        index.find(key, in: fields).map { fields[$0].value }
    }

    /// The keys, in order.
    public var keys: [String] { fields.map(\.key) }

    public var startIndex: Int { fields.startIndex }
    public var endIndex: Int { fields.endIndex }
    public subscript(position: Int) -> Field { fields[position] }

    public static func == (a: HausRecord, b: HausRecord) -> Bool {
        HausValue.record(a) == .record(b)
    }

    /// Hashes the fields whatever their order, down to
    /// ``HausValue/hashedLevels`` levels.
    public func hash(into hasher: inout Hasher) {
        hash(into: &hasher, levels: HausValue.hashedLevels)
    }

    func hash(into hasher: inout Hasher, levels: Int) {
        hasher.combine(count)
        guard levels > 0 else { return }
        hasher.combine(
            fields.reduce(0) { sum, field in
                var h = Hasher()
                hashCodePoints(field.key, into: &h)
                field.value.hash(into: &h, levels: levels - 1)
                return sum &+ h.finalize()
            })
    }
}

/// The fields of a record being built, for the parsers and
/// ``HausRecord/init(_:)``: repeated keys are found in linear time whatever
/// the keys (spec §7, ``KeyIndex``).
struct RecordBuilder {
    private var fields: [HausRecord.Field] = []
    private var index = KeyIndex()
    private var parts = Extent.one

    /// Whether no field so far has the key `key`. If so, the key is added:
    /// the next field appended must have it.
    mutating func isNew(_ key: String) -> Bool {
        index.insert(key, after: fields)
    }

    /// Adds the field of the key ``isNew(_:)`` added.
    mutating func append(_ key: String, _ value: HausValue) {
        parts.add(value)
        fields.append((key, value))
    }

    var record: HausRecord { HausRecord(unique: fields, index: index, parts: parts) }
}
