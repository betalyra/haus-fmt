// A schema file with its imports (spec §13.3): names looked up, generic
// types applied, and every rule of spec §14 checked. Generic types are
// applied by instantiating them (`List Int` is a type of its own), which
// ends because no type parameter passes, inside a bigger type, along a cycle
// of references back to itself (§9.10, the expansive-cycle rule); a limit on
// the number of instances is a second guard.
//
// Each file a schema reads is a unit: the root (unit 0), and the files and
// packages it imports, directly or not. Errors inside an imported file are
// reported at the import, with their place in that file.

/// The most instances of generic types one schema makes.
let maxInstances = 10_000

/// The id of a schema given as text, with no file name (spec §13.3,
/// packages.identity.text-schema): as a file `schema.schema.haus` at the
/// root would have, so its types are `./schema#Root`, `./schema#Order`.
let textSchemaID = "./schema"

/// The prelude's types with parameters, and how many.
let genericTypes: [String: Int] = ["Array": 1, "Map": 1, "Maybe": 1, "Result": 2, "Secret": 1, "Stream": 1]

/// Loads a schema file and its imports: their definitions resolved into instances.
final class SchemaLoader {
    enum State { case new, busy, done }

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
        /// Whether it is a standard module (std/uuid), whose types can't be spread.
        var isStandard = false
        let origin: Origin?
        /// Its own definitions: what other files can import.
        var own: [String: Int] = [:]
        /// Every named type in scope, its own and imported ones.
        var scope: [String: DefRef] = [:]
        /// The types imported from std/time.
        var std: [String: String] = [:]
        /// Its rules (spec/rules.md), checked and compiled; nil if it has none.
        var rules: CompiledRules?

        init(text: [UInt8], file: SchemaFile, path: String?, id: String, isPackage: Bool, origin: Origin?) {
            self.text = text
            self.file = file
            self.path = path
            self.id = id
            self.isPackage = isPackage
            self.origin = origin
        }
    }

    /// A package a schema reaches: one per name.
    struct Reached {
        /// Its schema.haus.
        let path: String
        let package: FoundPackage
        let text: [UInt8]
    }

    let options: HausSchema.Options
    let files: SchemaFiles
    var units: [Unit] = []
    var byPath: [CodePointKey: Int] = [:]
    var reached: [String: Reached] = [:]
    /// The files being loaded, outermost first: importing one of them again is a cycle.
    var loading: [Int] = []
    /// The copies of packages whose imports have been checked.
    var copies = Set<CodePointKey>()

    var instances: [Instance] = []
    /// The instances of generic types made: at most `maxInstances` (spec §14, "Instances").
    var genericInstances = 0
    /// The definition of each instance.
    var definitionOf: [DefRef] = []
    var states: [State] = []
    var byKey: [String: Int] = [:]
    /// The key of each record's and variant's shape, and of each record and variant: see `key`.
    var shapes: [String: String] = [:]
    /// The key of each record and variant by its identity. The record or
    /// variant is kept with its key: once freed, its identity could be
    /// another's, which would get its key.
    var recordKeys: [ObjectIdentifier: (shape: RecordShape, key: String)] = [:]
    var variantKeys: [ObjectIdentifier: (shape: VariantShape, key: String)] = [:]
    /// The instances to evaluate, from `queueHead` on.
    var queue: [Int] = []
    var queueHead = 0
    /// The references to named types, and where they are written.
    var references: [(instance: Instance, unit: Int, pos: Int)] = []
    /// The load cost of the schema's patterns so far (spec/rules.md §7.8):
    /// one budget for every file it loads.
    var loadCost = 0

    /// The files read, and the packages given.
    let sources: HausSources
    /// The packages of this compile, one per name.
    let registry: PackageRegistry

    /// A loader that reads no file: the files are those of `sources`, and
    /// the packages those of `registry` (spec/packages.md §2).
    init(options: HausSchema.Options, sources: HausSources, registry: PackageRegistry) {
        self.options = options
        self.files = SchemaFiles(root: sources.root)
        self.sources = sources
        self.registry = registry
    }

    /// The root file.
    var file: SchemaFile { units[0].file }

    /// The definition `ref` stands for.
    func definition(_ ref: DefRef) -> TypeDef { units[ref.unit].file.types[ref.def] }

    // ── errors ──────────────────────────────────────────────────

    /// A mistake at offset `pos` of file `u`, as an error of the root file:
    /// a mistake inside an imported file is reported at the import, with its
    /// place in that file.
    @inline(never)
    func fail(_ u: Int, _ pos: Int, _ code: HausError.Code, _ message: String) -> HausError {
        var (u, pos, message) = (u, pos, message)
        while true {
            let unit = units[u]
            let at = position(pos, in: unit.text)
            guard let origin = unit.origin else { return HausError(code, message, position: at) }
            (u, pos, message) = (origin.unit, origin.pos, "\(origin.label) (\(at.line):\(at.column)): \(message)")
        }
    }

    func position(_ pos: Int, in text: [UInt8]) -> SourcePosition {
        text.withUnsafeBufferPointer { sourcePosition(of: pos, in: $0) }
    }

    // ── loading ─────────────────────────────────────────────────

    /// Loads the root file, at `path` (a real path; nil for a schema given
    /// as text), with its imports, and resolves every definition.
    func run(_ text: [UInt8], path: String?) throws(HausError) {
        let package = sources.package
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
        try evaluateAll()
        try compileRules()
    }

    /// The id of a file outside packages (spec §13.3, "Identity",
    /// packages.identity.file-prefix), the same in every binding: `./` and
    /// its path from the build's root, without `.schema.haus` at its end
    /// (`./billing/common`; an entry file `app.haus` keeps its whole name,
    /// `./app.haus`), so that it never has the form of a package's
    /// (`@org/name@1`), a standard module's (`std/uuid`) or the prelude's id:
    /// `std/uuid.schema.haus` defines `./std/uuid#Uuid`, and a codec for
    /// `std/uuid#Uuid` never runs on it.
    func appID(_ path: String) -> String {
        let relative = FilePath.relative(from: sources.root, to: path)
        let id =
            relative.hasSuffix(PackageFile.schemaExtension)
            ? String(relative.dropLast(PackageFile.schemaExtension.count)) : relative
        return "./" + id
    }

    /// Parses a file, loads its imports and puts its types in scope.
    @discardableResult
    func load(_ text: [UInt8], path: String?, id: String, isPackage: Bool, origin: Origin?) throws(HausError) -> Int {
        let parsed: SchemaFile
        do throws(SchemaFailure) {
            parsed = try parseSchemaFile(text)
        } catch {
            let at = position(error.pos, in: text)
            guard let origin else { throw HausError(error.code, error.message, position: at) }
            throw fail(
                origin.unit, origin.pos, error.code, "\(origin.label) (\(at.line):\(at.column)): \(error.message)")
        }
        return try load(parsed: parsed, text: text, path: path, id: id, isPackage: isPackage, origin: origin)
    }

    /// Loads a file already parsed: its imports, and its types in scope.
    @discardableResult
    func load(
        parsed: SchemaFile, text: [UInt8], path: String?, id: String, isPackage: Bool, origin: Origin?
    ) throws(HausError) -> Int {
        let u = units.count
        if let path { byPath[CodePointKey(string: path)] = u }
        let file = options.withoutAttributes ? parsed.withoutAttributes() : parsed
        units.append(Unit(text: text, file: file, path: path, id: id, isPackage: isPackage, origin: origin))
        loading.append(u)
        defer { loading.removeLast() }
        try imports(u)
        try ownTypes(u)
        return u
    }

    func imports(_ u: Int) throws(HausError) {
        for imp in units[u].file.imports {
            if imp.module.hasPrefix("std/") {
                try standardImport(u, imp)
                continue
            }
            let isModule =
                imp.module.hasPrefix("@") && imp.module.contains("/") || imp.module.hasPrefix("./")
                || imp.module.hasPrefix("../")
            guard isModule else {
                throw fail(
                    u, imp.pos, .unknownModule,
                    "unknown module \(quoteForMessage(imp.module)): import std/…, a package @org/name or a file ./name")
            }
            let dep = try importFrom(u, pos: imp.pos, module: imp.module, label: imp.module, from: units[u].path)
            for n in imp.names {
                guard let d = units[dep].own[n.name] else {
                    let has = units[dep].file.types.map(\.name)
                    let list = has.isEmpty ? "" : " (it has \(has.joined(separator: ", ")))"
                    throw fail(u, n.pos, .unknownImport, "\(quoteForMessage(imp.module)) has no type \(n.name)\(list)")
                }
                try bring(u, n, def: DefRef(unit: dep, def: d))
            }
        }
    }

    /// `import std/time (…)`, `import std/uuid (…)`.
    func standardImport(_ u: Int, _ imp: ImportDecl) throws(HausError) {
        switch imp.module.dropFirst(4) {
        case "time": break
        case "uuid":
            let dep = try loadStandard(u, imp)
            for n in imp.names {
                guard let d = units[dep].own[n.name] else {
                    let has = units[dep].file.types.map(\.name).joined(separator: ", ")
                    throw fail(u, n.pos, .unknownImport, "\(imp.module) has no type \(n.name) (it has \(has))")
                }
                try bring(u, n, def: DefRef(unit: dep, def: d))
            }
            return
        case "money":
            let names = imp.names.map(\.name).joined(separator: ", ")
            throw fail(
                u, imp.pos, .unknownModule,
                "std/money is no longer a standard module; it is the package @haus-fmt/money: import @haus-fmt/money (\(names))"
            )
        default:
            throw fail(
                u, imp.pos, .unknownModule,
                "unknown standard module \(quoteForMessage(imp.module)) (there are std/time and std/uuid)")
        }
        for n in imp.names {
            guard timeTypes.contains(n.name) else {
                throw fail(
                    u, n.pos, .unknownImport,
                    "std/time has no type \(n.name) (it has \(timeTypes.joined(separator: ", ")))")
            }
            try bring(u, n, std: n.name)
        }
    }

    /// Loads the standard module an import names (built in, a file of its
    /// own), once.
    func loadStandard(_ u: Int, _ imp: ImportDecl) throws(HausError) -> Int {
        // A path no file has.
        let path = "\u{0}" + imp.module
        if let loaded = byPath[CodePointKey(string: path)] { return loaded }
        guard let text = standardModule(imp.module.dropFirst(4)) else { fatalError("not a standard module") }
        let origin = Origin(unit: u, pos: imp.pos, label: imp.module)
        let dep = try load(Array(text.utf8), path: path, id: imp.module, isPackage: true, origin: origin)
        units[dep].isStandard = true
        return dep
    }

    /// Puts an imported name in scope, once.
    func bring(_ u: Int, _ n: NameAt, def: DefRef? = nil, std: String? = nil) throws(HausError) {
        let unit = units[u]
        guard unit.scope[n.name] == nil && unit.std[n.name] == nil else {
            throw fail(u, n.pos, .duplicateImport, "\(n.name) is imported twice")
        }
        if let def { unit.scope[n.name] = def }
        if let std { unit.std[n.name] = std }
    }

    /// `@org/name@2`: the package, and the major version wanted.
    func splitMajor(_ module: String) -> (name: String, major: String?) {
        let b = Array(module.utf8)
        let at = UInt8(ascii: "@")
        guard b.first == at, let i = b.lastIndex(of: at), i > 1, i < b.count - 1, b[(i + 1)...].allSatisfy(isDigit)
        else { return (module, nil) }
        return (String(decoding: b[..<i], as: UTF8.self), String(decoding: b[(i + 1)...], as: UTF8.self))
    }

    /// Loads the file `module` names for the file at `from`; errors are
    /// reported at offset `pos` of file `u`, for the import `label`.
    func importFrom(_ u: Int, pos: Int, module: String, label: String, from: String?) throws(HausError) -> Int {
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
        if let p = found.package, hasRulesField(p.manifestText) {
            throw at(
                .packageManifest,
                "can't import \(label): the manifest of \(p.manifest.name) has the field rules of packages.md 0.2; "
                    + "a package's rules are written in its schema.haus, in the rule language (spec/packages.md §4, §6)"
            )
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
        if loading.contains(where: { units[$0].path.map { sameCodePoints($0, path) } ?? false }) {
            throw at(.importCycle, "import cycle: \(label) imports this file again")
        }
        if let cached = byPath[CodePointKey(string: path)] {
            if let copyPath { try copyImports(u, pos: pos, label: label, original: cached, copyPath: copyPath) }
            return cached
        }
        guard units.count + copies.count < SchemaFileLimits.maxFiles else {
            throw at(.tooManyFiles, "more than \(SchemaFileLimits.maxFiles) schema files are imported")
        }
        let origin = Origin(unit: u, pos: pos, label: label)
        guard let p = found.package else {
            return try load(found.text, path: path, id: appID(path), isPackage: false, origin: origin)
        }
        reached[p.manifest.name] = Reached(path: path, package: p, text: found.text)
        return try load(found.text, path: path, id: p.manifest.id, isPackage: true, origin: origin)
    }

    /// The package called `name`, from the packages of this compile.
    func openPackage(_ name: String) throws(HausError) -> SchemaSource {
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
    func openRelative(_ module: String, from: String?, unit u: Int) throws(HausError) -> SchemaSource {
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

    /// Resolves the imports of a copy of a package (its schema.haus at
    /// `copyPath`), identical to the package loaded as `original`, from the
    /// copy's place: they must reach the same packages (spec §13.3).
    func copyImports(_ u: Int, pos: Int, label: String, original: Int, copyPath: String) throws(HausError) {
        guard copies.insert(CodePointKey(string: copyPath)).inserted else { return }
        guard units.count + copies.count <= SchemaFileLimits.maxFiles else {
            throw fail(u, pos, .tooManyFiles, "more than \(SchemaFileLimits.maxFiles) schema files are imported")
        }
        let dir = files.show(FilePath.dir(copyPath))
        for imp in units[original].file.imports where imp.module.hasPrefix("@") {
            let label = "\(label) (its copy in \(dir) imports \(imp.module))"
            _ = try importFrom(u, pos: pos, module: imp.module, label: label, from: copyPath)
        }
    }

    /// Puts the file's own definitions in scope, unless a name is also
    /// imported, and checks that generic ones can't grow without bound
    /// (§9.10). Cycles are within one file: imports have none.
    func ownTypes(_ u: Int) throws(HausError) {
        let unit = units[u]
        for (d, def) in unit.file.types.enumerated() {
            if unit.scope[def.name] != nil || unit.std[def.name] != nil {
                throw fail(u, def.pos, .duplicateType, "type \(def.name) is already imported")
            }
            unit.own[def.name] = d
        }
        for (d, def) in unit.file.types.enumerated() { unit.scope[def.name] = DefRef(unit: u, def: d) }
        if let f = GrowthGraph(unit.file.types, own: unit.own).firstGrowing() {
            throw fail(u, f.pos, f.code, f.message)
        }
    }

    // ── evaluation ──────────────────────────────────────────────

    /// Evaluates every definition of every file (templates for generic
    /// ones), so that all errors surface, then checks references to streams
    /// and that every cycle of definitions consumes input (§9.9).
    func evaluateAll() throws(HausError) {
        for (u, unit) in units.enumerated() {
            for (d, def) in unit.file.types.enumerated() {
                let params = def.params.map { SchemaNode(.param($0)) }
                _ = try instance(DefRef(unit: u, def: d), args: params, at: u, pos: def.pos)
                while queueHead < queue.count {
                    queueHead += 1
                    try evaluateInstance(queue[queueHead - 1])
                }
            }
        }
        if let r = references.first(where: { $0.instance.stream }) {
            throw fail(
                r.unit, r.pos, .misplacedStream,
                "\(r.instance.name) is a Stream; a stream can only be the whole file, not part of a type")
        }
        // §9.9: every cycle passes through a record, array or variant (Secret is no step).
        for inst in instances {
            var seen = Set<ObjectIdentifier>()
            var t = inst.body
            while true {
                if case .secret(let e) = t.kind {
                    t = e
                } else if case .ref(let next) = t.kind {
                    guard seen.insert(ObjectIdentifier(next)).inserted else {
                        let ref = definitionOf[inst.index]
                        throw fail(
                            ref.unit, definition(ref).pos, .unguardedRecursion,
                            "type \(inst.name) refers to itself without a record, array or variant in between")
                    }
                    t = next.body
                } else {
                    break
                }
            }
        }
        for inst in instances {
            var t = inst.body
            while case .ref(let next) = t.kind { t = next.body }
            inst.resolved = t
        }
        markJSONNull(instances)
    }

    /// The key of the template instance of definition `d` of the root file.
    func templateKey(_ d: Int) -> String { templateKey(DefRef(unit: 0, def: d)) }

    /// The key of a definition's template instance.
    func templateKey(_ ref: DefRef) -> String {
        let params = definition(ref).params
        let key = "\(ref.unit):\(ref.def)"
        return params.isEmpty ? key : key + "(" + params.map { "'" + $0 }.joined(separator: ",") + ")"
    }

    /// The id of a definition (spec §13.3): `@haus-fmt/money@1#Money`,
    /// `./billing/order#Order`, `./schema#Order` for a schema given as text.
    func id(_ ref: DefRef) -> String {
        units[ref.unit].id + "#" + definition(ref).name
    }

    /// The instance of definition `ref` with `args`, created if new. It is
    /// used at offset `pos` of file `at`, for errors.
    func instance(_ ref: DefRef, args: [SchemaNode], at: Int, pos: Int) throws(HausError) -> Instance {
        let key = "\(ref.unit):\(ref.def)" + (args.isEmpty ? "" : "(" + args.map(key).joined(separator: ",") + ")")
        if let id = byKey[key] { return instances[id] }
        // Only instances of generic types count (spec §14, "Instances"): a
        // definition without parameters is one instance of itself, and a
        // schema of 20,000 of them loads.
        if !args.isEmpty {
            guard genericInstances < maxInstances else {
                throw fail(
                    at, pos, .growingRecursion,
                    "more than \(maxInstances) instances of generic types: a generic type grows without bound"
                )
            }
            genericInstances += 1
        }
        let inst = Instance(name: definition(ref).name, id: id(ref), args: args, index: instances.count)
        instances.append(inst)
        definitionOf.append(ref)
        states.append(.new)
        byKey[key] = inst.index
        queue.append(inst.index)
        return inst
    }

    /// A text that tells types apart, for instances. It never holds the
    /// whole of an argument, which can grow exponentially with legitimate
    /// nesting (`P a a` inside `P a a` …): an instance is keyed by its
    /// number, a record or variant by the number of its shape, so a key is
    /// as long as one type expression. Each record and variant is keyed once.
    func key(_ t: SchemaNode) -> String {
        switch t.kind {
        case .builtin(let b): b.rawValue
        case .time(let name): name
        case .param(let name): "'" + name
        case .array(let e): shapeKey("Array(" + key(e) + ")")
        case .map(let e): shapeKey("Map(" + key(e) + ")")
        case .maybe(let e): shapeKey("Maybe(" + key(e) + ")")
        case .secret(let e): shapeKey("Secret(" + key(e) + ")")
        case .ref(let inst): "#\(inst.index)"
        case .record(let r): recordKey(r)
        case .variant(let v): variantKey(v)
        }
    }

    /// The number of a shape, as a key.
    func shapeKey(_ shape: String) -> String {
        if let k = shapes[shape] { return k }
        let k = "~\(shapes.count)"
        shapes[shape] = k
        return k
    }

    func recordKey(_ r: RecordShape) -> String {
        if let k = recordKeys[ObjectIdentifier(r)]?.key { return k }
        let fields = r.fields.map { f in
            var quoted: [UInt8] = []
            appendQuoted(f.key, to: &quoted)
            return String(decoding: quoted, as: UTF8.self) + (f.optional ? "?" : "") + ":" + key(f.type)
        }
        let k = shapeKey("{" + (r.closed ? "|" : "") + fields.joined(separator: ",") + "}")
        recordKeys[ObjectIdentifier(r)] = (r, k)
        return k
    }

    func variantKey(_ v: VariantShape) -> String {
        if let k = variantKeys[ObjectIdentifier(v)]?.key { return k }
        let cases = v.cases.map { c in
            switch c.payload {
            case .none: c.tag
            case .record(let r): c.tag + recordKey(r)
            // Not the key of one positional argument: X R and X a with R for a differ.
            case .named(let t): c.tag + "{" + key(t) + "}"
            case .positional(let items): c.tag + "(" + items.map(key).joined(separator: ",") + ")"
            }
        }
        let k = shapeKey("<" + cases.joined(separator: "|") + (v.open ? "|_" : "") + ">")
        variantKeys[ObjectIdentifier(v)] = (v, k)
        return k
    }

    /// Evaluates the body of an instance, now if it isn't yet (a spread needs it).
    func evaluateInstance(_ id: Int) throws(HausError) {
        let ref = definitionOf[id]
        let def = definition(ref)
        switch states[id] {
        case .done: return
        case .busy:
            throw fail(
                ref.unit, def.pos, .spreadCycle, "type \(def.name) spreads itself (directly or through another type)")
        case .new: break
        }
        states[id] = .busy
        let inst = instances[id]
        let env = Dictionary(zip(def.params, inst.args), uniquingKeysWith: { a, _ in a })
        if def.type.name == "Stream" {
            guard def.type.args.count == 1 else {
                throw fail(
                    ref.unit, def.type.pos, .wrongArity, "Stream takes 1 argument(s), found \(def.type.args.count)")
            }
            inst.body = try eval(ref.unit, def.type.args[0], env)
            inst.stream = true
        } else {
            inst.body = try eval(ref.unit, def.type, env)
        }
        try checkExpandedType(inst.body, unit: ref.unit, pos: def.pos)
        states[id] = .done
    }

    func checkExpandedType(_ root: SchemaNode, unit: Int, pos: Int) throws(HausError) {
        var stack: [(SchemaNode, Int)] = [(root, 0)]
        var seen: [ObjectIdentifier: Int] = [:]
        var nodes = 0
        while let (node, depth) = stack.popLast() {
            if depth > 256 {
                throw fail(unit, pos, .typeTooDeep, "type expands deeper than 256 levels")
            }
            switch node.kind {
            case .array(let e), .map(let e), .maybe(let e), .secret(let e):
                nodes += 1
                if nodes > 65_536 {
                    throw fail(unit, pos, .typeTooDeep, "type expands to more than 65536 nodes")
                }
                stack.append((e, depth + 1))
            case .record(let r):
                let oid = ObjectIdentifier(r)
                if let prev = seen[oid] {
                    if prev >= depth { continue }
                } else {
                    nodes += 1
                    if nodes > 65_536 {
                        throw fail(unit, pos, .typeTooDeep, "type expands to more than 65536 nodes")
                    }
                }
                seen[oid] = depth
                for f in r.fields { stack.append((f.type, depth + 1)) }
            case .variant(let v):
                let oid = ObjectIdentifier(v)
                if let prev = seen[oid] {
                    if prev >= depth { continue }
                } else {
                    nodes += 1
                    if nodes > 65_536 {
                        throw fail(unit, pos, .typeTooDeep, "type expands to more than 65536 nodes")
                    }
                }
                seen[oid] = depth
                for c in v.cases {
                    switch c.payload {
                    case .none: break
                    case .record(let r):
                        for f in r.fields { stack.append((f.type, depth + 1)) }
                    case .named(let t):
                        stack.append((t, depth + 1))
                    case .positional(let items):
                        for it in items { stack.append((it, depth + 1)) }
                    }
                }
            default:
                nodes += 1
                if nodes > 65_536 {
                    throw fail(unit, pos, .typeTooDeep, "type expands to more than 65536 nodes")
                }
            }
        }
    }

    /// Whether `t`, written in file `u`, is a record (spec §15), decided
    /// where it is written: names are followed through their definitions,
    /// with their arguments as written, and a type parameter of the
    /// definition it is written in is not a record, whatever its argument is.
    func isRecord(_ u: Int, _ t: TypeExpr) -> Bool {
        final class Bindings {
            let names: [String: (type: TypeExpr, unit: Int, env: Bindings?)]
            init(_ names: [String: (type: TypeExpr, unit: Int, env: Bindings?)]) { self.names = names }
        }
        var (u, t) = (u, t)
        var env: Bindings?
        for _ in 0..<maxInstances {
            switch t.form {
            case .record: return true
            case .variant: return false
            case .param(let name):
                guard let bound = env?.names[name] else { return false }
                (t, u, env) = bound
            case .name(let name):
                guard genericTypes[name] == nil, let at = units[u].scope[name] else { return false }
                let def = definition(at)
                let bound = zip(def.params, t.args).map { ($0, (type: $1, unit: u, env: env)) }
                (t, u, env) = (def.type, at.unit, Bindings(Dictionary(bound, uniquingKeysWith: { a, _ in a })))
            }
        }
        return false
    }

    /// The record or variant `...Name`, written in file `u`, copies.
    func spread(_ u: Int, _ s: SpreadDef, record wantRecord: Bool) throws(HausError) -> SchemaNode {
        let want = wantRecord ? "record" : "variant"
        let notOne = fail(u, s.pos, .invalidSpread, "\(s.name) is not a \(want), so it can't be spread here")
        guard let at = units[u].scope[s.name] else {
            if units[u].std[s.name] != nil || preludeTypes[s.name] != nil { throw notOne }
            throw fail(u, s.pos, .unknownType, unknownTypeMessage(s.name))
        }
        if units[at.unit].isStandard {
            throw fail(u, s.pos, .invalidSpread, "\(s.name) is a type of a standard module, which can't be spread")
        }
        let params = definition(at).params
        guard params.isEmpty else {
            throw fail(
                u, s.pos, .invalidSpread,
                "\(s.name) has parameters (\(([s.name] + params).joined(separator: " "))); only a type without parameters can be spread"
            )
        }
        var inst = try instance(at, args: [], at: u, pos: s.pos)
        var seen = Set<ObjectIdentifier>()
        while true {
            if units[definitionOf[inst.index].unit].isStandard {
                throw fail(u, s.pos, .invalidSpread, "\(s.name) is a type of a standard module, which can't be spread")
            }
            try evaluateInstance(inst.index)
            if inst.stream { throw fail(u, s.pos, .invalidSpread, "\(s.name) is a Stream and can't be spread") }
            switch inst.body.kind {
            case .ref(let next) where seen.insert(ObjectIdentifier(next)).inserted:
                inst = next
            case .record where wantRecord, .variant where !wantRecord:
                return inst.body
            default:
                throw notOne
            }
        }
    }

    /// Evaluates a type expression of file `u`, with the parameters in `env`.
    func eval(_ u: Int, _ t: TypeExpr, _ env: [String: SchemaNode]) throws(HausError) -> SchemaNode {
        switch t.form {
        case .param(let name):
            guard let a = env[name] else { throw fail(u, t.pos, .unknownParameter, "unknown type parameter \(name)") }
            return a
        case .record: return SchemaNode(.record(try record(u, t, env)))
        case .variant: return try variant(u, t, env)
        case .name(let name): return try named(u, name, t, env)
        }
    }

    /// The own entries of a record or variant with the entries of its
    /// spreads in their places, each with where it is written.
    func withSpreads<Entry>(
        _ own: [(Entry, Int)], _ spreads: [SpreadDef], _ copied: (SpreadDef) throws(HausError) -> [Entry]
    ) throws(HausError) -> [(Entry, Int)] {
        var out: [(Entry, Int)] = []
        for i in 0...own.count {
            for sp in spreads where sp.at == i {
                out += try copied(sp).map { ($0, sp.pos) }
            }
            if i < own.count { out.append(own[i]) }
        }
        return out
    }

    func variant(_ u: Int, _ t: TypeExpr, _ env: [String: SchemaNode]) throws(HausError) -> SchemaNode {
        var own: [(CaseType, Int)] = []
        for c in t.cases {
            own.append((CaseType(tag: c.tag, payload: try payload(u, c, env), deprecated: deprecated(c.attrs)), c.pos))
        }
        let all = try withSpreads(own, t.spreads) { (sp) throws(HausError) -> [CaseType] in
            guard case .variant(let v) = try spread(u, sp, record: false).kind else { return [] }
            return v.cases
        }
        var seen = Set<String>()
        for (c, pos) in all where !seen.insert(c.tag).inserted {
            throw fail(u, pos, .duplicateTag, "duplicate tag \(c.tag)")
        }
        return SchemaNode(.variant(VariantShape(open: !t.closed, cases: all.map(\.0))))
    }

    /// What a case of a variant takes.
    func payload(_ u: Int, _ c: CaseDef, _ env: [String: SchemaNode]) throws(HausError) -> Payload {
        if c.payload.isEmpty { return .none }
        if c.payload.count == 1 && c.payload[0].form == .record { return .record(try record(u, c.payload[0], env)) }
        var items: [SchemaNode] = []
        for p in c.payload { items.append(try eval(u, p, env)) }
        // A record case by name, if it is a record where it is written.
        if c.payload.count == 1 && c.payload[0].name != nil && isRecord(u, c.payload[0]) { return .named(items[0]) }
        return .positional(items)
    }

    func record(_ u: Int, _ t: TypeExpr, _ env: [String: SchemaNode]) throws(HausError) -> RecordShape {
        var own: [(FieldType, Int)] = []
        for f in t.fields {
            let field = FieldType(
                key: f.key, optional: f.optional, type: try eval(u, f.type, env), deprecated: deprecated(f.attrs))
            own.append((field, f.pos))
        }
        let all = try withSpreads(own, t.spreads) { (sp) throws(HausError) -> [FieldType] in
            guard case .record(let r) = try spread(u, sp, record: true).kind else { return [] }
            return r.fields
        }
        var seen = Set<CodePointKey>()
        for (f, pos) in all where !seen.insert(CodePointKey(string: f.key)).inserted {
            throw fail(u, pos, .duplicateField, "duplicate field \(quoteKey(f.key))")
        }
        return RecordShape(closed: t.closed, fields: all.map(\.0))
    }

    func named(_ u: Int, _ name: String, _ t: TypeExpr, _ env: [String: SchemaNode]) throws(HausError) -> SchemaNode {
        func arity(_ n: Int) throws(HausError) {
            guard t.args.count != n else { return }
            throw fail(u, t.pos, .wrongArity, "\(name) takes \(n) argument(s), found \(t.args.count)")
        }
        func args() throws(HausError) -> [SchemaNode] {
            var out: [SchemaNode] = []
            for a in t.args { out.append(try eval(u, a, env)) }
            return out
        }
        if let n = genericTypes[name] {
            // Arity first, then where it is: `{ e: Stream }` is wrong-arity.
            try arity(n)
            if name == "Stream" {
                throw fail(u, t.pos, .misplacedStream, "Stream is only allowed as the whole type of a definition")
            }
            let a = try args()
            switch name {
            case "Array": return SchemaNode(.array(a[0]))
            case "Map": return SchemaNode(.map(a[0]))
            case "Maybe": return SchemaNode(.maybe(a[0]))
            case "Secret": return SchemaNode(.secret(a[0]))
            default:
                return SchemaNode(
                    .variant(
                        VariantShape(
                            open: false,
                            cases: [
                                CaseType(tag: "Err", payload: .positional([a[0]]), deprecated: nil),
                                CaseType(tag: "Ok", payload: .positional([a[1]]), deprecated: nil),
                            ])))
            }
        }
        if let at = units[u].scope[name] {
            try arity(definition(at).params.count)
            let inst = try instance(at, args: try args(), at: u, pos: t.pos)
            references.append((inst, u, t.pos))
            return SchemaNode(.ref(inst))
        }
        if let time = units[u].std[name] {
            try arity(0)
            return SchemaNode(.time(time))
        }
        if let b = Builtin(rawValue: name) {
            try arity(0)
            return SchemaNode(.builtin(b))
        }
        throw fail(u, t.pos, .unknownType, unknownTypeMessage(name))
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
        for (u, unit) in units.enumerated() {
            for (d, def) in unit.file.types.enumerated() {
                let ref = DefRef(unit: u, def: d)
                guard let i = byKey[templateKey(ref)] else { continue }
                let inst = instances[i]
                if !def.params.isEmpty {
                    out[inst.id] = "\(def.name) takes type parameters: a codec is for a named type without parameters"
                } else if inst.stream {
                    var item = "its items' type"
                    if case .ref(let body) = inst.body.kind { item = body.name }
                    out[inst.id] = "\(def.name) is a Stream: set the codec for \(item)"
                }
            }
        }
        return out
    }
}
