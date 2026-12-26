// Typed values: Swift's `Codable` types decoded from and encoded to haus
// values with a schema type (spec §15). The schema decodes first, so its
// rules and errors are the same as without Swift types; then a `Decoder`
// walks the decoded value together with its type, so that the type, not
// the value, decides what a Swift `Optional` or `String` stands for. Encoding
// goes the other way: an `Encoder` builds the value with the type, and the
// schema encodes it.

extension SchemaType {
    /// Decodes `value` with the type into a Swift value. The schema decodes
    /// first (spec §15), with its error codes and paths; then the decoded
    /// value becomes a `T`, whose `Decodable` conformance (synthesized, as a
    /// rule) must fit the type:
    ///
    /// ```swift
    /// struct Order: Codable { let id: Int, total: HausNumber, status: Status }
    /// enum Status: Codable { case pending, shipped(tracking: String), cancelled }
    /// let order = try schema.type("Order").decode(Order.self, from: parse(text))
    /// ```
    ///
    /// Records are structs, variants enums (the tag `Shipped` is the case
    /// `shipped`), `Maybe a` an `Optional`; see the binding's README for
    /// every type. A Swift type that doesn't fit the schema type fails with
    /// `type-mismatch` (or `missing-field`, `out-of-range`, `unknown-tag`),
    /// at the place of the value.
    public func decode<T: Decodable>(_ type: T.Type, from value: HausValue, limits: Limits = Limits())
        throws(HausError) -> T
    {
        try decodeTyped(type, decode(value, limits: limits).held, prefix: [])
    }

    /// Reads haus text holding one value and decodes it as a `T`: none, or
    /// two or more, is `not-one-value` at the path `$`. See
    /// ``decode(_:from:limits:)``.
    public func decode<T: Decodable>(_ type: T.Type, fromText text: String, limits: Limits = Limits())
        throws(HausError) -> T
    {
        try decode(type, from: one(parseAll(text, limits: limits)), limits: limits)
    }

    /// Reads schema-based JSON (spec §16.3) and decodes it as a `T`.
    public func decode<T: Decodable>(_ type: T.Type, fromJSON text: String, limits: Limits = Limits())
        throws(HausError) -> T
    {
        try decodeTyped(type, fromJSON(text, limits: limits).held, prefix: [])
    }

    /// Decodes the values of a file: each value of a `Stream` definition on
    /// its own (an error's path starts with its index, `$[3].total`), or the
    /// one value of any other type.
    public func decodeAll<T: Decodable>(_ type: T.Type, from values: [HausValue], limits: Limits = Limits())
        throws(HausError) -> [T]
    {
        let decoded = try decodeAll(values, limits: limits)
        let state = CodingState(types: types, codecs: codecs)
        var out: [T] = []
        out.reserveCapacity(decoded.count)
        for (i, v) in decoded.enumerated() {
            out.append(try decodeTyped(type, v.held, prefix: isStream ? [.index(i)] : [], state: state))
        }
        return out
    }

    /// Encodes a Swift value with the type: the value its `Encodable`
    /// conformance writes, built with the type (`nil` as `None` for a
    /// `Maybe`, a float in its one spelling), and then encoded by the schema
    /// (spec §15), which checks it. Swift values nested deeper than the depth
    /// limit are `nesting-too-deep`, and ones longer than the text limit
    /// written out `text-too-long`, both before all of them is visited. A
    /// ``Secret`` is `cannot-encode`, at the secret, unless `revealSecrets` is
    /// set (spec §15, "Encoding a secret").
    public func encode(
        _ value: some Encodable, limits: Limits = Limits(), revealSecrets: Bool = false
    ) throws(HausError) -> HausValue {
        try encode(
            encodeTyped(value, limits: limits, revealSecrets: revealSecrets), limits: limits,
            revealSecrets: revealSecrets)
    }

    /// Writes a Swift value as haus text, encoded with the type as
    /// `encode(_:limits:revealSecrets:)` encodes it; a secret only with
    /// `revealSecrets`.
    public func stringify(
        _ value: some Encodable, _ options: FormatOptions = FormatOptions(), revealSecrets: Bool = false
    ) throws(HausError) -> String {
        try Haus.stringify(encode(value, limits: options.limits, revealSecrets: revealSecrets), options)
    }

    /// Writes a Swift value as schema-based JSON (spec §16.3); a secret only
    /// with `revealSecrets`.
    public func toJSON(
        _ value: some Encodable, limits: Limits = Limits(), revealSecrets: Bool = false
    ) throws(HausError) -> String {
        try toJSON(
            encode(value, limits: limits, revealSecrets: revealSecrets), limits: limits, revealSecrets: revealSecrets)
    }

    func decodeTyped<T: Decodable>(
        _ type: T.Type, _ decoded: HausValue, prefix: [PathStep], state: CodingState? = nil
    ) throws(HausError) -> T {
        let state = state ?? CodingState(types: types, codecs: codecs)
        let decoder = SchemaDecoder(root: decoded, node, state, prefix: prefix)
        return try catching { try decodeValue(type, decoder) }
    }

    func encodeTyped(_ value: some Encodable, limits: Limits, revealSecrets: Bool) throws(HausError) -> HausValue {
        let state = CodingState(
            types: types, codecs: codecs, limits: try limits.checked(), revealSecrets: revealSecrets)
        let encoder = SchemaEncoder(root: node, state)
        return try catching(.cannotEncode) { try encodeValue(value, encoder) }
    }
}

/// Runs `body`, whose errors are all ``HausError``s (the coders convert
/// the others where they happen; any left is `code`).
func catching<T>(_ code: HausError.Code = .typeMismatch, _ body: () throws -> T) throws(HausError) -> T {
    do {
        return try body()
    } catch let error as HausError {
        throw error
    } catch {
        throw HausError(code, "\(error)")
    }
}

// ── codecs (spec §13.4) ─────────────────────────────────────────

/// A codec (spec §13.4): a Swift type the application chooses for a named
/// haus type, by the type's id. It is decoded from the type's base value, the
/// one the schema decoded, so the schema's rules always run, and can reject
/// more values; it encodes back to a base value.
///
/// ```swift
/// struct Cents: HausCodec {
///     static let hausTypeID = "@haus-fmt/money@1#Money"
///     let cents: Int
///     init(hausBase money: Money) throws { … }   // throws to reject the value
///     var hausBase: Money { … }
/// }
/// ```
///
/// A rejection is `codec-rejected` at the value's place, with the message
/// `<id> rejects the value: <the error>`, the id as its `type` and the error
/// as its `underlyingError`; when encoding, an error of
/// `hausBase` is `cannot-encode` there. Decoding runs codecs from the inside
/// out: a part's codec before the codec of the value that holds it. What
/// an outer codec gets for a part with a codec of its own is decided by its
/// `HausBase`: the part's codec type gives the Swift value that codec made,
/// the part's base type the value the schema decoded (spec §13.4).
public protocol HausCodec: Codable {
    /// The value the schema decodes, which the codec converts.
    associatedtype HausBase: Codable
    /// The id of the haus type (spec §13.3): `@haus-fmt/money@1#Money`,
    /// `std/time#Date`, `prelude#Decimal`.
    static var hausTypeID: String { get }
    /// The Swift value of a base value; an error rejects the value.
    init(hausBase: HausBase) throws
    /// The base value the Swift value encodes to.
    var hausBase: HausBase { get throws }
}

extension HausCodec {
    public init(from decoder: any Decoder) throws {
        let haus = decoder as? SchemaDecoder
        if let haus { try expectCodec(Self.self, Self.hausTypeID, haus.node, haus.state, haus.place) }
        let base = try HausBase(from: decoder)
        do {
            try self.init(hausBase: base)
        } catch {
            throw haus?.rejection(Self.hausTypeID, error) ?? error
        }
    }

    public func encode(to encoder: any Encoder) throws {
        let haus = encoder as? SchemaEncoder
        if let haus { try expectCodec(Self.self, Self.hausTypeID, haus.node, haus.state, haus.place) }
        let base: HausBase
        do {
            base = try hausBase
        } catch {
            guard let haus else { throw error }
            throw haus.place.fail(
                .cannotEncode, "\(Self.hausTypeID) can't encode the value: \(haus.state.shown(error, haus.node))")
        }
        try base.encode(to: encoder)
    }
}

// ── the haus types as Swift types ───────────────────────────────

/// `HausValue` decodes as the value itself: `Any`, unknown values, or any
/// part kept as it is. A type that holds a secret is `type-mismatch`: a
/// ``DecodedValue`` hides it. Other coders read and write its canonical form.
extension HausValue: Codable {
    public init(from decoder: any Decoder) throws {
        if let haus = decoder as? SchemaDecoder {
            self = try haus.plainValue()
        } else {
            self = try parse(decoder.singleValueContainer().decode(String.self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        if let haus = encoder as? SchemaEncoder {
            haus.store(self)
        } else {
            var container = encoder.singleValueContainer()
            try container.encode(canonical(self))
        }
    }
}

/// `DecodedValue` decodes any part of a value with its type, which hides the
/// secrets in it. It decodes only with a schema (``SchemaType``); any other
/// `Encoder` writes the canonical form of one without a secret, and fails for
/// one with a secret, as for a ``Secret``.
extension DecodedValue: Codable {
    public init(from decoder: any Decoder) throws {
        guard let haus = decoder as? SchemaDecoder else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "a DecodedValue is decoded with a schema"))
        }
        self = haus.decodedValue
    }

    public func encode(to encoder: any Encoder) throws {
        if let haus = encoder as? SchemaEncoder { return haus.store(held) }
        guard let value else { throw secretNotWritten(encoder) }
        try value.encode(to: encoder)
    }
}

/// The error for a secret that an encoder without a schema is given.
private func secretNotWritten(_ encoder: any Encoder) -> EncodingError {
    EncodingError.invalidValue(
        redacted,
        EncodingError.Context(
            codingPath: encoder.codingPath,
            debugDescription: "a Secret is written only with its schema (SchemaType.encode): its value is not shown"))
}

/// `HausNumber` decodes a `Decimal` (or any number) exactly. Other coders
/// read and write its literal as a string.
extension HausNumber: Codable {
    public init(from decoder: any Decoder) throws {
        if let haus = decoder as? SchemaDecoder {
            self = try haus.number()
        } else {
            self = try HausNumber(decoder.singleValueContainer().decode(String.self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        if let haus = encoder as? SchemaEncoder {
            haus.store(.number(self))
        } else {
            var container = encoder.singleValueContainer()
            try container.encode(literal)
        }
    }
}

/// The marker of ``Secret``, which the coders recognize.
protocol SecretCoding {}

extension Secret: SecretCoding {}

/// A `Secret a` decodes as `a` does, into a `Secret` (spec §15): an error
/// inside it is `invalid-secret`, at the secret, without the value.
extension Secret: Decodable where Wrapped: Decodable {
    public init(from decoder: any Decoder) throws {
        self.init(try decoder.singleValueContainer().decode(Wrapped.self))
    }
}

/// A `Secret` is written in full only with its schema (``SchemaType/encode(_:limits:)``);
/// any other `Encoder`, such as Foundation's `JSONEncoder`, fails (spec §15,
/// "Hiding"): it would otherwise write the value where a log or a file shows
/// it.
extension Secret: Encodable where Wrapped: Encodable {
    public func encode(to encoder: any Encoder) throws {
        guard encoder is SchemaEncoder else { throw secretNotWritten(encoder) }
        var container = encoder.singleValueContainer()
        try container.encode(reveal())
    }
}

/// `Optional`, for the coders: a `Maybe` is `None` exactly when it is nil.
protocol OptionalCoding {
    static var noValue: Self { get }
    var wrapped: Any? { get }
}

extension Optional: OptionalCoding {
    static var noValue: Self { nil }
    var wrapped: Any? { self.map { $0 } }
}

// ── case names ──────────────────────────────────────────────────

/// The name of the Swift enum case for a tag: its leading capitals in
/// lowercase, but the last one when a lowercase letter follows (`Shipped`
/// is `shipped`, `URL` `url`, `HTTPError` `httpError`, `NaN` `naN`), as
/// Swift names cases. A case named as the tag (`Shipped`) is accepted too.
func caseName(_ tag: String) -> String {
    var bytes = Array(tag.utf8)
    var upper = bytes.prefix(while: isUpper).count
    if upper > 1 && upper < bytes.count && isLower(bytes[upper]) { upper -= 1 }
    for i in 0..<upper { bytes[i] |= 0x20 }
    return String(decoding: bytes, as: UTF8.self)
}

/// The tag of an unknown value's case name, for values with no type: the
/// first letter in uppercase.
func tagName(_ caseName: String) -> String {
    var bytes = Array(caseName.utf8)
    guard let first = bytes.first, isLower(first) else { return caseName }
    bytes[0] = first & ~0x20
    return String(decoding: bytes, as: UTF8.self)
}

/// What the coders of one value share: case names and the ids and codecs of
/// types, worked out once each.
final class CodingState {
    private var names: [String: String] = [:]
    private var tags: [ObjectIdentifier: [String: String]] = [:]
    private var ids: [Int32: Set<String>] = [:]
    private var codecsOf: [Int32: [any SchemaCodec]] = [:]
    /// The schema's codecs, by type id.
    let codecs: [String: any SchemaCodec]

    /// The schema's types, which the coders' nodes are of: kept as long as a coder is.
    let types: SchemaTypes

    /// The limits of an encoder.
    let limits: Limits

    /// Whether an encoder writes secrets (spec §15, "Encoding a secret").
    let revealSecrets: Bool

    init(
        types: SchemaTypes, codecs: [String: any SchemaCodec], limits: Limits = Limits(), revealSecrets: Bool = false
    ) {
        self.types = types
        self.codecs = codecs
        self.limits = limits
        self.revealSecrets = revealSecrets
    }

    /// The ids of a type (spec §13.3): a named type's, and those of the types
    /// it is defined as (`type A = Money`).
    func ids(of node: SchemaNode) -> Set<String> {
        if let known = ids[node.id] { return known }
        let found = Set(typeIDs(node))
        ids[node.id] = found
        return found
    }

    /// The schema's codecs for a type, by its ids in order.
    func codecs(for node: SchemaNode) -> [any SchemaCodec] {
        if let known = codecsOf[node.id] { return known }
        let found = typeIDs(node).compactMap { codecs[$0] }
        codecsOf[node.id] = found
        return found
    }

    /// The text of an error of the application's code about a value of the
    /// type `node`: it may quote a secret in it, so then it isn't shown.
    func shown(_ error: any Error, _ node: SchemaNode?) -> String {
        node?.holdsSecret == true ? "its error is not shown, as the type holds a secret" : "\(error)"
    }

    /// The case name of `tag` (``caseName(_:)``).
    func name(_ tag: String) -> String {
        if let name = names[tag] { return name }
        let name = caseName(tag)
        names[tag] = name
        return name
    }

    /// The case of `shape` that is called `name` in Swift, or by its tag.
    func caseOf(_ name: String, in shape: VariantShape) -> CaseType? {
        // Only a tag that starts with two capitals has more than its first letter in lowercase.
        guard shape.hasCapitals else { return shape.caseOf(tagName(name)) }
        let id = ObjectIdentifier(shape)
        if tags[id] == nil {
            tags[id] = Dictionary(shape.cases.map { (self.name($0.tag), $0.tag) }, uniquingKeysWith: { a, _ in a })
        }
        return shape.caseOf(tags[id]?[name] ?? name)
    }
}

// ── places ──────────────────────────────────────────────────────

/// Where a coder is: its parent and the step from it. Coders are places, made
/// per level, and a path (spec §15) or coding path is written out only when
/// asked for, so that the work stays linear in the value.
class Place {
    let parent: Place?
    /// The step from the parent: none for a record case's record, which is
    /// at the case's own place (spec §15).
    let step: PathStep?
    let key: (any CodingKey)?
    /// The path from `$` to the root (the index of a stream's value).
    let prefix: [PathStep]
    /// How many steps lead here from the root: the containers around it.
    let depth: Int

    init(prefix: [PathStep]) {
        parent = nil
        step = nil
        key = nil
        self.prefix = prefix
        depth = 0
    }

    init(_ parent: Place, _ step: PathStep?, _ key: (any CodingKey)?) {
        self.parent = parent
        self.step = step
        self.key = key
        prefix = []
        depth = parent.depth + (step == nil ? 0 : 1)
    }

    var path: [PathStep] {
        var steps: [PathStep] = []
        var place: Place? = self
        while let p = place {
            if let step = p.step { steps.append(step) }
            if p.parent == nil { steps += p.prefix.reversed() }
            place = p.parent
        }
        return steps.reversed()
    }

    var codingPath: [any CodingKey] {
        var keys: [any CodingKey] = []
        var place: Place? = self
        while let p = place {
            if let key = p.key { keys.append(key) }
            place = p.parent
        }
        return keys.reversed()
    }

    /// Whether the place is inside a `Secret`.
    var inSecret: Bool { secret || (parent?.inSecret ?? false) }
    var secret = false

    /// An error here, at this place's path.
    @inline(never)
    func fail(_ code: HausError.Code, _ message: String, at step: PathStep? = nil) -> HausError {
        if inSecret { return HausError(.invalidSecret, "the secret doesn't fit its Swift type", path: secretPath) }
        return HausError(code, message, path: pathString(path + (step.map { [$0] } ?? [])))
    }

    /// The path of the outermost secret around this place.
    var secretPath: String {
        var place: Place? = self
        var outer = self
        while let p = place {
            if p.secret { outer = p }
            place = p.parent
        }
        return pathString(outer.path)
    }

    /// `error`, thrown by Swift code (a conformance) at this place, as a ``HausError``.
    @inline(never)
    func converted(_ error: any Error) -> HausError {
        if let error = error as? HausError { return error }
        let message: String
        switch error {
        case DecodingError.keyNotFound(let key, _):
            return fail(.missingField, "the Swift type needs the field \(quoteForMessage(key.stringValue))")
        case DecodingError.typeMismatch(let type, let context), DecodingError.valueNotFound(let type, let context):
            message = "the Swift type \(type) doesn't fit: \(context.debugDescription)"
        case DecodingError.dataCorrupted(let context):
            message = context.debugDescription
        case EncodingError.invalidValue(_, let context):
            message = context.debugDescription
        default:
            message = "\(error)"
        }
        return fail(.typeMismatch, message)
    }
}
