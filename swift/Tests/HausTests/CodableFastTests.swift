import Foundation
import Testing

@testable import Haus

/// Where the coders go without a decoder or an encoder for a value, or look
/// for a field in the likely place first: the same values, errors and coding
/// paths as anywhere else.
struct CodableFastTests {
    static func type(_ definition: String) throws -> SchemaType {
        try HausSchema(parsing: "type T = " + definition).type("T")
    }

    struct Fields: Codable, Equatable {
        var a: Int?
        var b: String?
        var c: Double?
        var d: [String]?
    }

    @Test func fieldsInAnyOrder() throws {
        let type = try Self.type("{ x?: Int, d?: Array String, c?: Maybe Float64, b: Maybe String, a?: Int }")
        let all = Fields(a: 1, b: "s", c: 0.5, d: ["p"])
        for text in [
            #"{ a: 1, b: Some("s"), c: Some(0.5), d: ["p"] }"#,
            #"{ d: ["p"], x: 2, c: Some(0.5), b: Some("s"), a: 1 }"#,
            #"{ b: Some("s"), y: 0, d: ["p"], a: 1, c: Some(0.5) }"#,
        ] {
            #expect(try type.decode(Fields.self, fromText: text) == all)
        }
        #expect(try type.decode(Fields.self, fromText: "{ c: None, b: None }") == Fields())
        #expect(try type.encode(Fields()) == parse("{ b: None }"))
        #expect(try type.encode(all) == parse(#"{ a: 1, b: Some("s"), c: Some(0.5), d: ["p"] }"#))
    }

    @Test func errorsOfPlainItems() throws {
        func error<T: Decodable>(_ type: T.Type, _ definition: String, _ text: String) throws -> HausError? {
            let schemaType = try Self.type(definition)
            return thrown(HausError.self) { try schemaType.decode(type, fromText: text) }
        }
        let tooLarge = try error([[Int]].self, "Array (Array Int)", "[[1], [2, 99999999999999999999]]")
        #expect(tooLarge?.code == .outOfRange && tooLarge?.path == "$[1][1]")
        let notInt = try error([String: Int].self, "Map Float64", "{ a: 1, b: 1.5 }")
        #expect(notInt?.code == .typeMismatch && notInt?.path == "$.b")
        let none = try error([String].self, "Array (Maybe String)", #"[Some("a"), None]"#)
        #expect(none?.code == .typeMismatch && none?.path == "$[1]")
        // Tags are strings too, and floats may be tags.
        #expect(try Self.type("Array < A | B >").decode([String].self, fromText: "[A, B]") == ["A", "B"])
        #expect(try Self.type("Array Float64").decode([Double].self, fromText: "[1, Infinity]") == [1, .infinity])
    }

    @Test func plainItemsAtSecretsAreRefused() throws {
        for (definition, text) in [
            ("Array (Secret String)", #"["sk-1"]"#), ("Secret (Array String)", #"["sk-1"]"#),
        ] {
            let type = try Self.type(definition)
            let error = thrown(HausError.self) { try type.decode([String].self, fromText: text) }
            #expect(error?.code == .typeMismatch && error?.message.contains("sk-1") == false)
            #expect(thrown(HausError.self) { try type.encode(["sk-1"]) }?.code == .cannotEncode)
            #expect(thrown(HausError.self) { try type.encode(["sk-1"], revealSecrets: true) }?.code == .typeMismatch)
        }
        let map = thrown(HausError.self) {
            try Self.type("Map (Secret String)").decode([String: String].self, fromText: #"{ k: "sk-1" }"#)
        }
        #expect(map?.code == .typeMismatch && map?.path == "$.k")
    }

    struct Loud: SchemaCodec {
        let typeID = "prelude#String"
        func decode(_ value: HausValue) throws -> String {
            guard case .string(let s) = value else { throw CocoaError(.coderInvalidValue) }
            return s.uppercased()
        }
        func encode(_ s: String) throws -> HausValue { .string(s.lowercased()) }
    }

    @Test func codecsOfItemsRun() throws {
        let schema = try HausSchema(parsing: "type L = Array String\ntype M = Map String").with(codec: Loud())
        #expect(try schema.type("L").decode([String].self, fromText: #"["a"]"#) == ["A"])
        #expect(try schema.type("M").decode([String: String].self, fromText: #"{ k: "a" }"#) == ["k": "A"])
        #expect(try schema.type("L").encode(["A"]) == parse(#"["a"]"#))
        #expect(try schema.type("M").encode(["k": "A"]) == parse(#"{ k: "a" }"#))
    }

    /// The coding path and the path of an error thrown there.
    struct Where: Decodable {
        init(from decoder: any Decoder) throws {
            let path = decoder.codingPath.map { "\($0.stringValue)|\($0.intValue ?? -1)" }
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: path.joined(separator: " ")))
        }
    }

    @Test func codingPathsInMaps() throws {
        let type = try Self.type("Map (Array Int)")
        let error = thrown(HausError.self) { try type.decode([String: [Where]].self, fromText: "{ \"7\": [1] }") }
        #expect(error?.message == "7|7 Index 0|0" && error?.path == #"$["7"][0]"#)
    }

    struct AnyKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(_ name: String) { stringValue = name }
        init?(stringValue: String) { self.init(stringValue) }
        init?(intValue: Int) { nil }
    }

    /// Writes every key twice, some of them as a nested container first or last.
    struct Rewritten: Encodable {
        let count: Int
        func encode(to encoder: any Encoder) throws {
            var fields = encoder.container(keyedBy: AnyKey.self)
            var list = fields.nestedUnkeyedContainer(forKey: AnyKey("list"))
            var lost = fields.nestedUnkeyedContainer(forKey: AnyKey("k0"))
            try lost.encode("lost")
            for i in 0..<count { try fields.encode(-1, forKey: AnyKey("k\(i)")) }
            for i in 0..<count { try fields.encode(i, forKey: AnyKey("k\(i)")) }
            try list.encode(1)
        }
    }

    @Test(arguments: [1, 9, 33, 100]) func rewrittenFields(_ count: Int) throws {
        let value = try Self.type("Any").encode(Rewritten(count: count))
        let expected = "{ list: [1], " + (0..<count).map { "k\($0): \($0)" }.joined(separator: ", ") + " }"
        #expect(try value == parse(expected) && value.extent == parse(expected).extent)
        #expect(value["k\(count - 1)"] == .number(HausNumber(count - 1)))
    }

    /// An item is a level below its array, as with an encoder of its own.
    @Test func depthOfPlainItems() throws {
        let type = try Self.type("Array Int"), map = try Self.type("Map Int")
        for encode in [{ try type.encode([1], limits: $0) }, { try map.encode(["a": 1], limits: $0) }] {
            let encode: (Limits) throws -> HausValue = encode
            #expect(thrown(HausError.self) { try encode(Limits(maxDepth: 0)) }?.code == .nestingTooDeep)
            #expect(throws: Never.self) { try encode(Limits(maxDepth: 1)) }
        }
        let long = thrown(HausError.self) { try type.encode([123_456, 7], limits: Limits(maxTextLength: 8)) }
        #expect(long?.code == .textTooLong && long?.path == "$")
    }

    enum Acronym: Codable, Equatable { case url, httpError(code: Int), ok, plain }

    @Test func caseNamesOfCapitals() throws {
        let type = try Self.type("closed < URL | HTTPError { code: Int } | Ok | OK | Plain >")
        for (text, value) in [("URL", Acronym.url), ("HTTPError { code: 5 }", .httpError(code: 5)), ("Plain", .plain)] {
            #expect(try type.decode(Acronym.self, fromText: text) == value)
            #expect(try type.encode(value) == parse(text))
        }
        // Two tags of one name: the first.
        #expect(try type.encode(Acronym.ok) == .tag("Ok"))
        #expect(try type.decode(Acronym.self, fromText: "OK") == .ok)
    }
}
