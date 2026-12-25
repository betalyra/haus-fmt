// Codecs set on a compiled schema (spec §13.4, spec/packages.md §7): the
// application's Swift type for a named haus type, selected by the type's id.

/// A codec: the Swift type ``Host`` for the values of the haus type
/// ``typeID``, set on a compiled schema with ``HausSchema/with(codec:)``.
/// Where a `Decodable` type has a field of type `Host` at a value of that
/// type, the codec decodes it; where an `Encodable` one writes a `Host`
/// there, the codec encodes it.
///
/// ```swift
/// struct InstantAsDate: SchemaCodec {
///     let typeID = "std/time#Instant"
///     func decode(_ value: HausValue) throws -> Date { … }   // throws to reject the value
///     func encode(_ date: Date) throws -> HausValue { … }
/// }
/// let schema = try HausSchema.compile(sources).with(codec: InstantAsDate())
/// ```
///
/// A codec is handed the value the schema decoded, free of codecs: the
/// schema's rules have checked it, and a codec of a type inside it doesn't
/// change it; the value has its secrets in full. A codec chooses a host type
/// and carries no rules. It may reject more values than the rules, never
/// fewer: an error it throws is `codec-rejected` at the value's place, with
/// the message `type <id>: <the error>` (which leaves out the error if the
/// type holds a secret), the id as the error's `type` and the error as its
/// `underlyingError`; when encoding, `cannot-encode`. Codecs
/// whose `Host` is a type the coders read themselves (`String`, `Int`,
/// `Double`, `Bool`) don't run: Swift's synthesized conformances read those
/// without a codec's say.
public protocol SchemaCodec<Host>: Sendable {
    /// The Swift type the codec decodes to.
    associatedtype Host
    /// The id of the haus type (spec §13.3): `@haus-fmt/money@1#Money`,
    /// `std/time#Instant`, `prelude#Decimal`.
    var typeID: String { get }
    /// The Swift value of the value the schema decoded; an error rejects it.
    func decode(_ value: HausValue) throws -> Host
    /// The haus value of a Swift value; the schema then checks it.
    func encode(_ host: Host) throws -> HausValue
}

extension SchemaCodec {
    /// Whether the codec decodes to `T`.
    func decodes<T>(_ type: T.Type) -> Bool { Host.self == T.self }

    func decodeAny<T>(_ value: HausValue, as type: T.Type) throws -> T? { try decode(value) as? T }

    func encodeAny(_ x: Any) throws -> HausValue? {
        guard let host = x as? Host else { return nil }
        return try encode(host)
    }
}

/// A `T` decoded by the schema's codec for the type at `d` (its own id, or
/// one of the types it is defined as), if one decodes to `T`.
@inline(never)
func decodeWithCodec<T>(_ type: T.Type, _ d: SchemaDecoder, _ node: SchemaNode) throws -> T? {
    guard let codec = d.state.codecs(for: node).first(where: { $0.decodes(T.self) }) else { return nil }
    do {
        return try codec.decodeAny(d.value, as: T.self)
    } catch {
        throw d.rejection(codec.typeID, error)
    }
}

/// The value the schema's codec for the type at `e` writes for `x`, if one
/// takes `x`'s Swift type.
@inline(never)
func encodeWithCodec<T>(_ x: T, _ e: SchemaEncoder, _ node: SchemaNode) throws -> HausValue? {
    guard let codec = e.state.codecs(for: node).first(where: { $0.decodes(T.self) }) else { return nil }
    do {
        return try codec.encodeAny(x)
    } catch {
        throw e.place.fail(.cannotEncode, "type \(cutID(codec.typeID)): \(e.state.shown(error, node))")
    }
}
