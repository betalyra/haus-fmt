//! The compile report of a loaded schema (spec §14, test-suite/rules/formats.md, Appendix B):
//! what it costs, in a form that every implementation prints alike. A
//! testing interface, not a feature of the language.

const std = @import("std");
const Allocator = std.mem.Allocator;
const schema = @import("schema.zig");
const check = @import("rulelang/check.zig");

/// Writes the report of `schemas`, the files of one schema, to `w`.
pub fn write(gpa: Allocator, w: *std.Io.Writer, schemas: []const *const schema.Schema) (Allocator.Error || std.Io.Writer.Error)!void {
    var state = std.heap.ArenaAllocator.init(gpa);
    defer state.deinit();
    const a = state.allocator();
    var lines: std.ArrayList([]const u8) = .empty;
    const cost = schemas[0].build.cost;
    try lines.append(a, try std.fmt.allocPrint(a, "cost {d} {d} {d}", .{ cost.total(), cost.entries, cost.pairs }));
    for (schemas) |s| {
        for (s.pattern_uses.items) |u| try use(a, &lines, try schema.typeId(a, s.module, u.name.text), 0, u.cost);
        for (s.defs) |d| {
            const rule = d.rule_cost;
            try lines.append(a, try std.fmt.allocPrint(a, "type {s} {d} {d}", .{ d.id, d.entries, if (rule) |r| r.operations else 0 }));
            const r = rule orelse continue;
            for (r.uses, 0..) |u, k| try use(a, &lines, d.id, k, u);
            if (r.tag_steps) |n| try lines.append(a, try std.fmt.allocPrint(a, "argument {s} - - {d}", .{ d.id, n }));
            for (r.clauses) |*c| try arguments(a, &lines, d.id, c);
        }
    }
    std.mem.sort([]const u8, lines.items, {}, struct {
        fn less(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.order(u8, x, y) == .lt;
        }
    }.less);
    for (lines.items) |line| try w.print("{s}\n", .{line});
}

const Lines = std.ArrayList([]const u8);

fn use(a: Allocator, lines: *Lines, id: []const u8, k: usize, u: check.UseCost) Allocator.Error!void {
    try lines.append(a, try std.fmt.allocPrint(a, "use {s} {d} {d} {d} {d} {d}", .{ id, k, u.nodes, u.positions, u.runs, u.width }));
}

/// The arguments a clause takes steps on, with their paths.
fn arguments(a: Allocator, lines: *Lines, id: []const u8, c: *const check.ClauseCost) Allocator.Error!void {
    const paths = try a.alloc([]const u8, c.nodes.len);
    paths[c.nodes.len - 1] = "$";
    var i = c.nodes.len;
    while (i > 0) {
        i -= 1;
        const node = &c.nodes[i];
        for (node.subs, node.steps, node.total, 0..) |sub, own, total, k| switch (sub) {
            .skip => {},
            .nested => |n| paths[n] = try std.fmt.allocPrint(a, "{s}[{d}]", .{ paths[i], k }),
            .name => if (own > 0) try lines.append(a, try std.fmt.allocPrint(a, "argument {s} {s} {s}[{d}] {d}", .{ id, c.tag.text, paths[i], k, total })),
        };
    }
}
