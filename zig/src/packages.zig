//! Schema imports of packages and files (spec §13.3) and the package layer
//! (spec/packages.md 0.3): building a schema from an entry file, finding
//! the packages it imports among the official packages built in
//! (`official.zig`), the packages given as values (`Package`: plain data,
//! or a library's bundle) and those given explicitly (directories, folders
//! of packages and file trees given in code), with the checks of §13.3
//! (the root, manifests, links, spelling, versions, duplicates, cycles,
//! limits) and of the package layer (an official package can't be
//! replaced; a manifest with the `rules` field of packages 0.2 is
//! `package-manifest`). A package's rules are in its `schema.haus`, in the
//! rule language, and are checked as every schema's are (packages.md §6).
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
//! Every file is read at most once, by its real path, and none once the
//! schema has as many files as it may; it is a regular file opened without
//! following a link at its last name and without blocking (`files.zig`).
//! Every directory is listed at most once. Every name the build looks up
//! (the names of a relative import, `package.haus`, `schema.haus`,
//! `package.json`) is matched against its directory's listing, spelled
//! exactly; a relative import of a file reached before looks at nothing.
//! Only the entry file and the `root` option are resolved to real paths
//! (they may be reached through links); a relative import follows no link
//! anywhere on its path. Messages show paths relative to the build's root, never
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
const official = @import("official.zig");

/// A package given as a value (packages.md §3): its manifest's text and its
/// schema's text (its rules in it), checked as a package read from a
/// directory is, except for what concerns files (no links, no
/// `package.json`). A library that publishes a schema package exports one
/// as its **bundle**, with the bundles of the packages its schema imports
/// (`imports`, its direct dependencies). A bundle never carries an official
/// package: a schema that imports one names it, and the built-in one is
/// used.
///
///     pub const bundle: haus.Package = .{
///         .manifest = @embedFile("package.haus"),
///         .schema = @embedFile("schema.haus"),
///         .imports = &.{&other_lib.bundle},
///     };
pub const Package = struct {
    manifest: []const u8,
    schema: []const u8,
    /// The bundles of the packages its schema imports.
    imports: []const *const Package = &.{},

    /// A package value from plain data: a manifest text and a schema text,
    /// from anywhere (a file, a database, memory).
    pub fn make(manifest: []const u8, schema: []const u8) Package {
        return .{ .manifest = manifest, .schema = schema };
    }
};

pub const Options = struct {
    /// Packages given as values (packages.md §3), with the bundles they
    /// hold (`Package.imports`).
    values: []const *const Package = &.{},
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
    /// Bytes of all the texts of a build together: schema files, manifests
    /// and `package.json` files, read or given, those built in left out.
    max_total_bytes: usize = 16 * 1024 * 1024,
    /// Entries of all the directories a build lists to check how names are
    /// spelled, together; the folders of packages have a limit of their own.
    max_listed_entries: usize = 1024 * 1024,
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
        /// `schema.haus`, `package.json`. Such a tree can't hold links.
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
    /// Whether the manifest has the field `rules` of packages 0.2
    /// (`package-manifest` at the import that reaches the package).
    rules_field: bool = false,
    schema_text: ?[]const u8 = null,
    explicit: bool = false,
    file: ?*FileState = null,
};

/// A schema file of the build.
const FileState = struct {
    real: []const u8,
    package: ?*Pkg,
    schema: *Schema = undefined,
    /// Its imports before this one are found.
    next: usize = 0,
    state: enum { new, open, done } = .new,
    /// A relative import has reached the file, so its path has passed the
    /// checks of one: another import of it needs none.
    reached: bool,
};

const Names = files.Names;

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
    /// The bytes read or given so far, and the entries listed.
    total_bytes: usize = 0,
    listed_entries: usize = 0,
    /// A limit of the whole build was met: the build ends, no package is
    /// skipped for it.
    over: bool = false,
    /// Packages by the real path of their directory.
    by_dir: std.StringHashMapUnmanaged(*Pkg) = .empty,
    /// The first package of each name that was used.
    by_name: std.StringHashMapUnmanaged(*Pkg) = .empty,
    explicit: std.StringHashMapUnmanaged(*Pkg) = .empty,
    folder: std.StringHashMapUnmanaged(*Pkg) = .empty,
    /// Folder subdirectories whose manifest can't be read: named when an
    /// import isn't found.
    skipped: std.ArrayList([]const u8) = .empty,
    /// What each directory lists (null: it can't be listed), by its path.
    listings: std.StringHashMapUnmanaged(?Names) = .empty,
    /// The same by the directory itself (its device and inode): each is
    /// read once, through a handle on it, whatever paths and handles name
    /// it.
    open_listings: std.StringHashMapUnmanaged(?Names) = .empty,
    /// The real path of the file a relative import names, while it is
    /// looked up: one buffer for all of them.
    target: std.ArrayList(u8) = .empty,
    /// The schemas of the files, each after those it imports.
    schemas: std.ArrayList(*Schema) = .empty,
    /// What they share: their memory, names and load cost.
    shared: *schema_mod.Build = undefined,
    /// The packages given as values, each once.
    values_seen: std.AutoArrayHashMapUnmanaged(*const Package, void) = .empty,
    fn arena(b: *Build) Allocator {
        return b.arena_state.allocator();
    }

    pub fn deinit(b: *Build) void {
        b.schemas.deinit(b.gpa);
        b.shared.destroy();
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
        try cs.bind(gpa, all);
        return cs;
    }

    /// Every package the schema reaches, as `name@version`, sorted.
    pub fn packageList(b: *Build, out_arena: Allocator) Allocator.Error![]const []const u8 {
        var set: std.StringArrayHashMapUnmanaged(void) = .empty;
        var it = b.by_dir.valueIterator();
        while (it.next()) |p| if (p.*.file != null) {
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

    /// Text quoted from the input (a name, a version, an import as
    /// written): escaped, and at most 40 characters (spec §9 item 2).
    fn quote(b: *Build, text: []const u8) []const u8 {
        const buf = b.arena().create([errors.quote_size]u8) catch return "…";
        return errors.quoteText(buf, text);
    }

    /// A path for a message, already relative to the root (`display`):
    /// escaped, and cut at 256 characters (spec §9 item 2).
    fn quotePath(b: *Build, path: []const u8) []const u8 {
        return std.fmt.allocPrint(b.arena(), "{f}", .{errors.quotedPath(path)}) catch "…";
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

    /// A file of the build for messages: its path from the root, or for a
    /// package given as a value or built in, the name it has here
    /// (`<value 1>/schema.haus`).
    fn shownFile(b: *Build, real: []const u8) []const u8 {
        if (!std.fs.path.isAbsolute(real)) return real;
        return b.displayReal(real);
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
        if (b.listings.get(dir)) |names| return names;
        const names = if (Io.Dir.cwd().openDir(b.io, dir, .{ .iterate = true })) |opened| blk: {
            var handle = opened;
            defer handle.close(b.io);
            break :blk try b.listingOf(handle, dir);
        } else |_| null;
        try b.listings.put(b.arena(), try b.arena().dupe(u8, dir), names);
        return names;
    }

    /// What the open directory `handle` lists, read once per directory,
    /// through a handle on it; null if it can't be listed. `path` names it
    /// where a handle can't be told from another one's (Windows).
    fn listingOf(b: *Build, handle: Io.Dir, path: []const u8) Error!?Names {
        const gop = try b.open_listings.getOrPut(b.arena(), try b.dirKey(handle, path));
        if (!gop.found_existing) {
            gop.value_ptr.* = files.listOpen(b.io, b.arena(), handle, b.options.max_listed_entries -| b.listed_entries) catch |e| switch (e) {
                error.TooManyEntries => {
                    b.over = true;
                    return b.fail(.@"too-many-files", "the directories to look names up in have more than {d} entries together", .{b.options.max_listed_entries});
                },
                error.OutOfMemory => return error.OutOfMemory,
            };
            if (gop.value_ptr.*) |names| b.listed_entries += names.sorted.len;
        }
        return gop.value_ptr.*;
    }

    /// Counts a text of `size` bytes, read or given.
    fn count(b: *Build, size: usize) Error!void {
        if (size > b.options.max_total_bytes -| b.total_bytes) return b.tooManyBytes();
        b.total_bytes += size;
    }

    fn tooManyBytes(b: *Build) Error {
        b.over = true;
        return b.fail(.@"too-many-files", "the files of the build have more than {d} bytes together", .{b.options.max_total_bytes});
    }

    /// Reads the regular file `name` in `dir`, of at most `limit` bytes and
    /// those the build may still read, and counts it. A file over both is
    /// too large itself.
    fn readCounted(b: *Build, dir: Io.Dir, name: []const u8, limit: usize) Error!Read {
        const left = b.options.max_total_bytes -| b.total_bytes;
        const got = try files.readRegular(b.io, b.arena(), dir, name, @min(limit, left));
        switch (got) {
            .bytes => |t| try b.count(t.len),
            .too_large => |size| if (size <= limit) return b.tooManyBytes(),
            else => {},
        }
        return got;
    }

    fn dirKey(b: *Build, handle: Io.Dir, path: []const u8) Error![]const u8 {
        return try files.dirKey(b.arena(), handle) orelse try std.fmt.allocPrint(b.arena(), "path:{s}", .{path});
    }

    /// Whether the directory `dir` lists an entry spelled exactly `name`.
    /// A directory that can't be listed lists nothing (spec §13.3,
    /// "Spelling").
    fn listed(b: *Build, dir: []const u8, name: []const u8) Error!bool {
        const names = try b.listing(dir) orelse return false;
        return names.contains(name);
    }

    /// Whether the open directory `handle` (the real directory `path`)
    /// lists an entry spelled exactly `name`, listed through the handle, so
    /// that the directory listed is the one the walk is in.
    fn listedIn(b: *Build, handle: Io.Dir, path: []const u8, name: []const u8) Error!bool {
        const names = try b.listingOf(handle, path) orelse return false;
        return names.contains(name);
    }

    /// Reads the file `name` of the real directory `dir`: listed with that
    /// spelling, a regular file, not a link.
    fn readIn(b: *Build, dir: []const u8, name: []const u8, limit: usize) Error!Read {
        if (!try b.listed(dir, name)) return .missing;
        const path = try std.fs.path.join(b.arena(), &.{ dir, name });
        return b.readCounted(Io.Dir.cwd(), path, limit);
    }

    /// Reads a file of a package (`package.haus`, `schema.haus`,
    /// `package.json`), from its directory or its tree.
    fn readPackageFile(b: *Build, p: *const Pkg, name: []const u8, limit: usize) Error!Read {
        // A value or a built-in package has no files but its texts.
        if (p.origin != .files) return .missing;
        const tree = p.tree orelse return b.readIn(p.dir, name, limit);
        return b.readTreeFile(tree, p.dir, name, limit);
    }

    /// `id`: the tree's name in this build (`<tree 0>`).
    fn readTreeFile(b: *Build, tree: *const Tree, id: []const u8, name: []const u8, limit: usize) Error!Read {
        switch (tree.source) {
            .files => |list| {
                for (list) |f| if (std.mem.eql(u8, f.name, name)) {
                    if (f.bytes.len > limit) return .{ .too_large = f.bytes.len };
                    try b.count(f.bytes.len);
                    return .{ .bytes = f.bytes };
                };
                return .missing;
            },
            .dir => |dir| {
                if (!try b.listedIn(dir, id, name)) return .missing;
                return b.readCounted(dir, name, limit);
            },
        }
    }

    // ── schema files ─────────────────────────────────────────

    /// A file reached before; one whose imports are still being found
    /// imports itself (`import-cycle`).
    fn loaded(b: *Build, st: *FileState) Error!*FileState {
        if (st.state == .open) return b.fail(.@"import-cycle", "import cycle: {s} imports itself, directly or not", .{b.quotePath(b.shownFile(st.real))});
        return st;
    }

    /// Whether the schema may have one more file (spec §13.3, "Files and
    /// limits"), else `too-many-files`: asked before the file is opened.
    fn checkRoom(b: *Build) Error!void {
        if (b.schema_files >= b.options.max_schema_files) return b.fail(.@"too-many-files", "the schema imports more than {d} schema files", .{b.options.max_schema_files});
    }

    /// Reads a file's syntax. `reached`: by a relative import
    /// (`FileState.reached`).
    fn readFile(b: *Build, real: []const u8, package: ?*Pkg, text: []const u8, reached: bool) Error!*FileState {
        if (b.files.get(real)) |st| return b.loaded(st);
        try b.checkRoom();
        b.schema_files += 1;
        const st = try b.arena().create(FileState);
        st.* = .{ .real = real, .package = package, .reached = reached };
        try b.files.put(b.arena(), real, st);
        // The ids of its types (§13.3, "Identity"): a package's name and
        // major version, or `./` and the file's path from the root without
        // `.schema.haus` (`./billing/order`), the same in every binding,
        // which never has a package's form.
        const module = if (package) |p|
            try std.fmt.allocPrint(b.arena(), "{s}@{s}", .{ p.name, p.version[0 .. std.mem.indexOfScalar(u8, p.version, '.') orelse p.version.len] })
        else
            try std.fmt.allocPrint(b.arena(), "./{s}", .{fileModule(b.displayReal(real))});
        st.schema = b.shared.read(text, .{ .diagnostic = b.options.diagnostic, .module = module }) catch |e| {
            if (e == error.Haus) b.namePackage(package);
            return e;
        };
        return st;
    }

    /// Finds and reads the files that `root` imports, and those they do,
    /// with a stack of its own, then checks them all, each after those it
    /// imports.
    fn load(b: *Build, root: *FileState) Error!void {
        var stack: std.ArrayList(*FileState) = .empty;
        defer stack.deinit(b.gpa);
        root.state = .open;
        try stack.append(b.gpa, root);
        while (stack.items.len > 0) {
            const st = stack.items[stack.items.len - 1];
            const imports = st.schema.reader.imports.items;
            if (st.next == imports.len) {
                st.state = .done;
                try b.schemas.append(b.gpa, st.schema);
                _ = stack.pop();
                continue;
            }
            const imp = &imports[st.next];
            st.next += 1;
            const target = switch (imp.module) {
                .std => continue,
                .file => |rel| try b.resolveFile(st, rel),
                .package => |p| try b.resolvePackage(p.name, p.major),
            };
            imp.target = target.schema;
            if (target.state != .new) continue;
            target.state = .open;
            try stack.append(b.gpa, target);
        }
        b.shared.load(b.schemas.items) catch |e| {
            if (e == error.Haus) {
                var it = b.files.valueIterator();
                while (it.next()) |st| if (st.*.schema == b.shared.current) b.namePackage(st.*.package);
            }
            return e;
        };
    }

    /// Puts the package's name before the message of an error in its
    /// `schema.haus` (a rule that doesn't load, `rule-invalid`): its line
    /// and column are in that file.
    fn namePackage(b: *Build, package: ?*const Pkg) void {
        const p = package orelse return;
        const d = b.options.diagnostic orelse return;
        // The message is formatted into the diagnostic's own buffer: copy it first.
        var buf: @TypeOf(d.message_buf) = undefined;
        const message = buf[0..d.message().len];
        @memcpy(message, d.message());
        // `set` keeps the position (in the package's file).
        d.set(d.code, "in the schema.haus of {s}: {s}", .{ b.quote(p.name), message });
    }

    /// `import ./x`: the file `x.schema.haus` next to the importing file,
    /// inside the build's root (spec §13.3, "Resolution" and "The root").
    /// The path is a valid `path` of the grammar (the schema reader checked
    /// it): `..` names only at its start, then names. The checks come in
    /// the order of `packages.relative.check-order`: `..` names above the
    /// root, the walk down the names, a target in a package's directory,
    /// then opening the file. They are made once for each file: its path is
    /// the text's alone (it has no links), so another import that names a
    /// file reached before is found by it, and looks at nothing.
    fn resolveFile(b: *Build, imp: *const FileState, rel: []const u8) Error!*FileState {
        // Only a package's own `schema.haus` imports no files.
        if (imp.package) |p| {
            return b.fail(.@"package-path", "the package {s} imports a file ({s}): a package imports other packages by name", .{ b.quote(p.name), b.quote(rel) });
        }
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
        // The path it resolves to, made from the text alone: nothing is
        // looked at for it.
        b.target.clearRetainingCapacity();
        try b.target.appendSlice(b.arena(), dir);
        if (dir.len > 0 and !std.fs.path.isSep(dir[dir.len - 1])) try b.target.append(b.arena(), std.fs.path.sep);
        const names_at = b.target.items.len;
        try b.target.appendSlice(b.arena(), rest);
        std.mem.replaceScalar(u8, b.target.items[names_at..], '/', std.fs.path.sep);
        try b.target.appendSlice(b.arena(), ".schema.haus");
        const inside = within(b.root_dir, dir);
        if (inside) if (b.files.get(b.target.items)) |st| {
            if (st.reached) return b.loaded(st);
        };
        // A message about the import shows it as written, then the path it
        // resolves to from the root (spec §13.3,
        // `packages.root.import-in-messages`):
        // `'./billing/order' (billing/order.schema.haus)`.
        const from = b.quotePath(b.displayReal(imp.real));
        const what = try std.fmt.allocPrint(b.arena(), "{s} ({s})", .{ b.quotePath(rel), b.quotePath(b.displayReal(b.target.items)) });
        if (!inside) {
            return b.fail(.@"import-outside-root", "{s} imports {s}, which goes above the build's root", .{ from, what });
        }
        // The walk down the names, on handles (spec §13.3,
        // `packages.files.walk-by-handle`): the directory the `..` names
        // reached, by its real path, then each directory opened in the one
        // before without following a link, so that a directory swapped for
        // a link after it was checked is never followed. Each name is
        // listed by its directory, through its handle, with that spelling,
        // none is a link (not followed: nothing behind one is looked at),
        // each but the last a directory. The path reached is real, and
        // inside the root.
        var handle = Io.Dir.cwd().openDir(b.io, dir, .{ .iterate = true }) catch
            return b.fail(.@"import-not-found", "{s} imports {s}: the directory {s} can't be opened", .{ from, what, b.quotePath(b.displayReal(dir)) });
        defer handle.close(b.io);
        var file_name: []const u8 = "";
        var names = std.mem.splitScalar(u8, rest, '/');
        while (names.next()) |part| {
            const last = names.peek() == null;
            const name = if (last) try std.fmt.allocPrint(b.arena(), "{s}.schema.haus", .{part}) else part;
            const path = try std.fs.path.join(b.arena(), &.{ dir, name });
            // The file itself, or a directory on the way to it.
            const wanted = if (last) "it" else try std.fmt.allocPrint(b.arena(), "the directory {s}", .{b.quotePath(b.displayReal(path))});
            if (!try b.listedIn(handle, dir, name)) return b.fail(.@"import-not-found", "{s} imports {s}: {s} isn't found (its directory lists no {s} spelled so)", .{ from, what, wanted, b.quote(name) });
            const kind = files.kindAt(b.io, handle, name) orelse return b.fail(.@"import-not-found", "{s} imports {s}: {s} isn't found", .{ from, what, wanted });
            switch (kind) {
                .link => return b.fail(.@"import-not-found", "{s} imports {s}, in which {s} is a symbolic link; a relative import follows no link, and nothing behind it is read", .{ from, what, b.quote(name) }),
                .directory => {},
                .file, .other => if (!last) return b.fail(.@"import-not-found", "{s} imports {s}: {s} isn't found ({s} is not a directory)", .{ from, what, wanted, b.quote(name) }),
            }
            dir = path;
            if (last) {
                file_name = name;
                break;
            }
            const next = files.openDirIn(b.io, handle, name) orelse
                return b.fail(.@"import-not-found", "{s} imports {s}: {s} can't be opened as a directory without following a link", .{ from, what, wanted });
            handle.close(b.io);
            handle = next;
        }
        const real = dir;
        try b.checkOutsidePackages(real, from, what);
        // The entry file, reached by its path for the first time: it is
        // read already.
        if (b.files.get(real)) |st| {
            st.reached = true;
            return b.loaded(st);
        }
        try b.checkRoom();
        // Its last name is opened in the last directory's handle, not
        // followed.
        const text = switch (try b.readCounted(handle, file_name, b.options.max_file)) {
            .bytes => |t| t,
            .too_large => return b.fail(.@"file-too-large", "{s} imports {s}, which is larger than {d} bytes; it is not read", .{ from, what, b.options.max_file }),
            else => return b.fail(.@"import-not-found", "{s} imports {s}: it is not a regular file; it is not read", .{ from, what }),
        };
        return b.readFile(real, null, text, true);
    }

    /// A relative import doesn't reach into a package's directory (spec
    /// §13.3, "Imports"): the directories from the target's up to the
    /// build's root, the root included, nearest first, each a package's
    /// when it lists `package.haus`. One that can't be listed can't show
    /// whether it is a package's: the import fails (it fails closed).
    /// `what` is the import for messages (`resolveFile`).
    fn checkOutsidePackages(b: *Build, target: []const u8, from: []const u8, what: []const u8) Error!void {
        var dir = std.fs.path.dirname(target);
        while (dir) |d| : (dir = std.fs.path.dirname(d)) {
            if (!within(b.root_dir, d)) return;
            const names = try b.listing(d) orelse return b.fail(.@"import-not-found", "{s} imports {s}, and whether {s} is a package's directory can't be checked (it can't be listed); it is not read", .{ from, what, b.quotePath(b.displayReal(d)) });
            if (names.contains("package.haus")) return b.fail(.@"package-path", "{s} imports {s}, a file in the package directory {s}: import the package by name", .{ from, what, b.quotePath(b.displayReal(d)) });
        }
    }

    // ── packages ─────────────────────────────────────────────

    fn resolvePackage(b: *Build, name: []const u8, major: ?[]const u8) Error!*FileState {
        const p = try b.findPackage(name);
        // Rules are written in schema.haus now (packages.md §4): a package
        // that still lists them would load with its rules unchecked.
        if (p.rules_field) return b.fail(.@"package-manifest", "the package.haus of {s} has the field rules of packages 0.2: a package's rules are written in its schema.haus now, in the rule language; remove the field", .{b.quote(p.name)});
        if (major) |m| {
            const have = p.version[0 .. std.mem.indexOfScalar(u8, p.version, '.') orelse p.version.len];
            if (!std.mem.eql(u8, have, m)) return b.fail(.@"import-version", "{s}@{s} is imported, and {s} is given", .{ b.quote(name), b.quote(m), b.quote(p.version) });
        }
        try b.register(p);
        if (p.file) |st| return b.loaded(st);
        const text = p.schema_text orelse blk: {
            try b.checkRoom();
            break :blk try b.readSchemaText(p);
        };
        p.schema_text = text;
        try b.checkIdentical(p);
        p.file = try b.readFile(try std.fs.path.join(b.arena(), &.{ p.dir, "schema.haus" }), p, text, false);
        return p.file.?;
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
        var skipped: std.ArrayList(u8) = .empty;
        if (b.skipped.items.len > 0) {
            try skipped.appendSlice(b.arena(), " (manifests that can't be read or break the rules of a manifest, skipped: ");
            for (b.skipped.items, 0..) |s, i| {
                if (i > 0) try skipped.appendSlice(b.arena(), ", ");
                try skipped.appendSlice(b.arena(), b.quotePath(s));
            }
            try skipped.appendSlice(b.arena(), ")");
        }
        // A former official package, now a standard module (spec §13.2,
        // `prelude.std.uuid-moved`).
        if (std.mem.eql(u8, name, "@haus-fmt/uuid")) return b.fail(.@"import-not-found", "{s} is not given{s}: Uuid is in the standard module std/uuid now (import std/uuid (Uuid))", .{ b.quote(name), skipped.items });
        return b.fail(.@"import-not-found", "{s} is not given{s}", .{ b.quote(name), skipped.items });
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
        return b.fail(.@"duplicate-package", "two packages named {s}: {s} given as {s}, and {s} given as {s}", .{ b.quote(a.name), b.quote(a.version), b.quotePath(a.shown), b.quote(c.version), b.quotePath(c.shown) });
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
            .too_large => return b.fail(.@"package-manifest", "the package.haus of {s} is larger than {d} bytes", .{ b.quotePath(shown), b.options.max_manifest }),
            .missing => return b.fail(.@"import-not-found", "{s} has no package.haus", .{b.quotePath(shown)}),
            .link, .not_regular => return b.fail(.@"package-path", "the package.haus of {s} is a link or not a regular file: it is not read", .{b.quotePath(shown)}),
        };
        try b.setManifest(p, manifest);
        if (b.options.check_versions) try b.checkVersionBeside(p);
        try b.by_dir.put(b.arena(), dir, p);
        return p;
    }

    fn setManifest(b: *Build, p: *Pkg, manifest: []const u8) Error!void {
        const m = parseManifest(b.arena(), manifest) orelse return b.fail(.@"package-manifest", "the package.haus of {s} is not a valid manifest {{ name: \"@org/name\", version: \"1.2.0\" }}", .{b.quotePath(p.shown)});
        // The scope @haus-fmt/ is reserved for the official packages built
        // in (packages.md §3): another name in it breaks the rules of a
        // manifest's name.
        if (p.origin != .official and std.mem.startsWith(u8, m.name, official.scope) and official.byName(m.name) == null) {
            return b.fail(.@"package-manifest", "the package.haus of {s} names {s}, in the scope {s} reserved for the official packages built in ({s}): no other package may use it", .{ b.quotePath(p.shown), b.quote(m.name), official.scope, official.names });
        }
        p.name = m.name;
        p.version = m.version;
        p.rules_field = m.has_rules;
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
        p.* = .{ .dir = try std.fmt.allocPrint(b.arena(), "<value {d}>", .{index}), .origin = .value, .shown = "", .name = "", .version = "", .manifest = "" };
        if (v.manifest.len > b.options.max_manifest) return b.fail(.@"package-manifest", "the manifest of a package given as a value is larger than {d} bytes", .{b.options.max_manifest});
        p.shown = "a package given as a value";
        try b.setManifest(p, v.manifest);
        p.shown = try std.fmt.allocPrint(b.arena(), "{s} (a value)", .{p.name});
        if (v.schema.len > b.options.max_file) return b.fail(.@"file-too-large", "the schema of {s} is larger than {d} bytes", .{ b.quote(p.name), b.options.max_file });
        try b.count(v.manifest.len);
        try b.count(v.schema.len);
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
                    return b.fail(.@"duplicate-package", "two packages named {s}: the official one built in ({s}) and {s}, which differs from it; an official package can't be replaced", .{ b.quote(o.name), b.quote(b.builtInVersion(o)), b.quotePath(p.shown) });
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

    fn addExplicit(b: *Build, p: *Pkg) Error!void {
        p.explicit = true;
        const gop = try b.explicit.getOrPut(b.arena(), p.name);
        if (gop.found_existing) {
            try b.sameOrDuplicate(gop.value_ptr.*, p);
        } else gop.value_ptr.* = p;
    }

    fn addDirectory(b: *Build, path: []const u8) Error!void {
        const real = b.realPath(path) orelse return b.fail(.@"import-not-found", "the package {s} doesn't exist", .{b.quotePath(b.display(path))});
        try b.addExplicit(try b.openPackage(real, null, b.display(real)));
    }

    fn addTree(b: *Build, tree: *const Tree, index: usize) Error!void {
        // A name no real path has: a tree is a package of its own.
        const id = try std.fmt.allocPrint(b.arena(), "<tree {d}>", .{index});
        try b.addExplicit(try b.openPackage(id, tree, tree.shown));
    }

    fn addFolder(b: *Build, path: []const u8) Error!void {
        const real_folder = b.realPath(path) orelse return b.fail(.@"import-not-found", "the folder {s} doesn't exist", .{b.quotePath(b.display(path))});
        var d = Io.Dir.cwd().openDir(b.io, real_folder, .{ .iterate = true }) catch return b.fail(.@"import-not-found", "the folder {s} can't be read", .{b.quotePath(b.display(path))});
        defer d.close(b.io);
        var names: std.ArrayList([]const u8) = .empty;
        var it = d.iterate();
        while (it.next(b.io) catch return b.fail(.@"import-not-found", "the folder {s} can't be read", .{b.quotePath(b.display(path))})) |entry| {
            if (names.items.len >= b.options.max_folder_entries) return b.fail(.@"too-many-files", "the folder {s} has more than {d} entries", .{ b.quotePath(b.display(path)), b.options.max_folder_entries });
            try names.append(b.arena(), try b.arena().dupe(u8, entry.name));
        }
        std.sort.pdq([]const u8, names.items, {}, struct {
            fn less(_: void, x: []const u8, y: []const u8) bool {
                return std.mem.order(u8, x, y) == .lt;
            }
        }.less);
        try b.open_listings.put(b.arena(), try b.dirKey(d, real_folder), .{ .sorted = names.items });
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
                    if (b.over) {
                        if (saved) |out| out.* = inner;
                        return e;
                    }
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
            // A package given by its directory (or as a tree) is used
            // instead of one found in a folder; a package found in a folder
            // replaces none, so one given as a value with its name and
            // other files is a second package of that name (packages.md
            // §2, §3).
            if (b.explicit.get(p.name)) |given| if (given.origin == .value) try b.sameOrDuplicate(given, p);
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
        const r = real_root orelse return b.fail(.@"import-not-found", "the root {s} given doesn't exist", .{b.quotePath(b.display(option))});
        if (!b.isDirectory(r) or !within(r, real)) {
            return b.fail(.@"import-outside-root", "the schema file {s} is not inside the root {s} given", .{ b.quotePath(std.fs.path.basename(real)), b.quotePath(b.displayReal(r)) });
        }
        return r;
    }

    /// The names on the entry file's path from the root, its directories
    /// and its own name, are path names as an import spells them
    /// (grammar.ebnf, `path_name`), so that its id has the one form of a
    /// file's (spec §13.3, `packages.identity.entry-names`): else
    /// `import-not-found`, naming the name, before the file is read. For
    /// every entry file, a package's `schema.haus` too; after the root.
    fn checkEntryNames(b: *Build, real: []const u8) Error!void {
        const path = b.displayReal(real);
        var names = std.mem.splitScalar(u8, path, '/');
        while (names.next()) |name| {
            if (schema_mod.isPathName(name)) continue;
            return b.fail(.@"import-not-found", "the schema file {s} has the name {s} on its path from the root, which is not a path name as an import spells it (a letter, digit, _ or - and then letters, digits, _, - or .): its types would have no id; it is not read", .{ b.quotePath(path), b.quote(name) });
        }
    }

    /// The entry file's text, if it is the `schema.haus` of a package given
    /// that was read already.
    fn readBefore(b: *Build, real: []const u8) ?[]const u8 {
        if (!std.mem.eql(u8, std.fs.path.basename(real), "schema.haus")) return null;
        const p = b.by_dir.get(std.fs.path.dirname(real) orelse return null) orelse return null;
        return p.schema_text;
    }

    /// The package whose `schema.haus` the entry file is, if it is one: a
    /// file named `schema.haus` whose directory lists `package.haus`
    /// (spec §13.3, packages.md §2). It is read as that package's schema:
    /// its manifest is checked, its types have the package's ids, and it
    /// imports no files. A package given with the same name is the same
    /// package or a second one (`duplicate-package`); one found in a folder
    /// is replaced by it. Messages name it by its directory's path from the
    /// root's parent (`orders`), as for a package given by its directory
    /// before a build has a root.
    fn entryPackage(b: *Build, real: []const u8, text: []const u8) Error!?*Pkg {
        if (!std.mem.eql(u8, std.fs.path.basename(real), "schema.haus")) return null;
        const dir = std.fs.path.dirname(real) orelse return null;
        if (!try b.listed(dir, "package.haus")) return null;
        const parent = std.fs.path.dirname(b.root_dir) orelse b.root_dir;
        const shown = b.shownPath(std.fs.path.relativeAlloc(b.arena(), parent, null, parent, dir) catch std.fs.path.basename(dir));
        const p = try b.openPackage(dir, null, shown);
        // Read once (spec §13.3): the text read as the entry file.
        if (p.schema_text == null) p.schema_text = text;
        if (p.rules_field) return b.fail(.@"package-manifest", "the package.haus of {s} has the field rules of packages 0.2: a package's rules are written in its schema.haus now, in the rule language; remove the field", .{b.quote(p.name)});
        if (official.byName(p.name)) |o| {
            if (!std.mem.eql(u8, p.manifest, o.manifest) or !std.mem.eql(u8, p.schema_text.?, o.schema)) return b.fail(.@"duplicate-package", "two packages named {s}: the official one built in ({s}) and {s}, which differs from it; an official package can't be replaced", .{ b.quote(o.name), b.quote(b.builtInVersion(o)), b.quotePath(p.shown) });
        }
        // It counts as a package given by its directory (spec §13.3,
        // `packages.identity.entry-package`): one given with its name and
        // other files is a second package, and a copy found in a folder of
        // packages is replaced by it.
        try b.addExplicit(p);
        try b.register(p);
        return p;
    }
};

/// Whether the real path `path` is the directory `root` or inside it.
fn within(root: []const u8, path: []const u8) bool {
    if (!std.mem.startsWith(u8, path, root)) return false;
    if (path.len == root.len) return true;
    if (root.len > 0 and std.fs.path.isSep(root[root.len - 1])) return true;
    return std.fs.path.isSep(path[root.len]);
}

/// The module of a file outside a package, from its path from the root
/// (names separated by `/`): the path without `.schema.haus` at its end
/// (spec §13.3, `packages.identity.file-prefix`), `billing/order` for
/// `billing/order.schema.haus`. An entry file of another name keeps it
/// whole.
fn fileModule(path: []const u8) []const u8 {
    const ext = ".schema.haus";
    if (path.len > ext.len and std.mem.endsWith(u8, path, ext) and path[path.len - ext.len - 1] != '/') return path[0 .. path.len - ext.len];
    return path;
}

const Manifest = struct { name: []const u8, version: []const u8, has_rules: bool };

/// A manifest: one record with a valid `name` and `version`, other fields
/// ignored but `rules`, whose presence is kept (`package-manifest` when the
/// package is reached, packages.md §4).
fn parseManifest(arena: Allocator, text: []const u8) ?Manifest {
    const root = @import("root.zig");
    const parsed = root.parse(arena, text, .{}) catch return null;
    const val = parsed.value;
    if (val != .record) return null;
    var name: ?[]const u8 = null;
    var version: ?[]const u8 = null;
    var has_rules = false;
    for (val.record) |f| {
        if (std.mem.eql(u8, f.key, "name")) name = if (f.value == .string) f.value.string else return null;
        if (std.mem.eql(u8, f.key, "version")) version = if (f.value == .string) f.value.string else return null;
        if (std.mem.eql(u8, f.key, "rules")) has_rules = true;
    }
    const n = name orelse return null;
    const ver = version orelse return null;
    if (!schema_mod.isPackageName(n) or !validSemver(ver)) return null;
    return .{ .name = n, .version = ver, .has_rules = has_rules };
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
pub fn build(gpa: Allocator, io: Io, entry: []const u8, options: Options) Error!*Build {
    const b = try gpa.create(Build);
    b.* = .{ .gpa = gpa, .io = io, .arena_state = .init(gpa), .options = options };
    b.shared = schema_mod.Build.create(gpa) catch |e| {
        gpa.destroy(b);
        return e;
    };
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
    const real = real_entry orelse return b.fail(.@"import-not-found", "the schema file {s} doesn't exist", .{b.quotePath(b.display(entry))});
    // The root is checked before the entry file is read (spec §13.3,
    // `packages.root.checked-first`): an entry file outside the root given
    // is never opened.
    b.root_dir = try b.checkRoot(real, real_root);
    try b.checkEntryNames(real);
    const text = b.readBefore(real) orelse switch (try b.readCounted(Io.Dir.cwd(), real, options.max_file)) {
        .bytes => |t| t,
        .too_large => return b.fail(.@"file-too-large", "the schema file {s} is larger than {d} bytes", .{ b.quotePath(b.displayReal(real)), options.max_file }),
        else => return b.fail(.@"import-not-found", "the schema file {s} is not a regular file", .{b.quotePath(b.displayReal(real))}),
    };
    // A package's `schema.haus` given as the entry file is that package's
    // schema.
    const package = try b.entryPackage(real, text);
    const root = try b.readFile(real, package, text, false);
    if (package) |p| p.file = root;
    b.root = root.schema;
    try b.load(root);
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

test "a file's module is its path from the root without .schema.haus" {
    try std.testing.expectEqualStrings("order", fileModule("order.schema.haus"));
    try std.testing.expectEqualStrings("billing/order", fileModule("billing/order.schema.haus"));
    try std.testing.expectEqualStrings("std/uuid", fileModule("std/uuid.schema.haus"));
    try std.testing.expectEqualStrings("app.haus", fileModule("app.haus"));
    try std.testing.expectEqualStrings("x/schema.haus", fileModule("x/schema.haus"));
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

test "packages as values, bundles, a package's rules in its schema, the official packages" {
    const testing = std.testing;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer {
        tmp.dir.close(io);
        tmp.parent_dir.close(io);
    }
    try tmp.dir.writeFile(io, .{ .sub_path = "app.schema.haus", .data = "import @acme/ids@1 (Order)\nimport std/uuid (Uuid)\ntype Root = { order: Order, ref: Uuid }" });
    const entry = try tmp.dir.realPathFileAlloc(io, "app.schema.haus", testing.allocator);
    defer testing.allocator.free(entry);
    // @acme/ids, a bundle whose schema gives Id a rule, holding the bundle
    // of the package it imports, which comes from plain data.
    const orders = Package.make("{ name: \"@acme/orders\", version: \"1.0.0\" }", "type Line = { qty: Int }");
    const ids_schema =
        \\import @acme/orders@1 (Line)
        \\type Id = closed < Id String >
        \\  by "short ids"
        \\  where Id(s): len(s) <= 4 otherwise "an id has at most 4 characters"
        \\  ok  Id("a1")
        \\  bad Id("a12345")
        \\type Order = { id: Id, lines: Array Line }
    ;
    const ids: Package = .{
        .manifest = "{ name: \"@acme/ids\", version: \"1.2.0\" }",
        .schema = ids_schema,
        .imports = &.{&orders},
    };
    {
        const b = try build(testing.allocator, io, entry, .{ .values = &.{&ids} });
        defer b.deinit();
        const list = try b.packageList(b.arena());
        try testing.expectEqual(@as(usize, 2), list.len);
        try testing.expectEqualStrings("@acme/ids@1.2.0", list[0]);
        try testing.expectEqualStrings("@acme/orders@1.0.0", list[1]);
        const root = b.root.get("Root").?;
        var d: Diagnostic = .{};
        const a = b.arena();
        _ = try decoding.decodeText(a, a, root, "{ order: { id: Id(\"a1\"), lines: [] }, ref: Uuid(\"0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57\") }", .{ .diagnostic = &d });
        try testing.expectError(error.Haus, decoding.decodeText(a, a, root, "{ order: { id: Id(\"a12345\"), lines: [] }, ref: Uuid(\"0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57\") }", .{ .diagnostic = &d }));
        try testing.expectEqual(Code.@"rule-rejected", d.code);
        try testing.expectEqualStrings("$.order.id", d.path());
        try testing.expectEqualStrings("@acme/ids@1#Id", d.typeId());
        try testing.expectEqualStrings("an id has at most 4 characters", d.message());
        try testing.expectError(error.Haus, decoding.decodeText(a, a, root, "{ order: { id: Id(\"a1\"), lines: [] }, ref: Uuid(\"X\") }", .{ .diagnostic = &d }));
        try testing.expectEqualStrings("std/uuid#Uuid", d.typeId());
    }
    var d: Diagnostic = .{};
    // The field rules of packages 0.2: package-manifest, where an import
    // reaches the package.
    const listed = Package.make("{ name: \"@acme/ids\", version: \"1.2.0\", rules: { \"Id\": \"short\" } }", ids_schema);
    try testing.expectError(error.Haus, build(testing.allocator, io, entry, .{ .values = &.{ &listed, &orders }, .diagnostic = &d }));
    try testing.expectEqual(Code.@"package-manifest", d.code);
    // A rule in a package's schema that doesn't load: the message names
    // the package.
    const broken = Package.make(ids.manifest, "type Id = closed < Id String >\n  by \"b\"\n  where Id(s): len(s) * len(s) > 0 otherwise \"m\"\n  ok Id(\"a\")\ntype Order = { id: Id }");
    try testing.expectError(error.Haus, build(testing.allocator, io, entry, .{ .values = &.{&broken}, .diagnostic = &d }));
    try testing.expectEqual(Code.@"rule-invalid", d.code);
    try testing.expect(std.mem.indexOf(u8, d.message(), "@acme/ids") != null);
    // The former official package @haus-fmt/uuid: the message says where
    // its type is now.
    try tmp.dir.writeFile(io, .{ .sub_path = "old.schema.haus", .data = "import @haus-fmt/uuid@1 (Uuid)\ntype Root = { ref: Uuid }" });
    const old = try tmp.dir.realPathFileAlloc(io, "old.schema.haus", testing.allocator);
    defer testing.allocator.free(old);
    try testing.expectError(error.Haus, build(testing.allocator, io, old, .{ .diagnostic = &d }));
    try testing.expectEqual(Code.@"import-not-found", d.code);
    try testing.expect(std.mem.indexOf(u8, d.message(), "import std/uuid (Uuid)") != null);
    // An official package can't be replaced, also by a value.
    const fake = Package.make("{ name: \"@haus-fmt/money\", version: \"1.0.2\" }", "type Money = String");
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

test "not found: the missing name and the path wanted, cut at 256 characters" {
    const testing = std.testing;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer {
        tmp.dir.close(io);
        tmp.parent_dir.close(io);
    }
    const long = "a_directory_name_longer_than_forty_characters_in_all";
    try tmp.dir.createDirPath(io, "proj/" ++ long);
    try tmp.dir.writeFile(io, .{ .sub_path = "proj/" ++ long ++ "/a.schema.haus", .data = "import ./sub/missing (X)\ntype Root = { x: X }" });
    try tmp.dir.createDirPath(io, "proj/" ++ long ++ "/sub");
    const entry = try tmp.dir.realPathFileAlloc(io, "proj/" ++ long ++ "/a.schema.haus", testing.allocator);
    defer testing.allocator.free(entry);
    var d: Diagnostic = .{};
    try testing.expectError(error.Haus, build(testing.allocator, io, entry, .{ .root = "..", .diagnostic = &d }));
    try testing.expectEqual(Code.@"import-not-found", d.code);
    // The importing file and the path wanted, from the root, whole.
    try testing.expect(std.mem.indexOf(u8, d.message(), "'" ++ long ++ "/a.schema.haus'") != null);
    try testing.expect(std.mem.indexOf(u8, d.message(), "'" ++ long ++ "/sub/missing.schema.haus'") != null);
    try testing.expect(std.mem.indexOf(u8, d.message(), "'missing.schema.haus'") != null);
    // The import as written, quoted, then its path from the root (spec
    // §13.3, `packages.root.import-in-messages`).
    try testing.expect(std.mem.indexOf(u8, d.message(), "'./sub/missing' ('" ++ long ++ "/sub/missing.schema.haus')") != null);
    // A long import, and its path, are cut at 256.
    const name: [300]u8 = @splat('m');
    try tmp.dir.writeFile(io, .{ .sub_path = "proj/" ++ long ++ "/a.schema.haus", .data = "import ./sub/" ++ name ++ " (X)\ntype Root = { x: X }" });
    try testing.expectError(error.Haus, build(testing.allocator, io, entry, .{ .root = "..", .diagnostic = &d }));
    try testing.expect(std.mem.indexOf(u8, d.message(), "'./sub/" ++ name[0..249] ++ "…' ('" ++ long ++ "/sub/" ++ name[0 .. 250 - long.len] ++ "…')") != null);
    // Above the root: the path from the root, made from the text alone.
    try tmp.dir.writeFile(io, .{ .sub_path = "proj/" ++ long ++ "/a.schema.haus", .data = "import ../../elsewhere/s (X)\ntype Root = { x: X }" });
    try testing.expectError(error.Haus, build(testing.allocator, io, entry, .{ .root = "..", .diagnostic = &d }));
    try testing.expectEqual(Code.@"import-outside-root", d.code);
    try testing.expect(std.mem.indexOf(u8, d.message(), "'../../elsewhere/s' ('../elsewhere/s.schema.haus')") != null);
}

test "the root is checked before the entry file is read" {
    const testing = std.testing;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer {
        tmp.dir.close(io);
        tmp.parent_dir.close(io);
    }
    try tmp.dir.createDirPath(io, "root");
    // Too large to read: outside the root it is never opened.
    try tmp.dir.writeFile(io, .{ .sub_path = "big.schema.haus", .data = "type A = Int                                                     " });
    const entry = try tmp.dir.realPathFileAlloc(io, "big.schema.haus", testing.allocator);
    defer testing.allocator.free(entry);
    var d: Diagnostic = .{};
    try testing.expectError(error.Haus, build(testing.allocator, io, entry, .{ .root = "root", .max_file = 8, .diagnostic = &d }));
    try testing.expectEqual(Code.@"import-outside-root", d.code);
}

test "a package's schema.haus as the entry file is the package's schema" {
    const testing = std.testing;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer {
        tmp.dir.close(io);
        tmp.parent_dir.close(io);
    }
    try tmp.dir.createDirPath(io, "orders");
    try tmp.dir.writeFile(io, .{ .sub_path = "orders/package.haus", .data = "{ name: \"@acme/orders\", version: \"1.2.0\" }" });
    try tmp.dir.writeFile(io, .{ .sub_path = "orders/schema.haus", .data = "type Order = { id: Int }" });
    const entry = try tmp.dir.realPathFileAlloc(io, "orders/schema.haus", testing.allocator);
    defer testing.allocator.free(entry);
    const b = try build(testing.allocator, io, entry, .{});
    defer b.deinit();
    try testing.expectEqualStrings("@acme/orders@1#Order", b.root.get("Order").?.id);
    // The package is one of the schema's.
    var list_arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer list_arena.deinit();
    const list = try b.packageList(list_arena.allocator());
    try testing.expectEqual(1, list.len);
    try testing.expectEqualStrings("@acme/orders@1.2.0", list[0]);
    // A package given as a value with its name and other files: two packages.
    var d: Diagnostic = .{};
    const other = Package.make("{ name: \"@acme/orders\", version: \"1.3.0\" }", "type Order = { id: Int }");
    try testing.expectError(error.Haus, build(testing.allocator, io, entry, .{ .values = &.{&other}, .diagnostic = &d }));
    try testing.expectEqual(Code.@"duplicate-package", d.code);
    // A manifest in the reserved scope.
    try tmp.dir.createDirPath(io, "fake");
    try tmp.dir.writeFile(io, .{ .sub_path = "fake/package.haus", .data = "{ name: \"@haus-fmt/fake\", version: \"1.0.0\" }" });
    try tmp.dir.writeFile(io, .{ .sub_path = "fake/schema.haus", .data = "type F = Int" });
    const fake = try tmp.dir.realPathFileAlloc(io, "fake/schema.haus", testing.allocator);
    defer testing.allocator.free(fake);
    try testing.expectError(error.Haus, build(testing.allocator, io, fake, .{ .diagnostic = &d }));
    try testing.expectEqual(Code.@"package-manifest", d.code);
}

test "a package's schema.haus as the entry file counts as given by its directory" {
    const testing = std.testing;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer {
        tmp.dir.close(io);
        tmp.parent_dir.close(io);
    }
    try tmp.dir.createDirPath(io, "orders");
    try tmp.dir.writeFile(io, .{ .sub_path = "orders/package.haus", .data = "{ name: \"@acme/orders\", version: \"1.0.0\" }" });
    try tmp.dir.writeFile(io, .{ .sub_path = "orders/schema.haus", .data = "type Order = { id: Int }" });
    try tmp.dir.createDirPath(io, "schemas/orders");
    try tmp.dir.writeFile(io, .{ .sub_path = "schemas/orders/package.haus", .data = "{ name: \"@acme/orders\", version: \"1.1.0\" }" });
    try tmp.dir.writeFile(io, .{ .sub_path = "schemas/orders/schema.haus", .data = "type Order = { id: Int, note: String }" });
    const entry = try tmp.dir.realPathFileAlloc(io, "orders/schema.haus", testing.allocator);
    defer testing.allocator.free(entry);
    const folder = try tmp.dir.realPathFileAlloc(io, "schemas", testing.allocator);
    defer testing.allocator.free(folder);
    // The copy found in the folder is replaced by it, not a second package.
    const b = try build(testing.allocator, io, entry, .{ .folders = &.{folder} });
    defer b.deinit();
    try testing.expectEqualStrings("@acme/orders@1#Order", b.root.get("Order").?.id);
    var list_arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer list_arena.deinit();
    const list = try b.packageList(list_arena.allocator());
    try testing.expectEqual(1, list.len);
    try testing.expectEqualStrings("@acme/orders@1.0.0", list[0]);
    // A copy given by its directory with other files is a second package;
    // the message names the entry's package by its directory's path from
    // the root's parent.
    const other = try tmp.dir.realPathFileAlloc(io, "schemas/orders", testing.allocator);
    defer testing.allocator.free(other);
    var d: Diagnostic = .{};
    try testing.expectError(error.Haus, build(testing.allocator, io, entry, .{ .packages = &.{other}, .diagnostic = &d }));
    try testing.expectEqual(Code.@"duplicate-package", d.code);
    try testing.expect(std.mem.indexOf(u8, d.message(), "given as 'orders'") != null);
    try testing.expect(std.mem.indexOf(u8, d.message(), entry) == null);
}

test "the names on the entry file's path from the root are path names" {
    const testing = std.testing;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer {
        tmp.dir.close(io);
        tmp.parent_dir.close(io);
    }
    try tmp.dir.writeFile(io, .{ .sub_path = "My Schema.schema.haus", .data = "type Root = Int" });
    try tmp.dir.createDirPath(io, "proj/a#b");
    try tmp.dir.writeFile(io, .{ .sub_path = "proj/a#b/app.schema.haus", .data = "type Root = Int" });
    try tmp.dir.createDirPath(io, "proj/ok");
    try tmp.dir.writeFile(io, .{ .sub_path = "proj/ok/.hidden.schema.haus", .data = "type Root = Int" });
    try tmp.dir.createDirPath(io, "pkg dir");
    try tmp.dir.writeFile(io, .{ .sub_path = "pkg dir/package.haus", .data = "{ name: \"@acme/orders\", version: \"1.0.0\" }" });
    try tmp.dir.writeFile(io, .{ .sub_path = "pkg dir/schema.haus", .data = "type Order = Int" });
    const proj = try tmp.dir.realPathFileAlloc(io, "proj", testing.allocator);
    defer testing.allocator.free(proj);
    var d: Diagnostic = .{};
    // Its own name, checked before it is read (too large to read here).
    const spaced = try tmp.dir.realPathFileAlloc(io, "My Schema.schema.haus", testing.allocator);
    defer testing.allocator.free(spaced);
    try testing.expectError(error.Haus, build(testing.allocator, io, spaced, .{ .max_file = 4, .diagnostic = &d }));
    try testing.expectEqual(Code.@"import-not-found", d.code);
    try testing.expect(std.mem.indexOf(u8, d.message(), "'My Schema.schema.haus'") != null);
    // A directory between the root and the entry file.
    const hashed = try tmp.dir.realPathFileAlloc(io, "proj/a#b/app.schema.haus", testing.allocator);
    defer testing.allocator.free(hashed);
    try testing.expectError(error.Haus, build(testing.allocator, io, hashed, .{ .root = proj, .diagnostic = &d }));
    try testing.expectEqual(Code.@"import-not-found", d.code);
    try testing.expect(std.mem.indexOf(u8, d.message(), "'a#b'") != null);
    // Only the names from the root: the root's own name is no matter.
    const b = try build(testing.allocator, io, hashed, .{});
    b.deinit();
    // The root is checked first.
    const ok = try tmp.dir.realPathFileAlloc(io, "proj/ok", testing.allocator);
    defer testing.allocator.free(ok);
    try testing.expectError(error.Haus, build(testing.allocator, io, hashed, .{ .root = ok, .diagnostic = &d }));
    try testing.expectEqual(Code.@"import-outside-root", d.code);
    // A name that starts with a dot.
    const hidden = try tmp.dir.realPathFileAlloc(io, "proj/ok/.hidden.schema.haus", testing.allocator);
    defer testing.allocator.free(hidden);
    try testing.expectError(error.Haus, build(testing.allocator, io, hidden, .{ .diagnostic = &d }));
    try testing.expectEqual(Code.@"import-not-found", d.code);
    // A package's schema.haus too, its directory's name from a wider root.
    const pkg = try tmp.dir.realPathFileAlloc(io, "pkg dir/schema.haus", testing.allocator);
    defer testing.allocator.free(pkg);
    const top = try tmp.dir.realPathFileAlloc(io, ".", testing.allocator);
    defer testing.allocator.free(top);
    try testing.expectError(error.Haus, build(testing.allocator, io, pkg, .{ .root = top, .diagnostic = &d }));
    try testing.expectEqual(Code.@"import-not-found", d.code);
    try testing.expect(std.mem.indexOf(u8, d.message(), "'pkg dir'") != null);
}

test "a value and a folder's package of one name; the reserved scope" {
    const testing = std.testing;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer {
        tmp.dir.close(io);
        tmp.parent_dir.close(io);
    }
    try tmp.dir.createDirPath(io, "schemas/ids");
    try tmp.dir.writeFile(io, .{ .sub_path = "schemas/ids/package.haus", .data = "{ name: \"@acme/ids\", version: \"1.0.0\" }" });
    try tmp.dir.writeFile(io, .{ .sub_path = "schemas/ids/schema.haus", .data = "type Id = Int" });
    try tmp.dir.createDirPath(io, "vendor/ids");
    try tmp.dir.writeFile(io, .{ .sub_path = "vendor/ids/package.haus", .data = "{ name: \"@acme/ids\", version: \"1.1.0\" }" });
    try tmp.dir.writeFile(io, .{ .sub_path = "vendor/ids/schema.haus", .data = "type Id = String" });
    try tmp.dir.writeFile(io, .{ .sub_path = "app.schema.haus", .data = "import @acme/ids@1 (Id)\ntype Root = { id: Id }" });
    const entry = try tmp.dir.realPathFileAlloc(io, "app.schema.haus", testing.allocator);
    defer testing.allocator.free(entry);
    const folder = try tmp.dir.realPathFileAlloc(io, "schemas", testing.allocator);
    defer testing.allocator.free(folder);
    const vendor = try tmp.dir.realPathFileAlloc(io, "vendor/ids", testing.allocator);
    defer testing.allocator.free(vendor);
    const value = Package.make("{ name: \"@acme/ids\", version: \"1.1.0\" }", "type Id = String");
    var d: Diagnostic = .{};
    // A folder's package replaces no value: two packages named @acme/ids.
    try testing.expectError(error.Haus, build(testing.allocator, io, entry, .{ .values = &.{&value}, .folders = &.{folder}, .diagnostic = &d }));
    try testing.expectEqual(Code.@"duplicate-package", d.code);
    try testing.expect(std.mem.indexOf(u8, d.message(), "schemas/ids") != null);
    // The same value beside the same package by its directory: one package,
    // and the folder's is not used.
    const b = try build(testing.allocator, io, entry, .{ .values = &.{&value}, .packages = &.{vendor}, .folders = &.{folder} });
    defer b.deinit();
    const list = try b.packageList(b.arena());
    try testing.expectEqualStrings("@acme/ids@1.1.0", list[0]);
    // A value in the reserved scope, imported or not.
    const fake = Package.make("{ name: \"@haus-fmt/uuid\", version: \"1.0.0\" }", "type Uuid = String");
    try testing.expectError(error.Haus, build(testing.allocator, io, entry, .{ .values = &.{ &value, &fake }, .diagnostic = &d }));
    try testing.expectEqual(Code.@"package-manifest", d.code);
    try testing.expect(std.mem.indexOf(u8, d.message(), "@haus-fmt/uuid") != null);
}

test "one load cost budget for the files of a schema (spec §14)" {
    const testing = std.testing;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer {
        tmp.dir.close(io);
        tmp.parent_dir.close(io);
    }
    // 4 uses of a pattern of 1024 literal characters (2,162,880 each): two
    // files are above 2^24.
    const rules =
        \\pattern big = "a"*255 "b"*255 "c"*255 "d"*255 "e"*4
        \\type NAME = closed < NAME String >
        \\  by "t"
        \\  where NAME(s): s is big, s is big, s is big
        \\  ok  NAME("x")
        \\  bad NAME("y")
        \\
    ;
    const b_text = try std.mem.replaceOwned(u8, testing.allocator, rules, "NAME", "B");
    defer testing.allocator.free(b_text);
    const a_rules = try std.mem.replaceOwned(u8, testing.allocator, rules, "NAME", "A");
    defer testing.allocator.free(a_rules);
    const a_text = try std.mem.concat(testing.allocator, u8, &.{ "import ./b (B)\n", a_rules, "type Root = { a: A, b: B }\n" });
    defer testing.allocator.free(a_text);
    try tmp.dir.writeFile(io, .{ .sub_path = "b.schema.haus", .data = b_text });
    try tmp.dir.writeFile(io, .{ .sub_path = "a.schema.haus", .data = a_text });
    try tmp.dir.writeFile(io, .{ .sub_path = "alone.schema.haus", .data = a_rules });
    const alone = try tmp.dir.realPathFileAlloc(io, "alone.schema.haus", testing.allocator);
    defer testing.allocator.free(alone);
    const one = try build(testing.allocator, io, alone, .{});
    // The rule's `is`es and the type are 3 and 3 entries.
    try testing.expectEqual(@as(u64, 4 * 2_162_880 + 32 * 6), one.shared.cost.total());
    one.deinit();
    const b_path = try tmp.dir.realPathFileAlloc(io, "b.schema.haus", testing.allocator);
    defer testing.allocator.free(b_path);
    const other = try build(testing.allocator, io, b_path, .{});
    other.deinit();
    const entry = try tmp.dir.realPathFileAlloc(io, "a.schema.haus", testing.allocator);
    defer testing.allocator.free(entry);
    var d: Diagnostic = .{};
    try testing.expectError(error.Haus, build(testing.allocator, io, entry, .{ .diagnostic = &d }));
    try testing.expectEqual(Code.@"schema-too-large", d.code);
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

test "a file imported many times is looked up and read once" {
    const testing = std.testing;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer {
        tmp.dir.close(io);
        tmp.parent_dir.close(io);
    }
    const imports = 200;
    const padding = 64 * 1024;
    var a: std.ArrayList(u8) = .empty;
    defer a.deinit(testing.allocator);
    var x: std.ArrayList(u8) = .empty;
    defer x.deinit(testing.allocator);
    for (0..imports) |i| {
        // By two spellings: from `sub`, `./x` and `../sub/x`.
        try a.print(testing.allocator, "import {s} (T{d})\n", .{ if (i % 2 == 0) "./x" else "../sub/x", i });
        try x.print(testing.allocator, "type T{d} = Int\n", .{i});
    }
    try a.appendSlice(testing.allocator, "type Root = T0\n");
    try x.appendSlice(testing.allocator, "//");
    try x.appendNTimes(testing.allocator, 'p', padding);
    try tmp.dir.createDirPath(io, "sub");
    try tmp.dir.writeFile(io, .{ .sub_path = "sub/a.schema.haus", .data = a.items });
    try tmp.dir.writeFile(io, .{ .sub_path = "sub/x.schema.haus", .data = x.items });
    const entry = try tmp.dir.realPathFileAlloc(io, "sub/a.schema.haus", testing.allocator);
    defer testing.allocator.free(entry);
    var counting: testing.FailingAllocator = .init(testing.allocator, .{});
    const b = try build(counting.allocator(), io, entry, .{ .root = ".." });
    defer b.deinit();
    try testing.expectEqual(2, b.schema_files);
    // Read for each import, x alone would take 200 times its size.
    try testing.expect(counting.allocated_bytes < 60 * padding);
    // One listing for each directory, whether a walk is in it or it is
    // looked at as a package's.
    const sub = std.fs.path.dirname(entry).?;
    try testing.expectEqual(2, b.open_listings.count());
    var it = b.open_listings.valueIterator();
    const listed_sub = b.listings.get(sub).?.?.sorted.ptr;
    try testing.expect(it.next().?.*.?.sorted.ptr == listed_sub or it.next().?.*.?.sorted.ptr == listed_sub);
}

test "the limit of schema files is checked before the next one is opened" {
    const testing = std.testing;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer {
        tmp.dir.close(io);
        tmp.parent_dir.close(io);
    }
    try tmp.dir.writeFile(io, .{ .sub_path = "x.schema.haus", .data = "type X = Int" });
    // Neither can be read: too large, and a directory.
    const spaces: [200]u8 = @splat(' ');
    try tmp.dir.writeFile(io, .{ .sub_path = "large.schema.haus", .data = "type L = Int" ++ spaces });
    try tmp.dir.createDirPath(io, "ids");
    try tmp.dir.writeFile(io, .{ .sub_path = "ids/package.haus", .data = "{ name: \"@acme/ids\", version: \"1.0.0\" }" });
    try tmp.dir.createDirPath(io, "ids/schema.haus");
    try tmp.dir.writeFile(io, .{ .sub_path = "a.schema.haus", .data = "import ./x (X)\nimport ./large (L)\ntype Root = X" });
    try tmp.dir.writeFile(io, .{ .sub_path = "b.schema.haus", .data = "import ./x (X)\nimport @acme/ids (Id)\ntype Root = X" });
    const ids = try tmp.dir.realPathFileAlloc(io, "ids", testing.allocator);
    defer testing.allocator.free(ids);
    for ([_][]const u8{ "a.schema.haus", "b.schema.haus" }, [_]Code{ .@"file-too-large", .@"package-path" }) |name, unlimited| {
        const entry = try tmp.dir.realPathFileAlloc(io, name, testing.allocator);
        defer testing.allocator.free(entry);
        var d: Diagnostic = .{};
        try testing.expectError(error.Haus, build(testing.allocator, io, entry, .{ .packages = &.{ids}, .max_file = 128, .diagnostic = &d }));
        try testing.expectEqual(unlimited, d.code);
        try testing.expectError(error.Haus, build(testing.allocator, io, entry, .{ .packages = &.{ids}, .max_file = 128, .max_schema_files = 2, .diagnostic = &d }));
        try testing.expectEqual(Code.@"too-many-files", d.code);
    }
}

/// Builds `entry` with `options`: the code of its error (null if it loads).
fn codeOfBuild(entry: []const u8, options: Options) !?Code {
    var d: Diagnostic = .{};
    var with = options;
    with.diagnostic = &d;
    const b = build(std.testing.allocator, std.testing.io, entry, with) catch |e| switch (e) {
        error.Haus => return d.code,
        else => return e,
    };
    b.deinit();
    return null;
}

/// The path of `name` in the test's directory `tmp`, in `arena`.
fn testPath(arena: Allocator, tmp: std.testing.TmpDir, name: []const u8) ![]const u8 {
    return tmp.dir.realPathFileAlloc(std.testing.io, name, arena);
}

test "the texts of a build are limited together, whatever they are read from" {
    const testing = std.testing;
    const io = testing.io;
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer {
        tmp.dir.close(io);
        tmp.parent_dir.close(io);
    }
    const manifest = "{ name: \"@acme/ids\", version: \"1.0.0\" }";
    const schema = "type Id = Int";
    const beside = "{ \"version\": \"1.0.0\" }";
    const app = "import ./x (X)\nimport @acme/ids (Id)\nimport std/uuid (Uuid)\nimport @haus-fmt/money (Money)\ntype Root = Id";
    const x = "type X = Int";
    try tmp.dir.createDirPath(io, "schemas/ids");
    try tmp.dir.writeFile(io, .{ .sub_path = "schemas/ids/package.haus", .data = manifest });
    try tmp.dir.writeFile(io, .{ .sub_path = "schemas/ids/package.json", .data = beside });
    try tmp.dir.writeFile(io, .{ .sub_path = "schemas/ids/schema.haus", .data = schema });
    try tmp.dir.writeFile(io, .{ .sub_path = "app.schema.haus", .data = app });
    try tmp.dir.writeFile(io, .{ .sub_path = "x.schema.haus", .data = x });
    const entry = try testPath(arena, tmp, "app.schema.haus");
    const folder = try testPath(arena, tmp, "schemas");
    const dir = try testPath(arena, tmp, "schemas/ids");
    const value: Package = .make(manifest, schema);
    const tree: Tree = .{ .shown = "ids", .source = .{ .files = &.{
        .{ .name = "package.haus", .bytes = manifest }, .{ .name = "package.json", .bytes = beside }, .{ .name = "schema.haus", .bytes = schema },
    } } };
    const files_size = app.len + x.len + manifest.len + beside.len + schema.len;
    for ([_]Options{ .{ .packages = &.{dir} }, .{ .folders = &.{folder} }, .{ .trees = &.{tree} }, .{ .values = &.{ &value, &value } } }, [_]usize{ files_size, files_size, files_size, files_size - beside.len }) |given, size| {
        var options = given;
        options.max_total_bytes = size;
        try testing.expectEqual(null, try codeOfBuild(entry, options));
        options.max_total_bytes = size - 1;
        try testing.expectEqual(Code.@"too-many-files", (try codeOfBuild(entry, options)).?);
        // The folder's package isn't skipped for it: the build ends there.
        options.max_total_bytes = manifest.len - 1;
        try testing.expectEqual(Code.@"too-many-files", (try codeOfBuild(entry, options)).?);
    }
    // A file over its own limit too is too large itself.
    try testing.expectEqual(Code.@"file-too-large", (try codeOfBuild(entry, .{ .max_file = 20, .max_total_bytes = 10 })).?);
    // Nothing after the text over the limit is read: `x` can't be.
    try tmp.dir.createDirPath(io, "y.schema.haus");
    try tmp.dir.writeFile(io, .{ .sub_path = "b.schema.haus", .data = "import ./x (X)\nimport ./y (Y)\ntype Root = X" });
    const b = try testPath(arena, tmp, "b.schema.haus");
    try testing.expectEqual(Code.@"import-not-found", (try codeOfBuild(b, .{})).?);
    try testing.expectEqual(Code.@"too-many-files", (try codeOfBuild(b, .{ .max_total_bytes = 50 })).?);
}

test "a build reads no file past the limit of its texts" {
    const testing = std.testing;
    const io = testing.io;
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer {
        tmp.dir.close(io);
        tmp.parent_dir.close(io);
    }
    // 16 files of 1 MiB, and a directory by the name of a file.
    const mib = 1024 * 1024;
    const large = try arena.alloc(u8, mib);
    var imports: std.ArrayList(u8) = .empty;
    for (0..16) |i| {
        @memset(large, ' ');
        _ = try std.fmt.bufPrint(large, "type T{d} = Int", .{i});
        try tmp.dir.writeFile(io, .{ .sub_path = try std.fmt.allocPrint(arena, "f{d}.schema.haus", .{i}), .data = large });
        try imports.print(arena, "import ./f{d} (T{d})\n", .{ i, i });
    }
    try tmp.dir.createDirPath(io, "dir.schema.haus");
    try imports.appendSlice(arena, "import ./dir (D)\ntype Root = T0");
    try tmp.dir.writeFile(io, .{ .sub_path = "a.schema.haus", .data = imports.items });
    const entry = try testPath(arena, tmp, "a.schema.haus");
    var d: Diagnostic = .{};
    try testing.expectError(error.Haus, build(testing.allocator, io, entry, .{ .diagnostic = &d }));
    try testing.expectEqual(Code.@"too-many-files", d.code);
    try testing.expect(std.mem.indexOf(u8, d.message(), "16777216 bytes together") != null);
    // The entry file and 15 of them are read, not the 16th; the 17th, which
    // can't be, is never reached.
    try testing.expectEqual(Code.@"too-many-files", (try codeOfBuild(entry, .{ .max_total_bytes = 16 * mib + imports.items.len - 1 })).?);
    try testing.expectEqual(Code.@"import-not-found", (try codeOfBuild(entry, .{ .max_total_bytes = 16 * mib + imports.items.len })).?);
}

test "the entries of the directories a build lists are limited together" {
    const testing = std.testing;
    const io = testing.io;
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer {
        tmp.dir.close(io);
        tmp.parent_dir.close(io);
    }
    try tmp.dir.createDirPath(io, "app/sub");
    try tmp.dir.createDirPath(io, "schemas/ids");
    for (0..30) |i| {
        try tmp.dir.writeFile(io, .{ .sub_path = try std.fmt.allocPrint(arena, "app/sub/{d}", .{i}), .data = "" });
        try tmp.dir.writeFile(io, .{ .sub_path = try std.fmt.allocPrint(arena, "schemas/ids/{d}", .{i}), .data = "" });
    }
    try tmp.dir.writeFile(io, .{ .sub_path = "app/a.schema.haus", .data = "import ./sub/x (X)\ntype Root = X" });
    try tmp.dir.writeFile(io, .{ .sub_path = "app/sub/x.schema.haus", .data = "type X = Int" });
    try tmp.dir.writeFile(io, .{ .sub_path = "schemas/ids/package.haus", .data = "{ name: \"@acme/ids\", version: \"1.0.0\" }" });
    try tmp.dir.writeFile(io, .{ .sub_path = "schemas/ids/schema.haus", .data = "type Id = Int" });
    const entry = try testPath(arena, tmp, "app/a.schema.haus");
    const folder = try testPath(arena, tmp, "schemas");
    // 2 in `app`, 31 in `sub`.
    try testing.expectEqual(null, try codeOfBuild(entry, .{ .max_listed_entries = 33 }));
    try testing.expectEqual(Code.@"too-many-files", (try codeOfBuild(entry, .{ .max_listed_entries = 32 })).?);
    try testing.expectEqual(Code.@"too-many-files", (try codeOfBuild(entry, .{ .max_listed_entries = 1 })).?);
    // And 32 in the package's directory; the folder has its own limit.
    try testing.expectEqual(null, try codeOfBuild(entry, .{ .folders = &.{folder}, .max_folder_entries = 1, .max_listed_entries = 65 }));
    try testing.expectEqual(Code.@"too-many-files", (try codeOfBuild(entry, .{ .folders = &.{folder}, .max_listed_entries = 64 })).?);
    try testing.expectEqual(Code.@"too-many-files", (try codeOfBuild(entry, .{ .folders = &.{folder}, .max_listed_entries = 31 })).?);
}

test "the limit of schema files: a file read already is found, std/uuid is none, the checks of the path come first" {
    const testing = std.testing;
    const io = testing.io;
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer {
        tmp.dir.close(io);
        tmp.parent_dir.close(io);
    }
    var imports: std.ArrayList(u8) = .empty;
    try imports.appendSlice(arena, "import std/uuid (Uuid)\n");
    for (0..255) |i| {
        try tmp.dir.writeFile(io, .{ .sub_path = try std.fmt.allocPrint(arena, "f{d}.schema.haus", .{i}), .data = try std.fmt.allocPrint(arena, "type T{d} = Int\ntype U{d} = Int", .{ i, i }) });
        try imports.print(arena, "import ./f{d} (T{d})\n", .{ i, i });
    }
    try tmp.dir.writeFile(io, .{ .sub_path = "late.schema.haus", .data = "type L = Int" });
    try tmp.dir.createDirPath(io, "dir.schema.haus");
    try tmp.dir.createDirPath(io, "p");
    try tmp.dir.writeFile(io, .{ .sub_path = "p/package.haus", .data = "{ name: \"@acme/ids\", version: \"1.0.0\" }" });
    try tmp.dir.writeFile(io, .{ .sub_path = "p/x.schema.haus", .data = "type X = Int" });
    for ([_][]const u8{ "import ./f0 (U0)", "import ./late (L)", "import ./dir (L)", "import ../late (L)", "import ./missing (L)", "import ./p/x (X)" }, [_]?Code{ null, .@"too-many-files", .@"too-many-files", .@"import-outside-root", .@"import-not-found", .@"package-path" }) |last, code| {
        try tmp.dir.writeFile(io, .{ .sub_path = "a.schema.haus", .data = try std.fmt.allocPrint(arena, "{s}{s}\ntype Root = Uuid", .{ imports.items, last }) });
        try testing.expectEqual(code, try codeOfBuild(try testPath(arena, tmp, "a.schema.haus"), .{}));
    }
}

test "the entry file imported: read once, its path checked as another file's" {
    const testing = std.testing;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer {
        tmp.dir.close(io);
        tmp.parent_dir.close(io);
    }
    try tmp.dir.createDirPath(io, "proj/pkg");
    try tmp.dir.writeFile(io, .{ .sub_path = "proj/b.schema.haus", .data = "import ./pkg/a (A)\ntype B = A" });
    try tmp.dir.writeFile(io, .{ .sub_path = "proj/pkg/a.schema.haus", .data = "import ../b (B)\ntype A = Int" });
    const entry = try tmp.dir.realPathFileAlloc(io, "proj/pkg/a.schema.haus", testing.allocator);
    defer testing.allocator.free(entry);
    var d: Diagnostic = .{};
    try testing.expectError(error.Haus, build(testing.allocator, io, entry, .{ .root = "..", .diagnostic = &d }));
    try testing.expectEqual(Code.@"import-cycle", d.code);
    // A target in a package's directory comes before the file.
    try tmp.dir.writeFile(io, .{ .sub_path = "proj/pkg/package.haus", .data = "{ name: \"@acme/ids\", version: \"1.0.0\" }" });
    try testing.expectError(error.Haus, build(testing.allocator, io, entry, .{ .root = "..", .diagnostic = &d }));
    try testing.expectEqual(Code.@"package-path", d.code);
}
