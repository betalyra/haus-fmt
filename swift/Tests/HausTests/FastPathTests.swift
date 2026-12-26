import Testing

@testable import Haus

/// The quick ways give what the long ones do.
struct FastPathTests {
    /// A decimal literal of random digits, often at the edges of the quick way: 6 or 7 and 15 or 16 digits,
    /// zeros at either end.
    private func randomLiteral(_ random: inout SeededGenerator) -> String {
        func digits(_ n: Int) -> String {
            String((0..<n).map { _ in "0012345678990".randomElement(using: &random)! })
        }
        let whole = String(digits(Int.random(in: 1...17, using: &random)).drop { $0 == "0" })
        let sign = Bool.random(using: &random) ? "-" : ""
        let fraction = Bool.random(using: &random) ? "." + digits(Int.random(in: 1...17, using: &random)) : ""
        return sign + (whole.isEmpty || Bool.random(using: &random) ? "0" : whole) + fraction
    }

    @Test func spelledFloats() {
        var random = SeededGenerator(state: 15)
        let edges = [
            "0", "-0", "0.0", "-0.0", "1.0", "10", "0.1", "0.10", "0.000001", "0.0000001", "0.00000123", "999999",
            "9999999", "16777217", "999999999999999", "9999999999999999", "9007199254740993", "1e5", "1e-7", "1.5e300",
        ]
        for literal in edges + (0..<20_000).map({ _ in randomLiteral(&random) }) {
            for width in [FloatWidth.bits32, .bits64] where isSpelledFloat(literal, width) {
                #expect(floatSpelling(roundToFloat(literal, width), width) == literal, "\(literal), \(width)")
            }
        }
        #expect(isSpelledFloat("-122.4194155", .bits64) && !isSpelledFloat("-122.4194155", .bits32))
    }

    @Test func floatSpellings() {
        let spellings: [(Double, String)] = [
            (0, "0"), (-0.0, "-0"), (1, "1"), (-2.5, "-2.5"), (100, "100"), (1e16, "10000000000000000"),
            (1.8014398509481984e16, "18014398509481984"), (1.2e20, "120000000000000000000"),
            (1e21, "1e21"), (1.25e21, "1.25e21"), (0.0001, "0.0001"), (0.00001, "0.00001"),
            (-0.0000125, "-0.0000125"), (0.000001, "0.000001"), (1e-7, "1e-7"), (-1.5e-7, "-1.5e-7"),
            (5e-324, "5e-324"), (1.7976931348623157e308, "1.7976931348623157e308"),
        ]
        for (f, spelling) in spellings { #expect(floatSpelling(f, .bits64) == spelling) }
        #expect(floatSpelling(Double(Float(16_777_216)), .bits32) == "16777216")
        #expect(floatSpelling(Double(Float(3.4e38)), .bits32) == "3.4e38")
        #expect(floatSpelling(Double(Float(0.1)), .bits32) == "0.1")
    }

    @Test func specialCharacters() {
        var random = SeededGenerator(state: 4)
        let characters = Array("aaaaaaaaaa zZ\u{1}\u{1F}\u{7F}\"\\\n é°\u{85}€\u{2028}\u{202E}𝄞".unicodeScalars)
        for _ in 0..<5_000 {
            var text = ""
            for _ in 0..<Int.random(in: 0...40, using: &random) {
                let plain = Int.random(in: 0..<4, using: &random) > 0
                text.unicodeScalars.append(plain ? "x" : characters.randomElement(using: &random)!)
            }
            // Each character by itself.
            var expected: [Int] = []
            var at = 0
            for c in text.unicodeScalars {
                if Special(c.value) != nil { expected.append(at) }
                at += String(c).utf8.count
            }
            let found = withUTF8(text) { b in
                var (found, from) = ([Int](), 0)
                while let (at, special) = nextSpecial(b, from: from, to: b.count) {
                    found.append(at)
                    from = at + special.width
                }
                return found
            }
            #expect(found == expected, "\(text.debugDescription)")
        }
    }

    /// Fields in the type's order, in another one, with some left out, and unknown ones.
    @Test func fieldsInAnyOrder() throws {
        let names = (0..<20).map { "f\($0)" }
        let fields = names.map { "\($0)?: Int" }.joined(separator: ", ")
        let type = try HausSchema(parsing: "type R = { \(fields) }").type("R")
        var random = SeededGenerator(state: 9)
        for _ in 0..<200 {
            var picked = (names + ["g", "f20"]).filter { _ in Bool.random(using: &random) }
            if Bool.random(using: &random) { picked.shuffle(using: &random) }
            let value = HausValue.record(try HausRecord(picked.map { (key: $0, value: .string($0)) }))
            let numbers = HausValue.record(try HausRecord(picked.map { (key: $0, value: 1) }))
            let known = picked.filter(names.contains)
            guard case .record(let decoded) = try type.decode(numbers).reveal() else { continue }
            #expect(decoded.keys == known)
            // The first wrong field is the one the error names.
            let error = thrown(HausError.self) { try type.decode(value) }
            #expect(error?.path == known.first.map { "$." + $0 })
        }
    }
}
