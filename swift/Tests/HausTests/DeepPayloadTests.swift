import Haus
import Testing

/// Reading, writing and comparing take time linear in the text however deep
/// it is nested (spec §7, §9.8): the same payload takes about as long inside
/// 200 levels as inside one or three. An operation that copies the rest of
/// the value, or of the text, at each level takes many times as long, and only
/// here: a document of ordinary depth hides it, and nesting without a payload
/// (``DepthTests``) has nothing to copy.
@Suite(.serialized)
struct DeepPayloadTests {
    /// How many times longer the deep value may take. The levels themselves
    /// cost a little; copying the payload in each gives 15 and more.
    static let ratio = 8.0
    /// How many times the two are timed; the best of each counts.
    static let tries = 8
    /// The least time that counts for the shallow value: an operation that
    /// shares its parts takes a few microseconds, and 200 levels take a
    /// millisecond in a debug build.
    static let floor = Duration.milliseconds(1)

    static let schema = """
        type Nested = < L (Array Nested) | R { a: Nested } | Ones (Array Int) | Lines (Array String) >
        type Raw = Any
        type Level = { down?: Array Level, ones?: Array Int, lines?: Array String }
        """

    static let ones = "[" + String(repeating: "1,", count: 5_000) + "1]"
    /// Long lines, so that the indentation of 200 levels is little beside
    /// them. Copying their text costs more than reading it, as for ones
    /// copying the items does.
    static let lines =
        "[" + String(repeating: "\"" + String(repeating: "x", count: 10_000) + "\",", count: 60) + "\"\"]"

    /// A payload inside levels of records, arrays and variants: `open` is
    /// repeated once, or `deep` times.
    struct Nesting: CustomTestStringConvertible {
        let name: String
        let open: String
        let close: String
        let deep: Int
        let payload: String
        let type: String

        var testDescription: String { name }

        func text(_ levels: Int) -> String {
            String(repeating: open, count: levels) + payload + String(repeating: close, count: levels)
        }

        /// The text with a comment at every level and in the payload.
        func commented(_ levels: Int) -> String {
            let start = payload.firstIndex(of: "[")!
            return String(repeating: open + "// level\n", count: levels) + payload[...start] + " // first\n"
                + payload[payload.index(after: start)...] + String(repeating: close, count: levels)
        }

        /// `run` on `make(deep)` takes at most ``ratio`` times what it takes on `make(1)`.
        func expectSameTime<T>(
            _ what: String, _ make: (Int) throws -> T, _ run: (T) throws -> Void,
            sourceLocation: SourceLocation = #_sourceLocation
        ) throws {
            let (shallow, nested) = (try make(1), try make(deep))
            let clock = ContinuousClock()
            var (few, many) = (Duration.seconds(3600), Duration.seconds(3600))
            var ratio = 0.0
            for i in 0..<DeepPayloadTests.tries {
                few = min(few, try clock.measure { try run(shallow) })
                many = min(many, try clock.measure { try run(nested) })
                ratio = many / max(few, DeepPayloadTests.floor)
                if i > 0 && ratio < DeepPayloadTests.ratio { return }
            }
            Issue.record(
                "\(what): \(ratio) times as long at 200 levels (\(few), \(many))", sourceLocation: sourceLocation)
        }
    }

    static let nestings = [
        Nesting(name: "ones in arrays", open: "[", close: "]", deep: 199, payload: ones, type: "Raw"),
        Nesting(name: "lines in arrays", open: "[", close: "]", deep: 199, payload: lines, type: "Raw"),
        Nesting(name: "ones in records", open: "{\"a\": ", close: "}", deep: 199, payload: ones, type: "Raw"),
        Nesting(
            name: "ones in all kinds", open: "L([R { a: ", close: " }])", deep: 66, payload: "Ones(\(ones))",
            type: "Nested"),
        Nesting(
            name: "lines in all kinds", open: "L([R { a: ", close: " }])", deep: 66, payload: "Lines(\(lines))",
            type: "Nested"),
    ]

    @Test(arguments: nestings)
    func text(_ n: Nesting) throws {
        try n.expectSameTime("parse", n.text) { _ = try parse($0) }
        try n.expectSameTime("stream", { Array((n.text($0) + ",").utf8) }) { bytes in
            var reader = StreamReader()
            var read = 0
            for start in stride(from: 0, to: bytes.count, by: 64) {
                reader.push(bytes[start..<min(start + 64, bytes.count)])
                while try reader.next() != nil { read += 1 }
            }
            #expect(read == 1)
        }
        for layout in Layout.allCases where layout != .pretty || n.payload.contains("xx") {
            // Ones aren't written pretty: the indentation of 200 levels before each would be most of the text.
            let options = FormatOptions(layout: layout)
            try n.expectSameTime("format, \(layout)", n.commented) { _ = try format($0, options) }
            try n.expectSameTime("stringify, \(layout)", { try parse(n.text($0)) }) { _ = try stringify($0, options) }
        }
    }

    @Test(arguments: nestings)
    func values(_ n: Nesting) throws {
        let value = { try parse(n.text($0)) }
        try n.expectSameTime("canonical", value) { _ = canonical($0) }
        // What `hash` does, which only some platforms have, with another sink.
        try n.expectSameTime("canonical to a sink", value) { try canonical($0) { _ in } }
        // Two values of the same content: one compared with itself may be equal at once.
        try n.expectSameTime("==", { (try value($0), try value($0)) }) { #expect($0 == $1) }
        try n.expectSameTime("write self-describing JSON", value) { _ = toHausJSON($0) }
        try n.expectSameTime("read self-describing JSON", { toHausJSON(try value($0)) }) { _ = try fromHausJSON($0) }
        if n.type == "Raw" { try n.expectSameTime("import JSON", n.text) { _ = try importJSON($0) } }
    }

    @Test(arguments: nestings)
    func schemas(_ n: Nesting) throws {
        let type = try HausSchema(parsing: Self.schema).type(n.type)
        let value = { try parse(n.text($0)) }
        let decoded = { try type.decode(value($0)) }
        try n.expectSameTime("decode", value) { _ = try type.decode($0) }
        try n.expectSameTime("check", value) { try type.check($0) }
        try n.expectSameTime("encode", decoded) { _ = try type.encode($0) }
        try n.expectSameTime("write JSON", decoded) { _ = try type.toJSON($0) }
        try n.expectSameTime("read JSON", { try type.toJSON(decoded($0)) }) { _ = try type.fromJSON($0) }
    }

    struct Level: Codable {
        var down: [Level]?
        var ones: [Int]?
        var lines: [String]?
    }

    @Test(arguments: [
        Nesting(name: "ones", open: "{ down: [", close: "] }", deep: 99, payload: "{ ones: \(ones) }", type: "Level"),
        Nesting(
            name: "lines", open: "{ down: [", close: "] }", deep: 99, payload: "{ lines: \(lines) }", type: "Level"),
    ])
    func codable(_ n: Nesting) throws {
        let type = try HausSchema(parsing: Self.schema).type(n.type)
        let level = { try type.decode(Level.self, fromText: n.text($0)) }
        try n.expectSameTime("decode", { try parse(n.text($0)) }) { _ = try type.decode(Level.self, from: $0) }
        try n.expectSameTime("encode", level) { _ = try type.encode($0) }
        try n.expectSameTime("stringify", level) { _ = try type.stringify($0, FormatOptions(layout: .minimised)) }
        try n.expectSameTime("write JSON", level) { _ = try type.toJSON($0) }
        try n.expectSameTime("read JSON", { try type.toJSON(level($0)) }) {
            _ = try type.decode(Level.self, fromJSON: $0)
        }
    }
}
