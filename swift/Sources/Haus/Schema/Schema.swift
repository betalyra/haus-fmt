/// A compiled schema (`.schema.haus`, spec §14) with its imports (§13.3), its
/// names resolved, every rule of spec §14 and §13.3 checked, and the rules
/// of its types compiled (spec/rules.md), its packages' and standard
/// modules' included. Its types decode and encode values (spec §15), always
/// checking those rules, and convert them to and from schema-based JSON
/// (§16.3). A schema is an immutable value, safe to share
/// between tasks; ``with(codec:)`` returns a new one.
///
/// ```swift
/// let schema = try HausSchema(parsing: """
///     import std/time (Date)
///     type Order = { id: Int, placed: Date, total: Decimal }
///     """)
/// let order = try schema.type("Order")
/// let decoded = try order.decode(parse(#"{ id: 0x10, placed: Date("2026-11-13"), total: 19.90 }"#))
/// try order.toJSON(decoded) // {"id":"16","placed":"2026-11-13","total":"19.90"}
/// ```
///
/// Reading files is a step of its own (``HausSources/read(_:root:)``,
/// ``HausPackage/read(_:)``); ``compile(_:options:)`` reads none:
///
/// ```swift
/// let schema = try HausSchema.compile(
///     HausSources.read("order.schema.haus").with(package: acme)
/// ).with(codec: InstantAsDate())
/// let order = try schema.decode(Order.self, from: text)
/// ```
public struct HausSchema: Sendable {
    /// How to compile a schema.
    public struct Options: Sendable {
        /// Leaves out every attribute, as if none were written: decoding is
        /// the same (spec §15). For tests of that.
        public var withoutAttributes: Bool

        public init(withoutAttributes: Bool = false) {
            self.withoutAttributes = withoutAttributes
        }
    }

    /// A type definition of the schema file, its own or imported.
    public struct Definition: Sendable {
        /// Its name in the file (imported types keep their names).
        public let name: String
        /// Its id (spec §13.3), the same in every binding: `@haus-fmt/money@1#Money`
        /// in a package, `./billing/common#Address` in a file outside packages
        /// (`./` and its path from the build's root without `.schema.haus`),
        /// `./schema#Order` in a schema read from text.
        public let id: String
        /// Its type parameters.
        public let params: [String]
        /// The `//` comment lines just above it.
        public let doc: String
        /// The message of its `@deprecated` ("" without one), or nil if it isn't deprecated.
        public let deprecated: String?
        let template: Instance
    }

    /// A schema package the schema reaches, directly or through other packages.
    public struct Package: Sendable, Hashable {
        /// `@haus-fmt/money`.
        public let name: String
        /// The version of its manifest: `1.2.0`.
        public let version: String
        /// Its directory, a real path; nil for a package with no files (a
        /// value, or an official package, built in).
        public let directory: String?
    }

    /// The file's own definitions, in source order.
    public let definitions: [Definition]
    /// The types the file imports from packages and files (not std/time), by
    /// the name they have in it.
    public let imported: [Definition]
    /// Every schema package the schema reaches, by name.
    public let packages: [Package]
    /// What to point out in the file (not in the files it imports), in source
    /// order: attributes this version doesn't define (`unknown-attribute`),
    /// uses of deprecated types (`deprecated`), and record cases with no
    /// schema-based JSON form (`no-json-form`, spec §16.3); then a codec
    /// set for an id no type has (`unused-codec`).
    public private(set) var warnings: [HausError]
    /// The codecs set with ``with(codec:)``, by type id.
    var codecs: [String: any SchemaCodec] = [:]
    /// The ids of the schema's types, its packages' and its imports'.
    let typeIDs: Set<String>
    /// Why a codec can't be set for an id: a generic type, a `Stream`.
    let noCodec: [String: String]

    /// Compiles a schema (spec §14, spec/packages.md §7) from `sources`: the
    /// files read and the packages given, with the official packages built
    /// in. It reads no file.
    public static func compile(_ sources: HausSources, options: Options = Options()) throws(HausError) -> HausSchema {
        try HausSchema(sources: sources, options: options)
    }

    /// Compiles a schema from text, with the official packages only. Errors
    /// have the position in the text; a relative import fails with
    /// `import-unavailable`, as text has no place among files.
    public init(parsing text: String, options: Options = Options()) throws(HausError) {
        try self.init(sources: HausSources(text: text), options: options)
    }

    /// Compiles a schema from UTF-8; invalid UTF-8 fails with `invalid-utf8`.
    public init(bytes: some Collection<UInt8>, options: Options = Options()) throws(HausError) {
        try self.init(sources: HausSources(bytes: bytes), options: options)
    }

    private init(sources: HausSources, options: Options) throws(HausError) {
        // A package's schema.haus as the entry file is that package, one of the
        // compile's (spec §13.3, packages.identity.entry-package): a package
        // given with its name and other files is a second one, `duplicate-package`.
        let entry = sources.package.map { p in
            HausPackage(
                PackageData(
                    manifest: p.manifest, manifestText: p.manifestText, schemaText: sources.text,
                    origin: .directory(p.dir)))
        }
        let registry = try PackageRegistry(
            given: (entry.map { [$0] } ?? []) + sources.packages, files: SchemaFiles(root: sources.root))
        let loader = SchemaLoader(options: options, sources: sources, registry: registry)
        try loader.run(sources.text, path: sources.path)
        let root = loader.units[0]
        let definition = { (name: String, ref: SchemaLoader.DefRef) in
            let def = loader.definition(ref)
            return Definition(
                name: name, id: loader.id(ref), params: def.params, doc: def.doc,
                deprecated: isDeprecated(def.attrs) ? deprecation(def.attrs) ?? "" : nil,
                template: loader.instances[loader.byKey[loader.templateKey(ref)]!])
        }
        definitions = root.file.types.indices.map { definition(root.file.types[$0].name, .init(unit: 0, def: $0)) }
        imported = root.scope.filter { $0.value.unit != 0 }.sorted { precedes($0.key, $1.key) }.map(definition)
        packages = loader.reached.values.map {
            Package(
                name: $0.package.manifest.name, version: $0.package.manifest.version,
                directory: $0.package.dir.isEmpty ? nil : $0.package.dir)
        }.sorted { precedes($0.name, $1.name) }
        warnings = (root.file.warnings + loader.noJSONForms()).sorted { $0.pos < $1.pos }.map {
            loader.fail(0, $0.pos, $0.code, $0.message)
        }
        typeIDs = Set(loader.instances.map(\.id))
        noCodec = loader.noCodecIDs()
    }

    /// The schema with `codec` set (spec §13.4, spec/packages.md §7): the
    /// Swift type ``SchemaCodec/Host`` for the values of the type with its
    /// id, wherever a `Decodable` or `Encodable` type has a field of that
    /// Swift type there. A codec is handed the value the schema decoded,
    /// after the type's rule, and may reject more values, never fewer.
    /// Two codecs for one id, or a codec for a type that can't have one (a
    /// generic type, a `Stream` definition), is a
    /// ``HausConfigurationError``; one for an id no type has adds the
    /// warning `unused-codec`.
    public func with(codec: some SchemaCodec) throws(HausConfigurationError) -> HausSchema {
        let id = codec.typeID
        guard codecs[id] == nil else { throw HausConfigurationError(message: "two codecs for the type \(id)") }
        if let why = noCodec[id] { throw HausConfigurationError(message: "a codec for \(id) never runs: \(why)") }
        var s = self
        s.codecs[id] = codec
        if !typeIDs.contains(id) && !isStandardID(id) {
            s.warnings.append(
                HausError(
                    .unusedCodec,
                    "a codec is set for \(id), but no type has that id: it never runs, and its values are checked for their shape only"
                ))
        }
        return s
    }

    /// The definition called `name`, its own or imported, which must have no
    /// parameters: `unknown-type` if there is none, `wrong-arity` if it has
    /// parameters. It decodes with the schema's codecs.
    public func type(_ name: String) throws(HausError) -> SchemaType {
        guard let d = (definitions + imported).first(where: { $0.name == name }) else {
            throw HausError(.unknownType, "the schema has no type \(quoteForMessage(name))")
        }
        guard d.params.isEmpty else {
            throw HausError(.wrongArity, "\(name) needs arguments, so it can't describe a whole file")
        }
        return SchemaType(node: SchemaNode(.ref(d.template)), name: name, isStream: d.template.stream, codecs: codecs)
    }

    /// Decodes `value` with the type called `name`. See ``SchemaType/decode(_:limits:)``.
    public func decode(_ name: String, _ value: HausValue) throws(HausError) -> HausValue {
        try type(name).decode(value)
    }

    /// Reads haus text holding one value and decodes it as a `T`, with the
    /// type called `name`, by default the Swift type's own name (`Order`
    /// for `Order.self`). See ``SchemaType/decode(_:from:limits:)``.
    public func decode<T: Decodable>(_ type: T.Type, from text: String, as name: String? = nil) throws(HausError) -> T {
        try self.type(name ?? String(describing: T.self)).decode(T.self, fromText: text)
    }
}

/// Whether `id` is the id of a type of the prelude or of a standard module.
func isStandardID(_ id: String) -> Bool {
    if id.hasPrefix("prelude#") { return Builtin(rawValue: String(id.dropFirst(8))) != nil }
    if id.hasPrefix("std/time#") { return timeTypes.contains(String(id.dropFirst(9))) }
    return id == "std/uuid#Uuid"
}

/// A named type of a ``HausSchema``, without parameters: what a whole value
/// (or, for a `Stream` definition, each value of a stream) is decoded with.
public struct SchemaType: Sendable {
    /// The resolved type: a reference to the definition's instance.
    let node: SchemaNode
    /// Its name in the schema.
    public let name: String
    /// Whether it is a `Stream` definition, `type Events = Stream Event`: it
    /// describes a file, each of whose values ``decode(_:limits:)`` decodes
    /// as an `Event`.
    public let isStream: Bool
    /// The schema's codecs, by type id.
    let codecs: [String: any SchemaCodec]

    /// Its id (spec §13.3): `@haus-fmt/money@1#Money`, `./order#Order`,
    /// `./schema#Order` in a schema read from text. What a codec for one of
    /// your own types takes: `try schema.type("Order").id`.
    public var id: String {
        if case .ref(let inst) = node.kind { return inst.id }
        return name
    }

    /// Decodes `value` with the type and returns the value an encoder writes
    /// back (spec §15): integers in decimal (`-0` as `0`), floats in their one
    /// spelling, the fields an open record doesn't list left out, and
    /// everything else as it was. Every type's rule is checked on its
    /// values (`rule-rejected`, spec/rules.md §9). An error
    /// has the code and the path of the failing value (`$.items[2].price`);
    /// an error inside a `Secret` is `invalid-secret`, at the secret. For a
    /// `Stream` definition, `value` is one value of the stream.
    public func decode(_ value: HausValue, limits: Limits = Limits()) throws(HausError) -> HausValue {
        try run(value, limits: limits, encoding: false, path: [])
    }

    /// Decodes value `index` of a stream: an error's path starts with the
    /// index, `$[3].total` (spec §15, "Streams").
    public func decode(_ value: HausValue, index: Int, limits: Limits = Limits()) throws(HausError) -> HausValue {
        try run(value, limits: limits, encoding: false, path: [.index(index)])
    }

    /// Checks a value against the type without decoding it to Swift values
    /// (the check-only mode of spec/packages.md §6): the schema and its
    /// rules, on the value the schema decodes, so checking and
    /// decoding accept the same values and fail with the same error, at the
    /// same place.
    public func check(_ value: HausValue, limits: Limits = Limits()) throws(HausError) {
        _ = try decode(value, limits: limits)
    }

    /// Checks a value built in code against the type and returns the value
    /// to write (spec §15): what ``decode(_:limits:)`` gives for it, with the
    /// numbers also checked against the number limits. A value a type's
    /// rule rejects is `cannot-encode`. A value where the type has a
    /// `Secret` is `cannot-encode` too, at the secret (spec §15, "Encoding a
    /// secret"), unless `revealSecrets` is set: then it is written in full,
    /// as a program that saves a document with a secret in it again does.
    public func encode(
        _ value: HausValue, limits: Limits = Limits(), revealSecrets: Bool = false
    ) throws(HausError) -> HausValue {
        try run(value, limits: limits, encoding: true, path: [], revealSecrets: revealSecrets)
    }

    /// Decodes the values of a file: each one on its own with the type a
    /// `Stream` definition holds (an error's path starts with the value's
    /// index: `$[3].total`); any other type expects exactly one value
    /// (`not-one-value`, at the path `$`).
    public func decodeAll(_ values: [HausValue], limits: Limits = Limits()) throws(HausError) -> [HausValue] {
        guard isStream else { return [try decode(one(values), limits: limits)] }
        var out: [HausValue] = []
        out.reserveCapacity(values.count)
        for (i, v) in values.enumerated() { out.append(try decode(v, index: i, limits: limits)) }
        return out
    }

    /// The one value of a file read with this type (spec §6): none, or two or
    /// more, is `not-one-value`, at the path `$`.
    func one(_ values: [HausValue]) throws(HausError) -> HausValue {
        guard values.count == 1 else {
            throw HausError(
                .notOneValue, "\(name) is not a Stream: expected one value, found \(values.count)", path: "$")
        }
        return values[0]
    }

    func run(
        _ value: HausValue, limits: Limits, encoding: Bool, path: [PathStep], rules: Bool = true,
        revealSecrets: Bool = false
    ) throws(HausError) -> HausValue {
        var walker = SchemaWalker(limits: try limits.checked(), encoding: encoding, path: path)
        walker.rules = rules
        walker.revealSecrets = revealSecrets
        return try walker.value(value, node) ?? value
    }
}
