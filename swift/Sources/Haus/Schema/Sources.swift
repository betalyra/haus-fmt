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
    /// What each relative import of the files read gives, by the directory of
    /// the importing file and the module as written (``importKey(_:_:)``).
    let relative: [CodePointKey: Result<SchemaSource, HausError>]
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
        relative: [CodePointKey: Result<SchemaSource, HausError>]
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
    /// when the schema is compiled, at the import. Reading stops at
    /// ``SchemaFileLimits/maxFiles`` files, ``SchemaFileLimits/maxTexts`` bytes
    /// of them together, or ``SchemaFileLimits/maxEntries`` entries of the
    /// directories listed: the import that needs one more is
    /// `too-many-files`.
    public static func read(_ path: String, root: String? = nil) throws(HausError) -> HausSources {
        guard let entry = realPath(path) else { throw HausError(.importNotFound, "\(shown(path)): \(systemError())") }
        let files = SchemaFiles(root: try buildRoot(entry: entry, option: root))
        // The names from the root to the entry file are path names, so that its
        // id has the one form of every id (spec §13.3, packages.identity.entry-names).
        for name in FilePath.relative(from: files.root, to: entry).split(separator: "/") where !isPathName(name) {
            throw HausError(
                .importNotFound,
                "\(quoteForMessage(String(name))) on the path of the schema file from the build's root is not a name "
                    + "an import can spell (letters, digits, _, - and ., not first or last): the file has no id, "
                    + "and it is not read")
        }
        let text = try entryText(entry, files: files)
        let package = try packageOfFile(entry, files: files)
        let relative = package == nil ? relativeImports(of: entry, text, files: files) : [:]
        return HausSources(path: entry, text: text, package: package, root: files.root, relative: relative)
    }

    /// What the relative imports of the file at `entry`, and of the files they
    /// reach, give. They are followed in the order a compile loads them, each
    /// file's imports where the file is first imported, so that the import
    /// that is one file too many here is the first a compile would refuse, and
    /// no file after it is read.
    private static func relativeImports(
        of entry: String, _ text: [UInt8], files: SchemaFiles
    ) -> [CodePointKey: Result<SchemaSource, HausError>] {
        var relative: [CodePointKey: Result<SchemaSource, HausError>] = [:]
        var followed: Set<CodePointKey> = [CodePointKey(string: entry)]
        /// The files being followed, each with its imports still to follow.
        var open = [(path: entry, modules: relativeModules(text))]
        while let top = open.indices.last {
            guard let module = open[top].modules.popFirst() else {
                open.removeLast()
                continue
            }
            let path = open[top].path
            let key = importKey(path, module)
            guard relative[key] == nil else { continue }
            let result = Result { () throws(HausError) in
                try openRelative(module, from: path, entry: entry, fromPackage: false, files: files)
            }
            relative[key] = result
            switch result {
            case .success(let source):
                if followed.insert(CodePointKey(string: source.path)).inserted {
                    open.append((source.path, relativeModules(source.text)))
                }
            case .failure(let error):
                // A compile stops here, or before.
                if error.code == .tooManyFiles { return relative }
            }
        }
        return relative
    }

    /// The modules a schema file imports by a path, in order; none if it
    /// doesn't parse, which the compile reports.
    private static func relativeModules(_ text: [UInt8]) -> ArraySlice<String> {
        let imports = (try? parseSchemaFile(text))?.imports ?? []
        return imports.map(\.module).filter { $0.hasPrefix("./") || $0.hasPrefix("../") }[...]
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

/// The key of a relative import in ``HausSources/relative``: the directory of
/// the importing file, whose real path is `from`, and the module, as files of
/// one directory reach the same file by the same module.
func importKey(_ from: String, _ module: String) -> CodePointKey {
    CodePointKey(string: FilePath.dir(from) + "\u{0}" + module)
}
