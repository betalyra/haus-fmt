import Foundation
import Haus

// The typed tasks: one set of Swift types (gen/, written by ../../gen.ts) read
// and written with haus's Codable support and with JSONDecoder and JSONEncoder.
// The two formats spell a few parts differently (an enum's `in_progress` is the
// tag `InProgress`, a union's `"kind"` a tag too), which the types tell by a
// mark in the JSON coders' `userInfo`; haus's coders have none.

private let marked: [CodingUserInfoKey: any Sendable] = [CodingUserInfoKey(rawValue: "json")!: true]

/// One decoder and one encoder for every document, without a date, data or key
/// strategy; `/` is written as it is, as in the corpus.
let jsonDecoder: JSONDecoder = {
    let decoder = JSONDecoder()
    decoder.userInfo = marked
    return decoder
}()
let jsonEncoder: JSONEncoder = {
    let encoder = JSONEncoder()
    encoder.userInfo = marked
    encoder.outputFormatting = .withoutEscapingSlashes
    return encoder
}()

extension Decoder {
    var readsJSON: Bool { !userInfo.isEmpty }
}
extension Encoder {
    var writesJSON: Bool { !userInfo.isEmpty }
}

/// An enum whose raw values are the JSON strings, and whose tags are the haus schema's.
protocol TaggedEnum: Codable, RawRepresentable where RawValue == String {
    associatedtype Tag: RawRepresentable where Tag.RawValue == String
    init(_ tag: Tag)
    var tag: Tag { get }
}

extension TaggedEnum {
    init(from decoder: any Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let value = decoder.readsJSON ? Self(rawValue: text) : Tag(rawValue: text).map({ Self($0) }) else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "no case of \(Self.self): \(text)"))
        }
        self = value
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(encoder.writesJSON ? rawValue : tag.rawValue)
    }
}

/// A date or a date-time, kept as its text: haus's wrapper, whose rule the
/// schema has checked, and for JSON a string, which JSONDecoder doesn't check.
enum TimeText<Wrapper: Codable & RawRepresentable<String>>: Codable {
    case haus(Wrapper)
    case json(String)

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        self = decoder.readsJSON ? .json(try container.decode(String.self)) : .haus(try container.decode(Wrapper.self))
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .haus(let time): try container.encode(time)
        case .json(let text):
            if encoder.writesJSON { try container.encode(text) } else { try container.encode(Wrapper(rawValue: text)) }
        }
    }
}

typealias InstantText = TimeText<HausInstant>
typealias DateText = TimeText<HausDate>

/// A part without a type (`Any`): haus's own value, and for JSON, where
/// Foundation has no such type, the usual enum.
enum AnyPart: Codable {
    case haus(HausValue)
    case json(JSONValue)

    init(from decoder: any Decoder) throws {
        self = decoder.readsJSON ? .json(try JSONValue(from: decoder)) : .haus(try HausValue(from: decoder))
    }

    func encode(to encoder: any Encoder) throws {
        switch self {
        case .haus(let value): try value.encode(to: encoder)
        case .json(let value):
            if encoder.writesJSON { try value.encode(to: encoder) } else { try value.asHaus().encode(to: encoder) }
        }
    }
}

/// Any JSON. `Codable` can't ask what comes next, so it tries the types, the commonest first.
enum JSONValue: Codable {
    case null
    case string(String)
    case number(Double)
    case bool(Bool)
    case object([String: JSONValue])
    case array([JSONValue])

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let x = try? container.decode(String.self) {
            self = .string(x)
        } else if let x = try? container.decode(Double.self) {
            self = .number(x)
        } else if let x = try? container.decode(Bool.self) {
            self = .bool(x)
        } else if let x = try? container.decode([String: JSONValue].self) {
            self = .object(x)
        } else {
            self = .array(try container.decode([JSONValue].self))
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .string(let x): try container.encode(x)
        case .number(let x): try container.encode(x)
        case .bool(let x): try container.encode(x)
        case .object(let x): try container.encode(x)
        case .array(let x): try container.encode(x)
        }
    }

    /// The same value as haus imports it, for the checks.
    func asHaus() throws -> HausValue {
        switch self {
        case .null: .tag("None")
        case .string(let x): .string(x)
        case .number(let x): .number(try HausNumber("\(x)"))
        case .bool(let x): .tag(x ? "True" : "False")
        case .object(let x): .record(try HausRecord(x.map { ($0.key, try $0.value.asHaus()) }))
        case .array(let x): try .array(x.map { try $0.asHaus() })
        }
    }
}

/// Reads a document into the Swift type of its root.
typealias TypedReader = @Sendable (Document, SchemaType) throws -> any TypedDocument

/// A document's value of its Swift type, for the tasks. Each gives a size.
protocol TypedDocument {
    func readHaus() throws -> Int
    func readJSON() throws -> Int
    func writeHaus() throws -> Int
    func writeJSON() throws -> Int
    /// Whether an optional field that is `None` (`null`) was left out: nil is both that and no field.
    var dropsNone: Bool { get }
}

struct Typed<T: Codable>: TypedDocument {
    let document: Document
    let type: SchemaType
    /// The document read from haus and from JSON: equal, but a part without
    /// a type and a time (``AnyPart``, ``TimeText``) are what their format has for them.
    let haus: T
    let json: T
    let dropsNone: Bool

    /// Checks what is timed: both formats give the same value, which is the
    /// document's, and both write text that reads back as it. The values are
    /// compared as haus values, which the schema makes of the Swift ones.
    init(_ document: Document, _ type: SchemaType) throws {
        func same(_ what: String, _ a: HausValue, _ b: HausValue, noneDropped: Bool = false) throws -> Bool {
            var dropped = false
            guard equal(a, b, &dropped), noneDropped || !dropped else {
                throw Failure("\(document.id): \(what) as \(T.self): another value")
            }
            return dropped
        }
        let haus = try about("haus as \(T.self)") { try type.decode(T.self, from: parse(document.haus)) }
        let json = try about("JSON as \(T.self)") { try jsonDecoder.decode(T.self, from: document.json) }
        let value = try type.encode(haus)
        dropsNone = try same("haus", type.encode(type.decode(parse(document.haus))), value, noneDropped: true)
        _ = try same("JSON", value, type.encode(json))
        let hausText = try type.stringify(haus, minimised)
        _ = try same("haus written", value, type.encode(type.decode(T.self, from: parse(hausText))))
        let jsonText = try jsonEncoder.encode(json)
        _ = try same("JSON written", value, type.encode(jsonDecoder.decode(T.self, from: jsonText)))
        (self.document, self.type, self.haus, self.json) = (document, type, haus, json)
    }

    func readHaus() throws -> Int {
        try withExtendedLifetime(type.decode(T.self, from: parse(document.haus))) { 1 }
    }
    func readJSON() throws -> Int { try withExtendedLifetime(jsonDecoder.decode(T.self, from: document.json)) { 1 } }
    func writeHaus() throws -> Int { try type.stringify(haus, minimised).utf8.count }
    func writeJSON() throws -> Int { try jsonEncoder.encode(json).count }
}

/// Whether `b` is `a`: numbers by their `Double` (what the Swift types hold),
/// and a field of `a` that is `None` may be missing in `b`, which sets `dropped`.
private func equal(_ a: HausValue, _ b: HausValue, _ dropped: inout Bool) -> Bool {
    switch (a, b) {
    case (.number(let x), .number(let y)):
        return x == y || Double(x.literal) == Double(y.literal)
    case (.array(let x), .array(let y)):
        return equal(x.elements, y.elements, &dropped)
    case (.variant(let s, let x), .variant(let t, let y)):
        return s == t && equal(x.elements, y.elements, &dropped)
    case (.record(let x), .record(let y)):
        var missing = 0
        for (key, value) in x {
            if let other = y[key] {
                guard equal(value, other, &dropped) else { return false }
            } else {
                guard value == .tag("None") else { return false }
                missing += 1
            }
        }
        if missing > 0 { dropped = true }
        return x.count == y.count + missing
    default:
        return a == b
    }
}

private func equal(_ a: [HausValue], _ b: [HausValue], _ dropped: inout Bool) -> Bool {
    guard a.count == b.count else { return false }
    for (x, y) in zip(a, b) where !equal(x, y, &dropped) { return false }
    return true
}
