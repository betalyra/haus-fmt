// Exit tests are there from Swift 6.2 on.
#if compiler(>=6.2)
    import CMalloc
    import Foundation
    import Haus
    import Testing

    /// The memory that values and schemas hold: what malloc has given out for them and not got back, its rounding
    /// included. The input text isn't counted, a copy of it that the result keeps is. The shapes are those of
    /// fuzz/src/plain/worst-cells.ts.
    ///
    /// The limits are at most twice what was measured. To measure again, run `swift test --filter MemoryTests`:
    /// each cell prints what it holds.
    struct MemoryTests {
        /// Fewer than in the other bindings: the tests are a debug build.
        static let characters = 250_000

        /// A text of `piece`s in an array, and the most bytes for each of its characters, parsed or
        /// decoded: decoding keeps the parsed value.
        struct Data {
            let name: String, schema: String, piece: String, most: Double
        }

        static let data = [
            Data(name: "ints", schema: "type Root = Array Int\n", piece: "1", most: 50),
            Data(name: "any", schema: "type Root = Array Any\n", piece: "1", most: 50),
            Data(name: "records", schema: "type Root = Array { a: Int }\n", piece: "{a:1}", most: 40),
            Data(
                name: "absent", schema: "type Root = Array { \(join(1000, ", ") { "f\($0)?: Int" }) }\n", piece: "{}",
                most: 25),
            Data(name: "variants", schema: "type Root = Array < A | B >\n", piece: "A", most: 50),
            Data(name: "strings", schema: "type Root = Array String\n", piece: "\"a\"", most: 25),
            Data(
                name: "string", schema: "type Root = Array String\n",
                piece: "\"\(String(repeating: "a", count: characters - 5))\"", most: 2),
            Data(
                name: "secrets", schema: "type S = Secret (Secret (Secret (Secret Int)))\ntype Root = Array S\n",
                piece: "1", most: 50),
            Data(
                name: "operations",
                schema: """
                    type T = closed < T Int32 >
                      by "worst"
                      where T(a): \(join(48, ", ") { "a + \($0) < 1000" })
                      ok T(1)
                      bad T(2000)
                    type Root = Array T
                    """, piece: "T(1)", most: 50),
        ]

        /// A schema at about a quarter of the load budget, its cost (spec §14, in its compile report), and the most
        /// bytes for each point of that. Patterns and calls that no value needs aren't held: their limit, some 400 KB
        /// in all, leaves room for what malloc keeps for itself: glibc counts blocks freed to a thread's cache.
        struct Load {
            let name: String, schema: String, cost: Int, most: Double
        }

        static let loads = [
            Load(
                name: "load-spreads",
                schema: "type R0 = { f0: Int }\n"
                    + join(509, "") { "type R\($0 + 1) = { ...R\($0), f\($0 + 1): Int }\n" } + "type Root = R509\n",
                cost: 4_202_432, most: 4),
            Load(
                name: "load-instances",
                schema: "type G a = { \(join(1000, ", ") { "f\($0): a" }) }\n"
                    + join(62, "") { "type A\($0) = { x\($0): Int }\ntype U\($0) = G A\($0)\n" }
                    + "type Root = { \(join(62, ", ") { "u\($0): U\($0)" }) }\n",
                cost: 4_047_936, most: 2),
            Load(
                name: "load-ranges",
                schema: "chars c = \(join(9000, " | ") { "\"\(character(0x4e00 + 2 * $0))\"" })\n"
                    + join(14, "") { k in
                        let ranges = join(30, " ") { "\"\(character(0x3000 + $0))\"..\"\(character(0x9fff0 + $0))\"" }
                        return "pattern p\(k) = \(ranges) c\n"
                    } + "type Root = Int\n",
                cost: 4_234_842, most: 0.1),
            Load(
                name: "load-calls",
                schema: """
                    fn f(x) = x\(join(50, "") { _ in " + 1" })
                    fn pick(a, b) = a
                    type Root = closed < T String >
                      by "worst"
                      where T(s): pick(len(s), \(join(1000, " + ") { "f(\($0))" })) < 9
                      ok T("a")
                      bad T("aaaaaaaaaaaaaaaaaaaa")
                    """, cost: 3_328_256, most: 0.1),
        ]

        static func join(_ n: Int, _ separator: String, _ piece: (Int) -> String) -> String {
            (0..<n).map(piece).joined(separator: separator)
        }

        static func character(_ code: Int) -> Character { Character(Unicode.Scalar(UInt32(code))!) }

        /// The bytes that malloc gives out for what `make` returns.
        static func held<T>(_ make: () throws -> T) rethrows -> (T, Int) {
            let before = malloc_in_use()
            let made = try make()
            return (made, Int(malloc_in_use()) - Int(before))
        }

        static func check(_ what: String, _ bytes: Int, _ size: Int, atMost most: Double) {
            let each = Double(bytes) / Double(size)
            print("\(what): \(String(format: "%.4f", each)) bytes, at most \(most)")
            #expect(each <= most, "\(what) holds \(each) bytes for each, at most \(most)")
        }

        /// In a process of its own, as the other tests allocate beside it.
        @Test func whatIsHeld() async {
            let run = await #expect(processExitsWith: .success, observing: [\.standardOutputContent]) {
                for d in Self.data {
                    let count = (Self.characters - 2) / (d.piece.utf8.count + 1)
                    let text = "[" + String(repeating: d.piece + ",", count: count) + "]"
                    let type = try HausSchema(parsing: d.schema).type("Root")
                    _ = try type.decode(parse("[\(d.piece)]"))  // what is made once
                    let (value, parsed) = try Self.held { try parse(text) }
                    let (decoded, more) = try Self.held { try type.decode(value) }
                    withExtendedLifetime((text, value, decoded)) {
                        Self.check(d.name + " parsed", parsed, text.utf8.count, atMost: d.most)
                        Self.check(d.name + " decoded", parsed + more, text.utf8.count, atMost: d.most)
                    }
                }
                for l in Self.loads {
                    _ = try HausSchema(parsing: l.schema)
                    let (schema, held) = try Self.held { try HausSchema(parsing: l.schema) }
                    withExtendedLifetime(schema) { Self.check(l.name, held, l.cost, atMost: l.most) }
                }
            }
            print(String(decoding: run?.standardOutputContent ?? [], as: UTF8.self))
        }
    }
#endif
