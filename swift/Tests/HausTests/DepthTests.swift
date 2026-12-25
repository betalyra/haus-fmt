import Testing

@testable import Haus

/// The deepest values, through every form, on a stack of 512 KiB (the size
/// of Swift concurrency's threads), in a debug build too: everything that
/// recurses does so once per level, within ``Limits/maxSupportedDepth``.
struct DepthTests {
    static let depth = Limits.maxSupportedDepth

    /// `n` levels of `open`, around `leaf`.
    static func nested(_ open: String, _ close: String, _ n: Int, _ leaf: String) -> String {
        String(repeating: open, count: n) + leaf + String(repeating: close, count: n)
    }

    /// A record payload on every level: the most JSON levels per level in
    /// self-describing JSON, `{"_tag": …, "_args": [{"_rec": {…}}]}`.
    static let payloads = nested("T { a: ", " }", depth, "Leaf")
    /// A payload, an array and a record, in turn.
    static let mixed = nested("Some([{ a: ", " }])", depth / 3, "None")

    static let schema = """
        type Payloads = closed < T { a: Payloads } | Leaf >
        type Mixed = Maybe (Array { a: Mixed })
        """

    @Test(arguments: [(payloads, "Payloads"), (mixed, "Mixed")])
    func everyForm(_ text: String, _ typeName: String) throws {
        try onStack(kibibytes: 512) { () throws in
            let v = try parse(text)
            #expect(try parse(stringify(v)) == v)
            #expect(try parse(stringify(v, FormatOptions(layout: .minimised))) == v)
            #expect(try parse(format(text, FormatOptions(layout: .compact))) == v)
            #expect(canonical(v).utf8.count > Self.depth)
            #expect(try fromHausJSON(toHausJSON(v)) == v)
            #expect(try fromHausJSONLines(toHausJSONLines([v, v])) == [v, v])
            let type = try HausSchema(parsing: Self.schema).type(typeName)
            let decoded = try type.decode(v)
            #expect(decoded == v)
            #expect(decoded.description == v.description && decoded.secretPaths.isEmpty)
            #expect(try type.encode(decoded) == v)
            #expect(try type.fromJSON(type.toJSON(decoded)) == v)
        }
    }

    /// A decoded value with a secret at the deepest level is shown, and its
    /// secret found, on the small stack.
    @Test func decodedSecretsOnASmallStack() throws {
        let type = try HausSchema(parsing: "type P = closed < T { a: P } | Leaf (Secret String) >").type("P")
        let v = try parse(Self.nested("T { a: ", " }", Self.depth - 1, #"Leaf("sk-1")"#))
        try onStack(kibibytes: 512) { () throws in
            let decoded = try type.decode(v)
            #expect(decoded.description == Self.nested("T { a: ", " }", Self.depth - 1, "Leaf(<redacted>)"))
            #expect(decoded.secretPaths == ["$" + String(repeating: ".a", count: Self.depth - 1) + "[0]"])
            #expect(try type.fromJSON(type.toJSON(decoded, revealSecrets: true)) == v)
        }
    }

    @Test func importJSONOnASmallStack() throws {
        let deepest = Self.nested(#"{"a": ["#, "]}", Self.depth / 2, "null")
        try onStack(kibibytes: 512) { () throws in
            #expect(try importJSON(deepest) != .tag("None"))
            let error = #expect(throws: HausError.self) { try importJSON("[" + deepest + "]") }
            #expect(error?.code == .nestingTooDeep)
        }
    }

    @Test func oneLevelTooDeep() throws {
        let tooDeep = Self.nested("T { a: ", " }", Self.depth + 1, "Leaf")
        #expect(#expect(throws: HausError.self) { try parse(tooDeep) }?.code == .nestingTooDeep)
        let json = Self.nested(
            #"{"_tag": "T", "_args": [{"_rec": {"a": "#, "}}]}", Self.depth + 1, #"{"_tag": "Leaf"}"#)
        let read = #expect(throws: HausError.self) { try fromHausJSON(#"{"_haus": 1, "_value": \#(json)}"#) }
        #expect(read?.code == .nestingTooDeep)
        #expect(
            #expect(throws: HausError.self) { try parse("1", limits: Limits(maxDepth: Self.depth + 1)) }?.code
                == .unsupportedDepth)
    }

    /// The constructors refuse a value deeper than the limit where it is
    /// built (spec §7, "Values built in code"), whatever holds what: the
    /// deepest value the parser gives can be built, and nothing around it.
    @Test func constructorsCheckTheDepth() throws {
        let deepest = try parse(Self.nested("[", "]", Self.depth, ""))
        let payload = try parse(Self.nested("T { a: ", " }", Self.depth, "Leaf"))
        for v in [deepest, payload] {
            let builds: [(String, () throws -> HausValue)] = [
                ("array", { try .array([1, v]) }), ("HausArray", { .array(try HausArray([v])) }),
                ("arguments", { try .tag("T", v, 1) }), ("variant", { try .variant("T", [v]) }),
                ("record", { try .record(["a": 1, "b": v]) }), ("HausRecord", { .record(try HausRecord([("a", v)])) }),
            ]
            for (name, build) in builds {
                #expect(#expect(throws: HausError.self, "\(name)") { try build() }?.code == .nestingTooDeep, "\(name)")
            }
        }
        // `T { … }` is one level, and an empty container one.
        var v: HausValue = .tag("Leaf")
        for _ in 0..<Self.depth { v = try .tag("T", .record(["a": v])) }
        #expect(v == payload)
        v = try .array([])
        for _ in 1..<Self.depth { v = try .array([v]) }
        #expect(v == deepest)
        #expect(throws: HausError.self) { try .array([v]) as HausValue }
        #expect(try parse(stringify(v)) == v)
    }

    /// The extent a reader counts while it reads is the one counted from the
    /// finished parts, as the constructors do: at every value inside `v`.
    static func sameExtents(_ v: HausValue) -> Bool {
        var pending = [v]
        while let v = pending.popLast() {
            let parts: [HausValue]
            let extent: Extent
            switch v {
            case .number, .string, .bytes: (parts, extent) = ([], v.extent)
            case .array(let items): (parts, extent) = (items.elements, Extent(parts: items.elements).closed)
            case .record(let r):
                parts = r.fields.map(\.value)
                extent = HausRecord(distinct: r.fields).extent
            case .variant(let tag, let args):
                parts = args.elements
                extent = HausValue.unchecked(tag, parts).extent
            }
            guard v.extent == extent, v.extent.length == canonical(v).unicodeScalars.count else { return false }
            pending += parts
        }
        return true
    }

    @Test func readersCountAsTheConstructorsDo() throws {
        for (text, length, depth) in [
            ("1", 1, 0), ("T", 1, 0), ("[]", 2, 1), ("{}", 2, 1), ("T {}", 3, 1), ("T({})", 3, 1), ("T([])", 5, 2),
            ("T { a: 1 }", 6, 1), ("T(1, 2)", 6, 1), ("[[1]]", 5, 2), ("T({ a: 1 }, 2)", 10, 2), ("[T, x\"00\"]", 9, 1),
            ("\"é\u{2028}\\n\"", 13, 0), ("{ \"a b\": 0xFF }", 11, 1),
        ] {
            let v = try parse(text)
            #expect(v.extent.length == length && v.extent.depth == depth, "\(text)")
            #expect(Self.sameExtents(v), "\(text)")
            #expect(try fromHausJSON(toHausJSON(v)).extent == v.extent, "\(text)")
        }
        for text in [Self.payloads, Self.mixed, Self.nested("[", "]", Self.depth, "")] {
            let v = try parse(text)
            #expect(Int(v.extent.depth) == (text == Self.mixed ? Self.depth / 3 * 3 : Self.depth))
            #expect(try Self.sameExtents(v) && Self.sameExtents(fromHausJSON(toHausJSON(v))))
        }
        var values = 0
        for name in files(SuiteTests.validFiles, ".haus") {
            for v in try parseAll(bytes: read(SuiteTests.validFiles.appendingPathComponent(name + ".haus"))) {
                #expect(try Self.sameExtents(v) && Self.sameExtents(fromHausJSON(toHausJSON(v))), "\(name)")
                values += 1
            }
        }
        #expect(values > 0)
        #expect(try Self.sameExtents(importJSON(#"{"a": [1, {"b": []}, {}], "c": null, "d": "x"}"#)))
    }

    /// A value `n` levels deep, by turns an array, a variant with arguments
    /// and a variant with a record payload, around `inner`. The constructors
    /// build none deeper than the limit: these aren't checked.
    static func veryDeep(_ n: Int, _ inner: HausValue) -> HausValue {
        var v = inner
        for i in 0..<n {
            switch i % 3 {
            case 0: v = .unchecked([v])
            case 1: v = .unchecked("Some", [v, .number(HausNumber(i))])
            default: v = .unchecked("Node", [.record(HausRecord(distinct: [("next", v), ("a b", "x")]))])
            }
        }
        return v
    }

    /// Values of any depth are freed without overflowing the
    /// stack (spec §7, `limits.depth.host-hooks`): ``HausValue/release()``
    /// on a 512 KiB thread, with parts shared with a value kept.
    @Test func releaseAnyDepth() throws {
        try onStack(kibibytes: 512) { () throws in
            var v = Self.veryDeep(100_000, 1)
            v.release()
            #expect(v == .unchecked([]))
            var record: HausValue = "leaf"
            for _ in 0..<100_000 { record = .record(HausRecord(distinct: [("next", record)])) }
            var shared = HausValue.unchecked([record])
            var outer = HausValue.unchecked("Pair", [shared, record])
            outer.release()
            #expect(shared[0]?["next"]?["next"] != nil)
            // The last holder releases it: `record` first, then `shared`, which still holds it.
            record.release()
            shared.release()
        }
    }

    /// One level of each shape a value nests in.
    static let shapes: [String: @Sendable (HausValue) -> HausValue] = [
        "array": { .unchecked([$0]) },
        "arguments": { .unchecked("Some", [$0, 1]) },
        "record": { .record(HausRecord(distinct: [("next", $0)])) },
        "record payload": { .unchecked("Node", [.record(HausRecord(distinct: [("next", $0)]))]) },
    ]

    /// Each shape, 100,000 levels deep, is released by ``HausValue/release()``
    /// on a 512 KiB thread. Dropped as it is, it would overflow that stack:
    /// Swift frees one level per call, and about 1,000 levels of `Tag { … }`
    /// (2,000 of arrays) fill 512 KiB in a debug build.
    @Test(arguments: ["array", "arguments", "record", "record payload"])
    func releaseEveryShape(_ shape: String) throws {
        let wrap = try #require(Self.shapes[shape])
        try onStack(kibibytes: 512) { () throws in
            var v: HausValue = "leaf"
            for _ in 0..<100_000 { v = wrap(v) }
            v.release()
            #expect(v == .unchecked([]))
        }
    }

    /// The other hooks of the host don't recurse, on a value
    /// 100,000 levels deep on a 512 KiB thread: `description` (and so `print`,
    /// interpolation and `String(reflecting:)`) is the compact writer's; hashing
    /// covers ``HausValue/hashedLevels`` levels; `==` keeps its pairs in a list.
    @Test func hostHooksAnyDepth() throws {
        try onStack(kibibytes: 512) { () throws in
            var a = Self.veryDeep(100_000, 1)
            var b = Self.veryDeep(100_000, 1)
            let description = a.description
            #expect(description.hasPrefix("[Node { next: Some([Node { next: "))
            #expect("\(a)" == description)
            #expect(String(reflecting: a) == description)
            #expect("\([a])" == "[\(description)]")
            #expect(a.hashValue == b.hashValue)
            #expect(Set([a, b]).count == 1)
            a.release()
            b.release()
        }
    }

    /// The canonical form, hashing and equality work at any depth, bounded
    /// only by memory (spec §12), on a thread with the default stack of a
    /// secondary thread (512 KiB): 100,000 levels, far deeper than the parser's
    /// maximum.
    @Test func anyDepthInCode() throws {
        try onStack(kibibytes: 512) { () throws in
            var a = Self.veryDeep(100_000, 1)
            var b = Self.veryDeep(100_000, 1)
            var c = Self.veryDeep(100_000, 2)
            let ca = canonical(a)
            let cb = canonical(b)
            let cc = canonical(c)
            #expect(ca.hasPrefix(#"[Node{"a b":"x",next:Some([Node{"a b":"x",next:"#))
            #expect(ca == cb)
            #expect(ca != cc)
            let same = a == b
            let differs = a == c
            #expect(same)
            #expect(!differs)
            #if canImport(CryptoKit)
                let ha = hash(a)
                let hb = hash(b)
                let hc = hash(c)
                #expect(ha == hb)
                #expect(ha != hc)
                #expect(hashAll([a, c]).count == 64)
            #endif
            a.release()
            b.release()
            c.release()
        }
    }

    /// Typed values (Codable) of recursive types, as deep as the depth limit,
    /// decoded and encoded on the small stack: a variant of one positional
    /// payload per level, and a record and an array per level.
    @Test func typedValues() throws {
        indirect enum List: Codable, Equatable, Sendable {
            case cons(Int, List)
            case `nil`
        }
        struct Tree: Codable, Equatable, Sendable { let kids: [Tree] }
        let schema = try HausSchema(parsing: "type List = < Cons Int List | Nil >\ntype Tree = { kids: Array Tree }")
        let list = try parse(Self.nested("Cons(1, ", ")", Self.depth, "Nil"))
        let tree = try parse(Self.nested("{ kids: [", "] }", Self.depth / 2 - 1, "{ kids: [] }"))
        try onStack(kibibytes: 512) { () throws in
            let listType = try schema.type("List")
            let swiftList = try listType.decode(List.self, from: list)
            #expect(try listType.encode(swiftList) == list)
            let treeType = try schema.type("Tree")
            let swiftTree = try treeType.decode(Tree.self, from: tree)
            #expect(try treeType.encode(swiftTree) == tree)
        }
    }
}
