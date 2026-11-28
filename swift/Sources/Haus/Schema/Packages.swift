import Foundation

// Packages as values (spec/packages.md §2, §3). A compile has the packages
// it is given and the official ones built in, and looks for none: not in
// `node_modules`, not in global or environment-wide places, never over the
// network. Reading a package's directory, a folder of packages or a file tree
// is the only step that touches files; compiling reads none.

/// The implementation of a package's rule for one type (spec/packages.md
/// §6): it is handed the value the type's schema decoded, free of codecs (a
/// ``HausValue``: numbers in their decoded spelling, `1.50` as a `Float64` is
/// `1.5`, the corners of a `BBox` as the schema decoded them), and returns
/// nil to accept it, or the reason it rejects it, for people. A rejection is
/// `rule-rejected`, at the place of the type, with its id and the rule's name.
public typealias HausRule = @Sendable (HausValue) -> String?

/// A mistake of the program's configuration, not of the data, so with no
/// code of the catalogue (spec/packages.md §7): a rule supplied for a type
/// whose package gives it none, two codecs for one id, a codec for a type
/// that can't have one.
public struct HausConfigurationError: Error, Sendable, Hashable, CustomStringConvertible {
    public let message: String
    public var description: String { message }
}

/// A package's texts, shared by the copies of a package value.
final class PackageData: Sendable {
    enum Origin: Sendable {
        /// An official package, built into this library.
        case builtIn
        /// Made from plain data.
        case value
        /// Read from its directory (a real path).
        case directory(String)
        /// Found in a folder, at this directory (a real path).
        case folder(String)
    }

    let manifest: HausManifest
    let manifestText: [UInt8]
    let schemaText: [UInt8]
    let origin: Origin
    /// The rules whose document (`rules/<name>.md`) the package's directory
    /// has; nil for a package with no files.
    let documents: Set<String>?

    init(manifest: HausManifest, manifestText: [UInt8], schemaText: [UInt8], origin: Origin, documents: Set<String>?) {
        self.manifest = manifest
        self.manifestText = manifestText
        self.schemaText = schemaText
        self.origin = origin
        self.documents = documents
    }

    var directory: String? {
        switch origin {
        case .directory(let dir), .folder(let dir): dir
        case .builtIn, .value: nil
        }
    }

    func sameTexts(_ other: PackageData) -> Bool {
        manifestText == other.manifestText && schemaText == other.schemaText
    }
}

/// A schema package as a value (spec/packages.md §3): its manifest and its
/// schema text, with the implementations of its rules that the program has,
/// and the bundles of the packages its schema imports. A package value is
/// immutable: its methods return new values.
///
/// ```swift
/// let acme = try HausPackage.read("vendor/acme")               // a package's directory
/// let ids = try HausPackage(manifest: manifestText, schema: schemaText)   // plain data
/// let sources = try HausSources.read("order.schema.haus")
///     .with(package: acme.shapeOnly())
///     .with(package: ids.with(rule: ulid, for: "Id"))
/// let schema = try HausSchema.compile(sources)
/// ```
///
/// The official packages (``money``, ``geo``, ``uuid``) are built in, with
/// their rules, and part of every compile. A package given with an official
/// package's name must be byte for byte the built-in one
/// (`duplicate-package`).
public struct HausPackage: Sendable {
    let data: PackageData?
    /// A subdirectory of a folder that was skipped, and why.
    let skippedEntry: Skipped?
    var rules: [String: HausRule]
    /// Whether the package is taken shape-only (spec/packages.md §7).
    public private(set) var isShapeOnly = false
    var dependencies: [HausPackage] = []
    /// Whether the program supplied a rule.
    var supplied = false

    struct Skipped: Sendable {
        /// The folder's last name and its own: `schemas/broken`.
        let shown: String
        let error: HausError
    }

    init(_ data: PackageData, rules: [String: HausRule] = [:]) {
        self.data = data
        self.skippedEntry = nil
        self.rules = rules
    }

    private init(skipped: Skipped) {
        self.data = nil
        self.skippedEntry = skipped
        self.rules = [:]
    }

    /// A package value from plain data (spec/packages.md §3): a manifest
    /// text and a schema text, from anywhere. The manifest is checked
    /// (`package-manifest`) and the schema text's size (`file-too-large`);
    /// the rest when a schema imports it.
    public init(manifest: some Collection<UInt8>, schema: some Collection<UInt8>) throws(HausError) {
        let text = Array(manifest)
        let m: HausManifest
        switch HausManifest.parse(text) {
        case .success(let parsed): m = parsed
        case .failure(let why): throw HausError(.packageManifest, why.message)
        }
        let schema = Array(schema)
        guard schema.count <= SchemaFileLimits.maxFile else {
            throw HausError(
                .fileTooLarge, "the schema of \(m.name) has \(schema.count) bytes, more than 1 MiB; it is not read")
        }
        self.init(PackageData(manifest: m, manifestText: text, schemaText: schema, origin: .value, documents: nil))
    }

    /// A package value from a manifest text and a schema text.
    public init(manifest: String, schema: String) throws(HausError) {
        try self.init(manifest: Array(manifest.utf8), schema: Array(schema.utf8))
    }

    /// Its manifest; nil for a skipped subdirectory of a folder.
    public var manifest: HausManifest? { data?.manifest }
    /// `@haus-fmt/money`; "" for a skipped subdirectory of a folder.
    public var name: String { data?.manifest.name ?? "" }
    /// The version of its manifest: `1.0.1`.
    public var version: String { data?.manifest.version ?? "" }
    /// Why a subdirectory of a folder that ``read(folder:)`` read was skipped
    /// (its manifest can't be read, or its package.json gives another
    /// version); nil for a package. A skipped one is named when an import
    /// isn't found.
    public var skipped: HausError? { skippedEntry?.error }

    /// The package taken shape-only (spec/packages.md §7): the rules of its
    /// types are not checked, their values are checked for their shape
    /// only, and `missing-rule` is not reported for them. It applies to the
    /// official packages too: `HausPackage.money.shapeOnly()`.
    public func shapeOnly() -> HausPackage {
        var p = self
        p.isShapeOnly = true
        return p
    }

    /// The package with the program's implementation of its rule for the
    /// type `typeName` (spec/packages.md §7). The package's manifest must give
    /// the type a rule, and an official package's rules are built in: else a
    /// ``HausConfigurationError``.
    public func with(rule: @escaping HausRule, for typeName: String) throws(HausConfigurationError) -> HausPackage {
        guard let data else { throw HausConfigurationError(message: "a skipped folder entry has no rules") }
        if case .builtIn = data.origin {
            throw HausConfigurationError(
                message:
                    "\(data.manifest.name) is an official package: its rules are built in, and a program supplies none")
        }
        guard rulesField(data.manifestText).entries.contains(where: { $0.type == typeName && $0.rule != nil }) else {
            throw HausConfigurationError(
                message:
                    "a rule is supplied for \(typeName) of \(data.manifest.name), but its manifest gives \(typeName) no rule"
            )
        }
        var p = self
        p.rules[typeName] = rule
        p.supplied = true
        return p
    }

    /// The package as a bundle (spec/packages.md §3): with the bundles of the
    /// packages its schema imports, which a compile it is given to gets too.
    public func with(dependencies: [HausPackage]) -> HausPackage {
        var p = self
        p.dependencies += dependencies
        return p
    }
}

// ── reading packages ────────────────────────────────────────────

extension HausPackage {
    /// Reads the package in `directory` (spec/packages.md §2): its
    /// `package.haus` and `schema.haus`, regular files read without
    /// following links, the rule documents its `rules/` has (looked at, not
    /// read), and the version of a `package.json` beside the manifest, read
    /// leniently: one that differs is `package-version`. A directory without
    /// a manifest is `import-not-found`.
    public static func read(_ directory: String) throws(HausError) -> HausPackage {
        let resolved = try resolve(directory, tree: nil, files: display(directory, tree: nil))
        return try readPackage(resolved, tree: nil, origin: .directory(resolved))
    }

    /// Reads the packages in `folder` (spec/packages.md §2): its
    /// subdirectories (or links to directories) with a `package.haus`, named
    /// by their manifests, whatever the directories are called. A
    /// subdirectory whose manifest can't be read, or whose package.json gives
    /// another version, is skipped: a value with ``skipped``, named when an
    /// import isn't found. A folder that can't be read is `import-not-found`,
    /// one with more than ``SchemaFileLimits/maxFolderEntries`` entries
    /// `too-many-files`.
    public static func read(folder: String) throws(HausError) -> [HausPackage] {
        try readFolder(folder, tree: nil)
    }

    /// Reads the package at `directory` inside the read-only file tree `tree`
    /// (spec/packages.md §2): a path such as `"money"` (`.` for the tree
    /// itself). A tree follows no links: a package given that is a link, or
    /// reached through one, or a path that leaves the tree (`..`, `/…`), is
    /// `package-path`.
    public static func read(_ directory: String, in tree: URL) throws(HausError) -> HausPackage {
        let base = try treeBase(tree)
        let dir = try inTree(base, directory)
        let resolved = try resolve(dir, tree: base, files: display(dir, tree: base))
        return try readPackage(resolved, tree: base, origin: .directory(resolved))
    }

    /// Reads the packages in the folder `folder` of the file tree `tree`,
    /// as ``read(folder:)`` does; a subdirectory that is a link is skipped.
    public static func read(folder: String, in tree: URL) throws(HausError) -> [HausPackage] {
        let base = try treeBase(tree)
        return try readFolder(try inTree(base, folder), tree: base)
    }

    /// Reads the package at `directory` in a bundle's resources, such as
    /// SwiftPM's `Bundle.module`: ``read(_:in:)-(_,URL)`` with the bundle's
    /// resource directory as the tree.
    public static func read(_ directory: String, in bundle: Bundle) throws(HausError) -> HausPackage {
        try read(directory, in: bundle.resourceURL ?? bundle.bundleURL)
    }

    /// Reads the packages in the folder `folder` of a bundle's resources.
    public static func read(folder: String, in bundle: Bundle) throws(HausError) -> [HausPackage] {
        try read(folder: folder, in: bundle.resourceURL ?? bundle.bundleURL)
    }

    private static func treeBase(_ tree: URL) throws(HausError) -> String {
        guard let base = realPath(tree.path) else {
            throw notFound("the package tree \(shown(tree.lastPathComponent)): \(systemError())")
        }
        return base
    }

    private static func readFolder(_ folder: String, tree: String?) throws(HausError) -> [HausPackage] {
        let limit = SchemaFileLimits.maxFolderEntries
        let real = try resolve(folder, tree: tree, files: display(folder, tree: tree))
        let files = display(real, tree: tree)
        guard let names = directoryEntries(real, limit: limit + 1) else {
            throw notFound("\(files.show(folder)): \(systemError())")
        }
        guard names.count <= limit else {
            throw HausError(
                .tooManyFiles, "\(files.show(folder)): the folder of packages has more than \(limit) entries")
        }
        let entries = names.filter { files.hasManifest(FilePath.join(real, $0)) }.sorted(by: precedes)
        return entries.map { name in
            let dir = FilePath.join(real, name)
            do throws(HausError) {
                let resolved = try resolve(dir, tree: tree, files: files)
                return try readPackage(resolved, tree: tree, origin: .folder(resolved), lenient: true)
            } catch {
                return HausPackage(skipped: Skipped(shown: FilePath.join(FilePath.base(real), name), error: error))
            }
        }
    }

    /// Reads the package in `dir`, a real path; in a folder (`lenient`) a
    /// package.json with another version is `package-version` without the
    /// directory, as the package is skipped.
    private static func readPackage(_ dir: String, tree: String?, origin: PackageData.Origin, lenient: Bool = false)
        throws(HausError) -> HausPackage
    {
        let files = display(dir, tree: tree)
        let (manifest, manifestText) = try files.manifest(dir)
        if let version = lenientVersion(dir, files: files), version != manifest.version {
            let other =
                isSemanticVersion(version)
                ? "the package.json next to it \(quoteFromFile(version))"
                : "and the version of the package.json next to it isn't a semantic version"
            throw HausError(
                .packageVersion,
                "the package.haus of \(manifest.name) says version \(quoteFromFile(manifest.version)), \(other)"
                    + (lenient ? "" : " (\(files.show(dir)))"))
        }
        let path = FilePath.join(dir, PackageFile.schema)
        let schema = try files.schemaText(path, .packageSchema) {
            "\(manifest.name) has no \(PackageFile.schema) next to its manifest (\(files.show(dir)))"
        }
        return HausPackage(
            PackageData(
                manifest: manifest, manifestText: manifestText, schemaText: schema, origin: origin,
                documents: ruleDocuments(dir)))
    }

    /// The rules whose document `rules/<name>.md` the package in `dir` has,
    /// as a regular file, not a link: looked at, not read.
    private static func ruleDocuments(_ dir: String) -> Set<String> {
        let rulesDir = FilePath.join(dir, "rules")
        guard fileType(rulesDir) == .typeDirectory, let names = directoryEntries(rulesDir) else { return [] }
        return Set(
            names.filter { $0.hasSuffix(".md") && fileType(FilePath.join(rulesDir, $0)) == .typeRegular }
                .map { String($0.dropLast(3)) })
    }

    /// `dir` with every link resolved; in a tree (`tree` is its real path),
    /// one without links, inside it.
    private static func resolve(_ dir: String, tree: String?, files: SchemaFiles) throws(HausError) -> String {
        guard let resolved = realPath(dir) else { throw notFound("\(files.show(dir)): \(systemError())") }
        if let tree, !(sameCodePoints(resolved, dir) && FilePath.isInside(resolved, tree)) {
            throw HausError(
                .packagePath,
                "\(files.show(dir)) is a symbolic link or reached through one; a package tree follows none")
        }
        return resolved
    }

    /// Paths in messages about what is read: from the tree, or else from the
    /// directory a package or folder given is in (`common/package.haus`).
    private static func display(_ dir: String, tree: String?) -> SchemaFiles {
        let absolute = dir.utf8.first == ASCII.slash ? dir : FilePath.join(currentDirectory(), dir)
        return SchemaFiles(root: tree ?? FilePath.dir(absolute))
    }
}

/// The path `relative` inside the tree `base` (a real path): names only, no
/// `..`, not absolute (`package-path` otherwise).
private func inTree(_ base: String, _ relative: String) throws(HausError) -> String {
    let names = FilePath.elements(relative).filter { $0 != "." }
    guard relative.utf8.first != ASCII.slash, !names.contains("..") else {
        throw HausError(.packagePath, "\(shown(relative)) is not a path inside the package tree")
    }
    return FilePath.join(base, names.joined(separator: "/"))
}

/// The version of the package.json beside the manifest of a package given
/// explicitly (`dir` is its real path), if it gives one. Such a package.json
/// only gives a version: one that can't be read (a link, not a regular file,
/// too large, not JSON) is ignored, and is no error (spec/packages.md §4).
func lenientVersion(_ dir: String, files: SchemaFiles) -> String? {
    (try? files.packageJSON(FilePath.join(dir, "package.json")))??.version
}

// ── the rules field (spec/packages.md §4) ───────────────────────

/// The entries of a manifest's `rules` field in order (a rule nil when the
/// value isn't a string), or why the field isn't a record.
func rulesField(_ manifest: [UInt8]) -> (entries: [(type: String, rule: String?)], problem: String?) {
    guard let values = try? parseAll(bytes: manifest), values.count == 1, case .record(let r) = values[0],
        let field = r["rules"]
    else { return ([], nil) }
    guard case .record(let rules) = field else {
        return ([], "the rules field is not a record of type names and rule names")
    }
    return (
        rules.map { f in
            if case .string(let s) = f.value { (f.key, s) } else { (f.key, nil) }
        }, nil
    )
}

/// Whether `s` is a rule's name: `[a-z][a-z0-9-]*`.
func isRuleName(_ s: String) -> Bool {
    let b = Array(s.utf8)
    guard let first = b.first, (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(first) else { return false }
    return b.dropFirst().allSatisfy {
        (UInt8(ascii: "a")...UInt8(ascii: "z")).contains($0) || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0)
            || $0 == UInt8(ascii: "-")
    }
}

// ── the packages of one compile ─────────────────────────────────

/// The packages a compile has (spec/packages.md §2, §3): the official ones
/// built in and those it is given, one per name.
struct PackageRegistry {
    struct Entry {
        let data: PackageData
        var rules: [String: HausRule]
        var shapeOnly: Bool
    }

    private(set) var byName: [String: Entry] = [:]
    /// The subdirectories of folders that were skipped: named when an import
    /// isn't found.
    private(set) var unreadable: [HausPackage.Skipped] = []

    /// The official packages and `given` (with the packages bundles hold).
    /// Two packages with one name are `duplicate-package`, unless their
    /// texts are the same; a package given by its directory is used instead
    /// of one found in a folder; an official package's name given with other
    /// texts is `duplicate-package`.
    init(given: [HausPackage], files: SchemaFiles) throws(HausError) {
        for p in HausPackage.official { add(p, Entry(data: p.data!, rules: p.rules, shapeOnly: false)) }
        var pending = given
        var i = 0
        while i < pending.count {
            let p = pending[i]
            i += 1
            pending += p.dependencies
            if let skipped = p.skippedEntry {
                unreadable.append(skipped)
                continue
            }
            try merge(p, files: files)
        }
    }

    private mutating func add(_ p: HausPackage, _ entry: Entry) { byName[p.name] = entry }

    private mutating func merge(_ p: HausPackage, files: SchemaFiles) throws(HausError) {
        let data = p.data!
        let new = Entry(data: data, rules: p.rules, shapeOnly: p.isShapeOnly)
        guard var old = byName[p.name] else { return add(p, new) }
        if old.data.sameTexts(data) {
            old.rules.merge(p.rules) { a, _ in a }
            old.shapeOnly = old.shapeOnly || p.isShapeOnly
            if case .folder = old.data.origin, case .directory = data.origin {
                old = Entry(data: data, rules: old.rules, shapeOnly: old.shapeOnly)
            }
            byName[p.name] = old
            return
        }
        switch (old.data.origin, data.origin) {
        case (.builtIn, _):
            throw HausError(
                .duplicatePackage,
                "\(quoteFromFile(p.name)) is an official package, built in: the copy \(where_(data, files)) "
                    + "(\(quoteFromFile(data.manifest.version))) is not byte for byte the built-in one "
                    + "(\(quoteFromFile(old.data.manifest.version))), and an official package can't be replaced")
        case (.folder, .directory): byName[p.name] = new
        case (.directory, .folder): break
        default: throw duplicate(old.data, data, files)
        }
    }

    /// Where a package was given, for messages.
    private func where_(_ d: PackageData, _ files: SchemaFiles) -> String {
        switch d.origin {
        case .builtIn: "built into this library"
        case .value: "given as a value"
        case .directory(let dir), .folder(let dir): "in \(files.show(dir))"
        }
    }

    private func duplicate(_ a: PackageData, _ b: PackageData, _ files: SchemaFiles) -> HausError {
        let copies =
            a.manifest.version == b.manifest.version
            ? " (two copies of \(quoteFromFile(a.manifest.version)) whose files differ)" : ""
        return HausError(
            .duplicatePackage,
            "two packages are called \(quoteFromFile(a.manifest.name)): \(quoteFromFile(a.manifest.version)) "
                + "\(where_(a, files)) and \(quoteFromFile(b.manifest.version)) \(where_(b, files))\(copies)")
    }

    /// The package called `name`: `import-not-found` if there is none.
    func open(_ name: String) throws(HausError) -> Entry {
        guard let entry = byName[name] else {
            let unread = unreadable.map { "\(shown($0.shown)) (\($0.error.message))" }.joined(separator: ", ")
            let why = unreadable.isEmpty ? "" : " (packages in the folders given that could not be read: \(unread))"
            throw notFound(
                "package \(name) is not among the packages given\(why); give it to the compile "
                    + "(HausSources.with(package:), HausPackage.read)")
        }
        return entry
    }
}
