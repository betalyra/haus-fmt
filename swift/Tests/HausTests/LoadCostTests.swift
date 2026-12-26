import Foundation
import Testing

@testable import Haus

/// What a schema costs to load (spec §14, "The compiled schema and its
/// cost"), and that loading does no more than that: in time, and on the stack.
struct LoadCostTests {
    static func code(_ text: String) -> HausError.Code? {
        do {
            _ = try HausSchema(parsing: text)
            return nil
        } catch {
            return error.code
        }
    }

    static func cost(_ text: String) throws -> String? {
        try HausSchema.compileReport(HausSources(text: text)).first { $0.hasPrefix("cost ") }
    }

    // ── the cost ────────────────────────────────────────────────

    @Test func theReportOfTheSpecification() throws {
        let uuid = readText(repository.appendingPathComponent("spec/std/uuid.schema.haus"))
        #expect(
            try HausSchema.compileReport(HausSources(text: uuid)) == [
                "argument ./schema#Uuid Uuid $[0] 2", "cost 5408 52 3744", "type ./schema#Uuid 3 1",
                "use ./schema#Uuid 0 46 36 68 1",
            ])
    }

    @Test func entries() throws {
        // The record, two members, two names; then a record and its two members.
        #expect(try Self.cost("type P = { x: Int, y: Int }\ntype Q = { ...P }") == "cost 256 8 0")
        // A generic definition, here of 5 nodes and 3 members, counts by itself, and again for each
        // instance: L Int and L of the record.
        let list = "type L a = < C a (L { y: Int }) | N >"
        #expect(try Self.cost(list) == "cost 256 8 0")
        #expect(try Self.cost(list + "\ntype T = L Int") == "cost 832 26 0")
    }

    @Test func aChainOfSpreadsIsPaidFor() {
        func chain(_ last: Int) -> String {
            "type R0 = { f0: Int }\n" + (1...last).map { "type R\($0) = { ...R\($0 - 1), f\($0): Int }\n" }.joined()
        }
        #expect(Self.code(chain(1020)) == nil)
        #expect(Self.code(chain(1021)) == .schemaTooLarge)
        let twice = (1...2000).map { "type R\($0) = { a: { ...R\($0 - 1) }, b: { ...R\($0 - 1) } }\n" }.joined()
        #expect(Self.code("type R0 = { a: Int, b: Int }\n" + twice) == nil)
    }

    /// A parameter is found again after a record or variant argument that holds it.
    @Test(arguments: [
        "type L a = { v: a }\ntype P a = { x: L { y: a }, z: a }\ntype T = { p: P Int, q: P String }",
        "type L a = { v: a }\ntype P a = < A (L < B a >) a | C (L a) >\ntype T = { p: P Int, q: P String }",
    ])
    func aParameterUsedAgain(_ text: String) {
        #expect(Self.code(text) == nil)
    }

    @Test func aParameterUsedAgainKeepsItsType() throws {
        let t = try HausSchema(
            parsing: "type L a = { v: a }\ntype P a = { x: L { y: a }, z: a }\ntype T = { p: P Int, q: P String }"
        ).type("T")
        let fits = #"{ p: { x: { v: { y: 1 } }, z: 2 }, q: { x: { v: { y: "a" } }, z: "b" } }"#
        #expect(throws: Never.self) { try t.decode(parse(fits)) }
        let wrong = #"{ p: { x: { v: { y: 1 } }, z: 2 }, q: { x: { v: { y: 1 } }, z: "b" } }"#
        thrown(HausError.self) { try t.decode(parse(wrong)) }
    }

    // ── warnings ────────────────────────────────────────────────

    @Test func theFirstWarningsAreKept() throws {
        let schema = try HausSchema(parsing: (0..<300).map { "@since type T\($0) = Int " }.joined())
        #expect(schema.warnings.count == 200 && schema.warningsLeftOut == 100)
        #expect(schema.warnings[0].position == SourcePosition(line: 1, column: 1))
        #expect(schema.warnings[1].position == SourcePosition(line: 1, column: 22))
        #expect(schema.files.map(\.warnings.count) == [200])
    }

    @Test func warningsOfAnImportedFile() throws {
        let rule = """
            type Code = closed < Code String >
              by "t"
              where Code(s): s is upper*2
              ok Code("AB")
              bad Code("ab")
            type Open = < ...Code | Other >
            """
        let codes = try HausPackage(manifest: #"{ name: "@acme/codes", version: "1.0.0" }"#, schema: rule)
        let text = "import @acme/codes (Open)\ntype T = { t: Open }\ntype A = { a: A }"
        let schema = try HausSchema.compile(HausSources(text: text).with(package: codes))
        #expect(schema.warnings.map(\.code) == [.uninhabitedType])
        #expect(schema.files.map(\.id) == ["./schema", "@acme/codes@1"])
        #expect(schema.files[1].warnings.map(\.code) == [.spreadDropsRule])
        #expect(schema.files[1].warnings[0].position == SourcePosition(line: 6, column: 18))
    }

    // ── the stack ───────────────────────────────────────────────

    /// Chains of 20,000 definitions, used on a stack of 512 KiB.
    static let chains: [(String, String)] = {
        let n = 20_000
        func lines(_ line: (Int) -> String) -> String { (1..<n).map { line($0) + "\n" }.joined() }
        return [
            ("aliases", "type T0 = Int\n" + lines { "type T\($0) = T\($0 - 1)" } + "type T = T\(n - 1)"),
            (
                "aliases, the last first",
                "type T = T\(n - 1)\n" + lines { "type T\(n - $0) = T\(n - $0 - 1)" } + "type T0 = Int"
            ),
            ("records", "type T0 = Int\n" + lines { "type T\($0) = { f?: T\($0 - 1) }" } + "type T = T\(n - 1)"),
            (
                "instances",
                "type T0 a = Int\n" + lines { "type T\($0) a = T\($0 - 1) (Array a)" } + "type T = T\(n - 1) Int"
            ),
            (
                "functions",
                "fn f0(x) = x\n" + lines { "fn f\($0)(x) = f\($0 - 1)(x)" } + rule("f\(n - 1)(len(s)) > 0")
            ),
            ("patterns", "pattern p0 = \"a\"\n" + lines { "pattern p\($0) = p\($0 - 1)" } + rule("s is p\(n - 1)")),
        ]
    }()

    static func rule(_ condition: String) -> String {
        "type T = closed < T String >\n  by \"t\"\n  where T(s): \(condition)\n  ok T(\"a\")\n  bad T(\"\")"
    }

    @Test(arguments: chains.indices)
    func chainsTakeNoStack(_ i: Int) throws {
        let (name, text) = Self.chains[i]
        try onStack(kibibytes: 512) { () throws in
            let t = try HausSchema(parsing: text).type("T")
            #expect(name == "records" || t.id == "./schema#T")
        }
    }

    @Test func imports() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("haus-imports-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let last = SchemaFileLimits.maxFiles - 1
        for i in 0..<last {
            try "import ./f\(i + 1) (T)\ntype U = { t: T }".write(
                to: dir.appendingPathComponent("f\(i).schema.haus"), atomically: true, encoding: .utf8)
        }
        try "type T = Int\ntype V = Nothing".write(
            to: dir.appendingPathComponent("f\(last).schema.haus"), atomically: true, encoding: .utf8)
        // Each file but the last imports a T that the next one doesn't define.
        try onStack(kibibytes: 512) { () throws in
            let error = thrown(HausError.self) {
                try HausSchema.compile(HausSources.read(dir.appendingPathComponent("f0.schema.haus").path))
            }
            #expect(error?.code == .unknownImport)
            #expect((error?.message.utf8.count ?? 0) < 2000)
        }
    }

    /// Many records that spread the last name of a long chain of aliases: the
    /// chain is followed once, not for each spread.
    @Test(.timeLimit(.minutes(1))) func manySpreadsOfALongAliasChain() {
        let n = 20_000
        let aliases = "type A0 = { a: Int }\n" + (1...n).map { "type A\($0) = A\($0 - 1)\n" }.joined()
        let spreads = (0..<n).map { "type R\($0) = { ...A\(n), b: Int }\n" }.joined()
        #expect(Self.code(aliases + spreads) == nil)
    }

    /// What is written and has no effect takes no more than its text and its
    /// cost (§14, "The work of loading"): each of these would take minutes if
    /// one part were gone through for each of the other.
    static let dead: [(String, HausError.Code?, String)] = {
        let n = 16_000
        func each(_ n: Int, _ separator: String = "", _ part: (Int) -> String) -> String {
            (0..<n).map(part).joined(separator: separator)
        }
        let instances = each(n) { "type A\($0) = G B\($0)\ntype B\($0) = Int\n" }
        let long = String(repeating: "g", count: 200_000)
        return [
            ("spreads of no field", nil, "type E = {}\ntype G a = { \(each(n) { _ in "...E, " })x: a }\n" + instances),
            ("spreads of no case", nil, "type E = < >\ntype G a = < \(each(n) { _ in "...E | " })X a >\n" + instances),
            (
                "parameters", nil,
                "type G \(each(n, " ") { "p\($0)" }) = < \(each(n, " | ") { "C\($0) p\($0)" }) >"
            ),
            ("a long name", nil, "type G\(long) a = Int\ntype G a = { x: G\(long) a }\n" + instances),
            (
                "calls that aren't needed", nil,
                "fn \(long)(x) = x\nfn h(x) = \(long)(x)\nfn f(x) = 1\n"
                    + rule("f(\(each(n, " + ") { "h(\($0))" })) == 1, s == \"a\"")
            ),
            ("a count in *0", .schemaTooLarge, rule(#"s is ("a"*0..99999999999)*0 "a""#)),
            (
                "many *0", .schemaTooLarge,
                #"pattern big = "a"*255 "a"*255 "a"*255 "a"*255"# + "\n" + rule("s is \(each(n) { _ in "big*0 " })")
            ),
        ]
    }()

    @Test(.timeLimit(.minutes(1)), arguments: dead.indices)
    func whatHasNoEffectIsCheap(_ i: Int) {
        let (name, code, text) = Self.dead[i]
        #expect(Self.code(text) == code, "\(name)")
    }

    @Test func whatIsRepeatedNoTimesReadsNothing() throws {
        let t = try HausSchema(parsing: Self.rule(#"s is ("b"*0..200)*0 "a""#)).type("T")
        #expect(throws: Never.self) { try t.decode(parse(#"T("a")"#)) }
        for text in ["", "b", "ba"] { thrown(HausError.self) { try t.decode(parse("T(\"\(text)\")")) } }
    }

    // ── the meter ───────────────────────────────────────────────

    /// Loads a schema with so many steps allowed, whatever it is.
    static func load(_ text: String, allowing steps: Int?) throws {
        let loader = SchemaLoader(
            options: HausSchema.Options(), sources: HausSources(text: text),
            registry: try PackageRegistry(given: [], files: SchemaFiles(root: "/")))
        loader.allowedSteps = steps
        try loader.run(Array(text.utf8), path: nil)
    }

    static let metered: [(String, String)] = {
        func each(_ n: Int, _ separator: String = " ", _ part: (Int) -> String) -> String {
            (0..<n).map(part).joined(separator: separator)
        }
        let no = "fn no(x) = 1\nfn f(x) = x + 1\n"
        return [
            ("names", "type A = { \(each(300, ", ") { "f\($0): Int" }) }"),
            ("spreads", "type E = {}\ntype A = { \(each(500) { _ in "...E," }) }"),
            ("instances", "type G a = { x: a, y: a }\n" + each(100) { "type A\($0) = G B\($0) type B\($0) = Int" }),
            ("terms", no + rule("no(f(len(s))\(each(300) { _ in "+ 1" })) == 1, s == \"a\"")),
            ("calls", no + rule("no(\(each(150, " + ") { "f(\($0))" })) == 1, s == \"a\"")),
            (
                "character sets",
                "chars c = \(each(300, " | ") { "\"\(Unicode.Scalar(0x4E00 + 2 * UInt32($0))!)\"" })\ntype T = Int"
            ),
            ("named patterns", "pattern p = \"a\"\n" + rule("s is p \(each(800) { _ in "\"\"" })")),
            ("positions", rule(#"s is "a" "b"*0..400"#)),
            ("ambiguity", rule(#"s is lower* "a" lower*30"#)),
            ("examples", rule("s == \"a\"") + each(1100) { _ in " ok T(\"a\")" }),
        ]
    }()

    /// A small schema loads with few steps, and one with much of each part doesn't.
    @Test(arguments: metered.indices)
    func theMeterCounts(_ i: Int) throws {
        let (name, text) = Self.metered[i]
        try Self.load(text, allowing: nil)
        try Self.load(
            "type E = {}\ntype G a = { ...E, x: a }\ntype A = G Int\n" + Self.rule("s is lower*0..3, len(s) > 0"),
            allowing: 1000)
        let error = thrown(HausError.self) { try Self.load(text, allowing: 1000) }
        #expect(error?.code == .stepBudget, "\(name)")
        #expect(error?.message.contains("a mistake in the binding, please report it") == true)
    }

    // ── matching ────────────────────────────────────────────────

    /// What a match remembers of its live paths is bounded, however long the
    /// text is: 32 paths, each of which goes on from the one before it at
    /// every character and crosses a tag there.
    @Test func manyLiveCaptures() {
        var crossed = Crossings()
        var ends = [Int32](repeating: -1, count: 32)
        var expected = [[Int]](repeating: [], count: 32)
        var most = 0
        for at in 0..<50_000 {
            for j in (1..<32).reversed() {
                ends[j] = crossed.add(Int32(j), TextMark(at: at, char: at), after: ends[j - 1])
                expected[j] = expected[j - 1] + [at]
            }
            if crossed.isLong { crossed.compact(&ends) }
            most = max(most, crossed.count)
        }
        #expect(most <= 2 * 1024)
        for j in 0..<32 {
            var places: [Int] = []
            crossed.forEach(from: ends[j]) { events, mark in
                #expect(events == Int32(j - places.count))
                places.append(mark.at)
            }
            #expect(places.reversed() == expected[j])
        }
    }

    /// The three ways to match give the same readings: walking a DFA
    /// forwards, following it back, and the automaton's rows, which a pattern
    /// whose DFA is too costly and a long text are matched on.
    @Test(arguments: [
        #"{x: "a"* "b"?} {y: "c"*}"#, #"("a" | "b")* {x: "c" ("a" | "b")*0..3}"#,
        #"{x: ("a" | "b")*} "c" {y: {z: "a"}? ("b" | "c")*}"#, #"("a" | "b")* "a" {x: ("a" | "b")*3}"#,
    ])
    func everyWayToMatch(_ pattern: String) throws {
        let text = Self.rule("s is " + pattern)
        let file = try parseSchemaFile(Array(text.utf8))
        guard case .cases(_, let conditions, _)? = file.types[0].rule?.clauses[0],
            case .match(_, _, let root) = conditions[0].form
        else { return #expect(Bool(false), "no is") }
        let loader = SchemaLoader(
            options: HausSchema.Options(), sources: HausSources(text: text),
            registry: try PackageRegistry(given: [], files: SchemaFiles(root: "/")))
        let checker = RuleChecker(file, unit: 0, loader, LoadCost(bytes: text.utf8.count), leaving: .init())
        var taken = Set<String>()
        let (sum, captures) = try checker.sum(root, taken: &taken)
        let expansion = try checker.expand(root, captures)
        let (automaton, _) = try checker.automaton(expansion, 0)
        let every = expansion.tags.indices.reduce(TagSet()) { $0 | TagSet($1) }
        let wanted = TagEvents(open: every, closed: every)
        let quick = PatternMatcher(automaton, expansion, wanted: wanted, cost: 1000 * sum.nodes)
        let onRows = PatternMatcher(automaton, expansion, wanted: wanted, cost: 0)
        func marks(_ m: PatternMatcher, _ text: [UInt8]) -> [Int]? {
            var marks = [TextMark](repeating: TextMark(), count: 2 * m.tags)
            let accepts = text.withUnsafeBufferPointer { t in
                marks.withUnsafeMutableBufferPointer { m.match(t, $0) }
            }
            return accepts ? marks.flatMap { [$0.at, $0.char] } : nil
        }
        // Every text of up to 6 characters, and long ones.
        var texts: [[UInt8]] = [[]]
        for _ in 0..<6 { texts = [[]] + texts.flatMap { t in "abc".utf8.map { t + [$0] } } }
        for n in [5000, 5001] {
            texts.append(Array(repeating: UInt8(ascii: "a"), count: n) + "c".utf8)
            texts.append(Array(repeating: UInt8(ascii: "a"), count: n) + "bbb".utf8)
        }
        var accepted = 0
        for t in texts {
            let expected = marks(quick, t)
            #expect(marks(onRows, t) == expected)
            if expected != nil { accepted += 1 }
        }
        #expect(accepted > 0)
    }
}
