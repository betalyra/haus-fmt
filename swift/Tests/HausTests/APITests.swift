import Foundation
import Testing

@testable import Haus

/// Parsing, errors, limits, writers and streams, beyond the shared suite.
struct APITests {
    @Test func parseOneValue() throws {
        #expect(try parse("19.90") == .number(try HausNumber("19.90")))
        #expect(try parse(bytes: Array("[1, 2]".utf8)) == .array([1, 2]))
        #expect((thrown(HausError.self) { try parse("1, 2") })?.code == .notOneValue)
        #expect((thrown(HausError.self) { try parse("") })?.code == .notOneValue)
        #expect(try parseAll("Log { a: 1 },\nHeartbeat,\n") == [.tag("Log", .record(["a": 1])), .tag("Heartbeat")])
    }

    @Test func errorsHavePositionsInCodePoints() {
        let error = thrown(HausError.self) { try parse("{ ok: true }") }
        #expect(error?.code == .booleanLiteral)
        #expect(error?.position == SourcePosition(line: 1, column: 7))
        // An emoji is one column; a byte order mark is one too (spec §8).
        let emoji = thrown(HausError.self) { try parse("[\"😀\", x]") }
        #expect(emoji?.position == SourcePosition(line: 1, column: 7))
        let bom = thrown(HausError.self) { try parse("\u{FEFF}{ a }") }
        #expect(bom?.position == SourcePosition(line: 1, column: 6))
        let crlf = thrown(HausError.self) { try parse("{\r\n  a: ,\r\n}") }
        #expect(crlf?.position == SourcePosition(line: 2, column: 6))
    }

    @Test func invalidUTF8() {
        let error = thrown(HausError.self) { try parseAll(bytes: [0x22, 0x61, 0xFF, 0x22]) }
        #expect(error?.code == .invalidUtf8)
        #expect(error?.position == SourcePosition(line: 1, column: 3))
        for bad: [UInt8] in [[0xC0, 0x80], [0xED, 0xA0, 0x80], [0xF4, 0x90, 0x80, 0x80], [0xE2, 0x82]] {
            #expect((thrown(HausError.self) { try parseAll(bytes: bad) })?.code == .invalidUtf8)
        }
    }

    @Test func errorJSON() {
        let error = thrown(HausError.self) { try parse("Heartbeat\n{ a: 1 }") }
        #expect(error?.code == .payloadNewline)
        #expect(
            error?.json
                == #"{"code":"payload-newline","message":"the payload of Heartbeat must start on its line: expected ',', found '{'","line":2,"column":1,"expected":"','","found":"'{'","hint":"Put the payload on the tag's line, or add a comma if they are two values.","docs":"https://haus-fmt.org/docs/errors#payload-newline"}"#
        )
        #expect(
            error?.description
                == "2:1: the payload of Heartbeat must start on its line: expected ',', found '{' [payload-newline]")
    }

    @Test func limits() throws {
        #expect(Limits().maxHexDigits == 829)
        let deep = String(repeating: "[", count: 65) + String(repeating: "]", count: 65)
        #expect(
            (thrown(HausError.self) { try parse(deep, limits: Limits(maxDepth: 64)) })?.code == .nestingTooDeep
        )
        #expect(throws: Never.self) { try parse(deep, limits: Limits(maxDepth: 65)) }
        let unsupported = thrown(HausError.self) {
            try parse("1", limits: Limits(maxDepth: Limits.maxSupportedDepth + 1))
        }
        #expect(unsupported?.code == .unsupportedDepth)
        #expect(unsupported?.message.contains("\(Limits.maxSupportedDepth)") == true)
        for depth in [-1, .min] {
            let error = thrown(HausError.self) { try parse("1", limits: Limits(maxDepth: depth)) }
            #expect(error?.code == .unsupportedDepth)
        }
        // 0: only values without nesting.
        #expect(try parse("1", limits: Limits(maxDepth: 0)) == 1)
        #expect(thrown(HausError.self) { try parse("[]", limits: Limits(maxDepth: 0)) }?.code == .nestingTooDeep)
    }

    /// The text limit of a text given whole (spec §7.2): every character but a
    /// byte order mark counts, before its syntax is read and before a later
    /// invalid byte.
    @Test func textLimit() {
        let five = Limits(maxTextLength: 5)
        for text in ["\"ééé\"", "\u{FEFF}[1,2]", "1 // "] {
            #expect(throws: Never.self) { try parse(text, limits: five) }
        }
        for (text, code, column) in [
            (Array("[1,,2]".utf8), HausError.Code.textTooLong, 1), (Array("\u{FEFF}1,2,3,".utf8), .textTooLong, 2),
            (Array("\"éé".utf8) + [0xFF], .invalidUtf8, 4), (Array("\"ééééé".utf8) + [0xFF], .textTooLong, 1),
        ] {
            let error = thrown(HausError.self) { try parseAll(bytes: text, limits: five) }
            #expect(error?.code == code)
            #expect(error?.position == SourcePosition(line: 1, column: column))
        }
    }

    /// The deepest nesting supported, on a stack of 512 KiB, the size of
    /// Swift concurrency's threads: the parser doesn't recurse.
    @Test func deepNestingOnASmallStack() throws {
        let depth = Limits.maxSupportedDepth
        let levels =
            String(repeating: "Some([{ a: ", count: depth / 3) + "1" + String(repeating: " }])", count: depth / 3)
        let text = String(repeating: "[", count: depth % 3) + levels + String(repeating: "]", count: depth % 3)
        let limits = Limits(maxDepth: depth)
        // The value is released on that thread too, which recurses (but less).
        let code = try onStack(kibibytes: 512) { () throws -> HausError.Code? in
            _ = try parse(text, limits: limits)
            do throws(HausError) {
                _ = try parse("[" + text + "]", limits: limits)
                return nil
            } catch {
                return error.code
            }
        }
        #expect(code == .nestingTooDeep)
    }

    /// Repeated keys are found in linear time, also among keys made to
    /// collide (spec §7): 200 000 keys take well under a second.
    @Test(.timeLimit(.minutes(1))) func manyKeys() throws {
        let n = 200_000
        let text = "{" + (0..<n).map { "\"k\(String(repeating: "x", count: 8))\($0)\": 1" }.joined(separator: ",") + "}"
        let start = Date()
        guard case .record(let r) = try parse(text) else { Issue.record("not a record"); return }
        #expect(r.count == n)
        #expect(Date().timeIntervalSince(start) < 10)
    }

    @Test func stringifyLayouts() throws {
        let v = try HausValue.record([
            "id": 7, "tags": .array(["a", "b"]), "note": "two\nlines", "raw": .bytes([0x0B, 0xFF]),
        ])
        #expect(
            try Haus.stringify(v, FormatOptions(layout: .compact))
                == "{ id: 7, tags: [\"a\", \"b\"], note: \"two\\nlines\", raw: x\"0bff\" }\n")
        #expect(
            try Haus.stringify(v, FormatOptions(layout: .minimised))
                == "{id:7,tags:[\"a\",\"b\"],note:\"two\\nlines\",raw:x\"0bff\"}\n")
        #expect(
            try Haus.stringify(v)
                == "{\n  id: 7,\n  tags: [\"a\", \"b\"],\n  note: \"\"\"\n    two\n    lines\n    \"\"\",\n  raw: x\"0bff\",\n}\n"
        )
        #expect(try stringifyAll([1, 2], FormatOptions(layout: .compact)) == "1,\n2,\n")
    }

    /// A value whose arrays share one array: `levels` levels of two
    /// elements each, so 2^(levels+1) - 1 values written from `levels + 1`
    /// arrays (a DAG).
    static func shared(_ levels: Int) throws -> HausValue {
        var v = try HausValue.array([])
        for _ in 0..<levels { v = try .array([v, v]) }
        return v
    }

    /// Encoding with a schema applies the text limit to the value it builds,
    /// at `$`; decoding a value that exists doesn't (spec §7.2).
    @Test func encodingHasTheTextLimit() throws {
        let type = try HausSchema(parsing: "type Tree = Array Tree").type("Tree")
        let shared = try Self.shared(3)
        #expect(canonical(shared) == "[[[[],[]],[[],[]]],[[[],[]],[[],[]]]]")  // 37 characters
        #expect(throws: Never.self) { try type.encode(shared, limits: Limits(maxTextLength: 39)) }
        for write in [
            { () throws in _ = try type.encode(shared, limits: Limits(maxTextLength: 38)) },
            { () throws in _ = try type.toJSON(shared, limits: Limits(maxTextLength: 38)) },
        ] {
            let error = thrown(HausError.self) { try write() }
            #expect(error?.code == .textTooLong && error?.path == "$")
        }
        #expect(throws: Never.self) { try type.decode(shared, limits: Limits(maxTextLength: 1)) }
        let text = try HausSchema(parsing: "type S = String").type("S")
        let long = HausValue.string(String(repeating: "x", count: 16 << 20))
        #expect((thrown(HausError.self) { try text.encode(long) })?.code == .textTooLong)
    }

    /// Writing is total: a value that exists is written, whatever limits it was
    /// built with (spec §11, format.values.writers-total). Pretty limits its
    /// text.
    @Test func writersApplyNoLimits() throws {
        let large = Limits(maxNumberLength: 5000, maxExponent: 1 << 40, maxTextLength: 1 << 30)
        let long = String(repeating: "x", count: 17 << 20)
        let big = try HausValue.array(
            [
                .number(HausNumber(String(repeating: "9", count: 3000), limits: large)),
                .number(HausNumber("1e1099511627776", limits: large)), .string(long),
            ], limits: large)
        let text = canonical(big)
        #expect(text.utf8.count == 3000 + 15 + long.utf8.count + 6)
        #expect(try parse(text, limits: large) == big)
        thrown(HausError.self) { try parse(text) }
        #expect(try stringify(big, FormatOptions(layout: .minimised)) == text + "\n")
        #expect((thrown(HausError.self) { try stringify(big) })?.code == .textTooLong)
        #expect(try stringify(big, FormatOptions(limits: large)).utf8.count > long.utf8.count)
        #expect(toHausJSON(big).utf8.count > long.utf8.count)
        // Put into a container with the default limits, its length counts and its numbers don't.
        #expect(thrown(HausError.self) { try HausValue.array([big]) }?.code == .textTooLong)
        #expect(throws: Never.self) { try HausValue.array([big[0]!, big[1]!]) }
    }

    /// `checkValue`: that a reader with the limits reads a value back.
    @Test func checkValueNamesThePlace() throws {
        let small = Limits(maxDepth: 2, maxNumberLength: 4, maxExponent: 9, maxTextLength: 40)
        for (text, code, path) in [
            ("[12345]", HausError.Code.numberTooLong, "$[0]"), ("{ a: [1e10] }", .exponentTooLarge, "$.a[0]"),
            ("[[[]]]", .nestingTooDeep, "$[0][0]"), ("[A { a: [1] }]", .nestingTooDeep, "$[0].a"),
            ("[\"\(String(repeating: "x", count: 35))\"]", .textTooLong, "$"),
        ] {
            let error = thrown(HausError.self, "\(text)") { try checkValue(parse(text), limits: small) }
            #expect(error?.code == code, "\(text)")
            #expect(error?.path == path, "\(text)")
        }
        #expect(throws: Never.self) {
            try checkValue(parse("[A { a: \"\(String(repeating: "x", count: 27))\" }]"), limits: small)
        }
        #expect(
            (thrown(HausError.self) {
                try checkValue(.string(String(repeating: "x", count: 37)), limits: small)
            })?.code == .textTooLong)
    }

    /// Every writer gives a sink the text it gives as a whole, in pieces, and
    /// stops at the sink's error (spec §7.1, "Memory of writers").
    @Test func writersToASink() throws {
        let long = String(repeating: "a\n\"é\u{2028} ", count: 20_000)
        let many = try HausValue.array([Self.shared(12), .tag("T", .string(String(repeating: " ", count: 50_000)))])
        let v = try HausValue.record(["text": .string(long), long: .bytes(Array(long.utf8)), "many": many])
        let source = "// " + String(repeating: "é", count: 50_000) + "\n" + (try stringify(v))
        typealias Sink = ([UInt8]) throws -> Void
        let writers: [(String, () throws -> String, (Sink) throws -> Void)] = [
            ("canonical", { canonical(v) }, { try canonical(v, to: $0) }),
            ("json", { toHausJSON(v) }, { try toHausJSON(v, to: $0) }),
            ("json lines", { toHausJSONLines([v, v]) }, { try toHausJSONLines([v, v], to: $0) }),
            ("pretty value", { try stringify(v) }, { try stringify(v, to: $0) }),
            (
                "compact values", { try stringifyAll([v, v], FormatOptions(layout: .compact)) },
                { try stringifyAll([v, v], FormatOptions(layout: .compact), to: $0) }
            ),
            ("pretty text", { try format(source) }, { try format(source, to: $0) }),
            (
                "minimised text", { try format(source, FormatOptions(layout: .minimised)) },
                { try format(source, FormatOptions(layout: .minimised), to: $0) }
            ),
        ]
        struct Full: Error {}
        for (name, whole, write) in writers {
            var (all, longest, calls) = ([UInt8](), 0, 0)
            try write { piece in
                all += piece
                longest = max(longest, piece.count)
            }
            #expect(try String(decoding: all, as: UTF8.self) == whole(), "\(name)")
            #expect(longest < 1 << 17, "\(name): a piece of \(longest) bytes")
            thrown(Full.self, "\(name)") {
                try write { _ in
                    calls += 1
                    throw Full()
                }
            }
            #expect(calls == 1, "\(name)")
        }
    }

    /// Formatted text has the text limit, of the whole or of each item of a
    /// stream (spec §11, "Sizes"); a sink has got the text up to there.
    @Test func formattedTextLimit() throws {
        let cases: [(text: String, layout: Layout, stream: Bool, limit: Int, path: String?, before: String)] = [
            ("[1,2]", .pretty, false, 7, nil, "[1, 2]\n"), ("[1,2]", .pretty, false, 6, "$", ""),
            ("[1,2]", .compact, false, 6, "$", ""), ("[1,2]", .minimised, false, 6, nil, "[1,2]\n"),
            ("1,2,3", .minimised, false, 8, "$", ""),
            // Each item from the comma before it: "\n[1, 2]".
            ("[1,2],[3,4],", .compact, true, 7, nil, "[1, 2],\n[3, 4],\n"),
            ("1,2,[3,4]", .compact, true, 6, "$[2]", "1,\n2,"), ("1,2,{a:1},4", .pretty, true, 9, "$[2]", "1,\n2,"),
        ]
        for c in cases {
            let options = FormatOptions(layout: c.layout, stream: c.stream, limits: Limits(maxTextLength: c.limit))
            var got: [UInt8] = []
            let whole = Result { () throws(HausError) in try format(c.text, options) }
            let toSink = Result { try format(c.text, options, to: { got += $0 }) }
            #expect(String(decoding: got, as: UTF8.self) == c.before, "\(c.text)")
            for error in [whole.failure, toSink.failure as? HausError] {
                #expect(error?.path == c.path && error?.code == c.path.map { _ in .textTooLong }, "\(c.text)")
            }
            if c.path == nil { #expect(try whole.get() == c.before) }
            // The writers of values: only pretty has the limit.
            let error = Result { () throws(HausError) in try stringifyAll(parseAll(c.text), options) }.failure
            #expect((error?.code == .textTooLong) == (c.path != nil && c.layout == .pretty), "\(c.text)")
        }
        // A stream longer than the limit, whose items are within it.
        let long = String(repeating: "[1, 2],\n", count: 10)
        let seven = Limits(maxTextLength: 7)
        #expect(try format(long, FormatOptions(stream: true, limits: seven)) == long)
        #expect(
            (thrown(HausError.self) { try format(long, FormatOptions(limits: seven)) })?.code == .textTooLong)
        // Indentation stops at the limit, whatever it would come to.
        let deep =
            String(repeating: "[", count: 255) + String(repeating: "{ a: 1 }, ", count: 5_000)
            + String(repeating: "]", count: 255)
        #expect(
            (thrown(HausError.self) { try format(deep, FormatOptions(indent: 16)) })?.code == .textTooLong)
        #expect(
            (thrown(HausError.self) { try stringify(parse(deep), FormatOptions(indent: 16)) })?.code
                == .textTooLong)
    }

    /// What pretty writes of a value is what it writes of its text, at any
    /// indent and width; and the length recorded in a value is that of its
    /// canonical form (spec §7.2).
    @Test func randomValues() throws {
        var random = SeededGenerator(state: 3)
        let characters = [
            "a", "abcdefghij", "\"", "\\", "\n", "\r", "\t", "\u{1}", "\u{1B}", "\u{7F}", "\u{85}", "\u{A0}", "é", "€",
            "\u{202A}", "\u{2069}", "\u{2028}", "\u{2027}", "\u{2070}", "😀", " ", "\u{301}",
        ]
        func string() -> String {
            (0..<Int.random(in: 0...11, using: &random)).map { _ in characters.randomElement(using: &random)! }.joined()
        }
        func value(_ depth: Int) throws -> HausValue {
            let n = Int.random(in: 0...3, using: &random)
            switch depth == 0 ? 0 : Int.random(in: 0...6, using: &random) {
            case 0: return .string(string())
            case 1: return .number(HausNumber(Int64.random(in: .min ... .max, using: &random)))
            case 2: return .bytes(Array(string().utf8))
            case 3: return try .array((0..<n).map { _ in try value(depth - 1) })
            case 4, 5:
                let r = HausValue.record(try HausRecord((0..<n).map { ("\(string())\($0)", try value(depth - 1)) }))
                return n == 1 ? try .tag("Record", r) : r
            default: return try .variant("Tag", (0..<n).map { _ in try value(depth - 1) })
            }
        }
        for _ in 0..<3000 {
            let v = try value(4)
            let text = canonical(v)
            #expect(v.extent.length == text.unicodeScalars.count, "\(text)")
            #expect(try parse(text).extent == v.extent, "\(text)")
            #expect(try fromHausJSON(toHausJSON(v)).extent == v.extent, "\(text)")
            let options = try FormatOptions(
                indent: .random(in: 0...3, using: &random), width: .random(in: 0...40, using: &random))
            #expect(
                try stringify(v, options) == format(stringify(v, FormatOptions(layout: .minimised)), options), "\(text)"
            )
        }
    }

    /// Indent and width are taken literally (spec §11): 0 is 0, and options
    /// with a negative one can't be made (no trap, no error code).
    @Test func formatOptionsTakenLiterally() throws {
        #expect(
            try format("{ a: { b: [1] } }", FormatOptions(indent: 0)) == "{\na: {\nb: [1],\n},\n}\n")
        #expect(try format("Point(1, 2)", FormatOptions(width: 0)) == "Point(\n  1,\n  2,\n)\n")
        #expect(try format("Point(1, 2)", FormatOptions(indent: 0, width: 0)) == "Point(\n1,\n2,\n)\n")
        #expect(
            try format("{ a: Point(1, 2) }", FormatOptions(width: 0)) == "{\n  a: Point(\n    1,\n    2,\n  ),\n}\n")
        for (indent, width) in [(2, -1), (-1, 80), (-2, 40), (Int.min, 80), (2, Int.min)] {
            let error = thrown(FormatOptionsError.self) { try FormatOptions(indent: indent, width: width) }
            #expect(error?.message.contains("must be 0 or more") == true)
        }
        #expect(throws: Never.self) { try FormatOptions(indent: 16, width: .max) }
        thrown(FormatOptionsError.self) { try FormatOptions(indent: 17) }
        #expect(FormatOptions().indent == 2 && FormatOptions().width == 80)
    }

    @Test func formatAndComments() throws {
        let text = "{ a: 1, // one\n  b: [2,3] }"
        #expect(try format(text) == "{\n  a: 1, // one\n  b: [2, 3],\n}\n")
        #expect(try format(text, FormatOptions(layout: .compact)) == "{ a: 1, b: [2, 3] }\n")
        #expect(try hasComments(text))
        #expect(try !hasComments("{ a: 1 }"))
    }

    #if canImport(CryptoKit)
        @Test func hashes() throws {
            let v = try parse(#"Order { total: 19.90, id: 0xFF, "x-y": 1e+5, p: Point(1, 2) }"#)
            #expect(canonical(v) == #"Order{id:255,p:Point(1,2),total:19.90,"x-y":1e5}"#)
            #expect(hashAll([v]) == hash(v))
            #expect(hashAll([]) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
            #expect(hashAll([1, "a"]) != hashAll(["a", 1]))
        }
    #endif

    @Test func streamErrorsComeAfterTheValuesBeforeThem() throws {
        var reader = StreamReader()
        reader.push("1, 2, [3,,], 4")
        #expect(try reader.next() == 1)
        #expect(try reader.next() == 2)
        let error = thrown(HausError.self) { try reader.next() }
        #expect(error?.code == .expectedValue)
        #expect(error?.position == SourcePosition(line: 1, column: 10))
        // Sticky.
        #expect((thrown(HausError.self) { try reader.next() })?.code == .expectedValue)
    }

    @Test func streamOverAsyncChunks() async throws {
        let text = Array("Log { a: 1 },\n\"é\",\n[1, 2],".utf8)
        let chunks = AsyncStream<[UInt8]> { continuation in
            for byte in text { continuation.yield([byte]) }
            continuation.finish()
        }
        var values: [HausValue] = []
        for try await v in HausValues(chunks, strict: true) { values.append(v) }
        #expect(try values == [.tag("Log", .record(["a": 1])), "é", .array([1, 2])])
        let truncated = AsyncStream<[UInt8]> { continuation in
            continuation.yield(Array("1, 2".utf8))
            continuation.finish()
        }
        await thrown(HausError.self) { for try await _ in HausValues(truncated, strict: true) {} }
    }
}
