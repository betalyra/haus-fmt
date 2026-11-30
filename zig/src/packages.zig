//! Schema imports of packages and files (spec §13.3) and the package layer
//! (spec/packages.md 0.2): building a schema from an entry file, finding
//! the packages it imports among the official packages built in
//! (`official.zig`), the packages given as values (`Package`: plain data,
//! or a library's bundle with its rules) and those given explicitly
//! (directories, folders of packages and file trees given in code), with
//! the checks of §13.3 (the root, manifests, links, spelling, versions,
//! duplicates, cycles, limits) and of the package layer (an official
//! package can't be replaced; the manifests' `rules` fields; the packages'
//! rules the program implements, `missing-rule`; shape-only packages).
//!
//! A build reads the packages it is given lazily, as imports reach them:
//! the reading and the compiling of packages.md §2 ("Reading is separate
//! from compiling") are one call here, `build`, which reads only the files
//! of the packages and schema files the schema reaches (and the manifests
//! of a folder's subdirectories).
//!
//! This binding belongs to no package manager's ecosystem: it never looks
//! in `node_modules` (spec §13.3, "Installed packages"), and so never reads
//! a project's `package.json` either. Packages are the ones given.
//!
//! Every file is read at most once, by its real path, and is a regular
//! file opened without following a link at its last name and without
//! blocking (`files.zig`). Every name the build looks up (the names of a
//! relative import, `package.haus`, `schema.haus`, `package.json`) is
//! matched against its directory's listing, spelled exactly. Only the
//! entry file and the `root` option are resolved to real paths (they may
//! be reached through links); a relative import follows no link anywhere
//! on its path. Messages show paths relative to the build's root, never
//! absolute ones.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const errors = @import("errors.zig");
const Code = errors.Code;
const Diagnostic = errors.Diagnostic;
const Error = errors.Error;
const schema_mod = @import("schema.zig");
const Schema = schema_mod.Schema;
const Module = schema_mod.Module;
const decoding = @import("decode.zig");
const json = @import("json.zig");
const files = @import("files.zig");
const Read = files.Read;
const rules_mod = @import("rules.zig");
const Rule = rules_mod.Rule;
const official = @import("official.zig");
const Value = @import("value.zig").Value;

/// A package given as a value (packages.md §3): its manifest's text and its
/// schema's text, checked as a package read from a directory is, except for
/// what concerns files (no links, no `rules/` documents, no
/// `package.json`). A library that publishes a schema package exports one
/// as its **bundle**, with the implementations of the package's rules in
/// Zig (`rules`) and the bundles of the packages its schema imports
/// (`imports`, its direct dependencies). A bundle never carries an official
/// package: a schema that imports one names it, and the built-in one is
/// used.
///
///     pub const bundle: haus.Package = .{
///         .manifest = @embedFile("package.haus"),
///         .schema = @embedFile("schema.haus"),
///         .rules = &.{&ulid},
///         .imports = &.{&other_lib.bundle},
///     };
pub const Package = struct {
    manifest: []const u8,
    schema: []const u8,
    /// The implementations of the package's rules, one per type its
    /// manifest's `rules` field names (`Rule.type_id`).
    rules: []const *const Rule = &.{},
    /// The bundles of the packages its schema imports.
    imports: []const *const Package = &.{},

    /// A package value from plain data: a manifest text and a schema text,
    /// from anywhere (a file, a database, memory). It carries no rule.
    pub fn make(manifest: []const u8, schema: []const u8) Package {
        return .{ .manifest = manifest, .schema = schema };
    }
};

pub const Options = struct {
    /// Packages given as values (packages.md §3), with the bundles they
    /// hold (`Package.imports`).
    values: []const *const Package = &.{},
    /// The packages the program takes shape-only, by name (packages.md §7,
    /// `Package.shapeOnly`): their rules are not checked, their values are
    /// checked for their shape only, and `missing-rule` is not reported for
    /// them. The official packages too. A broken `rules` field is reported
    /// all the same.
    shape_only: []const []const u8 = &.{},
    /// Rules the program supplies (packages.md §7, `Package.withRule`), for
    /// types whose package's `rules` field names a rule. A rule supplied
    /// for a type the field gives no rule, or with another name than the
    /// field's, is a mistake of the configuration (`error.Configuration`).
    /// The official packages' rules are built in and can't be supplied.
    rules: []const *const Rule = &.{},
    /// Where a mistake of the program's configuration is described, when
    /// `build` fails with `error.Configuration`.
    configuration: ?*errors.Configuration = null,
    /// Packages given by their directory: used instead of any other one
    /// with the same name.
    packages: []const []const u8 = &.{},
    /// Packages given as file trees provided by code (spec §13.3,
    /// `packages.explicit.file-tree`), the same as `packages` otherwise.
    trees: []const Tree = &.{},
    /// Folders whose subdirectories with a `package.haus` are packages.
    folders: []const []const u8 = &.{},
    /// The build's root (spec §13.3, "The root"): a directory that contains
    /// the entry file. Relative imports stay inside it. A relative `root`
    /// is relative to the entry file's real directory (`".."` is the
    /// directory above it), whatever the working directory. Without it,
    /// the root is the directory of the entry file's real path.
    root: ?[]const u8 = null,
    /// Check a manifest's version against its `package.json` (SHOULD).
    check_versions: bool = true,
    max_manifest: usize = 64 * 1024,
    max_file: usize = 1024 * 1024,
    max_folder_entries: usize = 4096,
    max_schema_files: usize = 256,
    diagnostic: ?*Diagnostic = null,
};

/// A package given as a read-only tree of files that code provides (spec
/// §13.3, `packages.explicit.file-tree`), so that a schema package can ship
/// inside a Zig package: files embedded in the program (`@embedFile`), or
/// a directory handle, such as a build dependency's directory. The tree is
/// a package under the rules of a directory: its `package.haus` and
/// `schema.haus` (and a `package.json` beside them for the version check),
/// spelled exactly, regular files and no links, within the limits.
pub const Tree = struct {
    /// How messages name the package (`@acme/orders (embedded)`).
    shown: []const u8,
    source: Source,

    pub const File = struct { name: []const u8, bytes: []const u8 };

    pub const Source = union(enum) {
        /// The files of the package by their exact names: `package.haus`,
        /// `schema.haus`, `package.json`, and the rules' documents as
        /// `rules/<name>.md`. Such a tree can't hold links.
        files: []const File,
        /// A directory: its files are read as a package directory's are,
        /// without following links. It must have been opened with
        /// `.iterate = true`, and stays open while the build runs.
        dir: Io.Dir,
    };
};

/// A package of a build: read from files, given as a value, or built in.
const Pkg = struct {
    /// The real path of its directory; for a tree, a value or an official
    /// package, a name of its own.
    dir: []const u8,
    /// The tree its files come from, if it was given as one.
    tree: ?*const Tree = null,
    origin: enum { files, value, official } = .files,
    /// How it was given, for messages (`schemas/broken`).
    shown: []const u8,
    name: []const u8,
    version: []const u8,
    manifest: []const u8,
    /// The manifest's `rules` field, as written (checked when reached).
    rules_field: ?Value = null,
    schema_text: ?[]const u8 = null,
    explicit: bool = false,
    schema: ?*Schema = null,
    /// The rules a bundle carries.
    carried: []const *const Rule = &.{},
};

const FileState = struct {
    schema: ?*Schema = null,
    loading: bool = true,
};

/// The importing file, for the resolver.
const Importer = struct {
    build: *Build,
    real: []const u8,
    package: ?*Pkg,
};

const Names = std.StringHashMapUnmanaged(void);

/// A schema built from an entry file and what it imports.
pub const Build = struct {
    gpa: Allocator,
    io: Io,
    arena_state: std.heap.ArenaAllocator,
    options: Options,
    root: *Schema = undefined,
    /// The real path of the build's root directory.
    root_dir: []const u8 = "",
    files: std.StringHashMapUnmanaged(*FileState) = .empty,
    schema_files: usize = 0,
    /// Packages by the real path of their directory.
    by_dir: std.StringHashMapUnmanaged(*Pkg) = .empty,
    /// The first package of each name that was used.
    by_name: std.StringHashMapUnmanaged(*Pkg) = .empty,
    explicit: std.StringHashMapUnmanaged(*Pkg) = .empty,
    folder: std.StringHashMapUnmanaged(*Pkg) = .empty,
    /// Folder subdirectories whose manifest can't be read: named when an
    /// import isn't found.
    skipped: std.ArrayList([]const u8) = .empty,
    /// What each directory lists (null: it can't be listed), read once.
    listings: std.StringHashMapUnmanaged(?Names) = .empty,
    schemas: std.ArrayList(*Schema) = .empty,
    /// The application's schema files (no package's).
    app: std.ArrayList(*Schema) = .empty,
    /// The packages given as values, each once.
    values_seen: std.AutoArrayHashMapUnmanaged(*const Package, void) = .empty,

    fn arena(b: *Build) Allocator {
        return b.arena_state.allocator();
    }

    pub fn deinit(b: *Build) void {
        for (b.schemas.items) |s| s.deinit();
        b.schemas.deinit(b.gpa);
        const gpa = b.gpa;
        b.arena_state.deinit();
        gpa.destroy(b);
    }

    /// The `unused-codec` warnings for `codecs` with this build (spec
    /// §13.4): the codecs whose id is no type of the prelude, a standard
    /// module, or the build's files and packages.
    pub fn unusedCodecs(b: *const Build, out_arena: Allocator, codecs: *const decoding.Codecs) Allocator.Error![]const decoding.CodecWarning {
        const list = try out_arena.alloc(*const Schema, b.schemas.items.len);
        for (b.schemas.items, list) |s, *slot| slot.* = s;
        return decoding.unusedCodecs(out_arena, codecs, list);
    }

    /// A set of codecs for this build (spec §13.4, packages.md §7): one per
    /// id (`error.DuplicateCodec`), none for a generic type or a `Stream`
    /// (`error.Configuration`, with the message in `conf`). Free it with
    /// `deinit(gpa)`. `unusedCodecs` gives the warnings about it.
    pub fn makeCodecs(b: *const Build, gpa: Allocator, list: []const *const decoding.AnyCodec, conf: ?*errors.Configuration) (decoding.Codecs.InitError || error{Configuration})!decoding.Codecs {
        var cs = try decoding.Codecs.init(gpa, list);
        errdefer cs.deinit(gpa);
        const all = try gpa.alloc(*const Schema, b.schemas.items.len);
        defer gpa.free(all);
        for (b.schemas.items, all) |s, *slot| slot.* = s;
        try cs.check(gpa, all, conf);
        return cs;
    }

    /// Every package the schema reaches, as `name@version`, sorted.
    pub fn packageList(b: *Build, out_arena: Allocator) Allocator.Error![]const []const u8 {
        var set: std.StringArrayHashMapUnmanaged(void) = .empty;
        var it = b.by_dir.valueIterator();
        while (it.next()) |p| if (p.*.schema != null) {
            try set.put(out_arena, try std.fmt.allocPrint(out_arena, "{s}@{s}", .{ p.*.name, p.*.version }), {});
        };
        const list = try out_arena.dupe([]const u8, set.keys());
        std.sort.pdq([]const u8, list, {}, struct {
            fn less(_: void, x: []const u8, y: []const u8) bool {
                return std.mem.order(u8, x, y) == .lt;
            }
        }.less);
        return list;
    }

    fn fail(b: *Build, code: Code, comptime fmt: []const u8, args: anytype) Error {
        if (b.options.diagnostic) |d| {
            d.set(code, fmt, args);
            d.line = 0;
            d.column = 0;
            d.offset = 0;
        }
        return error.Haus;
    }

    fn quote(b: *Build, text: []const u8) []const u8 {
        const buf = b.arena().alloc(u8, 256) catch return "…";
        return errors.quoteText(buf, text);
    }

    /// A path with `\` written as `/`, for messages.
    fn shownPath(b: *Build, p: []const u8) []const u8 {
        const out = b.arena().dupe(u8, p) catch return p;
        for (out) |*c| if (c.* == '\\') {
            c.* = '/';
        };
        return out;
    }

    /// A path for messages: relative to the build's root (`../vendor/x`
    /// for one outside it), never absolute (spec §13.3, "The root"). A
    /// relative path given that doesn't exist is shown as given.
    fn display(b: *Build, path: []const u8) []const u8 {
        const abs = b.realPath(path) orelse (if (std.fs.path.isAbsolute(path)) path else return b.shownPath(path));
        return b.displayReal(abs);
    }

    /// `display` of a path that is real already: nothing is looked at.
    fn displayReal(b: *Build, abs: []const u8) []const u8 {
        const rel = std.fs.path.relativeAlloc(b.arena(), b.root_dir, null, b.root_dir, abs) catch return b.shownPath(std.fs.path.basename(abs));
        return b.shownPath(if (rel.len == 0) "." else rel);
    }

    // ── files ────────────────────────────────────────────────

    fn realPath(b: *Build, path: []const u8) ?[]const u8 {
        const r = Io.Dir.cwd().realPathFileAlloc(b.io, path, b.arena()) catch return null;
        return r;
    }

    fn isDirectory(b: *Build, path: []const u8) bool {
        const st = Io.Dir.cwd().statFile(b.io, path, .{}) catch return false;
        return st.kind == .directory;
    }

    /// What the directory `dir` lists, read once; null if it can't be
    /// listed.
    fn listing(b: *Build, dir: []const u8) Error!?Names {
        const gop = try b.listings.getOrPut(b.arena(), dir);
        if (!gop.found_existing) {
            gop.key_ptr.* = try b.arena().dupe(u8, dir);
            gop.value_ptr.* = try files.list(b.io, b.arena(), Io.Dir.cwd(), dir);
        }
        return gop.value_ptr.*;
    }

    /// Whether the directory `dir` lists an entry spelled exactly `name`.
    /// A directory that can't be listed lists nothing (spec §13.3,
    /// "Spelling").
    fn listed(b: *Build, dir: []const u8, name: []const u8) Error!bool {
        const names = try b.listing(dir) orelse return false;
        return names.contains(name);
    }

    /// Reads the file `name` of the real directory `dir`: listed with that
    /// spelling, a regular file, not a link.
    fn readIn(b: *Build, dir: []const u8, name: []const u8, limit: usize) Error!Read {
        if (!try b.listed(dir, name)) return .missing;
        const path = try std.fs.path.join(b.arena(), &.{ dir, name });
        return files.readRegular(b.io, b.arena(), Io.Dir.cwd(), path, limit);
    }

    /// Reads a file of a package (`package.haus`, `schema.haus`,
    /// `package.json`), from its directory or its tree.
    fn readPackageFile(b: *Build, p: *const Pkg, name: []const u8, limit: usize) Error!Read {
        // A value or a built-in package has no files but its texts.
        if (p.origin != .files) return .missing;
        const tree = p.tree orelse return b.readIn(p.dir, name, limit);
        return b.readTreeFile(tree, name, limit);
    }

    fn readTreeFile(b: *Build, tree: *const Tree, name: []const u8, limit: usize) Error!Read {
        switch (tree.source) {
            .files => |list| {
                for (list) |f| if (std.mem.eql(u8, f.name, name)) {
                    if (f.bytes.len > limit) return .too_large;
                    return .{ .bytes = f.bytes };
                };
                return .missing;
            },
            .dir => |dir| {
                const names = try files.list(b.io, b.arena(), dir, ".") orelse return .missing;
                if (!names.contains(name)) return .missing;
                return files.readRegular(b.io, b.arena(), dir, name, limit);
            },
        }
    }

    // ── schema files ─────────────────────────────────────────

    fn loadFile(b: *Build, real: []const u8, package: ?*Pkg, text: []const u8) Error!*Schema {
        if (b.files.get(real)) |st| {
            if (st.loading) return b.fail(.@"import-cycle", "import cycle: {s} imports itself, directly or not", .{b.quote(std.fs.path.basename(real))});
            return st.schema.?;
        }
        b.schema_files += 1;
        if (b.schema_files > b.options.max_schema_files) return b.fail(.@"too-many-files", "the schema imports more than {d} schema files", .{b.options.max_schema_files});
        const st = try b.arena().create(FileState);
        st.* = .{};
        try b.files.put(b.arena(), real, st);
        const importer = try b.arena().create(Importer);
        importer.* = .{ .build = b, .real = real, .package = package };
        // The ids of its types (§13.3, "Identity"): a package's name and
        // major version, or `./` and the file's path from the root, which
        // has no `@` at its start, so it never has a package's form.
        const module = if (package) |p|
            try std.fmt.allocPrint(b.arena(), "{s}@{s}", .{ p.name, p.version[0 .. std.mem.indexOfScalar(u8, p.version, '.') orelse p.version.len] })
        else
            try std.fmt.allocPrint(b.arena(), "./{s}", .{b.displayReal(real)});
        const s = try schema_mod.load(b.gpa, text, .{
            .diagnostic = b.options.diagnostic,
            .resolver = .{ .context = importer, .resolve = resolve },
            .module = module,
        });
        b.schemas.append(b.gpa, s) catch |e| {
            s.deinit();
            return e;
        };
        st.schema = s;
        st.loading = false;
        if (package == null) try b.app.append(b.arena(), s);
        return s;
    }

    fn resolve(context: *anyopaque, _: ?*const Schema, module: Module, _: ?*Diagnostic) Error!*const Schema {
        const imp: *Importer = @ptrCast(@alignCast(context));
        const b = imp.build;
        return switch (module) {
            .file => |rel| b.resolveFile(imp, rel),
            .package => |p| b.resolvePackage(p.name, p.major),
            .std => unreachable,
        };
    }

    /// `import ./x`: the file `x.schema.haus` next to the importing file,
    /// inside the build's root (spec §13.3, "Resolution" and "The root").
    /// The path is a valid `path` of the grammar (the schema reader checked
    /// it): `..` names only at its start, then names. The checks come in
    /// the order of `packages.relative.check-order`: `..` names above the
    /// root, the walk down the names, a target in a package's directory,
    /// then opening the file.
    fn resolveFile(b: *Build, imp: *Importer, rel: []const u8) Error!*const Schema {
        // Only a package's own `schema.haus` imports no files.
        if (imp.package) |p| {
            return b.fail(.@"package-path", "the package {s} imports a file ({s}): a package imports other packages by name", .{ b.quote(p.name), b.quote(rel) });
        }
        const from = b.quote(b.displayReal(imp.real));
        // The `..` names first, on the importing file's real directory
        // alone (it has no links): one that goes above the root looks at
        // nothing.
        var dir: []const u8 = std.fs.path.dirname(imp.real) orelse imp.real;
        var rest = rel;
        if (std.mem.startsWith(u8, rest, "./")) {
            rest = rest[2..];
        } else while (std.mem.startsWith(u8, rest, "../")) {
            rest = rest[3..];
            dir = std.fs.path.dirname(dir) orelse dir;
        }
        if (!within(b.root_dir, dir)) {
            return b.fail(.@"import-outside-root", "{s} imports {s}, which goes above the build's root", .{ from, b.quote(rel) });
        }
        // The walk down the names: each listed by its directory with that
        // spelling, none a link (not followed: nothing behind one is looked
        // at), each but the last a directory. The path reached is real, and
        // inside the root.
        var names = std.mem.splitScalar(u8, rest, '/');
        while (names.next()) |part| {
            const last = names.peek() == null;
            const name = if (last) try std.fmt.allocPrint(b.arena(), "{s}.schema.haus", .{part}) else part;
            if (!try b.listed(dir, name)) return b.fail(.@"import-not-found", "{s} imports {s}, which isn't found (no file spelled so)", .{ from, b.quote(rel) });
            const path = try std.fs.path.join(b.arena(), &.{ dir, name });
            const kind = files.kindAt(b.io, Io.Dir.cwd(), path) orelse return b.fail(.@"import-not-found", "{s} imports {s}, which isn't found", .{ from, b.quote(rel) });
            switch (kind) {
                .link => return b.fail(.@"import-not-found", "{s} imports {s}, in which {s} is a symbolic link; a relative import follows no link, and nothing behind it is read", .{ from, b.quote(rel), b.quote(name) }),
                .directory => {},
                .file, .other => if (!last) return b.fail(.@"import-not-found", "{s} imports {s}, which isn't found ({s} is not a directory)", .{ from, b.quote(rel), b.quote(name) }),
            }
            dir = path;
        }
        const real = dir;
        try b.checkOutsidePackages(real, from, rel);
        // The path has no links: its last name is opened, not followed.
        const text = switch (try files.readRegular(b.io, b.arena(), Io.Dir.cwd(), real, b.options.max_file)) {
            .bytes => |t| t,
            .too_large => return b.fail(.@"file-too-large", "{s} imports {s}, which is larger than {d} bytes; it is not read", .{ from, b.quote(rel), b.options.max_file }),
            else => return b.fail(.@"import-not-found", "{s} imports {s}, which is not a regular file; it is not read", .{ from, b.quote(rel) }),
        };
        return b.loadFile(real, null, text);
    }

    /// A relative import doesn't reach into a package's directory (spec
    /// §13.3, "Imports"): the directories from the target's up to the
    /// build's root, the root included, nearest first, each a package's
    /// when it lists `package.haus`. One that can't be listed can't show
    /// whether it is a package's: the import fails (it fails closed).
    fn checkOutsidePackages(b: *Build, target: []const u8, from: []const u8, rel: []const u8) Error!void {
        var dir = std.fs.path.dirname(target);
        while (dir) |d| : (dir = std.fs.path.dirname(d)) {
            if (!within(b.root_dir, d)) return;
            const names = try b.listing(d) orelse return b.fail(.@"import-not-found", "{s} imports {s}, and whether {s} is a package's directory can't be checked (it can't be listed); it is not read", .{ from, b.quote(rel), b.quote(b.displayReal(d)) });
            if (names.contains("package.haus")) return b.fail(.@"package-path", "{s} imports {s}, a file in the package directory {s}: import the package by name", .{ from, b.quote(rel), b.quote(b.displayReal(d)) });
        }
    }

    // ── packages ─────────────────────────────────────────────

    fn resolvePackage(b: *Build, name: []const u8, major: ?[]const u8) Error!*const Schema {
        const p = try b.findPackage(name);
        if (major) |m| {
            const have = p.version[0 .. std.mem.indexOfScalar(u8, p.version, '.') orelse p.version.len];
            if (!std.mem.eql(u8, have, m)) return b.fail(.@"import-version", "{s}@{s} is imported, and {s} is given", .{ b.quote(name), m, p.version });
        }
        try b.register(p);
        if (p.schema) |s| return s;
        const text = p.schema_text orelse try b.readSchemaText(p);
        p.schema_text = text;
        try b.checkIdentical(p);
        const s = try b.loadFile(try std.fs.path.join(b.arena(), &.{ p.dir, "schema.haus" }), p, text);
        p.schema = s;
        return s;
    }

    /// Reads the `schema.haus` of a package read from files.
    fn readSchemaText(b: *Build, p: *Pkg) Error![]const u8 {
        return switch (try b.readPackageFile(p, "schema.haus", b.options.max_file)) {
            .bytes => |t| t,
            .too_large => b.fail(.@"file-too-large", "the schema.haus of {s} is larger than {d} bytes", .{ b.quote(p.name), b.options.max_file }),
            .missing => b.fail(.@"import-not-found", "the package {s} has no schema.haus", .{b.quote(p.name)}),
            .link, .not_regular => b.fail(.@"package-path", "the schema.haus of {s} is a link or not a regular file: it is not read", .{b.quote(p.name)}),
        };
    }

    /// The package an import of `name` means: an official package, built
    /// in (a copy given is byte for byte the same, `checkOfficialCopies`),
    /// else one given by its directory (or as a tree, or a value), else one
    /// found in a folder given.
    fn findPackage(b: *Build, name: []const u8) Error!*Pkg {
        if (official.byName(name)) |o| return b.builtIn(o);
        if (b.explicit.get(name)) |p| return p;
        if (b.folder.get(name)) |p| return p;
        if (b.skipped.items.len > 0) {
            var list: std.ArrayList(u8) = .empty;
            for (b.skipped.items, 0..) |s, i| {
                if (i > 0) try list.appendSlice(b.arena(), ", ");
                try list.appendSlice(b.arena(), b.quote(s));
            }
            return b.fail(.@"import-not-found", "{s} is not given (manifests that can't be read: {s})", .{ b.quote(name), list.items });
        }
        return b.fail(.@"import-not-found", "{s} is not given", .{b.quote(name)});
    }

    /// Two packages with one name: one package if their manifests and
    /// schemas are byte for byte the same, else `duplicate-package`.
    fn sameOrDuplicate(b: *Build, a: *Pkg, c: *Pkg) Error!void {
        if (a == c or std.mem.eql(u8, a.dir, c.dir)) return;
        if (std.mem.eql(u8, a.manifest, c.manifest)) {
            const ta = try b.schemaText(a);
            const tc = try b.schemaText(c);
            if (ta != null and tc != null and std.mem.eql(u8, ta.?, tc.?)) return;
        }
        return b.fail(.@"duplicate-package", "two packages named {s}: {s} and {s}", .{ b.quote(a.name), b.quote(a.version), b.quote(c.version) });
    }

    fn schemaText(b: *Build, p: *Pkg) Error!?[]const u8 {
        if (p.schema_text) |t| return t;
        return switch (try b.readPackageFile(p, "schema.haus", b.options.max_file)) {
            .bytes => |t| blk: {
                p.schema_text = t;
                break :blk t;
            },
            else => null,
        };
    }

    fn register(b: *Build, p: *Pkg) Error!void {
        const gop = try b.by_name.getOrPut(b.arena(), p.name);
        if (!gop.found_existing) gop.value_ptr.* = p;
    }

    fn checkIdentical(b: *Build, p: *Pkg) Error!void {
        const first = b.by_name.get(p.name) orelse return;
        try b.sameOrDuplicate(first, p);
    }

    /// Reads the package in `dir` (a real path, or a tree's own name with
    /// `tree`); `shown` for messages.
    fn openPackage(b: *Build, dir: []const u8, tree: ?*const Tree, shown: []const u8) Error!*Pkg {
        if (b.by_dir.get(dir)) |p| return p;
        const p = try b.arena().create(Pkg);
        p.* = .{ .dir = dir, .tree = tree, .shown = shown, .name = "", .version = "", .manifest = "" };
        const manifest = switch (try b.readPackageFile(p, "package.haus", b.options.max_manifest)) {
            .bytes => |t| t,
            .too_large => return b.fail(.@"package-manifest", "the package.haus of {s} is larger than {d} bytes", .{ b.quote(shown), b.options.max_manifest }),
            .missing => return b.fail(.@"import-not-found", "{s} has no package.haus", .{b.quote(shown)}),
            .link, .not_regular => return b.fail(.@"package-path", "the package.haus of {s} is a link or not a regular file: it is not read", .{b.quote(shown)}),
        };
        try b.setManifest(p, manifest);
        if (b.options.check_versions) try b.checkVersionBeside(p);
        try b.by_dir.put(b.arena(), dir, p);
        return p;
    }

    fn setManifest(b: *Build, p: *Pkg, manifest: []const u8) Error!void {
        const m = parseManifest(b.arena(), manifest) orelse return b.fail(.@"package-manifest", "the package.haus of {s} is not a valid manifest {{ name: \"@org/name\", version: \"1.2.0\" }}", .{b.quote(p.shown)});
        p.name = m.name;
        p.version = m.version;
        p.rules_field = m.rules;
        p.manifest = manifest;
    }

    /// A package given as a value (packages.md §3), and the bundles it
    /// holds, each once: checked as a package read from files, except for
    /// what concerns files.
    fn addValue(b: *Build, v: *const Package) Error!void {
        const gop = try b.values_seen.getOrPut(b.arena(), v);
        if (gop.found_existing) return;
        const p = try b.arena().create(Pkg);
        const index = b.values_seen.count();
        p.* = .{ .dir = try std.fmt.allocPrint(b.arena(), "<value {d}>", .{index}), .origin = .value, .shown = "", .name = "", .version = "", .manifest = "", .carried = v.rules };
        if (v.manifest.len > b.options.max_manifest) return b.fail(.@"package-manifest", "the manifest of a package given as a value is larger than {d} bytes", .{b.options.max_manifest});
        p.shown = "a package given as a value";
        try b.setManifest(p, v.manifest);
        p.shown = try std.fmt.allocPrint(b.arena(), "{s} (a value)", .{p.name});
        if (v.schema.len > b.options.max_file) return b.fail(.@"file-too-large", "the schema of {s} is larger than {d} bytes", .{ b.quote(p.name), b.options.max_file });
        p.schema_text = v.schema;
        try b.by_dir.put(b.arena(), p.dir, p);
        try b.addExplicit(p);
        for (v.imports) |dep| try b.addValue(dep);
    }

    /// The official package `o`, built in (packages.md §3).
    fn builtIn(b: *Build, o: *const official.File) Error!*Pkg {
        const dir = try std.fmt.allocPrint(b.arena(), "<official {s}>", .{o.name});
        if (b.by_dir.get(dir)) |p| return p;
        const p = try b.arena().create(Pkg);
        p.* = .{ .dir = dir, .origin = .official, .shown = o.name, .name = "", .version = "", .manifest = "", .schema_text = o.schema };
        try b.setManifest(p, o.manifest);
        try b.by_dir.put(b.arena(), dir, p);
        return p;
    }

    /// An official package can't be replaced (packages.md §3): a package
    /// given with an official package's name, as a value, by its directory
    /// or found in a folder, must be byte for byte the built-in one, its
    /// manifest and its schema, whether a schema imports it or not.
    fn checkOfficialCopies(b: *Build) Error!void {
        for ([_]*std.StringHashMapUnmanaged(*Pkg){ &b.explicit, &b.folder }) |map| {
            for (official.all) |o| {
                const p = map.get(o.name) orelse continue;
                const text = p.schema_text orelse try b.readSchemaText(p);
                p.schema_text = text;
                if (!std.mem.eql(u8, p.manifest, o.manifest) or !std.mem.eql(u8, text, o.schema)) {
                    return b.fail(.@"duplicate-package", "two packages named {s}: the official one built in ({s}) and {s}, which differs from it; an official package can't be replaced", .{ b.quote(o.name), b.quote(b.builtInVersion(o)), b.quote(p.shown) });
                }
            }
        }
    }

    fn builtInVersion(b: *Build, o: *const official.File) []const u8 {
        const m = parseManifest(b.arena(), o.manifest) orelse return "";
        return m.version;
    }

    /// The version of a `package.json` beside the manifest, read leniently
    /// (spec §13.3, "Package versions"): one that can't be read (a link,
    /// not a regular file, too large, not JSON) is ignored; one whose
    /// `version` is a string other than the manifest's is `package-version`.
    fn checkVersionBeside(b: *Build, p: *Pkg) Error!void {
        const bytes = switch (try b.readPackageFile(p, "package.json", b.options.max_file)) {
            .bytes => |t| t,
            else => return,
        };
        const j = json.parse(b.arena(), b.gpa, bytes, 512, .{}) catch return;
        if (j.get("version")) |ver| if (ver == .string) {
            if (!std.mem.eql(u8, ver.string, p.version)) {
                if (validSemver(ver.string)) return b.fail(.@"package-version", "the package.haus of {s} says {s}, its package.json {s}", .{ b.quote(p.name), b.quote(p.version), b.quote(ver.string) });
                return b.fail(.@"package-version", "the package.haus of {s} says {s}, its package.json another version that isn't a valid version", .{ b.quote(p.name), b.quote(p.version) });
            }
        };
    }

    // ── packages' rules (packages.md §4, §6, §7) ────────────

    /// The packages the schema reaches, sorted by name.
    fn reachedPackages(b: *Build) Error![]const *Pkg {
        var list: std.ArrayList(*Pkg) = .empty;
        var it = b.by_dir.valueIterator();
        while (it.next()) |p| if (p.*.schema != null) try list.append(b.arena(), p.*);
        std.sort.pdq(*Pkg, list.items, {}, struct {
            fn less(_: void, x: *Pkg, y: *Pkg) bool {
                return std.mem.order(u8, x.name, y.name) == .lt;
            }
        }.less);
        return list.items;
    }

    /// The manifest's `rules` field of a reached package (packages.md §4):
    /// a record from a type's name to its rule's name, each type defined
    /// in the package's schema without parameters and not as a `Stream`,
    /// each name of the form `[a-z][a-z0-9-]*`, and for a package read
    /// from files its document `rules/<name>.md`, a regular file.
    fn checkRulesField(b: *Build, p: *Pkg) Error!void {
        const field = p.rules_field orelse return;
        const name = b.quote(p.name);
        if (field != .record) return b.fail(.@"package-manifest", "the rules field of {s} is not a record from a type's name to its rule's name", .{name});
        const s = p.schema.?;
        for (field.record) |f| {
            const ty = b.quote(f.key);
            if (f.value != .string) return b.fail(.@"package-manifest", "the rules field of {s} gives {s} something other than a rule's name (a string)", .{ name, ty });
            const def = s.get(f.key) orelse return b.fail(.@"package-manifest", "the rules field of {s} names {s}, which its schema.haus doesn't define", .{ name, ty });
            if (def.params.len > 0) return b.fail(.@"package-manifest", "the rules field of {s} names {s}, a generic type: a rule decides on one value of a type without parameters", .{ name, ty });
            if (def.stream) return b.fail(.@"package-manifest", "the rules field of {s} names {s}, a Stream, which is no value of its own", .{ name, ty });
            const rule = f.value.string;
            if (!validRuleName(rule)) return b.fail(.@"package-manifest", "the rules field of {s} gives {s} the rule {s}: a rule's name has the form [a-z][a-z0-9-]*", .{ name, ty, b.quote(rule) });
            if (p.origin == .files and !try b.hasRuleDocument(p, rule)) {
                return b.fail(.@"package-manifest", "the rules field of {s} gives {s} the rule {s}, and the package has no rules/{s}.md (a regular file, not a link)", .{ name, ty, b.quote(rule), rule });
            }
        }
    }

    /// Whether a package read from files has `rules/<rule>.md`, spelled so,
    /// as a regular file (not a link). The file is looked at, not read.
    fn hasRuleDocument(b: *Build, p: *Pkg, rule: []const u8) Error!bool {
        const doc = try std.fmt.allocPrint(b.arena(), "{s}.md", .{rule});
        if (p.tree) |tree| switch (tree.source) {
            .files => |list| {
                const want = try std.fmt.allocPrint(b.arena(), "rules/{s}", .{doc});
                for (list) |f| if (std.mem.eql(u8, f.name, want)) return true;
                return false;
            },
            .dir => |dir| {
                if (files.kindAt(b.io, dir, "rules") != .directory) return false;
                const names = try files.list(b.io, b.arena(), dir, "rules") orelse return false;
                if (!names.contains(doc)) return false;
                return files.kindAt(b.io, dir, try std.fs.path.join(b.arena(), &.{ "rules", doc })) == .file;
            },
        };
        if (!try b.listed(p.dir, "rules")) return false;
        const rules_dir = try std.fs.path.join(b.arena(), &.{ p.dir, "rules" });
        if (files.kindAt(b.io, Io.Dir.cwd(), rules_dir) != .directory) return false;
        if (!try b.listed(rules_dir, doc)) return false;
        return files.kindAt(b.io, Io.Dir.cwd(), try std.fs.path.join(b.arena(), &.{ rules_dir, doc })) == .file;
    }

    fn shapeOnly(b: *const Build, name: []const u8) bool {
        for (b.options.shape_only) |n| if (std.mem.eql(u8, n, name)) return true;
        return false;
    }

    /// The rule's name the `rules` field of `p` gives the type `type_name`.
    fn ruleOf(p: *const Pkg, type_name: []const u8) ?[]const u8 {
        const field = p.rules_field orelse return null;
        for (field.record) |f| if (std.mem.eql(u8, f.key, type_name)) return f.value.string;
        return null;
    }

    /// Sets the rule of every type of every reached package (packages.md
    /// §6, §7): none for a package taken shape-only; else, for each type
    /// its `rules` field names, the official package's built-in rule, or
    /// the one the program supplies (`Options.rules`), or the one its
    /// bundle carries. The rules the program supplies are checked against
    /// the fields (`error.Configuration`). Then `missing-rule`, once, for
    /// the reached types with a rule and no implementation.
    fn wireRules(b: *Build, reached: []const *Pkg) BuildError!void {
        // The rules the program supplies: each for a type its package's
        // field gives that rule (a package the schema reaches; one it
        // doesn't reach is not compiled, and its rule never runs).
        for (b.options.rules) |r| {
            const hash = std.mem.lastIndexOfScalar(u8, r.type_id, '#') orelse return errors.Configuration.fail(b.options.configuration, "a rule is supplied for {s}, which is no type id", .{r.type_id});
            for (reached) |p| {
                const s = p.schema.?;
                if (!std.mem.eql(u8, s.module, r.type_id[0..hash])) continue;
                const type_name = r.type_id[hash + 1 ..];
                if (p.origin == .official) return errors.Configuration.fail(b.options.configuration, "a rule is supplied for {s}: the rules of the official package {s} are built in (take it shape-only to check its values yourself)", .{ r.type_id, p.name });
                const want = ruleOf(p, type_name) orelse return errors.Configuration.fail(b.options.configuration, "a rule is supplied for {s}, but the rules field of {s} gives {s} no rule", .{ r.type_id, p.name, type_name });
                if (r.name.len > 0 and !std.mem.eql(u8, r.name, want)) return errors.Configuration.fail(b.options.configuration, "the rule supplied for {s} is named {s}, and the rules field of {s} names {s}", .{ r.type_id, r.name, p.name, want });
            }
        }
        // A bundle's rules: each for a type its field gives a rule.
        for (reached) |p| for (p.carried) |r| {
            const hash = std.mem.lastIndexOfScalar(u8, r.type_id, '#') orelse r.type_id.len;
            const type_name = if (hash < r.type_id.len) r.type_id[hash + 1 ..] else "";
            if (!std.mem.eql(u8, r.type_id[0..hash], p.schema.?.module) or ruleOf(p, type_name) == null) {
                return errors.Configuration.fail(b.options.configuration, "the bundle of {s} carries a rule for {s}, a type its rules field gives no rule", .{ p.name, r.type_id });
            }
        };
        for (reached) |p| {
            const s = p.schema.?;
            for (s.defs) |def| {
                def.rule = null;
                if (b.shapeOnly(p.name)) continue;
                const rule_name = ruleOf(p, def.name) orelse continue;
                const impl: ?*const Rule = switch (p.origin) {
                    .official => rules_mod.builtIn(def.id),
                    else => b.supplied(def.id) orelse carriedRule(p, def.id),
                };
                const r = impl orelse continue;
                // Named as the field names it, whatever the implementation says.
                const wired = try b.arena().create(Rule);
                wired.* = .{ .type_id = def.id, .name = rule_name, .check = r.check, .context = r.context };
                def.rule = wired;
            }
        }
        try b.checkMissing(reached);
    }

    fn supplied(b: *const Build, type_id: []const u8) ?*const Rule {
        for (b.options.rules) |r| if (std.mem.eql(u8, r.type_id, type_id)) return r;
        return null;
    }

    fn carriedRule(p: *const Pkg, type_id: []const u8) ?*const Rule {
        for (p.carried) |r| if (std.mem.eql(u8, r.type_id, type_id)) return r;
        return null;
    }

    /// `missing-rule` (packages.md §7): the types the application's schema
    /// files reach, directly or through other types, in any package, whose
    /// package gives them a rule the program has no implementation of
    /// (and isn't taken shape-only). One error, at no place, listing every
    /// such type id, sorted.
    fn checkMissing(b: *Build, reached_pkgs: []const *Pkg) Error!void {
        var by_module: std.StringHashMapUnmanaged(*Pkg) = .empty;
        for (reached_pkgs) |p| try by_module.put(b.arena(), p.schema.?.module, p);
        var seen: std.AutoHashMapUnmanaged(*const schema_mod.Def, void) = .empty;
        var work: std.ArrayList(*const schema_mod.Def) = .empty;
        for (b.app.items) |s| for (s.defs) |d| try reachDef(b.arena(), &seen, &work, d);
        while (work.pop()) |d| try reachExpr(b.arena(), &seen, &work, d.body);
        var missing: std.ArrayList(Diagnostic.Missing) = .empty;
        var it = seen.keyIterator();
        while (it.next()) |dp| {
            const d = dp.*;
            if (d.rule != null) continue;
            const hash = std.mem.lastIndexOfScalar(u8, d.id, '#') orelse continue;
            const p = by_module.get(d.id[0..hash]) orelse continue;
            if (b.shapeOnly(p.name)) continue;
            const rule_name = ruleOf(p, d.name) orelse continue;
            try missing.append(b.arena(), .{ .type = d.id, .rule = rule_name });
        }
        if (missing.items.len == 0) return;
        std.sort.pdq(Diagnostic.Missing, missing.items, {}, struct {
            fn less(_: void, x: Diagnostic.Missing, y: Diagnostic.Missing) bool {
                return std.mem.order(u8, x.type, y.type) == .lt;
            }
        }.less);
        var text: std.ArrayList(u8) = .empty;
        for (missing.items, 0..) |m, i| {
            if (i > 0) try text.appendSlice(b.arena(), "; ");
            try text.print(b.arena(), "{s} has the rule {s}", .{ m.type, m.rule });
        }
        const err = b.fail(.@"missing-rule", "{s}, and this program has no implementation of {s}: add the package's rule (withRule: Options.rules), or take the package shape-only (shapeOnly: Options.shape_only)", .{ text.items, if (missing.items.len == 1) "it" else "them" });
        if (b.options.diagnostic) |d| for (missing.items) |m| d.addMissing(m.type, m.rule);
        return err;
    }

    fn addExplicit(b: *Build, p: *Pkg) Error!void {
        p.explicit = true;
        const gop = try b.explicit.getOrPut(b.arena(), p.name);
        if (gop.found_existing) {
            try b.sameOrDuplicate(gop.value_ptr.*, p);
        } else gop.value_ptr.* = p;
    }

    fn addDirectory(b: *Build, path: []const u8) Error!void {
        const real = b.realPath(path) orelse return b.fail(.@"import-not-found", "the package {s} doesn't exist", .{b.quote(b.display(path))});
        try b.addExplicit(try b.openPackage(real, null, b.display(real)));
    }

    fn addTree(b: *Build, tree: *const Tree, index: usize) Error!void {
        // A name no real path has: a tree is a package of its own.
        const id = try std.fmt.allocPrint(b.arena(), "<tree {d}>", .{index});
        try b.addExplicit(try b.openPackage(id, tree, tree.shown));
    }

    fn addFolder(b: *Build, path: []const u8) Error!void {
        const real_folder = b.realPath(path) orelse return b.fail(.@"import-not-found", "the folder {s} doesn't exist", .{b.quote(b.display(path))});
        var d = Io.Dir.cwd().openDir(b.io, real_folder, .{ .iterate = true }) catch return b.fail(.@"import-not-found", "the folder {s} can't be read", .{b.quote(b.display(path))});
        defer d.close(b.io);
        var names: std.ArrayList([]const u8) = .empty;
        var it = d.iterate();
        while (it.next(b.io) catch return b.fail(.@"import-not-found", "the folder {s} can't be read", .{b.quote(b.display(path))})) |entry| {
            if (names.items.len >= b.options.max_folder_entries) return b.fail(.@"too-many-files", "the folder {s} has more than {d} entries", .{ b.quote(b.display(path)), b.options.max_folder_entries });
            try names.append(b.arena(), try b.arena().dupe(u8, entry.name));
        }
        std.sort.pdq([]const u8, names.items, {}, struct {
            fn less(_: void, x: []const u8, y: []const u8) bool {
                return std.mem.order(u8, x, y) == .lt;
            }
        }.less);
        // Named by the folder's last name and the subdirectory's
        // (`schemas/broken`), however the folder was given (`.`,
        // `schemas/`, a link): the last name of its real path.
        const folder_name = std.fs.path.basename(real_folder);
        for (names.items) |n| {
            const real = b.realPath(try std.fs.path.join(b.arena(), &.{ real_folder, n })) orelse continue;
            if (!b.isDirectory(real) or !try b.listed(real, "package.haus")) continue;
            const shown = b.shownPath(try std.fs.path.join(b.arena(), &.{ folder_name, n }));
            // A subdirectory whose manifest can't be read is skipped, not rejected.
            var inner: Diagnostic = .{};
            const saved = b.options.diagnostic;
            b.options.diagnostic = &inner;
            const p = b.openPackage(real, null, shown) catch |e| switch (e) {
                error.Haus => {
                    b.options.diagnostic = saved;
                    try b.skipped.append(b.arena(), shown);
                    continue;
                },
                else => return e,
            };
            b.options.diagnostic = saved;
            const gop = try b.folder.getOrPut(b.arena(), p.name);
            if (gop.found_existing) {
                try b.sameOrDuplicate(gop.value_ptr.*, p);
            } else gop.value_ptr.* = p;
        }
    }

    /// The `root` option as a path to resolve: a relative one is relative
    /// to the entry file's real directory, whatever the working directory
    /// (spec §13.3, "The root"). Without an entry file, as given.
    fn rootOption(b: *Build, real_entry: ?[]const u8) Error!?[]const u8 {
        const option = b.options.root orelse return null;
        if (std.fs.path.isAbsolute(option)) return option;
        const entry = real_entry orelse return option;
        const dir = std.fs.path.dirname(entry) orelse entry;
        return try std.fs.path.join(b.arena(), &.{ dir, option });
    }

    /// The build's root (spec §13.3, "The root"), for the entry file whose
    /// real path is `real`: the `root` option's real path `real_root`, a
    /// directory that contains it, or the directory of `real`.
    fn checkRoot(b: *Build, real: []const u8, real_root: ?[]const u8) Error![]const u8 {
        const default = std.fs.path.dirname(real) orelse real;
        const option = b.options.root orelse return default;
        b.root_dir = default; // for the messages below
        const r = real_root orelse return b.fail(.@"import-not-found", "the root {s} given doesn't exist", .{b.quote(b.display(option))});
        if (!b.isDirectory(r) or !within(r, real)) {
            return b.fail(.@"import-outside-root", "the schema file {s} is not inside the root {s} given", .{ b.quote(std.fs.path.basename(real)), b.quote(b.displayReal(r)) });
        }
        return r;
    }
};

/// Whether the real path `path` is the directory `root` or inside it.
fn within(root: []const u8, path: []const u8) bool {
    if (!std.mem.startsWith(u8, path, root)) return false;
    if (path.len == root.len) return true;
    if (root.len > 0 and std.fs.path.isSep(root[root.len - 1])) return true;
    return std.fs.path.isSep(path[root.len]);
}

pub const BuildError = Error || error{Configuration};

/// The definitions a type expression names, directly or through other
/// types (packages.md §7, "The types the schema reaches"): each named
/// definition once, into `work`. A spread copies the fields of its
/// definition, whose types are reached; the spread definition itself is
/// not decoded there.
fn reachExpr(arena: Allocator, seen: *std.AutoHashMapUnmanaged(*const schema_mod.Def, void), work: *std.ArrayList(*const schema_mod.Def), e: *const schema_mod.Expr) Allocator.Error!void {
    switch (e.kind) {
        .paren => |inner| try reachExpr(arena, seen, work, inner),
        .param => {},
        .name => |n| {
            if (n.ref == .def) try reachDef(arena, seen, work, n.ref.def);
            for (n.args) |a| try reachExpr(arena, seen, work, a);
        },
        .record => |rec| for (rec.members) |m| switch (m) {
            .field => |f| try reachExpr(arena, seen, work, f.type),
            .spread => |sp| if (sp.ref == .def) try reachExpr(arena, seen, work, sp.ref.def.body),
        },
        .variant => |vt| for (vt.alts) |alt| switch (alt) {
            .case => |c| for (c.args) |a| try reachExpr(arena, seen, work, a),
            .spread => |sp| if (sp.ref == .def) try reachExpr(arena, seen, work, sp.ref.def.body),
        },
    }
}

fn reachDef(arena: Allocator, seen: *std.AutoHashMapUnmanaged(*const schema_mod.Def, void), work: *std.ArrayList(*const schema_mod.Def), d: *const schema_mod.Def) Allocator.Error!void {
    const gop = try seen.getOrPut(arena, d);
    if (!gop.found_existing) try work.append(arena, d);
}

/// A rule's name: `[a-z][a-z0-9-]*` (packages.md §4).
fn validRuleName(s: []const u8) bool {
    if (s.len == 0 or s[0] < 'a' or s[0] > 'z') return false;
    for (s[1..]) |c| if (!((c >= 'a' and c <= 'z') or (c >= '0' and c <= '9') or c == '-')) return false;
    return true;
}

const Manifest = struct { name: []const u8, version: []const u8, rules: ?Value };

/// A manifest: one record with a valid `name` and `version`, other fields
/// ignored but `rules`, kept as written (checked when the package is
/// reached, packages.md §4).
fn parseManifest(arena: Allocator, text: []const u8) ?Manifest {
    const root = @import("root.zig");
    const parsed = root.parse(arena, text, .{}) catch return null;
    const val = parsed.value;
    if (val != .record) return null;
    var name: ?[]const u8 = null;
    var version: ?[]const u8 = null;
    var rules: ?Value = null;
    for (val.record) |f| {
        if (std.mem.eql(u8, f.key, "name")) name = if (f.value == .string) f.value.string else return null;
        if (std.mem.eql(u8, f.key, "version")) version = if (f.value == .string) f.value.string else return null;
        if (std.mem.eql(u8, f.key, "rules")) rules = f.value;
    }
    const n = name orelse return null;
    const ver = version orelse return null;
    if (!schema_mod.isPackageName(n) or !validSemver(ver)) return null;
    return .{ .name = n, .version = ver, .rules = rules };
}

fn validNumeric(s: []const u8) bool {
    if (s.len == 0) return false;
    if (s.len > 1 and s[0] == '0') return false;
    for (s) |c| if (c < '0' or c > '9') return false;
    return true;
}

fn validIdentifiers(s: []const u8, numeric_rule: bool) bool {
    var parts = std.mem.splitScalar(u8, s, '.');
    while (parts.next()) |part| {
        if (part.len == 0) return false;
        var all_digits = true;
        for (part) |c| {
            if (!(std.ascii.isAlphanumeric(c) or c == '-')) return false;
            if (c < '0' or c > '9') all_digits = false;
        }
        if (numeric_rule and all_digits and part.len > 1 and part[0] == '0') return false;
    }
    return true;
}

/// A semantic version (semver.org 2.0.0): `MAJOR.MINOR.PATCH`, an optional
/// pre-release and build metadata, ASCII only.
pub fn validSemver(v: []const u8) bool {
    var rest = v;
    var build_meta: ?[]const u8 = null;
    if (std.mem.indexOfScalar(u8, rest, '+')) |k| {
        build_meta = rest[k + 1 ..];
        rest = rest[0..k];
    }
    var pre: ?[]const u8 = null;
    if (std.mem.indexOfScalar(u8, rest, '-')) |k| {
        pre = rest[k + 1 ..];
        rest = rest[0..k];
    }
    var parts = std.mem.splitScalar(u8, rest, '.');
    var count: usize = 0;
    while (parts.next()) |part| : (count += 1) {
        if (!validNumeric(part)) return false;
    }
    if (count != 3) return false;
    if (pre) |p| if (!validIdentifiers(p, true)) return false;
    if (build_meta) |bm| if (!validIdentifiers(bm, false)) return false;
    return true;
}

/// Builds the schema of the entry file `entry` (a schema file) with its
/// imports.
pub fn build(gpa: Allocator, io: Io, entry: []const u8, options: Options) BuildError!*Build {
    const b = try gpa.create(Build);
    b.* = .{ .gpa = gpa, .io = io, .arena_state = .init(gpa), .options = options };
    errdefer b.deinit();
    // The entry file and the root option are resolved to real paths once,
    // here (they may be reached through links); nothing a relative import
    // names is. The root, for the messages about the packages given: the
    // checks come once those are read.
    const real_entry = b.realPath(entry);
    const real_root = if (try b.rootOption(real_entry)) |r| b.realPath(r) else null;
    b.root_dir = blk: {
        if (real_root) |r| break :blk r;
        if (real_entry) |r| break :blk std.fs.path.dirname(r) orelse r;
        break :blk b.realPath(".") orelse "";
    };
    for (options.packages) |p| try b.addDirectory(p);
    for (options.trees, 0..) |*t, i| try b.addTree(t, i);
    for (options.values) |v| try b.addValue(v);
    for (options.folders) |f| try b.addFolder(f);
    try b.checkOfficialCopies();
    const real = real_entry orelse return b.fail(.@"import-not-found", "the schema file {s} doesn't exist", .{b.quote(b.display(entry))});
    const text = switch (try files.readRegular(io, b.arena(), Io.Dir.cwd(), real, options.max_file)) {
        .bytes => |t| t,
        .too_large => return b.fail(.@"file-too-large", "the schema file {s} is larger than {d} bytes", .{ b.quote(std.fs.path.basename(real)), options.max_file }),
        else => return b.fail(.@"import-not-found", "the schema file {s} is not a regular file", .{b.quote(std.fs.path.basename(real))}),
    };
    b.root_dir = try b.checkRoot(real, real_root);
    b.root = try b.loadFile(real, null, text);
    // The `rules` field of every package reached, then the rules
    // (packages.md §4, §7).
    const reached = try b.reachedPackages();
    for (reached) |p| try b.checkRulesField(p);
    try b.wireRules(reached);
    return b;
}

test "semantic versions" {
    try std.testing.expect(validSemver("1.0.0"));
    try std.testing.expect(validSemver("0.3.0-rc.1+build.7"));
    try std.testing.expect(!validSemver("1.0"));
    try std.testing.expect(!validSemver("v1.0.0"));
    try std.testing.expect(!validSemver("01.0.0"));
    try std.testing.expect(!validSemver("1.0.0\n"));
}

test "a root contains itself and what is below it" {
    try std.testing.expect(within("/a/b", "/a/b"));
    try std.testing.expect(within("/a/b", "/a/b/c.schema.haus"));
    try std.testing.expect(!within("/a/b", "/a/bc/x"));
    try std.testing.expect(!within("/a/b", "/a"));
    try std.testing.expect(within("/", "/a"));
}

test "a package given as embedded files" {
    const testing = std.testing;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer {
        tmp.dir.close(io);
        tmp.parent_dir.close(io);
    }
    try tmp.dir.writeFile(io, .{ .sub_path = "app.schema.haus", .data = "import @acme/orders@1 (Order)\ntype Root = { order: Order }" });
    const entry = try tmp.dir.realPathFileAlloc(io, "app.schema.haus", testing.allocator);
    defer testing.allocator.free(entry);
    const tree: Tree = .{ .shown = "@acme/orders (embedded)", .source = .{ .files = &.{
        .{ .name = "package.haus", .bytes = "{ name: \"@acme/orders\", version: \"1.2.0\" }" },
        .{ .name = "schema.haus", .bytes = "type Order = { id: Int }" },
    } } };
    const b = try build(testing.allocator, io, entry, .{ .trees = &.{tree} });
    defer b.deinit();
    const list = try b.packageList(b.arena());
    try testing.expectEqual(@as(usize, 1), list.len);
    try testing.expectEqualStrings("@acme/orders@1.2.0", list[0]);

    // Names are exact: `Schema.haus` is not `schema.haus`.
    const wrong: Tree = .{ .shown = "@acme/orders (embedded)", .source = .{ .files = &.{
        .{ .name = "package.haus", .bytes = "{ name: \"@acme/orders\", version: \"1.2.0\" }" },
        .{ .name = "Schema.haus", .bytes = "type Order = { id: Int }" },
    } } };
    var d: Diagnostic = .{};
    try testing.expectError(error.Haus, build(testing.allocator, io, entry, .{ .trees = &.{wrong}, .diagnostic = &d }));
    try testing.expectEqual(Code.@"import-not-found", d.code);

    // The version beside the manifest is checked, as in a directory.
    const versioned: Tree = .{ .shown = "@acme/orders (embedded)", .source = .{ .files = &.{
        .{ .name = "package.haus", .bytes = "{ name: \"@acme/orders\", version: \"1.2.0\" }" },
        .{ .name = "schema.haus", .bytes = "type Order = { id: Int }" },
        .{ .name = "package.json", .bytes = "{ \"version\": \"1.3.0\" }" },
    } } };
    try testing.expectError(error.Haus, build(testing.allocator, io, entry, .{ .trees = &.{versioned}, .diagnostic = &d }));
    try testing.expectEqual(Code.@"package-version", d.code);
}

test "packages as values, bundles with rules, the official packages and the program's opt-outs" {
    const testing = std.testing;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer {
        tmp.dir.close(io);
        tmp.parent_dir.close(io);
    }
    try tmp.dir.writeFile(io, .{ .sub_path = "app.schema.haus", .data = "import @acme/ids@1 (Order)\nimport @haus-fmt/uuid@1 (Uuid)\ntype Root = { order: Order, ref: Uuid }" });
    const entry = try tmp.dir.realPathFileAlloc(io, "app.schema.haus", testing.allocator);
    defer testing.allocator.free(entry);
    const short = struct {
        fn check(d: decoding.Decoded, reason: *decoding.Reason) error{Rejected}!void {
            if (d.variant.args[0].string.len > 4) return reason.reject("an id has at most 4 characters", .{});
        }
    };
    const id_rule: Rule = .{ .type_id = "@acme/ids@1#Id", .name = "short", .check = short.check };
    // @acme/ids, a bundle that carries its rule and holds the bundle of
    // the package it imports, which comes from plain data.
    const orders = Package.make("{ name: \"@acme/orders\", version: \"1.0.0\" }", "type Line = { qty: Int }");
    const ids: Package = .{
        .manifest = "{ name: \"@acme/ids\", version: \"1.2.0\", rules: { \"Id\": \"short\" } }",
        .schema = "import @acme/orders@1 (Line)\ntype Id = closed < Id String >\ntype Order = { id: Id, lines: Array Line }",
        .rules = &.{&id_rule},
        .imports = &.{&orders},
    };
    {
        const b = try build(testing.allocator, io, entry, .{ .values = &.{&ids} });
        defer b.deinit();
        const list = try b.packageList(b.arena());
        try testing.expectEqual(@as(usize, 3), list.len);
        try testing.expectEqualStrings("@acme/ids@1.2.0", list[0]);
        try testing.expectEqualStrings("@haus-fmt/uuid@1.0.1", list[2]);
        const root = b.root.get("Root").?;
        var d: Diagnostic = .{};
        const a = b.arena();
        _ = try decoding.decodeText(a, a, root, "{ order: { id: Id(\"a1\"), lines: [] }, ref: Uuid(\"0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57\") }", .{ .diagnostic = &d });
        try testing.expectError(error.Haus, decoding.decodeText(a, a, root, "{ order: { id: Id(\"a12345\"), lines: [] }, ref: Uuid(\"0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57\") }", .{ .diagnostic = &d }));
        try testing.expectEqual(Code.@"rule-rejected", d.code);
        try testing.expectEqualStrings("$.order.id", d.path());
        try testing.expectEqualStrings("short", d.ruleName());
        try testing.expectError(error.Haus, decoding.decodeText(a, a, root, "{ order: { id: Id(\"a1\"), lines: [] }, ref: Uuid(\"X\") }", .{ .diagnostic = &d }));
        try testing.expectEqualStrings("@haus-fmt/uuid@1#Uuid", d.typeId());
        try testing.expectEqualStrings("rfc9562", d.ruleName());
    }
    // From plain data, the rule isn't carried: missing-rule, at no place.
    const plain = Package.make(ids.manifest, ids.schema);
    var d: Diagnostic = .{};
    try testing.expectError(error.Haus, build(testing.allocator, io, entry, .{ .values = &.{ &plain, &orders }, .diagnostic = &d }));
    try testing.expectEqual(Code.@"missing-rule", d.code);
    try testing.expectEqual(@as(u32, 0), d.line);
    var it = d.missing();
    const m = it.next().?;
    try testing.expectEqualStrings("@acme/ids@1#Id", m.type);
    try testing.expectEqualStrings("short", m.rule);
    try testing.expect(it.next() == null);
    // Supplied by the program instead, or the package taken shape-only,
    // the official one too: its rule is off.
    {
        const b = try build(testing.allocator, io, entry, .{ .values = &.{ &plain, &orders }, .rules = &.{&id_rule} });
        b.deinit();
    }
    {
        const b = try build(testing.allocator, io, entry, .{ .values = &.{ &plain, &orders }, .shape_only = &.{ "@acme/ids", "@haus-fmt/uuid" } });
        defer b.deinit();
        const a = b.arena();
        _ = try decoding.decodeText(a, a, b.root.get("Root").?, "{ order: { id: Id(\"a12345\"), lines: [] }, ref: Uuid(\"X\") }", .{});
    }
    // Mistakes of the configuration: a rule for a type the field gives
    // none, a rule for an official package's type.
    var conf: errors.Configuration = .{};
    const stray: Rule = .{ .type_id = "@acme/orders@1#Line", .name = "", .check = short.check };
    try testing.expectError(error.Configuration, build(testing.allocator, io, entry, .{ .values = &.{&ids}, .rules = &.{&stray}, .configuration = &conf }));
    try testing.expect(std.mem.indexOf(u8, conf.message(), "@acme/orders@1#Line") != null);
    const replaced: Rule = .{ .type_id = "@haus-fmt/uuid@1#Uuid", .name = "", .check = short.check };
    try testing.expectError(error.Configuration, build(testing.allocator, io, entry, .{ .values = &.{&ids}, .rules = &.{&replaced}, .configuration = &conf }));
    // An official package can't be replaced, also by a value.
    const fake = Package.make("{ name: \"@haus-fmt/uuid\", version: \"1.0.1\" }", "type Uuid = String");
    try testing.expectError(error.Haus, build(testing.allocator, io, entry, .{ .values = &.{ &ids, &fake }, .diagnostic = &d }));
    try testing.expectEqual(Code.@"duplicate-package", d.code);
    // Two values with one name and other texts.
    const other_orders = Package.make("{ name: \"@acme/orders\", version: \"1.0.1\" }", "type Line = { qty: Int }");
    try testing.expectError(error.Haus, build(testing.allocator, io, entry, .{ .values = &.{ &ids, &other_orders }, .diagnostic = &d }));
    try testing.expectEqual(Code.@"duplicate-package", d.code);
}

test "messages show paths relative to the root" {
    const testing = std.testing;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer {
        tmp.dir.close(io);
        tmp.parent_dir.close(io);
    }
    try tmp.dir.createDirPath(io, "proj/app");
    try tmp.dir.writeFile(io, .{ .sub_path = "proj/app/a.schema.haus", .data = "import ./missing (X)\ntype Root = { x: X }" });
    const entry = try tmp.dir.realPathFileAlloc(io, "proj/app/a.schema.haus", testing.allocator);
    defer testing.allocator.free(entry);
    const root = try tmp.dir.realPathFileAlloc(io, "proj", testing.allocator);
    defer testing.allocator.free(root);
    var d: Diagnostic = .{};
    try testing.expectError(error.Haus, build(testing.allocator, io, entry, .{ .root = root, .diagnostic = &d }));
    try testing.expectEqual(Code.@"import-not-found", d.code);
    try testing.expect(std.mem.indexOf(u8, d.message(), "'app/a.schema.haus'") != null);
    try testing.expect(std.mem.indexOf(u8, d.message(), root) == null);
}

test "a relative root is relative to the entry file's real directory" {
    const testing = std.testing;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer {
        tmp.dir.close(io);
        tmp.parent_dir.close(io);
    }
    try tmp.dir.createDirPath(io, "proj/app");
    try tmp.dir.createDirPath(io, "proj/shared");
    try tmp.dir.writeFile(io, .{ .sub_path = "proj/app/a.schema.haus", .data = "import ../shared/x (X)\ntype Root = { x: X }" });
    try tmp.dir.writeFile(io, .{ .sub_path = "proj/shared/x.schema.haus", .data = "type X = Int" });
    const entry = try tmp.dir.realPathFileAlloc(io, "proj/app/a.schema.haus", testing.allocator);
    defer testing.allocator.free(entry);
    // Not the working directory's `..`.
    const b = try build(testing.allocator, io, entry, .{ .root = ".." });
    b.deinit();
    var d: Diagnostic = .{};
    try testing.expectError(error.Haus, build(testing.allocator, io, entry, .{ .root = ".", .diagnostic = &d }));
    try testing.expectEqual(Code.@"import-outside-root", d.code);
}

test "a relative import follows no link" {
    const testing = std.testing;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer {
        tmp.dir.close(io);
        tmp.parent_dir.close(io);
    }
    try tmp.dir.createDirPath(io, "app/real");
    try tmp.dir.writeFile(io, .{ .sub_path = "app/real/x.schema.haus", .data = "type X = Int" });
    try tmp.dir.writeFile(io, .{ .sub_path = "app/a.schema.haus", .data = "import ./real/x (X)\ntype Root = { x: X }" });
    try tmp.dir.writeFile(io, .{ .sub_path = "app/b.schema.haus", .data = "import ./via/x (X)\ntype Root = { x: X }" });
    tmp.dir.symLink(io, "real", "app/via", .{ .is_directory = true }) catch return error.SkipZigTest;
    const a = try tmp.dir.realPathFileAlloc(io, "app/a.schema.haus", testing.allocator);
    defer testing.allocator.free(a);
    const ok = try build(testing.allocator, io, a, .{});
    ok.deinit();
    const entry = try tmp.dir.realPathFileAlloc(io, "app/b.schema.haus", testing.allocator);
    defer testing.allocator.free(entry);
    var d: Diagnostic = .{};
    try testing.expectError(error.Haus, build(testing.allocator, io, entry, .{ .diagnostic = &d }));
    try testing.expectEqual(Code.@"import-not-found", d.code);
    try testing.expect(std.mem.indexOf(u8, d.message(), "'via' is a symbolic link") != null);
    try testing.expect(std.mem.indexOf(u8, d.message(), "real") == null);
}
