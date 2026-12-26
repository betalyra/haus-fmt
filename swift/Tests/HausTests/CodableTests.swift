import Foundation
import Testing

@testable import Haus

/// Swift's `Codable` types decoded from and encoded to haus values with a
/// schema type (Sources/Haus/Codable).
struct CodableTests {
    static let schema = try! HausSchema(
        parsing: """
            import std/time (Date, Instant)

            type Order = {
              id: Int,
              placed: Date,
              total: Decimal,
              weight: Float64,
              ratio: Float32,
              small: Int8,
              note?: String,
              gift: Maybe String,
              tags: Array String,
              stock: Map Int,
              raw: Bytes,
              extra: Any,
              status: Status,
              shape: Shape,
              key: Secret String,
              level: Level,
            }
            type Status = closed < Pending | Shipped { tracking: String } | Cancelled >
            type Shape = < Circle Float64 | Rect { w: Float64, h: Float64 } | Dot Disc >
            type Disc = { r: Float64 }
            type Level = closed < Debug | Info >
            type UserId = closed < UserId String >
            type Comment = closed < Comment { author: String, replies: Array Comment } >
            type Twice = { m: Maybe (Maybe Int) }
            type List = < Cons Int List | Nil >
            type Floats = Array Float64
            type Events = Stream Status
            """)

    struct Order: Codable, Equatable {
        let id: Int
        let placed: HausDate
        let total: HausNumber
        let weight: Double
        let ratio: Float
        let small: Int8
        let note: String?
        let gift: String?
        let tags: [String]
        let stock: [String: Int]
        let raw: [UInt8]
        let extra: HausValue
        let status: Status
        let shape: Shape
        let key: Secret<String>
        let level: Level
    }

    enum Status: Codable, Equatable {
        case pending
        case shipped(tracking: String)
        case cancelled
    }

    struct Disc: Codable, Equatable { let r: Double }

    enum Shape: Codable, Equatable {
        case circle(Double)
        case rect(w: Double, h: Double)
        case dot(Disc)
        case unknown(HausValue)
    }

    enum Level: String, Codable { case debug = "Debug", info = "Info" }

    static let orderText = """
        { id: 0x10, placed: Date("2026-11-13"), total: 19.90, weight: 0.10, ratio: 0.1, small: -5,
          gift: Some("card"), tags: ["a"], stock: { "pt-BR": 2 }, raw: x"0bff", extra: [Any, 1],
          status: Shipped { tracking: "DE-4711" }, shape: Dot { r: 1 }, key: "hunter2", level: Debug,
          ignored: 1 }
        """

    @Test func decodesAndEncodesBack() throws {
        let type = try Self.schema.type("Order")
        let order = try type.decode(Order.self, fromText: Self.orderText)
        #expect(order.id == 16)
        #expect(order.placed == HausDate(rawValue: "2026-11-13"))
        #expect(order.placed.rawValue == "2026-11-13")
        #expect(order.total.literal == "19.90")
        #expect(order.weight == 0.1)
        #expect(order.ratio == 0.1)
        #expect(order.note == nil && order.gift == "card")
        #expect(order.stock == ["pt-BR": 2] && order.raw == [0x0B, 0xFF])
        #expect(try order.extra == .array([.tag("Any"), 1]))
        #expect(order.status == .shipped(tracking: "DE-4711"))
        #expect(order.shape == .dot(Disc(r: 1)))
        #expect(order.key.reveal() == "hunter2" && "\(order.key)" == "<redacted>")
        #expect(order.level == .debug)
        // The secret is refused, at the secret, unless the program reveals secrets (spec §15).
        for error in [
            thrown(HausError.self) { try type.encode(order) },
            thrown(HausError.self) { try type.toJSON(order) },
            thrown(HausError.self) { try type.stringify(order) },
        ] {
            #expect(
                error?.code == .cannotEncode && error?.path == "$.key" && error?.message.contains("hunter2") == false)
        }
        // What the schema decodes, written back.
        #expect(try type.encode(order, revealSecrets: true) == type.decode(parse(Self.orderText)).reveal())
        #expect(try type.decode(Order.self, fromJSON: type.toJSON(order, revealSecrets: true)) == order)
        #expect(try type.stringify(order, revealSecrets: true).contains(#""hunter2""#))
    }

    @Test func variants() throws {
        let shape = try Self.schema.type("Shape")
        for (text, swift) in [
            ("Circle(1.5)", Shape.circle(1.5)), ("Rect { w: 1, h: 2 }", .rect(w: 1, h: 2)),
            ("Rect({ h: 2, w: 1 })", .rect(w: 1, h: 2)),
            ("Hexagon { sides: 6 }", .unknown(try parse("Hexagon { sides: 6 }"))),
        ] {
            #expect(try shape.decode(Shape.self, fromText: text) == swift)
            #expect(try shape.encode(swift) == shape.decode(parse(text)).value)
        }
        // Without `case unknown`, an unknown tag can't be kept.
        let status = try Self.schema.type("Shape")
        let error = thrown(HausError.self) { try status.decode(Status.self, fromText: "Hexagon") }
        #expect(error?.code == .unknownTag)
        let missing = thrown(HausError.self) { try status.decode(Status.self, fromText: "Circle(1)") }
        #expect(missing?.code == .typeMismatch)
    }

    /// A variant of one tag with one argument, or one record case, is a struct too.
    @Test func structsForOneCase() throws {
        struct UserId: Codable, Equatable { let value: String }
        struct Comment: Codable, Equatable {
            let author: String
            let replies: [Comment]
        }
        let id = try Self.schema.type("UserId")
        #expect(try id.decode(UserId.self, fromText: #"UserId("u1")"#) == UserId(value: "u1"))
        #expect(try id.encode(UserId(value: "u1")) == parse(#"UserId("u1")"#))
        let comment = try Self.schema.type("Comment")
        let text = #"Comment { author: "a", replies: [Comment { author: "b", replies: [] }] }"#
        let c = try comment.decode(Comment.self, fromText: text)
        #expect(c.replies[0].author == "b")
        #expect(try comment.stringify(c, FormatOptions(layout: .compact)) == text + "\n")
    }

    @Test func maybes() throws {
        struct Twice: Codable, Equatable { let m: Int?? }
        let type = try Self.schema.type("Twice")
        for (text, swift) in [
            ("{ m: None }", Twice(m: .none)), ("{ m: Some(None) }", Twice(m: .some(.none))),
            ("{ m: Some(Some(5)) }", Twice(m: 5)),
        ] {
            #expect(try type.decode(Twice.self, fromText: text) == swift)
            #expect(try type.encode(swift) == parse(text))
        }
    }

    @Test func errorsArePlaced() throws {
        let type = try Self.schema.type("Order")
        // The schema's own errors, as without Swift types.
        let schemaError = thrown(HausError.self) {
            try type.decode(Order.self, fromText: Self.orderText.replacingOccurrences(of: "-5", with: "300"))
        }
        #expect(schemaError?.code == .outOfRange)
        #expect(schemaError?.path == "$.small")
        // A Swift type that doesn't fit.
        struct Narrow: Codable { let tags: [Int] }
        let mismatch = thrown(HausError.self) { try type.decode(Narrow.self, fromText: Self.orderText) }
        #expect(mismatch?.code == .typeMismatch)
        #expect(mismatch?.path == "$.tags[0]")
        struct NeedsNote: Codable { let note: String }
        let missing = thrown(HausError.self) { try type.decode(NeedsNote.self, fromText: Self.orderText) }
        #expect(missing?.code == .missingField)
        #expect(missing?.path == "$")
        struct Plain: Codable { let key: String }
        let secret = thrown(HausError.self) { try type.decode(Plain.self, fromText: Self.orderText) }
        #expect(secret?.code == .typeMismatch)
        #expect(secret?.path == "$.key")
        struct Wrong: Codable { let key: Secret<Int> }
        let inside = thrown(HausError.self) { try type.decode(Wrong.self, fromText: Self.orderText) }
        #expect(inside?.code == .invalidSecret)
        #expect(inside?.path == "$.key")
        #expect(!(inside?.json.contains("hunter2") ?? true))
    }

    @Test func floats() throws {
        let type = try Self.schema.type("Floats")
        #expect(
            thrown(HausError.self) { try type.decode([Double].self, fromText: "[1e400]") }?.code == .outOfRange
        )
        let values = try type.decode([Double].self, fromText: "[NaN, NegInfinity, 0.1, -0]")
        #expect(values[0].isNaN && values[1] == -.infinity && values[2] == 0.1 && values[3].sign == .minus)
        #expect(try type.encode([.nan, .infinity, 0.1, 1e21]) == parse("[NaN, Infinity, 0.1, 1e21]"))
    }

    /// A codec (spec §13.4): a Swift type of the application's for a named type.
    @Test func codecs() throws {
        struct Cents: HausCodec, Equatable {
            static let hausTypeID = "./schema#Money"  // the schema is text (spec §13.3)
            enum Base: Codable { case money(HausNumber, String) }
            let cents: Int
            init(cents: Int) { self.cents = cents }
            init(hausBase: Base) throws {
                guard case .money(let amount, _) = hausBase,
                    let cents = Int(amount.literal.replacingOccurrences(of: ".", with: "")),
                    amount.literal.split(separator: ".").last?.count == 2
                else { throw HausCodecError("not two decimal places") }
                self.cents = cents
            }
            var hausBase: Base {
                .money(try! HausNumber("\(cents / 100).\(cents % 100 < 10 ? "0" : "")\(cents % 100)"), "EUR")
            }
        }
        struct Bill: Codable, Equatable { let total: Cents }
        let schema = try HausSchema(
            parsing: "type Money = closed < Money Decimal Currency >\ntype Currency = < >\ntype Bill = { total: Money }"
        )
        let bill = try schema.type("Bill")
        #expect(try bill.decode(Bill.self, fromText: "{ total: Money(44.40, EUR) }") == Bill(total: Cents(cents: 4440)))
        #expect(try bill.encode(Bill(total: Cents(cents: 4440))) == parse("{ total: Money(44.40, EUR) }"))
        let rejected = thrown(HausError.self) {
            try bill.decode(Bill.self, fromText: "{ total: Money(44.405, EUR) }")
        }
        #expect(rejected?.code == .codecRejected)
        #expect(rejected?.path == "$.total")
        #expect(rejected?.message == "type ./schema#Money: not two decimal places")
        // The codec's type id, a member of the JSON form, and its error as the cause, which is none.
        #expect(rejected?.type == "./schema#Money")
        #expect((rejected?.underlyingError as? HausCodecError).map { "\($0)" } == "not two decimal places")
        #expect(rejected?.json.contains(#""type":"./schema#Money""#) == true)
        let elsewhere = thrown(HausError.self) {
            try schema.type("Money").decode(Cents.Base.self, fromText: "1")
        }
        #expect(elsewhere?.code == .typeMismatch)
    }

    /// A codec's error when encoding is `cannot-encode`, at the place of
    /// the codec's type (spec §13.4).
    @Test func codecEncodeRejection() throws {
        struct Strict: HausCodec {
            static let hausTypeID = "prelude#Decimal"
            let value: HausNumber
            init(hausBase: HausNumber) { value = hausBase }
            var hausBase: HausNumber { get throws { throw HausCodecError("not this one") } }
        }
        struct Bill: Codable { let total: Strict }
        let schema = try HausSchema(parsing: "type Bill = { total: Decimal }")
        let error = thrown(HausError.self) {
            try schema.type("Bill").encode(Bill(total: Strict(hausBase: HausNumber(1))))
        }
        #expect(error?.code == HausError.Code.cannotEncode && error?.path == "$.total", "\(String(describing: error))")
    }

    /// Secrets stay hidden (spec §15): the generic decoder gives a
    /// `DecodedValue`, whose value it gives only when it holds no secret or
    /// when asked, and the schema writes one only when told to reveal
    /// secrets; none can be written by Foundation's `JSONEncoder`.
    @Test func secretsStayHidden() throws {
        let schema = try HausSchema(parsing: "type Config = { name: String, key: Secret String }")
        let type = try schema.type("Config")
        let decoded = try type.decode(parse(#"{ name: "a", key: "hunter2" }"#))
        #expect(decoded.value == nil && decoded["key"]?.value == nil && decoded["name"]?.value == "a")
        #expect(decoded["key"]?.reveal() == "hunter2" && decoded.secretPaths == ["$.key"])
        #expect("\(decoded)" == #"{ name: "a", key: <redacted> }"#)
        for shown in Self.shown(decoded) + Self.shown(decoded["key"]) + Self.shown(["a": decoded]) {
            #expect(!shown.contains("hunter2"), "\(shown)")
        }
        thrown(EncodingError.self) { try JSONEncoder().encode(decoded) }
        // With the schema too, a secret is refused (spec §15), at the secret, unless revealed.
        for error in [
            thrown(HausError.self) { try type.encode(decoded) },
            thrown(HausError.self) { try type.toJSON(decoded) },
            thrown(HausError.self) { try type.toJSONLines([decoded]) },
            thrown(HausError.self) { try type.encode(parse(#"{ name: "a", key: "hunter2" }"#)) },
        ] {
            #expect(error?.code == .cannotEncode && error?.message.contains("hunter2") == false)
            #expect(error?.path?.hasSuffix(".key") == true, "\(String(describing: error))")
        }
        #expect(try type.encode(decoded, revealSecrets: true) == parse(#"{ name: "a", key: "hunter2" }"#))
        #expect(try stringify(type.encode(decoded, revealSecrets: true)).contains(#""hunter2""#))
        #expect(try type.toJSON(decoded, revealSecrets: true) == #"{"name":"a","key":"hunter2"}"#)
        thrown(EncodingError.self) { try JSONEncoder().encode(["key": Secret("hunter2")]) }
    }

    /// What Swift shows of a value: interpolated, for debugging, dumped.
    static func shown(_ x: Any?) -> [String] {
        var dumped = ""
        dump(x, to: &dumped)
        return ["\(x ?? "nil")", String(reflecting: x), dumped]
    }

    static let secretsSchema = """
        type S = {
          maybe?: Maybe (Secret String), some?: Maybe (Secret { a: String }), result?: Result (Secret Int32) String,
          list?: Array (Secret String), map?: Map (Secret String), box?: Box, open?: < Key (Secret String) >,
          deep?: Maybe (Array { k: Secret String }), nested?: Secret (Secret String), closed?: closed < Pin (Secret Int32) >,
        }
        type Box = < One (Map (Secret String)) | Named Rec | Two Int32 (Secret String) >
        type Rec = { k: Secret String, n: Int32 }
        """

    /// A secret inside another tag, an array, a map or a record is hidden
    /// wherever it stands, read from haus or from JSON, in what is printed and
    /// in what a Swift type can take (spec §15, "Secrets").
    @Test func secretsInsideOtherTypes() throws {
        let type = try HausSchema(parsing: Self.secretsSchema).type("S")
        let cases: [(haus: String, json: String, shown: String, paths: [String])] = [
            (#"{ maybe: Some("sk-1") }"#, #"{"maybe":"sk-1"}"#, "{ maybe: Some(<redacted>) }", ["$.maybe[0]"]),
            (#"{ some: Some { a: "sk-1" } }"#, #"{"some":{"a":"sk-1"}}"#, "{ some: Some(<redacted>) }", ["$.some[0]"]),
            (
                "{ result: Err(771) }", #"{"result":{"_tag":"Err","value":771}}"#, "{ result: Err(<redacted>) }",
                ["$.result[0]"]
            ),
            (
                #"{ list: ["sk-1", "sk-2"] }"#, #"{"list":["sk-1","sk-2"]}"#, "{ list: [<redacted>, <redacted>] }",
                ["$.list[0]", "$.list[1]"]
            ),
            (
                #"{ map: { "a b": "sk-1" } }"#, #"{"map":{"a b":"sk-1"}}"#, #"{ map: { "a b": <redacted> } }"#,
                [#"$.map["a b"]"#]
            ),
            (
                #"{ box: One { a: "sk-1" } }"#, #"{"box":{"_tag":"One","value":{"a":"sk-1"}}}"#,
                "{ box: One { a: <redacted> } }", ["$.box[0].a"]
            ),
            (
                #"{ box: Named { k: "sk-1", n: 1 } }"#, #"{"box":{"_tag":"Named","k":"sk-1","n":1}}"#,
                "{ box: Named { k: <redacted>, n: 1 } }", ["$.box.k"]
            ),
            (
                #"{ box: Two(1, "sk-1") }"#, #"{"box":{"_tag":"Two","values":[1,"sk-1"]}}"#,
                "{ box: Two(1, <redacted>) }", ["$.box[1]"]
            ),
            (
                #"{ open: Key("sk-1") }"#, #"{"open":{"_tag":"Key","value":"sk-1"}}"#, "{ open: Key(<redacted>) }",
                ["$.open[0]"]
            ),
            (
                #"{ deep: Some([{ k: "sk-1" }]) }"#, #"{"deep":[{"k":"sk-1"}]}"#, "{ deep: Some([{ k: <redacted> }]) }",
                ["$.deep[0][0].k"]
            ),
            (#"{ nested: "sk-1" }"#, #"{"nested":"sk-1"}"#, "{ nested: <redacted> }", ["$.nested"]),
        ]
        struct Whole: Codable { let decoded: DecodedValue }
        for (haus, json, shown, paths) in cases {
            for decoded in [try type.decode(parse(haus)), try type.fromJSON(json)] {
                #expect(decoded.description == shown)
                #expect(decoded.secretPaths == paths && decoded.value == nil, "\(haus)")
                #expect(try decoded == parse(haus), "\(haus)")
                for text in Self.shown(decoded) { #expect(!text.contains("sk-") && !text.contains("771"), "\(text)") }
                #expect(try type.toJSON(decoded, revealSecrets: true) == json)
            }
            // A field of a Swift type: a HausValue would show the secret.
            let plain = thrown(HausError.self) { try type.decode([String: HausValue].self, fromText: haus) }
            #expect(plain?.description.contains("sk-") == false, "\(String(describing: plain))")
            let kept = try type.decode([String: DecodedValue].self, fromText: haus)
            #expect(kept.values.allSatisfy { $0.hasSecrets }, "\(haus)")
            #expect(try type.encode(kept, revealSecrets: true) == parse(haus), "\(haus)")
        }
        // A String at a Maybe (Secret String), or at the secret, isn't given either.
        for text in [#"{ maybe: Some("sk-1") }"#, #"{ nested: "sk-1" }"#] {
            let error = thrown(HausError.self) { try type.decode([String: String].self, fromText: text) }
            #expect(error?.code == .typeMismatch && error?.description.contains("sk-") == false)
        }
    }

    /// What stands where the type has a `Secret` is one, wrapped or not: every
    /// encoder refuses it at the outermost `Secret`, and shows no part of it.
    @Test func plainValuesAtSecretsAreRefused() throws {
        struct Field<K: Codable>: Codable {
            var n = 1
            let k: K
        }
        struct Tree: Codable {
            var k: String?
            let kids: [Tree]
        }
        struct Inner<I: Codable>: Codable { let i: I }
        let schema = try HausSchema(
            parsing: """
                type Field = { n: Int, k: Secret String }
                type List = Array (Secret String)
                type Keys = Map (Secret String)
                type Perhaps = Maybe (Secret String)
                type Holder = { n: Int, k: Maybe (Maybe (Secret String)) }
                type Args = < Pair Int (Secret String) | Login { k: Secret String } >
                type Box a = { i: a }
                type Generic = Box (Secret String)
                type Tree = { k?: Secret String, kids: Array Tree }
                type Name = Secret String
                type Twice = Secret Name
                type Inner = { i: Secret (Map (Secret String)) }
                type Wrong = { n: Int, k: Secret Int }
                """)
        func refused(_ name: String, _ how: String, _ path: String, _ body: () throws -> some Any) {
            let error = thrown(HausError.self) { try body() }
            #expect(error?.code == .cannotEncode, "\(name), \(how)")
            #expect(error?.path == path, "\(name), \(how)")
            let text = "\(error?.description ?? "") \(error?.json ?? "") \(String(reflecting: error))"
            #expect(!text.contains("hunter2"), "\(name), \(how): \(text)")
        }
        for (name, text, path) in [
            ("Field", #"{ n: 1, k: "hunter2" }"#, "$.k"), ("List", #"["hunter2"]"#, "$[0]"),
            ("Keys", #"{ a: "hunter2" }"#, "$.a"), ("Perhaps", #"Some("hunter2")"#, "$[0]"),
            ("Args", #"Pair(1, "hunter2")"#, "$[1]"), ("Args", #"Login { k: "hunter2" }"#, "$.k"),
            ("Generic", #"{ i: "hunter2" }"#, "$.i"),
            ("Tree", #"{ kids: [{ kids: [] }, { k: "hunter2", kids: [] }] }"#, "$.kids[1].k"),
            ("Twice", #""hunter2""#, "$"), ("Inner", #"{ i: { hunter2: "hunter2" } }"#, "$.i"),
            ("Wrong", #"{ n: 1, k: "hunter2" }"#, "$.k"),
        ] {
            let (type, value) = (try schema.type(name), try parse(text))
            refused(name, "encode", path) { try type.encode(value) }
            refused(name, "toJSON", path) { try type.toJSON(value) }
            refused(name, "toJSON to", path) { try type.toJSON(value) { (_: [UInt8]) in } }
            refused(name, "toJSONLines", "$[0]" + path.dropFirst()) { try type.toJSONLines([value]) }
        }
        func typed(_ name: String, _ value: some Encodable, _ path: String) throws {
            let type = try schema.type(name)
            refused(name, "typed encode", path) { try type.encode(value) }
            refused(name, "typed stringify", path) { try type.stringify(value) }
            refused(name, "typed toJSON", path) { try type.toJSON(value) }
        }
        try typed("Field", Field(k: "hunter2"), "$.k")
        try typed("Wrong", Field(k: "hunter2"), "$.k")
        try typed("Wrong", Field(k: Secret("hunter2")), "$.k")
        try typed("Holder", Field(k: "hunter2"), "$.k[0][0]")
        try typed("Holder", Field(k: Secret("hunter2")), "$.k[0][0]")
        try typed("List", ["hunter2"], "$[0]")
        try typed("Keys", ["a": "hunter2"], "$.a")
        try typed("Perhaps", Optional("hunter2"), "$[0]")
        try typed("Generic", Inner(i: "hunter2"), "$.i")
        try typed("Tree", Tree(kids: [Tree(kids: []), Tree(k: "hunter2", kids: [])]), "$.kids[1].k")
        try typed("Twice", "hunter2", "$")
        try typed("Twice", Secret("hunter2"), "$")
        try typed("Inner", Inner(i: ["hunter2": "hunter2"]), "$.i")
        try typed("Inner", Inner(i: ["hunter2": Secret("hunter2")]), "$.i")
    }

    /// A value found where a type that holds a secret is expected may be the
    /// secret without its wrapper: an error names only its kind.
    @Test func forgottenWrappers() throws {
        let type = try HausSchema(parsing: Self.secretsSchema).type("S")
        for (haus, json) in [
            (#"{ maybe: "sk-1" }"#, #"{"maybe":1771}"#), ("{ maybe: Sk1 }", #"{"result":{"_tag":"Sk1"}}"#),
            (#"{ list: "sk-1" }"#, #"{"list":"sk-1"}"#), ("{ closed: Sk1 }", #"{"closed":{"_tag":"Sk1","value":1}}"#),
            (#"{ closed: Pin("sk-1") }"#, #"{"closed":{"_tag":"Pin","value":"sk-1"}}"#),
            ("{ closed: Pin(1, 1771) }", #"{"closed":"sk-1"}"#), (#"{ map: "sk-1" }"#, #"{"map":["sk-1"]}"#),
            ("{ result: Err(Sk1) }", #"{"closed":{"_tag":1771}}"#),
            (#"{ box: Two("sk-1") }"#, #"{"box":{"_tag":"Two","values":["sk-1"]}}"#),
        ] {
            for error in [
                thrown(HausError.self) { try type.decode(parse(haus)) },
                thrown(HausError.self) { try type.encode(parse(haus), revealSecrets: true) },
                thrown(HausError.self) { try type.fromJSON(json) },
            ] {
                let text = "\(error?.description ?? "") \(error?.json ?? "")"
                #expect(!text.contains("sk-1") && !text.contains("Sk1") && !text.contains("1771"), "\(haus): \(text)")
            }
        }
    }

    @Test func streams() throws {
        let events = try Self.schema.type("Events")
        #expect(try events.decodeAll(Status.self, from: parseAll("Pending, Cancelled,")) == [.pending, .cancelled])
        let error = thrown(HausError.self) {
            try events.decodeAll(Level.self, from: parseAll("Pending, Shipped { tracking: \"x\" },"))
        }
        #expect(error?.path?.hasPrefix("$[") == true)
    }

    @Test func caseNames() {
        #expect(
            ["Shipped", "URL", "HTTPError", "NaN", "A", "UserId", "ID2"].map(caseName) == [
                "shipped", "url", "httpError", "naN", "a", "userId", "id2",
            ])
    }

    // ── R8: distinct default host types & opt-in lossy codecs ───

    @Test func strictHausNumberAndDecimal() throws {
        // Exact normalized spellings are accepted by make(_:) and init?(rawValue:).
        for good in ["0", "-0", "19.90", "19.9", "1e5", "1e-5", "1e0", "255", "-1234.560"] {
            let n = try HausNumber.make(good)
            #expect(n.rawValue == good)
            #expect(n.literal == good)
            #expect(HausNumber(rawValue: good) == n)
            #expect(HausDecimal(rawValue: good) == n)
        }
        // Scale and notation stay distinct (spec §2).
        #expect(try HausNumber.make("19.90") != HausNumber.make("19.9"))
        #expect(try HausNumber.make("1e2") != HausNumber.make("100"))
        #expect(try HausNumber.make("15e2") != HausNumber.make("1.5e3"))
        #expect(try HausNumber.make("-0") != HausNumber.make("0"))

        // Non-normalized spellings and invalid literals are rejected (no normalizing).
        for bad in ["1E+05", "1e+5", "1e05", "1e-0", "1_000", "0xFF", "0b101", "01", ".5", "+1", "1.", "", "abc"] {
            #expect(HausNumber(rawValue: bad) == nil, "\(bad)")
            let err = thrown(HausError.self, "\(bad)") { try HausNumber.make(bad) }
            #expect(err?.code == .invalidNumber, "\(bad)")
        }
    }

    @Test func timeWrapperTypes() throws {
        // All 8 std/time RawRepresentable structs: strict validation, no normalizing,
        // exact haus equality, schema round-trip, and Foundation JSON Codable.
        struct AllTime: Codable, Equatable {
            let date: HausDate
            let time: HausTime
            let dateTime: HausDateTime
            let instant: HausInstant
            let zoned: HausZonedDateTime
            let duration: HausDuration
            let yearMonth: HausYearMonth
            let zone: HausTimeZone
            let maybeDate: HausDate?
            let secretInstant: Secret<HausInstant>
        }

        let schema = try HausSchema(
            parsing: """
                import std/time (Date, Time, DateTime, Instant, ZonedDateTime, Duration, YearMonth, TimeZone)
                type AllTime = {
                  date: Date,
                  time: Time,
                  dateTime: DateTime,
                  instant: Instant,
                  zoned: ZonedDateTime,
                  duration: Duration,
                  yearMonth: YearMonth,
                  zone: TimeZone,
                  maybeDate: Maybe Date,
                  secretInstant: Secret Instant,
                }
                """)
        let allType = try schema.type("AllTime")
        let text = #"""
            {
              date: Date("0000-02-29"),
              time: Time("14:30:00.250"),
              dateTime: DateTime("2026-11-09T14:30:00.000"),
              instant: Instant("2026-11-09T14:30:00.250+00:00"),
              zoned: ZonedDateTime("2027-03-29T10:00:00+01:00[Foo/Bar]"),
              duration: Duration("PT0.000S"),
              yearMonth: YearMonth("0000-01"),
              zone: TimeZone("Europe/Lisbon"),
              maybeDate: Some(Date("2026-11-13")),
              secretInstant: Instant("2026-11-09T14:30:00Z"),
            }
            """#
        let decoded = try allType.decode(AllTime.self, fromText: text)
        #expect(decoded.date == (try HausDate.make("0000-02-29")))
        #expect(decoded.time == (try HausTime.make("14:30:00.250")))
        #expect(decoded.dateTime == (try HausDateTime.make("2026-11-09T14:30:00.000")))
        #expect(decoded.instant == (try HausInstant.make("2026-11-09T14:30:00.250+00:00")))
        #expect(decoded.zoned == (try HausZonedDateTime.make("2027-03-29T10:00:00+01:00[Foo/Bar]")))
        #expect(decoded.duration == (try HausDuration.make("PT0.000S")))
        #expect(decoded.yearMonth == (try HausYearMonth.make("0000-01")))
        #expect(decoded.zone == (try HausTimeZone.make("Europe/Lisbon")))
        #expect(decoded.maybeDate == HausDate(rawValue: "2026-11-13"))
        #expect(decoded.secretInstant.reveal() == HausInstant(rawValue: "2026-11-09T14:30:00Z"))

        // Round-trips losslessly (exact spelling preserved).
        #expect(try allType.encode(decoded, revealSecrets: true) == allType.decode(parse(text)).reveal())

        // Exact spelling equality: .250 != .25, Z != +00:00, PT0S != PT0.000S.
        #expect(try HausTime("14:30:00.250") != HausTime("14:30:00.25"))
        #expect(try HausInstant("2026-11-09T14:30:00Z") != HausInstant("2026-11-09T14:30:00+00:00"))
        #expect(try HausDuration("PT0S") != HausDuration("PT0.000S"))

        // Invalid spellings rejected by init(_:), make(_:), and init?(rawValue:).
        #expect(HausDate(rawValue: "2026-02-29") == nil)
        #expect((thrown(HausError.self) { try HausDate("2026-02-29") })?.code == .invalidTime)
        #expect(HausTime(rawValue: "23:59:60") == nil)
        #expect(HausDateTime(rawValue: "2026-11-09T14:30:00Z") == nil)
        #expect(HausInstant(rawValue: "2026-11-09T14:30:00-00:00") == nil)
        #expect(HausZonedDateTime(rawValue: "2024-01-01T00:00:00Z[Z]") == nil)
        #expect(HausDuration(rawValue: "-PT0S") == nil)
        #expect(HausYearMonth(rawValue: "2026-13") == nil)
        #expect(HausTimeZone(rawValue: "Z") == nil)

        // Plain String is rejected for std/time fields (distinct default host types).
        struct PlainDate: Codable { let date: String }
        let strErr = thrown(HausError.self) { try allType.decode(PlainDate.self, fromText: text) }
        #expect(strErr?.code == .typeMismatch && strErr?.path == "$.date")

        // Mismatched std/time wrapper is rejected.
        struct WrongTime: Codable { let date: HausInstant }
        let wrongErr = thrown(HausError.self) { try allType.decode(WrongTime.self, fromText: text) }
        #expect(wrongErr?.code == .typeMismatch && wrongErr?.path == "$.date")

        // Foundation JSONEncoder/JSONDecoder round-trip and validation.
        let json = try JSONEncoder().encode(try HausDate("2026-11-13"))
        #expect(try JSONDecoder().decode(HausDate.self, from: json) == HausDate("2026-11-13"))
        thrown(HausError.self) { try JSONDecoder().decode(HausDate.self, from: Data(#""2026-02-29""#.utf8)) }
    }

    @Test func uuidDefaultHostType() throws {
        struct Item: Codable, Equatable {
            let id: UUID
            let aliasId: UUID
            let optional: UUID?
            let secret: Secret<UUID>
            let list: [UUID]
        }

        let schema = try HausSchema(
            parsing: """
                import std/uuid (Uuid)
                type AliasId = Uuid
                type Item = {
                  id: Uuid,
                  aliasId: AliasId,
                  optional: Maybe Uuid,
                  secret: Secret Uuid,
                  list: Array Uuid,
                }
                """)
        let itemType = try schema.type("Item")
        let lower = "0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57"
        let nilUuid = "00000000-0000-0000-0000-000000000000"
        let maxUuid = "ffffffff-ffff-ffff-ffff-ffffffffffff"
        let text = #"""
            {
              id: Uuid("\#(lower)"),
              aliasId: Uuid("\#(nilUuid)"),
              optional: Some(Uuid("\#(maxUuid)")),
              secret: Uuid("\#(lower)"),
              list: [Uuid("\#(lower)"), Uuid("\#(maxUuid)")],
            }
            """#
        let item = try itemType.decode(Item.self, fromText: text)
        #expect(item.id == UUID(uuidString: lower))
        #expect(item.aliasId == UUID(uuidString: nilUuid))
        #expect(item.optional == UUID(uuidString: maxUuid))
        #expect(item.secret.reveal() == UUID(uuidString: lower))
        #expect(item.list == [UUID(uuidString: lower)!, UUID(uuidString: maxUuid)!])

        // Encoder MUST write lowercase hex (Foundation's UUID.uuidString is uppercase).
        let encoded = try itemType.encode(item, revealSecrets: true)
        #expect(encoded == (try itemType.decode(parse(text)).reveal()))
        let printed = try itemType.stringify(item, FormatOptions(layout: .compact), revealSecrets: true)
        #expect(printed.contains(#"Uuid("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57")"#))
        #expect(printed.contains(#"Uuid("ffffffff-ffff-ffff-ffff-ffffffffffff")"#))
        #expect(!printed.contains("0190C7A8"))

        // Plain String is rejected for std/uuid#Uuid.
        struct PlainId: Codable { let id: String }
        let err = thrown(HausError.self) { try itemType.decode(PlainId.self, fromText: text) }
        #expect(err?.code == .typeMismatch && err?.path == "$.id")
    }

    @Test func optInLossyFoundationCodecs() throws {
        // DecimalAsDecimal (lossy: drops scale, -0, notation)
        struct Prices: Codable, Equatable {
            let a: Decimal
            let b: Decimal
            let c: Decimal
        }
        let decSchema = try HausSchema(parsing: "type Prices = { a: Decimal, b: Decimal, c: Decimal }")
            .with(codec: DecimalAsDecimal())
        let pricesType = try decSchema.type("Prices")
        let prices = try pricesType.decode(Prices.self, fromText: "{ a: 19.90, b: -0, c: 1.5e3 }")
        #expect(prices.a == Decimal(string: "19.9")!)
        #expect(prices.b == Decimal(0))
        #expect(prices.c == Decimal(1500))
        let encodedPrices = try pricesType.encode(prices)
        #expect(encodedPrices == (try parse("{ a: 19.9, b: 0, c: 1500 }")))

        // Out-of-range exponent rejected with codec-rejected; NaN rejected on encode with cannot-encode.
        let overflow = thrown(HausError.self) {
            try pricesType.decode(Prices.self, fromText: "{ a: 1e200, b: 0, c: 0 }")
        }
        #expect(overflow?.code == .codecRejected && overflow?.path == "$.a" && overflow?.type == "prelude#Decimal")
        let nanErr = thrown(HausError.self) {
            try pricesType.encode(Prices(a: .nan, b: 0, c: 0))
        }
        #expect(nanErr?.code == .cannotEncode && nanErr?.path == "$.a")

        // InstantAsDate (lossy: offset -> Z, Double precision)
        struct Log: Codable, Equatable {
            let at: Date
            let epoch: Date
            let early: Date
        }
        let timeSchema = try HausSchema(
            parsing: "import std/time (Instant)\ntype Log = { at: Instant, epoch: Instant, early: Instant }"
        ).with(codec: InstantAsDate())
        let logType = try timeSchema.type("Log")
        let log = try logType.decode(
            Log.self,
            fromText: #"""
                {
                  at: Instant("2026-11-09T14:30:00.250+01:00"),
                  epoch: Instant("1970-01-01T00:00:00Z"),
                  early: Instant("0000-02-29T00:00:00Z"),
                }
                """#)
        #expect(log.epoch == Date(timeIntervalSince1970: 0))
        let encodedLog = try logType.encode(log)
        #expect(
            encodedLog
                == (try parse(
                    #"""
                    {
                      at: Instant("2026-11-09T13:30:00.25Z"),
                      epoch: Instant("1970-01-01T00:00:00Z"),
                      early: Instant("0000-02-29T00:00:00Z"),
                    }
                    """#)))

        // Dates outside 0000-9999 are rejected on encode with cannot-encode.
        let outOfRange = thrown(HausError.self) {
            try logType.encode(
                Log(
                    at: Date(timeIntervalSince1970: 300_000_000_000),
                    epoch: Date(timeIntervalSince1970: 0),
                    early: Date(timeIntervalSince1970: 0)))
        }
        #expect(outOfRange?.code == .cannotEncode && outOfRange?.path == "$.at")
    }

    /// Objects nested far deeper than the depth limit are refused before the
    /// encoder has gone into all of them, on a small stack.
    @Test func veryDeepObjects() throws {
        final class Chain: Encodable, Sendable {
            let next: [Chain]
            init(_ next: [Chain]) { self.next = next }
        }
        indirect enum List: Encodable { case cons(Int, List), `nil` }
        let schema = try HausSchema(parsing: "type Chain = { next: Array Chain }\ntype List = < Cons Int List | Nil >")
        try onStack(kibibytes: 512) { () throws in
            // Kept in a list, so that freeing them doesn't recurse either.
            var chains = [Chain([])]
            for _ in 0..<100_000 { chains.append(Chain([chains[chains.count - 1]])) }
            let error = thrown(HausError.self) { try schema.type("Chain").encode(chains[100_000]) }
            #expect(error?.code == .nestingTooDeep)
            while !chains.isEmpty { chains.removeLast() }
            var list = List.nil
            for i in 0..<300 { list = .cons(i, list) }
            let inList = thrown(HausError.self) { try schema.type("List").encode(list) }
            #expect(inList?.code == .nestingTooDeep)
        }
    }

    /// Objects that share parts are written again in each place: encoding stops
    /// at the first container over the text limit, not once all is written
    /// (spec §7.2, `limits.built.schema-place`): 2⁴⁰ values here.
    @Test(.timeLimit(.minutes(1))) func sharedObjectsStopAtTheTextLimit() throws {
        final class Tree: Encodable, Sendable {
            let kids: [Tree]
            init(_ kids: [Tree]) { self.kids = kids }
        }
        var tree = Tree([])
        for _ in 0..<40 { tree = Tree([tree, tree]) }
        let type = try HausSchema(parsing: "type Tree = { kids: Array Tree }").type("Tree")
        let error = thrown(HausError.self) { try type.encode(tree, limits: Limits(maxTextLength: 1000)) }
        #expect(error?.code == .textTooLong)
        #expect(error?.path == "$")
        let small = Tree([Tree([]), Tree([])])
        let most = Limits(maxTextLength: canonical(try parse("{ kids: [{ kids: [] }, { kids: [] }] }")).count + 2)
        #expect(throws: Never.self) { try type.encode(small, limits: most) }
        thrown(HausError.self) {
            try type.encode(small, limits: Limits(maxTextLength: most.maxTextLength - 1))
        }
    }

    /// A dictionary of many keys is encoded in linear time.
    @Test(.timeLimit(.minutes(1))) func manyKeys() throws {
        let type = try HausSchema(parsing: "type M = Map Int32").type("M")
        let many = Dictionary(uniqueKeysWithValues: (0..<100_000).map { ("k\($0)", $0) })
        guard case .record(let r) = try type.encode(many) else { Issue.record("not a record"); return }
        #expect(r.count == 100_000 && r["k77"] == 77)
    }
}

/// A codec's rejection, with its reason.
struct HausCodecError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
