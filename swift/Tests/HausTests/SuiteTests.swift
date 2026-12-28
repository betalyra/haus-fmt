import Foundation
import Testing

@testable import Haus

/// The shared conformance suite (test-suite/README.md): valid files with
/// their values, canonical forms and hashes; invalid files with their error
/// codes; the format suite; the stream suite; the limits suite.
struct SuiteTests {
    static let validFiles = suite.appendingPathComponent("valid")
    static let invalidFiles = suite.appendingPathComponent("invalid")

    @Test(arguments: files(validFiles, ".haus"))
    func valid(_ name: String) throws {
        let file = Self.validFiles.appendingPathComponent(name)
        let values = try parseAll(bytes: read(file.appendingPathExtension("haus")))

        let expected = try onStack(kibibytes: suiteStack) {
            try readText(file.appendingPathExtension("jsonl")).split(separator: "\n").map {
                try fromSuiteJSON(JSON.parse(String($0))["_value"]!)
            }
        }
        #expect(values == expected)

        let forms = values.map { canonical($0) + "\n" }.joined()
        #expect(forms == readText(file.appendingPathExtension("canonical")))

        #if canImport(CryptoKit)
            let hash = readText(file.appendingPathExtension("hash")).trimmingCharacters(in: .whitespacesAndNewlines)
            #expect(hashAll(values) == hash)
        #endif
    }

    @Test(arguments: files(invalidFiles, ".haus"))
    func invalid(_ name: String) throws {
        let file = Self.invalidFiles.appendingPathComponent(name)
        let code = readText(file.appendingPathExtension("error")).trimmingCharacters(in: .whitespacesAndNewlines)
        let error = thrown(HausError.self) { try parseAll(bytes: read(file.appendingPathExtension("haus"))) }
        #expect(error?.code.rawValue == code)
        #expect((error?.position?.line ?? 0) >= 1 && (error?.position?.column ?? 0) >= 1)
    }

    @Test func suiteCodesAreInTheCatalogue() {
        for dir in [Self.invalidFiles, suite.appendingPathComponent("schema/invalid")] {
            for name in files(dir, ".error") {
                let code = readText(dir.appendingPathComponent(name + ".error")).trimmingCharacters(
                    in: .whitespacesAndNewlines)
                #expect(HausError.Code(rawValue: code) != nil, "\(name): \(code)")
            }
        }
    }
}

/// The format suite (test-suite/format/README.md).
struct FormatSuiteTests {
    /// An input and where its expected outputs are, without the extension.
    struct Case: CustomTestStringConvertible, Sendable {
        let name: String
        let input: URL
        let expected: URL
        var testDescription: String { name }
    }

    static let cases: [Case] = {
        let format = suite.appendingPathComponent("format")
        let own = ["cases", "examples"].flatMap { dir in
            files(format.appendingPathComponent(dir), ".haus").map { name in
                Case(
                    name: "\(dir)/\(name)", input: format.appendingPathComponent("\(dir)/\(name).haus"),
                    expected: format.appendingPathComponent("\(dir)/\(name)"))
            }
        }
        let valid = files(SuiteTests.validFiles, ".haus").map { name in
            Case(
                name: "valid/\(name)", input: SuiteTests.validFiles.appendingPathComponent(name + ".haus"),
                expected: format.appendingPathComponent("valid/\(name)"))
        }
        return own + valid
    }()

    /// The options of a case: `NAME.options`, or the defaults.
    static func options(_ c: Case) throws -> FormatOptions {
        let file = c.expected.appendingPathExtension("options")
        guard exists(file), case .record(let r) = try parse(readText(file)) else { return FormatOptions() }
        return try FormatOptions(
            indent: r["indent"].flatMap { if case .number(let n) = $0 { n.integer() } else { nil } } ?? 2,
            width: r["width"].flatMap { if case .number(let n) = $0 { n.integer() } else { nil } } ?? 80,
            stream: streamOption(r["stream"]))
    }

    /// `stream: True` or `False`; not given, the default (false).
    static func streamOption(_ v: HausValue?) -> Bool {
        switch v {
        case nil: false
        case .variant("True", let args)? where args.isEmpty: true
        case .variant("False", let args)? where args.isEmpty: false
        default: fatalError("not a stream option: \(v!)")
        }
    }

    /// Whether two texts hold the same values.
    static func sameValues(_ a: String, _ b: String) throws -> Bool {
        try parseAll(a) == parseAll(b)
    }

    /// The text formatted as pretty with its comments removed.
    static func withoutComments(_ text: String, _ options: FormatOptions) throws -> String {
        var file = try parseTree(text, limits: Limits())
        func strip(_ item: Item) {
            item.leading = []
            item.trailing = []
            item.node.dangling = []
            item.node.items.forEach(strip)
        }
        file.items.forEach(strip)
        file.dangling = []
        return Output.text { Printer(options).file(file, to: &$0) }
    }

    func withoutBlankLines(_ text: String) -> String {
        text.split(separator: "\n").joined(separator: "\n")
    }

    @Test(arguments: cases)
    func format(_ c: Case) throws {
        let input = readText(c.input)
        let options = try Self.options(c)
        var outputs: [Layout: String] = [:]
        for layout in Layout.allCases {
            var o = options
            o.layout = layout
            let got = try Haus.format(input, o)
            outputs[layout] = got
            #expect(got == readText(c.expected.appendingPathExtension(layout.rawValue)), "\(layout)")
            #expect(try Haus.format(got, o) == got, "\(layout) is not idempotent")
            #expect(try Self.sameValues(got, input), "\(layout) changes the values")
        }
        var pretty = options
        pretty.layout = .pretty
        let fromMinimised = try Haus.format(outputs[.minimised]!, pretty)
        #expect(fromMinimised == (try Haus.format(outputs[.compact]!, pretty)))
        #expect(withoutBlankLines(fromMinimised) == withoutBlankLines(try Self.withoutComments(input, pretty)))
        // No pretty line ends in a space or tab outside a comment: trimming them keeps the values.
        let trimmed = outputs[.pretty]!.split(separator: "\n", omittingEmptySubsequences: false).map {
            String($0.reversed().drop { $0 == " " || $0 == "\t" }.reversed())
        }
        #expect(try Self.sameValues(trimmed.joined(separator: "\n"), input))
    }

    /// A case of options.cases.haus: the pretty layout's `indent` and `width`,
    /// `stream`, and the text limit.
    struct OptionsCase: CustomTestStringConvertible, Sendable {
        enum Result: Equatable, Sendable {
            case text(String)
            case tooLong
            case rejected
        }

        let input: String
        /// The options given; nil: not given, the default applies.
        let indent: Int?
        let width: Int?
        let stream: Bool
        let limits: Limits
        let result: Result
        var testDescription: String {
            "\(input.debugDescription) indent \(indent.map(String.init) ?? "-") width \(width.map(String.init) ?? "-")"
                + (stream ? " stream" : "")
        }
    }

    static let optionsCases: [OptionsCase] = {
        let values = try! parseAll(readText(suite.appendingPathComponent("format/options.cases.haus")))
        return values.map { v in
            guard case .string(let input)? = v["input"], case .variant(let tag, let args)? = v["result"] else {
                fatalError("not a case: \(v)")
            }
            func int(_ key: String) -> Int? {
                guard let n = v[key] else { return nil }
                guard case .number(let n) = n, let i = n.integer() else { fatalError("not an option: \(v)") }
                return i
            }
            let result: OptionsCase.Result =
                switch (tag, args.first) {
                case ("Ok", .string(let text)?): .text(text)
                case ("TooLong", nil): .tooLong
                case ("Rejected", nil): .rejected
                default: fatalError("not a result: \(v)")
                }
            return OptionsCase(
                input: input, indent: int("indent"), width: int("width"), stream: streamOption(v["stream"]),
                limits: int("maxTextLength").map { Limits(maxTextLength: $0) } ?? Limits(), result: result)
        }
    }()

    @Test func hasOptionsCases() {
        #expect(!Self.optionsCases.isEmpty)
    }

    /// The options of the pretty layout themselves (format/README.md): 0 is 0,
    /// and a negative number is rejected (`FormatOptions` throws). The inputs
    /// have no comments, so `stringifyAll` writes the same text.
    @Test(arguments: optionsCases)
    func options(_ c: OptionsCase) async throws {
        let (input, indent, width) = (c.input, c.indent ?? 2, c.width ?? 80)
        guard c.result == .rejected else {
            let options = try FormatOptions(indent: indent, width: width, stream: c.stream, limits: c.limits)
            let values = try parseAll(input)
            for write in [{ try Haus.format(input, options) }, { try stringifyAll(values, options) }] {
                do {
                    let text = try write()
                    #expect(.text(text) == c.result)
                } catch let error as HausError {
                    #expect(c.result == .tooLong && error.code == .textTooLong)
                }
            }
            return
        }
        thrown(FormatOptionsError.self) { try FormatOptions(indent: indent, width: width) }
        // Rejected: in a process of its own, so that a formatter that traps on
        // the options fails this case and not the whole run. Exit code 0:
        // rejected (thrown); 2: formatted anyway; a signal: it trapped.
        await #expect(processExitsWith: .success) {
            [input = input as String, indent = indent as Int, width = width as Int] in
            do {
                _ = try Haus.format(input, FormatOptions(indent: indent, width: width))
                exit(2)
            } catch {
                exit(0)
            }
        }
    }
}

/// The stream suite (test-suite/README.md, "Stream suite"): each case whole,
/// one byte at a time, and split in two at every byte; the cases with
/// `whole` parsed whole; single documents (document.cases.haus). Typed
/// streams are `TypedStreamSuiteTests`, in SchemaTests.swift.
struct StreamSuiteTests {
    /// The values read, or the code of the error.
    enum Outcome: Equatable, Sendable {
        case values([HausValue])
        case error(HausError.Code)
    }

    struct Case: CustomTestStringConvertible, Sendable {
        /// A text, or bytes that aren't one.
        let text: [UInt8]
        /// The reader's text limit, for each value.
        let maxValueLength: Int
        let strict: Bool
        let result: Outcome
        /// `before`: the values given before the error, when the case gives them.
        let before: [HausValue]?
        /// `whole`: what parsing the whole text gives, with the default limits.
        let whole: Outcome?
        /// `line` and `column`: where the error is, for every split, when the case gives them.
        let place: [Int]?
        var testDescription: String {
            let text = String(decoding: text, as: UTF8.self).debugDescription
            return "\(text) max \(maxValueLength)\(strict ? " strict" : "")"
        }
    }

    /// `Ok([values])` or `Err("code")`.
    static func outcome(_ v: HausValue) -> Outcome {
        switch v {
        case .variant("Ok", let args) where args.count == 1:
            if case .array(let values) = args[0] { return .values(values.elements) }
        case .variant("Err", let args) where args.count == 1:
            if case .string(let code) = args[0], let code = HausError.Code(rawValue: code) { return .error(code) }
        default: break
        }
        fatalError("not a result: \(v)")
    }

    static let cases: [Case] = {
        let values = try! parseAll(readText(suite.appendingPathComponent("stream/limits.cases.haus")))
        return values.map { v in
            guard case .number(let max)? = v["maxValueLength"], let result = v["result"].map(outcome)
            else { fatalError("not a case: \(v)") }
            let before: [HausValue]? = if case .array(let values)? = v["before"] { values.elements } else { nil }
            let place: [Int]? =
                switch (v["line"], v["column"]) {
                case (nil, nil): nil
                case (.number(let line)?, .number(let column)?): [line.integer()!, column.integer()!]
                default: fatalError("not a place: \(v)")
                }
            return Case(
                text: text(v), maxValueLength: max.integer()!, strict: v["strict"] == .tag("True"), result: result,
                before: before, whole: v["whole"].map(outcome), place: place)
        }
    }()

    /// Reads the pieces as one stream: the values, or those before the error
    /// and its code and place.
    static func read(_ c: Case, _ pieces: [[UInt8]]) -> (Outcome, before: [HausValue], place: [Int]?) {
        var reader = StreamReader(limits: Limits(maxTextLength: c.maxValueLength), strict: c.strict)
        var values: [HausValue] = []
        do {
            for piece in pieces {
                reader.push(piece)
                while let v = try reader.next() { values.append(v) }
            }
            reader.finish()
            while let v = try reader.next() { values.append(v) }
            return (.values(values), [], nil)
        } catch {
            return (.error(error.code), values, error.position.map { [$0.line, $0.column] })
        }
    }

    @Test func count() {
        #expect(Self.cases.count >= 32)
        #expect(Self.cases.contains { $0.place != nil } && Self.cases.contains { $0.before != nil })
    }

    /// Each case whole, a byte at a time, and split in two at every byte.
    @Test(arguments: cases)
    func stream(_ c: Case) {
        var splits = [[c.text], c.text.map { [$0] }]
        splits += (0...c.text.count).map { [Array(c.text[..<$0]), Array(c.text[$0...])] }
        for pieces in splits {
            let (got, before, place) = Self.read(c, pieces)
            #expect(got == c.result, "\(pieces)")
            if let want = c.before { #expect(before == want, "\(pieces)") }
            if let want = c.place { #expect(place == want, "\(pieces)") }
        }
    }

    @Test func hasWholeCases() {
        #expect(Self.cases.contains { $0.whole != nil })
    }

    /// `whole`: parsing the whole text, as `parseAll` with the default limits.
    @Test(arguments: cases.filter { $0.whole != nil })
    func parsedWhole(_ c: Case) {
        switch Result(catching: { () throws(HausError) in try parseAll(bytes: c.text) }) {
        case .success(let values): #expect(c.whole == .values(values))
        case .failure(let error): #expect(c.whole == .error(error.code))
        }
    }

    /// A case of document.cases.haus: a text, and what `parse` gives for it.
    struct Document: CustomTestStringConvertible, Sendable {
        let text: [UInt8]
        let result: Outcome
        var testDescription: String { String(decoding: text, as: UTF8.self).debugDescription }
    }

    /// The `text` of a case: a string, or bytes that aren't UTF-8.
    static func text(_ v: HausValue) -> [UInt8] {
        switch v["text"] {
        case .string(let s)?: Array(s.utf8)
        case .bytes(let b)?: b
        default: fatalError("not a case: \(v)")
        }
    }

    static let documents: [Document] = {
        let values = try! parseAll(readText(suite.appendingPathComponent("stream/document.cases.haus")))
        return values.map { v in
            guard case .variant(let tag, let args)? = v["result"] else { fatalError("not a case: \(v)") }
            let result: Outcome =
                switch (tag, args.first) {
                case ("Ok", let value?): .values([value])
                case ("Err", .string(let code)?): .error(HausError.Code(rawValue: code)!)
                default: fatalError("not a result: \(v)")
                }
            return Document(text: text(v), result: result)
        }
    }()

    @Test func hasDocuments() {
        #expect(!Self.documents.isEmpty)
    }

    /// Single documents (spec §6, as `parse`): one value, with or without a
    /// comma after it; none, or two or more, is `not-one-value`.
    @Test(arguments: documents)
    func document(_ d: Document) {
        let got: Outcome
        do {
            got = .values([try parse(bytes: d.text)])
        } catch {
            got = .error(error.code)
        }
        #expect(got == d.result)
    }
}

/// The limits suite, test-suite/limits/cases.haus (spec §7): each case with
/// limits of its own. The head of the file says how a case is written.
struct LimitsSuiteTests {
    enum Action: String { case Parse, Stream, ReadJson, ImportJson, ReadJsonLines, Write }

    struct Case: CustomTestStringConvertible, Sendable {
        let action: Action
        let text: [UInt8]
        let limits: Limits
        let result: StreamSuiteTests.Outcome
        /// The error's line and column, when the case gives them.
        let place: [Int]?
        let testDescription: String
    }

    struct NotACase: Error, Equatable {
        let why: String
    }

    static func integer(_ v: HausValue) throws(NotACase) -> Int {
        switch v {
        case .tag("Unsupported"): return Limits.maxSupportedDepth + 1
        case .number(let n): if let n: Int = n.integer() { return n }
        default: break
        }
        throw NotACase(why: "not an integer: \(v)")
    }

    /// A case; anything unknown is an error, so that none is left out silently.
    static func load(_ v: HausValue) throws(NotACase) -> Case {
        guard case .record(let fields) = v else { throw NotACase(why: "not a record") }
        var (action, limits, line, column): (Action?, Limits, Int?, Int?) = (nil, Limits(), nil, nil)
        for (key, value) in fields {
            switch key {
            case "do":
                guard case .variant(let tag, _) = value, let known = Action(rawValue: tag.description) else {
                    throw NotACase(why: "unknown do")
                }
                action = known
            case "text", "result": break
            case "maxDepth": limits.maxDepth = try integer(value)
            case "maxNumberLength": limits.maxNumberLength = try integer(value)
            case "maxExponent": limits.maxExponent = try integer(value)
            case "maxTextLength": limits.maxTextLength = try integer(value)
            case "line": line = try integer(value)
            case "column": column = try integer(value)
            default: throw NotACase(why: "unknown field \(key)")
            }
        }
        guard let action, let result = v["result"], (line == nil) == (column == nil) else {
            throw NotACase(why: "a field is missing")
        }
        return Case(
            action: action, text: StreamSuiteTests.text(v), limits: limits,
            result: StreamSuiteTests.outcome(result), place: line.map { [$0, column!] }, testDescription: canonical(v))
    }

    static let cases: [Case] = {
        try! parseAll(readText(suite.appendingPathComponent("limits/cases.haus"))).map { try load($0) }
    }()

    static let anything = try! HausSchema(parsing: "type A = Any").type("A")

    /// What the case's `do` gives, a text that is read in pieces from `pieces`.
    static func run(_ c: Case, _ pieces: [[UInt8]]) throws(HausError) -> [HausValue] {
        var values: [HausValue] = []
        switch c.action {
        case .Parse: return [try parse(bytes: c.text, limits: c.limits)]
        case .Stream:
            var reader = StreamReader(limits: c.limits)
            for piece in pieces {
                reader.push(piece)
                while let v = try reader.next() { values.append(v) }
            }
            reader.finish()
            while let v = try reader.next() { values.append(v) }
            return values
        case .ReadJson: return [try fromHausJSON(bytes: c.text, limits: c.limits)]
        case .ImportJson: return [try importJSON(bytes: c.text, limits: c.limits)]
        case .ReadJsonLines:
            var reader = JSONLinesReader(.selfDescribing, limits: c.limits)
            for piece in pieces {
                reader.push(piece)
                while let v = try reader.next() { values.append(v) }
            }
            reader.finish()
            while let v = try reader.next() { values.append(v) }
            return values
        case .Write: return [try anything.encode(parse(bytes: c.text), limits: c.limits)]
        }
    }

    @Test func hasCases() {
        #expect(!Self.cases.isEmpty)
    }

    /// Each case; one read in pieces whole, a byte at a time, and split in two at every byte.
    @Test(arguments: cases)
    func limits(_ c: Case) {
        var splits = [[c.text], c.text.map { [$0] }]
        splits += (0...c.text.count).map { [Array(c.text[..<$0]), Array(c.text[$0...])] }
        for pieces in splits {
            do {
                #expect(try .values(Self.run(c, pieces)) == c.result, "\(pieces)")
            } catch {
                #expect(.error(error.code) == c.result, "\(pieces)")
                if let want = c.place { #expect(error.position.map { [$0.line, $0.column] } == want, "\(pieces)") }
            }
        }
    }

    @Test(arguments: [
        (#"{ do: Other, text: "1", result: Ok([1]) }"#, "unknown do"),
        (#"{ do: Parse, maxDeep: 1, text: "1", result: Ok([1]) }"#, "unknown field maxDeep"),
    ])
    func refuses(_ text: String, _ why: String) {
        #expect(throws: NotACase(why: why)) { try Self.load(parse(text)) }
    }
}
