import Foundation
import Testing

@testable import Haus

/// The package suite (test-suite/packages, spec §13.3): each case is a file
/// tree, written into a temporary directory, a schema file loaded from it
/// with packages given explicitly, and the result. See test-suite/README.md,
/// "Package suite". No implementation searches for packages (packages.md
/// §2): every case is of the `core` ecosystem, and this binding runs them all.
struct PackageSuiteTests {
    struct Case: CustomTestStringConvertible, Sendable {
        let fields: HausRecord
        var testDescription: String { string("name") }

        func string(_ key: String) -> String {
            if case .string(let s)? = fields[key] { return s }
            return ""
        }

        /// The tags of its file entries.
        var entries: [String] {
            guard case .array(let files)? = fields["files"] else { return [] }
            return files.compactMap { if case .variant(let tag, _) = $0 { tag.name } else { nil } }
        }

        /// The packages and folders its mode gives, relative to the tree.
        var given: (packages: [String], folders: [String]) {
            guard case .variant(_, let args)? = fields["mode"] else { return ([], []) }
            return (args.first?["packages"].map(strings) ?? [], args.first?["folders"].map(strings) ?? [])
        }
    }

    static let cases: [Case] = {
        let values = (try? parseAll(bytes: read(suite.appendingPathComponent("packages/cases.haus")))) ?? []
        return values.map { v in
            guard case .variant("Case", let args) = v, case .record(let r) = args.first else {
                fatalError("every entry is Case { … }: \(v)")
            }
            return Case(fields: r)
        }
    }()

    /// Why this binding skips a case, or nil if it runs it.
    static func skipped(_ c: Case) -> String? {
        if c.string("ecosystem") != "core" { return "ecosystem \(c.string("ecosystem"))" }
        #if os(Windows)
            if c.string("os") == "unix" { return "Unix only" }
        #endif
        if c.entries.contains("Mode") && getuid() == 0 { return "permissions don't stop root" }
        return nil
    }

    static let core = cases.filter { skipped($0) == nil }

    @Test func everyCase() {
        // At least the cases there were when this was written: more may be added, and an empty suite fails.
        #expect(Self.cases.count >= 104)
        #expect(Self.cases.allSatisfy { $0.string("ecosystem") == "core" })
        let reasons = Dictionary(grouping: Self.cases.compactMap(Self.skipped), by: { $0 }).mapValues(\.count)
        print("package suite: \(Self.core.count) cases run, skipped: \(reasons)")
    }

    @Test(arguments: core)
    func run(_ c: Case) throws {
        try Self.check(c, tree: false)
    }

    /// The core cases with packages given, as a file tree given in code (a
    /// `Bundle` over the temporary directory, spec §13.3), behave as the
    /// same directories on disk. A tree follows no links: cases with links
    /// are left out.
    static let treeCases = core.filter { c in
        let (packages, folders) = c.given
        return !(packages.isEmpty && folders.isEmpty) && !c.entries.contains("Link")
    }

    @Test func treeCaseCount() {
        print("package suite as a tree: \(Self.treeCases.count) cases run")
        #expect(Self.treeCases.count > 30)
    }

    @Test(arguments: treeCases)
    func runAsTree(_ c: Case) throws {
        try Self.check(c, tree: true)
    }

    static func check(_ c: Case, tree: Bool) throws {
        let root = try TemporaryTree()
        defer { root.remove() }
        try root.write(c.fields["files"])
        let path = root.path
        let load = { @Sendable () throws(HausError) in try Self.load(path, c, tree: tree) }
        guard let outcome = Self.withTimeout(seconds: 10, load) else {
            Issue.record("timed out: the resolver blocked (a FIFO opened blocking?)")
            return
        }
        guard case .variant(let tag, let args) = c.fields["expect"], case .record(let want) = args.first else {
            Issue.record("a case without expect")
            return
        }
        switch (tag, outcome) {
        case ("Ok", .success(let loaded)):
            #expect(loaded.reached == strings(want["packages"]))
            // The types' ids (spec §13.3, "Identity"): Id(name, id), exactly, the same in every binding.
            if case .array(let ids)? = want["ids"] {
                for id in ids {
                    guard case .variant("Id", let args) = id, args.count == 2, case .string(let name) = args[0],
                        case .string(let exact) = args[1]
                    else {
                        Issue.record("not an id: \(id)")
                        continue
                    }
                    #expect(loaded.ids[name] == exact, "\(name): \(loaded.ids[name] ?? "(none)")")
                }
            }
        case ("Ok", .failure(let error)):
            Issue.record("failed: \(error)")
        case (_, .success(let loaded)):
            Issue.record("loaded (reaching \(loaded.reached)), expected \(String(describing: want["code"]))")
        case (_, .failure(let error)):
            let message = error.description.replacingOccurrences(of: "\\", with: "/")
            #expect(.string(error.code.rawValue) == want["code"], "\(message)")
            for m in strings(want["mentions"]) { #expect(message.contains(m), "doesn't mention \(m): \(message)") }
            for h in strings(want["hides"]) { #expect(!message.contains(h), "shows \(h): \(message)") }
            // Messages show paths relative to the root, never absolute ones (spec §13.3).
            for absolute in [root.path, realPath(root.path) ?? root.path] {
                #expect(!message.contains(absolute), "shows an absolute path: \(message)")
            }
        }
    }

    /// Runs `body` on a thread of its own, and gives up after `seconds`: a
    /// resolver that opens a FIFO blocking would hang (the thread is left).
    static func withTimeout(seconds: Int, _ body: @escaping @Sendable () throws(HausError) -> Loaded)
        -> Result<Loaded, HausError>?
    {
        final class Box: @unchecked Sendable {
            var result: Result<Loaded, HausError>?
        }
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        Thread {
            box.result = Result(catching: body)
            done.signal()
        }.start()
        return done.wait(timeout: .now() + .seconds(seconds)) == .timedOut ? nil : box.result
    }

    /// Reads the packages the case gives, as this binding reads them, then
    /// compiles its root with them and the built-in official packages: the
    /// packages reached, as `name@version`, sorted.
    static func load(_ root: String, _ c: Case, tree: Bool) throws(HausError) -> Loaded {
        let (given, folders) = c.given
        var packages: [HausPackage] = []
        if tree {
            let bundle = Bundle(path: root)!
            for p in given { packages.append(try HausPackage.read(p, in: bundle)) }
            for f in folders { packages += try HausPackage.read(folder: f, in: bundle) }
        } else {
            for p in given { packages.append(try HausPackage.read(root + "/" + p)) }
            for f in folders { packages += try HausPackage.read(folder: root + "/" + f) }
        }
        let rootDir = c.fields["rootDir"] == nil ? nil : root + "/" + c.string("rootDir")
        let sources = try HausSources.read(root + "/" + c.string("root"), root: rootDir).with(packages: packages)
        let schema = try HausSchema.compile(sources)
        var ids: [String: String] = [:]
        for d in schema.definitions + schema.imported { ids[d.name] = d.id }
        return Loaded(reached: schema.packages.map { "\($0.name)@\($0.version)" }.sorted(), ids: ids)
    }

    /// What a case's compile gave: the packages reached, as `name@version`, and each type's id by its name.
    struct Loaded: Sendable {
        let reached: [String]
        let ids: [String: String]
    }
}

/// The compile suite of the package layer (test-suite/packages/rules.haus,
/// spec/packages.md §3, §4, §6): rules in a package's schema.haus, the
/// built-in official packages, and the manifest's `rules` field of draft
/// 0.2, which is `package-manifest`.
struct PackageRulesSuiteTests {
    static let cases: [PackageSuiteTests.Case] = {
        let values = (try? parseAll(bytes: read(suite.appendingPathComponent("packages/rules.haus")))) ?? []
        return values.map { v in
            guard case .variant("Case", let args) = v, case .record(let r) = args.first else {
                fatalError("every entry is Case { … }: \(v)")
            }
            return PackageSuiteTests.Case(fields: r)
        }
    }()

    @Test func everyCase() { #expect(Self.cases.count >= 20) }

    @Test(arguments: cases.filter { PackageSuiteTests.skipped($0) == nil })
    func run(_ c: PackageSuiteTests.Case) throws {
        try PackageSuiteTests.check(c, tree: false)
    }
}

/// The strings of an array value.
func strings(_ v: HausValue?) -> [String] {
    guard case .array(let items)? = v else { return [] }
    return items.compactMap { if case .string(let s) = $0 { s } else { nil } }
}

/// A directory of its own under the temporary directory, removed by `remove`.
struct TemporaryTree {
    let path: String

    init() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("haus-packages-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        path = url.path
    }

    /// Removes the tree, after giving the owner back the permissions `Mode`
    /// entries took (`chmod -R u+rwx`).
    func remove() {
        if let all = FileManager.default.enumerator(atPath: path) {
            chmod(path, 0o755)
            for case let name as String in all where fileType(path + "/" + name) == .typeDirectory {
                chmod(path + "/" + name, 0o755)
            }
        }
        try? FileManager.default.removeItem(atPath: path)
    }

    func file(_ relative: String, _ text: String) throws {
        let url = URL(fileURLWithPath: path + "/" + relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    /// Writes a case's files (test-suite/README.md, "Package suite"): links
    /// once their targets exist, permissions last.
    func write(_ files: HausValue?) throws {
        guard case .array(let entries)? = files else { return }
        let tag = { (v: HausValue) in if case .variant(let t, _) = v { t.name } else { "" } }
        let later = ["Link", "Mode"]
        for entry in entries.filter({ !later.contains(tag($0)) }) { try create(entry) }
        for step in later { for entry in entries.filter({ tag($0) == step }) { try create(entry) } }
    }

    func create(_ entry: HausValue) throws {
        guard case .variant(let tag, let args) = entry else { return }
        let at = { (i: Int) in if case .string(let s) = args[i] { s } else { "" } }
        switch tag {
        case "File":
            try file(at(0), at(1))
        case "Package":
            try file(at(0) + "/package.haus", "{ name: \(jsonString(at(1))), version: \(jsonString(at(2))) }")
            try file(at(0) + "/schema.haus", at(3))
        case "Npm":
            guard case .record(let r) = args[1] else { return }
            let members = r.fields.compactMap { key, value -> String? in
                switch value {
                case .string(let s): "\(jsonString(key)):\(jsonString(s))"
                case .array:
                    "\(jsonString(key)):{" + strings(value).map { "\(jsonString($0)):\"*\"" }.joined(separator: ",")
                        + "}"
                default: nil
                }
            }
            try file(at(0) + "/package.json", "{" + members.joined(separator: ",") + "}")
        case "Link":
            let link = URL(fileURLWithPath: path + "/" + at(0))
            try FileManager.default.createDirectory(
                at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: at(1))
        case "Fifo":
            let fifo = URL(fileURLWithPath: path + "/" + at(0))
            try FileManager.default.createDirectory(
                at: fifo.deletingLastPathComponent(), withIntermediateDirectories: true)
            #expect(mkfifo(fifo.path, 0o644) == 0, "mkfifo \(at(0))")
        case "Large":
            guard case .number(let n) = args[1], let bytes = Int(n.description) else { return }
            try file(at(0), String(repeating: " ", count: bytes))
        case "Mode":
            #expect(chmod(path + "/" + at(0), mode_t(at(1), radix: 8)!) == 0, "chmod \(at(1)) \(at(0))")
        default:
            Issue.record("unknown file entry \(tag)")
        }
    }
}

/// Loading the examples' schemas from their files.
struct SchemaFileTests {
    static let examples = repository.appendingPathComponent("examples").path

    /// Reads the schema file at `path` and compiles it with `packages`.
    static func compile(_ path: String, _ packages: [HausPackage] = [], root: String? = nil) throws(HausError)
        -> HausSchema
    {
        try HausSchema.compile(HausSources.read(path, root: root).with(packages: packages))
    }

    /// The official packages are built in; copies given in a folder, byte
    /// for byte the same, are the same packages.
    @Test func orderWithExplicitPackages() throws {
        let packages = try HausPackage.read(folder: repository.appendingPathComponent("extensions").path)
        let schema = try Self.compile(Self.examples + "/order.schema.haus", packages)
        #expect(schema.packages.map(\.name) == ["@haus-fmt/geo", "@haus-fmt/money"])
        #expect(schema.packages.allSatisfy { $0.directory == nil })
        #expect(schema.imported.map(\.name) == ["LatLng", "Money"])
        #expect(schema.imported.first { $0.name == "Money" }?.id == "@haus-fmt/money@1#Money")
        #expect(schema.definitions.first { $0.name == "Root" }?.id == "./order#Root")
        let order = try schema.type("Root")
        let value = try parse(
            #"""
            { id: 7, customer: UserId("u-1"), placed: Date("2026-11-13"), total: Money(19.90, EUR),
              deliverTo: LatLng(52.52, 13.405), status: Shipped { tracking: "DE-4711" } }
            """#)
        #expect(try order.decode(value) == value)
        let money = try HausValue.tag("Money", .number(HausNumber("1.5")), .tag("EUR"))
        #expect(try schema.type("Money").decode(money) == money)
    }

    @Test func orderWithoutPackages() throws {
        let schema = try Self.compile(Self.examples + "/order.schema.haus")
        #expect(schema.packages.map { "\($0.name)@\($0.version)" } == ["@haus-fmt/geo@1.0.2", "@haus-fmt/money@1.0.2"])
        let other = thrown(HausError.self) {
            try HausSchema(parsing: "import @acme/x (X)\ntype Root = X")
        }
        #expect(other?.code == .importNotFound)
        #expect(other?.position?.line == 1)
    }

    @Test func thread() throws {
        let schema = try Self.compile(Self.examples + "/thread.schema.haus")
        #expect(!schema.definitions.isEmpty)
        #expect(schema.packages.isEmpty)
    }

    @Test func missingFile() {
        let error = thrown(HausError.self) { try HausSources.read(Self.examples + "/nope.schema.haus") }
        #expect(error?.code == .importNotFound)
    }

    /// Errors inside an imported file are reported at the import, with their place in that file.
    @Test func errorsInImportedFiles() throws {
        let root = try TemporaryTree()
        defer { root.remove() }
        try root.file("app.schema.haus", "// app\nimport ./common (Address)\ntype Root = { home: Address }")
        try root.file("common.schema.haus", "type Address = { city: Strin }")
        let error = thrown(HausError.self) { try Self.compile(root.path + "/app.schema.haus") }
        #expect(error?.code == .unknownType)
        #expect(error?.position == SourcePosition(line: 2, column: 1))
        #expect(error?.message.hasPrefix("./common (1:24): ") == true)
        try root.file("common.schema.haus", "type Address = { city: String }")
        let schema = try Self.compile(root.path + "/app.schema.haus")
        #expect(schema.imported.map(\.id) == ["./common#Address"])
        let graz = try HausValue.record(["home": .record(["city": "Graz"])])
        #expect(try schema.type("Root").decode(graz) == graz)
        let text = thrown(HausError.self) {
            try HausSchema(parsing: "import ./common (Address)\ntype Root = { home: Address }")
        }
        #expect(text?.code == .importUnavailable)
    }

    /// Messages show paths relative to the build's root, `../vendor/…` for a
    /// package outside it, never absolute ones (spec §13.3).
    @Test func relativeMessages() throws {
        let root = try TemporaryTree()
        defer { root.remove() }
        try root.file("app/a.schema.haus", "import @acme/x@1 (X)\ntype Root = { x: X }")
        try root.file("vendor/x/package.haus", #"{ name: "@acme/x", version: "1.0.0" }"#)
        try root.file("vendor/x/schema.haus", "type X = { a: Strin }")
        try root.file("vendor/x/package.json", String(repeating: " ", count: SchemaFileLimits.maxFile + 1))
        let error = thrown(HausError.self) {
            try Self.compile(root.path + "/app/a.schema.haus", [HausPackage.read(root.path + "/vendor/x")])
        }
        #expect(error?.code == .unknownType)
        try root.file("vendor/x/schema.haus", "import ./y (Y)\ntype X = Int")
        let again = thrown(HausError.self) {
            try Self.compile(root.path + "/app/a.schema.haus", [HausPackage.read(root.path + "/vendor/x")])
        }
        #expect(again?.code == .packagePath)
        try root.file("vendor/x/schema.haus", "type X = Int")
        try root.file("vendor/x/package.json", #"{ "version": "1.0.1" }"#)
        let version = thrown(HausError.self) {
            try Self.compile(root.path + "/app/a.schema.haus", [HausPackage.read(root.path + "/vendor/x")])
        }
        #expect(version?.code == .packageVersion)
        // Read before any build: the path is from the directory it is given in.
        #expect(version?.message.contains("(x)") == true, "\(version!)")
        try root.file("app/b.schema.haus", "import ./missing (M)\ntype B = M")
        let missing = thrown(HausError.self) { try Self.compile(root.path + "/app/b.schema.haus") }
        #expect(missing?.message.contains("file not found: missing.schema.haus") == true, "\(missing!)")
        for e in [error, again, version, missing] {
            #expect(e?.description.contains(realPath(root.path)!) == false, "\(e!)")
            #expect(e?.description.contains(root.path) == false, "\(e!)")
        }
    }

    /// A relative import follows no link, even one to a file inside the root
    /// (spec §13.3, "Resolution"): the message says that the name is a link,
    /// not where it points.
    @Test func relativeImportsFollowNoLink() throws {
        let root = try TemporaryTree()
        defer { root.remove() }
        try root.file("app/a.schema.haus", "import ./lib/x (X)\ntype Root = { x: X }")
        try root.file("app/@acme/x@1.schema.haus", "type X = Int")
        try FileManager.default.createDirectory(atPath: root.path + "/app/lib", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: root.path + "/app/lib/x.schema.haus", withDestinationPath: "../@acme/x@1.schema.haus")
        let error = thrown(HausError.self) { try Self.compile(root.path + "/app/a.schema.haus") }
        #expect(error?.code == .importNotFound)
        #expect(error?.message.contains("lib/x.schema.haus is a symbolic link") == true, "\(error!)")
        #expect(error?.message.contains("@acme") == false, "\(error!)")
    }

    /// The walk down a relative import is made on handles (spec §13.3,
    /// packages.files.walk-by-handle): a directory on the path that is a
    /// link is never followed, and a deep path is read.
    @Test func relativeImportsWalkByHandle() throws {
        let root = try TemporaryTree()
        defer { root.remove() }
        try root.file("app/a.schema.haus", "import ./sub/deep/x (X)\ntype Root = { x: X }")
        try root.file("app/sub/deep/x.schema.haus", "type X = Int")
        #expect(throws: Never.self) { try Self.compile(root.path + "/app/a.schema.haus") }
        try root.file("outside/deep/x.schema.haus", "type X = String")
        try FileManager.default.moveItem(atPath: root.path + "/app/sub", toPath: root.path + "/app/old")
        try FileManager.default.createSymbolicLink(
            atPath: root.path + "/app/sub", withDestinationPath: root.path + "/outside")
        let error = thrown(HausError.self) { try Self.compile(root.path + "/app/a.schema.haus") }
        #expect(error?.code == .importNotFound && error?.message.contains("symbolic link") == true, "\(error!)")
    }

    /// Reading stops at the limit of files (spec §13.3,
    /// packages.limits.schema-files): the import of one file more is
    /// `too-many-files`, and that file and those after it aren't opened. The
    /// entry file counts, and a file imported again doesn't.
    @Test func filesPastTheLimitAreNotRead() throws {
        let root = try TemporaryTree()
        defer { root.remove() }
        let last = SchemaFileLimits.maxFiles - 1  // beside the entry file
        for i in 1...(last + 1) { try root.file("f\(i).schema.haus", "type T\(i) = Int") }
        // Opened, a file over its size limit would be `file-too-large`, and a directory `import-not-found`.
        try root.file("f\(last + 2).schema.haus", String(repeating: " ", count: SchemaFileLimits.maxFile + 1))
        try FileManager.default.createDirectory(
            atPath: root.path + "/f\(last + 3).schema.haus", withIntermediateDirectories: true)
        let imports = { (files: [Int]) in files.map { "import ./f\($0) (T\($0))\n" }.joined() + "type Root = Int" }
        try root.file("fits.schema.haus", imports(Array(1...last)))
        #expect(throws: Never.self) { try Self.compile(root.path + "/fits.schema.haus") }
        for extra in 1...3 {
            try root.file("over.schema.haus", imports(Array(1...last) + [last + extra] + [last + 1]))
            let error = thrown(HausError.self) { try Self.compile(root.path + "/over.schema.haus") }
            #expect(error?.code == .tooManyFiles, "\(String(describing: error))")
            #expect(error?.position?.line == last + 1)
            let read = try HausSources.read(root.path + "/over.schema.haus").relative
            #expect(read.count == last + 1)
            #expect(read.values.filter { if case .success = $0 { true } else { false } }.count == last)
        }
        // A name twice is a mistake before the limit, as in a compile that reads file by file.
        try root.file("twice.schema.haus", "import ./f1 (T1)\n" + imports(Array(1...(last + 1))))
        let twice = thrown(HausError.self) { try Self.compile(root.path + "/twice.schema.haus") }
        #expect(twice?.code == .duplicateImport)
        // In a chain, where the imports of each file come before the next import of the file above it.
        for i in 1...last { try root.file("f\(i).schema.haus", "import ./f\(i + 1) (T\(i + 1))\ntype T\(i) = Int") }
        try root.file("chain.schema.haus", "import ./f1 (T1)\nimport ./f\(last + 2) (X)\ntype Root = Int")
        // A compile recurses once per file of a chain, which a debug build needs a big stack for.
        let entry = root.path + "/chain.schema.haus"
        let chain = thrown(HausError.self) {
            try onStack(kibibytes: 64 << 10) { () throws in _ = try Self.compile(entry) }
        }
        #expect(chain?.code == .tooManyFiles)
        #expect(chain?.position?.line == 1)
    }

    /// At the limit of files a file read already is still found, and a
    /// standard module, built in, is no file.
    @Test func standardModulesAreNoFiles() throws {
        let root = try TemporaryTree()
        defer { root.remove() }
        let last = SchemaFileLimits.maxFiles - 1  // beside the entry file
        for i in 1...last { try root.file("f\(i).schema.haus", "type T\(i) = Int\ntype U\(i) = Int") }
        let imports = (1...last).map { "import ./f\($0) (T\($0))\n" }.joined()
        let uuid = "import std/uuid (Uuid)\n"
        for text in [uuid + imports, imports + uuid] {
            try root.file("a.schema.haus", text + "import ./f1 (U1)\ntype Root = Uuid")
            #expect(throws: Never.self) { try Self.compile(root.path + "/a.schema.haus") }
        }
    }

    /// `text` with a comment after it, `size` bytes together.
    private static func padded(_ text: String, _ size: Int) -> String {
        text + "\n//" + String(repeating: "x", count: size - text.utf8.count - 3)
    }

    private static func manifest(_ i: Int) -> String { #"{ name: "@acme/p\#(i)", version: "1.0.0" }"# }

    /// The texts of a build have at most ``SchemaFileLimits/maxTexts`` bytes
    /// together (spec §13.3, packages.limits.total-bytes), read or given, and
    /// reading stops there.
    @Test func theTextsOfABuildAreCountedTogether() throws {
        let root = try TemporaryTree()
        defer { root.remove() }
        let n = SchemaFileLimits.maxTexts / SchemaFileLimits.maxFile - 1  // and the entry file and the last one
        for i in 1...n { try root.file("f\(i).schema.haus", Self.padded("type T\(i) = Int", SchemaFileLimits.maxFile)) }
        try FileManager.default.createDirectory(
            atPath: root.path + "/dir.schema.haus", withIntermediateDirectories: false)
        let imports = (1...n).map { "import ./f\($0) (T\($0))\n" }.joined() + "import ./last (L)\n"
        let entry = imports + "import std/uuid (Uuid)\ntype Root = L"
        try root.file("a.schema.haus", entry)
        let last = SchemaFileLimits.maxFile - entry.utf8.count
        try root.file("last.schema.haus", Self.padded("type L = Int", last))
        #expect(throws: Never.self) { try Self.compile(root.path + "/a.schema.haus") }
        // Packages count too, imported or not, each once.
        let small = try HausPackage(manifest: Self.manifest(0), schema: "type T = Int")
        let sources = try HausSources.read(root.path + "/a.schema.haus")
        let given = thrown(HausError.self) { try HausSchema.compile(sources.with(package: small)) }
        #expect(given?.code == .tooManyFiles)

        // One byte over: at the import of that file, which isn't read; the one after it is never reached.
        try root.file("last.schema.haus", Self.padded("type L = Int", last + 1))
        try root.file("b.schema.haus", imports + "import ./dir (D)\ntype Root = L     /**/")
        let error = thrown(HausError.self) { try Self.compile(root.path + "/a.schema.haus") }
        #expect(error?.code == .tooManyFiles && error?.position?.line == n + 1, "\(String(describing: error))")
        let read = try HausSources.read(root.path + "/b.schema.haus").relative
        #expect(read.count == n + 1)
        // Over its own limit too, it is too large itself.
        try root.file("last.schema.haus", Self.padded("type L = Int", SchemaFileLimits.maxFile + 1))
        #expect(thrown(HausError.self) { try Self.compile(root.path + "/a.schema.haus") }?.code == .fileTooLarge)

        // Packages given as values.
        let packages = try (0...n).map {
            try HausPackage(manifest: Self.manifest($0), schema: Self.padded("type T = Int", SchemaFileLimits.maxFile))
        }
        let text = HausSources(text: "type A = Int")
        let twice = Array(packages[1...]) + [packages[1], packages[2].with(dependencies: [packages[3]])]
        #expect(throws: Never.self) { try HausSchema.compile(text.with(packages: twice)) }
        #expect(
            thrown(HausError.self) { try HausSchema.compile(text.with(packages: packages)) }?.code == .tooManyFiles)
    }

    /// The packages of a folder count together: over the limit reading ends,
    /// and no package is skipped for it.
    @Test func thePackagesOfAFolderAreCountedTogether() throws {
        let root = try TemporaryTree()
        defer { root.remove() }
        let n = SchemaFileLimits.maxTexts / SchemaFileLimits.maxFile
        for i in 1..<n {
            try root.file("s/p\(i)/package.haus", Self.manifest(i))
            try root.file("s/p\(i)/schema.haus", Self.padded("type T = Int", SchemaFileLimits.maxFile))
        }
        let within = try HausPackage.read(folder: root.path + "/s")
        #expect(within.count == n - 1 && within.allSatisfy { $0.skipped == nil })
        try root.file("s/q/package.haus", Self.manifest(n))
        try root.file("s/q/package.json", #"{ "version": "1.0.0" }"#)
        try root.file("s/q/schema.haus", Self.padded("type T = Int", SchemaFileLimits.maxFile))
        #expect(thrown(HausError.self) { try HausPackage.read(folder: root.path + "/s") }?.code == .tooManyFiles)
        let tree = URL(fileURLWithPath: realPath(root.path)!)
        #expect(thrown(HausError.self) { try HausPackage.read(folder: "s", in: tree) }?.code == .tooManyFiles)

        // With small limits: each file of a package counts, and one more byte is too many.
        let files = [
            "package.haus": Self.manifest(7), "package.json": #"{ "version": "1.0.0" }"#,
            "schema.haus": "type T = Int",
        ]
        for (name, text) in files { try root.file("t/p/\(name)", text) }
        let size = files.values.reduce(0) { $0 + $1.utf8.count }
        let dir = realPath(root.path + "/t")!
        for (texts, entries, fits) in [(size, 3, true), (size - 1, 3, false), (size, 2, false), (10, 3, false)] {
            let files = SchemaFiles(root: dir, left: BuildBudget(texts: texts, entries: entries))
            let read = Result { () throws(HausError) in
                try HausPackage.readPackages(["p"], in: dir, tree: nil, files: files)
            }
            switch read {
            case .success(let packages): #expect(fits && packages.first?.name == "@acme/p7")
            case .failure(let error): #expect(!fits && error.code == .tooManyFiles)
            }
            #expect(files.left.texts >= 0 && files.left.entries >= 0)
        }
    }

    /// The entries of the directories listed are limited together (spec
    /// §13.3, packages.limits.directory-entries): listing stops at the one
    /// over the limit.
    @Test func theEntriesListedAreCountedTogether() throws {
        let root = try TemporaryTree()
        defer { root.remove() }
        for i in 1...30 { try root.file("sub/\(i)", "") }
        try root.file("sub/x.schema.haus", "type X = Int")
        let path = realPath(root.path)!
        // One in the root, 31 in `sub`.
        for (entries, code) in [(32, nil), (31, HausError.Code.tooManyFiles), (0, .tooManyFiles)] {
            let files = SchemaFiles(root: path, left: BuildBudget(entries: entries))
            let result = Result { () throws(HausError) in
                try openRelative("./sub/x", from: path + "/a.schema.haus", fromPackage: false, files: files)
            }
            if case .failure(let error) = result { #expect(error.code == code) } else { #expect(code == nil) }
        }
    }

    /// The checks before a file is opened come before the limit of files
    /// (spec §13.3, packages.relative.check-order): it is in a package's directory, a link, or not there.
    @Test func theLimitComesAfterTheChecksOfTheName() throws {
        let root = try TemporaryTree()
        defer { root.remove() }
        let last = SchemaFileLimits.maxFiles - 1
        for i in 1...last { try root.file("f\(i).schema.haus", "type T\(i) = Int") }
        try root.file("pkg/package.haus", #"{ name: "@acme/x", version: "1.0.0" }"#)
        try root.file("pkg/x.schema.haus", "type X = Int")
        try FileManager.default.createSymbolicLink(
            atPath: root.path + "/link.schema.haus", withDestinationPath: "f1.schema.haus")
        for (module, code) in [
            ("./pkg/x", HausError.Code.packagePath), ("./link", .importNotFound), ("./none", .importNotFound),
            ("../x", .importOutsideRoot),
        ] {
            let full = (1...last).map { "import ./f\($0) (T\($0))\n" }.joined() + "import \(module) (X)\ntype Root = X"
            try root.file("a.schema.haus", full)
            let error = thrown(HausError.self) { try Self.compile(root.path + "/a.schema.haus") }
            #expect(error?.code == code, "\(module)")
        }
    }

    /// Files are told apart by their paths code point by code point (spec
    /// §13.3), where Swift's `==` calls the two spellings of `é` equal.
    @Test func pathsCompareByCodePoint() throws {
        let root = try TemporaryTree()
        defer { root.remove() }
        let (nfc, nfd) = ("caf\u{E9}", "cafe\u{301}")
        for (dir, name) in [(nfc, "@acme/c"), (nfd, "@acme/d")] {
            try root.file("\(dir)/package.haus", #"{ name: "\#(name)", version: "1.0.0" }"#)
            try root.file("\(dir)/schema.haus", "type T = Int")
        }
        let packages = try HausPackage.read(folder: root.path)
        // Two directories where the file system keeps both (Linux), one where it doesn't (macOS).
        #expect(packages.map(\.name).sorted() == (packages.count == 2 ? ["@acme/c", "@acme/d"] : ["@acme/d"]))
        // What was read by one spelling isn't what the other gives.
        let files = SchemaFiles(root: root.path)
        try root.file("\(nfc).schema.haus", "1")
        guard case .bytes(let first) = try files.read(root.path + "/\(nfc).schema.haus", .schema) else {
            Issue.record("not read"); return
        }
        try root.file("\(nfd).schema.haus", "2")
        guard case .bytes(let second) = try files.read(root.path + "/\(nfd).schema.haus", .schema) else {
            Issue.record("not read"); return
        }
        #expect(first == Array("1".utf8) && second == Array("2".utf8))
        #expect(importKey("/\(nfc)/a.schema.haus", "./x") != importKey("/\(nfd)/a.schema.haus", "./x"))
        #expect(importKey("/d/a.schema.haus", "./x") == importKey("/d/b.schema.haus", "./x"))
    }

    /// A directory is listed once for a build, by the walk of an import and by
    /// the look for a package alike, whatever number of imports name files in it.
    @Test func aDirectoryIsListedOnce() throws {
        let root = try TemporaryTree()
        defer { root.remove() }
        try root.file("d/x.schema.haus", "type X = Int")
        let files = SchemaFiles(root: root.path)
        let before = try #require(try files.listing(root.path + "/d"))
        try root.file("d/y.schema.haus", "type Y = Int")
        let after = try files.listing(root.path + "/d")
        #expect(after == before && after?.contains(CodePointKey(string: "y.schema.haus")) == false)
        let error = thrown(HausError.self) {
            try openRelative("./y", from: root.path + "/d/a.schema.haus", fromPackage: false, files: files)
        }
        #expect(error?.code == .importNotFound)
        // Another directory put in its place is another one, and is listed.
        try FileManager.default.moveItem(atPath: root.path + "/d", toPath: root.path + "/old")
        try root.file("d/z.schema.haus", "type Z = Int")
        let replaced = try files.lists(root.path + "/d", "z.schema.haus")
        #expect(replaced)
    }

    /// Bundles that share dependencies (diamonds) are walked once each
    /// (security round 2, R2-7): 40 levels of two bundles over the level
    /// below compile at once, not in 2⁴⁰ steps.
    @Test func bundleDiamonds() throws {
        var level = [try HausPackage(manifest: #"{ name: "@acme/base", version: "1.0.0" }"#, schema: "type B = Int")]
        for i in 0..<40 {
            let a = try HausPackage(manifest: #"{ name: "@acme/a\#(i)", version: "1.0.0" }"#, schema: "type A = Int")
            let b = try HausPackage(manifest: #"{ name: "@acme/b\#(i)", version: "1.0.0" }"#, schema: "type A = Int")
            level = [a.with(dependencies: level), b.with(dependencies: level)]
        }
        let schema = try HausSchema.compile(
            HausSources(text: "import @acme/base@1 (B)\ntype Root = B").with(packages: level))
        #expect(schema.packages.map(\.name) == ["@acme/base"])
    }

    /// A file's id is `./` and its path from the root, never of the form of a
    /// package's id (spec §13.3): an entry file named `@acme@1` has no id, as
    /// `@` is in no path name (packages.identity.entry-names); one not named
    /// `*.schema.haus` keeps its whole name; a schema from text is `./schema`.
    @Test func fileIdsAreNotPackageIds() throws {
        let root = try TemporaryTree()
        defer { root.remove() }
        try root.file("app/@acme@1.schema.haus", "type Root = Int")
        let error = thrown(HausError.self) { try Self.compile(root.path + "/app/@acme@1.schema.haus") }
        #expect(error?.code == .importNotFound && error?.message.contains("@acme@1") == true)
        try root.file("app/app.haus", "import ./billing/order (Order)\ntype Root = Order")
        try root.file("app/billing/order.schema.haus", "type Order = Int")
        let schema = try Self.compile(root.path + "/app/app.haus")
        #expect(schema.definitions.map(\.id) == ["./app.haus#Root"])
        #expect(schema.imported.map(\.id) == ["./billing/order#Order"])
        #expect(try HausSchema(parsing: "type Order = Int").type("Order").id == "./schema#Order")
    }

    /// A relative root option is from the entry file's real directory, not
    /// from the current directory or the path the entry file is given by
    /// (spec §13.3, "The root").
    @Test func relativeRootOption() throws {
        let root = try TemporaryTree()
        defer { root.remove() }
        try root.file("proj/app/a.schema.haus", "import ../shared/s (S)\ntype Root = { s: S }")
        try root.file("proj/shared/s.schema.haus", "type S = Int")
        try FileManager.default.createSymbolicLink(atPath: root.path + "/current", withDestinationPath: "proj/app")
        let entry = root.path + "/current/a.schema.haus"
        for given in ["..", "../../proj"] {
            let schema = try Self.compile(entry, root: given)
            #expect(schema.imported.map(\.id) == ["./shared/s#S"], "\(given)")  // its path from the root
        }
        let narrow = thrown(HausError.self) { try Self.compile(entry, root: ".") }
        #expect(narrow?.code == .importOutsideRoot)
        #expect(narrow?.position?.line == 1)
        let outside = thrown(HausError.self) { try Self.compile(entry, root: "../shared") }
        #expect(outside?.code == .importOutsideRoot)
        #expect(outside?.position == nil)
    }

    /// A package tree follows no links, and its paths stay inside it (spec §13.3).
    @Test func packageTrees() throws {
        let root = try TemporaryTree()
        defer { root.remove() }
        try root.file("tree/money/package.haus", #"{ name: "@acme/money", version: "1.0.0" }"#)
        try root.file("tree/money/schema.haus", "type Money = { cents: Int }")
        try root.file("outside/geo/package.haus", #"{ name: "@acme/geo", version: "1.0.0" }"#)
        try root.file("outside/geo/schema.haus", "type LatLng = { lat: Float }")
        try FileManager.default.createSymbolicLink(
            atPath: root.path + "/tree/geo", withDestinationPath: "../outside/geo")
        try root.file("app.schema.haus", "import @acme/money@1 (Money)\ntype Root = { m: Money }")
        let tree = URL(fileURLWithPath: root.path + "/tree")
        let schema = try Self.compile(root.path + "/app.schema.haus", [HausPackage.read("money", in: tree)])
        #expect(schema.packages.map(\.name) == ["@acme/money"])
        let found = try Self.compile(root.path + "/app.schema.haus", HausPackage.read(folder: ".", in: tree))
        #expect(found.packages.map(\.name) == ["@acme/money"])
        for given in ["geo", "../outside/geo", "/geo"] {
            let error = thrown(HausError.self) { try HausPackage.read(given, in: tree) }
            #expect(error?.code == .packagePath, "\(given)")
        }
        let bundle = try #require(Bundle(path: root.path + "/tree"))
        #expect(throws: Never.self) { try HausPackage.read("money", in: bundle) }
    }

    @Test func manifests() throws {
        let m = try HausManifest(parsing: #"{ name: "@haus-fmt/money", version: "1.2.0", other: 1 }"#.utf8)
        #expect(m.id == "@haus-fmt/money@1")
        for bad in [
            #"{ name: "@Acme/x", version: "1.0.0" }"#, #"{ name: "@acme/x", version: "1.0" }"#,
            #"{ name: "@acme/x", version: "01.0.0" }"#, #"[1]"#, #"{ name: "@acme/node_modules", version: "1.0.0" }"#,
        ] {
            #expect(thrown(HausError.self) { try HausManifest(parsing: bad.utf8) }?.code == .packageManifest)
        }
        #expect(quoteFromFile("a\u{202E}b") == #"a\u{202E}b"#)
        // A path: at most 256 characters as shown (spec §9.2).
        #expect(shown(String(repeating: "x", count: 256)) == String(repeating: "x", count: 256))
        #expect(shown(String(repeating: "x", count: 257)) == String(repeating: "x", count: 255) + "…")
        #expect(
            shown(String(repeating: "x", count: 250) + "\u{202E}/y") == String(repeating: "x", count: 250) + "…")
        #expect(quoteFromFile(String(repeating: "x", count: 50)) == String(repeating: "x", count: 39) + "…")
        // Escaped first, then cut within 40 as shown, never inside an escape (spec §9).
        #expect(quoteFromFile(String(repeating: "x", count: 40)) == String(repeating: "x", count: 40))
        let escapes = String(repeating: "\u{1B}", count: 10)
        #expect(quoteFromFile(escapes) == String(repeating: #"\u{1B}"#, count: 6) + "…")
        #expect(quoteForMessage(escapes) == "\"" + String(repeating: #"\u{1B}"#, count: 6) + "…\"")
        #expect(quoteForMessage("x" + escapes) == "\"x" + String(repeating: #"\u{1B}"#, count: 6) + "…\"")
        #expect(
            quoteForMessage(String(repeating: "\"", count: 20)) == "\"" + String(repeating: #"\""#, count: 20) + "\"")
        #expect(
            quoteForMessage(String(repeating: "\"", count: 21)) == "\"" + String(repeating: #"\""#, count: 19) + "…\"")
        #expect(isSemanticVersion("1.0.0-rc.1+build.5") && !isSemanticVersion("1.0.0-01"))
    }
}
