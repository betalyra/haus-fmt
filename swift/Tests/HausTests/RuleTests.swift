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

/// The official packages, built in (spec/packages.md §3, §6), and the
/// standard modules (spec §13.2), all with their rules in their schemas.
struct OfficialPackageTests {
    /// Their texts are byte for byte the files of extensions/ and spec/std/.
    @Test func textsAreTheFiles() {
        for p in HausPackage.official {
            let dir = repository.appendingPathComponent("extensions/" + p.name.dropFirst("@haus-fmt/".count))
            #expect(p.data?.manifestText == read(dir.appendingPathComponent("package.haus")), "\(p.name)")
            #expect(p.data?.schemaText == read(dir.appendingPathComponent("schema.haus")), "\(p.name)")
        }
        for name in ["time", "uuid"] {
            let file = repository.appendingPathComponent("spec/std/\(name).schema.haus")
            #expect(standardModule(name[...]).map { Array($0.utf8) } == read(file), "std/\(name)")
        }
    }

    /// @haus-fmt/net is built in: each of its types checks its rule,
    /// decoding (rule-rejected, with the type's id) and encoding
    /// (cannot-encode).
    @Test func netIsBuiltIn() throws {
        let schema = try HausSchema(parsing: "import @haus-fmt/net (Url, Email, Ipv4, Ipv6, Ip)")
        let ok = try parse(#"Url("https://example.org/a?b#c")"#)
        #expect(try schema.type("Url").decode(ok) == ok)
        for (type, text) in [
            ("Url", #"Url("example.org")"#), ("Email", #"Email("jan.@example.org")"#), ("Ipv4", #"Ipv4("01.2.3.4")"#),
            ("Ipv6", #"Ipv6("fe80::1%eth0")"#), ("Ip", #"Ip("localhost")"#),
        ] {
            let value = try parse(text)
            let error = #expect(throws: HausError.self) { try schema.type(type).decode(value) }
            #expect(error?.code == .ruleRejected && error?.type == "@haus-fmt/net@1#\(type)", "\(text)")
            let encoding = #expect(throws: HausError.self) { try schema.type(type).encode(value) }
            #expect(encoding?.code == .cannotEncode, "\(text)")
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
        #expect(error?.type == "@haus-fmt/money@1#Currency")
        #expect(error?.path == "$[1]")
        let box = try schema.type("BBox").decode(BBoxHost.self, fromText: "BBox(LatLng(1, 2), LatLng(3, 4))")
        guard case .bBox(let sw, _) = box else { return }
        #expect(try sw.value == HausValue.tag("LatLng", 1, 2))
        // Encoding: a value the rule rejects is cannot-encode.
        let bad = #expect(throws: HausError.self) {
            try schema.type("BBox").encode(parse("BBox(LatLng(10, 0), LatLng(0, 0))"))
        }
        #expect(bad?.code == .cannotEncode)
        // Inside a Secret: invalid-secret, with no type.
        let secret = try HausSchema(parsing: "import @haus-fmt/money (Currency)\ntype S = { c: Secret Currency }")
        let hidden = #expect(throws: HausError.self) { try secret.type("S").decode(parse("{ c: Eur }")) }
        #expect(hidden?.code == .invalidSecret && hidden?.type == nil)
    }

    /// A package given with the field rules of packages.md 0.2 is
    /// package-manifest where an import reaches it, and only there.
    @Test func rulesField() throws {
        let acme = try HausPackage(
            manifest: #"{ name: "@acme/ids", version: "1.0.0", rules: { "Id": "ulid" } }"#,
            schema: "type Id = < Id String >")
        let error = #expect(throws: HausError.self) {
            try HausSchema.compile(HausSources(text: "import @acme/ids (Id)\ntype Root = Id").with(package: acme))
        }
        #expect(error?.code == .packageManifest && error?.position?.line == 1)
        #expect(error?.message.contains("@acme/ids") == true && error?.message.contains("rules") == true)
        #expect(throws: Never.self) { try HausSchema.compile(HausSources(text: "type A = Int").with(package: acme)) }
    }

    /// std/uuid is a module of its own: its rule checks the lowercase text
    /// form, and a rejection is rule-rejected with the type std/uuid#Uuid.
    @Test func standardUuid() throws {
        let schema = try HausSchema(parsing: "import std/uuid (Uuid)\ntype Root = { id: Uuid }")
        let root = try schema.type("Root")
        let good = try parse(#"{ id: Uuid("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57") }"#)
        #expect(try root.decode(good) == good)
        #expect(schema.imported.first?.id == "std/uuid#Uuid")
        #expect(schema.packages.isEmpty)
        let bad = #expect(throws: HausError.self) {
            try root.decode(parse(#"{ id: Uuid("0190C7A8-5B6E-7D3F-9A41-6C2E8F1B0D57") }"#))
        }
        #expect(bad?.code == .ruleRejected && bad?.type == "std/uuid#Uuid" && bad?.path == "$.id")
        let shape = #expect(throws: HausError.self) { try root.decode(parse(#"{ id: Id("x") }"#)) }
        #expect(shape?.code == .unknownTag)
        for (text, code) in [
            ("import std/uuid (Guid)", HausError.Code.unknownImport),
            ("import std/uuid (Uuid)\ntype U = < ...Uuid >", .invalidSpread),
            ("import std/uuid (Uuid)\nimport std/uuid (Uuid)", .duplicateImport),
            ("import std/clock (Clock)", .unknownModule),
        ] {
            let error = #expect(throws: HausError.self) { try HausSchema(parsing: text) }
            #expect(error?.code == code, "\(text): \(String(describing: error))")
        }
        let unused = try HausSchema(parsing: "type A = Int").with(codec: WrapCodec(typeID: "std/uuid#Uuid"))
        #expect(unused.warnings.isEmpty)
    }

    /// The former package @haus-fmt/uuid: import-not-found, which says to
    /// import std/uuid (spec §13.2); a package of that name given is used.
    @Test func formerUuidPackage() throws {
        let text = "import @haus-fmt/uuid (Uuid)\ntype Root = Uuid"
        let error = #expect(throws: HausError.self) { try HausSchema(parsing: text) }
        #expect(error?.code == .importNotFound && error?.position?.line == 1)
        #expect(error?.message.contains("import std/uuid (Uuid)") == true, "\(String(describing: error))")
        // The scope @haus-fmt/ is the official packages' (packages.md §3): a
        // package that calls itself @haus-fmt/uuid can't be given.
        for name in ["@haus-fmt/uuid", "@haus-fmt/money2"] {
            let given = #expect(throws: HausError.self) {
                try HausPackage(
                    manifest: #"{ name: "\#(name)", version: "2.0.0" }"#, schema: "type Uuid = < Uuid String >")
            }
            #expect(given?.code == .packageManifest && given?.message.contains(name) == true)
        }
    }

    /// std/time's types are built in: a string the type's rule rejects is
    /// invalid-time at the string, any other value type-mismatch at the value.
    @Test func standardTime() throws {
        let schema = try HausSchema(parsing: "import std/time (Date)\ntype Root = { on: Date }")
        let error = #expect(throws: HausError.self) {
            try schema.type("Root").decode(parse(#"{ on: Date("2026-02-30") }"#))
        }
        #expect(error?.code == .invalidTime && error?.path == "$.on[0]" && error?.type == nil)
        #expect(error?.message.contains("Date") == true)
        let other = #expect(throws: HausError.self) { try schema.type("Root").decode(parse(#"{ on: Date(1) }"#)) }
        #expect(other?.code == .typeMismatch && other?.path == "$.on")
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
        let log = try schema.type("Log").id  // ./schema#Log: a schema from text
        let stream = #expect(throws: HausConfigurationError.self) { try schema.with(codec: WrapCodec(typeID: log)) }
        #expect(stream?.message.contains("Log is a Stream: set the codec for Money") == true)
        #expect(throws: HausConfigurationError.self) { try schema.with(codec: WrapCodec(typeID: "./schema#Pair")) }
        #expect(throws: HausConfigurationError.self) { try schema.with(codec: WrapCodec(typeID: "prelude#Maybe")) }
        let unused = try schema.with(codec: WrapCodec(typeID: "@haus-fmt/money@2#Money"))
        #expect(unused.warnings.map(\.code) == [.unusedCodec])
        #expect(try schema.with(codec: money).warnings.isEmpty)
    }

    /// Secrets are not values: the writers refuse one unless asked to reveal it.
    @Test func secretsRevealedOnlyWhenAsked() throws {
        let value = try HausValue.record(["key": .secret(Secret("sk-1"))])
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
