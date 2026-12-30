//! The memory that values and schemas hold: the bytes that the library
//! allocated and hasn't freed when it returns. The input text isn't counted,
//! the copy of it that a value keeps is. The shapes are those of
//! fuzz/src/plain/worst-cells.ts. Run by `zig build test`.
//!
//! The limits are at most twice what was measured. To measure again, run
//! this program: it prints what each cell holds. It runs deep_payload.zig too.

const std = @import("std");
const haus = @import("haus");
const Allocator = std.mem.Allocator;

const characters = 1_000_000;

/// The most bytes for each character of a text, parsed and decoded, or for
/// each point of load cost (spec §14). An arena takes up to 1.5 times all it
/// had at once, so a value can hold over twice what its parts need.
const limits = .{
    .ints = .{ 60, 220 },
    .any = .{ 60, 220 },
    .records = .{ 60, 110 },
    .absent = .{ 45, 160 },
    .variants = .{ 60, 220 },
    .strings = .{ 35, 120 },
    .string = .{ 3, 3 },
    .secrets = .{ 60, 480 },
    .operations = .{ 60, 120 },
    .@"load-spreads" = 3,
    .@"load-instances" = 0.6,
    .@"load-ranges" = 0.5,
    .@"load-calls" = 1,
};

/// Counts the bytes in use, and the most there were.
const Counter = struct {
    child: Allocator,
    in_use: usize = 0,
    peak: usize = 0,

    fn allocator(c: *Counter) Allocator {
        return .{ .ptr = c, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn change(c: *Counter, old: usize, new: usize) void {
        c.in_use = c.in_use - old + new;
        c.peak = @max(c.peak, c.in_use);
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ra: usize) ?[*]u8 {
        const c: *Counter = @ptrCast(@alignCast(ctx));
        const p = c.child.rawAlloc(len, alignment, ra) orelse return null;
        c.change(0, len);
        return p;
    }

    fn resize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, ra: usize) bool {
        const c: *Counter = @ptrCast(@alignCast(ctx));
        if (!c.child.rawResize(memory, alignment, len, ra)) return false;
        c.change(memory.len, len);
        return true;
    }

    fn remap(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, ra: usize) ?[*]u8 {
        const c: *Counter = @ptrCast(@alignCast(ctx));
        const p = c.child.rawRemap(memory, alignment, len, ra) orelse return null;
        c.change(memory.len, len);
        return p;
    }

    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ra: usize) void {
        const c: *Counter = @ptrCast(@alignCast(ctx));
        c.child.rawFree(memory, alignment, ra);
        c.change(memory.len, 0);
    }
};

const Run = struct {
    gpa: Allocator,
    /// For the schemas and texts.
    arena: Allocator,
    out: *std.Io.Writer,
    failures: usize = 0,

    fn check(r: *Run, what: []const u8, counter: Counter, size: usize, most: f64) !void {
        const each = perUnit(counter.in_use, size);
        const over = each > most;
        r.failures += @intFromBool(over);
        try r.out.print("{s}{s}: {d:.4} bytes, at most {d}; at its peak {d:.4}\n", .{ if (over) "FAIL " else "", what, each, most, perUnit(counter.peak, size) });
    }

    fn perUnit(bytes: usize, size: usize) f64 {
        return @as(f64, @floatFromInt(bytes)) / @as(f64, @floatFromInt(size));
    }

    /// An array of `piece`s, parsed, and decoded with the schema's `Root`.
    fn data(r: *Run, comptime name: []const u8, schema: []const u8, piece: []const u8) !void {
        var text: std.ArrayList(u8) = .empty;
        try text.append(r.arena, '[');
        for (0..(characters - 2) / (piece.len + 1)) |_| {
            try text.appendSlice(r.arena, piece);
            try text.append(r.arena, ',');
        }
        try text.append(r.arena, ']');
        const s = try haus.schema.load(r.gpa, schema, .{});
        defer s.deinit();
        const most = @field(limits, name);

        var parsed: Counter = .{ .child = r.gpa };
        const value = try haus.parse(parsed.allocator(), text.items, .{});
        defer value.deinit();
        try r.check(name ++ " parsed", parsed, text.items.len, most[0]);

        // The decoded value and the parsed one, parts of which it keeps.
        var decoded: Counter = .{ .child = r.gpa };
        var arena: std.heap.ArenaAllocator = .init(decoded.allocator());
        defer arena.deinit();
        _ = try haus.decoding.decodeText(decoded.allocator(), arena.allocator(), s.get("Root").?, text.items, .{});
        try r.check(name ++ " decoded", decoded, text.items.len, most[1]);
    }

    /// A schema at about a quarter of the load budget, which costs `cost`
    /// (as its compile report says).
    fn load(r: *Run, comptime name: []const u8, cost: usize, schema: []const u8) !void {
        var counter: Counter = .{ .child = r.gpa };
        const s = try haus.schema.load(counter.allocator(), schema, .{});
        defer s.deinit();
        try r.check(name, counter, cost, @field(limits, name));
    }
};

/// Text built in pieces.
const Text = struct {
    w: std.Io.Writer.Allocating,

    fn init(arena: Allocator) Text {
        return .{ .w = .init(arena) };
    }

    fn add(t: *Text, comptime fmt: []const u8, args: anytype) !void {
        try t.w.writer.print(fmt, args);
    }
};

fn absent(arena: Allocator) ![]const u8 {
    var t: Text = .init(arena);
    try t.add("type Root = Array {{ ", .{});
    for (0..1000) |i| try t.add("f{d}?: Int, ", .{i});
    try t.add("}}\n", .{});
    return t.w.written();
}

fn operations(arena: Allocator) ![]const u8 {
    var t: Text = .init(arena);
    try t.add("type T = closed < T Int32 >\n  by \"worst\"\n  where T(a): a < 1000", .{});
    for (1..48) |i| try t.add(", a + {d} < 1000", .{i});
    try t.add("\n  ok T(1)\n  bad T(2000)\ntype Root = Array T\n", .{});
    return t.w.written();
}

fn spreads(arena: Allocator) ![]const u8 {
    var t: Text = .init(arena);
    try t.add("type R0 = {{ f0: Int }}\n", .{});
    for (1..510) |i| try t.add("type R{d} = {{ ...R{d}, f{d}: Int }}\n", .{ i, i - 1, i });
    try t.add("type Root = R509\n", .{});
    return t.w.written();
}

fn instances(arena: Allocator) ![]const u8 {
    var t: Text = .init(arena);
    try t.add("type G a = {{ ", .{});
    for (0..1000) |i| try t.add("f{d}: a, ", .{i});
    try t.add("}}\n", .{});
    for (0..62) |i| try t.add("type A{d} = {{ x{d}: Int }}\ntype U{d} = G A{d}\n", .{ i, i, i, i });
    try t.add("type Root = {{ ", .{});
    for (0..62) |i| try t.add("u{d}: U{d}, ", .{ i, i });
    try t.add("}}\n", .{});
    return t.w.written();
}

fn ranges(arena: Allocator) ![]const u8 {
    var t: Text = .init(arena);
    try t.add("chars c = \"\u{4e00}\"", .{});
    for (1..9000) |i| try t.add(" | \"{u}\"", .{@as(u21, @intCast(0x4e00 + 2 * i))});
    for (0..14) |k| {
        try t.add("\npattern p{d} =", .{k});
        for (0..30) |i| try t.add(" \"{u}\"..\"{u}\"", .{ @as(u21, @intCast(0x3000 + i)), @as(u21, @intCast(0x9fff0 + i)) });
        try t.add(" c", .{});
    }
    try t.add("\ntype Root = Int\n", .{});
    return t.w.written();
}

fn calls(arena: Allocator) ![]const u8 {
    var t: Text = .init(arena);
    try t.add("fn f(x) = x", .{});
    for (0..50) |_| try t.add(" + 1", .{});
    try t.add("\nfn pick(a, b) = a\ntype Root = closed < T String >\n  by \"worst\"\n  where T(s): pick(len(s), f(0)", .{});
    for (1..1000) |i| try t.add(" + f({d})", .{i});
    try t.add(") < 9\n  ok T(\"a\")\n  bad T(\"aaaaaaaaaaaaaaaaaaaa\")\n", .{});
    return t.w.written();
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    var buf: [4096]u8 = undefined;
    var stdout: std.Io.File.Writer = .initStreaming(.stdout(), init.io, &buf);
    var run: Run = .{ .gpa = std.heap.smp_allocator, .arena = arena, .out = &stdout.interface };

    try run.data("ints", "type Root = Array Int\n", "1");
    try run.data("any", "type Root = Array Any\n", "1");
    try run.data("records", "type Root = Array { a: Int }\n", "{a:1}");
    try run.data("absent", try absent(arena), "{}");
    try run.data("variants", "type Root = Array < A | B >\n", "A");
    try run.data("strings", "type Root = Array String\n", "\"a\"");
    try run.data("string", "type Root = Array String\n", "\"" ++ @as([characters - 5]u8, @splat('a')) ++ "\"");
    try run.data("secrets", "type S = Secret (Secret (Secret (Secret Int)))\ntype Root = Array S\n", "1");
    try run.data("operations", try operations(arena), "T(1)");
    try run.load("load-spreads", 4_202_432, try spreads(arena));
    try run.load("load-instances", 4_047_936, try instances(arena));
    try run.load("load-ranges", 4_234_842, try ranges(arena));
    try run.load("load-calls", 3_328_256, try calls(arena));

    // Not about memory: the time of deep values.
    run.failures += try @import("deep_payload.zig").run(run.gpa, init.io, run.out);

    try stdout.interface.flush();
    if (run.failures > 0) std.process.exit(1);
}
