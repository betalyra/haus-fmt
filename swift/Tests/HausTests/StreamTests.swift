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
        let error = #expect(throws: HausError.self) { try reader.next() }
        #expect(error?.code == .invalidUtf8)
        #expect(error?.position == SourcePosition(line: 1, column: before.unicodeScalars.count + 1))
        // Nothing more is read, and the error stays.
        reader.push("1,")
        #expect((#expect(throws: HausError.self) { try reader.next() })?.code == .invalidUtf8)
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
            #expect(Self.read(chunks, limits: Limits(maxValueLength: 5)).error?.code == .valueTooLong)
            #expect(Self.read(chunks, limits: Limits(maxValueLength: 7)).error?.code == .invalidUtf8)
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
        await #expect(throws: Lost.self) { try await values.next() }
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
}
