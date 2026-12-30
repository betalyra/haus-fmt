//! The batch runner of the rule language (test-suite/rules/formats.md, Appendix A):
//!
//!   haus-rule-runner DIR N
//!
//! For each k in 0 … N−1, reads DIR/k.rules (a schema file with rules) and
//! DIR/k.cases (lines `TYPE HEX`, `@TYPE HEX` and `=TYPE HEX`), and prints
//! `k load ok` or `k load err CODE`, then a line per case: `k i ok`,
//! `k i no HEX`, `k i at PATH HEX` or `k i err CODE`. Run by
//! `node test-suite/rules/check.ts -- zig-out/bin/haus-rule-runner`.
//!
//!   haus-rule-runner --report FILE…
//!
//! prints `== FILE` and the compile report (Appendix B) of each schema.

const std = @import("std");
const haus = @import("haus");
const rulelang = haus.rulelang;
const Allocator = std.mem.Allocator;

const not_a_type = "not a type of these rules";

fn hex(out: *std.Io.Writer, bytes: []const u8) !void {
    for (bytes) |b| try out.print("{x:0>2}", .{b});
}

fn messageHex(out: *std.Io.Writer, m: rulelang.Message) !void {
    var buf: [64]u8 = undefined;
    const text = switch (m) {
        .text => |t| t,
        .longer => |n| try std.fmt.bufPrint(&buf, "longer than {d} characters", .{n}),
    };
    try hex(out, text);
}

/// The value of hex digits `0`–`9`, `a`–`f`, or null.
fn unhex(arena: Allocator, digits: []const u8) !?[]u8 {
    if (digits.len % 2 != 0) return null;
    const out = try arena.alloc(u8, digits.len / 2);
    for (out, 0..) |*b, i| {
        const hi = digit(digits[2 * i]) orelse return null;
        const lo = digit(digits[2 * i + 1]) orelse return null;
        b.* = hi * 16 + lo;
    }
    return out;
}

fn digit(c: u8) ?u8 {
    return switch (c) {
        '0'...'9' => c - '0',
        'a'...'f' => c - 'a' + 10,
        else => null,
    };
}

/// A load error's code; the mistakes of comments, whitespace and strings
/// are `schema-syntax` here (Appendix A allows it).
fn loadCode(code: haus.Code) haus.Code {
    if (code != .@"number-too-long" and rulelang.syntax.isLexicalCode(code)) return .@"schema-syntax";
    return code;
}

fn runBatch(gpa: Allocator, out: *std.Io.Writer, k: usize, rules: []const u8, cases: []const u8) !void {
    var d: haus.Diagnostic = .{};
    const s = haus.schema.load(gpa, rules, .{ .diagnostic = &d, .rule_runner = true }) catch |e| switch (e) {
        error.Haus => {
            try out.print("{d:0>5} load err {s}\n", .{ k, @tagName(loadCode(d.code)) });
            return;
        },
        else => return e,
    };
    defer s.deinit();
    try out.print("{d:0>5} load ok\n", .{k});
    var i: usize = 0;
    var lines = std.mem.splitScalar(u8, cases, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (std.mem.trim(u8, line, " \t\r\n").len == 0) continue;
        var arena_state = std.heap.ArenaAllocator.init(gpa);
        defer arena_state.deinit();
        try out.print("{d:0>5} {d} ", .{ k, i });
        try runLine(gpa, arena_state.allocator(), out, s, line);
        try out.writeByte('\n');
        i += 1;
    }
}

fn runLine(gpa: Allocator, arena: Allocator, out: *std.Io.Writer, s: *const haus.schema.Schema, line: []const u8) !void {
    var fields = std.mem.splitScalar(u8, line, ' ');
    const first = fields.next().?;
    const digits = fields.next() orelse "";
    const Mode = enum { string, tag, whole };
    const mode: Mode = if (std.mem.startsWith(u8, first, "@")) .tag else if (std.mem.startsWith(u8, first, "=")) .whole else .string;
    const name = if (mode == .string) first else first[1..];
    const bytes = try unhex(arena, digits) orelse return out.writeAll("err bad-hex");
    if (!std.unicode.utf8ValidateSlice(bytes)) return out.writeAll("err invalid-utf8");
    const def = s.get(name) orelse {
        try out.writeAll("no ");
        return hex(out, not_a_type);
    };
    switch (mode) {
        .string => {
            const rule = def.lang_rule orelse return out.writeAll("ok");
            // The value `TYPE(s)`: the tag clause, which rejects a payload,
            // then the clause of the case TYPE.
            const tag = try rulelang.eval.checkTag(rule, gpa, name, true);
            if (tag == .rejected) return verdict(out, tag);
            const k = def.body.kind.variant.shape.find(name) orelse return out.writeAll("ok");
            const case = rule.cases[k] orelse return out.writeAll("ok");
            const binders = try arena.alloc(rulelang.RVal, case.binders.len);
            for (case.binders, binders) |slot, *b| {
                // Only a String argument of the case TYPE (Appendix A, "Scope").
                if (slot.from != 0 or slot.arg != 0 or slot.kind != .text) return out.writeAll("ok");
                b.* = .{ .text = bytes };
            }
            return verdict(out, try rulelang.eval.checkCase(case, rule.file, gpa, binders));
        },
        .tag => {
            const rule = def.lang_rule orelse return out.writeAll("ok");
            return verdict(out, try rulelang.eval.checkTag(rule, gpa, bytes, false));
        },
        .whole => {
            // A file that breaks core §14 can't be decoded with.
            if (s.deferred) |code| return out.print("err {s}", .{@tagName(code)});
            // A shape that reaches an imported type: the runner resolves
            // no import (these lines are not defined for it).
            if (def.unknown) return out.writeAll("err unknown-type");
            var d: haus.Diagnostic = .{};
            _ = haus.decoding.decodeText(gpa, arena, def, bytes, .{ .diagnostic = &d }) catch |e| switch (e) {
                error.Haus => {
                    if (d.code != .@"rule-rejected") return out.print("err {s}", .{@tagName(d.code)});
                    if (std.mem.eql(u8, d.typeId(), def.id) and std.mem.eql(u8, d.path(), "$")) {
                        try out.writeAll("no ");
                    } else try out.print("at {s} ", .{d.path()});
                    return hex(out, d.message());
                },
                else => return e,
            };
            return out.writeAll("ok");
        },
    }
}

fn verdict(out: *std.Io.Writer, v: rulelang.Verdict) !void {
    switch (v) {
        .ok => try out.writeAll("ok"),
        .rejected => |m| {
            try out.writeAll("no ");
            try messageHex(out, m);
        },
    }
}

fn reports(io: std.Io, gpa: Allocator, list: []const [:0]const u8) !void {
    var buf: [1 << 16]u8 = undefined;
    var stdout: std.Io.File.Writer = .initStreaming(.stdout(), io, &buf);
    const out = &stdout.interface;
    for (list) |path| {
        const text = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .unlimited);
        defer gpa.free(text);
        try out.print("== {s}\n", .{path});
        var d: haus.Diagnostic = .{};
        const s = haus.schema.load(gpa, text, .{ .diagnostic = &d }) catch |e| switch (e) {
            error.Haus => {
                try out.print("error {s}\n", .{d.code.name()});
                std.debug.print("{s}: {f}\n", .{ path, d });
                continue;
            },
            else => return e,
        };
        defer s.deinit();
        try haus.report.write(gpa, out, &.{s});
    }
    try out.flush();
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len > 1 and std.mem.eql(u8, args[1], "--report")) return reports(io, gpa, args[2..]);
    if (args.len != 3) {
        std.debug.print("usage: haus-rule-runner DIR N\n", .{});
        std.process.exit(2);
    }
    const n = try std.fmt.parseInt(usize, args[2], 10);
    var buf: [1 << 16]u8 = undefined;
    var stdout: std.Io.File.Writer = .initStreaming(.stdout(), io, &buf);
    const out = &stdout.interface;
    var dir = std.Io.Dir.cwd().openDir(io, args[1], .{}) catch {
        try out.flush();
        std.process.exit(1);
    };
    defer dir.close(io);
    for (0..n) |k| {
        var arena_state = std.heap.ArenaAllocator.init(gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        var name: [32]u8 = undefined;
        const rules = dir.readFileAlloc(io, try std.fmt.bufPrint(&name, "{d:0>5}.rules", .{k}), arena, .unlimited) catch {
            try out.flush();
            std.process.exit(1);
        };
        const cases = dir.readFileAlloc(io, try std.fmt.bufPrint(&name, "{d:0>5}.cases", .{k}), arena, .unlimited) catch {
            try out.flush();
            std.process.exit(1);
        };
        try runBatch(gpa, out, k, rules, cases);
    }
    try out.flush();
}
