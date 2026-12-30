//! The limits mode of the Zig fuzz runner (fuzz/README.md, "Limits"), `--limits
//! FILE`: a case a line, `DEPTH NUMBERLENGTH EXPONENT TEXTLENGTH KIND HEX`,
//! each with limits of its own (spec §7). KIND says what is done with the
//! bytes: `parse` (one value), `stream` (in pieces), `json-read` and
//! `json-lines` (self-describing JSON), `json-import`, or `write`: parsed
//! with the default limits, then encoded as an `Any` with the case's. It
//! prints `ok` and the canonical forms, a comma between two, or `err PLACE
//! CODE REASON`, PLACE being LINE:COLUMN for haus text, else the path, and
//! after it `:LINE:COLUMN` where the error has one.

const std = @import("std");
const haus = @import("haus");
const fuzz_schema = @import("fuzz_schema.zig");
const Value = haus.Value;
const Allocator = std.mem.Allocator;

const Kind = enum { parse, stream, @"json-read", @"json-import", @"json-lines", write };

const sizes = [_]usize{ 1, 2, 3, 5, 8, 13, 64 };

/// Piece `k` of case `i`, as in the stream mode; of 64 KiB in a long text.
fn pieceSize(len: usize, i: usize, k: usize) usize {
    return if (len > 1 << 20) 1 << 16 else sizes[(i + k) % sizes.len];
}

fn values(arena: Allocator, gpa: Allocator, kind: Kind, bytes: []const u8, i: usize, limits: haus.Limits, anything: *const haus.schema.Def, d: *haus.Diagnostic) ![]const Value {
    switch (kind) {
        .parse => return arena.dupe(Value, &.{(try haus.parse(arena, bytes, .{ .limits = limits, .diagnostic = d })).value}),
        .stream => {
            var r = try haus.StreamReader.init(gpa, .{ .limits = limits, .diagnostic = d });
            defer r.deinit();
            var out: std.ArrayList(Value) = .empty;
            var at: usize = 0;
            var k: usize = 0;
            while (at < bytes.len) : (k += 1) {
                const end = @min(bytes.len, at + pieceSize(bytes.len, i, k));
                try out.appendSlice(arena, try r.push(arena, bytes[at..end]));
                at = end;
            }
            if (try r.end(arena)) |last| try out.append(arena, last);
            return out.items;
        },
        .@"json-read" => return arena.dupe(Value, &.{try haus.json.fromHausJson(arena, gpa, bytes, .{ .limits = limits, .diagnostic = d })}),
        .@"json-import" => return arena.dupe(Value, &.{try haus.json.importJson(arena, gpa, bytes, .{ .limits = limits, .diagnostic = d })}),
        .@"json-lines" => return haus.json.fromHausJsonLines(arena, gpa, bytes, .{ .limits = limits, .diagnostic = d }),
        .write => {
            const parsed = try haus.parse(arena, bytes, .{ .diagnostic = d });
            return arena.dupe(Value, &.{try haus.decoding.encode(arena, anything, .{ .any = parsed.value }, .{ .limits = limits, .diagnostic = d })});
        },
    }
}

fn case(arena: Allocator, gpa: Allocator, out: *std.Io.Writer, line: []const u8, i: usize, anything: *const haus.schema.Def) !void {
    var parts = std.mem.splitScalar(u8, line, ' ');
    const limits: haus.Limits = .{
        .max_depth = try std.fmt.parseInt(u32, parts.next().?, 10),
        .max_number_length = try std.fmt.parseInt(u32, parts.next().?, 10),
        .max_exponent = try std.fmt.parseInt(u32, parts.next().?, 10),
        .max_text_length = try std.fmt.parseInt(u64, parts.next().?, 10),
    };
    const kind = std.meta.stringToEnum(Kind, parts.next().?) orelse return error.UnknownKind;
    const bytes = try fuzz_schema.hexDecode(arena, parts.next().?);
    var d: haus.Diagnostic = .{};
    const vals = values(arena, gpa, kind, bytes, i, limits, anything, &d) catch |e| switch (e) {
        error.Haus => {
            if (kind == .parse or kind == .stream) {
                try out.print("err {d}:{d}", .{ d.line, d.column });
            } else {
                try out.print("err {s}", .{if (d.path().len == 0) "$" else d.path()});
                if (d.line > 0) try out.print(":{d}:{d}", .{ d.line, d.column });
            }
            try out.print(" {s} ", .{d.code.name()});
            for (d.message()) |c| try out.writeByte(if (c == '\n' or c == '\r') ' ' else c);
            return out.writeByte('\n');
        },
        else => return e,
    };
    try out.writeAll("ok ");
    // What was read with larger limits is written with them.
    const unlimited: haus.Limits = .{ .max_text_length = std.math.maxInt(u32) };
    for (vals, 0..) |val, k| {
        if (k > 0) try out.writeByte(',');
        try out.writeAll(try haus.canonical(arena, val, .{ .limits = unlimited }));
    }
    try out.writeByte('\n');
}

pub fn run(io: std.Io, gpa: Allocator, path: []const u8) !void {
    const data = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .unlimited);
    defer gpa.free(data);
    const schema = try haus.schema.load(gpa, "type A = Any", .{});
    defer schema.deinit();
    const anything = schema.get("A").?;
    var buf: [1 << 16]u8 = undefined;
    var stdout: std.Io.File.Writer = .initStreaming(.stdout(), io, &buf);
    const out = &stdout.interface;
    var lines = std.mem.splitScalar(u8, data, '\n');
    var i: usize = 0;
    while (lines.next()) |line| : (i += 1) {
        if (line.len == 0) continue;
        var arena_state = std.heap.ArenaAllocator.init(gpa);
        defer arena_state.deinit();
        try case(arena_state.allocator(), gpa, out, line, i, anything);
    }
    try out.flush();
}
