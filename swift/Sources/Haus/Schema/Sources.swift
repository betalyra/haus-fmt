// The application's schema files as a value (spec/packages.md §2, "Reading
// is separate from compiling"): reading them is a step of its own, and a
// compile reads no file.

/// A schema file with the files its relative imports reach, read, and the
/// packages given to the compile. A value: its methods return new values.
///
/// ```swift
/// let sources = try HausSources.read("order.schema.haus")
///     .with(package: try HausPackage.read("vendor/acme"))
/// let schema = try HausSchema.compile(sources)
/// ```
public struct HausSources: Sendable {
    /// The entry file: its real path (nil for text) and bytes, and its
    /// package if it is a package's schema.haus.
    let path: String?
    let text: [UInt8]
    let package: FoundPackage?
    /// The build's root (spec §13.3, "The root"), a real path; messages show
    /// paths from it.
    let root: String
    /// What each relative import of the files read gives, by the importing
    /// file's real path and the module as written.
    let relative: [String: Result<SchemaSource, HausError>]
    /// The packages given to the compile.
    public private(set) var packages: [HausPackage] = []

    /// A schema given as text: it imports std/time and packages, and a
    /// relative import fails with `import-unavailable`, as text has no
    /// place among files.
    public init(text: String) {
        self.init(bytes: Array(text.utf8))
    }

    /// A schema given as UTF-8 bytes; invalid UTF-8 fails with
    /// `invalid-utf8` when compiled.
    public init(bytes: some Collection<UInt8>) {
        path = nil
        text = Array(bytes)
        package = nil
        root = currentDirectory()
        relative = [:]
    }

    private init(
        path: String, text: [UInt8], package: FoundPackage?, root: String,
        relative: [String: Result<SchemaSource, HausError>]
    ) {
        self.path = path
        self.text = text
        self.package = package
        self.root = root
        self.relative = relative
    }

    /// Reads the schema file at `path` and the files its relative imports
    /// reach, inside the build's root (spec §13.3): by default the directory
    /// of the file's real path; a `root` given (a relative one is from that
    /// directory) is resolved to its real path once, must contain the file
    /// (`import-outside-root`), and widens it, such as to a repository whose
    /// schemas share files across folders. Each file is read once, and only
    /// if it is a regular file; a relative import follows no link. `path`
    /// may be reached through links. Packages are not read here: give them
    /// with ``with(package:)``. An error of a relative import is reported
    /// when the schema is compiled, at the import.
    public static func read(_ path: String, root: String? = nil) throws(HausError) -> HausSources {
        guard let entry = realPath(path) else { throw HausError(.importNotFound, "\(shown(path)): \(systemError())") }
        let files = SchemaFiles(root: try buildRoot(entry: entry, option: root))
        // The names from the root to the entry file are path names, so that its
        // id has the one form of every id (spec §13.3, packages.identity.entry-names).
        for name in FilePath.relative(from: files.root, to: entry).split(separator: "/") where !isPathName(name) {
            throw HausError(
                .importNotFound,
                "\(quoteForMessage(String(name))) on the path of the schema file from the build's root is not a name "
                    + "an import can spell (letters, digits, _, - and ., not first): the file has no id, "
                    + "and it is not read")
        }
        let text = try entryText(entry, files: files)
        let package = try packageOfFile(entry, files: files)
        var relative: [String: Result<SchemaSource, HausError>] = [:]
        var queue: [(path: String, text: [UInt8])] = package == nil ? [(entry, text)] : []
        var seen: Set<CodePointKey> = [CodePointKey(string: entry)]
        while let next = queue.popLast() {
            guard let file = try? parseSchemaFile(next.text) else { continue }
            for imp in file.imports where imp.module.hasPrefix("./") || imp.module.hasPrefix("../") {
                let key = importKey(next.path, imp.module)
                guard relative[key] == nil else { continue }
                let result = Result { () throws(HausError) in
                    try openRelative(imp.module, from: next.path, fromPackage: false, files: files)
                }
                relative[key] = result
                if case .success(let source) = result, seen.count <= SchemaFileLimits.maxFiles,
                    seen.insert(CodePointKey(string: source.path)).inserted
                {
                    queue.append((source.path, source.text))
                }
            }
        }
        return HausSources(path: entry, text: text, package: package, root: files.root, relative: relative)
    }

    /// The sources with `package` given to the compile.
    public func with(package: HausPackage) -> HausSources {
        with(packages: [package])
    }

    /// The sources with `packages` given to the compile, such as those
    /// ``HausPackage/read(folder:)`` read.
    public func with(packages: [HausPackage]) -> HausSources {
        var s = self
        s.packages += packages
        return s
    }
}

/// The key of a relative import in ``HausSources/relative``.
func importKey(_ from: String, _ module: String) -> String { from + "\u{0}" + module }
