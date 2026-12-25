import Foundation
import Testing

@testable import Haus

/// A case of a `.cases.haus` file: its tag and fields.
struct SuiteCase: CustomTestStringConvertible, Sendable {
    let tag: String
    let fields: HausRecord

    var testDescription: String { (try? canonical(.variant(HausTag(valid: tag), [.record(fields)]))) ?? tag }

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

    /// Checks an `Err` case: the error's code, and its path when the case gives one.
    func check(_ error: HausError?) {
        #expect(error?.code.rawValue == string("code"), "\(testDescription): \(String(describing: error))")
        if let path = string("path") {
            #expect(error?.path == path, "\(testDescription): \(String(describing: error))")
        }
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
            c.check(#expect(throws: HausError.self) { try Haus.importJSON(text) })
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
            let written = try toHausJSON(input)
            #expect(sameJSON(written, text), "\(written)")
        case "Err":
            c.check(#expect(throws: HausError.self) { try fromHausJSON(text) })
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
        let whole = Result { () throws(HausError) in try fromHausJSONLines(text) }
        let chunked = Result { () throws(HausError) in
            var reader = JSONLinesReader(.selfDescribing)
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
            let written = try toHausJSON(value)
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
        let error = #expect(throws: HausError.self) { try importJSON("[1,\n  2,]") }
        #expect(error?.code == .jsonSyntax)
        #expect(error?.position == SourcePosition(line: 2, column: 5))
    }

    @Test func formErrorsHavePaths() {
        let error = #expect(throws: HausError.self) {
            try fromHausJSON(#"{"_haus": 1, "_value": {"_rec": {"price": {"_num": "1E5"}}}}"#)
        }
        #expect(error?.code == .hausJsonNumber)
        #expect(error?.path == "$._value._rec.price._num")
    }

    @Test func writesEscapes() throws {
        #expect(
            try toHausJSON("a\u{7F}\u{85}\u{202E}\u{2028}\n\"")
                == #"{"_haus":1,"_value":"a\u007f\u0085\u202e\u2028\n\""}"#)
        #expect(
            try toHausJSON(.tag("Circle", .record(["r": 1])))
                == #"{"_haus":1,"_value":{"_tag":"Circle","_args":[{"_rec":{"r":{"_num":"1"}}}]}}"#)
    }

    @Test func writingChecksTheValue() throws {
        let error = #expect(throws: HausError.self) {
            try toHausJSON(.record(["a": .array(["abcd"])]), limits: Limits(maxStringLength: 3))
        }
        #expect(error?.code == .stringTooLong)
        #expect(error?.path == "$.a[0]")
        // Arrays that share their storage: 3 * 2^20 - 1 nodes in 21 arrays.
        var shared = try HausValue.array([1])
        for _ in 0..<20 { shared = try .array([shared, shared]) }
        let many = #expect(throws: HausError.self) { try toHausJSON(shared, limits: Limits(maxNodes: 1 << 20)) }
        #expect(many?.code == .tooManyNodes)
        #expect(many?.path == "$")
        let lines = #expect(throws: HausError.self) {
            try toHausJSONLines([1, shared], limits: Limits(maxNodes: 1 << 20))
        }
        #expect(lines?.code == .tooManyNodes)
    }

    @Test func importLimits() {
        let deep = String(repeating: "[", count: 5) + String(repeating: "]", count: 5)
        #expect(throws: HausError.self) { try importJSON(deep, limits: Limits(maxDepth: 4)) }
        #expect((try? importJSON(deep, limits: Limits(maxDepth: 5))) != nil)
        let long = #expect(throws: HausError.self) {
            try importJSON(#"{"abc": 1}"#, limits: Limits(maxStringLength: 2))
        }
        #expect(long?.code == .keyTooLong)
    }

    /// Schema-based lengths count on the value read (§16, "Limits"): a
    /// `"_tag"` (listed or not) and an enum's string are tags, a map's and a
    /// listed field's member names keys; an open record's unlisted members
    /// aren't in the value and don't count.
    @Test func schemaBasedLengthsCountOnTheValue() throws {
        let schema = try HausSchema(
            parsing: """
                type M = Map String
                type Open = < A >
                type Known = < Abcdefg | Abcdef >
                type Enum = closed < A | Abcdefg | Abcdef >
                type Long = { abcdefg: String }
                type R = { a: String }
                """)
        let six = Limits(maxStringLength: 6)
        let over: [(String, String, HausError.Code)] = [
            ("M", #"{"abcdefg": "x"}"#, .keyTooLong),
            ("M", #"{"abcdef": "abcdefg"}"#, .stringTooLong),
            ("Open", #"{"_tag": "Abcdefg"}"#, .tagTooLong),
            ("Known", #"{"_tag": "Abcdefg"}"#, .tagTooLong),
            ("Enum", #""Abcdefg""#, .tagTooLong),
            ("Long", #"{"abcdefg": "x"}"#, .keyTooLong),
        ]
        for (name, json, code) in over {
            let type = try schema.type(name)
            let e = #expect(throws: HausError.self) { try type.fromJSON(json, limits: six) }
            #expect(e?.code == code, "\(name) \(json)")
        }
        let within: [(String, String)] = [
            ("M", #"{"abcdef": "x"}"#), ("Open", #"{"_tag": "Abcdef"}"#), ("Known", #"{"_tag": "Abcdef"}"#),
            ("Enum", #""Abcdef""#), ("R", #"{"a": "x", "abcdefg": 1}"#), ("R", #"{"a": "x", "b": "abcdefg"}"#),
        ]
        for (name, json) in within {
            let type = try schema.type(name)
            #expect(throws: Never.self) { try type.fromJSON(json, limits: six) }
        }
    }

    @Test func jsonLines() throws {
        let text = "\u{FEFF}{\"_haus\":1,\"_value\":{\"_num\":\"1\"}}\r\n{\"_haus\":1,\"_value\":\"x\"}"
        #expect(try fromHausJSONLines(text) == [1, "x"])
        #expect(try importJSONLines("1\n[2]\n") == [1, .array([2])])
        let empty = #expect(throws: HausError.self) { try importJSONLines("1\n\n2\n") }
        #expect(empty?.code == .jsonSyntax)
        #expect(empty?.position == SourcePosition(line: 2, column: 1))
        let bom = #expect(throws: HausError.self) { try importJSONLines("1\n\u{FEFF}2\n") }
        #expect(bom?.code == .jsonSyntax)
        let path = #expect(throws: HausError.self) {
            try fromHausJSONLines("{\"_haus\":1,\"_value\":\"a\"}\n{\"_haus\":1,\"_value\":{\"_num\":\"01\"}}\n")
        }
        #expect(path?.path == "$[1]._value._num")
        let written = #expect(throws: HausError.self) {
            try toHausJSONLines([1, "abcd"], limits: Limits(maxStringLength: 3))
        }
        #expect(written?.path == "$[1]")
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

    /// JSON Lines has no limit on a line's length: `maxValueLength` bounds
    /// haus streams only.
    @Test func jsonLinesHaveNoLineLimit() throws {
        var reader = JSONLinesReader(.import, limits: Limits(maxValueLength: 3))
        reader.push("[1]\n[1, 2]\n")
        #expect(try reader.next() == .array([1]))
        #expect(try reader.next() == .array([1, 2]))
    }
}
