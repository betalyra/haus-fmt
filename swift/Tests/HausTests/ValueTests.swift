import Haus
import Testing

/// Haus equality (spec §2) and the value API.
struct ValueTests {
    /// "café" with a precomposed é (NFC) and with e and a combining acute accent (NFD).
    let nfc = "caf\u{E9}"
    let nfd = "cafe\u{301}"

    @Test func swiftEqualsNFCAndNFD() {
        // The reason for the tests below: Swift compares strings by canonical equivalence.
        #expect(nfc == nfd)
    }

    @Test func stringsCompareByCodePoint() throws {
        #expect(HausValue.string(nfc) != .string(nfd))
        #expect(try parse("\"caf\\u{E9}\"") == .string(nfc))
        #expect(try parse("\"cafe\\u{301}\"") == .string(nfd))
        #expect(Set<HausValue>([.string(nfc), .string(nfd)]).count == 2)
        // Different bytes, though Swift's `==` calls the two texts equal.
        #expect(try !canonical(.string(nfc)).utf8.elementsEqual(canonical(.string(nfd)).utf8))
    }

    @Test func keysCompareByCodePoint() throws {
        // Two keys, not a duplicate (spec §4).
        let r = try parse("{ \"\(nfc)\": 1, \"\(nfd)\": 2 }")
        #expect(r[nfc] == 1)
        #expect(r[nfd] == 2)
        #expect(try HausRecord([(nfc, 1), (nfd, 2)]).count == 2)
        #expect(throws: HausError.self) { try HausRecord([(nfc, 1), (nfc, 2)]) }
        // A record with an NFC key isn't one with the NFD key.
        #expect(HausValue.record(try HausRecord([(nfc, 1)])) != .record(try HausRecord([(nfd, 1)])))
    }

    @Test func keysCompareByCodePointInLargeRecords() throws {
        // From KeyIndex.few fields on, keys are chained by a hash.
        let many = (0..<40).map { (key: "k\($0)", value: HausValue(integerLiteral: $0)) }
        let r = try HausRecord(many + [(nfc, 1), (nfd, 2)])
        #expect(r[nfc] == 1 && r[nfd] == 2 && r["k39"] == 39 && r["k40"] == nil)
        #expect(throws: HausError.self) { try HausRecord(many + [("k3", 0)]) }
        let text =
            "{" + many.map { "\($0.key): \($0.value)" }.joined(separator: ", ") + ", \"\(nfc)\": 1, \"\(nfd)\": 2 }"
        #expect(try parse(text) == .record(r))
        let error = #expect(throws: HausError.self) {
            try parse("{" + many.map { "\($0.key): 1" }.joined(separator: ", ") + ", k7: 2 }")
        }
        #expect(error?.code == .duplicateKey)
    }

    /// Keys made to collide in the cheap hash (same length, same first and
    /// last eight bytes) switch the index to the seeded one.
    @Test func collidingKeys() throws {
        let keys = (0..<3000).map { "aaaaaaaa" + String(1_000_000 + $0).dropFirst() + "zzzzzzzz" }
        let fields = keys.map { (key: $0, value: HausValue(integerLiteral: 1)) }
        let r = try HausRecord(fields)
        #expect(keys.allSatisfy { r[$0] == 1 } && r["aaaaaaaa999999zzzzzzzz"] == nil)
        let error = #expect(throws: HausError.self) { try HausRecord(fields + [(keys[1234], 2)]) }
        #expect(error?.code == .duplicateKey)
    }

    @Test func recordsIgnoreFieldOrder() throws {
        let a = try parse("{ a: 1, b: [2, 3] }")
        let b = try parse("{ b: [2, 3], a: 1 }")
        #expect(a == b)
        #expect(a.hashValue == b.hashValue)
        #expect(try canonical(a) == "{a:1,b:[2,3]}")
    }

    @Test func numbersCompareByNormalizedLiteral() throws {
        #expect(try parse("1_000") == parse("1000"))
        #expect(try parse("0xFF") == 255)
        #expect(try parse("1E+05") == parse("1e5"))
        #expect(try parse("-0x0") == parse("-0"))
        #expect(try parse("1.0") != 1)
        #expect(try parse("1e2") != 100)
    }

    @Test func recordPayloadsAreOneRecordArgument() throws {
        let braces = try parse("Circle { r: 1 }")
        #expect(braces == (try parse("Circle({ r: 1 })")))
        #expect(try braces == .tag("Circle", .record(["r": 1])))
        #expect(braces["r"] == 1)
    }

    @Test func kindsDiffer() throws {
        #expect(try parse("x\"61\"") != "a")
        #expect(try parse("x\"01\"") != .array([1]))
        #expect(try parse("None") != .tag("Some"))
    }

    @Test func numbers() throws {
        let n = try HausNumber("-1_234")
        #expect(n.literal == "-1234")
        #expect(n.integer() == -1234)
        #expect(n.integer(as: UInt8.self) == nil)
        #expect(try HausNumber("0x10").literal == "16")
        #expect(try HausNumber("12.50").literal == "12.50")
        #expect(try HausNumber("12.50").integer() == nil)
        #expect(try HausNumber("1E+05").literal == "1e5")
        #expect(try HausNumber("1e-0").literal == "1e0")
        #expect(HausNumber(Int64.min).literal == "-9223372036854775808")
        for bad in ["", "01", "1.", "+1", ".5", "1_", "0X1", "1 ", "abc"] {
            let error = #expect(throws: HausError.self) { try HausNumber(bad) }
            #expect(error?.code == .invalidNumber, "\(bad)")
        }
    }

    /// The constructors apply the default limits, to the normalized literal
    /// (spec §11, format.values.number-limits-written): what a parser with
    /// those limits reads back.
    @Test func numbersWithinTheLimits() throws {
        let nines = String(repeating: "9", count: 1000)
        let hex = "0x" + String(repeating: "f", count: 829)
        for (text, literal) in [
            ("1e6144", "1e6144"), ("-1E+006144", "-1e6144"), (nines, nines),
            (String(repeating: "9_", count: 999) + "9", nines), ("-" + nines.dropLast(), "-" + nines.dropLast()),
            ("0x" + String(repeating: "0", count: 5000) + "ff", "255"),
        ] {
            #expect(try HausNumber(text).literal == literal)
            #expect(try parse(HausNumber(text).literal) == .number(HausNumber(literal)))
        }
        #expect(try HausNumber(hex).literal.count == 999)
        #expect(try HausNumber(hex + "f").literal.count == 1000)
        for (text, code) in [
            ("1e6145", HausError.Code.exponentTooLarge), ("-1E-0012345678901", .exponentTooLarge),
            (nines + "9", .numberTooLong), ("-" + nines, .numberTooLong), ("1." + nines, .numberTooLong),
            ("-" + hex + "f", .numberTooLong), (hex + "ff", .numberTooLong),
            ("0b" + String(repeating: "1", count: 3322), .numberTooLong),
        ] {
            #expect(#expect(throws: HausError.self) { try HausNumber(text) }?.code == code, "\(text.prefix(20))")
            #expect(HausNumber(rawValue: text) == nil)
        }
        #expect(try HausNumber("0b" + String(repeating: "1", count: 3321)).literal.count == 1000)
    }

    /// The length is checked before a hex or binary literal is converted,
    /// which takes time quadratic in it (spec §7, "Work").
    @Test(.timeLimit(.minutes(1))) func longLiteralsAreRefusedBeforeTheyAreConverted() {
        for text in ["0x" + String(repeating: "f", count: 400_000), "0b" + String(repeating: "1", count: 400_000)] {
            #expect(#expect(throws: HausError.self) { try HausNumber(text) }?.code == .numberTooLong)
            #expect(#expect(throws: HausError.self) { try HausNumber.make(text) }?.code == .numberTooLong)
        }
    }

    /// `x = [x, x]` again and again is small in memory and doubles written
    /// out: the first value over the node limit is refused where it is built
    /// (spec §7, "Size"), in every container, so `==` on the largest one there
    /// is ends.
    @Test(.timeLimit(.minutes(5))) func sharedPartsCountAsOftenAsTheyAreWritten() throws {
        let doublings: [(String, (HausValue) throws -> HausValue)] = [
            ("array", { try .array([$0, $0]) }), ("arguments", { try .tag("T", $0, $0) }),
            ("record", { try .record(["a": $0, "b": $0]) }),
            ("record payload", { try .tag("T", .record(["a": $0, "b": $0])) }),
            ("secret", { try .array([.secret(Secret($0)), $0]) }),
        ]
        for (name, double) in doublings {
            var v: HausValue = 1
            var levels = 0
            let error = #expect(throws: HausError.self, "\(name)") {
                while levels < 40 {
                    v = try double(v)
                    levels += 1
                }
            }
            #expect(error?.code == .tooManyNodes, "\(name)")
            // 2^(n+1) - 1 values after n levels, and a record payload counts its record: 3·2^n - 2.
            #expect(levels == (name == "record payload" ? 24 : 25), "\(name)")
        }
        // Exactly the limit, 64 Mi, is a value; one more isn't.
        var wide: HausValue = try .array([HausValue](repeating: 1, count: 1023))  // 1024 values
        wide = try .array([HausValue](repeating: wide, count: 1023) + [HausValue](repeating: 1, count: 1023))  // 1 Mi
        let most = [HausValue](repeating: wide, count: 63) + [HausValue](repeating: 1, count: (1 << 20) - 1)
        #expect(throws: Never.self) { try HausArray(most) }
        #expect(#expect(throws: HausError.self) { try HausArray(most + [1]) }?.code == .tooManyNodes)
    }

    /// A key longer than the string limit is refused by the record.
    @Test func keysWithinTheLimit() throws {
        let longest = String(repeating: "k", count: 16 << 20)
        #expect(throws: Never.self) { try HausRecord([(longest, 1)]) }
        #expect(#expect(throws: HausError.self) { try HausRecord([(longest + "k", 1)]) }?.code == .keyTooLong)
        let tag = "T" + String(repeating: "a", count: 16 << 20)
        #expect(#expect(throws: HausError.self) { try HausTag(tag) }?.code == .tagTooLong)
        #expect(throws: Never.self) { try HausTag(String(tag.dropLast())) }
    }

    /// The containers' own types: collections of values, equal as haus values are.
    @Test func arraysAndArguments() throws {
        let a = try HausArray([1, .string(nfc)])
        #expect(a.count == 2 && a[0] == 1 && a.elements == [1, .string(nfc)])
        #expect(try a != HausArray([1, .string(nfd)]))
        #expect(a.hashValue == (try HausArray([1, .string(nfc)])).hashValue)
        #expect(try HausValue.array(a) == .array([1, .string(nfc)]))
        let args = try HausArguments([1, 2])
        #expect(HausValue.variant("P", args) == (try .tag("P", 1, 2)))
        #expect(try args.map { $0 } == [1, 2] && args != HausArguments([2, 1]))
        guard case .variant("P", args) = try parse("P(1, 2)") else { Issue.record("no match"); return }
    }

    /// Hex and binary literals, short and at the hex limit, convert to the
    /// decimal that a conversion digit by digit gives.
    @Test func radixLiteralsConvertToTheirDecimalValue() throws {
        func digitByDigit(_ digits: String, radix: Int) -> String {
            var decimal = [0]  // little-endian decimal digits
            for d in digits {
                var carry = d.hexDigitValue!
                for k in decimal.indices {
                    let v = decimal[k] * radix + carry
                    (decimal[k], carry) = (v % 10, v / 10)
                }
                while carry > 0 {
                    decimal.append(carry % 10)
                    carry /= 10
                }
            }
            return String(decimal.reversed().map { Character(String($0)) })
        }
        let hex = String(repeating: "fedcba9876543210f0e1d2c3b4a5968778695a4b3c2d1e0f", count: 18)
        let binary = String(repeating: "1101001110001", count: 77)
        for length in Array(1...17) + [826, 827, 829, 830] {
            for (prefix, digits, radix) in [
                ("0x", hex.prefix(length), 16), ("0x", Substring(repeating: "f", count: length), 16),
                ("0b", binary.prefix(length), 2),
            ] {
                let expected = digitByDigit(String(digits), radix: radix)
                #expect(try HausNumber(prefix + digits).literal == expected, "\(length) digits in base \(radix)")
            }
        }
        #expect(try HausNumber("0x00000000000000000000000000001").literal == "1")
    }

    @Test func tags() throws {
        // Names in variables: `HausTag("…")` with a literal is the literal's init, which doesn't throw.
        let (some, shipped) = ("Some_1", "Shipped")
        #expect(try HausTag(some).name == "Some_1")
        for bad in ["", "lower", "_A", "1A", "A-B", "Ä", "A b"] {
            let error = #expect(throws: HausError.self) { try HausTag(bad) }
            #expect(error?.code == .invalidTag, "\(bad)")
        }
        let tag: HausTag = "Shipped"
        #expect(tag == (try HausTag(shipped)))
        #expect(tag.description == "Shipped")
        let (a, b, ba): (HausTag, HausTag, HausTag) = ("A", "B", "Ba")
        #expect(a < b && b < ba && !(ba < b))
        #expect(try HausValue.variant(tag, []) == .tag("Shipped"))
        let long = try HausTag("T" + String(repeating: "x", count: 100))
        #expect(try canonical(.tag(long)).count == 101)
    }

    @Test func description() throws {
        let v = try parse(#"Person { name: "Ada", tags: ["a"], id: 0xFF }"#)
        #expect(v.description == #"Person { name: "Ada", tags: ["a"], id: 255 }"#)
    }
}
