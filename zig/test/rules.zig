//! The texts this binding has built in (`haus.official`), against the live
//! files and through the decoder. The official packages are byte for byte
//! the files of ../extensions, the standard modules those of ../spec/std,
//! and a standard module defines the types `StdModule.types` lists. Every
//! example of their rules (spec/rules.md §4.4) is run as an application
//! meets the value: an `ok` value decodes, encodes and passes the
//! check-only mode; a `bad` value is `rule-rejected` at `$` with its type's
//! id (std/time's types are built in: `invalid-time` at `$[0]`, core §15),
//! in decoding and in the check-only mode, also with a codec for the type
//! that accepts every value (a codec runs after the type's rule,
//! packages.md §7). Run by `zig build test`.

const std = @import("std");
const haus = @import("haus");
const build_options = @import("build_options");
const Allocator = std.mem.Allocator;
const Decoded = haus.Decoded;

/// A codec that accepts every value its type's schema accepts and keeps it.
fn keepAll(id: []const u8) haus.AnyCodec {
    return haus.Codec(Decoded).init(id, struct {
        fn dec(_: Allocator, d: Decoded, _: *haus.decoding.Reason) !Decoded {
            return d;
        }
    }.dec, struct {
        fn enc(_: Allocator, d: Decoded, _: *haus.decoding.Reason) !Decoded {
            return d;
        }
    }.enc).any;
}

/// A built-in text and the live file it copies.
const Copy = struct { text: []const u8, live: []const []const u8 };

/// A module whose rules' examples run: its schema, the id its types have,
/// and whether its types are std/time's (built in).
const Module = struct { schema: []const u8, id: []const u8, std_name: ?[]const u8 = null };

const Out = struct {
    w: *std.Io.Writer,
    failures: usize = 0,

    fn fail(o: *Out, comptime fmt: []const u8, args: anytype) !void {
        o.failures += 1;
        try o.w.print("FAIL " ++ fmt ++ "\n", args);
    }
};

/// Why an example fails as an application meets it, or null.
fn exampleFails(gpa: Allocator, arena: Allocator, def: *const haus.schema.Def, type_id: []const u8, built_in_time: bool, ex: haus.rulelang.syntax.Example) ![]const u8 {
    const text = try haus.stringify(arena, ex.value, .{ .layout = .compact });
    const keep = keepAll(type_id);
    var codecs = try haus.Codecs.init(arena, &.{&keep});
    for ([_]?*const haus.Codecs{ null, &codecs }) |cs| {
        var d: haus.Diagnostic = .{};
        const decoded = haus.decoding.decode(arena, def, ex.value, .{ .diagnostic = &d, .codecs = cs });
        var errs: std.ArrayList(haus.decoding.Issue) = .empty;
        for (try haus.decoding.checkWith(gpa, arena, def, text, .{ .codecs = cs })) |i| if (i.kind == .err) try errs.append(arena, i);
        if (ex.ok) {
            const v = decoded catch return std.fmt.allocPrint(arena, "rejected: {s} {s}", .{ d.code.name(), d.message() });
            _ = haus.decoding.encode(arena, def, v, .{ .diagnostic = &d, .codecs = cs, .reveal_secrets = true }) catch return std.fmt.allocPrint(arena, "not encoded: {s}", .{d.message()});
            if (errs.items.len != 0) return "the check-only mode rejects it";
            continue;
        }
        if (decoded) |_| return "accepted" else |_| {}
        const code: haus.Code, const path: []const u8, const want_type: []const u8 = if (built_in_time) .{ .@"invalid-time", "$[0]", "" } else .{ .@"rule-rejected", "$", type_id };
        if (d.code != code or !std.mem.eql(u8, d.path(), path) or !std.mem.eql(u8, d.typeId(), want_type)) {
            return std.fmt.allocPrint(arena, "{s} at {s} (type {s}), want {s} at {s}", .{ d.code.name(), d.path(), d.typeId(), code.name(), path });
        }
        if (errs.items.len != 1 or errs.items[0].code != code or !std.mem.eql(u8, errs.items[0].path, path)) return "the check-only mode disagrees";
    }
    return "";
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.gpa;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var buf: [4096]u8 = undefined;
    var stdout_writer: std.Io.File.Writer = .initStreaming(.stdout(), io, &buf);
    var out: Out = .{ .w = &stdout_writer.interface };
    const cwd = std.Io.Dir.cwd();
    const official = haus.official;
    const ext = build_options.extensions_dir;
    const spec = build_options.spec_dir;

    // The built-in texts are the live files, byte for byte.
    const copies = [_]Copy{
        .{ .text = official.money.manifest, .live = &.{ ext, "money", "package.haus" } },
        .{ .text = official.money.schema, .live = &.{ ext, "money", "schema.haus" } },
        .{ .text = official.geo.manifest, .live = &.{ ext, "geo", "package.haus" } },
        .{ .text = official.geo.schema, .live = &.{ ext, "geo", "schema.haus" } },
        .{ .text = official.net.manifest, .live = &.{ ext, "net", "package.haus" } },
        .{ .text = official.net.schema, .live = &.{ ext, "net", "schema.haus" } },
        .{ .text = official.std_time.schema, .live = &.{ spec, "std", "time.schema.haus" } },
        .{ .text = official.std_uuid.schema, .live = &.{ spec, "std", "uuid.schema.haus" } },
    };
    for (copies) |c| {
        const path = try std.fs.path.join(arena, c.live);
        const live = try cwd.readFileAlloc(io, path, arena, .unlimited);
        if (!std.mem.eql(u8, live, c.text)) try out.fail("the built-in copy of {s} differs from it", .{path});
    }

    // Each standard module defines the types it lists.
    for (official.std_modules) |m| {
        const s = try haus.schema.load(arena, m.schema, .{ .module = try std.fmt.allocPrint(arena, "std/{s}", .{m.name}) });
        var names: std.ArrayList([]const u8) = .empty;
        for (s.defs) |d| try names.append(arena, d.name);
        const same = names.items.len == m.types.len and for (names.items, m.types) |a, b| {
            if (!std.mem.eql(u8, a, b)) break false;
        } else true;
        if (!same) try out.fail("std/{s} defines other types than StdModule.types lists", .{m.name});
    }

    // The load cost of spec/rules.md §7.8, against its worked example: the
    // candidate ipv6.rules of the rules suite.
    {
        const path = try std.fs.path.join(arena, &.{ spec, "..", "test-suite", "rules", "candidates", "ipv6.rules" });
        const text = try cwd.readFileAlloc(io, path, arena, .unlimited);
        var d: haus.Diagnostic = .{};
        const s = haus.schema.load(arena, text, .{ .diagnostic = &d }) catch return out.fail("ipv6.rules doesn't load: {f}", .{d});
        if (s.load_cost != 2_549_650) try out.fail("ipv6.rules costs {d}, the spec says 2,549,650", .{s.load_cost});
        try out.w.print("ipv6.rules: load cost {d}\n", .{s.load_cost});
    }

    // The rules' examples, as an application meets the values.
    const modules = [_]Module{
        .{ .schema = official.money.schema, .id = "@haus-fmt/money@1" },
        .{ .schema = official.geo.schema, .id = "@haus-fmt/geo@1" },
        .{ .schema = official.net.schema, .id = "@haus-fmt/net@1" },
        .{ .schema = official.std_time.schema, .id = "std/time", .std_name = "time" },
        .{ .schema = official.std_uuid.schema, .id = "std/uuid", .std_name = "uuid" },
    };
    for (modules) |m| {
        const s = try haus.schema.load(arena, m.schema, .{ .module = m.id });
        // A standard module's types as a schema that imports them names
        // them (`type OfDate = Date`): std/time's are built in.
        var importer: ?*haus.schema.Schema = null;
        if (m.std_name) |name| {
            var text: std.ArrayList(u8) = .empty;
            try text.print(arena, "import std/{s} (", .{name});
            for (s.defs, 0..) |d, i| try text.print(arena, "{s}{s}", .{ if (i > 0) ", " else "", d.name });
            try text.appendSlice(arena, ")\n");
            for (s.defs) |d| try text.print(arena, "type Of{s} = {s}\n", .{ d.name, d.name });
            importer = try haus.schema.load(arena, text.items, .{});
        }
        var passed: usize = 0;
        var total: usize = 0;
        for (s.defs) |d| {
            const rule = d.lang_syntax orelse continue;
            const def = if (importer) |imp| imp.get(try std.fmt.allocPrint(arena, "Of{s}", .{d.name})).? else d;
            for (rule.examples) |ex| {
                total += 1;
                const why = try exampleFails(gpa, arena, def, d.id, std.mem.eql(u8, m.id, "std/time"), ex);
                if (why.len == 0) {
                    passed += 1;
                } else try out.fail("{s} {s}: {s} {s}: {s}", .{ m.id, d.name, if (ex.ok) "ok" else "bad", try haus.stringify(arena, ex.value, .{ .layout = .compact }), why });
            }
        }
        try out.w.print("{s}: {d} examples passed, {d} failed\n", .{ m.id, passed, total - passed });
    }
    try out.w.flush();
    if (out.failures > 0) std.process.exit(1);
}
