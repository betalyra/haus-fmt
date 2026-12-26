// A schema file with its imports (spec §13.3): its files read into units,
// the names in scope in each, and what they give together: the types
// (``SchemaGraph``, ``TypeMaker``) and the rules (RuleLoad.swift).
//
// Each file a schema reads is a unit: the root (unit 0), and the files and
// packages it imports, directly or not. Errors inside an imported file are
// reported at the import, with their place in that file.

/// The id of a schema given as text, with no file name (spec §13.3,
/// packages.identity.text-schema): as a file `schema.schema.haus` at the
/// root would have, so its types are `./schema#Root`, `./schema#Order`.
let textSchemaID = "./schema"

/// The prelude's types with parameters, and how many.
let genericTypes: [String: Int] = ["Array": 1, "Map": 1, "Maybe": 1, "Result": 2, "Secret": 1, "Stream": 1]

/// Loads a schema file and its imports.
final class SchemaLoader {
    /// A definition: its file, and its index there.
    struct DefRef: Hashable {
        let unit: Int
        let def: Int
    }

    /// Where a file was first imported: the importing file, the import's
    /// offset there, the module as written.
    struct Origin {
        let unit: Int
        let pos: Int
        let label: String
    }

    /// One schema file: the root, or one it imports.
    final class Unit {
        let text: [UInt8]
        let file: SchemaFile
        /// Its real path; nil for a schema given as text.
        let path: String?
        /// The id of its types (spec §13.3): `@haus-fmt/money@1`, `./billing/common`,
        /// `./schema` for a schema given as text.
        let id: String
        /// Whether it is a package's schema.haus or a standard module, which import no files.
        let isPackage: Bool
        /// Whether it is a standard module (std/uuid), whose types can't be
        /// spread and which costs nothing to load.
        let isStandard: Bool
        let origin: Origin?
        /// Whether its imports are still being resolved.
        var isOpen = true
        /// Its own definitions: what other files can import.
        var own: [String: Int] = [:]
        /// Every named type in scope, its own and imported ones.
        var scope: [String: DefRef] = [:]
        /// The types imported from std/time.
        var std: [String: String] = [:]

        init(
            text: [UInt8], file: SchemaFile, path: String?, id: String, isPackage: Bool, isStandard: Bool = false,
            origin: Origin? = nil
        ) {
            self.text = text
            self.file = file
            self.path = path
            self.id = id
            self.isPackage = isPackage
            self.isStandard = isStandard
            self.origin = origin
            for (d, def) in file.types.enumerated() where own[def.name] == nil { own[def.name] = d }
        }
    }

    /// A package a schema reaches: one per name.
    struct Reached {
        /// Its schema.haus.
        let path: String
        let package: FoundPackage
        let text: [UInt8]
    }

    /// A file whose imports are being resolved, or a copy of a package that
    /// is loaded already, whose imports must reach the same packages.
    private struct Importing {
        /// For a copy: its place, and the import it is resolved for.
        struct Copy {
            let path: String
            let label: String
            let pos: Int
        }

        /// The file; for a copy, the one with the import it is resolved for.
        let unit: Int
        let imports: [ImportDecl]
        var next = 0
        var copy: Copy?
    }

    let options: HausSchema.Options
    let files: SchemaFiles
    private(set) var units: [Unit] = []
    private var byPath: [CodePointKey: Int] = [:]
    private(set) var reached: [String: Reached] = [:]
    /// The files whose imports are being resolved, each imported by the one before.
    private var importing: [Importing] = []
    /// The copies of packages whose imports have been checked.
    private var copies = Set<CodePointKey>()
    /// How many of `units` are standard modules, which are built in.
    private var standardModules = 0
    /// The schema files so far, copies of packages included.
    private var schemaFiles: Int { units.count - standardModules + copies.count }

    /// The files read, and the packages given.
    let sources: HausSources
    /// The packages of this compile, one per name.
    let registry: PackageRegistry

    // What the files give together.
    private(set) var graph: SchemaGraph!
    private(set) var types: SchemaTypes!
    /// The definition of each instance.
    private(set) var definitionOf: [Int32] = []
    private(set) var cost = LoadCost(bytes: 0)
    /// The steps that loading may take, whatever the schema: for tests.
    var allowedSteps: Int?
    /// By file, what its rules cost to check.
    var rules: [FileRules] = []

    /// A loader that reads no file: the files are those of `sources`, and
    /// the packages those of `registry` (spec/packages.md §2).
    init(options: HausSchema.Options, sources: HausSources, registry: PackageRegistry) {
        self.options = options
        self.files = SchemaFiles(root: sources.root)
        self.sources = sources
        self.registry = registry
    }

    // ── errors ──────────────────────────────────────────────────

    /// How many imports the message of an error in an imported file names.
    private static let maxLabels = 8

    /// A mistake at offset `pos` of file `u`, as an error of the root file:
    /// a mistake inside an imported file is reported at the import, with its
    /// place in that file.
    @inline(never)
    func fail(_ u: Int, _ pos: Int, _ code: HausError.Code, _ message: String) -> HausError {
        var labels: [String] = []  // the imports on the way, the last first
        var (unit, at) = (units[u], position(pos, in: units[u].text))
        while let origin = unit.origin {
            labels.append("\(origin.label) (\(at.line):\(at.column))")
            unit = units[origin.unit]
            at = position(origin.pos, in: unit.text)
        }
        labels.reverse()
        if labels.count > Self.maxLabels {
            let half = Self.maxLabels / 2
            labels = labels.prefix(half) + ["…"] + labels.suffix(half)
        }
        return HausError(code, (labels + [message]).joined(separator: ": "), position: at)
    }

    func fail(_ f: LoadFailure) -> HausError { fail(f.unit, f.pos, f.code, f.message) }

    private func position(_ pos: Int, in text: [UInt8]) -> SourcePosition {
        text.withUnsafeBufferPointer { sourcePosition(of: pos, in: $0) }
    }

    // ── loading ─────────────────────────────────────────────────

    /// Loads the root file, at `path` (a real path; nil for a schema given
    /// as text), with its imports, and makes its types and rules.
    func run(_ text: [UInt8], path: String?) throws(HausError) {
        let package = sources.package
        // The texts of the build: here the entry file, unless it is among the packages, and every package given;
        // then each file an import reaches.
        try files.count(registry.size + (package == nil ? text.count : 0))
        // Its manifest is checked as when the package is imported (spec §13.3, packages.identity.entry-package).
        if let package, hasRulesField(package.manifestText) {
            throw HausError(
                .packageManifest,
                "the manifest of \(package.manifest.name) has the field rules of packages.md 0.2; a package's rules "
                    + "are written in its schema.haus, in the rule language (spec/packages.md §4, §6)")
        }
        if let package, let path {
            reached[package.manifest.name] = Reached(path: path, package: package, text: text)
        }
        let id = package?.manifest.id ?? path.map(appID) ?? textSchemaID
        try load(text, path: path, id: id, isPackage: package != nil, origin: nil)
        try resolveImports()
        do throws(LoadFailure) {
            try makeTypes()
            try compileRules()
        } catch {
            throw fail(error)
        }
    }

    /// Makes the types of the files loaded.
    func makeTypes(leaving leave: SchemaGraph.Unresolved = SchemaGraph.Unresolved()) throws(LoadFailure) {
        cost = LoadCost(bytes: units.reduce(0) { $0 + $1.text.count }, allowing: allowedSteps)
        let graph = try SchemaGraph(units, leaving: leave, cost)
        let made = try TypeMaker(graph)
        (self.graph, types, definitionOf) = (graph, made.types, made.definitionOf)
    }

    /// The instance of a definition without its parameters applied.
    func template(_ ref: DefRef) -> Instance { types.instances[graph.firstOf[ref.unit] + ref.def] }

    /// The id of a file outside packages (spec §13.3, "Identity",
    /// packages.identity.file-prefix), the same in every binding: `./` and
    /// its path from the build's root, without `.schema.haus` at its end
    /// (`./billing/common`; an entry file `app.haus` keeps its whole name,
    /// `./app.haus`), so that it never has the form of a package's
    /// (`@org/name@1`), a standard module's (`std/uuid`) or the prelude's id:
    /// `std/uuid.schema.haus` defines `./std/uuid#Uuid`, and a codec for
    /// `std/uuid#Uuid` never runs on it.
    private func appID(_ path: String) -> String {
        let relative = FilePath.relative(from: sources.root, to: path)
        let id =
            relative.hasSuffix(PackageFile.schemaExtension)
            ? String(relative.dropLast(PackageFile.schemaExtension.count)) : relative
        return "./" + id
    }

    /// Parses a file, and puts it among those whose imports are to be resolved.
    @discardableResult
    private func load(
        _ text: [UInt8], path: String?, id: String, isPackage: Bool, isStandard: Bool = false, origin: Origin?
    ) throws(HausError) -> Int {
        let parsed: Result<SchemaFile, SchemaFailure> = Result { () throws(SchemaFailure) in
            try parseSchemaFile(text)
        }
        var file = (try? parsed.get()) ?? SchemaFile()
        if options.withoutAttributes { file = file.withoutAttributes() }
        add(
            Unit(
                text: text, file: file, path: path, id: id, isPackage: isPackage, isStandard: isStandard,
                origin: origin))
        if case .failure(let f) = parsed { throw fail(units.count - 1, f.pos, f.code, f.message) }
        return units.count - 1
    }

    /// Puts a file parsed among those whose imports are to be resolved.
    func add(_ unit: Unit) {
        if let path = unit.path { byPath[CodePointKey(string: path)] = units.count }
        importing.append(Importing(unit: units.count, imports: unit.file.imports))
        units.append(unit)
    }

    /// Resolves the imports of the files loaded, and of those they import: a
    /// file after what it imports, and an import only when all before it are
    /// done.
    func resolveImports() throws(HausError) {
        while let top = importing.last {
            guard top.next < top.imports.count else {
                importing.removeLast()
                if top.copy == nil {
                    units[top.unit].isOpen = false
                    try scopeOwnTypes(top.unit)
                }
                continue
            }
            importing[importing.count - 1].next += 1
            let imp = top.imports[top.next]
            if let copy = top.copy { try resolve(imp, of: copy, top.unit) } else { try resolve(imp, top.unit) }
        }
    }

    /// Resolves an import of the file `u`, and brings its names in scope.
    private func resolve(_ imp: ImportDecl, _ u: Int) throws(HausError) {
        if imp.module.hasPrefix("std/") { return try standardImport(u, imp) }
        let isModule =
            imp.module.hasPrefix("@") && imp.module.contains("/") || imp.module.hasPrefix("./")
            || imp.module.hasPrefix("../")
        guard isModule else {
            throw fail(
                u, imp.pos, .unknownModule,
                "unknown module \(quoteForMessage(imp.module)): import std/…, a package @org/name or a file ./name")
        }
        let dep = try importFrom(
            u, pos: imp.pos, module: imp.module, label: shortened(imp.module), from: units[u].path)
        try bring(u, imp, from: dep)
    }

    /// The start of a long module name or label, for messages.
    private func shortened(_ label: String) -> String {
        label.utf8.count <= 256 ? label : String(label.unicodeScalars.prefix(256)) + "…"
    }

    /// `import std/time (…)`, `import std/uuid (…)`.
    private func standardImport(_ u: Int, _ imp: ImportDecl) throws(HausError) {
        switch imp.module.dropFirst(4) {
        case "time":
            for n in imp.names {
                guard timeTypes.contains(n.name) else {
                    throw fail(
                        u, n.pos, .unknownImport,
                        "std/time has no type \(quoteForMessage(n.name)) (it has \(timeTypes.joined(separator: ", ")))")
                }
                try checkNew(u, n)
                units[u].std[n.name] = n.name
            }
        case "uuid":
            try bring(u, imp, from: try loadStandard(u, imp))
        case "money":
            throw fail(
                u, imp.pos, .unknownModule,
                "std/money is no longer a standard module; it is the package @haus-fmt/money: import @haus-fmt/money "
                    + "(\(someNames(imp.names.map(\.name))))")
        default:
            throw fail(
                u, imp.pos, .unknownModule,
                "unknown standard module \(quoteForMessage(imp.module)) (there are std/time and std/uuid)")
        }
    }

    /// Loads the standard module an import names (built in, a file of its
    /// own), once.
    private func loadStandard(_ u: Int, _ imp: ImportDecl) throws(HausError) -> Int {
        // A path no file has.
        let path = "\u{0}" + imp.module
        if let loaded = byPath[CodePointKey(string: path)] { return loaded }
        guard let text = standardModule(imp.module.dropFirst(4)) else { fatalError("not a standard module") }
        standardModules += 1
        return try load(
            Array(text.utf8), path: path, id: imp.module, isPackage: true, isStandard: true,
            origin: Origin(unit: u, pos: imp.pos, label: imp.module))
    }

    /// Puts the names an import lists in scope, from the file `dep`.
    private func bring(_ u: Int, _ imp: ImportDecl, from dep: Int) throws(HausError) {
        for n in imp.names {
            guard let d = units[dep].own[n.name] else {
                let has = units[dep].file.types
                let list = has.isEmpty ? "" : " (it has \(someNames(has.map(\.name))))"
                throw fail(
                    u, n.pos, .unknownImport,
                    "\(quoteForMessage(imp.module)) has no type \(quoteForMessage(n.name))\(list)")
            }
            try checkNew(u, n)
            units[u].scope[n.name] = DefRef(unit: dep, def: d)
        }
    }

    /// The first of some names, for a message.
    private func someNames(_ names: [String]) -> String {
        names.prefix(12).map(quoteForMessage).joined(separator: ", ") + (names.count > 12 ? ", …" : "")
    }

    /// Checks that an imported name isn't in scope yet.
    private func checkNew(_ u: Int, _ n: NameAt) throws(HausError) {
        guard units[u].scope[n.name] == nil && units[u].std[n.name] == nil else {
            throw fail(u, n.pos, .duplicateImport, "\(quoteForMessage(n.name)) is imported twice")
        }
    }

    /// `@org/name@2`: the package, and the major version wanted.
    private func splitMajor(_ module: String) -> (name: String, major: String?) {
        let b = Array(module.utf8)
        let at = UInt8(ascii: "@")
        guard b.first == at, let i = b.lastIndex(of: at), i > 1, i < b.count - 1, b[(i + 1)...].allSatisfy(isDigit)
        else { return (module, nil) }
        return (String(decoding: b[..<i], as: UTF8.self), String(decoding: b[(i + 1)...], as: UTF8.self))
    }

    /// Loads the file `module` names for the file at `from`; errors are
    /// reported at offset `pos` of file `u`, for the import `label`.
    private func importFrom(
        _ u: Int, pos: Int, module: String, label: String, from: String?
    ) throws(HausError) -> Int {
        let at = { (code: HausError.Code, message: String) in self.fail(u, pos, code, message) }
        let (name, wanted) = splitMajor(module)
        let found: SchemaSource
        do throws(HausError) {
            found = name.hasPrefix("@") ? try openPackage(name) : try openRelative(name, from: from, unit: u)
        } catch {
            throw at(error.code, "can't import \(label): \(error.message)")
        }
        if let wanted, let p = found.package, p.manifest.major != wanted {
            throw at(
                .importVersion,
                "\(label) wants major version \(wanted), but version \(quoteFromFile(p.manifest.version)) was found")
        }
        // One package per name (spec §13.3): copies with the same files, whose
        // imports reach the same packages, are one.
        var path = found.path
        var copyPath: String?
        if let p = found.package, let old = reached[p.manifest.name], !sameCodePoints(old.path, found.path) {
            guard old.package.manifestText == p.manifestText && old.text == found.text else {
                let e = files.duplicatePackage(old.package.manifest, old.package.dir, p.manifest, p.dir)
                throw at(e.code, "can't import \(label): \(e.message)")
            }
            (copyPath, path) = (found.path, old.path)
        }
        if let cached = byPath[CodePointKey(string: path)] {
            if units[cached].isOpen { throw at(.importCycle, "import cycle: \(label) imports this file again") }
            if let copyPath { try importCopy(u, pos: pos, label: label, original: cached, copyPath: copyPath) }
            return cached
        }
        if let p = found.package, hasRulesField(p.manifestText) {
            throw at(
                .packageManifest,
                "can't import \(label): the manifest of \(p.manifest.name) has the field rules of packages.md 0.2; "
                    + "a package's rules are written in its schema.haus, in the rule language (spec/packages.md §4, §6)"
            )
        }
        guard schemaFiles < SchemaFileLimits.maxFiles else {
            let e = files.tooManyFiles()
            throw at(e.code, e.message)
        }
        let origin = Origin(unit: u, pos: pos, label: label)
        guard let p = found.package else {
            do throws(HausError) {
                try files.count(found.text.count)
            } catch {
                throw at(error.code, "can't import \(label): \(error.message)")
            }
            return try load(found.text, path: path, id: appID(path), isPackage: false, origin: origin)
        }
        reached[p.manifest.name] = Reached(path: path, package: p, text: found.text)
        return try load(found.text, path: path, id: p.manifest.id, isPackage: true, origin: origin)
    }

    /// The package called `name`, from the packages of this compile.
    private func openPackage(_ name: String) throws(HausError) -> SchemaSource {
        let d = try registry.open(name)
        let dir = d.directory ?? ""
        let found = FoundPackage(manifest: d.manifest, dir: dir, manifestText: d.manifestText)
        // A package with no files has a path of its own, which no file has.
        let path = dir.isEmpty ? "\u{0}" + name : FilePath.join(dir, PackageFile.schema)
        return SchemaSource(path: path, text: d.schemaText, package: found)
    }

    /// The file the relative import `module` of unit `u` (at `from`) names,
    /// as ``HausSources/read(_:root:)`` read it. A package imports no files
    /// (`package-path`), and a schema given as text none (`import-unavailable`).
    private func openRelative(_ module: String, from: String?, unit u: Int) throws(HausError) -> SchemaSource {
        if units[u].isPackage {
            throw HausError(.packagePath, "the schema of \(units[u].id) can't import files, only packages by name")
        }
        guard let from else {
            throw HausError(
                .importUnavailable, "a schema given as text imports no files (read it from its file: HausSources.read)")
        }
        guard let read = sources.relative[importKey(from, module)] else {
            throw notFound("\(module) was not read (read the schema with HausSources.read)")
        }
        return try read.get()
    }

    /// Has the imports of a copy of a package (its schema.haus at
    /// `copyPath`), identical to the package loaded as `original`, resolved
    /// from the copy's place: they must reach the same packages (spec §13.3).
    private func importCopy(
        _ u: Int, pos: Int, label: String, original: Int, copyPath: String
    ) throws(HausError) {
        guard copies.insert(CodePointKey(string: copyPath)).inserted else { return }
        guard schemaFiles <= SchemaFileLimits.maxFiles else {
            let e = files.tooManyFiles()
            throw fail(u, pos, e.code, e.message)
        }
        importing.append(
            Importing(
                unit: u, imports: units[original].file.imports,
                copy: Importing.Copy(path: copyPath, label: label, pos: pos)))
    }

    /// Resolves an import of a copy of a package, for the file `u`.
    private func resolve(_ imp: ImportDecl, of copy: Importing.Copy, _ u: Int) throws(HausError) {
        guard imp.module.hasPrefix("@") else { return }
        let dir = files.show(FilePath.dir(copy.path))
        let label = shortened(copy.label) + " (its copy in \(dir) imports \(shortened(imp.module)))"
        _ = try importFrom(u, pos: copy.pos, module: imp.module, label: label, from: copy.path)
    }

    /// Puts the file's own definitions in scope, unless a name is also imported.
    private func scopeOwnTypes(_ u: Int) throws(HausError) {
        let unit = units[u]
        for def in unit.file.types where unit.scope[def.name] != nil || unit.std[def.name] != nil {
            throw fail(u, def.pos, .duplicateType, "type \(quoteForMessage(def.name)) is already imported")
        }
        for (name, d) in unit.own { unit.scope[name] = DefRef(unit: u, def: d) }
    }
}

extension SchemaLoader {
    /// Why a codec can't be set for an id (spec/packages.md §7), by id: the
    /// prelude's generic types, the schema's generic definitions and its
    /// `Stream` definitions.
    func noCodecIDs() -> [String: String] {
        var out: [String: String] = [:]
        for (name, n) in genericTypes {
            out["prelude#" + name] =
                "\(name) takes \(n) type parameter\(n == 1 ? "" : "s"): a codec is for a named type without parameters"
        }
        for (d, def) in graph.defs.enumerated() {
            let name = def.source.name
            if def.isGeneric {
                out[def.id] = "\(name) takes type parameters: a codec is for a named type without parameters"
            } else if def.source.isStream {
                var item = "its items' type"
                if case .ref(let body) = types.instances[d].body.kind { item = body.name }
                out[def.id] = "\(name) is a Stream: set the codec for \(item)"
            }
        }
        return out
    }
}
