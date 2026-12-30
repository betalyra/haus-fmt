// Reading the files imports name (spec §13.3): ``HausSources/read(_:root:)``
// reads a schema file and its relative imports, ``HausPackage`` reads
// packages, and the rules here say whether a file may be read. Reading is a
// step of its own, before a compile, never while data is parsed, and never
// over the network (§9.2).
//
// Every file read (the entry file, the files of relative imports, a
// package's package.haus and schema.haus) is a regular file:
// it is opened by its real path, or in a real directory, without following a
// link at its last name (O_NOFOLLOW) and without blocking (O_NONBLOCK, so
// that a FIFO can't block the open), its type and identity are checked on
// the opened file (fstat: a regular file with the device and inode `lstat`
// saw), and it is read from that file, so the file checked is the file read
// (spec §13.3, "Files read").
//
// The entry file and the root are resolved to real paths once, at the start.
// A relative import follows no link: it walks down its names from the
// importing file's real directory, so it stays inside the build's root when
// its `..` names do (spec §13.3, "Resolution" and "The root"). Messages show
// paths relative to the root, never absolute ones.

import Foundation

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// The limits of spec §13.3.
public enum SchemaFileLimits {
    /// The largest schema file, in bytes (1 MiB).
    public static let maxFile = 1 << 20
    /// The most entries a folder of packages may have.
    public static let maxFolderEntries = 4096
    /// The most schema files one schema reads, the root included.
    public static let maxFiles = 256
    /// The most bytes the texts of one build have together (16 MiB): its
    /// schema files and manifests, read from files by one call or given to one
    /// compile.
    public static let maxTexts = 16 << 20
    /// The most entries of all the directories one call lists to check how
    /// names are spelled; a folder of packages has a limit of its own.
    public static let maxEntries = 1 << 20
}

/// What a build may still read and list (spec §13.3, "Files and limits").
struct BuildBudget {
    var texts = SchemaFileLimits.maxTexts
    var entries = SchemaFileLimits.maxEntries
}

// ── paths ───────────────────────────────────────────────────────

/// Paths with `/`, cleaned lexically as Go's `path/filepath` does.
enum FilePath {
    /// The path with `.` and `..` resolved lexically and repeated slashes removed.
    static func clean(_ path: String) -> String {
        let rooted = path.utf8.first == ASCII.slash
        var parts: [String] = []
        for part in Self.elements(path) where part != "." {
            if part != ".." {
                parts.append(part)
            } else if let last = parts.last, last != ".." {
                parts.removeLast()
            } else if !rooted {
                parts.append(part)
            }
        }
        let joined = parts.joined(separator: "/")
        return rooted ? "/" + joined : joined.isEmpty ? "." : joined
    }

    static func join(_ parts: String...) -> String { clean(parts.filter { !$0.isEmpty }.joined(separator: "/")) }

    /// The names between the slashes of a path.
    static func elements(_ path: String) -> [String] {
        path.utf8.split(separator: ASCII.slash).map { String(decoding: $0, as: UTF8.self) }
    }

    /// The directory of a path: all but its last element.
    static func dir(_ path: String) -> String {
        guard let slash = path.utf8.lastIndex(of: ASCII.slash) else { return "." }
        return clean(String(path[...slash]))
    }

    /// The last element of a path.
    static func base(_ path: String) -> String {
        elements(path).last ?? (path.isEmpty ? "." : "/")
    }

    /// The path of `target` from `base`, both absolute and clean.
    static func relative(from base: String, to target: String) -> String {
        let (from, to) = (elements(base), elements(target))
        let common = zip(from, to).prefix { sameCodePoints($0, $1) }.count
        let parts = Array(repeating: "..", count: from.count - common) + to[common...]
        return parts.isEmpty ? "." : parts.joined(separator: "/")
    }

    /// Whether the absolute path `path` is `dir` or inside it, compared by
    /// names, not as text (`/a/bc` is not inside `/a/b`).
    static func isInside(_ path: String, _ dir: String) -> Bool {
        let (p, d) = (elements(path), elements(dir))
        return p.count >= d.count && zip(p, d).allSatisfy { sameCodePoints($0, $1) }
    }
}

/// Whether `module` is a file path of the grammar (`path`, spec §13.3):
/// `./` or one or more `../`, then names separated by `/`, each starting
/// with a letter, digit, `_` or `-` and made of those and `.`, which none ends
/// in (Windows drops it from a file's name). So `..` comes
/// only at the start, and a path has no `.` name, no empty name and no `/` at
/// its end.
func isFilePath(_ module: String) -> Bool {
    var rest = Substring(module)
    if rest.hasPrefix("./") {
        rest = rest.dropFirst(2)
    } else {
        guard rest.hasPrefix("../") else { return false }
        while rest.hasPrefix("../") { rest = rest.dropFirst(3) }
    }
    return rest.split(separator: "/", omittingEmptySubsequences: false).allSatisfy(isPathName)
}

/// Whether `name` is a name of a path as an import spells it (grammar
/// `path_name`): `[A-Za-z0-9_-]` then `[A-Za-z0-9_.-]`, without `.` at its end. Also every name from
/// the root to the entry file (spec §13.3, packages.identity.entry-names).
func isPathName(_ name: Substring) -> Bool {
    guard let first = name.utf8.first, isPathNameStart(first), name.utf8.last != ASCII.dot else { return false }
    return name.utf8.allSatisfy { isPathNameStart($0) || $0 == ASCII.dot }
}

/// `[A-Za-z0-9_-]`: what a name of a path starts with.
private func isPathNameStart(_ c: UInt8) -> Bool {
    isLower(c) || isUpper(c) || isDigit(c) || c == ASCII.underscore || c == ASCII.minus
}

/// The absolute path with every link resolved; nil if there is nothing there.
func realPath(_ path: String) -> String? {
    guard let resolved = realpath(path, nil) else { return nil }
    defer { free(resolved) }
    return String(cString: resolved)
}

/// The real path of the current directory.
func currentDirectory() -> String {
    let cwd = FileManager.default.currentDirectoryPath
    return realPath(cwd) ?? cwd
}

/// The type of what is at `path`, without following a link; nil if nothing is.
func fileType(_ path: String) -> FileAttributeType? {
    (try? FileManager.default.attributesOfItem(atPath: path))?[.type] as? FileAttributeType
}

/// Whether something is at `path`, without following a link.
func exists(_ path: String) -> Bool { fileType(path) != nil }

/// The names in a directory, at most `limit` of them; nil if it can't be read.
func directoryEntries(_ path: String, limit: Int = .max) -> [String]? {
    guard let dir = opendir(path) else { return nil }
    defer { closedir(dir) }
    var names: [String] = []
    while names.count < limit, let entry = readdir(dir) {
        let name = withUnsafePointer(to: entry.pointee.d_name) {
            $0.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: entry.pointee.d_name)) {
                String(cString: $0)
            }
        }
        if name != "." && name != ".." { names.append(name) }
    }
    return names
}

/// The names in the directory whose handle is `fd` (left open), at most
/// `limit` of them; nil if it can't be read.
private func directoryEntries(handle fd: Int32, limit: Int) -> [String]? {
    let copy = dup(fd)
    guard copy >= 0 else { return nil }
    guard let dir = fdopendir(copy) else {
        close(copy)
        return nil
    }
    defer { closedir(dir) }
    rewinddir(dir)
    var names: [String] = []
    while names.count < limit, let entry = readdir(dir) {
        let name = withUnsafePointer(to: entry.pointee.d_name) {
            $0.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: entry.pointee.d_name)) {
                String(cString: $0)
            }
        }
        if name != "." && name != ".." { names.append(name) }
    }
    return names
}

/// The text of the last system error.
func systemError() -> String { String(cString: strerror(errno)) }

// ── reading files ───────────────────────────────────────────────

/// Which file is read, and so its limit.
enum FileKind {
    /// A package's package.haus: at most 64 KiB.
    case manifest
    /// A package's schema.haus.
    case packageSchema
    /// A schema file outside packages, read at its real path.
    case schema

    var limit: Int { self == .manifest ? HausManifest.maxSize : SchemaFileLimits.maxFile }

    /// Whether its name is one the build looks up itself (`package.haus`,
    /// `schema.haus`), which must be spelled as its directory lists it (spec §13.3, "Spelling").
    var isFixedName: Bool { self != .schema }
}

/// What opening a file gave.
enum Opened {
    case bytes([UInt8])
    case missing
    /// A symbolic link, a directory, a FIFO, …: not read.
    case notRegular
    case tooLarge(Int)
    case failed(String)

    /// The file as another use, with its own limit, sees it.
    func within(_ kind: FileKind) -> Opened {
        if case .bytes(let b) = self, b.count > kind.limit { return .tooLarge(b.count) }
        return self
    }
}

/// Opens the file at `path` without following a link at its last name and
/// without blocking, and reads it: a regular file of at most `limit` bytes,
/// checked on the opened file to be the regular file `lstat` saw (the same
/// device and inode), so that a file swapped between the two is not read.
func readFile(_ path: String, limit: Int) -> Opened {
    var seen = stat()
    guard lstat(path, &seen) == 0 else {
        let code = errno
        return code == ENOENT || code == ENOTDIR ? .missing : .failed(systemError())
    }
    return readChecked(seen, limit: limit) { open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_NOCTTY) }
}

/// Opens the file `name` in the directory whose handle is `dir`, as
/// ``readFile(_:limit:)`` opens one by its path: `seen` is what `fstatat`
/// saw at that name, without following a link (spec §13.3,
/// packages.files.walk-by-handle).
func readFile(in dir: Int32, _ name: String, seen: stat, limit: Int) -> Opened {
    readChecked(seen, limit: limit) { openat(dir, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_NOCTTY) }
}

/// Reads the file `openFile` opens, which must be the regular file `seen`
/// describes (the same device and inode), at most `limit` bytes.
private func readChecked(_ seen: stat, limit: Int, _ openFile: () -> Int32) -> Opened {
    guard seen.st_mode & S_IFMT == S_IFREG else { return .notRegular }
    let fd = openFile()
    guard fd >= 0 else {
        let code = errno
        // Swapped for a link since lstat.
        if code == ELOOP { return .notRegular }
        return code == ENOENT || code == ENOTDIR ? .missing : .failed(systemError())
    }
    defer { close(fd) }
    var info = stat()
    guard fstat(fd, &info) == 0 else { return .failed(systemError()) }
    guard info.st_mode & S_IFMT == S_IFREG, info.st_dev == seen.st_dev, info.st_ino == seen.st_ino else {
        return .notRegular
    }
    guard Int(info.st_size) <= limit else { return .tooLarge(Int(info.st_size)) }
    // Up to one byte more than the limit, to see a file that grew since fstat.
    var out: [UInt8] = []
    out.reserveCapacity(Int(info.st_size) + 1)
    var chunk = [UInt8](repeating: 0, count: 64 << 10)
    while out.count <= limit {
        let n = chunk.withUnsafeMutableBytes { b in b.baseAddress.map { readBytes(fd, $0, b.count) } ?? 0 }
        guard n >= 0 else { return .failed(systemError()) }
        if n == 0 { break }
        out += chunk[..<n]
    }
    return out.count > limit ? .tooLarge(out.count) : .bytes(out)
}

/// read(2).
private func readBytes(_ fd: Int32, _ buffer: UnsafeMutableRawPointer, _ count: Int) -> Int {
    #if canImport(Darwin)
        Darwin.read(fd, buffer, count)
    #elseif canImport(Glibc)
        Glibc.read(fd, buffer, count)
    #else
        Musl.read(fd, buffer, count)
    #endif
}

/// The files one schema reads, each once (spec §13.3), and the build's root:
/// a file needed in two roles is read once, and every use sees the same
/// bytes; each kind of file has its own size limit. A directory is listed
/// once too. Paths are compared code point by code point (``CodePointKey``):
/// two names that Swift's `==` calls equal (NFC and NFD) are two files.
final class SchemaFiles {
    /// A directory's names as it lists them; nil if it can't be listed.
    typealias Listing = Set<CodePointKey>?

    /// Which directory a handle is of, whatever path it was opened by.
    private struct DirectoryID: Hashable {
        let device: dev_t
        let inode: ino_t
    }

    /// The build's root directory, a real path (spec §13.3, "The root"):
    /// relative imports stay inside it, and messages show paths from it.
    let root: String
    private var opened: [CodePointKey: Opened] = [:]
    private var listings: [DirectoryID: Listing] = [:]
    /// The schema files outside packages opened, the entry file included.
    private var schemaFiles = 0
    /// What may still be read and listed.
    private(set) var left: BuildBudget

    /// Files read for a build whose root is `root` (a real path); the
    /// current directory for a schema read from text, or for packages given
    /// before any build.
    init(root: String = currentDirectory(), left: BuildBudget = BuildBudget()) {
        self.root = root
        self.left = left
    }

    /// A path for a message: relative to the root (`../vendor/x` for a
    /// package outside it), with its control and bidirectional characters
    /// escaped (spec §9.2, §13.3).
    func show(_ path: String) -> String {
        shown(path.utf8.first == ASCII.slash ? FilePath.relative(from: root, to: path) : path)
    }

    /// Counts a text of `bytes` bytes, read or given; `too-many-files` if it
    /// is more than the build may still have.
    func count(_ bytes: Int) throws(HausError) {
        guard bytes <= left.texts else {
            throw HausError(
                .tooManyFiles, "the files of the build have more than \(SchemaFileLimits.maxTexts) bytes together")
        }
        left.texts -= bytes
    }

    /// The names in the directory `dir`; nil if it can't be listed.
    func listing(_ dir: String) throws(HausError) -> Listing {
        let fd = open(dir, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        return try listing(handle: fd)
    }

    /// The names in the directory whose handle is `fd`; nil if it can't be
    /// listed. Listing stops at the entry over those the build may still
    /// list (`too-many-files`).
    func listing(handle fd: Int32) throws(HausError) -> Listing {
        var info = stat()
        guard fstat(fd, &info) == 0 else { return nil }
        let id = DirectoryID(device: info.st_dev, inode: info.st_ino)
        if let known = listings[id] { return known }
        let names = directoryEntries(handle: fd, limit: left.entries + 1)
        guard names?.count ?? 0 <= left.entries else {
            throw HausError(
                .tooManyFiles,
                "the directories to look names up in have more than \(SchemaFileLimits.maxEntries) entries together")
        }
        left.entries -= names?.count ?? 0
        let listing = names.map { Set($0.map(CodePointKey.init(string:))) }
        listings[id] = .some(listing)
        return listing
    }

    /// Whether the directory `dir` lists `name`, spelled so, code point for
    /// code point; false if it can't be listed.
    func lists(_ dir: String, _ name: String) throws(HausError) -> Bool {
        try listing(dir)?.contains(CodePointKey(string: name)) ?? false
    }

    /// Whether `dir` has a package.haus: one its listing spells so. A
    /// directory that can't be listed (only entered) has one if something
    /// is there, so that it never passes for a directory outside packages.
    func hasManifest(_ dir: String) throws(HausError) -> Bool {
        guard try listing(dir) != nil else { return exists(FilePath.join(dir, PackageFile.manifest)) }
        return try lists(dir, PackageFile.manifest)
    }

    /// Reads the file at `path` (a real path, or a name in a real directory)
    /// as `kind` says, once.
    func read(_ path: String, _ kind: FileKind) throws(HausError) -> Opened {
        if kind.isFixedName, try !lists(FilePath.dir(path), FilePath.base(path)) { return .missing }
        let key = CodePointKey(string: path)
        if let known = opened[key] { return known.within(kind) }
        try keep(key, kind) { readFile(path, limit: $0) }
        if kind == .schema { schemaFiles += 1 }
        return opened[key]?.within(kind) ?? .missing
    }

    /// Reads a file for its first use, `kind`, with `read`, which gets the
    /// most bytes it may have, and counts it. `too-many-files` if it is
    /// within the limit of its kind and not within what the build may still
    /// read.
    private func keep(_ key: CodePointKey, _ kind: FileKind, _ read: (_ limit: Int) -> Opened) throws(HausError) {
        let file = read(min(max(SchemaFileLimits.maxFile, HausManifest.maxSize), left.texts))
        switch file {
        case .bytes(let text): try count(text.count)
        case .tooLarge(let size) where size <= kind.limit: try count(size)
        default: break
        }
        opened[key] = file
    }

    /// Reads the file at `path`, a real path that a relative import's walk
    /// reached, by its name in its directory's handle `dir`, once: a later
    /// ``read(_:_:)`` of the path gives what this read. One file more than
    /// ``SchemaFileLimits/maxFiles`` is not opened (`too-many-files`).
    func read(_ path: String, in dir: Int32, seen: stat) throws(HausError) {
        let key = CodePointKey(string: path)
        guard opened[key] == nil else { return }
        guard schemaFiles < SchemaFileLimits.maxFiles else { throw tooManyFiles() }
        try keep(key, .schema) { readFile(in: dir, FilePath.base(path), seen: seen, limit: $0) }
        schemaFiles += 1
    }

    /// Reads and checks the manifest of the package in `dir` (a real path).
    func manifest(_ dir: String) throws(HausError) -> (manifest: HausManifest, text: [UInt8]) {
        let path = FilePath.join(dir, PackageFile.manifest)
        let invalid = { (why: String) in HausError(.packageManifest, "\(self.show(path)): \(why)") }
        switch try read(path, .manifest) {
        case .missing: throw notFound("\(show(dir)) is not a schema package: it has no \(PackageFile.manifest)")
        case .notRegular:
            throw HausError(
                .packagePath, "the manifest \(show(path)) is a symbolic link or not a regular file; it is not read")
        case .tooLarge(let size): throw invalid("the manifest has \(size) bytes, more than 64 KiB")
        case .failed(let why): throw HausError(.importNotFound, "\(show(path)): \(why)")
        case .bytes(let text):
            guard text.withUnsafeBufferPointer(firstInvalidUTF8) == nil else {
                throw invalid("the manifest is not UTF-8")
            }
            switch HausManifest.parse(text) {
            case .success(let m): return (m, text)
            case .failure(let why): throw invalid(why.message)
            }
        }
    }

    /// Reads a schema file: a package's schema.haus, or a file outside
    /// packages at its real path. `missing` says why a missing one is missing.
    func schemaText(_ path: String, _ kind: FileKind, missing: () -> String) throws(HausError) -> [UInt8] {
        switch try read(path, kind) {
        case .bytes(let text): return text
        case .missing: throw notFound(missing())
        case .notRegular where kind == .packageSchema:
            throw HausError(.packagePath, "\(show(path)) is a symbolic link or not a regular file; it is not read")
        case .notRegular: throw notFound("\(show(path)) is not a regular file; it is not read")
        case .tooLarge(let size): throw tooLargeError(path, size)
        case .failed(let why): throw notFound("\(show(path)): \(why)")
        }
    }

    /// `too-many-files`: the schema would have one file more than the limit.
    func tooManyFiles() -> HausError {
        HausError(.tooManyFiles, "more than \(SchemaFileLimits.maxFiles) schema files are imported")
    }

    func tooLargeError(_ path: String, _ size: Int) -> HausError {
        HausError(.fileTooLarge, "\(show(path)) has \(size) bytes, more than 1 MiB; it is not read")
    }

    /// `duplicate-package`: two packages with one name.
    func duplicatePackage(_ a: HausManifest, _ aDir: String, _ b: HausManifest, _ bDir: String) -> HausError {
        let copies =
            a.version == b.version ? " (two copies of \(quoteFromFile(a.version)) whose files or imports differ)" : ""
        return HausError(
            .duplicatePackage,
            "two packages are called \(quoteFromFile(a.name)): \(quoteFromFile(a.version)) in \(show(aDir)) and \(quoteFromFile(b.version)) in \(show(bDir))\(copies)"
        )
    }
}

/// The id of the file at `path` outside packages, in a build with `root`
/// (spec §13.3, "Identity", packages.identity.file-prefix), the same in every
/// binding: `./` and its path from the root, without `.schema.haus` at its end
/// (`./billing/common`; an entry file `app.haus` keeps its whole name,
/// `./app.haus`), so that it never has the form of a package's
/// (`@org/name@1`), a standard module's (`std/uuid`) or the prelude's id:
/// `std/uuid.schema.haus` defines `./std/uuid#Uuid`, and a codec for
/// `std/uuid#Uuid` never runs on it.
func fileID(_ path: String, root: String) -> String {
    let relative = FilePath.relative(from: root, to: path)
    let id =
        relative.hasSuffix(PackageFile.schemaExtension)
        ? String(relative.dropLast(PackageFile.schemaExtension.count)) : relative
    return "./" + id
}

// ── the root ────────────────────────────────────────────────────

/// The root of a build that starts from the file whose real path is `entry`
/// (spec §13.3, "The root"): the directory `root` names (a relative one from
/// the entry file's real directory), resolved to its real path once, which
/// must contain the entry file (`import-outside-root`, at no place), or else
/// the entry file's directory.
func buildRoot(entry: String, option root: String?) throws(HausError) -> String {
    guard let root else { return FilePath.dir(entry) }
    let given = root.utf8.first == ASCII.slash ? root : FilePath.join(FilePath.dir(entry), root)
    guard let real = realPath(given), fileType(real) == .typeDirectory, FilePath.isInside(entry, real) else {
        throw HausError(
            .importOutsideRoot,
            "the root option is not a directory that contains the schema file the build starts from")
    }
    return real
}

/// Reads the entry file, whose real path is `path`: a package's schema.haus
/// is read as one.
func entryText(_ path: String, files: SchemaFiles) throws(HausError) -> [UInt8] {
    let kind: FileKind = try isPackageSchema(path, files: files) ? .packageSchema : .schema
    return try files.schemaText(path, kind) { "file not found: \(files.show(path))" }
}

// ── sources ─────────────────────────────────────────────────────

/// A package, with its manifest checked.
struct FoundPackage: Sendable {
    let manifest: HausManifest
    /// Its directory, a real path; "" for a package with no files.
    let dir: String
    /// Copies of a package have the same.
    let manifestText: [UInt8]
}

/// A schema file an import names, read.
struct SchemaSource: Sendable {
    /// Its real path: two imports reach the same file when it is the same.
    let path: String
    let text: [UInt8]
    /// For a package's schema.haus.
    let package: FoundPackage?
}

/// Reads the file `module` (`./common`, `../shared/money`, a path of the
/// grammar) imports, next to the file at `from` (a real path; nil for a
/// schema given as text, which imports no files). A package (`fromPackage`)
/// imports no files (`package-path`). The other checks come in the order of
/// spec §13.3 ("Resolution"), the first that fails giving the error: the
/// `..` names stay inside the root, checked on the text before anything is
/// looked at (`import-outside-root`); the walk down the names, each listed
/// with that spelling and none a symbolic link (`import-not-found`); a
/// target outside a package's directory (`package-path`); then the file,
/// regular, not another one with the id of the build's `entry` file
/// (`import-cycle`), and within its limit.
func openRelative(
    _ module: String, from: String?, entry: String, fromPackage: Bool, files: SchemaFiles
) throws(HausError) -> SchemaSource {
    guard let from else {
        throw HausError(.importUnavailable, "a schema read from text imports no files (load it from its file)")
    }
    if fromPackage {
        let name = (try? files.manifest(FilePath.dir(from)).manifest.name) ?? files.show(FilePath.dir(from))
        throw HausError(.packagePath, "the schema of \(name) can't import files, only packages by name")
    }
    let dir = FilePath.dir(from)
    // `..` only at the start (grammar `path`), and no link is followed: going
    // up from the real directory of the importing file means the same on the
    // text and on the file system.
    let names = FilePath.elements(module + PackageFile.schemaExtension)
    let ups = names.prefix { $0 == ".." }.count
    let top = (0..<ups).reduce(dir) { d, _ in FilePath.dir(d) }
    guard ups <= FilePath.elements(dir).count, FilePath.isInside(top, files.root) else {
        throw HausError(
            .importOutsideRoot,
            "\(module) goes above the build's root (the directory of the schema file it starts from, or its root option)"
        )
    }
    let path = try walkNames(names.drop { $0 == "." || $0 == ".." }, from: top, files: files) {
        (path, dir, seen) throws(HausError) in
        try checkOutsidePackages(path, files: files)
        if seen.st_mode & S_IFMT == S_IFREG, !sameCodePoints(path, entry),
            sameCodePoints(fileID(path, root: files.root), fileID(entry, root: files.root))
        {
            throw HausError(
                .importCycle,
                "import cycle: \(files.show(path)) has the id of the schema file the build starts from, "
                    + "\(files.show(entry)): give that one a name that ends in \(PackageFile.schemaExtension)")
        }
        try files.read(path, in: dir, seen: seen)
    }
    let text = try files.schemaText(path, .schema) { "file not found: \(files.show(path))" }
    return SchemaSource(path: path, text: text, package: nil)
}

/// The walk down the names of a relative import (spec §13.3, "Resolution")
/// from the real directory `dir`: each name must be an entry its directory
/// lists with that exact spelling, also on file systems that ignore case or
/// Unicode normalization, and not a symbolic link (seen without following
/// it); each name but the last a directory. A directory that can't be listed
/// can't show how a name is spelled. Nothing behind a link is looked at, and
/// a message about one doesn't say where it points. The path reached has no
/// links; what its last name is (a regular file or not) is checked when it is
/// opened, by `arrived`: it gets the path, the handle of its directory and
/// what `fstatat` saw at its name.
///
/// The walk is made on handles (spec §13.3, packages.files.walk-by-handle):
/// each directory is opened in the one before it (the first is the importing
/// file's real directory) with `O_DIRECTORY | O_NOFOLLOW`, listed and looked
/// at through its handle (`fdopendir`, `fstatat`), and the file is opened in
/// the last one (``SchemaFiles/read(_:in:seen:)``), so that a directory
/// swapped for a link after it was looked at is never followed.
func walkNames(
    _ names: some Collection<String>, from dir: String, files: SchemaFiles,
    arrived: (_ path: String, _ dir: Int32, _ seen: stat) throws(HausError) -> Void
) throws(HausError) -> String {
    // The file the import names, for messages.
    let target = files.show(FilePath.join(dir, names.joined(separator: "/")))
    var at = dir
    var fd = open(dir, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    defer { if fd >= 0 { close(fd) } }
    for (i, name) in names.enumerated() {
        let path = FilePath.join(at, name)
        guard fd >= 0, let listing = try files.listing(handle: fd) else {
            throw notFound(
                "file not found: \(target) (\(files.show(at)) can't be listed, so how \(quoteFromFile(name)) is spelled can't be checked)"
            )
        }
        guard listing.contains(CodePointKey(string: name)) else {
            throw notFound(
                "file not found: \(target) (no \(quoteFromFile(name)) in its directory: names are spelled as the directory lists them)"
            )
        }
        var seen = stat()
        guard fstatat(fd, name, &seen, AT_SYMLINK_NOFOLLOW) == 0 else {
            throw notFound("file not found: \(target) (\(files.show(path)): \(systemError()))")
        }
        let link = notFound(
            "\(files.show(path)) is a symbolic link: a relative import follows no link, and nothing behind it is read")
        switch seen.st_mode & S_IFMT {
        case S_IFLNK: throw link
        case S_IFDIR: break
        default:
            guard i == names.count - 1 else {
                throw notFound("file not found: \(target) (\(files.show(path)) is not a directory)")
            }
        }
        if i == names.count - 1 {
            try arrived(path, fd, seen)
            return path
        }
        let next = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if next < 0 {
            let code = errno
            // Swapped for a link since fstatat: O_NOFOLLOW refused it.
            if code == ELOOP || code == ENOTDIR { throw link }
            // A directory that can be entered and not read: it lists nothing.
            guard code == EACCES else {
                throw notFound("file not found: \(target) (\(files.show(path)): \(systemError()))")
            }
        }
        close(fd)
        fd = next
        at = path
    }
    return at
}

/// Checks that the file at `path` (reached by a relative import, inside the
/// root) is in no package's directory (spec §13.3, "Imports"): the
/// directories from its own up to the root, the root included, each a
/// package's when it lists `package.haus` (`package-path`). One that can't be
/// listed can't show whether it is a package's: the import fails
/// (`import-not-found`), and never passes as one outside a package.
func checkOutsidePackages(_ path: String, files: SchemaFiles) throws(HausError) {
    for dir in ancestors(of: FilePath.dir(path)).prefix(while: { FilePath.isInside($0, files.root) }) {
        guard let names = try files.listing(dir) else {
            throw notFound(
                "whether \(files.show(dir)) is a package's directory can't be checked (it can't be listed); \(files.show(path)) is not read"
            )
        }
        if names.contains(CodePointKey(string: PackageFile.manifest)) {
            throw HausError(
                .packagePath,
                "the file is in the package directory \(files.show(dir)): import the package by its name")
        }
    }
}

/// Whether the file at `path` is a package's schema.haus: next to a package.haus.
func isPackageSchema(_ path: String, files: SchemaFiles) throws(HausError) -> Bool {
    guard FilePath.base(path) == PackageFile.schema else { return false }
    return try files.hasManifest(FilePath.dir(path))
}

/// The package whose schema.haus is the file at `path` (a real path), if it
/// is one, with its manifest checked.
func packageOfFile(_ path: String, files: SchemaFiles) throws(HausError) -> FoundPackage? {
    guard try isPackageSchema(path, files: files) else { return nil }
    let dir = FilePath.dir(path)
    let (m, text) = try files.manifest(dir)
    return FoundPackage(manifest: m, dir: dir, manifestText: text)
}

/// `dir` and the directories above it, nearest first.
func ancestors(of dir: String) -> some Sequence<String> {
    sequence(first: dir) { d in
        let parent = FilePath.dir(d)
        return parent == d ? nil : parent
    }
}

// ── errors ──────────────────────────────────────────────────────

func notFound(_ message: String) -> HausError { HausError(.importNotFound, message) }
