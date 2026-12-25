import Testing

@testable import Haus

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
        #expect(!canonical(.string(nfc)).utf8.elementsEqual(canonical(.string(nfd)).utf8))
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
        #expect(canonical(a) == "{a:1,b:[2,3]}")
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
    /// out: the first value over the text limit is refused where it is built
    /// (spec §7.2, "Length"), in every container, so `==` on the largest one
    /// there is ends.
    @Test(.timeLimit(.minutes(5))) func sharedPartsCountAsOftenAsTheyAreWritten() throws {
        // The length after n levels: 2^n times the first one and the brackets.
        let doublings: [(String, Int, (HausValue) throws -> HausValue)] = [
            ("array", 22, { try .array([$0, $0]) }), ("arguments", 21, { try .tag("T", $0, $0) }),
            ("record", 21, { try .record(["a": $0, "b": $0]) }),
            ("record payload", 20, { try .tag("T", .record(["a": $0, "b": $0])) }),
        ]
        for (name, most, double) in doublings {
            var v: HausValue = 1
            var levels = 0
            let error = #expect(throws: HausError.self, "\(name)") {
                while levels < 40 {
                    v = try double(v)
                    levels += 1
                }
            }
            #expect(error?.code == .textTooLong, "\(name)")
            #expect(levels == most, "\(name)")
        }
    }

    /// The text limit, in every constructor: two characters less than 16 Mi
    /// written out, for the comma and line break after a value (spec §7.2).
    @Test func constructorsHaveTheTextLimit() throws {
        func text(_ n: Int) -> String { String(repeating: "k", count: n) }
        let limit = 16 << 20
        let builds: [(String, Int, (Int) throws -> HausValue)] = [
            ("key", limit - 6, { .record(try HausRecord([(text($0), 1)])) }),
            ("tag", limit - 3, { .tag(try HausTag("T" + text($0))) }),
            ("string", limit - 4, { try .string(text($0), limits: Limits()) }),
            ("string in an array", limit - 6, { try .array([.string(text($0))]) }),
            ("bytes", (limit - 5) / 2, { try .bytes([UInt8](repeating: 0, count: $0), limits: Limits()) }),
            ("bytes in a payload", (limit - 8) / 2, { try .tag("T", .bytes([UInt8](repeating: 0, count: $0))) }),
            ("tag of a payload", limit - 6, { try .variant(HausTag("T" + text($0)), [1]) }),
        ]
        for (name, most, build) in builds {
            #expect(throws: Never.self, "\(name)") { try build(most) }
            #expect(#expect(throws: HausError.self, "\(name)") { try build(most + 1) }?.code == .textTooLong, "\(name)")
        }
        // The cases that can't fail: refused by the first container, or encoder.
        let long = HausValue.string(text(limit))
        #expect(canonical(long).utf8.count == limit + 2)
        #expect(#expect(throws: HausError.self) { try HausValue.array([long]) }?.code == .textTooLong)
        #expect(#expect(throws: HausError.self) { try HausRecord([("a", long)]) }?.code == .textTooLong)
        #expect(#expect(throws: HausError.self) { try checkValue(long) }?.code == .textTooLong)
    }

    /// A program can build values with other limits than the default ones
    /// (spec §7.2, limits.built.other-limits); a part keeps those it was
    /// built with.
    @Test func otherLimits() throws {
        let small = Limits(maxDepth: 1, maxNumberLength: 3, maxTextLength: 7)
        #expect(throws: Never.self) { try HausValue.array([1, 1], limits: small) }
        #expect(throws: Never.self) { try HausNumber("999", limits: small) }
        for (build, code) in [
            ({ try .array([1, 1, 1], limits: small) }, HausError.Code.textTooLong),
            ({ try .array([.array([])], limits: small) }, .nestingTooDeep),
            ({ try .record(["a b": 1], limits: small) }, .textTooLong),
            ({ try .string("a\n1", limits: small) }, .textTooLong),
            ({ try .variant("Abc", [1], limits: small) }, .textTooLong),
            ({ .number(try HausNumber("1000", limits: small)) }, .numberTooLong),
            ({ try .array([], limits: Limits(maxDepth: 257)) }, .unsupportedDepth),
        ] as [(() throws -> HausValue, HausError.Code)] {
            #expect(#expect(throws: HausError.self) { try build() }?.code == code)
        }
        let nines = String(repeating: "9", count: 2000)
        let long = HausValue.number(try HausNumber(nines, limits: Limits(maxNumberLength: 2000)))
        #expect(try HausValue.array([long]).extent.length == 2002)
        #expect(throws: HausError.self) { try HausNumber(nines) }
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
        #expect(canonical(.tag(long)).count == 101)
    }

    @Test func description() throws {
        let v = try parse(#"Person { name: "Ada", tags: ["a"], id: 0xFF }"#)
        #expect(v.description == #"Person { name: "Ada", tags: ["a"], id: 255 }"#)
    }
}
