// The `Encoder` of typed values: a Swift value's `Encodable` conformance
// writes a haus value, built with its type, the mirror of Decoder.swift. The
// type decides what Swift's values become: `nil` is `None` for a `Maybe`
// and a missing field otherwise, a `String` is a tag for a variant, a
// `Double` a float in its one spelling (spec §15).
import Foundation

/// The value `x` writes with `encoder`. The recursion is this function (or
/// its copy in the keyed container's `encode(_:forKey:)`) and the
/// conformance's `encode(to:)`, so it only dispatches.
func encodeValue<T: Encodable>(_ x: T, _ encoder: SchemaEncoder) throws -> HausValue {
    if let special = try encodeSpecial(x, encoder) { return special }
    do {
        try x.encode(to: encoder)
        return try encoder.finish()
    } catch {
        throw encoder.converted(error)
    }
}

/// `x` at a `Maybe` or a `Secret`, a ``DecodedValue``, a ``HausValue``, a
/// ``HausNumber``, or a `std/uuid#Uuid` (`UUID`); nil for the others, whose
/// conformance encodes them (that of the `std/time` wrappers too). It fails
/// for a value deeper than the depth limit, before that is asked for its parts.
@inline(never)
func encodeSpecial<T: Encodable>(_ x: T, _ e: SchemaEncoder) throws -> HausValue? {
    guard e.depth <= e.state.limits.maxDepth else { throw e.tooDeep() }
    // The types are compared first: a cast that fails costs more.
    if T.self == DecodedValue.self { return (x as? DecodedValue)?.held }
    switch e.node?.resolved.kind {
    case .maybe(let element)?: return try encodeMaybe(x, e, element)
    case .secret(let item)?: return try encodeSecret(x, e, item)
    default:
        if !e.state.codecs.isEmpty, let node = e.node, let v = try encodeWithCodec(x, e, node) { return v }
        if T.self == HausValue.self { return x as? HausValue }
        if T.self == HausNumber.self { return (x as? HausNumber).map(HausValue.number) }
        if T.self == UUID.self, let u = x as? UUID, e.node?.isStdUuid == true {
            return .unchecked(HausTag(valid: "Uuid"), [.string(u.uuidString.lowercased())])
        }
        return try plainItems(x, e)
    }
}

/// The array of strings, `Double`s or `Int`s `x`, where the schema has an
/// array of just these and no codecs: as its conformance would write it, but
/// without an encoder for each item. Nil for any other.
private func plainItems<T>(_ x: T, _ e: SchemaEncoder) throws -> HausValue? {
    guard case .array(let element)? = e.node?.resolved.kind, case .builtin(let type) = element.resolved.kind,
        e.state.codecs.isEmpty, e.depth < e.state.limits.maxDepth
    else { return nil }
    let items: [HausValue]
    switch type {
    case .string where T.self == [String].self:
        items = (x as? [String] ?? []).map { .string($0) }
    case .float64 where T.self == [Double].self:
        items = (x as? [Double] ?? []).map { floatValue($0, .bits64) }
    case _ where type.isInteger && T.self == [Int].self:
        items = (x as? [Int] ?? []).map { .number(HausNumber($0)) }
    default: return nil
    }
    return try e.withinText(.unchecked(items))
}

/// `x` at a `Maybe`: `None` for a nil `Optional`, `Some(…)` otherwise.
@inline(never)
func encodeMaybe<T: Encodable>(_ x: T, _ e: SchemaEncoder, _ element: SchemaNode) throws -> HausValue {
    guard let optional = x as? any OptionalCoding else { return try some(x, e, element) }
    guard let wrapped = optional.wrapped as? any Encodable else { return .maybeNone }
    return try some(wrapped, e, element)
}

/// `Some(x)`, `x` written with the `Maybe`'s element type.
func some<T: Encodable>(_ x: T, _ e: SchemaEncoder, _ element: SchemaNode) throws -> HausValue {
    .maybeSome([try encodeValue(x, SchemaEncoder(element, e.state, at: e, .index(0), nil))])
}

extension HausValue {
    /// `None` and `Some(…)`, whose tags needn't be checked.
    fileprivate static var maybeNone: HausValue { .unchecked(HausTag(valid: "None"), []) }
    fileprivate static func maybeSome(_ args: [HausValue]) -> HausValue { .unchecked(HausTag(valid: "Some"), args) }
}

/// `x` at a `Secret a`: refused, whatever it is, unless secrets are revealed
/// (spec §15, "Encoding a secret"); then it must be a ``Secret``, whose
/// errors don't show the value.
@inline(never)
func encodeSecret<T: Encodable>(_ x: T, _ e: SchemaEncoder, _ item: SchemaNode) throws -> HausValue {
    guard e.state.revealSecrets else { throw e.fail(.cannotEncode, secretRefused) }
    guard x is any SecretCoding else { throw e.fail(.typeMismatch, secretNeeded) }
    let inside = SchemaEncoder(item, e.state, at: e, nil, nil)
    inside.secret = true
    do {
        try x.encode(to: inside)
        return try inside.finish()
    } catch {
        throw inside.fail(.invalidSecret, "")
    }
}

/// A scalar a Swift value writes.
enum Scalar {
    case bool(Bool)
    case string(String)
    case integer(HausNumber)
    case double(Double)
    case float(Float)
}

extension Place {
    /// The value of a scalar at the type `n`, at this place or `step` below
    /// it: a `Secret` needs a ``Secret`` (`type-mismatch`), or is refused where
    /// secrets aren't revealed, and a string for a variant must be a tag
    /// (`invalid-tag`).
    func scalarValue(
        _ s: Scalar, _ n: SchemaNode?, _ state: CodingState, at step: PathStep? = nil
    ) throws(HausError) -> HausValue {
        let v: HausValue?
        do {
            v = try scalarOf(s, n)
        } catch {
            throw fail(error.code, error.message, at: step)
        }
        guard let v else { throw plainSecret(n, state, at: step) }
        return v
    }

    /// The error of a scalar at a `Secret`, in the `Maybe`s of the type `n`.
    private func plainSecret(_ n: SchemaNode?, _ state: CodingState, at step: PathStep?) -> HausError {
        var secret = step.map { Place(self, $0, nil) } ?? self
        var kind = n?.resolved.kind
        while case .maybe(let element)? = kind {
            secret = Place(secret, .index(0), nil)
            kind = element.resolved.kind
        }
        return state.revealSecrets
            ? secret.fail(.typeMismatch, secretNeeded) : secret.fail(.cannotEncode, secretRefused)
    }
}

/// The value of a scalar at the type `n`; nil at a `Secret`, which needs a ``Secret``.
func scalarOf(_ s: Scalar, _ n: SchemaNode?) throws(HausError) -> HausValue? {
    let kind = n?.resolved.kind
    if case .maybe(let element)? = kind { return try scalarOf(s, element).map { .maybeSome([$0]) } }
    switch (s, kind) {
    case (_, .secret?): return nil
    case (.bool(let b), _): return .unchecked(HausTag(valid: b ? "True" : "False"), [])
    case (.string(let tag), .variant?): return .tag(try HausTag(tag))
    case (.string(let s), _): return .string(s)
    case (.integer(let n), _): return .number(n)
    case (.double(let d), .builtin(.float32)?): return floatValue(Double(Float(d)), .bits32)
    case (.double(let d), _): return floatValue(d, .bits64)
    case (.float(let f), .builtin(.float64)?): return floatValue(Double(f), .bits64)
    case (.float(let f), _): return floatValue(Double(f), .bits32)
    }
}

/// The encoder of one value: what its keyed, unkeyed or single-value
/// container wrote, made a value by ``finish()``. An encoder is the place
/// of its value (``Place``).
final class SchemaEncoder: Place, Encoder, SingleValueEncodingContainer {
    enum Stored {
        case nothing
        case value(HausValue)
        case fields(FieldsBox)
        case items(ItemsBox)
    }

    let node: SchemaNode?
    let state: CodingState
    var stored = Stored.nothing

    /// The encoder of a value at `step` (and `key`) from `parent`.
    init(_ node: SchemaNode?, _ state: CodingState, at parent: Place, _ step: PathStep?, _ key: (any CodingKey)?) {
        self.node = node
        self.state = state
        super.init(parent, step, key)
    }

    /// The encoder of a whole value.
    init(root node: SchemaNode?, _ state: CodingState) {
        self.node = node
        self.state = state
        super.init(prefix: [])
    }

    var place: Place { self }
    var userInfo: [CodingUserInfoKey: Any] { [:] }

    func store(_ v: HausValue) { stored = .value(v) }

    /// An encoder of another value at this place and type.
    var again: SchemaEncoder { SchemaEncoder(node, state, at: self, nil, nil) }

    func container<Key: CodingKey>(keyedBy: Key.Type) -> KeyedEncodingContainer<Key> {
        if case .fields(let box) = stored { return KeyedEncodingContainer(SchemaKeyedEncoding<Key>(self, box)) }
        let box = FieldsBox(node.map { FieldTypes(of: $0.resolved) } ?? .untyped)
        stored = .fields(box)
        return KeyedEncodingContainer(SchemaKeyedEncoding<Key>(self, box))
    }

    func unkeyedContainer() -> any UnkeyedEncodingContainer {
        if case .items(let box) = stored { return SchemaUnkeyedEncoding(self, box) }
        let box = ItemsBox(node?.resolved)
        stored = .items(box)
        return SchemaUnkeyedEncoding(self, box)
    }

    func singleValueContainer() -> any SingleValueEncodingContainer { self }

    // ── the single value ────────────────────────────────────────

    func encodeNil() throws {
        switch node?.resolved.kind {
        case nil, .builtin(.any)?: stored = .value(.maybeNone)
        default: throw place.fail(.typeMismatch, "nil for \(node?.described ?? "a value"), which isn't a Maybe")
        }
    }

    func scalar(_ s: Scalar) throws {
        stored = .value(try place.scalarValue(s, node, state))
    }

    func encode(_ value: Bool) throws { try scalar(.bool(value)) }
    func encode(_ value: String) throws { try scalar(.string(value)) }
    func encode(_ value: Double) throws { try scalar(.double(value)) }
    func encode(_ value: Float) throws { try scalar(.float(value)) }
    func encode(_ value: Int) throws { try scalar(.integer(HausNumber(value))) }
    func encode(_ value: Int8) throws { try scalar(.integer(HausNumber(value))) }
    func encode(_ value: Int16) throws { try scalar(.integer(HausNumber(value))) }
    func encode(_ value: Int32) throws { try scalar(.integer(HausNumber(value))) }
    func encode(_ value: Int64) throws { try scalar(.integer(HausNumber(value))) }
    func encode(_ value: UInt) throws { try scalar(.integer(HausNumber(value))) }
    func encode(_ value: UInt8) throws { try scalar(.integer(HausNumber(value))) }
    func encode(_ value: UInt16) throws { try scalar(.integer(HausNumber(value))) }
    func encode(_ value: UInt32) throws { try scalar(.integer(HausNumber(value))) }
    func encode(_ value: UInt64) throws { try scalar(.integer(HausNumber(value))) }
    func encode<T: Encodable>(_ value: T) throws { stored = .value(try encodeValue(value, again)) }

    /// The string, `Double` or `Int` `x` at `step`, whose type is `node`: as
    /// an encoder of its own would write it. Nil for any other `x`, and at a
    /// `Maybe`, a `Secret` and where the schema has codecs.
    @inline(never)
    func plain<T>(_ x: T, _ node: SchemaNode?, at step: PathStep?) throws -> HausValue? {
        let scalar: Scalar
        if T.self == String.self, let s = x as? String {
            scalar = .string(s)
        } else if T.self == Double.self, let d = x as? Double {
            scalar = .double(d)
        } else if T.self == Int.self, let i = x as? Int {
            scalar = .integer(HausNumber(i))
        } else {
            return nil
        }
        switch node?.resolved.kind {
        case .maybe?, .secret?: return nil
        default: break
        }
        guard state.codecs.isEmpty, depth < state.limits.maxDepth else { return nil }
        return try scalarValue(scalar, node, state, at: step)
    }

    // ── the value written ───────────────────────────────────────

    /// The value the containers wrote.
    func finish() throws -> HausValue {
        guard depth <= state.limits.maxDepth else { throw tooDeep() }
        switch stored {
        case .nothing: throw place.fail(.typeMismatch, "the Swift value wrote nothing")
        case .value(let v): return v
        case .items(let box): return try withinText(box.value)
        case .fields(let box): return try withinText(box.value(state, at: self))
        }
    }

    @inline(never)
    func tooDeep() -> HausError {
        place.fail(.nestingTooDeep, "nesting deeper than \(state.limits.maxDepth) levels")
    }

    /// A container built, within the text limit (spec §7.2): Swift objects
    /// can share parts, and one that is written again and again is stopped
    /// here, not once all of it is written. At `$`, the value given.
    func withinText(_ v: HausValue) throws(HausError) -> HausValue {
        try v.extent.checkLength(state.limits, path: "$")
        return v
    }
}

/// The types of the entries a keyed container writes.
enum FieldTypes {
    case shape(RecordShape)
    case element(SchemaNode)
    case each([SchemaNode])
    case variant(VariantShape)
    case untyped

    init(of resolved: SchemaNode) {
        switch resolved.kind {
        case .record(let shape): self = .shape(shape)
        case .map(let element): self = .element(element)
        case .variant(let shape): self = .variant(shape)
        default: self = .untyped
        }
    }

    /// The types of a case's payload.
    init(of c: CaseType) {
        switch c.payload {
        case .none: self = .each([])
        case .positional(let items): self = .each(items)
        case .record, .named: self = c.record.map { .shape($0) } ?? .untyped
        }
    }

    /// The type and the step of the entry `key`, a record's looked for from
    /// `next` on first, which is then the place after it.
    func entry(_ key: String, _ next: inout Int) -> (node: SchemaNode?, step: PathStep?) {
        switch self {
        case .shape(let shape):
            guard let i = shape.place(key, likely: next) else { return (nil, .key(key)) }
            next = i + 1
            return (shape.fields[i].type, .key(key))
        case .element(let element): return (element, .key(key))
        case .each(let items):
            guard let i = argumentIndex(key, items.count) else { return (nil, .key(key)) }
            return (items[i], .index(i))
        case .variant(let shape):
            return shape.cases.count == 1 ? FieldTypes(of: shape.cases[0]).entry(key, &next) : (nil, .key(key))
        case .untyped: return (nil, .key(key))
        }
    }
}

/// What a keyed container wrote.
final class FieldsBox {
    private let types: FieldTypes
    private var fields: [HausRecord.Field] = []
    /// Where each key is in `fields`.
    private var index = KeyIndex()
    /// The encoders of nested containers, whose values are not in their
    /// places in `fields` yet.
    private var open: [Int: SchemaEncoder] = [:]
    /// Where the field after the one written last is in the type: a Swift
    /// type mostly writes them in order.
    private var next = 0
    /// The case a Swift enum chose (`nestedContainer(keyedBy:forKey:)`).
    var chosen: Chosen?

    init(_ types: FieldTypes) { self.types = types }

    var count: Int { fields.count }
    var keys: some Sequence<String> { fields.lazy.map(\.key) }

    /// The type and the step of the entry `key`.
    func entry(_ key: String) -> (node: SchemaNode?, step: PathStep?) {
        types.entry(key, &next)
    }

    /// The case of a Swift enum's key: a case of the variant, `unknown`, or
    /// for a variant the type doesn't describe, a tag.
    func choice(_ name: String, _ state: CodingState) -> Chosen? {
        switch types {
        case .variant(let shape):
            if let c = state.caseOf(name, in: shape) { return Chosen(tag: c.tag, c, FieldsBox(FieldTypes(of: c))) }
        case .untyped:
            break
        default:
            return nil
        }
        return Chosen(tag: name == "unknown" ? nil : tagName(name), nil, FieldsBox(.untyped))
    }

    func set(_ key: String, _ value: HausValue) {
        if index.insert(key, after: fields) {
            fields.append((key, value))
        } else if let i = index.find(key, in: fields) {
            fields[i].value = value
            open[i] = nil
        }
    }

    /// Sets the entry `key` to what `encoder` will have written.
    func set(_ key: String, _ encoder: SchemaEncoder) {
        set(key, .maybeNone)
        open[index.find(key, in: fields) ?? 0] = encoder
    }

    /// Puts the values of nested containers in their places.
    private func finishOpen() throws {
        guard !open.isEmpty else { return }
        for (i, encoder) in open.sorted(by: { $0.key < $1.key }) { fields[i].value = try encoder.finish() }
        open = [:]
    }

    func value(_ i: Int) throws -> HausValue {
        try open[i]?.finish() ?? fields[i].value
    }

    /// The value written: a record, or a variant.
    func value(_ state: CodingState, at place: Place) throws -> HausValue {
        if let chosen { return try chosen.value(state, at: place) }
        switch types {
        case .variant(let shape):
            // A struct for a variant of one case: its payload.
            guard shape.cases.count == 1 else {
                throw place.fail(.typeMismatch, "a struct for \(shape.tagList): only a variant of one case can be one")
            }
            return try Chosen(tag: shape.cases[0].tag, shape.cases[0], self).value(state, at: place)
        case .shape(let shape): return .record(try record(filling: shape))
        default: return .record(try record(filling: nil))
        }
    }

    /// The fields as a record; with a shape, a `Maybe` field not written is `None`.
    func record(filling shape: RecordShape?) throws -> HausRecord {
        try finishOpen()
        guard let shape else { return HausRecord(fields, index) }
        for i in shape.fields.indices where !shape.fields[i].optional {
            if case .maybe = shape.fields[i].type.resolved.kind {
                let key = shape.fields[i].key
                if index.insert(key, after: fields) { fields.append((key, .maybeNone)) }
            }
        }
        return HausRecord(fields, index)
    }

    /// The written entry called `key`.
    func written(_ key: String) throws -> HausValue? {
        try index.find(key, in: fields).map(value)
    }
}

/// The case a Swift enum chose, and its payload.
struct Chosen {
    /// The tag; nil for `unknown`, whose `_0` is the whole value.
    let tag: String?
    let `case`: CaseType?
    let payload: FieldsBox

    init(tag: String?, _ c: CaseType?, _ payload: FieldsBox) {
        self.tag = tag
        self.case = c
        self.payload = payload
    }

    /// The variant, at `place`. A Swift case name that makes no tag fails
    /// with `invalid-tag` (spec §11).
    func value(_ state: CodingState, at place: Place) throws -> HausValue {
        guard let name = tag else { return try payload.written("_0") ?? .tag("None") }
        let tag: HausTag
        do {
            tag = try HausTag(name)
        } catch {
            throw place.fail(error.code, error.message)
        }
        switch self.case?.payload {
        case .none?: return .tag(tag)
        case .positional(let items)?: return .unchecked(tag, try arguments(items.count))
        case .record?, .named?:
            if let whole = try payload.written("_0") { return .unchecked(tag, [whole]) }
            return .unchecked(tag, [.record(try payload.record(filling: self.case?.record))])
        case nil:
            // A tag the type doesn't list: positional if every key is `_i`.
            if payload.count == 0 { return .tag(tag) }
            if payload.keys.allSatisfy({ $0.hasPrefix("_") }) {
                return .unchecked(tag, try arguments(payload.count))
            }
            return .unchecked(tag, [.record(try payload.record(filling: nil))])
        }
    }

    /// The `n` arguments of a positional case: `_0`, `_1`…, or the one labelled argument.
    func arguments(_ n: Int) throws -> [HausValue] {
        if n == 1, payload.count == 1 { return [try payload.value(0)] }
        return try (0..<n).compactMap { try payload.written("_\($0)") }
    }
}

// ── keyed containers ────────────────────────────────────────────

struct SchemaKeyedEncoding<Key: CodingKey>: KeyedEncodingContainerProtocol {
    let encoder: SchemaEncoder
    let box: FieldsBox

    init(_ encoder: SchemaEncoder, _ box: FieldsBox) {
        self.encoder = encoder
        self.box = box
    }

    var codingPath: [any CodingKey] { encoder.codingPath }

    mutating func scalar(_ s: Scalar, _ key: Key) throws {
        let (node, step) = box.entry(key.stringValue)
        box.set(key.stringValue, try encoder.place.scalarValue(s, node, encoder.state, at: step))
    }

    /// `nil` for a field: `None` for a `Maybe`, and otherwise no field.
    mutating func encodeNil(forKey key: Key) throws {
        guard case .maybe? = box.entry(key.stringValue).node?.resolved.kind else { return }
        box.set(key.stringValue, .maybeNone)
    }

    mutating func encode(_ value: Bool, forKey key: Key) throws { try scalar(.bool(value), key) }
    mutating func encode(_ value: String, forKey key: Key) throws { try scalar(.string(value), key) }
    mutating func encode(_ value: Double, forKey key: Key) throws { try scalar(.double(value), key) }
    mutating func encode(_ value: Float, forKey key: Key) throws { try scalar(.float(value), key) }
    mutating func encode(_ value: Int, forKey key: Key) throws { try scalar(.integer(HausNumber(value)), key) }
    mutating func encode(_ value: Int8, forKey key: Key) throws { try scalar(.integer(HausNumber(value)), key) }
    mutating func encode(_ value: Int16, forKey key: Key) throws { try scalar(.integer(HausNumber(value)), key) }
    mutating func encode(_ value: Int32, forKey key: Key) throws { try scalar(.integer(HausNumber(value)), key) }
    mutating func encode(_ value: Int64, forKey key: Key) throws { try scalar(.integer(HausNumber(value)), key) }
    mutating func encode(_ value: UInt, forKey key: Key) throws { try scalar(.integer(HausNumber(value)), key) }
    mutating func encode(_ value: UInt8, forKey key: Key) throws { try scalar(.integer(HausNumber(value)), key) }
    mutating func encode(_ value: UInt16, forKey key: Key) throws { try scalar(.integer(HausNumber(value)), key) }
    mutating func encode(_ value: UInt32, forKey key: Key) throws { try scalar(.integer(HausNumber(value)), key) }
    mutating func encode(_ value: UInt64, forKey key: Key) throws { try scalar(.integer(HausNumber(value)), key) }

    /// ``encodeValue(_:_:_:_:)``, inline: one frame per level.
    mutating func encode<T: Encodable>(_ value: T, forKey key: Key) throws {
        let name = key.stringValue
        let (node, step) = box.entry(name)
        if let v = try encoder.plain(value, node, at: step) { return box.set(name, v) }
        let child = SchemaEncoder(node, encoder.state, at: encoder, step, key)
        if let special = try encodeSpecial(value, child) {
            return box.set(name, special)
        }
        do {
            try value.encode(to: child)
            box.set(name, try child.finish())
        } catch {
            throw child.place.converted(error)
        }
    }

    /// An encoder for the field `key`.
    @inline(never)
    func fieldEncoder(_ key: Key) -> SchemaEncoder {
        let (node, step) = box.entry(key.stringValue)
        return SchemaEncoder(node, encoder.state, at: encoder, step, key)
    }

    /// A present optional value: at a `Maybe`, `Some` of it, also when it
    /// is itself an `Optional` (`Maybe (Maybe a)` and `T??`).
    mutating func encodeIfPresent<T: Encodable>(_ value: T?, forKey key: Key) throws {
        guard let value else { return }
        let child = fieldEncoder(key)
        let v =
            if case .maybe(let element)? = child.node?.resolved.kind {
                try some(value, child, element)
            } else {
                try encodeValue(value, child)
            }
        box.set(key.stringValue, v)
    }

    mutating func nestedContainer<NestedKey: CodingKey>(keyedBy keyType: NestedKey.Type, forKey key: Key)
        -> KeyedEncodingContainer<NestedKey>
    {
        if let chosen = box.choice(key.stringValue, encoder.state) {
            box.chosen = chosen
            return KeyedEncodingContainer(SchemaKeyedEncoding<NestedKey>(encoder, chosen.payload))
        }
        return child(key).container(keyedBy: keyType)
    }

    mutating func nestedUnkeyedContainer(forKey key: Key) -> any UnkeyedEncodingContainer {
        child(key).unkeyedContainer()
    }

    mutating func superEncoder() -> any Encoder { encoder }

    mutating func superEncoder(forKey key: Key) -> any Encoder { child(key) }

    /// An encoder for the field `key`, whose value it gives when the record is made.
    func child(_ key: Key) -> SchemaEncoder {
        let child = fieldEncoder(key)
        box.set(key.stringValue, child)
        return child
    }
}

// ── unkeyed containers ──────────────────────────────────────────

/// What an unkeyed container wrote: the items of an array, or the bytes of a
/// byte string.
final class ItemsBox {
    let element: SchemaNode?
    let isBytes: Bool
    var items: [HausValue] = []
    /// The encoders of nested containers, whose values are not in their
    /// places in `items` yet.
    var open: [(at: Int, encoder: SchemaEncoder)] = []
    var bytes: [UInt8] = []

    init(_ resolved: SchemaNode?) {
        switch resolved?.kind {
        case .array(let element)?:
            self.element = element
            isBytes = false
        case .builtin(.bytes)?:
            element = nil
            isBytes = true
        default:
            element = nil
            isBytes = false
        }
    }

    var count: Int { isBytes ? bytes.count : items.count }

    var value: HausValue {
        get throws {
            if isBytes { return .bytes(bytes) }
            for (i, encoder) in open { items[i] = try encoder.finish() }
            return .unchecked(items)
        }
    }
}

struct SchemaUnkeyedEncoding: UnkeyedEncodingContainer {
    let encoder: SchemaEncoder
    let box: ItemsBox

    init(_ encoder: SchemaEncoder, _ box: ItemsBox) {
        self.encoder = encoder
        self.box = box
    }

    var codingPath: [any CodingKey] { encoder.codingPath }
    var count: Int { box.count }

    mutating func append(_ s: Scalar) throws {
        guard !box.isBytes else { throw encoder.place.fail(.typeMismatch, "only UInt8 values make a byte string") }
        box.items.append(try encoder.place.scalarValue(s, box.element, encoder.state, at: .index(box.count)))
    }

    mutating func encodeNil() throws {
        guard !box.isBytes else { throw encoder.place.fail(.typeMismatch, "nil in a byte string") }
        box.items.append(.maybeNone)
    }

    mutating func encode(_ value: Bool) throws { try append(.bool(value)) }
    mutating func encode(_ value: String) throws { try append(.string(value)) }
    mutating func encode(_ value: Double) throws { try append(.double(value)) }
    mutating func encode(_ value: Float) throws { try append(.float(value)) }
    mutating func encode(_ value: Int) throws { try append(.integer(HausNumber(value))) }
    mutating func encode(_ value: Int8) throws { try append(.integer(HausNumber(value))) }
    mutating func encode(_ value: Int16) throws { try append(.integer(HausNumber(value))) }
    mutating func encode(_ value: Int32) throws { try append(.integer(HausNumber(value))) }
    mutating func encode(_ value: Int64) throws { try append(.integer(HausNumber(value))) }
    mutating func encode(_ value: UInt) throws { try append(.integer(HausNumber(value))) }
    mutating func encode(_ value: UInt16) throws { try append(.integer(HausNumber(value))) }
    mutating func encode(_ value: UInt32) throws { try append(.integer(HausNumber(value))) }
    mutating func encode(_ value: UInt64) throws { try append(.integer(HausNumber(value))) }

    mutating func encode(_ value: UInt8) throws {
        // Bytes, one at a time (`[UInt8]`, `Data`), without making numbers.
        guard box.isBytes else { return try append(.integer(HausNumber(value))) }
        box.bytes.append(value)
    }

    mutating func encode<T: Encodable>(_ value: T) throws {
        guard !box.isBytes else {
            guard let byte = value as? UInt8 else {
                throw encoder.place.fail(.typeMismatch, "only UInt8 values make a byte string")
            }
            return box.bytes.append(byte)
        }
        let v = try encoder.plain(value, box.element, at: .index(box.count)) ?? encodeValue(value, itemEncoder())
        box.items.append(v)
    }

    mutating func nestedContainer<NestedKey: CodingKey>(keyedBy keyType: NestedKey.Type)
        -> KeyedEncodingContainer<NestedKey>
    {
        child().container(keyedBy: keyType)
    }

    mutating func nestedUnkeyedContainer() -> any UnkeyedEncodingContainer { child().unkeyedContainer() }

    mutating func superEncoder() -> any Encoder { child() }

    func child() -> SchemaEncoder {
        let child = itemEncoder()
        box.open.append((box.items.count, child))
        box.items.append(.maybeNone)
        return child
    }

    /// An encoder for the next item.
    func itemEncoder() -> SchemaEncoder {
        SchemaEncoder(box.element, encoder.state, at: encoder, .index(box.count), IndexKey(box.count))
    }
}
