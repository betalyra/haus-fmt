import Foundation
import Testing

@_spi(RuleRunner) @testable import Haus

/// The rules conformance suite (test-suite/rules/README.md), run in
/// process through the batch runner's own code (test-suite/rules/formats.md, Appendix A).
struct RuleSuiteTests {
    /// A section of a `.batch` file: a rules file, its cases, and the
    /// runner's expected output.
    struct Section: CustomTestStringConvertible, Sendable {
        let file: String
        let index: Int
        let title: String
        let rules: [UInt8]
        let cases: [UInt8]
        let expected: [String]
        var testDescription: String { "\(file) [\(index)] \(title)" }
    }

    static let dir = suite.appendingPathComponent("rules")

    /// Lines joined with line breaks, trailing blank lines left out.
    static func body(_ lines: [Substring]) -> String {
        var lines = lines
        while let last = lines.last, last.allSatisfy(\.isWhitespace) { lines.removeLast() }
        return lines.map { $0 + "\n" }.joined()
    }

    static func sections(_ name: String) -> [Section] {
        let lines = readText(dir.appendingPathComponent("cases/\(name).batch")).split(
            separator: "\n", omittingEmptySubsequences: false
        ).map { $0.hasSuffix("\r") ? $0.dropLast() : $0 }
        var out: [Section] = []
        var marker: (kind: String, arg: String)?
        var parts: [String: [Substring]] = [:]
        var part = "rules"
        func close() {
            guard let (kind, arg) = marker else { return }
            let rules: [UInt8]
            switch kind {
            case "rules-file": rules = read(dir.appendingPathComponent(arg))
            case "rules-hex":
                let hex = parts["rules", default: []].joined().filter { !$0.isWhitespace }
                rules = unhex(Substring(hex))!
            default: rules = Array(body(parts["rules", default: []]).utf8)
            }
            out.append(
                Section(
                    file: name, index: out.count, title: arg, rules: rules,
                    cases: Array(body(parts["cases", default: []]).utf8),
                    expected: parts["expected", default: []].filter { !$0.allSatisfy(\.isWhitespace) }.map(String.init))
            )
        }
        for line in lines {
            if line.hasPrefix("=== ") {
                let words = line.dropFirst(4).split(separator: " ", omittingEmptySubsequences: false)
                let kind = String(words[0])
                if kind.hasPrefix("rules") {
                    close()
                    marker = (kind, words.dropFirst().joined(separator: " "))
                    parts = [:]
                    part = "rules"
                } else {
                    part = kind
                }
            } else if marker != nil {
                parts[part, default: []].append(line)
            }
        }
        close()
        return out
    }

    static let all = files(dir.appendingPathComponent("cases"), ".batch").flatMap(sections)

    @Test(arguments: all)
    func section(_ s: Section) throws {
        let key = String(repeating: "0", count: 5 - String(s.index).count) + String(s.index)
        let (lines, read) = RuleBatchFile.output(key: key, rules: s.rules, cases: { s.cases })
        #expect(read)
        #expect(lines == s.expected)
    }

    /// -2^63 is an element of a set also for an integer worked out while loading.
    @Test func theLeastIntegerInASet() {
        let rules = """
            type T = closed < T String >
              by "test"
              where T(s): -9223372036854775807 - 1 in {-9223372036854775808}, len(s) > 0
              ok T("a")
              bad T("")
            """
        let (lines, _) = RuleBatchFile.output(key: "k", rules: Array(rules.utf8), cases: { Array("T 61".utf8) })
        #expect(lines == ["k load ok", "k 0 ok"])
    }

    @Test func everyFile() {
        #expect(Set(Self.all.map(\.file)).count >= 19)
    }
}

/// The rule language through a schema: rules in `.schema.haus` files load
/// with the schema (spec/rules.md §8), and their errors are the schema's.
struct RuleSchemaTests {
    @Test(arguments: files(suite.appendingPathComponent("rules/schemas"), ".schema.haus"))
    func officialSchemasCompile(_ name: String) throws {
        let text = readText(suite.appendingPathComponent("rules/schemas/\(name).schema.haus"))
        let schema = try HausSchema(parsing: text)
        #expect(!schema.definitions.isEmpty)
    }

    @Test func ruleErrorsHaveTheirPlace() {
        let text = """
            type T = closed < T String >
              by "test"
              where T(s): s is "a"* "a"*
              ok  T("a")
              bad T("b")
            """
        let error = thrown(HausError.self) { try HausSchema(parsing: text) }
        #expect(error?.code == .ruleInvalid)
        #expect(error?.position?.line == 3)
    }

    @Test func aRunnerCountsAParameterTheTypeDoesntHaveAsAnUndefinedType() {
        // Appendix A: directly or through another type, a ruled shape naming `tring` is rule-invalid.
        let direct = "type T = closed < T tring >\n  by \"x\"\n  where T(s): len(s) > 0\n  ok T(\"a\")\n  bad T(\"\")\n"
        let through =
            "type U = closed < U tring >\ntype T = closed < T U >\n  by \"x\"\n  where T(_): 1 > 0\n  ok T(U(\"a\"))\n  bad T(U(\"\"))\n"
        for text in [direct, through] {
            let error = thrown(HausError.self) { try RuleBatchFile.load(Array(text.utf8)) }
            #expect(error?.code == .ruleInvalid)
        }
    }

    @Test func aRuleWithoutByIsASyntaxError() {
        let error = thrown(HausError.self) {
            try HausSchema(parsing: "type T = closed < T String >\n  where T(s): s is \"a\"\n  ok T(\"a\")\n")
        }
        #expect(error?.code == .schemaSyntax)
    }

    @Test(arguments: ["type T in = < >", "type T digit = < >", "type T by = < >"])
    func wordsAreNoParameters(_ text: String) {
        let error = thrown(HausError.self) { try HausSchema(parsing: text) }
        #expect(error?.code == .schemaSyntax)
    }
}

/// Rules checked wherever the binding decodes or encodes haus (spec/rules.md
/// §9.5): text, a parsed value, check-only, schema-based JSON, Codable;
/// `cannot-encode` when encoding; `invalid-secret` inside a `Secret`.
struct RuleDecodeTests {
    static let schema = try! HausSchema(
        parsing: readText(suite.appendingPathComponent("rules/schemas/geo.schema.haus")) + """

            type Trip = { at: LatLng, box: Maybe BBox, hidden: Maybe (Secret LatLng) }
            """)
    static let trip = try! schema.type("Trip")

    static func expectLatitude(_ error: HausError?, at path: String) {
        #expect(error?.code == .ruleRejected)
        #expect(error?.path == path)
        #expect(error?.type == "./schema#LatLng")  // the id of a type of a schema from text
        #expect(error?.message == "the latitude is not between -90 and 90")
    }

    @Test func decodingText() {
        let error = thrown(HausError.self) {
            try Self.trip.decode(parse("{ at: LatLng(91, 0), box: None, hidden: None }"))
        }
        Self.expectLatitude(error, at: "$.at")
        let inBox = thrown(HausError.self) {
            try Self.trip.decode(
                parse("{ at: LatLng(0, 0), box: Some(BBox(LatLng(0, 0), LatLng(91, 1))), hidden: None }"))
        }
        Self.expectLatitude(inBox, at: "$.box[0][1]")
        let order = thrown(HausError.self) {
            try Self.trip.decode(
                parse("{ at: LatLng(0, 0), box: Some(BBox(LatLng(10, 0), LatLng(0, 1))), hidden: None }"))
        }
        #expect(order?.type == "./schema#BBox")
        #expect(order?.path == "$.box[0]")
        #expect(throws: Never.self) {
            try Self.trip.decode(parse("{ at: LatLng(90.00000000000000001, -0), box: None, hidden: None }"))
        }
    }

    @Test func checkOnly() {
        let error = thrown(HausError.self) {
            try Self.trip.check(parse("{ at: LatLng(NaN, 0), box: None, hidden: None }"))
        }
        Self.expectLatitude(error, at: "$.at")
    }

    @Test func schemaBasedJSON() throws {
        let json = try Self.trip.toJSON(parse("{ at: LatLng(1, 0), box: None, hidden: None }"))
        let bad = json.replacingOccurrences(of: "[1,", with: "[91,")
        #expect(bad != json)
        let error = thrown(HausError.self) { try Self.trip.fromJSON(bad) }
        Self.expectLatitude(error, at: "$.at")
    }

    @Test func encoding() {
        let error = thrown(HausError.self) {
            try Self.trip.encode(parse("{ at: LatLng(91, 0), box: None, hidden: None }"))
        }
        #expect(error?.code == .cannotEncode)
        #expect(error?.path == "$.at")
    }

    @Test func insideASecret() {
        let error = thrown(HausError.self) {
            try Self.trip.decode(parse("{ at: LatLng(0, 0), box: None, hidden: Some(LatLng(91, 0)) }"))
        }
        #expect(error?.code == .invalidSecret)
        #expect(error?.type == nil)
        #expect(error?.path == "$.hidden[0]")
    }

    struct Point: Codable {
        let at: LatLng
        enum LatLng: Codable { case latLng(Double, Double) }
    }

    @Test func codable() throws {
        let schema = try HausSchema(
            parsing: readText(suite.appendingPathComponent("rules/schemas/geo.schema.haus"))
                + "\ntype Point = { at: LatLng }\n")
        let ok = try schema.decode(Point.self, from: "{ at: LatLng(1, 2) }")
        guard case .latLng(let lat, _) = ok.at else { return }
        #expect(lat == 1)
        let error = thrown(HausError.self) { try schema.decode(Point.self, from: "{ at: LatLng(1, 200) }") }
        #expect(error?.code == .ruleRejected)
        #expect(error?.message == "the longitude is not between -180 and 180")
    }

    @Test func aRuleOfAnImportedFile() throws {
        // std/time has its own built-in checks; a package's or a file's rules apply wherever its types are used.
        let error = thrown(HausError.self) {
            try HausSchema(parsing: readText(suite.appendingPathComponent("rules/schemas/std-time.schema.haus")))
                .decode("Date", parse(#"Date("2025-02-29")"#))
        }
        #expect(error?.code == .ruleRejected)
        #expect(error?.message == "the month has no such day")
        #expect(error?.path == "$")
    }
}

/// Text nested far deeper than the limits (spec/rules.md §7.6) is read,
/// checked and released without recursing per level, on a stack of 512 KiB.
struct RuleDepthTests {
    static let levels = 100_000

    static func rule(_ condition: String) -> String {
        """
        type T = closed < T String >
          by "test"
          where T(s): \(condition)
          ok  T("a")
          bad T("b")
        """
    }

    static func code(_ text: String) -> HausError.Code? {
        do {
            _ = try HausSchema(parsing: text)
            return nil
        } catch {
            return error.code
        }
    }

    @Test func deepText() throws {
        let n = Self.levels
        let cases: [(String, HausError.Code)] = [
            (
                Self.rule(String(repeating: "(", count: n) + "len(s) > 0" + String(repeating: ")", count: n)),
                .ruleTooLarge
            ),
            (
                Self.rule("s is " + String(repeating: "(", count: n) + "\"a\"" + String(repeating: ")", count: n)),
                .ruleTooLarge
            ),
            (Self.rule(String(repeating: "not ", count: n) + "len(s) > 0"), .ruleTooLarge),
            (
                Self.rule(String(repeating: "-(", count: n) + "len(s)" + String(repeating: ")", count: n) + " > 0"),
                .ruleTooLarge
            ),
            (
                Self.rule("s is " + (0..<n).map { "{c\($0): " }.joined() + "\"a\"" + String(repeating: "}", count: n)),
                .ruleTooLarge
            ),
            // The nesting is found before the brackets that are missing.
            (Self.rule(String(repeating: "(", count: n) + "len(s) > 0"), .ruleTooLarge),
            (
                """
                type T = closed < T String >
                  by "test"
                  where T(\(String(repeating: "A(", count: n))x\(String(repeating: ")", count: n))): 1 == 1
                  ok  T("a")
                  bad T("b")
                """, .ruleTooLarge
            ),
        ]
        try onStack(kibibytes: 512) { () throws in
            for (text, code) in cases { #expect(Self.code(text) == code) }
        }
    }

    @Test func longOperatorChains() throws {
        // len, 94 additions and a comparison are the 96 operations of a clause.
        let loads = Self.rule("len(s) " + String(repeating: "+ -1 ", count: 94) + "> -94 otherwise \"m\"")
        let tooLarge = Self.rule("len(s) " + String(repeating: "+ -1 ", count: 200_000) + "> 0")
        // Operations on literals only, which no value takes.
        let long = Self.rule("s != \"\" or 0 < 1 " + String(repeating: "+ 1 - 1 ", count: 20))
        try onStack(kibibytes: 512) { () throws in
            let t = try HausSchema(parsing: loads).type("T")
            _ = try t.decode(parse(#"T("a")"#))
            #expect(Self.code(tooLarge) == .ruleTooLarge)
            #expect(Self.code(long) == nil)
        }
    }
}

/// What a check takes, and lengths beyond the default text limit.
struct RuleCostTests {
    /// Integers of any size agree with 64-bit ones, and with each other
    /// beyond them.
    @Test func wideIntegers() {
        var random = SeededGenerator(state: 11)
        let edges: [Int64] = [0, 1, -1, 2, .max, .min, 1 << 32, -(1 << 32), 4_294_967_295]
        for _ in 0..<3000 {
            let numbers = (0..<3).map { _ -> Int64 in
                Bool.random(using: &random)
                    ? edges.randomElement(using: &random) ?? 0
                    : .random(in: .min ... .max, using: &random) >> Int64.random(in: 0..<64, using: &random)
            }
            let (a, b, c) = (numbers[0], numbers[1], numbers[2])
            let (x, y, z) = (WideInteger(a), WideInteger(b), WideInteger(c))
            #expect(x.int64 == a && x.compare(y) == (a < b ? -1 : a == b ? 0 : 1))
            for (exact, small) in [
                (x + y, a.addingReportingOverflow(b)), (x - y, a.subtractingReportingOverflow(b)),
                (x * y, a.multipliedReportingOverflow(by: b)),
            ] {
                #expect(exact.int64 == (small.overflow ? nil : small.partialValue), "\(a) \(b)")
            }
            // Beyond 64 bits: the laws of arithmetic.
            #expect((x + y) * z == x * z + y * z && (x * y) * z == x * (y * z) && x - x == WideInteger(0))
            let k = max(1, c.magnitude > UInt64(Int64.max) ? .max : abs(c))
            for n in [x, x * y, -(x * y)] {
                let (quotient, rest) = n.divided(by: k)
                #expect(quotient * WideInteger(k) + rest == n)
                #expect(rest.compare(WideInteger(0)) >= 0 && rest.compare(WideInteger(k)) < 0)
            }
        }
    }

    /// `len` of something longer than the default text limit, which a larger
    /// one lets in, counts exactly (spec/rules.md §6.5): 17,825,792 characters
    /// times 549,755,813,887 is more than 64 bits hold.
    @Test(arguments: [
        ("len(s) * 549755813887 > 0", true), ("(len(s) * 549755813887) mod 1000 == 504", true),
        ("-(len(s) * 549755813887) mod 1000 == 496", true),
        ("-(len(s) * 549755813887) div 7 == -1399976112734339072", true),
        ("(len(s) * 549755813887) div 549755813887 in {17825792}", true), ("len(s) * 549755813887 in {1, 5}", false),
        ("(if len(s) > 5 then len(s) * 549755813887 else 0) in 1..9223372036854775807", false),
        ("len(s) < 16777217", false),
    ])
    func lengthsBeyondTheDefaultLimit(_ condition: String, _ holds: Bool) throws {
        let type = try HausSchema(
            parsing:
                "type T = closed < T String >\n  by \"t\"\n  where T(s): \(condition) otherwise \"no\"\n  ok T(\"a\")\n  bad T(\"b\")"
        ).type("T")
        let long = HausValue.unchecked("T", [.string(String(repeating: "x", count: 17 << 20))])
        let error = Result { () throws(HausError) in try type.check(long) }.failure
        #expect(error?.code == (holds ? nil : .ruleRejected), "\(String(describing: error))")
    }

    /// The meter (core §15, "The cost of decoding"): the dearest value for
    /// what it allows is within it, and the allowance is as in the text.
    @Test func theMeter() throws {
        #expect(Meter.allowed(1) == 1024 + 101 + 65)
        // T, its record, the bytes, the array, Some and the string.
        let sixValues = try Meter.allowed(parse(#"T { ab: x"00ff", c: [Some("é")] }"#))
        #expect(sixValues == 1024 + 6 * 101 + 65 * (1 + 2 + 4 + 1 + 4 + 2))
        var meter = Meter("abc")
        let most: Int64 = 1024 + 101 + 3 * 65
        let (within, over) = (meter.count(most), meter.count(1))
        #expect(within == nil && over == most)
        // 4 Secrets around each item, and a rule of 96 operations on it.
        let secrets = (0..<4).reduce("T") { t, _ in "Secret (\(t))" }
        let schema = try HausSchema(
            parsing: """
                type T = closed < T String >
                  by "t"
                  where T(s): len(s) \(String(repeating: "+ 1 ", count: 94))> 0
                  ok T("a")
                  bad T("b")
                type L = Array (\(secrets))
                """)
        let many = try HausValue.array([HausValue](repeating: .tag("T", ""), count: 10_000))
        #expect(throws: Never.self) { try schema.type("L").decode(many) }
    }
}

/// The meaning of patterns and conditions (spec/rules.md §5, §6, §9), on
/// the examples of the text.
struct RuleMeaningTests {
    /// Arithmetic on the length of a text beyond the default limit is exact,
    /// whatever its size (rules.md §6.5).
    @Test func lengthsBeyondTheDefaultTextLimit() throws {
        let n = 16_777_217
        let limits = Limits(maxTextLength: 20_000_000)
        let text = try HausValue.string(String(repeating: "a", count: n), limits: limits)
        let value = try HausValue.variant("T", [text], limits: limits)
        let times = " * 9223372036854775807"
        for (condition, holds) in [
            ("(len(s) * 536870911) mod 2 == 1", true), ("(len(s) * 536870911) mod 2 == 0", false),
            ("(((len(s) div \(n))\(times))\(times))\(times) > 0", true),
        ] {
            let schema = try HausSchema(
                parsing: """
                    type T = closed < T String >
                      by "x"
                      where T(s): \(condition)
                      ok T("a")
                      bad T("")
                    """)
            var code: HausError.Code?
            do { _ = try schema.type("T").decode(value, limits: limits) } catch { code = error.code }
            #expect(code == (holds ? nil : .ruleRejected), "\(condition)")
        }
    }

    /// The rule `where T(s): CONDITION` on a String, through a batch file.
    static func check(_ defs: String, _ condition: String, _ s: String) throws -> String? {
        let text = """
            \(defs)
            type T = closed < T String >
              by "test"
              where T(s): \(condition)
              ok  T("a")
              bad T("b")
            """
        return try RuleBatchFile.load(Array(text.utf8)).check(type: "T", string: s)
    }

    static func loadCode(_ defs: String, _ condition: String) -> HausError.Code? {
        do {
            _ = try check(defs, condition, "")
            return nil
        } catch {
            return (error as? HausError)?.code
        }
    }

    @Test(arguments: [
        #"s is ({x: ""} | "")"#, #"s is {c: alpha*}?"#, #"s is ({a: ""} | {b: ""}) "x""#,
        #"s is "x" ({a: ""} | {b: ""})"#, #"s is {x: "a"} ("b" | "b")"#, #"s is ("a"?)*0..2"#, #"s is "a"* "a"*"#,
    ])
    func ambiguous(_ condition: String) {
        #expect(Self.loadCode("", condition) == .ruleInvalid)
    }

    @Test(arguments: [
        #"s is ("" | "")"#, #"s is "a" ("" | "")"#, #"s is ("a"*)*"#, #"s is "a"*0..2"#, #"s is digit* digit"#,
    ])
    func unambiguous(_ condition: String) {
        #expect(Self.loadCode("", condition) == nil)
    }

    @Test func theCalendar() throws {
        let defs = """
            fn leap(y)       = y mod 4 == 0 and (y mod 100 != 0 or y mod 400 == 0)
            fn days_in(y, m) = if m == 2 then (if leap(y) then 29 else 28)
                               else if m in { 4, 6, 9, 11 } then 30 else 31
            pattern date = {year: digit*4 in 0..9999} "-" {month: digit*2 in 1..12} "-" {day: digit*2 in 1..31}
              where day in 1..days_in(year, month)        otherwise "the month has no such day"
            """
        #expect(try Self.check(defs, "s is date", "2024-02-29") == nil)
        #expect(try Self.check(defs, "s is date", "2025-02-29") == "the month has no such day")
        #expect(try Self.check(defs, "s is date", "2025-13-01") == "a capture is out of its range")
        #expect(try Self.check(defs, "s is date", "2025-1-01") == "does not match")
        #expect(try Self.check(defs, "s is date", "2025-02-299") == "longer than 10 characters")
    }

    @Test func aFunctionTakesTheKindsOfItsFirstCall() throws {
        // spec/rules.md §6.4: a later call with other kinds is rule-invalid; a parameter is never a literal.
        let same = "fn same(a, b) = a == b"
        #expect(Self.loadCode(same, #"same(len(s), 3) and same(s, "abc")"#) == .ruleInvalid)
        #expect(Self.loadCode("fn k(x) = 1 > 0", "k(len(s)) and k(s)") == .ruleInvalid)
        #expect(try Self.check(same, #"same(len(s), 3) or same(len(s), 4) otherwise "m""#, "ab") == "m")
        #expect(try Self.check(same, #"same(len(s), 3) or same(len(s), 4) otherwise "m""#, "abcd") == nil)
    }

    @Test func reorderedArgumentsOfThreeKindsLoadFast() throws {
        // clean-rooms.batch [36]: each body is checked for kinds once, not once per combination.
        let params = (1...9).map { "a\($0)" }
        let swapped = (["a2", "a1"] + params.dropFirst(2)).joined(separator: ", ")
        let rotated = (params.dropFirst() + ["a1"]).joined(separator: ", ")
        var text = "fn f1(\(params.joined(separator: ", "))) = 1 > 0\n"
        for i in 2...40 {
            text += "fn f\(i)(\(params.joined(separator: ", "))) = f\(i - 1)(\(swapped)) and f\(i - 1)(\(rotated))\n"
        }
        text += """
            type T = closed < T String Float64 >
              by "test"
              where T(s, x): f40(s, len(s), x, s, len(s), x, s, len(s), x)
              ok  T("a", 1.0)
              bad T("", 1.0)
            """
        let clock = ContinuousClock()
        let start = clock.now
        let error = thrown(HausError.self) { try HausSchema(parsing: text) }
        #expect(error?.code == .ruleInvalid)
        #expect(clock.now - start < .seconds(5))
    }

    @Test func codePoints() throws {
        // len counts code points, not grapheme clusters: e and a combining accent are two.
        #expect(try Self.check("", "len(s) == 2 otherwise \"m\"", "e\u{301}") == nil)
        #expect(try Self.check("", "s is alpha \"\\u{301}\" otherwise \"m\"", "e\u{301}") == nil)
        #expect(try Self.check("", "s == \"\\u{e9}\" otherwise \"m\"", "e\u{301}") == "m")
    }
}

/// The load cost of a schema's patterns (spec/rules.md §7.3, §9.6): 32 for
/// each node and `P × (P + R)` per use, one budget of 2²⁴ for every file a
/// schema loads, and loading within it fast.
struct RuleLoadCostTests {
    /// 1024 literal characters: 2054 nodes, each use costs 32 × 2054 + 1024 × 2048 = 2,162,880.
    static let big = "pattern big = \"a\"*255 \"b\"*255 \"c\"*255 \"d\"*255 \"e\"*4\n"

    static func typed(_ name: String, _ conditions: [String]) -> String {
        "type \(name) = closed < \(name) String >\n  by \"t\"\n  where \(name)(s): "
            + conditions.joined(separator: ", ") + "\n  ok \(name)(\"a\")\n  bad \(name)(\"b\")\n"
    }

    /// A type whose clause uses `big` `uses` times (the definition of `big` is one more use).
    static func usesOfBig(_ name: String, _ uses: Int) -> String {
        typed(name, Array(repeating: "s is big", count: uses))
    }

    static func package(_ name: String, _ schema: String) throws -> HausPackage {
        try HausPackage(manifest: "{ name: \"\(name)\", version: \"1.0.0\" }", schema: schema)
    }

    static func compile(_ text: String, _ packages: [HausPackage] = []) throws(HausError) -> HausSchema {
        try HausSchema.compile(HausSources(text: text).with(packages: packages))
    }

    @Test func theBudgetIsTheSchemasEveryFileTogether() throws {
        // Each file alone is under the budget (5 uses: its definition and 4 is); together they pass it.
        let codes = Self.big + Self.usesOfBig("Code", 4)
        #expect(throws: Never.self) { try HausSchema(parsing: codes) }
        let acme = try Self.package("@acme/codes", codes)
        let other = try Self.package("@acme/other", "import @acme/codes (Code)\ntype Other = { code: Code }")
        let over = thrown(HausError.self) {
            try Self.compile("import @acme/codes (Code)\n" + Self.big + Self.usesOfBig("Tag", 4), [acme])
        }
        #expect(over?.code == .schemaTooLarge)
        // 3 uses here and 5 in @acme/codes: 8, over.
        let eight = thrown(HausError.self) {
            try Self.compile(
                "import @acme/codes (Code)\nimport @acme/other (Other)\n" + Self.big + Self.usesOfBig("Tag", 2),
                [acme, other])
        }
        #expect(eight?.code == .schemaTooLarge)
        // 2 uses here and 5 there: 7, under: @acme/codes counts once, though two files import it.
        #expect(throws: Never.self) {
            try Self.compile(
                "import @acme/codes (Code)\nimport @acme/other (Other)\n" + Self.big + Self.usesOfBig("Tag", 1),
                [acme, other])
        }
    }

    /// The messages say what costs too much, and what cost the most before it.
    @Test func theMessagesNameWhatCostsTooMuch() {
        let wide = "chars c = \"a\" | \"b\"\n"
        let inner =
            "type In = closed < In String >\n  by \"t\"\n  where In(s): s is c* \"a\" c*20\n"
            + "  ok In(\"\")\n  bad In(\"\")\n"
        let outer =
            "type T = closed < Of In >\n  by \"t\"\n  where Of(In(s)): s is c* \"a\" c*20\n"
            + "  ok Of(In(\"\"))\n  bad Of(In(\"\"))\n"
        func tagged(_ pattern: String) -> String {
            "type T = < >\n  by \"t\"\n  where tag is \(pattern)\n  ok T\n  bad U"
        }
        let records =
            "type R0 = { f0: Int }\n"
            + (1...1021).map { "type R\($0) = { ...R\($0 - 1), f\($0): Int }\n" }.joined()
        let instances =
            "type B = { " + (0..<1000).map { "b\($0): Int, " }.joined() + "}\ntype G a = { ...B, x: a }\n"
            + (0..<600).map { "type A\($0) = {}\ntype U\($0) = G A\($0)\n" }.joined()
        func costs(_ total: String, _ name: String) -> String {
            "the schema costs too much to load: \(total) with \(name), at most 16,777,216 (spec §14)"
        }
        let cases: [(HausError.Code, String, String)] = [
            (
                .ruleTooLarge, "the clause of T takes 97 operations for one value, at most 96 (rules.md §7.4)",
                Self.typed("T", ["len(s)" + String(repeating: " + 1", count: 95) + " > 0"])
            ),
            (
                .ruleTooLarge, "the clause of T takes more than 96 operations for one value (rules.md §7.4)",
                Self.typed("T", Array(repeating: "s is \"a\"", count: 97))
            ),
            (
                .ruleTooLarge, "the tag clause of T takes more than 32 operations for one value (rules.md §7.4)",
                tagged((0..<32).map { "{c\($0): \"A\"}" }.joined(separator: " "))
            ),
            (
                .ruleTooLarge,
                "the tag clause of T takes 66 steps for each character of the tag, at most 64 (rules.md §7.5)",
                tagged("upper* \"A\" upper*31")
            ),
            (
                .ruleTooLarge,
                "the clause of T takes 66 steps for each character of an argument, at most 64 (rules.md §7.5)",
                wide + Self.typed("T", ["s is c* \"a\" c*31"])
            ),
            (
                .ruleTooLarge,
                "the clause of Of and those of the types inside take 88 steps for each character of an argument, "
                    + "at most 64 (rules.md §7.5)", wide + inner + outer
            ),
            (
                .schemaTooLarge, costs("17,303,328", "Tag") + ". The dearest so far: big (2,162,880)",
                Self.big + Self.usesOfBig("Tag", 7)
            ),
            (
                .schemaTooLarge,
                costs("16,793,504", "R1021")
                    + ". The dearest so far: R1020 (32,736), R1019 (32,704), R1018 (32,672)", records
            ),
            (
                .schemaTooLarge,
                costs("16,779,456", "G") + ". The dearest so far: B (64,032), U0 (64), U1 (64)", instances
            ),
            (.schemaTooLarge, costs("18,923,552", "T"), Self.typed("T", ["s is (\"a\"*255)*12"])),
        ]
        for (code, message, text) in cases {
            let error = thrown(HausError.self) { try HausSchema(parsing: text) }
            #expect(error?.code == code)
            #expect(error?.message == message)
        }
    }

    @Test func theStandardModulesDontCount() throws {
        let own = Self.big + Self.usesOfBig("Tag", 6)  // 7 uses
        let alone = try HausSchema.compileReport(HausSources(text: own))
        #expect(alone.first { $0.hasPrefix("cost ") } == "cost 15140448 14387 14680064")
        let imports = "import std/time (Date)\nimport std/uuid (Uuid)\n"
        #expect(try HausSchema.compileReport(HausSources(text: imports + own)) == alone)
    }

    static func grid(_ k: Int) -> String {
        let base = 0x20000
        func ch(_ c: Int) -> String { String(UnicodeScalar(UInt32(c))!) }
        var defs = (0..<k).map { i in "chars a\(i) = \"\(ch(base + i * k))\"..\"\(ch(base + i * k + k - 1))\"" }
        defs += (0..<k).map { j in
            "chars b\(j) = " + (0..<k).map { i in "\"\(ch(base + i * k + j))\"" }.joined(separator: " | ")
        }
        let a = (0..<k).map { "a\($0)" }.joined(separator: " | ")
        let b = (0..<k).map { "b\($0)" }.joined(separator: " | ")
        return defs.joined(separator: "\n") + "\n" + typed("T", ["s is (\(a))* \"!\" | (\(b))* \"?\""])
    }

    static func tries(_ depth: Int, _ leaves: Int) -> String {
        func trie(_ d: Int, _ z: String, _ o: String) -> String {
            let sub = d == 1 ? "" : " " + trie(d - 1, z, o)
            return "(\(z)\(sub) | \(o)\(sub))"
        }
        func ch(_ c: Int) -> String { String(UnicodeScalar(UInt32(0x20000 + c))!) }
        let defs =
            "chars sig = \"a\"..\"d\"\nchars z1 = \"a\"..\"b\"\nchars o1 = \"c\"..\"d\"\n"
            + "chars z2 = \"a\" | \"c\"\nchars o2 = \"b\" | \"d\"\n"
        let xs = (0..<leaves).map { "\"e\" \"\(ch($0))\"" }.joined(separator: " | ")
        let ys = (0..<leaves).map { "\"e\" \"\(ch(leaves + $0))\"" }.joined(separator: " | ")
        return defs
            + typed("T", ["s is sig* \(trie(depth, "z1", "o1")) (\(xs)) | sig* \(trie(depth, "z2", "o2")) (\(ys))"])
    }

    static let alternatives = (0..<1024).map { "\"\(String(UnicodeScalar(UInt32(0x20000 + $0))!))\"" }
        .joined(separator: " | ")

    /// The families of the D2 revision proposal: within the budget, each took seconds to minutes with the old
    /// methods (an unmasked pair search, last × first at each sequence and star, a set of empty readings).
    static let families: [(String, String)] = [
        ("grid", grid(100)),
        ("tries", tries(6, 96)),
        (
            "nested stars",
            typed(
                "T", ["s is " + String(repeating: "(", count: 127) + alternatives + String(repeating: ")*", count: 127)]
            )
        ),
        ("empty chain", typed("T", ["s is (\(alternatives))" + String(repeating: " \"\"", count: 30_000)])),
        ("node-heavy uses", typed("T", Array(repeating: "s is (\"\"*255)*255 \"\"*253", count: 256))),
        (
            "empty readings",
            typed("T", ["s is " + (1...31).map { "({c\($0): \"\"} | \"\")" }.joined(separator: " ") + " \"a\""])
        ),
    ]

    /// One after another: CI's `swift test` is a debug build on a shared runner, where cases run side by side
    /// took 4 s for what takes under a second here. 10 s still catches the old methods (minutes). CI runs this
    /// suite in a step of its own, after the others (`--filter RuleLoadCostTests`): beside them, a case took 19 s.
    @Test(.serialized, arguments: families.indices)
    func theAnalysisFamiliesLoadFast(_ i: Int) throws {
        // spec/rules.md §9.6: O(N + P² + P × R) row operations per use.
        let (name, text) = Self.families[i]
        let clock = ContinuousClock()
        let start = clock.now
        var code: HausError.Code?
        do { _ = try RuleBatchFile.load(Array(text.utf8)) } catch { code = error.code }
        switch name {
        // Two readings of the empty text of a part: found at once, never a set of 2^31 of them.
        case "empty readings": #expect(code == .ruleInvalid)
        // Over the budget at the 8th use.
        case "node-heavy uses": #expect(code == .schemaTooLarge)
        // Unambiguous, and far wider than 32: known only after the whole search.
        case "grid", "tries": #expect(code == .ruleTooLarge)
        default: #expect(code == nil, "\(name)")
        }
        #expect(clock.now - start < .seconds(10), "\(name)")
    }

    @Test func theMaskedSearchKeepsTheVerdicts() throws {
        for ambiguous in [
            #"s is ("a" | "a") "b""#, #"s is "a"* ("a" "b" | "b")"#, #"s is ("ab" | "a") ("c" | "bc")"#,
            #"s is ("x" | "y")* "!" ("z" | "z")"#, #"s is (("a")*)* ("" | {c: ""})"#,
        ] {
            #expect(RuleMeaningTests.loadCode("", ambiguous) == .ruleInvalid, "\(ambiguous)")
        }
        for unambiguous in [#"s is ("a" | "b")* "c" ("a" | "b")*"#, #"s is (("a")*)* "b" | "a"* "c""#] {
            #expect(RuleMeaningTests.loadCode("", unambiguous) == nil, "\(unambiguous)")
        }
        let deep = Self.grid(20).replacingOccurrences(of: "\"!\"", with: "\"!\" (\"z\" | \"z\")")
        thrown(HausError.self) { try RuleBatchFile.load(Array(deep.utf8)) }
    }
}
