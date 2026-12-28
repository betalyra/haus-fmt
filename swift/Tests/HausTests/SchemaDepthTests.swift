import Haus
import Testing

/// The depth limit is that of the haus value (spec §7.3, §16 "Limits"),
/// whichever way a value holds another one, and however many brackets its
/// JSON has. Reading JSON, decoding, encoding and writing agree on it.
struct SchemaDepthTests {
    static let schema = """
        import std/time (Date)
        import std/uuid (Uuid)

        type Node = {
          int?: Int, date?: Date, uuid?: Uuid, any?: Any, record?: Node,
          maybe?: Maybe Node, twice?: Maybe (Maybe Node), array?: Array Node, map?: Map Node,
          maybeMap?: Maybe (Map Int), maybeAny?: Maybe Any, maybeArray?: Maybe (Array Int), box?: Maybe (Box Int),
          result?: Result Node Node, shape?: Shape, hidden?: Secret Node, maybeHidden?: Maybe (Secret Node),
        }
        type Box a = { value: a }
        type Shape = < Fields { node: Node } | Named Node | One (Map Int) | Two Int Node | Unit | ...More >
        type More = < Extra Int >
        """

    /// Values of `Node` and their depths.
    static let values: [(String, Int)] = [
        ("{}", 1), ("{ int: 1 }", 1), ("{ record: {} }", 2), (#"{ date: Date("2026-01-01") }"#, 2),
        (#"{ uuid: Uuid("01890a5d-ac96-774b-bcce-b302099a8057") }"#, 2), ("{ maybe: None }", 1),
        ("{ maybe: Some {} }", 2), ("{ maybe: Some { int: 1 } }", 2), ("{ maybe: Some { maybe: Some { int: 1 } } }", 3),
        ("{ twice: Some(None) }", 2), ("{ twice: Some(Some { int: 1 }) }", 3), ("{ array: [] }", 2),
        ("{ array: [{}] }", 3), ("{ map: {} }", 2), ("{ map: { k: {} } }", 3), ("{ maybeMap: Some { k: 1 } }", 2),
        ("{ maybeArray: Some([]) }", 3), ("{ box: Some { value: 1 } }", 2), ("{ result: Ok { int: 1 } }", 2),
        ("{ shape: Unit }", 1), ("{ shape: Fields { node: {} } }", 3), ("{ shape: Named {} }", 2),
        ("{ shape: Named { int: 1 } }", 2), ("{ shape: One { k: 1 } }", 2), ("{ shape: Extra(1) }", 2),
        ("{ shape: Two(1, {}) }", 3), ("{ shape: New }", 1), ("{ shape: New { x: 1 } }", 2), ("{ shape: New([]) }", 3),
        ("{ any: 1 }", 1), ("{ any: T }", 1), ("{ any: [] }", 2), ("{ any: {} }", 2), ("{ any: T { a: 1 } }", 2),
        ("{ any: T([]) }", 3), ("{ maybeAny: Some { a: 1 } }", 2), ("{ maybeAny: Some([]) }", 3),
        ("{ maybeAny: Some(T { a: 1 }) }", 3), ("{ hidden: { int: 1 } }", 2), ("{ maybeHidden: Some { int: 1 } }", 2),
    ]

    @Test(arguments: [1, 2, 3, 8]) func theLimitIsOfTheValue(_ limit: Int) throws {
        let type = try HausSchema(parsing: Self.schema).type("Node")
        let limits = Limits(maxDepth: limit)
        for (text, itsDepth) in Self.values {
            for depth in [limit, limit + 1] where depth >= itsDepth {
                let around = depth - itsDepth
                let v = try parse(
                    String(repeating: "{ record: ", count: around) + text + String(repeating: " }", count: around))
                let json = try type.toJSON(v, revealSecrets: true)
                // The level too many of `hidden` is inside the secret.
                let code: HausError.Code = text.contains("hidden:") ? .invalidSecret : .nestingTooDeep
                let runs: [(String, () throws -> HausValue)] = [
                    ("fromJSON", { try type.fromJSON(json, limits: limits).reveal() }),
                    ("fromJSONLines", { try type.fromJSONLines(json, limits: limits)[0].reveal() }),
                    ("decode", { try type.decode(v, limits: limits).reveal() }),
                    ("encode", { try type.encode(v, limits: limits, revealSecrets: true) }),
                    ("toJSON", { try parse(#"T("\#(type.toJSON(v, limits: limits, revealSecrets: true).count)")"#) }),
                ]
                for (name, run) in runs {
                    if depth == limit {
                        let out = try run()
                        #expect(name == "toJSON" || out == v, "\(name) \(text) at \(limit)")
                    } else {
                        #expect(thrown(HausError.self, "\(name) \(text)", run)?.code == code, "\(name) \(text)")
                    }
                }
            }
        }
    }

    /// `Some { … }` and the like nested to the supported depth, on a stack of 512 KiB.
    @Test(arguments: ["maybe: Some", "result: Ok", "shape: Named", "maybeHidden: Some", "maybeAny: Some"])
    func recordPayloadsOnASmallStack(_ link: String) throws {
        let n = Limits.maxSupportedDepth - 1
        let v = try parse(String(repeating: "{ \(link) ", count: n) + "{}" + String(repeating: " }", count: n))
        try onStack(kibibytes: 512) { () throws in
            let type = try HausSchema(parsing: Self.schema).type("Node")
            #expect(try type.decode(v) == v)
            let json = try type.toJSON(v, revealSecrets: true)
            #expect(try type.fromJSON(json) == v)
        }
    }

    /// What a secret holds may have no JSON form: then the error is at the
    /// secret and says nothing of it (spec §15, §16.3).
    @Test func secretWithoutJSONForm() throws {
        let type = try HausSchema(
            parsing: "type R = { s: Secret (Array Odd), o?: Odd }\ntype Odd = < Odd { _tag: Int } | Even >"
        ).type("R")
        let inside = thrown(HausError.self) {
            try type.toJSON(parse("{ s: [Even, Odd { _tag: 42 }] }"), revealSecrets: true)
        }
        #expect(inside?.code == .invalidSecret && inside?.path == "$.s" && inside?.message.contains("_tag") == false)
        let outside = thrown(HausError.self) {
            try type.toJSON(parse("{ s: [], o: Odd { _tag: 42 } }"), revealSecrets: true)
        }
        #expect(outside?.code == .noJsonForm && outside?.path == "$.o")
    }

    /// Four nested `Secret`s around a ruled variant with a long tag count the
    /// tag's characters once, not once per `Secret` wrapper.
    @Test func nestedSecretsDoNotOverchargeCharacters() throws {
        let longTag = "T" + String(repeating: "a", count: 300)
        let schema = """
            type T = < A >
              by "test"
              where tag is upper lower*
              ok A
              bad A1
            type R = Secret (Secret (Secret (Secret T)))
            """
        let type = try HausSchema(parsing: schema).type("R")
        let v = try parse(longTag)
        #expect(try type.decode(v).reveal() == v)
        let json = try type.toJSON(v, revealSecrets: true)
        #expect(try type.fromJSON(json).reveal() == v)
    }
}
