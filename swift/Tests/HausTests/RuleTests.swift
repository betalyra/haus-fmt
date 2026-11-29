import Foundation
import Testing

@testable import Haus

/// A host value of another form than the default one: the value in a
/// wrapper of the runner's.
struct Wrapped: Codable {
    let value: HausValue
}

/// A codec that accepts every value of its type's schema, and decodes it to
/// a ``Wrapped``.
struct WrapCodec: SchemaCodec {
    let typeID: String
    func decode(_ value: HausValue) throws -> Wrapped { Wrapped(value: value) }
    func encode(_ host: Wrapped) throws -> HausValue { host.value }
}

/// `BBox(sw, ne)` with its corners as the codecs' host values.
enum BBoxHost: Codable {
    case bBox(Wrapped, Wrapped)
}

/// `Money(amount, currency)` with its currency as the codec's host value.
enum MoneyHost: Codable {
    case money(HausNumber, Wrapped)
}

/// The rule vectors of the official packages
/// (extensions/<name>/rules/<rule>.vectors.haus, test-suite/README.md, "Rule
/// vectors"), with the rules built into this binding.
struct RuleVectorTests {
    struct Vector: CustomTestStringConvertible, Sendable {
        let package: String
        let rule: String
        let accept: Bool
        let fields: HausRecord
        var testDescription: String { "\(rule) \(accept ? "Accept" : "Reject") \(string("type")) \(string("value"))" }

        func string(_ key: String) -> String {
            if case .string(let s)? = fields[key] { return s }
            return ""
        }
    }

    static let files = [("money", "iso"), ("geo", "wgs84"), ("uuid", "rfc9562")]

    static let vectors: [Vector] = files.flatMap { package, rule in
        let url = repository.appendingPathComponent("extensions/\(package)/rules/\(rule).vectors.haus")
        let values = (try? parseAll(bytes: read(url))) ?? []
        return values.map { v in
            guard case .variant(let tag, let args) = v, case .record(let r) = args.first else {
                fatalError("a vector is Accept { … } or Reject { … }: \(v)")
            }
            return Vector(package: package, rule: rule, accept: tag.name == "Accept", fields: r)
        }
    }

    @Test func count() { #expect(Self.vectors.count > 40) }

    /// The schema of the vector's package, with every type the vectors name.
    static func schema(_ package: String) throws -> HausSchema {
        let names = Set(vectors.filter { $0.package == package }.map { $0.string("type") }).sorted()
        return try HausSchema(parsing: "import @haus-fmt/\(package) (\(names.joined(separator: ", ")))")
    }

    @Test(arguments: vectors)
    func vector(_ v: Vector) throws {
        let schema = try Self.schema(v.package)
        let type = try schema.type(v.string("type"))
        let value = try parse(v.string("value"))
        if v.accept {
            let decoded = try type.decode(value)
            let output = v.fields["output"] == nil ? v.string("value") : v.string("output")
            #expect(try stringify(type.encode(decoded), FormatOptions(layout: .compact)) == output + "\n")
            #expect(throws: Never.self) { try type.check(value) }
            let reshaped = strings(v.fields["reshaped"])
            if !reshaped.isEmpty { try Self.reshaped(v, schema, reshaped, value, output) }
            return
        }
        let error = #expect(throws: HausError.self) { try type.decode(value) }
        #expect(error?.code == .ruleRejected, "\(String(describing: error))")
        #expect(error?.rule == v.rule)
        #expect(error?.type?.hasPrefix("@haus-fmt/\(v.package)@1#") == true)
        let checked = #expect(throws: HausError.self) { try type.check(value) }
        #expect(checked == error)
        let looser = strings(v.fields["looser"])
        guard !looser.isEmpty else { return }
        var withCodecs = schema
        for u in looser { withCodecs = try withCodecs.with(codec: WrapCodec(typeID: "@haus-fmt/\(v.package)@1#\(u)")) }
        let again = #expect(throws: HausError.self) {
            let t = try withCodecs.type(v.string("type"))
            switch v.string("type") {
            case "Money": _ = try t.decode(MoneyHost.self, from: value)
            default: _ = try t.decode(Wrapped.self, from: value)
            }
        }
        #expect(again == error)
    }

    /// An Accept once more with codecs that reshape the types named: still
    /// accepted, and written back the same.
    static func reshaped(_ v: Vector, _ schema: HausSchema, _ names: [String], _ value: HausValue, _ output: String)
        throws
    {
        var withCodecs = schema
        for u in names { withCodecs = try withCodecs.with(codec: WrapCodec(typeID: "@haus-fmt/\(v.package)@1#\(u)")) }
        let t = try withCodecs.type(v.string("type"))
        switch v.string("type") {
        case "BBox":
            let host = try t.decode(BBoxHost.self, from: value)
            #expect(try t.stringify(host, FormatOptions(layout: .compact)) == output + "\n")
        default:
            let host = try t.decode(Wrapped.self, from: value)
            #expect(try t.stringify(host, FormatOptions(layout: .compact)) == output + "\n")
        }
    }
}

/// The official packages, built in (spec/packages.md §3, §6, §7).
struct OfficialPackageTests {
    /// Their texts are byte for byte the files of extensions/.
    @Test func textsAreTheExtensions() {
        for p in HausPackage.official {
            let dir = repository.appendingPathComponent("extensions/" + p.name.dropFirst("@haus-fmt/".count))
            #expect(p.data?.manifestText == read(dir.appendingPathComponent("package.haus")), "\(p.name)")
            #expect(p.data?.schemaText == read(dir.appendingPathComponent("schema.haus")), "\(p.name)")
        }
    }

    /// A rule sees the value the schema decoded, whatever codecs are set
    /// (spec/packages.md §6): Money(19.90, Bitcoin) is rejected with a looser
    /// codec for Currency; a BBox is accepted with a codec that changes
    /// LatLng's host value.
    @Test func rulesBeforeCodecs() throws {
        let schema = try HausSchema(parsing: "import @haus-fmt/money (Money)\nimport @haus-fmt/geo (BBox)")
            .with(codec: WrapCodec(typeID: "@haus-fmt/money@1#Currency"))
            .with(codec: WrapCodec(typeID: "@haus-fmt/geo@1#LatLng"))
        let error = #expect(throws: HausError.self) {
            try schema.type("Money").decode(MoneyHost.self, fromText: "Money(19.90, Bitcoin)")
        }
        #expect(error?.code == .ruleRejected)
        #expect(error?.type == "@haus-fmt/money@1#Currency" && error?.rule == "iso")
        #expect(error?.path == "$[1]")
        let box = try schema.type("BBox").decode(BBoxHost.self, fromText: "BBox(LatLng(1, 2), LatLng(3, 4))")
        guard case .bBox(let sw, _) = box else { return }
        #expect(sw.value == HausValue.tag("LatLng", 1, 2))
        // Encoding: a value the rule rejects is cannot-encode.
        let bad = #expect(throws: HausError.self) {
            try schema.type("BBox").encode(parse("BBox(LatLng(10, 0), LatLng(0, 0))"))
        }
        #expect(bad?.code == .cannotEncode)
        // Inside a Secret: invalid-secret, with no type or rule.
        let secret = try HausSchema(parsing: "import @haus-fmt/money (Currency)\ntype S = { c: Secret Currency }")
        let hidden = #expect(throws: HausError.self) { try secret.type("S").decode(parse("{ c: Eur }")) }
        #expect(hidden?.code == .invalidSecret && hidden?.type == nil)
    }

    /// Shape-only turns a package's rules off; it is written where the
    /// package is given.
    @Test func shapeOnly() throws {
        let sources = HausSources(text: "import @haus-fmt/money (Currency)").with(
            package: HausPackage.money.shapeOnly())
        let schema = try HausSchema.compile(sources)
        #expect(try schema.type("Currency").decode(parse("Eur")) == .tag("Eur"))
    }

    /// A package's rule the program doesn't implement is missing-rule, unless
    /// it is supplied or the package is taken shape-only.
    @Test func missingRule() throws {
        let acme = try HausPackage(
            manifest: #"{ name: "@acme/ids", version: "1.0.0", rules: { "Id": "ulid" } }"#,
            schema: "type Id = < Id String >")
        let text = "import @acme/ids (Id)\ntype Root = { id: Id }"
        let missing = #expect(throws: HausError.self) {
            try HausSchema.compile(HausSources(text: text).with(package: acme))
        }
        #expect(missing?.code == .missingRule)
        #expect(missing?.message.contains("@acme/ids@1#Id has the rule ulid, and") == true, "\(missing!)")
        #expect(missing?.missing == [HausError.MissingRule(type: "@acme/ids@1#Id", rule: "ulid")])
        #expect(missing?.json.contains(#""missing":[{"type":"@acme/ids@1#Id","rule":"ulid"}]"#) == true)
        #expect(throws: Never.self) { try HausSchema.compile(HausSources(text: text).with(package: acme.shapeOnly())) }
        let ulid = try acme.with(rule: { v in v[0] == .string("x") ? nil : "not x" }, for: "Id")
        let schema = try HausSchema.compile(HausSources(text: text).with(package: ulid))
        let rejected = #expect(throws: HausError.self) { try schema.type("Root").decode(parse(#"{ id: Id("y") }"#)) }
        #expect(rejected?.code == .ruleRejected && rejected?.path == "$.id" && rejected?.rule == "ulid")
        #expect(rejected?.message.hasSuffix(": not x") == true)
        #expect(throws: HausConfigurationError.self) { try acme.with(rule: { _ in nil }, for: "Other") }
        #expect(throws: HausConfigurationError.self) { try HausPackage.money.with(rule: { _ in nil }, for: "Currency") }
    }

    /// A copy of an official package that differs is duplicate-package,
    /// whether a schema imports it or not.
    @Test func officialNotReplaced() throws {
        let copy = try HausPackage(
            manifest: #"{ name: "@haus-fmt/money", version: "1.0.1" }"#, schema: "type Currency = < >")
        let error = #expect(throws: HausError.self) {
            try HausSchema.compile(HausSources(text: "type A = Int").with(package: copy))
        }
        #expect(error?.code == .duplicatePackage)
    }

    /// Codecs are set on the compiled schema: one per id, none for a type
    /// that can't have one, and an unused one is a warning.
    @Test func codecConfiguration() throws {
        let schema = try HausSchema(
            parsing: "import @haus-fmt/money (Money)\ntype Pair a = { a: a, b: a }\ntype Log = Stream Money")
        let money = WrapCodec(typeID: "@haus-fmt/money@1#Money")
        #expect(throws: HausConfigurationError.self) { try schema.with(codec: money).with(codec: money) }
        let stream = #expect(throws: HausConfigurationError.self) { try schema.with(codec: WrapCodec(typeID: "Log")) }
        #expect(stream?.message.contains("Log is a Stream: set the codec for Money") == true)
        #expect(throws: HausConfigurationError.self) { try schema.with(codec: WrapCodec(typeID: "Pair")) }
        #expect(throws: HausConfigurationError.self) { try schema.with(codec: WrapCodec(typeID: "prelude#Maybe")) }
        let unused = try schema.with(codec: WrapCodec(typeID: "@haus-fmt/money@2#Money"))
        #expect(unused.warnings.map(\.code) == [.unusedCodec])
        #expect(try schema.with(codec: money).warnings.isEmpty)
    }

    /// Secrets are not values: the writers refuse one unless asked to reveal it.
    @Test func secretsRevealedOnlyWhenAsked() throws {
        let value: HausValue = ["key": .secret(Secret(.string("sk-1")))]
        let refused = #expect(throws: HausError.self) { try stringify(value) }
        #expect(refused?.code == .cannotEncode && refused?.message.contains("sk-1") == false)
        var options = FormatOptions(layout: .compact)
        options.revealSecrets = true
        #expect(try stringify(value, options) == #"{ key: "sk-1" }"# + "\n")
        #expect(!"\(value)".contains("sk-1"))
    }

    /// HausError equality and hashing ignore the underlying error.
    @Test func errorEqualityIgnoresTheCause() throws {
        struct A: Error {}
        let schema = try HausSchema(parsing: "import @haus-fmt/money (Money)")
        let one = HausError(.codecRejected, "x").rejected(type: "t", underlying: A())
        let two = HausError(.codecRejected, "x").rejected(type: "t", underlying: nil)
        #expect(one == two && one.hashValue == two.hashValue)
        _ = schema
    }
}
