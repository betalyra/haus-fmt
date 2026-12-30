import Foundation
import Haus
import Testing

/// The stream reader chunk by chunk (spec §4, §6, §7), beyond the shared suite:
/// when each value and each error comes.
struct StreamTests {
    /// What a reader gives for `chunks`: the values, then the error's code and place.
    static func read(_ chunks: [[UInt8]], limits: Limits = Limits()) -> (values: [HausValue], error: HausError?) {
        var reader = StreamReader(limits: limits)
        var values: [HausValue] = []
        do {
            for chunk in chunks {
                reader.push(chunk)
                while let v = try reader.next() { values.append(v) }
            }
            reader.finish()
            while let v = try reader.next() { values.append(v) }
            return (values, nil)
        } catch {
            return (values, error)
        }
    }

    /// Bytes that aren't UTF-8 fail when they arrive, not when the value they
    /// are in ends: a run of continuation bytes, which counts as no
    /// characters, never grows what the reader holds (spec §7, "Memory").
    @Test(arguments: ["", "\"", "/*", "1, [2, ", "\u{FEFF}"])
    func invalidUTF8FailsAsItArrives(_ before: String) throws {
        var reader = StreamReader()
        reader.push(before)
        while try reader.next() != nil {}
        reader.push([UInt8](repeating: 0x80, count: 1 << 16))
        let error = thrown(HausError.self) { try reader.next() }
        #expect(error?.code == .invalidUtf8)
        #expect(error?.position == SourcePosition(line: 1, column: before.unicodeScalars.count + 1))
        // Nothing more is read, and the error stays.
        reader.push("1,")
        #expect((thrown(HausError.self) { try reader.next() })?.code == .invalidUtf8)
    }

    /// Errors come in the order of the input: the values before the bad byte,
    /// a mistake in an item before it, then the bad byte, wherever the input
    /// is cut.
    @Test(arguments: [
        ("1, [2], \"a", [0xFF, 0x22, 0x2C], 2, HausError.Code.invalidUtf8, 1, 11),
        ("1, [2,,], \"a", [0xFF, 0x22, 0x2C], 1, .expectedValue, 1, 7),
        // The item of the bad byte is checked for UTF-8 before it is parsed.
        ("1, 2 3 ", [0xC0, 0x80, 0x2C], 1, .invalidUtf8, 1, 8),
        ("1,\n\"é\", \"é", [0xE2, 0x82, 0x22, 0x2C], 2, .invalidUtf8, 2, 8),
        // A character cut short: by another one, and by the end of the input.
        ("1,", [0xF0, 0x9F, 0x98, 0x2C], 1, .invalidUtf8, 1, 3),
        ("1,", [0xF0, 0x9F, 0x98], 1, .invalidUtf8, 1, 3),
        ("\u{FEFF}1,", [0xED, 0xA0, 0x80], 1, .invalidUtf8, 1, 4),
        ("", [0xEF, 0xBB], 0, .invalidUtf8, 1, 1),
    ])
    func errorsInOrder(
        _ text: String, _ bad: [UInt8], _ values: Int, _ code: HausError.Code, _ line: Int, _ column: Int
    ) {
        let bytes = Array(text.utf8) + bad
        for cut in 0...bytes.count {
            for chunks in [[Array(bytes[..<cut]), Array(bytes[cut...])], bytes.map { [$0] }] {
                let got = Self.read(chunks)
                // Cut before the bad byte, an unfinished item may be seen to be wrong first (spec §4), but isn't here.
                #expect(got.values.count == values, "cut at \(cut)")
                #expect(got.error?.code == code, "cut at \(cut)")
                #expect(got.error?.position == SourcePosition(line: line, column: column), "cut at \(cut)")
            }
        }
    }

    /// A value over the limit comes before a bad byte after the limit.
    @Test func theLimitComesBeforeALaterBadByte() {
        let bytes = Array("\"éééééé".utf8) + [0x80]
        for cut in 0...bytes.count {
            let chunks = [Array(bytes[..<cut]), Array(bytes[cut...])]
            #expect(Self.read(chunks, limits: Limits(maxTextLength: 5)).error?.code == .textTooLong)
            #expect(Self.read(chunks, limits: Limits(maxTextLength: 7)).error?.code == .invalidUtf8)
        }
    }

    /// What random streams are made of: every token, and the starts and ends
    /// of the ones that can go wrong.
    static let pieces: [[UInt8]] =
        [
            "\"", "\"\"\"", "\\", "\n", "\r", "\r\n", ",", ", ", "1", "x", "x\"", "X", "[", "]", "{", "}", "(", ")",
            "/",
            "*", "//", "/*", "*/", " ", "\t", "a: ", "é", "ab", "T", "\"a\"", "[1]", "1,", "\"\"\"\n  a\n  \"\"\"",
            "\u{FEFF}", "#haus", "#hau", "s",
        ].map { Array($0.utf8) } + [[0xFF], [0xC3]]

    /// A reader gives the same values and the same error however its input is
    /// cut (spec §6, streams.reader.any-pieces), and what parsing the text as
    /// a whole gives where neither passes a limit.
    @Test func anyPiecesOfRandomStreams() {
        var random = SeededGenerator(state: 7)
        for _ in 0..<30_000 {
            let count = Int.random(in: 1...12, using: &random)
            let text = (0..<count).flatMap { _ in Self.pieces.randomElement(using: &random)! }
            let limits = Limits(maxTextLength: .random(in: 1...20, using: &random))
            let whole = Self.read([text], limits: limits)
            let cut = Int.random(in: 0...text.count, using: &random)
            for chunks in [text.map { [$0] }, [Array(text[..<cut]), Array(text[cut...])]] {
                let got = Self.read(chunks, limits: limits)
                #expect(got.values == whole.values && got.error == whole.error, "\(text) \(limits.maxTextLength)")
            }
            let (values, error) = Self.read([text])
            let parsed = Result { () throws(HausError) in try parseAll(bytes: text) }
            if case .success(let all) = parsed {
                #expect(error == nil && values == all, "\(text)")
            } else {
                #expect(error != nil, "\(text)")
                if parsed.failure?.code != .invalidUtf8 { #expect(error == parsed.failure, "\(text)") }
            }
        }
    }

    /// An item that can't go on is an error at once, also when the source
    /// waits for an answer (spec §6, streams.reader.item-ends-early).
    @Test(arguments: [
        ("[1}", HausError.Code.unexpectedCloser, 3), ("]", .expectedValue, 1), ("\"a\n", .stringLineBreak, 3),
        ("\"\"\"a", .blockStringOpening, 4), ("x\"0a\n", .bytesNotHex, 5), ("\"\"\"\r ", .blockStringOpening, 4),
        ("#haus", .versionDirective, 1), ("\u{FEFF}#haus", .versionDirective, 2),
    ])
    func endsEarly(_ text: String, _ code: HausError.Code, _ column: Int) {
        var reader = StreamReader()
        reader.push(text)
        let error = thrown(HausError.self) { try reader.next() }
        #expect(error?.code == code)
        #expect(error?.position == SourcePosition(line: 1, column: column))
    }

    /// A reader called until it gives nil holds the text of one value and
    /// the last chunk, however long the stream is and wherever it is cut.
    @Test func boundedMemory() throws {
        var reader = StreamReader(limits: Limits(maxTextLength: 100))
        let item = Array(("\"" + String(repeating: "😀", count: 97) + "\",").utf8)
        for i in 0..<20_000 {
            for chunk in [item[..<(i % item.count)], item[(i % item.count)...]] {
                reader.push(chunk)
                while try reader.next() != nil {}
                let held = Mirror(reflecting: reader).descendant("input", "bytes") as? [UInt8]
                #expect((held?.count ?? .max) <= 4 * 100 + 2 * item.count)
            }
        }
    }

    /// Values whose last token is each one the reader looks ahead in, and
    /// whose text holds commas the scanner must see past.
    static let items = [
        "1", "\"\"", "\"a\"", #""a\\""#, #""\",""#, "x\"\"", "x\"0a\"", "x", "T { x: 1 }", "\"é😀\"", "[]",
        "\"\"\"\n  a, \"\", \\\"\"\" b\n  \"\"\"", "/* , /* \" */ */ 1", "// , \"\n1", "1 /* x\" */", "1 // \"\"\"\n",
        "{ x: x\"00\", \"\": \"\" }", "Some(\"/\", \"*\")", "[\"a\", \"\"]",
    ]

    /// A value is given with the chunk its comma is in, however the input is
    /// cut: one byte at a time, and a byte order mark or not.
    @Test(arguments: ["", "\u{FEFF}"])
    func aValueIsGivenAtItsComma(_ mark: String) throws {
        var reader = StreamReader()
        for byte in mark.utf8 {
            reader.push([byte])
            #expect(try reader.next() == nil)
        }
        for item in Self.items where item != "x" {
            for byte in item.utf8 {
                reader.push([byte])
                #expect(try reader.next() == nil, "\(item)")
            }
            reader.push(",")
            #expect(try reader.next() == parse(item), "\(item)")
        }
        reader.finish()
        #expect(try reader.next() == nil)
    }

    /// The same values, and the same errors at the same places, wherever the
    /// input is cut in three.
    @Test func cutAnywhere() throws {
        let texts =
            Self.items.map { "\u{FEFF}\($0), \($0)" } + ["\"a\n\", 2", "1, /", "1, \"\"\"", "1, \"\\", "1, /* *"]
        for text in texts {
            let bytes = Array(text.utf8)
            let whole = Self.read([bytes])
            for i in 0...bytes.count {
                for j in i...min(i + 4, bytes.count) {
                    let got = Self.read([Array(bytes[..<i]), Array(bytes[i..<j]), Array(bytes[j...])])
                    #expect(got.values == whole.values, "\(text.debugDescription) cut at \(i), \(j)")
                    #expect(got.error == whole.error, "\(text.debugDescription) cut at \(i), \(j)")
                }
            }
        }
    }

    /// A source that fails after delivering data: the values completed in it
    /// come before its error, and what follows them is no value.
    @Test func aFailingSourceComesAfterItsValues() async throws {
        struct Lost: Error {}
        let chunks = AsyncThrowingStream<[UInt8], any Error> { continuation in
            continuation.yield(Array("1, \"\",3".utf8))
            continuation.finish(throwing: Lost())
        }
        var values = HausValues(chunks).makeAsyncIterator()
        #expect(try await values.next() == 1)
        #expect(try await values.next() == "")
        await thrown(Lost.self) { try await values.next() }
        #expect(try await values.next() == nil)
    }

    /// Input after the end is a mistake in the program, which stops it, as documented.
    @Test func pushAfterFinishStopsTheProgram() async {
        await #expect(processExitsWith: .failure) {
            var reader = StreamReader()
            reader.finish()
            reader.push("1,")
        }
    }

    /// CVE-2026-18401 / 68494: 1-byte chunked streaming numbers respect maxTextLength and maxNumberLength.
    @Test func chunkedStreamingNumbersRespectLimits() {
        var reader = StreamReader(limits: Limits(maxNumberLength: 10, maxTextLength: 32))
        var fed = 0
        var code: HausError.Code?
        for _ in 0..<500 {
            fed += 1
            reader.push([UInt8(ascii: "9")])
            do {
                while try reader.next() != nil {}
            } catch let e {
                code = e.code
                break
            }
        }
        #expect(code == .textTooLong)
        #expect(fed <= 34)

        let numLimits = Limits(maxNumberLength: 10, maxTextLength: 1000)
        for text in ["99999999999,", "99999999999", "0xfffffffffff,"] {
            let chunks = text.utf8.map { [$0] }
            let got = Self.read(chunks, limits: numLimits)
            #expect(got.error?.code == .numberTooLong, "\(text)")
        }
    }

    /// CVE-2026-89425 / CVE-2025-49128: huge invalid tokens keep error messages bounded and leak nothing inside Secret.
    @Test func hugeInvalidTokenErrorIsBounded() throws {
        let huge = String(repeating: "a", count: 1_000_000)
        let dup = thrown(HausError.self) { try parse("{ \(huge): 1, \(huge): 2 }") }
        #expect(dup?.code == .duplicateKey)
        #expect((dup?.message.utf8.count ?? 9999) < 512)

        let root = try HausSchema(parsing: "type R = { s: Secret Int }").type("R")
        let secretTag = "SecretToken" + String(repeating: "x", count: 100_000)
        let sec = thrown(HausError.self) { try root.decode(parse("{ s: \(secretTag) }")) }
        #expect(sec?.code == .invalidSecret)
        #expect(sec?.message.contains("SecretToken") == false)
        #expect((sec?.message.utf8.count ?? 9999) < 512)
    }
}
