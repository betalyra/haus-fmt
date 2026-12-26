// The `Decoder` of typed values: a decoded haus value and its type, read by
// a Swift type's `Decodable` conformance. Records are keyed containers;
// variants are keyed containers in the shape of Swift's synthesized enum
// conformances (one key, the case name, whose nested container holds the
// payload: a record case's fields, `_0`, `_1`… for positional arguments);
// arrays and byte strings unkeyed containers; the rest single values.
import Foundation

/// Decodes a `T` with `decoder`. The recursion is this function (or its
/// copy, ``Slot/decode(_:key:_:)``) and the conformance's
/// `init(from:)`, so it only dispatches: a debug build gives a function a
/// stack slot for every temporary, and values as deep as the depth limit
/// decode on the 512 KiB stack of a thread of Swift's concurrency pool.
func decodeValue<T: Decodable>(_ type: T.Type, _ decoder: SchemaDecoder) throws -> T {
    if let special = try decodeSpecial(type, decoder) { return special }
    do {
        return try T(from: decoder)
    } catch {
        throw decoder.converted(error)
    }
}

/// A `T` at a `Maybe` or a `Secret`, a ``DecodedValue``, a ``HausValue``, a
/// ``HausNumber``, or a `std/uuid#Uuid` (`UUID`); nil for the others, whose
/// conformance decodes them (that of the `std/time` wrappers too).
@inline(never)
func decodeSpecial<T: Decodable>(_ type: T.Type, _ d: SchemaDecoder) throws -> T? {
    if T.self == DecodedValue.self { return d.decodedValue as? T }
    switch d.node?.resolved.kind {
    case .maybe(let element)?: return try decodeMaybe(type, d, element)
    case .secret(let item)?: return try decodeSecret(type, d, item)
    case let kind:
        if !d.state.codecs.isEmpty, let node = d.node, let x = try decodeWithCodec(type, d, node) { return x }
        if T.self == HausValue.self { return try d.plainValue() as? T }
        if T.self == HausNumber.self { return try d.number() as? T }
        if T.self == UUID.self, d.node?.isStdUuid == true || isUntypedUuid(d.node, d.value) {
            return try d.uuid() as? T
        }
        if case .map(let element)? = kind, case .record(let fields) = d.value, let map = T.self as? any StringMap.Type {
            return try map.decode(fields, element, d) as? T
        }
        return nil
    }
}

private func isUntypedUuid(_ node: SchemaNode?, _ value: HausValue) -> Bool {
    switch node?.resolved.kind {
    case nil, .builtin(.any)?:
        if case .variant("Uuid", let args) = value, args.count == 1, case .string = args[0] { return true }
        return false
    default:
        return false
    }
}

/// A `T` at a `Maybe`: an `Optional` is nil for `None`; `Some(x)` is `x`.
@inline(never)
func decodeMaybe<T: Decodable>(_ type: T.Type, _ d: SchemaDecoder, _ element: SchemaNode) throws -> T {
    guard case .variant(let tag, let args) = d.value, args.count == 1, tag.name == "Some" else {
        guard let none = (T.self as? any OptionalCoding.Type)?.noValue as? T else {
            throw d.fail(.typeMismatch, "None, but the Swift type \(T.self) isn't Optional")
        }
        return none
    }
    return try decodeValue(type, SchemaDecoder(args[0], element, d.state, at: d, .index(0), nil))
}

/// A `T` at a `Secret a`: a ``Secret``, whose errors don't show the value.
@inline(never)
func decodeSecret<T: Decodable>(_ type: T.Type, _ d: SchemaDecoder, _ item: SchemaNode) throws -> T {
    guard T.self is any SecretCoding.Type else { throw d.fail(.typeMismatch, secretNeeded) }
    let inside = SchemaDecoder(d.value, item, d.state, at: d, nil, nil)
    inside.secret = true
    do {
        return try T(from: inside)
    } catch {
        throw inside.fail(.invalidSecret, "")
    }
}

/// The decoder of one value: its keyed, unkeyed or single-value container.
/// A decoder is the place of its value (``Place``), so that a value costs
/// one object.
final class SchemaDecoder: Place, Decoder, SingleValueDecodingContainer {
    let value: HausValue
    /// The value's type, as written (a reference is followed when needed,
    /// so that codecs see the type's id); nil if it has none (`Any`, the
    /// arguments of an unknown value).
    let node: SchemaNode?
    let state: CodingState
    /// The tag of a variant whose case the Swift type lacks, once its
    /// container found out.
    var missingCase: String?

    /// The decoder of `value`, at `step` (and `key`) from `parent`.
    init(
        _ value: HausValue, _ node: SchemaNode?, _ state: CodingState, at parent: Place, _ step: PathStep?,
        _ key: (any CodingKey)?
    ) {
        self.value = value
        self.node = node
        self.state = state
        super.init(parent, step, key)
    }

    /// The decoder of a whole value, whose path starts with `prefix`.
    init(root value: HausValue, _ node: SchemaNode?, _ state: CodingState, prefix: [PathStep]) {
        self.value = value
        self.node = node
        self.state = state
        super.init(prefix: prefix)
    }

    var place: Place { self }
    var userInfo: [CodingUserInfoKey: Any] { [:] }
    var slot: Slot { Slot(value: value, node: node, parent: place, step: nil) }

    func container<Key: CodingKey>(keyedBy: Key.Type) throws -> KeyedDecodingContainer<Key> {
        KeyedDecodingContainer(try SchemaKeyedDecoding<Key>(self))
    }

    func unkeyedContainer() throws -> any UnkeyedDecodingContainer {
        try SchemaUnkeyedDecoding(self)
    }

    func singleValueContainer() throws -> any SingleValueDecodingContainer { self }

    // ── the single value ────────────────────────────────────────

    func decodeNil() -> Bool { slot.isNone }
    func decode(_ type: Bool.Type) throws -> Bool { try slot.bool() }
    func decode(_ type: String.Type) throws -> String { try slot.string() }
    func decode(_ type: Double.Type) throws -> Double { try slot.float() }
    func decode(_ type: Float.Type) throws -> Float { try slot.float() }
    func decode(_ type: Int.Type) throws -> Int { try slot.integer() }
    func decode(_ type: Int8.Type) throws -> Int8 { try slot.integer() }
    func decode(_ type: Int16.Type) throws -> Int16 { try slot.integer() }
    func decode(_ type: Int32.Type) throws -> Int32 { try slot.integer() }
    func decode(_ type: Int64.Type) throws -> Int64 { try slot.integer() }
    func decode(_ type: UInt.Type) throws -> UInt { try slot.integer() }
    func decode(_ type: UInt8.Type) throws -> UInt8 { try slot.integer() }
    func decode(_ type: UInt16.Type) throws -> UInt16 { try slot.integer() }
    func decode(_ type: UInt32.Type) throws -> UInt32 { try slot.integer() }
    func decode(_ type: UInt64.Type) throws -> UInt64 { try slot.integer() }
    func decode<T: Decodable>(_ type: T.Type) throws -> T { try decodeValue(type, self) }

    /// The value with its type, for ``DecodedValue``: its secrets stay hidden.
    var decodedValue: DecodedValue { DecodedValue(held: value, node: node, types: state.types) }

    /// The value, for ``HausValue``, which can't hide a secret.
    func plainValue() throws -> HausValue {
        guard node?.holdsSecret != true || inSecret else {
            throw fail(.typeMismatch, "the type holds a secret, which a HausValue would show: use DecodedValue")
        }
        return value
    }

    /// The value as a number, for ``HausNumber``.
    func number() throws -> HausNumber { try slot.number() }

    /// The value as a `std/time` wrapper (`HausDate`, `HausInstant`, …).
    func time<T: HausTimeCoding>(_ type: T.Type) throws -> T {
        switch node?.resolved.kind {
        case .time(let name)?:
            guard name == T.hausTimeType,
                case .variant(let tag, let args) = value, tag.name == name,
                args.count == 1, case .string(let text) = args[0]
            else { throw slot.mismatch("\(T.self)") }
            return T(valid: text)
        case nil, .builtin(.any)?:
            guard case .variant(let tag, let args) = value, tag.name == T.hausTimeType,
                args.count == 1, case .string(let text) = args[0]
            else { throw slot.mismatch("\(T.self)") }
            do {
                return try T(text)
            } catch {
                throw place.fail(error.code, error.message)
            }
        default:
            throw slot.mismatch("\(T.self)")
        }
    }

    /// The value as a Foundation `UUID`, for `std/uuid#Uuid`.
    func uuid() throws -> UUID {
        guard case .variant("Uuid", let args) = value, args.count == 1, case .string(let text) = args[0],
            let u = UUID(uuidString: text), text == u.uuidString.lowercased()
        else { throw slot.mismatch("UUID") }
        return u
    }

    // ── codecs and errors ───────────────────────────────────────

    /// A codec's rejection of the value (spec §13.4): `codec-rejected`, with
    /// the codec's type id and its error as the cause, or `invalid-secret`
    /// inside a secret, with neither. For a type that holds a secret, which
    /// the codec's error may quote, the message leaves that out.
    func rejection(_ id: String, _ error: any Error) -> HausError {
        let failure = place.fail(.codecRejected, "type \(cutID(id)): \(state.shown(error, node))")
        return failure.code == .codecRejected ? failure.rejected(type: id, underlying: error) : failure
    }

    /// An error of a conformance, as a ``HausError`` at this value.
    @inline(never)
    override func converted(_ error: any Error) -> HausError {
        guard let tag = missingCase, !(error is HausError) else { return super.converted(error) }
        guard node?.holdsSecret != true else {
            return place.fail(.unknownTag, "the Swift type has no case for the tag found (not shown)")
        }
        if case .variant(let shape)? = node?.resolved.kind, shape.caseOf(tag) != nil {
            return place.fail(.typeMismatch, "the Swift type has no case \(state.name(tag)) for the tag \(tag)")
        }
        return place.fail(
            .unknownTag,
            "the tag \(tag) isn't a case of the Swift type: give it a case \(state.name(tag)), or a case unknown(HausValue) for every tag it lacks"
        )
    }
}

/// Fails unless `node` is the type of the codec `id` (spec §13.4).
func expectCodec(
    _ codec: Any.Type, _ id: String, _ node: SchemaNode?, _ state: CodingState, _ place: Place
) throws {
    guard node.map({ state.ids(of: $0).contains(id) }) != true else { return }
    throw place.fail(.typeMismatch, "\(codec) is the codec of \(id), but the type here is \(node?.described ?? "Any")")
}

/// The ids of a type (spec §13.3): a named type's, and those of the types it
/// is defined as (`type A = Money`).
func typeIDs(_ node: SchemaNode) -> [String] {
    var ids: [String] = []
    var node = node
    while case .ref(let inst) = node.kind {
        ids.append(inst.id)
        node = inst.body
    }
    switch node.kind {
    case .time(let name): ids.append("std/time#" + name)
    case .builtin(let b): ids.append("prelude#" + b.rawValue)
    default: break
    }
    return ids
}

// ── one value and its type ──────────────────────────────────────

/// A value to decode where a container is: its type, and the step to it.
struct Slot {
    let value: HausValue
    let node: SchemaNode?
    let parent: Place
    let step: PathStep?

    @inline(never)
    func fail(_ code: HausError.Code, _ message: String) -> HausError { parent.fail(code, message, at: step) }

    @inline(never)
    func mismatch(_ swift: String) -> HausError {
        guard let node else { return fail(.typeMismatch, "the Swift type \(swift) doesn't fit \(found(value))") }
        return fail(
            .typeMismatch,
            "the Swift type \(swift) doesn't fit \(found(value, for: node)), the type \(node.described)")
    }

    var isNone: Bool {
        guard case .variant(let tag, let args) = value, args.isEmpty, tag.name == "None" else { return false }
        switch node?.resolved.kind {
        case nil, .maybe?, .builtin(.any)?: return true
        default: return false
        }
    }

    /// The value under `Some` at a `Maybe`: what a Swift type that isn't
    /// `Optional` decodes.
    func present() throws -> HausValue {
        if case .secret? = node?.resolved.kind { throw fail(.typeMismatch, secretNeeded) }
        guard case .maybe(let element)? = node?.resolved.kind else { return value }
        guard case .variant(let tag, let args) = value, args.count == 1, tag.name == "Some" else {
            throw fail(.typeMismatch, "None, but the Swift type isn't Optional")
        }
        if case .secret = element.resolved.kind { throw fail(.typeMismatch, secretNeeded) }
        return args[0]
    }

    func string() throws -> String {
        switch try present() {
        case .string(let s): return s
        // A tag without payload (a closed enum, an unknown value).
        case .variant(let tag, let args) where args.isEmpty: return tag.name
        default: break
        }
        throw mismatch("String")
    }

    func bool() throws -> Bool {
        guard case .variant(let tag, let args) = try present(), args.isEmpty else { throw mismatch("Bool") }
        switch tag.name {
        case "True": return true
        case "False": return false
        default: throw mismatch("Bool")
        }
    }

    func number() throws -> HausNumber {
        guard case .number(let n) = try present() else { throw mismatch("HausNumber") }
        return n
    }

    func integer<T: FixedWidthInteger>() throws -> T {
        guard case .number(let n) = try present(), n.isInteger else { throw mismatch("\(T.self)") }
        guard let x = T(n.literal) else {
            throw fail(.outOfRange, "\(short(n.literal)) is out of the range of the Swift type \(T.self)")
        }
        return x
    }

    func float<T: BinaryFloatingPoint & LosslessStringConvertible>() throws -> T {
        switch try present() {
        case .number(let n):
            guard let x = T(n.literal), x.isFinite else {
                throw fail(.outOfRange, "\(short(n.literal)) is out of the range of the Swift type \(T.self)")
            }
            return x
        case .variant("NaN", let args) where args.isEmpty: return .nan
        case .variant("Infinity", let args) where args.isEmpty: return .infinity
        case .variant("NegInfinity", let args) where args.isEmpty: return -.infinity
        default: throw mismatch("\(T.self)")
        }
    }

    @inline(never)
    func decoder(key: (any CodingKey)?, _ state: CodingState) -> SchemaDecoder {
        SchemaDecoder(value, node, state, at: parent, step, key)
    }

    /// The value as a `T`, whose decoder, if it needs one, has the key `key`:
    /// a copy of ``decodeValue(_:_:)``, so that a level costs one frame.
    @inline(never)
    func decode<T: Decodable>(_ type: T.Type, key: @autoclosure () -> any CodingKey, _ state: CodingState) throws -> T {
        if isScalars, let x = plain(type, state) { return x }
        let child = decoder(key: key(), state)
        if let special = try decodeSpecial(type, child) { return special }
        do {
            return try T(from: child)
        } catch {
            throw child.converted(error)
        }
    }

    /// Whether the value may be ``plain(_:_:)``.
    private var isScalars: Bool {
        switch value {
        case .string, .number, .array: true
        default: false
        }
    }

    /// The value as a `T` that needs no decoder: a string, a number, or an
    /// array of them, that holds no secret, where the schema has no codecs.
    /// Nil for any other, which its decoder decodes, or refuses.
    @inline(never)
    func plain<T>(_ type: T.Type, _ state: CodingState) -> T? {
        guard state.codecs.isEmpty else { return nil }
        switch value {
        case .string(let s) where T.self == String.self:
            return holdsSecret ? nil : s as? T
        case .number(let n) where T.self == Double.self:
            return holdsSecret ? nil : plainDouble(n) as? T
        case .number(let n) where T.self == Int.self:
            return holdsSecret ? nil : plainInt(n) as? T
        case .array(let items) where T.self == [String].self:
            return holdsSecret ? nil : all(items) { if case .string(let s) = $0 { s } else { nil } } as? T
        case .array(let items) where T.self == [Double].self:
            return holdsSecret ? nil : all(items) { if case .number(let n) = $0 { plainDouble(n) } else { nil } } as? T
        case .array(let items) where T.self == [Int].self:
            return holdsSecret ? nil : all(items) { if case .number(let n) = $0 { plainInt(n) } else { nil } } as? T
        default:
            return nil
        }
    }

    private var holdsSecret: Bool { node?.holdsSecret == true }
}

private func plainDouble(_ n: HausNumber) -> Double? { Double(n.literal).flatMap { $0.isFinite ? $0 : nil } }
private func plainInt(_ n: HausNumber) -> Int? { n.integer() }

/// The items as `X`s, if all of them are.
private func all<X>(_ items: HausArray, _ plain: (HausValue) -> X?) -> [X]? {
    var out: [X] = []
    out.reserveCapacity(items.count)
    for item in items.elements {
        guard let x = plain(item) else { return nil }
        out.append(x)
    }
    return out
}

/// `[String: Value]`, which a map decodes as without a container: the values
/// its conformance would ask one for, with the same keys.
protocol StringMap {
    static func decode(_ fields: HausRecord, _ element: SchemaNode, _ d: SchemaDecoder) throws -> Self
}

extension Dictionary: StringMap where Key == String, Value: Decodable {
    static func decode(_ fields: HausRecord, _ element: SchemaNode, _ d: SchemaDecoder) throws -> Self {
        var out = Self(minimumCapacity: fields.count)
        for (key, value) in fields.fields {
            let slot = Slot(value: value, node: element, parent: d, step: .key(key))
            out[key] = try slot.decode(Value.self, key: key.codingKey, d.state)
        }
        return out
    }
}

// ── keyed containers ────────────────────────────────────────────

/// The entries a keyed container reads: a record's fields, or a variant's
/// arguments, with their types.
final class Entries {
    enum Source {
        case record(HausRecord)
        case args([HausValue])
    }

    enum Types {
        case shape(RecordShape)
        case element(SchemaNode)
        case each([SchemaNode])
        case untyped
    }

    let source: Source
    let types: Types
    /// What the key `_0` stands for if no entry has it: a record case's
    /// record (`case circle(Disc)`), or an unknown value (`case unknown(HausValue)`).
    let whole: (value: HausValue, node: SchemaNode?)?
    /// Where the fields after the ones found last are, in the record and in
    /// its type: a Swift type mostly asks for them in order.
    private var nextField = 0
    private var nextType = 0

    init(source: Source, types: Types, whole: (value: HausValue, node: SchemaNode?)? = nil) {
        self.source = source
        self.types = types
        self.whole = whole
    }

    static var none: Entries { Entries(source: .args([]), types: .untyped) }

    /// The entries of the arguments of a variant without a type.
    static func of(_ args: HausArguments) -> Entries {
        if args.count == 1, case .record(let r) = args[0] {
            return Entries(source: .record(r), types: .untyped, whole: (args[0], nil))
        }
        return Entries(source: .args(args.elements), types: .untyped)
    }

    /// The entry called `name`, for the keyed container of `decoder`.
    func slot(_ name: String, _ decoder: SchemaDecoder) -> Slot? {
        switch source {
        case .record(let r):
            if let i = r.place(name, likely: nextField) {
                nextField = i + 1
                return Slot(value: r.fields[i].value, node: type(name), parent: decoder, step: .key(name))
            }
            // The type most likely has the field, and the next one after it.
            nextType += 1
        case .args(let args):
            if let i = argumentIndex(name, args.count) {
                let node: SchemaNode? = if case .each(let items) = types, i < items.count { items[i] } else { nil }
                return Slot(value: args[i], node: node, parent: decoder, step: .index(i))
            }
        }
        guard name == "_0", let whole else { return nil }
        return Slot(value: whole.value, node: whole.node, parent: decoder, step: nil)
    }

    private func type(_ key: String) -> SchemaNode? {
        switch types {
        case .shape(let shape):
            guard let i = shape.place(key, likely: min(nextType, shape.fields.count)) else { return nil }
            nextType = i + 1
            return shape.fields[i].type
        case .element(let element): return element
        case .each, .untyped: return nil
        }
    }

    /// The names of the entries that are keys of the type `Key`.
    func keys<Key: CodingKey>(_: Key.Type) -> [Key] {
        switch source {
        case .record(let r): r.fields.compactMap { Key(stringValue: $0.key) }
        case .args(let args): args.indices.compactMap { Key(stringValue: "_\($0)") }
        }
    }
}

struct SchemaKeyedDecoding<Key: CodingKey>: KeyedDecodingContainerProtocol {
    let decoder: SchemaDecoder
    /// What `decode(_:forKey:)` reads: a record's fields, or a variant's
    /// payload (a struct decodes the record of a record case).
    let entries: Entries
    /// At a variant, its case.
    let variant: VariantCase?

    init(_ decoder: SchemaDecoder) throws {
        self.decoder = decoder
        if let fields = fieldEntries(decoder) {
            (entries, variant) = (fields, nil)
        } else {
            (entries, variant) = try keyedEntries(decoder, Key.self)
        }
    }

    init(_ decoder: SchemaDecoder, entries: Entries) {
        self.decoder = decoder
        self.entries = entries
        variant = nil
    }

    var codingPath: [any CodingKey] { decoder.codingPath }

    var allKeys: [Key] {
        if let key = variant?.key as? Key { return [key] }
        if case .variant(let tag, _) = decoder.value, decoder.missingCase == nil { decoder.missingCase = tag.name }
        return entries.keys(Key.self)
    }

    func contains(_ key: Key) -> Bool {
        entries.slot(key.stringValue, decoder) != nil || variant?.key.stringValue == key.stringValue
    }

    @inline(never)
    func slot(_ key: Key) throws -> Slot {
        guard let slot = entries.slot(key.stringValue, decoder) else {
            throw decoder.place.fail(
                .missingField, "the Swift type needs the field \(quoteForMessage(key.stringValue))")
        }
        return slot
    }

    /// The entry of an optional field; nil if there is none, or it is `None`.
    /// The key of a variant's case is no field.
    @inline(never)
    func optional(_ key: Key) throws -> Slot? {
        let name = key.stringValue
        guard let slot = entries.slot(name, decoder) else {
            return variant?.key.stringValue == name ? try self.slot(key) : nil
        }
        return slot.isNone ? nil : slot
    }

    func decodeNil(forKey key: Key) throws -> Bool { try slot(key).isNone }
    func decode(_ type: Bool.Type, forKey key: Key) throws -> Bool { try slot(key).bool() }
    func decode(_ type: String.Type, forKey key: Key) throws -> String { try slot(key).string() }
    func decode(_ type: Double.Type, forKey key: Key) throws -> Double { try slot(key).float() }
    func decode(_ type: Float.Type, forKey key: Key) throws -> Float { try slot(key).float() }
    func decode(_ type: Int.Type, forKey key: Key) throws -> Int { try slot(key).integer() }
    func decode(_ type: Int8.Type, forKey key: Key) throws -> Int8 { try slot(key).integer() }
    func decode(_ type: Int16.Type, forKey key: Key) throws -> Int16 { try slot(key).integer() }
    func decode(_ type: Int32.Type, forKey key: Key) throws -> Int32 { try slot(key).integer() }
    func decode(_ type: Int64.Type, forKey key: Key) throws -> Int64 { try slot(key).integer() }
    func decode(_ type: UInt.Type, forKey key: Key) throws -> UInt { try slot(key).integer() }
    func decode(_ type: UInt8.Type, forKey key: Key) throws -> UInt8 { try slot(key).integer() }
    func decode(_ type: UInt16.Type, forKey key: Key) throws -> UInt16 { try slot(key).integer() }
    func decode(_ type: UInt32.Type, forKey key: Key) throws -> UInt32 { try slot(key).integer() }
    func decode(_ type: UInt64.Type, forKey key: Key) throws -> UInt64 { try slot(key).integer() }

    func decodeIfPresent(_ type: Bool.Type, forKey key: Key) throws -> Bool? { try optional(key)?.bool() }
    func decodeIfPresent(_ type: String.Type, forKey key: Key) throws -> String? { try optional(key)?.string() }
    func decodeIfPresent(_ type: Double.Type, forKey key: Key) throws -> Double? { try optional(key)?.float() }
    func decodeIfPresent(_ type: Float.Type, forKey key: Key) throws -> Float? { try optional(key)?.float() }
    func decodeIfPresent(_ type: Int.Type, forKey key: Key) throws -> Int? { try optional(key)?.integer() }
    func decodeIfPresent(_ type: Int8.Type, forKey key: Key) throws -> Int8? { try optional(key)?.integer() }
    func decodeIfPresent(_ type: Int16.Type, forKey key: Key) throws -> Int16? { try optional(key)?.integer() }
    func decodeIfPresent(_ type: Int32.Type, forKey key: Key) throws -> Int32? { try optional(key)?.integer() }
    func decodeIfPresent(_ type: Int64.Type, forKey key: Key) throws -> Int64? { try optional(key)?.integer() }
    func decodeIfPresent(_ type: UInt.Type, forKey key: Key) throws -> UInt? { try optional(key)?.integer() }
    func decodeIfPresent(_ type: UInt8.Type, forKey key: Key) throws -> UInt8? { try optional(key)?.integer() }
    func decodeIfPresent(_ type: UInt16.Type, forKey key: Key) throws -> UInt16? { try optional(key)?.integer() }
    func decodeIfPresent(_ type: UInt32.Type, forKey key: Key) throws -> UInt32? { try optional(key)?.integer() }
    func decodeIfPresent(_ type: UInt64.Type, forKey key: Key) throws -> UInt64? { try optional(key)?.integer() }

    func decodeIfPresent<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T? {
        guard let slot = try optional(key) else { return nil }
        return try slot.decode(type, key: key, decoder.state)
    }

    func decode<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T {
        try slot(key).decode(type, key: key, decoder.state)
    }

    func nestedContainer<NestedKey: CodingKey>(keyedBy type: NestedKey.Type, forKey key: Key) throws
        -> KeyedDecodingContainer<NestedKey>
    {
        if let variant, variant.key.stringValue == key.stringValue {
            return KeyedDecodingContainer(SchemaKeyedDecoding<NestedKey>(decoder, entries: variant.entries))
        }
        return try slot(key).decoder(key: key, decoder.state).container(keyedBy: type)
    }

    func nestedUnkeyedContainer(forKey key: Key) throws -> any UnkeyedDecodingContainer {
        try slot(key).decoder(key: key, decoder.state).unkeyedContainer()
    }

    func superDecoder() throws -> any Decoder { decoder }

    func superDecoder(forKey key: Key) throws -> any Decoder { try slot(key).decoder(key: key, decoder.state) }
}

/// The case of the variant a keyed container is at: its key, and what the
/// case's nested container reads. An object without the container's `Key` as
/// a parameter, as the container's own properties are read faster that way.
final class VariantCase {
    let key: any CodingKey
    let entries: Entries

    init(_ key: any CodingKey, _ entries: Entries) {
        self.key = key
        self.entries = entries
    }
}

/// What a keyed container reads at a record or a map; nil at any other value.
private func fieldEntries(_ decoder: SchemaDecoder) -> Entries? {
    guard case .record(let r) = decoder.value else { return nil }
    switch decoder.node?.resolved.kind {
    case .record(let shape)?: return Entries(source: .record(r), types: .shape(shape))
    case .map(let element)?: return Entries(source: .record(r), types: .element(element))
    case nil, .builtin(.any)?: return Entries(source: .record(r), types: .untyped)
    default: return nil
    }
}

/// What a keyed container reads at a value that has no fields itself.
@inline(never)
func keyedEntries<Key: CodingKey>(_ decoder: SchemaDecoder, _: Key.Type) throws -> (Entries, VariantCase?) {
    let v = decoder.value
    switch (decoder.node?.resolved.kind, v) {
    case (.variant(let shape)?, .variant(let tag, let args)):
        guard let c = shape.caseOf(tag.name) else { return unknown(decoder, Key.self) }
        let payload = payloadEntries(c, args.elements, decoder.state)
        let key = Key(stringValue: decoder.state.name(tag.name)) ?? Key(stringValue: tag.name)
        return (payload, key.map { VariantCase($0, payload) })
    case (nil, .variant), (.builtin(.any)?, .variant):
        return unknown(decoder, Key.self)
    default:
        throw Slot(value: v, node: decoder.node, parent: decoder.place, step: nil).mismatch(
            "with keys \(Key.self)")
    }
}

/// The entries of a record case, a positional case or a tag without payload.
func payloadEntries(_ c: CaseType, _ args: [HausValue], _ state: CodingState) -> Entries {
    let node: SchemaNode
    switch c.payload {
    case .none: return .none
    case .positional(let items): return Entries(source: .args(args), types: .each(items))
    case .record: node = state.types.nodes[Int(c.payloadID)]
    case .named(let record): node = record
    }
    guard let whole = args.first, case .record(let r) = whole, let shape = c.record else { return .none }
    return Entries(source: .record(r), types: .shape(shape), whole: (whole, node))
}

/// A variant the type doesn't list (or has no type for): the case named for
/// its tag, or else `unknown`, whose `_0` is the whole value.
func unknown<Key: CodingKey>(_ decoder: SchemaDecoder, _: Key.Type) -> (Entries, VariantCase?) {
    guard case .variant(let tag, let args) = decoder.value else { return (.none, nil) }
    let payload = Entries.of(args)
    if let key = Key(stringValue: decoder.state.name(tag.name)) ?? Key(stringValue: tag.name) {
        return (payload, VariantCase(key, payload))
    }
    if let key = Key(stringValue: "unknown") {
        return (payload, VariantCase(key, Entries(source: .args([]), types: .untyped, whole: (decoder.value, nil))))
    }
    return (payload, nil)
}

// ── unkeyed containers ──────────────────────────────────────────

struct SchemaUnkeyedDecoding: UnkeyedDecodingContainer {
    let decoder: SchemaDecoder
    /// The items of an array, and their type.
    private let values: [HausValue]
    private let element: SchemaNode?
    /// The bytes of a byte string; nil at an array.
    private let bytes: [UInt8]?
    private let end: Int
    var currentIndex = 0

    init(_ decoder: SchemaDecoder) throws {
        self.decoder = decoder
        switch decoder.value {
        case .array(let items):
            switch decoder.node?.resolved.kind {
            case .array(let element)?: self.element = element
            case nil, .builtin(.any)?: element = nil
            default: throw decoder.slot.mismatch("with an unkeyed container")
            }
            (values, bytes, end) = (items.elements, nil, items.count)
        case .bytes(let bytes):
            (values, element, self.bytes, end) = ([], nil, bytes, bytes.count)
        default: throw decoder.slot.mismatch("with an unkeyed container")
        }
    }

    var codingPath: [any CodingKey] { decoder.codingPath }
    var count: Int? { end }
    var isAtEnd: Bool { currentIndex >= end }

    /// The next item, and moves past it.
    mutating func next() throws -> Slot {
        guard !isAtEnd else {
            throw decoder.place.fail(.typeMismatch, "the Swift type reads more than the \(end) items")
        }
        defer { currentIndex += 1 }
        let value = bytes.map { .number(HausNumber($0[currentIndex])) } ?? values[currentIndex]
        return Slot(value: value, node: element, parent: decoder, step: .index(currentIndex))
    }

    mutating func decodeNil() throws -> Bool {
        guard !isAtEnd, bytes == nil else { return false }
        let slot = Slot(value: values[currentIndex], node: element, parent: decoder, step: nil)
        if slot.isNone { currentIndex += 1 }
        return slot.isNone
    }

    mutating func decode(_ type: Bool.Type) throws -> Bool { try next().bool() }
    mutating func decode(_ type: String.Type) throws -> String { try next().string() }
    mutating func decode(_ type: Double.Type) throws -> Double { try next().float() }
    mutating func decode(_ type: Float.Type) throws -> Float { try next().float() }
    mutating func decode(_ type: Int.Type) throws -> Int { try next().integer() }
    mutating func decode(_ type: Int8.Type) throws -> Int8 { try next().integer() }
    mutating func decode(_ type: Int16.Type) throws -> Int16 { try next().integer() }
    mutating func decode(_ type: Int32.Type) throws -> Int32 { try next().integer() }
    mutating func decode(_ type: Int64.Type) throws -> Int64 { try next().integer() }
    mutating func decode(_ type: UInt.Type) throws -> UInt { try next().integer() }
    mutating func decode(_ type: UInt16.Type) throws -> UInt16 { try next().integer() }
    mutating func decode(_ type: UInt32.Type) throws -> UInt32 { try next().integer() }
    mutating func decode(_ type: UInt64.Type) throws -> UInt64 { try next().integer() }

    mutating func decode(_ type: UInt8.Type) throws -> UInt8 {
        // Bytes, one at a time (`[UInt8]`, `Data`), without making numbers.
        if let bytes, !isAtEnd {
            defer { currentIndex += 1 }
            return bytes[currentIndex]
        }
        return try next().integer()
    }

    mutating func decode<T: Decodable>(_ type: T.Type) throws -> T {
        let slot = try next()
        return try slot.decode(type, key: IndexKey(currentIndex - 1), decoder.state)
    }

    mutating func nestedContainer<NestedKey: CodingKey>(keyedBy type: NestedKey.Type) throws
        -> KeyedDecodingContainer<NestedKey>
    {
        let key = IndexKey(currentIndex)
        return try next().decoder(key: key, decoder.state).container(keyedBy: type)
    }

    mutating func nestedUnkeyedContainer() throws -> any UnkeyedDecodingContainer {
        let key = IndexKey(currentIndex)
        return try next().decoder(key: key, decoder.state).unkeyedContainer()
    }

    mutating func superDecoder() throws -> any Decoder {
        let key = IndexKey(currentIndex)
        return try next().decoder(key: key, decoder.state)
    }
}

/// The coding key of an item of an unkeyed container.
struct IndexKey: CodingKey {
    let index: Int
    var intValue: Int? { index }
    var stringValue: String { "Index \(index)" }
    init(_ index: Int) { self.index = index }
    init?(intValue: Int) { index = intValue }
    init?(stringValue: String) { nil }
}

/// The argument a key names: `_0`, `_1`…, or any label of a case's one argument.
func argumentIndex(_ name: String, _ count: Int) -> Int? {
    if name.hasPrefix("_"), let i = Int(name.dropFirst()), i >= 0, i < count, name == "_\(i)" { return i }
    return count == 1 && !name.hasPrefix("_") ? 0 : nil
}

/// The message for a Swift type other than ``Secret`` at a `Secret a`.
let secretNeeded = "a Secret a needs the Swift type Secret (spec §15)"

/// The message of an encoder that isn't told to reveal secrets, at one.
let secretRefused = "a Secret is written only with revealSecrets (spec §15)"
