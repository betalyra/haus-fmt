import Foundation
import Testing

@_spi(RuleRunner) @testable import Haus

/// The rules conformance suite (test-suite/rules/README.md), run in
/// process through the batch runner's own code (spec/rules.md Appendix A).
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
        let error = #expect(throws: HausError.self) { try HausSchema(parsing: text) }
        #expect(error?.code == .ruleInvalid)
        #expect(error?.position?.line == 3)
    }

    @Test func aRunnerCountsAParameterTheTypeDoesntHaveAsAnUndefinedType() {
        // Appendix A: directly or through another type, a ruled shape naming `tring` is rule-invalid.
        let direct = "type T = closed < T tring >\n  by \"x\"\n  where T(s): len(s) > 0\n  ok T(\"a\")\n  bad T(\"\")\n"
        let through =
            "type U = closed < U tring >\ntype T = closed < T U >\n  by \"x\"\n  where T(_): 1 > 0\n  ok T(U(\"a\"))\n  bad T(U(\"\"))\n"
        for text in [direct, through] {
            let error = #expect(throws: HausError.self) { try RuleBatchFile.load(Array(text.utf8)) }
            #expect(error?.code == .ruleInvalid)
        }
    }

    @Test func aRuleWithoutByIsASyntaxError() {
        let error = #expect(throws: HausError.self) {
            try HausSchema(parsing: "type T = closed < T String >\n  where T(s): s is \"a\"\n  ok T(\"a\")\n")
        }
        #expect(error?.code == .schemaSyntax)
    }

    @Test(arguments: ["type T in = < >", "type T digit = < >", "type T by = < >"])
    func wordsAreNoParameters(_ text: String) {
        let error = #expect(throws: HausError.self) { try HausSchema(parsing: text) }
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
        let error = #expect(throws: HausError.self) {
            try Self.trip.decode(parse("{ at: LatLng(91, 0), box: None, hidden: None }"))
        }
        Self.expectLatitude(error, at: "$.at")
        let inBox = #expect(throws: HausError.self) {
            try Self.trip.decode(
                parse("{ at: LatLng(0, 0), box: Some(BBox(LatLng(0, 0), LatLng(91, 1))), hidden: None }"))
        }
        Self.expectLatitude(inBox, at: "$.box[0][1]")
        let order = #expect(throws: HausError.self) {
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
        let error = #expect(throws: HausError.self) {
            try Self.trip.check(parse("{ at: LatLng(NaN, 0), box: None, hidden: None }"))
        }
        Self.expectLatitude(error, at: "$.at")
    }

    @Test func schemaBasedJSON() throws {
        let json = try Self.trip.toJSON(parse("{ at: LatLng(1, 0), box: None, hidden: None }"))
        let bad = json.replacingOccurrences(of: "[1,", with: "[91,")
        #expect(bad != json)
        let error = #expect(throws: HausError.self) { try Self.trip.fromJSON(bad) }
        Self.expectLatitude(error, at: "$.at")
    }

    @Test func encoding() {
        let error = #expect(throws: HausError.self) {
            try Self.trip.encode(parse("{ at: LatLng(91, 0), box: None, hidden: None }"))
        }
        #expect(error?.code == .cannotEncode)
        #expect(error?.path == "$.at")
    }

    @Test func insideASecret() {
        let error = #expect(throws: HausError.self) {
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
        let error = #expect(throws: HausError.self) { try schema.decode(Point.self, from: "{ at: LatLng(1, 200) }") }
        #expect(error?.code == .ruleRejected)
        #expect(error?.message == "the longitude is not between -180 and 180")
    }

    @Test func aRuleOfAnImportedFile() throws {
        // std/time has its own built-in checks; a package's or a file's rules apply wherever its types are used.
        let error = #expect(throws: HausError.self) {
            try HausSchema(parsing: readText(suite.appendingPathComponent("rules/schemas/std-time.schema.haus")))
                .decode("Date", parse(#"Date("2025-02-29")"#))
        }
        #expect(error?.code == .ruleRejected)
        #expect(error?.message == "the month has no such day")
        #expect(error?.path == "$")
    }
}

/// Text nested far deeper than the limits (spec/rules.md §7.7) is read,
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
            (Self.rule(String(repeating: "(", count: n) + "len(s) > 0"), .schemaSyntax),
            // A binder nested as deep: its tags are no cases.
            (
                """
                type T = closed < T String >
                  by "test"
                  where T(\(String(repeating: "A(", count: n))x\(String(repeating: ")", count: n))): 1 == 1
                  ok  T("a")
                  bad T("b")
                """, .ruleInvalid
            ),
        ]
        try onStack(kibibytes: 512) { () throws in
            for (text, code) in cases { #expect(Self.code(text) == code) }
        }
    }

    @Test func longOperatorChains() throws {
        // A chain of 4096 nodes loads and evaluates; a much longer one is too large.
        let loads = Self.rule("len(s) " + String(repeating: "+ -1 ", count: 2046) + "> -2046 otherwise \"m\"")
        let tooLarge = Self.rule("len(s) " + String(repeating: "+ 1 ", count: 200_000) + "> 0")
        try onStack(kibibytes: 512) { () throws in
            let t = try HausSchema(parsing: loads).type("T")
            _ = try t.decode(parse(#"T("a")"#))
            #expect(Self.code(tooLarge) == .ruleTooLarge)
        }
    }
}

/// The meaning of patterns and conditions (spec/rules.md §5, §6, §9), on
/// the examples of the text.
struct RuleMeaningTests {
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
        let error = #expect(throws: HausError.self) { try HausSchema(parsing: text) }
        #expect(error?.code == .ruleInvalid)
        #expect(clock.now - start < .milliseconds(500))
    }

    @Test func codePoints() throws {
        // len counts code points, not grapheme clusters: e and a combining accent are two.
        #expect(try Self.check("", "len(s) == 2 otherwise \"m\"", "e\u{301}") == nil)
        #expect(try Self.check("", "s is alpha \"\\u{301}\" otherwise \"m\"", "e\u{301}") == nil)
        #expect(try Self.check("", "s == \"\\u{e9}\" otherwise \"m\"", "e\u{301}") == "m")
    }
}

/// The load cost of a schema (spec/rules.md §7.8, §9.6; security round 2,
/// D11 and D12): `N + P × (P + R)` per use, one budget of 2²⁴ for every file
/// a schema loads, and loading within it fast.
struct RuleLoadCostTests {
    static let budget = 1 << 24
    /// 1024 literal characters: 2054 nodes, each use costs 2054 + 1024 × 2048.
    static let big = "pattern big = \"a\"*255 \"b\"*255 \"c\"*255 \"d\"*255 \"e\"*4\n"
    static let bigUse = 2_099_206

    static func typed(_ name: String, _ conditions: [String]) -> String {
        "type \(name) = closed < \(name) String >\n  by \"t\"\n  where \(name)(s): "
            + conditions.joined(separator: ", ") + "\n  ok \(name)(\"a\")\n  bad \(name)(\"b\")\n"
    }

    /// A type whose clause uses `big` `uses` times (the definition of `big` is one more use).
    static func usesOfBig(_ name: String, _ uses: Int) -> String {
        typed(name, Array(repeating: "s is big", count: uses))
    }

    /// A type whose uses have no positions and cost `cost` together: `(""*255)*a ""*b` has 3 + 256a + b nodes.
    static func filler(_ cost: Int) -> String {
        var (whole, rest) = cost.quotientAndRemainder(dividingBy: 65_536)
        if rest > 0 && rest < 3 { (whole, rest) = (whole - 1, rest + 65_536) }
        let (a, b) = (rest - 3).quotientAndRemainder(dividingBy: 256)
        let uses = Array(repeating: "s is (\"\"*255)*255 \"\"*253", count: whole)
        return typed("F", uses + (rest > 0 ? ["s is (\"\"*255)*\(a) \"\"*\(b)"] : []))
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
        let over = #expect(throws: HausError.self) {
            try Self.compile("import @acme/codes (Code)\n" + Self.big + Self.usesOfBig("Tag", 4), [acme])
        }
        #expect(over?.code == .ruleTooLarge)
        // 3 uses here and 5 in @acme/codes: 8, over.
        let eight = #expect(throws: HausError.self) {
            try Self.compile(
                "import @acme/codes (Code)\nimport @acme/other (Other)\n" + Self.big + Self.usesOfBig("Tag", 2),
                [acme, other])
        }
        #expect(eight?.code == .ruleTooLarge)
        // 2 uses here and 5 there: 7, under: @acme/codes counts once, though two files import it.
        #expect(throws: Never.self) {
            try Self.compile(
                "import @acme/codes (Code)\nimport @acme/other (Other)\n" + Self.big + Self.usesOfBig("Tag", 1),
                [acme, other])
        }
    }

    @Test func stdTimeAndStdUuidCountOnce() throws {
        #expect(standardTimeCost == 75_543)
        let own = Self.big + Self.usesOfBig("Tag", 6)  // 7 uses
        let text = own + Self.filler(Self.budget - 7 * Self.bigUse - 75_543)
        #expect(throws: Never.self) { try HausSchema(parsing: text) }
        #expect(throws: Never.self) { try HausSchema(parsing: "import std/time (Date)\n" + text) }  // exactly 2^24
        let over = own + Self.filler(Self.budget - 7 * Self.bigUse - 75_543 + 1)
        #expect(throws: Never.self) { try HausSchema(parsing: over) }
        // std/time is counted at the file that imports it, before its own uses: the last of them passes the budget.
        let time = #expect(throws: HausError.self) { try HausSchema(parsing: "import std/time (Date)\n" + over) }
        #expect(time?.code == .ruleTooLarge)
        // A file compiled before fills the budget to 1000 below it: std/uuid's use, or std/time in a package
        // compiled after it, passes the budget, reported at the import.
        let full = Self.big + Self.usesOfBig("Tag", 6) + Self.filler(Self.budget - 7 * Self.bigUse - 1000)
        let uuid = #expect(throws: HausError.self) {
            try HausSchema(parsing: "import std/uuid (Uuid)\n" + full)
        }
        #expect(uuid?.code == .ruleTooLarge && uuid?.position?.line == 1)
        #expect(uuid?.message.hasPrefix("std/uuid (") == true)
        let dates = try Self.package("@acme/dates", "import std/time (Date)\ntype D = { d: Date }")
        let late = #expect(throws: HausError.self) { try Self.compile("import @acme/dates (D)\n" + full, [dates]) }
        #expect(late?.code == .ruleTooLarge && late?.position?.line == 1)
        #expect(late?.message.hasPrefix("@acme/dates (1:1): std/time") == true)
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
        do {
            _ = try RuleBatchFile.load(Array(text.utf8))
            #expect(name != "empty readings")
        } catch {
            // Two readings of the empty text of a part: found at once, never a set of 2^31 of them.
            #expect(name == "empty readings" && error.code == .ruleInvalid, "\(name): \(error.code)")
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
        #expect(throws: HausError.self) { try RuleBatchFile.load(Array(deep.utf8)) }
    }
}
