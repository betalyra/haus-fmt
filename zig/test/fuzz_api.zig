//! The modes of the Zig fuzz runner for the APIs that take no text of a
//! case (fuzz/README.md, "Values built in code", "Relative imports",
//! "Rules"), each reading a FILE of lines, one case a line:
//!
//!   zig-runner --build FILE        build instructions (below), built with the C ABI's
//!                                  builders (`haus_new_number`, `_string`, `_bytes`,
//!                                  `_array`, `_record`, `_variant`) and written with
//!                                  `haus_value_canonical`, `haus_value_hash`, `haus_stringify`
//!   zig-runner --build-value FILE  the same instructions as a Zig `Value` made directly,
//!                                  with no constructor: `canonical`, `hash` and
//!                                  `stringify` must find each mistake (finding Z1)
//!   zig-runner --imports FILE      lines `ENTRY ROOT` (hex of UTF-8, `-` for no root):
//!                                  `packages.build` with no packages: `ok OWN IMPORTED`
//!                                  (type names sorted, joined by `,`, `-` for none) or `err CODE`
//!   zig-runner --rule FILE         lines `TYPE HEX`: the value decoded with its package's
//!                                  schema and the rule's codecs (`codecs.money.iso`,
//!                                  `codecs.geo.wgs84`), encoded again: `ok <canonical form>`
//!                                  or `err PLACE CODE REASON`
//!
//! The build instructions, in prefix order: `n:HEX` a number from the text
//! of a literal, `s:HEX` a string, `b:HEX` a byte string, `a:N` an array of
//! the N values that follow, `r:N` a record of N fields (`k:HEX` and a value
//! each), `v:HEX:N` a variant and its N arguments; text as hex of
//! generalized UTF-8 (a lone surrogate as the three bytes UTF-8 would give
//! it), which a Zig string holds as bytes. A line is `err CODE` if a
//! constructor rejects the value, else `ok C H W`: the canonical form (hex),
//! the hash and the compact writer's text (hex), each `!CODE` if it fails.

const std = @import("std");
const haus = @import("haus");
const c = @import("c_api");
const build_options = @import("build_options");
const fuzz_schema = @import("fuzz_schema.zig");
const Value = haus.Value;
const Allocator = std.mem.Allocator;

pub const Mode = enum { build, @"build-value", imports, rule };

// ── build instructions ───────────────────────────────────────

const Token = struct {
    kind: u8,
    /// The text (hex decoded) of `n`, `s`, `b`, `k` and `v`.
    text: []const u8 = "",
    /// The count of `a`, `r` and `v`.
    count: usize = 0,
};

const Tokens = struct {
    items: []const Token,
    at: usize = 0,

    fn next(t: *Tokens) error{BadInstructions}!Token {
        if (t.at >= t.items.len) return error.BadInstructions;
        t.at += 1;
        return t.items[t.at - 1];
    }
};

fn tokenize(arena: Allocator, line: []const u8) ![]const Token {
    var out: std.ArrayList(Token) = .empty;
    var words = std.mem.tokenizeScalar(u8, line, ' ');
    while (words.next()) |w| {
        if (w.len < 2 or w[1] != ':') return error.BadInstructions;
        var parts = std.mem.splitScalar(u8, w[2..], ':');
        const first = parts.next() orelse "";
        const tok: Token = switch (w[0]) {
            'n', 's', 'b', 'k' => .{ .kind = w[0], .text = try fuzz_schema.hexDecode(arena, first) },
            'a', 'r' => .{ .kind = w[0], .count = try std.fmt.parseInt(usize, first, 10) },
            'v' => .{ .kind = 'v', .text = try fuzz_schema.hexDecode(arena, first), .count = try std.fmt.parseInt(usize, parts.next() orelse return error.BadInstructions, 10) },
            else => return error.BadInstructions,
        };
        try out.append(arena, tok);
    }
    return out.items;
}

/// The normalized literal (spec §2) of `text` if it is a number literal in
/// any spelling, as `haus_new_number` reads it: scanned with no limit
/// (spec §11: a number past a limit is still a number), then normalized.
fn normalized(arena: Allocator, text: []const u8) !?[]const u8 {
    const unlimited: haus.Limits = .{ .max_number_length = std.math.maxInt(u32), .max_exponent = std.math.maxInt(u32) };
    const ok = switch (haus.number.scan(text, 0, unlimited)) {
        .ok => |s| s.end == text.len,
        .err => false,
    };
    if (!ok or text.len == 0) return null;
    var out: std.ArrayList(u8) = .empty;
    try haus.number.appendNormalized(arena, &out, text);
    return out.items;
}

/// `--build-value`: the value as a Zig `Value`, made directly. A number
/// that isn't a literal keeps its text, which no writer takes.
fn plainValue(arena: Allocator, t: *Tokens) !Value {
    const tok = try t.next();
    switch (tok.kind) {
        'n' => return .{ .number = try normalized(arena, tok.text) orelse tok.text },
        's' => return .{ .string = tok.text },
        'b' => return .{ .bytes = tok.text },
        'a' => {
            const items = try arena.alloc(Value, tok.count);
            for (items) |*x| x.* = try plainValue(arena, t);
            return .{ .array = items };
        },
        'r' => {
            const fields = try arena.alloc(haus.Field, tok.count);
            for (fields) |*f| {
                const key = try t.next();
                if (key.kind != 'k') return error.BadInstructions;
                f.* = .{ .key = key.text, .value = try plainValue(arena, t) };
            }
            return .{ .record = fields };
        },
        'v' => {
            const args = try arena.alloc(Value, tok.count);
            for (args) |*x| x.* = try plainValue(arena, t);
            return .{ .variant = .{ .tag = tok.text, .args = args } };
        },
        else => return error.BadInstructions,
    }
}

/// A builder's outcome: the value, or the status and error of the first
/// builder that refused.
const Built = union(enum) {
    value: *const c.haus_value,
    refused: c_int,
};

/// `--build`: the value built with the C ABI's builders, children first.
fn cValue(arena: Allocator, doc: *c.haus_doc, t: *Tokens, err: *c.haus_error) !Built {
    const tok = try t.next();
    var out: ?*const c.haus_value = null;
    const status: c_int = switch (tok.kind) {
        'n' => c.haus_new_number(doc, tok.text.ptr, tok.text.len, &out, err),
        's' => c.haus_new_string(doc, tok.text.ptr, tok.text.len, &out, err),
        'b' => c.haus_new_bytes(doc, tok.text.ptr, tok.text.len, &out, err),
        'a', 'v' => blk: {
            const list = try arena.alloc(?*const c.haus_value, tok.count);
            for (list) |*x| switch (try cValue(arena, doc, t, err)) {
                .value => |p| x.* = p,
                .refused => |s| return .{ .refused = s },
            };
            break :blk if (tok.kind == 'a')
                c.haus_new_array(doc, list.ptr, list.len, &out, err)
            else
                c.haus_new_variant(doc, tok.text.ptr, tok.text.len, list.ptr, list.len, &out, err);
        },
        'r' => blk: {
            const fields = try arena.alloc(c.haus_field, tok.count);
            for (fields) |*f| {
                const key = try t.next();
                if (key.kind != 'k') return error.BadInstructions;
                switch (try cValue(arena, doc, t, err)) {
                    .value => |p| f.* = .{ .key = key.text.ptr, .key_len = key.text.len, .value = p },
                    .refused => |s| return .{ .refused = s },
                }
            }
            break :blk c.haus_new_record(doc, fields.ptr, fields.len, &out, err);
        },
        else => return error.BadInstructions,
    };
    if (status != c.HAUS_OK) return .{ .refused = status };
    return .{ .value = out.? };
}

fn hex(out: *std.Io.Writer, bytes: []const u8) !void {
    if (bytes.len == 0) return out.writeAll("-");
    for (bytes) |x| try out.print("{x:0>2}", .{x});
}

fn cCode(err: *const c.haus_error) []const u8 {
    return std.mem.sliceTo(&err.code, 0);
}

/// One of `ok C H W`: `!CODE` for HAUS_ERROR, `!status-N` for any other
/// failure (no code of §17), else the text as hex.
fn cPart(out: *std.Io.Writer, status: c_int, err: *const c.haus_error, text: []const u8, as_hex: bool) !void {
    if (status == c.HAUS_ERROR) return out.print("!{s}", .{cCode(err)});
    if (status != c.HAUS_OK) return out.print("!status-{d}", .{status});
    if (as_hex) try hex(out, text) else try out.writeAll(text);
}

fn buildCase(arena: Allocator, out: *std.Io.Writer, line: []const u8) !void {
    var tokens: Tokens = .{ .items = try tokenize(arena, line) };
    const doc = c.haus_doc_new() orelse return error.OutOfMemory;
    defer c.haus_doc_free(doc);
    var err: c.haus_error = undefined;
    const v = switch (try cValue(arena, doc, &tokens, &err)) {
        .value => |p| p,
        .refused => |s| return if (s == c.HAUS_ERROR) out.print("err {s}\n", .{cCode(&err)}) else out.print("crash builder status {d}\n", .{s}),
    };
    try out.writeAll("ok ");
    {
        var text: ?[*]u8 = null;
        var len: usize = 0;
        const s = c.haus_value_canonical(v, &text, &len, &err);
        try cPart(out, s, &err, if (s == c.HAUS_OK) text.?[0..len] else "", true);
        if (s == c.HAUS_OK) c.haus_free(text, len);
    }
    try out.writeByte(' ');
    {
        var h: [65]u8 = undefined;
        const s = c.haus_value_hash(v, &h, &err);
        try cPart(out, s, &err, h[0..64], false);
    }
    try out.writeByte(' ');
    {
        var text: ?[*]u8 = null;
        var len: usize = 0;
        const s = c.haus_stringify(v, c.HAUS_COMPACT, 2, 80, &text, &len, &err);
        try cPart(out, s, &err, if (s == c.HAUS_OK) text.?[0..len] else "", true);
        if (s == c.HAUS_OK) c.haus_free(text, len);
    }
    try out.writeByte('\n');
}

fn buildValueCase(arena: Allocator, out: *std.Io.Writer, line: []const u8) !void {
    var tokens: Tokens = .{ .items = try tokenize(arena, line) };
    const v = try plainValue(arena, &tokens);
    var d: haus.Diagnostic = .{};
    try out.writeAll("ok ");
    if (haus.canonical(arena, v, .{ .diagnostic = &d })) |text| try hex(out, text) else |e| switch (e) {
        error.Haus => try out.print("!{s}", .{d.code.name()}),
        else => return e,
    }
    try out.writeByte(' ');
    if (haus.hash(arena, v, .{ .diagnostic = &d })) |h| try out.writeAll(&h) else |e| switch (e) {
        error.Haus => try out.print("!{s}", .{d.code.name()}),
        else => return e,
    }
    try out.writeByte(' ');
    if (haus.stringify(arena, v, .{ .layout = .compact, .write = .{ .diagnostic = &d } })) |text| try hex(out, text) else |e| switch (e) {
        error.Haus => try out.print("!{s}", .{d.code.name()}),
        else => return e,
    }
    try out.writeByte('\n');
}

// ── relative imports ─────────────────────────────────────────

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.order(u8, a, b) == .lt;
}

/// The names sorted, joined by `,`; `-` for none.
fn names(out: *std.Io.Writer, arena: Allocator, list: []const []const u8) !void {
    if (list.len == 0) return out.writeByte('-');
    const sorted = try arena.dupe([]const u8, list);
    std.sort.pdq([]const u8, sorted, {}, lessThan);
    for (sorted, 0..) |n, i| {
        if (i > 0) try out.writeByte(',');
        try out.writeAll(n);
    }
}

fn importsCase(arena: Allocator, gpa: Allocator, io: std.Io, out: *std.Io.Writer, line: []const u8) !void {
    var parts = std.mem.splitScalar(u8, line, ' ');
    const entry = try fuzz_schema.hexDecode(arena, parts.next() orelse "");
    const root_hex = parts.next() orelse "-";
    const root: ?[]const u8 = if (std.mem.eql(u8, root_hex, "-")) null else try fuzz_schema.hexDecode(arena, root_hex);
    var d: haus.Diagnostic = .{};
    const b = haus.packages.build(gpa, io, entry, .{ .root = root, .diagnostic = &d }) catch |e| switch (e) {
        error.Haus => return out.print("err {s}\n", .{d.code.name()}),
        else => return e,
    };
    defer b.deinit();
    var own: std.ArrayList([]const u8) = .empty;
    for (b.root.defs) |def| try own.append(arena, def.name);
    var imported: std.ArrayList([]const u8) = .empty;
    var it = b.root.imported.keyIterator();
    while (it.next()) |k| try imported.append(arena, k.*);
    try out.writeAll("ok ");
    try names(out, arena, own.items);
    try out.writeByte(' ');
    try names(out, arena, imported.items);
    try out.writeByte('\n');
}

// ── rules ────────────────────────────────────────────────────

/// A package's schema, loaded with its module (`@haus-fmt/money@1`), and the
/// codecs of its rule.
const Profile = struct {
    schema: *haus.schema.Schema,
    codecs: haus.Codecs,
};

fn loadProfile(arena: Allocator, io: std.Io, dir_name: []const u8, list: []const *const haus.AnyCodec) !Profile {
    const cwd = std.Io.Dir.cwd();
    const dir = try std.fs.path.join(arena, &.{ build_options.repo_dir, "extensions", dir_name });
    const manifest = try cwd.readFileAlloc(io, try std.fs.path.join(arena, &.{ dir, "package.haus" }), arena, .unlimited);
    const m = (try haus.parse(arena, manifest, .{})).value;
    var name: []const u8 = "";
    var version: []const u8 = "";
    for (m.record) |f| {
        if (std.mem.eql(u8, f.key, "name")) name = f.value.string;
        if (std.mem.eql(u8, f.key, "version")) version = f.value.string;
    }
    const major = version[0 .. std.mem.indexOfScalar(u8, version, '.') orelse version.len];
    const module = try std.fmt.allocPrint(arena, "{s}@{s}", .{ name, major });
    const text = try cwd.readFileAlloc(io, try std.fs.path.join(arena, &.{ dir, "schema.haus" }), arena, .unlimited);
    return .{ .schema = try haus.schema.load(arena, text, .{ .module = module }), .codecs = try haus.Codecs.init(arena, list) };
}

fn profileCase(arena: Allocator, profiles: []const Profile, out: *std.Io.Writer, line: []const u8) !void {
    var parts = std.mem.splitScalar(u8, line, ' ');
    const type_name = parts.next() orelse "";
    const text = try fuzz_schema.hexDecode(arena, parts.next() orelse "");
    const p, const def = for (profiles) |*q| {
        if (q.schema.get(type_name)) |found| break .{ q, found };
    } else return out.print("err $ - no codecs for {s} in this binding\n", .{type_name});
    var d: haus.Diagnostic = .{};
    const parsed = haus.parseAll(arena, text, .{ .diagnostic = &d }) catch return out.writeAll("err $ - not a single value\n");
    if (parsed.value.len != 1) return out.writeAll("err $ - not a single value\n");
    const decoded = haus.decoding.decode(arena, def, parsed.value[0], .{ .codecs = &p.codecs, .diagnostic = &d }) catch |e| switch (e) {
        error.Haus => return fuzz_schema.errPlace(out, &d),
        else => return e,
    };
    const encoded = haus.decoding.encode(arena, def, decoded, .{ .codecs = &p.codecs, .diagnostic = &d }) catch |e| switch (e) {
        // Encoding what was decoded must work (the rules' "Encoding").
        error.Haus => return out.print("crash encoding failed: {s} at {s}\n", .{ d.code.name(), d.path() }),
        else => return e,
    };
    try out.print("ok {s}\n", .{try haus.canonical(arena, encoded, .{})});
}

// ── running ──────────────────────────────────────────────────

/// Runs a mode on the lines of `path`, a line printed for each.
pub fn run(io: std.Io, gpa: Allocator, mode: Mode, path: []const u8) !void {
    const data = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .unlimited);
    defer gpa.free(data);
    var buf: [1 << 16]u8 = undefined;
    var stdout: std.Io.File.Writer = .initStreaming(.stdout(), io, &buf);
    const out = &stdout.interface;
    var profile_arena: std.heap.ArenaAllocator = .init(gpa);
    defer profile_arena.deinit();
    const profiles: []const Profile = if (mode == .rule) &.{
        try loadProfile(profile_arena.allocator(), io, "money", &haus.codecs.money.iso),
        try loadProfile(profile_arena.allocator(), io, "geo", &haus.codecs.geo.wgs84),
    } else &.{};
    var lines = std.mem.splitScalar(u8, data, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        var arena_state = std.heap.ArenaAllocator.init(gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        switch (mode) {
            .build => try buildCase(arena, out, line),
            .@"build-value" => try buildValueCase(arena, out, line),
            .imports => try importsCase(arena, gpa, io, out, line),
            .rule => try profileCase(arena, profiles, out, line),
        }
    }
    try out.flush();
}
