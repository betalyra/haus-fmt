import Foundation
import Testing

@testable import Haus

/// The schema suite (test-suite/schema): every case on each schema file as
/// written and without its attributes, which must not change any result.
struct SchemaSuiteTests {
    static let dir = suite.appendingPathComponent("schema")

    static func schema(_ name: String, withoutAttributes: Bool) throws -> HausSchema {
        try HausSchema(
            bytes: read(dir.appendingPathComponent(name + ".schema.haus")),
            options: HausSchema.Options(withoutAttributes: withoutAttributes))
    }

    @Test(arguments: files(dir, ".schema.haus"), [false, true])
    func cases(_ name: String, withoutAttributes: Bool) throws {
        let schema = try Self.schema(name, withoutAttributes: withoutAttributes)
        let cases = SuiteCase.cases(in: Self.dir.appendingPathComponent(name + ".cases.haus"))
        #expect(!cases.isEmpty)
        for c in cases {
            let type = try schema.type(try #require(c.string("type")))
            let input = try #require(c.fields["input"])
            switch c.tag {
            case "Ok":
                let decoded = try type.decode(input)
                #expect(decoded.reveal() == c.fields["output"] ?? input, "\(c.testDescription)")
                // Encoding the result gives it back, its secrets in full.
                #expect(try type.encode(decoded, revealSecrets: true) == decoded.reveal(), "\(c.testDescription)")
                c.checkSecrets(decoded) { () throws(HausError) in _ = try type.encode(decoded) }
            case "Err":
                let error = thrown(HausError.self, "\(c.testDescription)") { try type.decode(input) }
                c.check(error)
                // Encoding fails alike (rule-rejected becomes cannot-encode).
                let encoding = thrown(HausError.self, "\(c.testDescription)") {
                    try type.encode(input, revealSecrets: true)
                }
                let wantEncode: HausError.Code? = error?.code == .ruleRejected ? .cannotEncode : error?.code
                #expect(encoding?.code == wantEncode && encoding?.path == error?.path, "\(c.testDescription)")
            default:
                Issue.record("unknown case \(c.tag)")
            }
        }
    }

    /// Every schema in test-suite/schema/invalid is rejected with the code in its .error file.
    @Test(arguments: files(dir.appendingPathComponent("invalid"), ".schema.haus"))
    func invalid(_ name: String) throws {
        let file = Self.dir.appendingPathComponent("invalid").appendingPathComponent(name)
        let code = readText(file.appendingPathExtension("error")).trimmingCharacters(in: .whitespacesAndNewlines)
        let error = thrown(HausError.self) {
            try HausSchema(bytes: read(file.appendingPathExtension("schema.haus")))
        }
        #expect(error?.code.rawValue == code, "\(String(describing: error))")
        #expect(error?.position != nil)
    }
}

/// The schema-based JSON suite (test-suite/json/schema-based.*), on the
/// schema as written and without its attributes.
struct SchemaJSONSuiteTests {
    static let dir = suite.appendingPathComponent("json")

    @Test(arguments: [false, true])
    func cases(withoutAttributes: Bool) throws {
        let schema = try HausSchema(
            bytes: read(Self.dir.appendingPathComponent("schema-based.schema.haus")),
            options: HausSchema.Options(withoutAttributes: withoutAttributes))
        let cases = SuiteCase.cases(in: Self.dir.appendingPathComponent("schema-based.cases.haus"))
        #expect(cases.count > 150)
        for c in cases {
            let type = try schema.type(try #require(c.string("type")))
            guard let text = c.string("json") else {
                // An `Err` with an `input`: it decodes, and can't be written.
                #expect(c.tag == "Err")
                let decoded = try type.decode(try #require(c.fields["input"]))
                c.check(Result { () throws(HausError) in _ = try type.toJSON(decoded, revealSecrets: true) }.failure)
                continue
            }
            let read = Result { () throws(HausError) in try type.fromJSON(text) }
            switch c.tag {
            case "Ok":
                let input = try #require(c.fields["input"])
                let decoded = try type.decode(input)
                let written = try type.toJSON(decoded, revealSecrets: true)
                #expect(sameJSON(written, text), "\(c.testDescription): wrote \(written)")
                c.checkSecrets(decoded) { () throws(HausError) in _ = try type.toJSON(decoded) }
                try checkRead(c, type, read, c.fields["output"] ?? input)
            case "Read":
                try checkRead(c, type, read, try #require(c.fields["output"]))
            case "Err":
                guard case .failure(let error) = read else {
                    Issue.record("\(c.testDescription): read \(read)")
                    continue
                }
                c.check(error)
            default:
                Issue.record("unknown case \(c.tag)")
            }
        }
    }

    /// The value read is a decoded value: encoding gives it back.
    func checkRead(
        _ c: SuiteCase, _ type: SchemaType, _ read: Result<DecodedValue, HausError>, _ want: HausValue
    ) throws {
        switch read {
        case .success(let v):
            #expect(try type.encode(v, revealSecrets: true) == want, "\(c.testDescription)")
            #expect(v.secretPaths == c.strings("secrets"), "\(c.testDescription)")
        case .failure(let e): Issue.record("\(c.testDescription): \(e)")
        }
    }
}

/// Typed streams (test-suite/stream/typed.schema.haus and typed.cases.haus,
/// spec §15 "Streams"): a `Stream a` type decodes the text's values as a
/// `StreamReader` reads them, each with `SchemaType.decode(_:index:)`, which
/// puts the item's index in an error's path;
/// any other type decodes the text's one value (`decodeAll` too: none, or
/// two or more, is `not-one-value` at `$`).
/// Encoding the decoded values gives `output` (an array for a stream).
struct TypedStreamSuiteTests {
    static let dir = suite.appendingPathComponent("stream")
    static let schema = try! HausSchema(bytes: read(dir.appendingPathComponent("typed.schema.haus")))
    static let cases = SuiteCase.cases(in: dir.appendingPathComponent("typed.cases.haus"))

    @Test func hasCases() {
        #expect(!Self.cases.isEmpty)
    }

    /// `Ok <canonical output>`, or `Err <code> <path>` (`-` without a path).
    static func want(_ c: SuiteCase) throws -> String {
        switch c.tag {
        case "Ok": return "Ok \(canonical(try #require(c.fields["output"])))"
        case "Err": return "Err \(try #require(c.string("code"))) \(try #require(c.string("path")))"
        default: fatalError("unknown case \(c.tag)")
        }
    }

    @Test(arguments: cases)
    func typed(_ c: SuiteCase) throws {
        let type = try Self.schema.type(try #require(c.string("type")))
        let text = StreamSuiteTests.text(.record(c.fields))
        let got: String
        do throws(HausError) {
            if type.isStream {
                // Item by item, as a stream is read: an item's error comes
                // before a syntax error in a later item.
                var reader = StreamReader()
                reader.push(text)
                reader.finish()
                var items: [HausValue] = []
                while let v = try reader.next() {
                    items.append(try type.encode(type.decode(v, index: items.count)))
                }
                got = "Ok \(canonical(try .array(items)))"
            } else {
                got = "Ok \(try canonical(type.encode(type.decodeAll(parseAll(bytes: text))[0])))"
            }
        } catch {
            got = "Err \(error.code.rawValue) \(error.path ?? "-")"
        }
        #expect(got == (try Self.want(c)), "got \(got)")
    }

    /// A type that isn't a `Stream` reads one value: none, or two, is
    /// `not-one-value` at the path `$`, as a value and as a Swift type.
    @Test(arguments: ["{ x: 1, y: 2 }, { x: 1, y: 2 }", ""])
    func notOneValue(_ text: String) throws {
        struct Point: Codable { let x: Int32, y: Int32 }
        let type = try Self.schema.type("Point")
        let error = thrown(HausError.self) { try type.decodeAll(parseAll(text)) }
        #expect(error?.code == .notOneValue && error?.path == "$", "\(String(describing: error))")
        let typed = thrown(HausError.self) { try type.decode(Point.self, fromText: text) }
        #expect(typed?.code == .notOneValue && typed?.path == "$", "\(String(describing: typed))")
    }
}

struct SchemaTests {
    /// Schemas the spec rejects (§13.3, §14), each with its code. A typed constant: written
    /// inline in `@Test(arguments:)`, the list takes the type checker too long.
    static let rejected: [(String, String)] = [
        ("type A = { x Int }", "schema-syntax"),
        ("type A = Strin", "unknown-type"),
        ("type A = Array", "wrong-arity"),
        ("type A = Int Int", "wrong-arity"),
        ("type A = { x: a }", "unknown-parameter"),
        ("type A a a = a", "invalid-parameter"),
        ("type A = _", "underscore-type"),
        ("type A = Int\ntype A = String", "duplicate-type"),
        ("type Int = String", "redefine-prelude"),
        ("type Stream = String", "redefine-prelude"),
        ("type A = { x: Int, x: String }", "duplicate-field"),
        ("type B = { x: Int }\ntype A = { x: String, ...B }", "duplicate-field"),
        ("type A = < X | X >", "duplicate-tag"),
        ("type B = < X >\ntype A = < ...B | X >", "duplicate-tag"),
        ("type B = { x: Int }\ntype A = < ...B >", "invalid-spread"),
        ("type B a = < X a >\ntype A = < ...B >", "invalid-spread"),
        ("type A = < ...String >", "invalid-spread"),
        ("type E = Stream Int\ntype A = < ...E >", "invalid-spread"),
        ("type A = < ...Nope >", "unknown-type"),
        ("type A = { ...A }", "spread-cycle"),
        ("type A = Array (Stream Int)", "misplaced-stream"),
        ("type E = Stream Int\ntype A = Array E", "misplaced-stream"),
        ("type A = Secret A", "unguarded-recursion"),
        ("type Id a = a\ntype A = Id A", "unguarded-recursion"),
        ("type L a = < Nil | Cons a (L (Array a)) >", "growing-recursion"),
        ("type A = { @deprecated(1) x: Int }", "attribute-arguments"),
        ("type A = { @deprecated() x: Int }", "attribute-arguments"),
        ("type A = { @deprecated(\"x\" x: Int }", "missing-comma"),
        ("@deprecated(\"a\"\ntype A = Int", "missing-comma"),
        ("type A = { @deprecated(\"\\q\") x: Int }", "invalid-escape"),
        ("/* never closed\ntype A = Int", "unterminated-comment"),
        ("// a \u{1b}[2J comment\ntype A = Int", "control-character"),
        ("// a \u{202e} comment\ntype A = Int", "bidi-control"),
        ("// a \u{2028} comment\ntype A = Int", "control-character"),
        ("/* a \u{2029} comment */ type A = Int", "control-character"),
        ("type A = { \"x\u{2028}\": Int }", "control-character"),
        ("type A = < | >", "schema-syntax"),
        ("type A = closed < | >", "schema-syntax"),
        ("type A = < | ", "schema-syntax"),
        ("type A open = Int", "schema-syntax"),
        ("type A a = open", "schema-syntax"),
        ("type A = Array open", "schema-syntax"),
        ("import ./a. (A)\ntype B = A", "schema-syntax"),
        ("import ../a./b (A)\ntype B = A", "schema-syntax"),
        ("import @a./b (A)\ntype B = A", "unknown-module"),
        ("type A = { @deprecated(\"\") x: Int }", "attribute-arguments"),
        ("type A = { @deprecated(\" \") x: Int }", "attribute-arguments"),
        ("type A = Int\nimport std/time (Date)", "schema-syntax"),
        ("fn f(x) = x\nimport std/time (Date)", "schema-syntax"),
        ("type A = Int\r", "lone-carriage-return"),
        ("type A = { \"x: Int }", "unterminated-string"),
        (
            "type A = " + String(repeating: "Array (", count: 200) + "Int" + String(repeating: ")", count: 200),
            "type-too-deep"
        ),
        ("import std/money (Money)\ntype A = Money", "unknown-module"),
        ("import std/geo (LatLng)\ntype A = LatLng", "unknown-module"),
        ("import std/time (Clock)\ntype A = Clock", "unknown-import"),
        ("import std/time (Date, Date)\ntype A = Date", "duplicate-import"),
        ("import std/time (Date)\ntype Date = Int", "duplicate-type"),
        ("import ./common (A)\ntype B = A", "import-unavailable"),
        ("import @acme/common (A)\ntype B = A", "import-not-found"),
        ("import @Acme/common (A)\ntype B = A", "unknown-module"),
        ("import acme (A)\ntype B = A", "schema-syntax"),
        // A file path has no `~` (grammar `path`); a package's version may, and is checked as one.
        ("import ./a~b (A)\ntype B = A", "schema-syntax"),
        ("import ../x~y (A)\ntype B = A", "schema-syntax"),
        ("import @a/b@1~x (A)\ntype B = A", "import-version"),
        ("type A = { ...r }", "row-parameter"),
        ("type A = closed < >", "closed-empty-variant"),
    ]

    @Test(arguments: rejected)
    func rejects(_ text: String, _ code: String) {
        let error = thrown(HausError.self) { try HausSchema(parsing: text) }
        #expect(error?.code.rawValue == code, "\(String(describing: error))")
        #expect(error?.position != nil)
    }

    @Test func invalidUTF8() {
        let error = thrown(HausError.self) { try HausSchema(bytes: Array("type A = ".utf8) + [0xFF]) }
        #expect(error?.code == .invalidUtf8)
    }

    @Test func versionDirective() {
        let cases: [(String, HausError.Code, SourcePosition)] = [
            ("#haus 2\ntype A = Int", .versionDirective, SourcePosition(line: 1, column: 1)),
            ("#haus2\ntype A = Int", .versionDirective, SourcePosition(line: 1, column: 1)),
            ("#hausfoo\ntype A = Int", .versionDirective, SourcePosition(line: 1, column: 1)),
            ("\u{FEFF}#haus 2\ntype A = Int", .versionDirective, SourcePosition(line: 1, column: 2)),
            ("#not-haus\ntype A = Int", .schemaSyntax, SourcePosition(line: 1, column: 1)),
            (" #haus 2\ntype A = Int", .schemaSyntax, SourcePosition(line: 1, column: 2)),
            ("// comment\n#haus 2\ntype A = Int", .schemaSyntax, SourcePosition(line: 2, column: 1)),
            ("@deprecated(#haus 2)\ntype A = Int", .expectedValue, SourcePosition(line: 1, column: 13)),
        ]
        for (text, code, pos) in cases {
            let error = thrown(HausError.self) { try HausSchema(parsing: text) }
            #expect(error?.code == code && error?.position == pos, "\(text): \(String(describing: error))")
        }
    }

    /// `./a~b` ends before the `~`, which the grammar's `path` doesn't have:
    /// the `(` is missing there.
    @Test func tildeEndsAFilePath() {
        let error = thrown(HausError.self) { try HausSchema(parsing: "import ./a~b (A)\ntype B = A") }
        #expect(error?.position == SourcePosition(line: 1, column: 11))
        #expect(error?.message.hasSuffix("found '~'") == true, "\(String(describing: error))")
    }

    @Test func spreads() throws {
        let schema = try HausSchema(
            parsing: """
                type UserEvent = < UserCreated { id: Int } | UserRenamed { id: Int, to: String } >
                type AppEvent = closed < ...UserEvent | Heartbeat >
                type ServerEvent = < ...UserEvent >
                type Base = { id: Int }
                type Person = closed { ...Base, name: String }
                type Alias = Base
                type Again = { ...Alias, more?: Int }
                """)
        let app = try schema.type("AppEvent")
        for ok in ["Heartbeat", "UserCreated { id: 1 }", #"UserRenamed { id: 1, to: "x" }"#] {
            #expect(throws: Never.self) { try app.decode(parse(ok)) }
        }
        thrown(HausError.self) { try app.decode(parse("Other")) }
        #expect(try schema.type("ServerEvent").decode(parse("Other(1)")).description == "Other(1)")
        thrown(HausError.self) { try schema.type("Person").decode(parse(#"{ id: 1, name: "a", x: 1 }"#)) }
        #expect(try schema.type("Again").decode(parse("{ id: 1, more: 2, x: 1 }")).description == "{ id: 1, more: 2 }")
    }

    @Test func warnings() throws {
        let schema = try HausSchema(
            parsing: """
                @deprecated("use B")
                type A = Int
                @since("1.2")
                type B = { a: A, @deprecated n?: Int }
                """)
        let got = schema.warnings.map { "\($0.position!) \($0.code.rawValue)" }
        #expect(got == ["3:1 unknown-attribute", "4:15 deprecated"])
        #expect(schema.definitions[0].deprecated == "use B")
        #expect(schema.definitions[1].deprecated == nil)
    }

    @Test func docComments() throws {
        let schema = try HausSchema(
            parsing: "// An order.\r\n// Two lines.\ntype Order = { id: Int }\n\n// not this\n\ntype B = Int")
        #expect(schema.definitions.map(\.doc) == ["An order.\nTwo lines.", ""])
    }

    @Test func types() throws {
        let schema = try HausSchema(parsing: "type P a = { x: a }\ntype E = Stream Int")
        #expect(thrown(HausError.self) { try schema.type("Nope") }?.code == .unknownType)
        #expect(thrown(HausError.self) { try schema.type("P") }?.code == .wrongArity)
        let e = try schema.type("E")
        #expect(e.isStream)
        #expect(try e.decodeAll([1, try parse("0x10")]).map(\.value) == [1, 16])
        let error = thrown(HausError.self) { try e.decodeAll([1, "x"]) }
        #expect(error?.path == "$[1]")
    }

    /// Values as deep as the depth limit decode on the 512 KiB stack of a
    /// test's thread, in a debug build too.
    /// Instances are told apart by their structure: a generic type applied
    /// to inline records and variants again and again makes few distinct
    /// instances (found by the schema-check fuzzer, seed 935288).
    @Test func instancesOfInlineArguments() throws {
        let text = #"type B a b=<Y{n:Maybe(B(<>)(b)),x:B a({@e("")s:Int,y:Result{a:B a a,s:B(Float32)(Bool)}a})}>//"#
        #expect(throws: Never.self) { try HausSchema(parsing: text) }
    }

    @Test func deepestValues() throws {
        let schema = try HausSchema(
            parsing: """
                type List a = < Nil | Cons a (List a) >
                type Ints = List Int
                type Tree = { kids: Array Tree }
                type Opts = Maybe Opts
                """)
        var list: HausValue = .tag("Nil")
        var tree = try HausValue.record(["kids": .array([])])
        for _ in 0..<255 { list = try .tag("Cons", 1, list) }
        // Two levels each: the record and the array.
        for _ in 0..<127 { tree = try .record(["kids": .array([tree])]) }
        #expect(try schema.type("Ints").decode(list) == list)
        #expect(try schema.type("Ints").toJSON(list).count > 0)
        #expect(try schema.type("Tree").decode(tree) == tree)
        #expect(try schema.type("Tree").fromJSON(schema.type("Tree").toJSON(tree)) == tree)
    }

    @Test func deepValues() throws {
        let schema = try HausSchema(parsing: "type Tree = { name: String, children: Array Tree }")
        var deep = try HausValue.array([])
        for _ in 0..<120 { deep = try .record(["name": "n", "children": .array([deep])]) }
        let limits = Limits(maxDepth: 100)
        let error = thrown(HausError.self) { try schema.type("Tree").encode(deep, limits: limits) }
        #expect(error?.code == .nestingTooDeep)
    }

    /// Nothing of a secret's value shows in an error (spec §15), also through
    /// the keys of a `Map` or an `Any` inside it.
    @Test func secrets() throws {
        let vault = try HausSchema(parsing: "type Vault = { keys: Secret (Map Int), raw: Secret Any }").type("Vault")
        let leaky: [HausValue] = [
            try parse(#"{ keys: { "sk-live-123": "hunter2" }, raw: 1 }"#),
            try .record(["keys": .record([:]), "raw": .record(["sk-live-123 hunter2": 12345])]),
        ]
        for v in leaky {
            let few = Limits(maxNumberLength: 4)
            for error in [
                thrown(HausError.self) { try vault.decode(v, limits: few) },
                thrown(HausError.self) { try vault.encode(v, limits: few, revealSecrets: true) },
                thrown(HausError.self) { try vault.toJSON(v, limits: few, revealSecrets: true) },
            ] {
                #expect(error?.code == .invalidSecret)
                #expect(!(error?.json.contains("hunter2") ?? true) && !(error?.json.contains("sk-live") ?? true))
            }
        }
        let secret = Secret("hunter2")
        var dumped = ""
        dump(secret, to: &dumped)
        for shown in ["\(secret)", String(describing: secret), String(reflecting: secret), dumped] {
            #expect(!shown.contains("hunter2") && shown.contains("redacted"), "\(shown)")
        }
        #expect(secret.reveal() == "hunter2")
    }

    @Test func floats() throws {
        let schema = try HausSchema(parsing: "type F = Float64\ntype G = Float32")
        let f = try schema.type("F")
        let g = try schema.type("G")
        let cases: [(SchemaType, String, String)] = [
            (f, "0.10", "0.1"), (f, "1e21", "1e21"), (f, "123456789012345678901", "123456789012345680000"),
            (f, "1e-7", "1e-7"), (f, "0.000001", "0.000001"), (f, "-0", "-0"), (f, "1e-400", "0"),
            (f, "5e-324", "5e-324"), (f, "2.5", "2.5"), (f, "100", "100"),
            (g, "2097152.25", "2097152.2"), (g, "0.1", "0.1"), (g, "16777217", "16777216"), (g, "1e-50", "0"),
        ]
        for (type, input, spelled) in cases {
            #expect(try type.decode(parse(input)).description == spelled, "\(type.name) \(input)")
        }
        #expect(thrown(HausError.self) { try f.decode(parse("1e400")) }?.code == .outOfRange)
        #expect(thrown(HausError.self) { try g.decode(parse("1e39")) }?.code == .outOfRange)
    }

    /// The std/time rules, checked by the rule engine, with the vectors of
    /// the other bindings' tests, which cover every row of spec/std/time.md.
    @Test func timeProfile() {
        let valid = [
            ("Date", "2026-11-09"), ("Date", "2024-02-29"), ("Date", "2000-02-29"), ("Date", "0000-01-01"),
            ("Date", "9999-12-31"), ("Time", "00:00:00"), ("Time", "23:59:59.999999999"),
            ("DateTime", "2026-11-09T14:30:00"), ("DateTime", "2026-11-09T14:30:00.25"),
            ("Instant", "2026-11-09T14:30:00Z"), ("Instant", "2026-11-09T14:30:00+01:00"),
            ("Instant", "2026-11-09T14:30:00.5-23:59"), ("ZonedDateTime", "2027-03-29T10:00:00+01:00[Europe/Lisbon]"),
            ("ZonedDateTime", "2027-03-29T10:00:00+01:00[Europe/Atlantis]"),
            ("ZonedDateTime", "2027-03-29T10:00:00+05:00[Europe/Lisbon]"),
            ("ZonedDateTime", "2026-11-09T14:30:00Z[+01:00]"),
            ("ZonedDateTime", "2026-11-09T14:30:00-05:00[America/Port-au-Prince]"),
            ("Duration", "PT30S"), ("Duration", "P1Y2M3W4DT5H6M7.5S"), ("Duration", "-PT1H"), ("Duration", "PT0S"),
            ("Duration", "PT0.000S"), ("Duration", "P1DT0.5S"), ("Duration", "PT0.5S"), ("Duration", "PT0.05S"),
            ("Duration", "-PT0.001S"), ("Duration", "-P10D"), ("Duration", "P4294967295Y"),
            ("Duration", "PT9007199254740991S"), ("Duration", "P104249991374D"), ("YearMonth", "2026-11"),
            ("TimeZone", "Europe/Lisbon"), ("TimeZone", "Europe/Z"), ("TimeZone", "UTC"), ("TimeZone", "Etc/GMT+1"),
            ("TimeZone", "-03:30"),
        ]
        for (type, text) in valid {
            #expect(throws: Never.self, "\(type) \(text)") { try checkTime(type, text) }
        }
        let nines = String(repeating: "9", count: 400)
        let invalid: [(String, String)] = [
            ("Date", "2026-02-30"), ("Date", "2026-02-29"),
            ("Date", "1900-02-29"), ("Date", "2026-13-01"),
            ("Date", "2026-00-10"), ("Date", "20261109"),
            ("Date", "+12026-11-09"), ("Date", "2026-W45-1"),
            ("Date", "2026-313"), ("Time", "14:30"),
            ("Time", "24:00:00"), ("Time", "23:59:60"),
            ("Time", "12:60:00"), ("Time", "12:00:00.1234567890"),
            ("DateTime", "2026-11-09t14:30:00"), ("DateTime", "2026-11-09 14:30:00"),
            ("DateTime", "2026-11-09T14:30:00Z"),
            ("Instant", "2026-11-09T14:30:00"),
            ("Instant", "2026-11-09T14:30:00z"),
            ("Instant", "2026-11-09T14:30:00-00:00"),
            ("Instant", "2026-11-09T14:30:00+24:00"),
            ("Instant", "2016-12-31T23:59:60Z"),
            ("ZonedDateTime", "2027-03-29T10:00:00[Europe/Lisbon]"),
            ("ZonedDateTime", "2027-03-29T10:00:00+01:00"),
            ("ZonedDateTime", "2027-03-29T10:00:00+01:00[!Europe/Lisbon]"),
            ("ZonedDateTime", "2027-03-29T10:00:00+01:00[Europe/Lisbon][u-ca=iso8601]"),
            ("ZonedDateTime", "2027-03-29T10:00:00+01:00[Europe/../etc]"),
            ("Duration", "P"), ("Duration", "PT"),
            ("Duration", "P1DT"), ("Duration", "+PT1H"),
            ("Duration", "PT1.5H"), ("Duration", "p1d"),
            ("Duration", "P4294967296Y"), ("Duration", "P104249991375D"),
            ("Duration", "PT9007199254740992S"), ("Duration", "P" + nines + "Y"),
            ("Duration", "PT" + nines + "S"), ("Duration", "P01D"),
            ("Duration", "PT00S"), ("Duration", "PT01.5S"),
            ("Duration", "-P0D"),
            ("Duration", "-PT0S"),
            ("Duration", "-PT0.000S"),
            ("Duration", "-P0Y0M"),
            ("Duration", "P0D"),
            ("Duration", "P1DT0S"),
            ("Duration", "P0Y1D"),
            ("Duration", "PT1H0M"),
            ("Duration", "PT1M0.0S"),
            ("Duration", "P1DT0.00S"),
            ("Duration", "P1Y0W"),
            ("Duration", "PT0H1S"),
            ("Duration", "PT0M0S"),
            ("YearMonth", "2026-13"), ("YearMonth", "2026-1"),
            ("TimeZone", "europe lisbon"), ("TimeZone", "/Lisbon"),
            ("TimeZone", String(repeating: "a", count: 256)),
            ("TimeZone", "Europe//Lisbon"),
            // `Z` is the offset letter, not a zone name.
            ("TimeZone", "Z"),
            ("ZonedDateTime", "2026-11-09T14:30:00Z[Z]"),
            ("ZonedDateTime", "2026-11-09T14:30:00+00:00[Z]"),
        ]
        // The messages are the rules' (spec/std/time.schema.haus), with the type named.
        for (type, text) in invalid {
            let error = thrown(HausError.self, "\(type) \(text)") { try checkTime(type, text) }
            #expect(
                error?.code == .invalidTime && error?.message.contains("not a valid \(type): ") == true,
                "\(type) \(text): \(String(describing: error))")
        }
    }

    @Test func base64() {
        for bytes: [UInt8] in [[], [0], [0, 1], [0, 1, 2], [0xFF, 0xEE, 0xDD, 0xCC]] {
            #expect(fromBase64(Output.text { writeBase64(bytes, to: &$0) }) == bytes)
        }
        for bad in ["CzQ", "CzR=", "Cz==", "C===", "Cz Q=", "Cz-_", "===="] {
            #expect(fromBase64(bad) == nil, "\(bad)")
        }
        #expect(fromBase64("CzQ=") == [0x0B, 0x34])
    }

    @Test func jsonLines() throws {
        let type = try HausSchema(parsing: "type E = Stream { id: Int }").type("E")
        let text = try type.toJSONLines([.record(["id": 1]), .record(["id": 2])])
        #expect(text == "{\"id\":\"1\"}\n{\"id\":\"2\"}\n")
        #expect(try type.fromJSONLines(text).map(\.value) == [.record(["id": 1]), .record(["id": 2])])
        let error = thrown(HausError.self) { try type.fromJSONLines("{\"id\":\"1\"}\n{\"id\":2}\n") }
        #expect(error?.path == "$[1].id")
    }

    /// Writing a field that a closed record doesn't list is an error, as reading it is (spec §15, "Encoding").
    @Test func anUnlistedFieldIsNotWritten() throws {
        let schema = try HausSchema(
            parsing: """
                type Base = { id: Int }
                type C = closed { ...Base, inner?: closed { a: Int }, k?: Secret (closed { a: Int }) }
                type V = < K closed { a: Int } | O { a: Int } >
                type O = { id: Int }
                """)
        let cases: [(String, String, HausError.Code, String)] = [
            ("C", "{ id: 1, extra: 2 }", .unknownField, "$.extra"),
            ("C", "{ id: 1, inner: { a: 1, extra: 2 } }", .unknownField, "$.inner.extra"),
            ("V", "K { a: 1, extra: 2 }", .unknownField, "$.extra"),
            ("C", "{ id: 1, k: { a: 1, hunter2: 2 } }", .invalidSecret, "$.k"),
        ]
        for (name, text, code, path) in cases {
            let type = try schema.type(name)
            let value = try parse(text)
            let encoded = thrown(HausError.self) { try type.encode(value, revealSecrets: true) }
            let written = thrown(HausError.self) { try type.toJSON(value, revealSecrets: true) }
            for error in [encoded, written] {
                #expect(error?.code == code && error?.path == path, "\(text): \(String(describing: error))")
                #expect(error?.message.contains("hunter2") == false)
            }
        }
        #expect(try schema.type("O").encode(parse("{ id: 1, extra: 2 }")) == parse("{ id: 1 }"))
        #expect(try schema.type("V").encode(parse("O { a: 1, extra: 2 }")) == parse("O { a: 1 }"))

        struct Extra: Encodable { var id = 1, extra = 2 }
        let error = thrown(HausError.self) { try schema.type("C").encode(Extra()) }
        #expect(error?.code == .unknownField && error?.path == "$.extra", "\(String(describing: error))")
    }

    /// A schema's text given in code has the limit of a file (spec §13.3).
    @Test func aTextHasAtMost1MiB() throws {
        let text = "type A = Int //"
        let fits = text + String(repeating: "x", count: SchemaFileLimits.maxFile - text.utf8.count)
        _ = try HausSchema(parsing: fits)
        _ = try HausSchema(bytes: Array(fits.utf8))
        let over = fits + "x"
        let ofText = thrown(HausError.self) { try HausSchema(parsing: over) }
        let ofBytes = thrown(HausError.self) { try HausSchema(bytes: Array(over.utf8)) }
        #expect(ofText?.code == .fileTooLarge && ofBytes?.code == .fileTooLarge)
    }
}
