import Foundation
import Testing

@testable import Haus

/// A case of a `.cases.haus` file: its tag and fields.
struct SuiteCase: CustomTestStringConvertible, Sendable {
    let tag: String
    let fields: HausRecord

    var testDescription: String { canonical(.unchecked(HausTag(valid: tag), [.record(fields)])) }

    func string(_ key: String) -> String? {
        if case .string(let s)? = fields[key] { return s }
        return nil
    }

    /// The cases of a file of the suite.
    static func cases(in url: URL) -> [SuiteCase] {
        let values = (try? parseAll(bytes: read(url))) ?? []
        return values.map { v in
            guard case .variant(let tag, let args) = v, args.count == 1, case .record(let r) = args[0] else {
                fatalError("not a case: \(v)")
            }
            return SuiteCase(tag: tag.name, fields: r)
        }
    }

    /// Checks an `Err` case: the error's code, its path when the case gives
    /// one, and that nothing it `hides` stands in any part of the error.
    func check(_ error: HausError?) {
        #expect(error?.code.rawValue == string("code"), "\(testDescription): \(String(describing: error))")
        if let path = string("path") {
            // An error in the text has a line and column, and no path: it is at `$` (spec §8).
            let place = error?.path ?? (error?.position == nil ? nil : "$")
            #expect(place == path, "\(testDescription): \(String(describing: error))")
        }
        for hidden in strings("hides") {
            #expect(error?.description.contains(hidden) == false, "\(testDescription)")
            #expect(error?.json.contains(hidden) == false, "\(testDescription)")
        }
    }

    /// Checks the places of the secrets that an `Ok` case gives: a value
    /// decoded has them there and doesn't show them, and `write`, without
    /// `revealSecrets`, fails at one of them (spec §15, "Encoding a secret").
    func checkSecrets(_ decoded: DecodedValue, _ write: () throws(HausError) -> Void) {
        let places = strings("secrets")
        #expect(decoded.secretPaths.sorted() == places.sorted(), "\(testDescription)")
        #expect((decoded.value == nil) == !places.isEmpty, "\(testDescription)")
        let shown = decoded.description
        #expect(shown.components(separatedBy: "<redacted>").count == places.count + 1, "\(testDescription): \(shown)")
        if places.isEmpty { #expect(shown == decoded.reveal().description, "\(testDescription)") }
        let error = Result { () throws(HausError) in try write() }.failure
        #expect(error?.code == (places.isEmpty ? nil : .cannotEncode), "\(testDescription)")
        #expect(places.isEmpty || places.contains(error?.path ?? ""), "\(testDescription)")
    }

    /// The strings of the array `key`; none if the case doesn't have it.
    func strings(_ key: String) -> [String] {
        guard case .array(let items)? = fields[key] else { return [] }
        return items.compactMap { if case .string(let s) = $0 { s } else { nil } }
    }
}

/// Whether two JSON texts are the same data: member order and whitespace
/// don't matter, numbers compare by their (normalized) text.
func sameJSON(_ a: String, _ b: String) -> Bool {
    guard let x = try? importJSON(a), let y = try? importJSON(b) else { return false }
    return x == y
}

/// The JSON suite (test-suite/json): the import, self-describing JSON and its JSON Lines.
struct JSONSuiteTests {
    static let dir = suite.appendingPathComponent("json")
    static let importCases = SuiteCase.cases(in: dir.appendingPathComponent("import.cases.haus"))
    static let selfDescribingCases = SuiteCase.cases(in: dir.appendingPathComponent("self-describing.cases.haus"))

    @Test(arguments: importCases)
    func importJSON(_ c: SuiteCase) throws {
        let text = try #require(c.string("json"))
        switch c.tag {
        case "Read":
            #expect(try Haus.importJSON(text) == c.fields["output"])
        case "Err":
            c.check(thrown(HausError.self) { try Haus.importJSON(text) })
        default:
            Issue.record("unknown case \(c.tag)")
        }
    }

    @Test(arguments: selfDescribingCases)
    func selfDescribing(_ c: SuiteCase) throws {
        let text = try #require(c.string("json"))
        switch c.tag {
        case "Ok":
            let input = try #require(c.fields["input"])
            #expect(try fromHausJSON(text) == input)
            let written = toHausJSON(input)
            #expect(sameJSON(written, text), "\(written)")
        case "Err":
            c.check(thrown(HausError.self) { try fromHausJSON(text) })
        default:
            Issue.record("unknown case \(c.tag)")
        }
    }

    static let linesCases = SuiteCase.cases(in: dir.appendingPathComponent("lines.cases.haus"))

    @Test func hasLinesCases() {
        #expect(!Self.linesCases.isEmpty)
    }

    /// JSON Lines of self-describing JSON (lines.cases.haus): read whole,
    /// and as a stream from chunks of one byte.
    @Test(arguments: linesCases)
    func jsonLines(_ c: SuiteCase) throws {
        let text = try #require(c.string("json"))
        var limits = Limits()
        if case .number(let n)? = c.fields["maxTextLength"] { limits.maxTextLength = try #require(n.integer()) }
        let whole = Result { () throws(HausError) in try fromHausJSONLines(text, limits: limits) }
        let chunked = Result { () throws(HausError) in
            var reader = JSONLinesReader(.selfDescribing, limits: limits)
            var values: [HausValue] = []
            for byte in text.utf8 {
                reader.push([byte])
                while let v = try reader.next() { values.append(v) }
            }
            reader.finish()
            while let v = try reader.next() { values.append(v) }
            return values
        }
        for read in [whole, chunked] {
            switch (c.tag, read) {
            case ("Ok", .success(let values)):
                #expect(try .array(values) == c.fields["output"])
            case ("Err", .failure(let error)):
                c.check(error)
            default:
                Issue.record("\(c.testDescription): read \(read)")
            }
        }
    }

    /// Every valid/NAME.jsonl read as self-describing JSON Lines, and each
    /// file's values written as it.
    @Test(arguments: files(SuiteTests.validFiles, ".haus"))
    func validJSONLines(_ name: String) throws {
        let file = SuiteTests.validFiles.appendingPathComponent(name)
        let values = try parseAll(bytes: read(file.appendingPathExtension("haus")))
        let text = readText(file.appendingPathExtension("jsonl"))
        #expect(try fromHausJSONLines(text) == values)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        for (value, line) in zip(values, lines) {
            // The suite's JSON reader: importJSON stops at 256 JSON levels.
            let written = toHausJSON(value)
            #expect(try onStack(kibibytes: suiteStack) { sameData(JSON.parse(written), JSON.parse(String(line))) })
        }
        #expect(try fromHausJSONLines(toHausJSONLines(values)) == values)
    }
}

struct JSONTests {
    @Test func importKeepsNumbersExact() throws {
        let v = try importJSON(#"{"total": 19.90, "big": 123456789012345678901234567890, "e": 1E+05, "n": null}"#)
        #expect(
            try v
                == .record([
                    "total": .number(try HausNumber("19.90")),
                    "big": .number(try HausNumber("123456789012345678901234567890")),
                    "e": .number(try HausNumber("1e5")),
                    "n": .tag("None"),
                ]))
    }

    @Test func errorsHavePositions() {
        let error = thrown(HausError.self) { try importJSON("[1,\n  2,]") }
        #expect(error?.code == .jsonSyntax)
        #expect(error?.position == SourcePosition(line: 2, column: 5))
    }

    @Test func formErrorsHavePaths() {
        let error = thrown(HausError.self) {
            try fromHausJSON(#"{"_haus": 1, "_value": {"_rec": {"price": {"_num": "1E5"}}}}"#)
        }
        #expect(error?.code == .hausJsonNumber)
        #expect(error?.path == "$._value._rec.price._num")
    }

    @Test func writesEscapes() throws {
        #expect(
            toHausJSON("a\u{7F}\u{85}\u{202E}\u{2028}\n\"")
                == #"{"_haus":1,"_value":"a\u007f\u0085\u202e\u2028\n\""}"#)
        #expect(
            try toHausJSON(.tag("Circle", .record(["r": 1])))
                == #"{"_haus":1,"_value":{"_tag":"Circle","_args":[{"_rec":{"r":{"_num":"1"}}}]}}"#)
    }

    /// The text limit is that of the JSON text (spec §16, "Limits"), at its
    /// first character counted, before its syntax and a later invalid byte.
    @Test func textLimit() throws {
        let deep = String(repeating: "[", count: 5) + String(repeating: "]", count: 5)
        thrown(HausError.self) { try importJSON(deep, limits: Limits(maxDepth: 4)) }
        #expect((try? importJSON(deep, limits: Limits(maxDepth: 5))) != nil)
        let type = try HausSchema(parsing: "type M = Map String").type("M")
        let text = Array(#"{"é":"a"}"#.utf8)
        let nine = Limits(maxTextLength: 9)
        let readers: [(String, ([UInt8]) throws -> Void)] = [
            ("import", { _ = try importJSON(bytes: $0, limits: nine) }),
            ("schema-based", { _ = try type.fromJSON(bytes: $0, limits: nine) }),
        ]
        for (name, read) in readers {
            #expect(throws: Never.self, "\(name)") { try read(text) }
            #expect(throws: Never.self, "\(name)") { try read([0xEF, 0xBB, 0xBF] + text) }
            for (bytes, code, column) in [
                (text + [0x20], HausError.Code.textTooLong, 1), ([0xEF, 0xBB, 0xBF] + text + [0x2C], .textTooLong, 2),
                (text + [0x20, 0xFF], .textTooLong, 1), (text + [0xFF], .invalidUtf8, 10),
            ] {
                let error = thrown(HausError.self, "\(name)") { try read(bytes) }
                #expect(error?.code == code, "\(name)")
                #expect(error?.position == SourcePosition(line: 1, column: column), "\(name)")
            }
        }
        let own = thrown(HausError.self) {
            try fromHausJSON(toHausJSON("abc"), limits: Limits(maxTextLength: 20))
        }
        #expect(own?.code == .textTooLong)
    }

    /// A surrogate alone is no character, whatever is after it.
    @Test func surrogates() throws {
        #expect(try importJSON(#""\ud83d\ude00\uffff\u0000""#) == "\u{1F600}\u{FFFF}\u{0}")
        for (text, code) in [
            (#""\ude00""#, HausError.Code.unpairedSurrogate), (#""\ud83d""#, .unpairedSurrogate),
            (#""\ud83d\ud83d\ude00""#, .unpairedSurrogate), (#""\ud83dx""#, .unpairedSurrogate),
            (#""\ud83d\u12""#, .invalidUnicodeEscape),
        ] {
            #expect((thrown(HausError.self) { try importJSON(text) })?.code == code, "\(text)")
        }
    }

    @Test func jsonLines() throws {
        let text = "\u{FEFF}{\"_haus\":1,\"_value\":{\"_num\":\"1\"}}\r\n{\"_haus\":1,\"_value\":\"x\"}"
        #expect(try fromHausJSONLines(text) == [1, "x"])
        #expect(try importJSONLines("1\n[2]\n") == [1, .array([2])])
        let empty = thrown(HausError.self) { try importJSONLines("1\n\n2\n") }
        #expect(empty?.code == .jsonSyntax)
        #expect(empty?.position == SourcePosition(line: 2, column: 1))
        let bom = thrown(HausError.self) { try importJSONLines("1\n\u{FEFF}2\n") }
        #expect(bom?.code == .jsonSyntax)
        let path = thrown(HausError.self) {
            try fromHausJSONLines("{\"_haus\":1,\"_value\":\"a\"}\n{\"_haus\":1,\"_value\":{\"_num\":\"01\"}}\n")
        }
        #expect(path?.path == "$[1]._value._num")
        #expect(
            toHausJSONLines([1, "a"]) == "{\"_haus\":1,\"_value\":{\"_num\":\"1\"}}\n{\"_haus\":1,\"_value\":\"a\"}\n")
    }

    @Test func jsonLinesInChunks() throws {
        let text = Array("1\n{\"a\": [2, 3]}\r\n\"\u{E9}\"\n4".utf8)
        for size in 1...5 {
            var reader = JSONLinesReader(.import)
            var values: [HausValue] = []
            for chunk in stride(from: 0, to: text.count, by: size).map({ text[$0..<min($0 + size, text.count)] }) {
                reader.push(chunk)
                while let v = try reader.next() { values.append(v) }
            }
            reader.finish()
            while let v = try reader.next() { values.append(v) }
            #expect(try values == [1, .record(["a": .array([2, 3])]), "\u{E9}", 4])
        }
    }

    /// Each line has the text limit, its end not counted, and is refused as
    /// soon as it is over it, however the input is cut (spec §16, "Streams").
    @Test func linesHaveTheTextLimit() throws {
        for (line, code, column) in [
            ("[1]", nil, 0), ("[1]\r", nil, 0), ("[1] ", HausError.Code.textTooLong, 1), ("[1]\r\r", .textTooLong, 1),
            ("    ", .textTooLong, 1), ("[1\u{FFFF}", .jsonSyntax, 3),
        ] {
            for end in ["\n", ""] {
                let text = Array("[0]\n\(line)\(end)".utf8)
                for size in [1, 2, text.count] {
                    var reader = JSONLinesReader(.import, limits: Limits(maxTextLength: 3))
                    var values: [HausValue] = []
                    let error = Result { () throws(HausError) in
                        for start in stride(from: 0, to: text.count, by: size) {
                            reader.push(text[start..<min(start + size, text.count)])
                            while let v = try reader.next() { values.append(v) }
                        }
                        reader.finish()
                        while let v = try reader.next() { values.append(v) }
                    }.failure
                    #expect(values.count == (code == nil ? 2 : 1), "\(line.debugDescription) \(size)")
                    #expect(error?.code == code, "\(line.debugDescription) \(size)")
                    #expect(error?.position == code.map { _ in SourcePosition(line: 2, column: column) })
                }
            }
        }
        // Without a line end: refused before the line is.
        var reader = JSONLinesReader(.import, limits: Limits(maxTextLength: 3))
        reader.push("[1, ")
        #expect((thrown(HausError.self) { try reader.next() })?.code == .textTooLong)
        // The characters before an invalid byte are counted, a carriage return too.
        for (text, code, column) in [
            ("123", HausError.Code.invalidUtf8, 4), ("1234", .textTooLong, 1), ("12\r", .invalidUtf8, 4),
            ("123\r", .textTooLong, 1), ("\u{FEFF}123", .invalidUtf8, 5), ("\u{FEFF}1234", .textTooLong, 2),
        ] {
            reader = JSONLinesReader(.import, limits: Limits(maxTextLength: 3))
            reader.push(Array(text.utf8) + [0xFF, 0x0A])
            let error = thrown(HausError.self) { try reader.next() }
            #expect(error?.code == code, "\(text.debugDescription)")
            #expect(error?.position == SourcePosition(line: 1, column: column), "\(text.debugDescription)")
        }
        // An invalid byte is an error of its line, after the lines before it.
        reader = JSONLinesReader(.import)
        reader.push(Array("1\n\"é".utf8) + [0xFF, 0x0A, 0x32, 0x0A])
        #expect(try reader.next() == 1)
        let invalid = thrown(HausError.self) { try reader.next() }
        #expect(invalid?.code == .invalidUtf8)
        #expect(invalid?.position == SourcePosition(line: 2, column: 3))
    }
}
