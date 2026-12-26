import Foundation

// Packages as values (spec/packages.md §2, §3). A compile has the packages
// it is given and the official ones built in, and looks for none: not in
// `node_modules`, not in global or environment-wide places, never over the
// network. Reading a package's directory, a folder of packages or a file tree
// is the only step that touches files; compiling reads none.

/// A mistake of the program's configuration, not of the data, so with no
/// code of the catalogue (spec/packages.md §7): two codecs for one id, a
/// codec for a type that can't have one.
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

    init(manifest: HausManifest, manifestText: [UInt8], schemaText: [UInt8], origin: Origin) {
        self.manifest = manifest
        self.manifestText = manifestText
        self.schemaText = schemaText
        self.origin = origin
    }

    var directory: String? {
        switch origin {
        case .directory(let dir), .folder(let dir): dir
        case .builtIn, .value: nil
        }
    }

    var isBuiltIn: Bool { if case .builtIn = origin { true } else { false } }

    func sameTexts(_ other: PackageData) -> Bool {
        manifestText == other.manifestText && schemaText == other.schemaText
    }
}

/// A schema package as a value (spec/packages.md §3): its manifest and its
/// schema text, its rules in it (spec/packages.md §6), and the bundles of
/// the packages its schema imports. A package value is immutable: its
/// methods return new values.
///
/// ```swift
/// let acme = try HausPackage.read("vendor/acme")               // a package's directory
/// let ids = try HausPackage(manifest: manifestText, schema: schemaText)   // plain data
/// let sources = try HausSources.read("order.schema.haus").with(package: acme).with(package: ids)
/// let schema = try HausSchema.compile(sources)
/// ```
///
/// The official packages (``money``, ``geo``, ``net``) are built in and part of
/// every compile. A package given with an official package's name must be
/// byte for byte the built-in one (`duplicate-package`).
public struct HausPackage: Sendable {
    let data: PackageData?
    /// A subdirectory of a folder that was skipped, and why.
    let skippedEntry: Skipped?
    var dependencies: [HausPackage] = []
    private(set) var identity = Identity()

    struct Skipped: Sendable {
        /// The folder's last name and its own: `schemas/broken`.
        let shown: String
        let error: HausError
    }

    init(_ data: PackageData) {
        self.data = data
        self.skippedEntry = nil
    }

    private init(skipped: Skipped) {
        self.data = nil
        self.skippedEntry = skipped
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
        self.init(PackageData(manifest: m, manifestText: text, schemaText: schema, origin: .value))
    }

    /// A package value from a manifest text and a schema text.
    public init(manifest: String, schema: String) throws(HausError) {
        try self.init(manifest: Array(manifest.utf8), schema: Array(schema.utf8))
    }

    /// Its manifest; nil for a skipped subdirectory of a folder.
    public var manifest: HausManifest? { data?.manifest }
    /// `@haus-fmt/money`; "" for a skipped subdirectory of a folder.
    public var name: String { data?.manifest.name ?? "" }
    /// The version of its manifest: `1.0.2`.
    public var version: String { data?.manifest.version ?? "" }
    /// Why a subdirectory of a folder that ``read(folder:)`` read was skipped
    /// (its manifest can't be read, or its package.json gives another
    /// version); nil for a package. A skipped one is named when an import
    /// isn't found.
    public var skipped: HausError? { skippedEntry?.error }

    /// The package as a bundle (spec/packages.md §3): with the bundles of the
    /// packages its schema imports, which a compile it is given to gets too.
    public func with(dependencies: [HausPackage]) -> HausPackage {
        var p = self
        p.dependencies += dependencies
        p.identity = Identity()
        return p
    }

    /// Who this value is: copies of it share one, and each bundle made has a
    /// new one, so that a compile walks each bundle's dependencies once
    /// (bundles that share dependencies, diamonds, aren't walked again).
    final class Identity: Sendable {}
}

// ── reading packages ────────────────────────────────────────────

extension HausPackage {
    /// Reads the package in `directory` (spec/packages.md §2): its
    /// `package.haus` and `schema.haus`, regular files read without
    /// following links, and the version of a `package.json` beside the manifest, read
    /// leniently: one that differs is `package-version`. A directory without
    /// a manifest is `import-not-found`.
    public static func read(_ directory: String) throws(HausError) -> HausPackage {
        let resolved = try resolve(directory, tree: nil, files: display(directory, tree: nil))
        return try readPackage(resolved, files: display(resolved, tree: nil), origin: .directory(resolved))
    }

    /// Reads the packages in `folder` (spec/packages.md §2): its
    /// subdirectories (or links to directories) with a `package.haus`, named
    /// by their manifests, whatever the directories are called. A
    /// subdirectory whose manifest can't be read, or whose package.json gives
    /// another version, is skipped: a value with ``skipped``, named when an
    /// import isn't found. A folder that can't be read is `import-not-found`,
    /// one with more than ``SchemaFileLimits/maxFolderEntries`` entries
    /// `too-many-files`, and so is one whose packages have more than
    /// ``SchemaFileLimits/maxTexts`` bytes of files or
    /// ``SchemaFileLimits/maxEntries`` entries together.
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
        let files = display(dir, tree: base)
        let resolved = try resolve(dir, tree: base, files: files)
        return try readPackage(resolved, files: files, origin: .directory(resolved))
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
        return try readPackages(names, in: real, tree: tree, files: files)
    }

    /// Reads the packages among the subdirectories `names` of the folder
    /// `folder` (a real path), all through `files`: their texts and entries
    /// count together, and over a limit of the whole build (`too-many-files`)
    /// reading ends, and no package is skipped for it.
    static func readPackages(
        _ names: [String], in folder: String, tree: String?, files: SchemaFiles
    ) throws(HausError) -> [HausPackage] {
        var packages: [HausPackage] = []
        for name in names.sorted(by: precedes) {
            let dir = FilePath.join(folder, name)
            guard try files.hasManifest(dir) else { continue }
            do throws(HausError) {
                let resolved = try resolve(dir, tree: tree, files: files)
                packages.append(try readPackage(resolved, files: files, origin: .folder(resolved), lenient: true))
            } catch {
                if error.code == .tooManyFiles { throw error }
                packages.append(
                    HausPackage(skipped: Skipped(shown: FilePath.join(FilePath.base(folder), name), error: error)))
            }
        }
        return packages
    }

    /// Reads the package in `dir`, a real path; in a folder (`lenient`) a
    /// package.json with another version is `package-version` without the
    /// directory, as the package is skipped.
    static func readPackage(
        _ dir: String, files: SchemaFiles, origin: PackageData.Origin, lenient: Bool = false
    ) throws(HausError) -> HausPackage {
        let (manifest, manifestText) = try files.manifest(dir)
        if let version = try lenientVersion(dir, files: files), version != manifest.version {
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
            PackageData(manifest: manifest, manifestText: manifestText, schemaText: schema, origin: origin))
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
/// too large, not JSON) is ignored, and is no error (spec/packages.md §4),
/// but for one over a limit of the whole build (`too-many-files`).
func lenientVersion(_ dir: String, files: SchemaFiles) throws(HausError) -> String? {
    do throws(HausError) {
        return try files.packageJSON(FilePath.join(dir, "package.json"))?.version
    } catch {
        if error.code == .tooManyFiles { throw error }
        return nil
    }
}

// ── the rules field of draft 0.2 (spec/packages.md §4) ──────────

/// Whether a manifest has the field `rules` of packages.md 0.2, whatever its
/// value: such a package is `package-manifest` where an import reaches it,
/// as its rules are written in its schema.haus.
func hasRulesField(_ manifest: [UInt8]) -> Bool {
    guard let values = try? parseAll(bytes: manifest), values.count == 1, case .record(let r) = values[0] else {
        return false
    }
    return r["rules"] != nil
}

// ── the packages of one compile ─────────────────────────────────

/// The packages a compile has (spec/packages.md §2, §3): the official ones
/// built in and those it is given, one per name.
struct PackageRegistry {
    private(set) var byName: [String: PackageData] = [:]
    /// The subdirectories of folders that were skipped: named when an import
    /// isn't found.
    private(set) var unreadable: [HausPackage.Skipped] = []
    /// The bytes of the packages given, each once, those built in left out.
    private(set) var size = 0

    /// The official packages and `given` (with the packages bundles hold).
    /// Two packages with one name are `duplicate-package`, unless their
    /// texts are the same; a package given by its directory is used instead
    /// of one found in a folder; an official package's name given with other
    /// texts is `duplicate-package`.
    init(given: [HausPackage], files: SchemaFiles) throws(HausError) {
        for p in HausPackage.official { byName[p.name] = p.data }
        var pending = given
        // Each package value once: a bundle given twice, or reached through two
        // bundles (a diamond), is walked once, not once per path to it.
        var seen = Set<ObjectIdentifier>()
        var counted = Set<ObjectIdentifier>()
        var i = 0
        while i < pending.count {
            let p = pending[i]
            i += 1
            guard seen.insert(ObjectIdentifier(p.identity)).inserted else { continue }
            pending += p.dependencies
            if let skipped = p.skippedEntry { unreadable.append(skipped) }
            guard let data = p.data else { continue }
            if !data.isBuiltIn, counted.insert(ObjectIdentifier(data)).inserted {
                size += data.manifestText.count + data.schemaText.count
            }
            try merge(p, data, files: files)
        }
    }

    private mutating func merge(_ p: HausPackage, _ data: PackageData, files: SchemaFiles) throws(HausError) {
        guard let old = byName[p.name] else {
            byName[p.name] = data
            return
        }
        if old.sameTexts(data) {
            // A package given by its directory is used instead of its copy in a folder.
            if case .folder = old.origin, case .directory = data.origin { byName[p.name] = data }
            return
        }
        switch (old.origin, data.origin) {
        case (.builtIn, _):
            throw HausError(
                .duplicatePackage,
                "\(quoteFromFile(p.name)) is an official package, built in: the copy \(where_(data, files)) "
                    + "(\(quoteFromFile(data.manifest.version))) is not byte for byte the built-in one "
                    + "(\(quoteFromFile(old.manifest.version))), and an official package can't be replaced")
        case (.folder, .directory): byName[p.name] = data
        case (.directory, .folder): break
        default: throw duplicate(old, data, files)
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

    /// The package called `name`: `import-not-found` if there is none, which
    /// for the former package @haus-fmt/uuid says to import std/uuid
    /// instead (spec §13.2).
    func open(_ name: String) throws(HausError) -> PackageData {
        guard let data = byName[name] else {
            let unread = unreadable.prefix(10).map { "\(shown($0.shown)) (\($0.error.message))" }.joined(
                separator: ", ")
            let more = unreadable.count > 10 ? " and \(unreadable.count - 10) more" : ""
            let why =
                unreadable.isEmpty ? "" : " (packages in the folders given that could not be read: \(unread)\(more))"
            if name == "@haus-fmt/uuid" {
                throw notFound(
                    "@haus-fmt/uuid is no longer a package: its Uuid is the standard module std/uuid; "
                        + "import std/uuid (Uuid) instead\(why)")
            }
            throw notFound(
                "package \(name) is not among the packages given\(why); give it to the compile "
                    + "(HausSources.with(package:), HausPackage.read)")
        }
        return data
    }
}
