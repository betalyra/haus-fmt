//! Checking the types of a schema file and compiling them (spec §14, "The
//! compiled schema and its cost"): names resolved, recursion and spreads
//! checked, the members copied by spreads, and the graph of type nodes with
//! the instances of generic types.
//!
//! What it builds is counted in the load cost first (`Build.charge`), and
//! each step takes time linear in the text and that cost. Type expressions
//! nest at most 128 levels, so passes over one expression recurse; nothing
//! recurses from a definition to another.

const std = @import("std");
const Allocator = std.mem.Allocator;
const errors = @import("errors.zig");
const Error = errors.Error;
const Diagnostic = errors.Diagnostic;
const schema = @import("schema.zig");
const Build = schema.Build;
const Schema = schema.Schema;
const Def = schema.Def;
const Expr = schema.Expr;
const Name = schema.Name;
const Ref = schema.Ref;
const Type = schema.Type;
const Payload = schema.Payload;
const RecordExpr = schema.RecordExpr;
const VariantExpr = schema.VariantExpr;
const Names = @import("names.zig").Names;

/// Where a definition's type leads when its outermost names, and the
/// `Secret`s around them, are unfolded (spec §9 item 9).
pub const Head = struct {
    state: enum { unvisited, visiting, done } = .unvisited,
    end: union(enum) {
        /// A parameter of the definition.
        param: u32,
        /// A record or variant, and the definition it is written in.
        written: struct { expr: *Expr, def: *Def },
        /// Any other type.
        other,
    } = .other,
    /// Whether a `Secret` stands on the way.
    secret: bool = false,
    /// Whether it is a record, written in place or by name: a case with one
    /// such argument is a record case (spec §15).
    record: bool = false,
    /// In the batch runner, a type that is an error of core §14: read as
    /// `Any` (test-suite/rules/formats.md, Appendix A).
    broken: bool = false,
};

/// What compiling the files of a schema shares.
pub const Compiler = struct {
    gpa: Allocator,
    temp: std.heap.ArenaAllocator,
    /// The next number of a type (the prelude's are those of `Builtin`).
    next: u32 = 64,
    /// The numbers of applications, and of records and variants written as
    /// arguments: by what is applied, and the numbers of the arguments.
    applied: std.HashMapUnmanaged([]const u32, u32, Tuples, 80) = .empty,
    tuples: Tuples = undefined,
    instances: std.AutoHashMapUnmanaged(u32, *Type) = .empty,
    /// Every node and payload made, by `index`.
    units: std.ArrayList(Unit) = .empty,
    /// The definitions compiled and the instances made, for the warnings.
    made: std.ArrayList(Made) = .empty,
    places: u32 = 0,
    /// How many of the units are of files compiled before.
    checked: usize = 0,
    tag_name: *Name,
    args_name: *Name,

    const Unit = union(enum) { none, type: *const Type, payload: *const Payload };
    const Made = struct { def: *Def, node: *const Type };

    /// Seeded with an address, so that a schema can't be written to make
    /// the table slow.
    const Tuples = struct {
        seed: u64,
        pub fn hash(c: Tuples, k: []const u32) u64 {
            return std.hash.Wyhash.hash(c.seed, std.mem.sliceAsBytes(k));
        }
        pub fn eql(_: Tuples, a: []const u32, b: []const u32) bool {
            return std.mem.eql(u32, a, b);
        }
    };

    pub fn init(gpa: Allocator, names: *Names) Allocator.Error!Compiler {
        var c: Compiler = .{ .gpa = gpa, .temp = .init(gpa), .tag_name = try names.intern("_tag"), .args_name = try names.intern("_args") };
        errdefer c.deinit();
        try c.units.append(gpa, .none);
        c.tuples = .{ .seed = @intFromPtr(c.units.items.ptr) };
        return c;
    }

    pub fn deinit(c: *Compiler) void {
        c.applied.deinit(c.gpa);
        c.instances.deinit(c.gpa);
        c.units.deinit(c.gpa);
        c.made.deinit(c.gpa);
        c.temp.deinit();
    }

    fn number(c: *Compiler) u32 {
        c.next += 1;
        return c.next - 1;
    }

    fn tuple(c: *Compiler, key: []const u32) Allocator.Error!u32 {
        const gop = try c.applied.getOrPutContext(c.gpa, key, c.tuples);
        if (!gop.found_existing) {
            errdefer c.applied.removeByPtr(gop.key_ptr);
            gop.key_ptr.* = try c.temp.allocator().dupe(u32, key);
            gop.value_ptr.* = c.number();
        }
        return gop.value_ptr.*;
    }

    fn unit(c: *Compiler, u: Unit) Allocator.Error!u32 {
        try c.units.append(c.gpa, u);
        return @intCast(c.units.items.len - 1);
    }

    // ── types without a value (spec §14) ─────────────────────

    /// Warns about the definitions that have no value and lead back to
    /// themselves, once each: a least fixed point over the nodes, then,
    /// if any has none, the cycles of the graph.
    pub fn uninhabited(c: *Compiler, b: *Build) Error!void {
        const n = c.units.items.len;
        try c.stepParts(b);
        var state = std.heap.ArenaAllocator.init(c.gpa);
        defer state.deinit();
        const a = state.allocator();
        // How many of its parts a node still waits for.
        const waits = try a.alloc(u32, n);
        // The nodes that wait for each: `next[e]` is the edge after `e`.
        const first = try a.alloc(u32, n);
        @memset(first, 0);
        var from: std.ArrayList(u32) = .empty;
        var next: std.ArrayList(u32) = .empty;
        try from.append(a, 0);
        try next.append(a, 0);
        var ready: std.ArrayList(u32) = .empty;
        for (c.units.items, waits, 0..) |u, *w, i| {
            w.* = 0;
            var part = Parts.of(u);
            var any = false;
            if (!part.has_value) while (part.next()) |p| {
                if (!p.needed) continue;
                any = true;
                w.* = if (part.one) 1 else w.* + 1;
                try from.append(a, @intCast(i));
                try next.append(a, first[p.index]);
                first[p.index] = @intCast(from.items.len - 1);
            };
            if (part.has_value or (!any and !part.one)) {
                w.* = 0;
                try ready.append(a, @intCast(i));
            } else if (!any) w.* = 1;
        }
        const done = try a.alloc(bool, n);
        @memset(done, false);
        for (ready.items) |i| done[i] = true;
        while (ready.pop()) |i| {
            var e = first[i];
            while (e != 0) : (e = next.items[e]) {
                const p = from.items[e];
                if (done[p]) continue;
                waits[p] -= 1;
                if (waits[p] == 0) {
                    done[p] = true;
                    try ready.append(a, p);
                }
            }
        }
        const empty = for (c.made.items) |m| {
            if (!done[m.node.index]) break true;
        } else false;
        if (!empty) return;
        try c.stepParts(b);
        const cyclic = try c.cycles(a);
        var warned: std.AutoHashMapUnmanaged(*Def, void) = .empty;
        for (c.made.items) |m| {
            if (done[m.node.index] or !cyclic[m.node.index] or m.def.isStd()) continue;
            if ((try warned.fetchPut(a, m.def, {})) != null) continue;
            try m.def.schema.reader.warnings.add(c.gpa, .@"uninhabited-type", m.def.at);
        }
    }

    /// Marks the variants that hold a `Secret` at any depth (spec §15,
    /// "Secrets"): a value found where one is expected may be the secret.
    pub fn secrets(c: *Compiler, b: *Build) Error!void {
        const n = c.units.items.len;
        const any = for (c.units.items) |u| {
            if (isSecret(u)) break true;
        } else false;
        if (!any) return;
        try c.stepParts(b);
        var state = std.heap.ArenaAllocator.init(c.gpa);
        defer state.deinit();
        const a = state.allocator();
        // Who refers to each node: `next[e]` is the edge after `e`.
        const first = try a.alloc(u32, n);
        @memset(first, 0);
        const Edge = struct { from: u32, next: u32 };
        var edges: std.ArrayList(Edge) = .empty;
        try edges.append(a, undefined);
        const holds = try a.alloc(bool, n);
        var work: std.ArrayList(u32) = .empty;
        for (c.units.items, holds, 0..) |u, *h, i| {
            h.* = isSecret(u);
            if (h.*) try work.append(a, @intCast(i));
            var parts = Parts.of(u);
            while (parts.next()) |p| {
                try edges.append(a, .{ .from = @intCast(i), .next = first[p.index] });
                first[p.index] = @intCast(edges.items.len - 1);
            }
        }
        while (work.pop()) |i| {
            const u = c.units.items[i];
            if (u == .type and u.type.kind == .variant) @constCast(u.type.kind.variant).holds_secret = true;
            var e = first[i];
            while (e != 0) : (e = edges.items[e].next) {
                const p = edges.items[e].from;
                if (holds[p]) continue;
                holds[p] = true;
                try work.append(a, p);
            }
        }
    }

    /// Counts the steps of a pass over the nodes and their parts, two for
    /// each (once there, and once back).
    fn stepParts(c: *Compiler, b: *Build) Error!void {
        for (c.units.items) |u| {
            const p = Parts.of(u);
            try b.step(b.current.?, 0, 2 * (2 + p.types.len + p.payloads.len));
        }
    }

    fn isSecret(u: Unit) bool {
        return u == .type and u.type.kind == .builtin and u.type.kind.builtin.type == .Secret;
    }

    /// The nodes and payloads a node refers to.
    const Parts = struct {
        types: []const *const Type = &.{},
        payloads: []const *const Payload = &.{},
        fields: []const schema.Field = &.{},
        single: ?*const Type = null,
        i: usize = 0,
        /// It has a value whatever its parts are.
        has_value: bool = false,
        /// One of its parts is enough.
        one: bool = false,

        fn of(u: Unit) Parts {
            switch (u) {
                .none => return .{ .has_value = true },
                .payload => |p| return .{ .types = p.args },
                .type => |t| switch (t.kind) {
                    .builtin => |b| return .{ .single = if (b.type.arity() == 1) b.arg else null, .has_value = b.type != .Secret },
                    .time => return .{ .has_value = true },
                    .record => |r| return .{ .types = r.types, .fields = r.shape.fields },
                    .variant => |x| return .{ .payloads = x.payloads, .has_value = !x.shape.closed, .one = true },
                    .named => |d| return .{ .single = d.body },
                    .link => unreachable,
                },
            }
        }

        fn next(p: *Parts) ?struct { index: u32, needed: bool } {
            defer p.i += 1;
            if (p.single) |t| return if (p.i == 0) .{ .index = t.index, .needed = true } else null;
            if (p.i < p.types.len) return .{ .index = p.types[p.i].index, .needed = p.fields.len == 0 or !p.fields[p.i].optional };
            if (p.i < p.payloads.len) return .{ .index = p.payloads[p.i].index, .needed = true };
            return null;
        }
    };

    /// Which nodes lead back to themselves: Tarjan's strongly connected
    /// components, with a stack of its own.
    fn cycles(c: *Compiler, a: Allocator) Allocator.Error![]const bool {
        const n = c.units.items.len;
        const cyclic = try a.alloc(bool, n);
        @memset(cyclic, false);
        const order = try a.alloc(u32, n);
        @memset(order, 0);
        const low = try a.alloc(u32, n);
        const open = try a.alloc(bool, n);
        @memset(open, false);
        var stack: std.ArrayList(u32) = .empty;
        const Frame = struct { node: u32, parts: Parts };
        var calls: std.ArrayList(Frame) = .empty;
        var counter: u32 = 0;
        for (1..n) |root| {
            if (order[root] != 0) continue;
            var enter: ?u32 = @intCast(root);
            while (true) {
                if (enter) |u| {
                    counter += 1;
                    order[u] = counter;
                    low[u] = counter;
                    try stack.append(a, u);
                    open[u] = true;
                    try calls.append(a, .{ .node = u, .parts = .of(c.units.items[u]) });
                    enter = null;
                }
                const f = &calls.items[calls.items.len - 1];
                const u = f.node;
                if (f.parts.next()) |e| {
                    if (e.index == u) cyclic[u] = true;
                    if (order[e.index] == 0 and e.index != 0) {
                        enter = e.index;
                    } else if (open[e.index]) low[u] = @min(low[u], order[e.index]);
                    continue;
                }
                if (low[u] == order[u]) {
                    const alone = stack.items[stack.items.len - 1] == u;
                    while (true) {
                        const w = stack.pop().?;
                        open[w] = false;
                        if (!alone) cyclic[w] = true;
                        if (w == u) break;
                    }
                }
                _ = calls.pop();
                if (calls.items.len == 0) break;
                const parent = calls.items[calls.items.len - 1].node;
                low[parent] = @min(low[parent], low[u]);
            }
        }
        return cyclic;
    }
};

/// Checks and compiles the types of a file whose imports are compiled.
pub fn file(b: *Build, s: *Schema) Error!void {
    var state = std.heap.ArenaAllocator.init(b.gpa);
    defer state.deinit();
    var c: File = .{ .b = b, .c = &b.compiler.?, .s = s, .arena = b.arena(), .temp = state.allocator() };
    try c.imports();
    try c.definitions();
    for (s.defs) |d| {
        b.enter(.{ .def = d, .name = d.name });
        if (!b.charge(d.entries, 0)) return c.tooLarge(0);
    }
    for (s.defs) |d| try c.resolveDef(d);
    for (s.defs) |d| try c.findHead(d);
    for (try c.spreadOrder()) |d| {
        c.counted = d;
        b.enter(.{ .def = d, .name = d.name, .cost = d.entries * schema.Cost.weight });
        try c.shapes(d.expr);
    }
    try c.checkGrowing();
    if (s.rule_runner) try c.leaveOutBroken();
    try c.compileTypes();
    for (s.defs) |d| try c.memberWarnings(d.expr);
}

const Arg = struct { number: u32, type: *const Type };

const File = struct {
    b: *Build,
    c: *Compiler,
    s: *Schema,
    arena: Allocator,
    /// Freed when the file is compiled.
    temp: Allocator,
    /// The definition whose members are copied, for its count of entries.
    counted: *Def = undefined,
    /// For each parameter of the definition being resolved, the last place
    /// it was found in (`occurring`).
    occurs: []u32 = &.{},
    queue: std.ArrayList(Task) = .empty,
    links: std.ArrayList(*Type) = .empty,
    copies: std.ArrayList(Copy) = .empty,
    /// The instance being compiled is of another file's definition, so its
    /// places aren't in this one.
    foreign: bool = false,

    const Task = struct { node: *Type, def: *Def, args: []const Arg };
    /// A record or variant whose copied members' types are filled in once
    /// every node is made.
    const Copy = struct { order: u32, to: union(enum) { record: struct { expr: *RecordExpr, types: []*const Type }, variant: struct { expr: *VariantExpr, payloads: []*const Payload } } };

    fn fail(f: *File, code: errors.Code, at: usize, comptime fmt: []const u8, args: anytype) Error {
        return f.s.fail(code, at, fmt, args);
    }

    fn tooLarge(f: *File, at: usize) Error {
        return f.b.tooLarge(f.s, if (f.foreign) 0 else at);
    }

    /// Counts `n` steps, before they are taken.
    fn step(f: *File, at: usize, n: usize) Error!void {
        try f.b.step(f.s, if (f.foreign) 0 else at, n);
    }

    fn warn(f: *File, code: errors.Code, at: u32) Error!void {
        try f.s.reader.warnings.add(f.b.gpa, code, at);
    }

    /// The batch runner loads a file whose types don't resolve (test-suite/rules/formats.md,
    /// Appendix A): the error's code is kept for decoding.
    fn deferCode(f: *File, code: errors.Code) void {
        if (f.s.deferred == null) f.s.deferred = code;
    }

    // ── names ────────────────────────────────────────────────

    /// The imports, whose files are loaded (spec §13.3).
    fn imports(f: *File) Error!void {
        const s = f.s;
        inline for (@typeInfo(schema.Builtin).@"enum".field_names) |name| {
            try s.scope.put(f.arena, try f.b.names.intern(name), .{ .builtin = @field(schema.Builtin, name) });
        }
        for (s.reader.imports.items) |imp| {
            var buf: [errors.quote_size]u8 = undefined;
            if (imp.names.len == 0) return f.fail(.@"unknown-import", imp.at, "an import names at least one type", .{});
            const module: ?*const Schema = if (s.rule_runner) null else switch (imp.module) {
                .std => |name| try f.stdModule(name, imp.module_at),
                .package, .file => imp.target orelse return f.fail(.@"import-unavailable", imp.module_at, "can't import {f}: this schema is loaded from text, which can only import the standard modules", .{errors.quotedPath(imp.module.written())}),
            };
            for (imp.names) |n| {
                const ref: Ref = if (module) |m| blk: {
                    const d = m.get(n.name.text) orelse {
                        if (imp.module != .std) return f.fail(.@"unknown-import", n.at, "the module has no type {s}", .{errors.quoteText(&buf, n.name.text)});
                        const types = try std.mem.join(f.temp, ", ", official.stdModule(imp.module.std).?.types);
                        return f.fail(.@"unknown-import", n.at, "std/{s} has no type {s} (it has {s})", .{ imp.module.std, errors.quoteText(&buf, n.name.text), types });
                    };
                    // std/time's types are built in (spec §15), checked
                    // with the rules of the module's schema.
                    if (imp.module != .std or !std.mem.eql(u8, imp.module.std, official.std_time.name)) break :blk .{ .def = d };
                    const t = try f.arena.create(schema.TimeType);
                    t.* = .{ .kind = schema.TimeKind.fromName(d.name.text).?, .def = d };
                    break :blk .{ .time = t };
                } else .unresolved;
                if ((try s.imported.fetchPut(f.arena, n.name, {})) != null) return f.fail(.@"duplicate-import", n.at, "{s} imported twice", .{errors.quoteText(&buf, n.name.text)});
                try s.scope.put(f.arena, n.name, ref);
            }
        }
    }

    const official = @import("official.zig");

    fn stdModule(f: *File, name: []const u8, at: u32) Error!*const Schema {
        for (official.std_modules, f.b.std_loaded) |m, loaded| {
            if (std.mem.eql(u8, m.name, name)) return loaded.?;
        }
        if (std.mem.eql(u8, name, "money")) return f.fail(.@"unknown-module", at, "unknown module std/money: money is the package @haus-fmt/money (import @haus-fmt/money (Money))", .{});
        var buf: [errors.quote_size]u8 = undefined;
        return f.fail(.@"unknown-module", at, "unknown module std/{s}: the standard modules are std/time and std/uuid", .{errors.quoteText(&buf, name)});
    }

    /// The definitions: unique, not the prelude's. Their ids (§13.3).
    fn definitions(f: *File) Error!void {
        const s = f.s;
        var buf: [errors.quote_size]u8 = undefined;
        for (s.defs) |d| {
            if (schema.isPreludeName(d.name.text)) return f.fail(.@"redefine-prelude", d.at, "{s} is a prelude type: give your type another name", .{d.name.text});
            d.schema = s;
            d.number = f.c.number();
            d.id = try schema.typeId(f.arena, s.module, d.name.text);
            d.uuid = std.mem.eql(u8, d.id, "std/uuid#Uuid");
            const body = d.expr.strip();
            d.stream = body.kind == .name and std.mem.eql(u8, body.kind.name.name.text, "Stream");
            const gop = try s.scope.getOrPut(f.arena, d.name);
            if (gop.found_existing) {
                // `rule-invalid` at its place among the rules (Appendix A).
                if (s.rule_runner and !s.imported.contains(d.name)) continue;
                return f.fail(.@"duplicate-type", d.at, "{s} is {s}", .{ errors.quoteText(&buf, d.name.text), if (s.imported.contains(d.name)) "imported, and also defined" else "defined twice" });
            }
            gop.value_ptr.* = .{ .def = d };
        }
    }

    fn resolveDef(f: *File, def: *Def) Error!void {
        // Parameters: each once, none starting with `_` (spec §14).
        const mark = f.b.names.nextMark();
        try f.step(def.at, 1 + def.params.len);
        for (def.params, 0..) |p, i| {
            var buf: [errors.quote_size]u8 = undefined;
            if (p.name.text[0] == '_') return f.fail(.@"invalid-parameter", p.at, "type parameter {s} starts with '_'", .{errors.quoteText(&buf, p.name.text)});
            if (!p.name.note(mark, @intCast(i))) return f.fail(.@"invalid-parameter", p.at, "type parameter {s} declared twice", .{errors.quoteText(&buf, p.name.text)});
        }
        f.occurs = try f.temp.alloc(u32, def.params.len);
        @memset(f.occurs, 0);
        try f.resolve(mark, def.expr, true, false);
    }

    /// Resolves the names of an expression. `whole`: it is the whole type
    /// of a definition. `argument`: it is an argument of a type.
    fn resolve(f: *File, params: u32, e: *Expr, whole: bool, argument: bool) Error!void {
        try f.step(e.at, 1 + partsOf(e));
        var buf: [errors.quote_size]u8 = undefined;
        switch (e.kind) {
            .paren => |inner| try f.resolve(params, inner, whole, argument),
            .param => |*p| {
                if (p.name.noted(params)) |i| {
                    p.index = i;
                    return;
                }
                if (!f.s.rule_runner) return f.fail(.@"unknown-parameter", e.at, "unknown type parameter {s}", .{errors.quoteText(&buf, p.name.text)});
                // A parameter the type doesn't have counts as a type the
                // file doesn't define (Appendix A).
                f.deferCode(.@"unknown-parameter");
                const name = p.name; // `p` is in `e.kind`, which is written
                e.kind = .{ .name = .{ .name = name, .args = &.{} } };
            },
            .name => |*n| {
                n.ref = f.s.scope.get(n.name) orelse blk: {
                    if (!f.s.rule_runner) return f.fail(.@"unknown-type", e.at, "unknown type {s}", .{errors.quoteText(&buf, n.name.text)});
                    f.deferCode(.@"unknown-type");
                    break :blk .unresolved;
                };
                const want: usize = switch (n.ref) {
                    .builtin => |b| b.arity(),
                    .def => |d| d.params.len,
                    .time => 0,
                    // An imported name in the batch runner, which resolves
                    // no import: no error of its own (Appendix A).
                    .unresolved => n.args.len,
                };
                if (n.args.len != want and f.s.rule_runner) {
                    f.deferCode(.@"wrong-arity");
                    n.ref = .{ .builtin = .Any };
                    n.args = &.{};
                    return;
                }
                if (n.args.len != want) return f.fail(.@"wrong-arity", e.at, "{s} needs {d} argument{s}, got {d}", .{ errors.quoteText(&buf, n.name.text), want, if (want == 1) "" else "s", n.args.len });
                switch (n.ref) {
                    .builtin => |b| if (b == .Stream and !whole) return f.fail(.@"misplaced-stream", e.at, "Stream is only the whole type of a definition: use Array inside types", .{}),
                    .def => |d| {
                        if (d.stream) return f.fail(.@"misplaced-stream", e.at, "{s} is a Stream, which is a whole file: it can't be used inside a type", .{errors.quoteText(&buf, d.name.text)});
                        if (d.deprecated != null) try f.warn(.deprecated, e.at);
                    },
                    else => {},
                }
                for (n.args) |x| try f.resolve(params, x, false, true);
            },
            .record => |rec| {
                for (rec.members) |*m| switch (m.*) {
                    .field => |x| try f.resolve(params, x.type, false, false),
                    .spread => |*x| {
                        try f.resolveSpread(x);
                        rec.place.spreads = true;
                    },
                };
                if (argument) try f.place(&rec.place, e);
            },
            .variant => |vt| {
                if (vt.closed and vt.alts.len == 0 and !f.s.rule_runner) return f.fail(.@"closed-empty-variant", e.at, "closed < > accepts nothing: list its tags, or write < >", .{});
                for (vt.alts) |*x| switch (x.*) {
                    .case => |cd| for (cd.args) |arg| try f.resolve(params, arg, false, false),
                    .spread => |*sp| {
                        try f.resolveSpread(sp);
                        vt.place.spreads = true;
                    },
                };
                if (argument) try f.place(&vt.place, e);
            },
        }
    }

    /// How many arguments or members are written in an expression.
    fn partsOf(e: *const Expr) usize {
        return switch (e.kind) {
            .paren, .param => 0,
            .name => |n| n.args.len,
            .record => |rec| rec.members.len,
            .variant => |vt| vt.alts.len,
        };
    }

    /// A record or variant written as an argument: its number, and the
    /// parameters that occur in it.
    fn place(f: *File, p: *schema.Place, e: *const Expr) Error!void {
        p.id = f.c.number();
        var list: std.ArrayList(u32) = .empty;
        try f.occurring(e, p.id, &list);
        p.params = list.items;
    }

    /// Adds the parameters in `e` to `list`, each once: `id` is that of the
    /// place they are looked for in.
    fn occurring(f: *File, e: *const Expr, id: u32, list: *std.ArrayList(u32)) Error!void {
        try f.step(e.at, 1 + partsOf(e));
        switch (e.kind) {
            .paren => |inner| try f.occurring(inner, id, list),
            .param => |p| if (f.occurs[p.index] != id) {
                f.occurs[p.index] = id;
                try list.append(f.temp, p.index);
            },
            .name => |n| for (n.args) |x| try f.occurring(x, id, list),
            .record => |rec| for (rec.members) |m| switch (m) {
                .field => |x| try f.occurring(x.type, id, list),
                .spread => {},
            },
            .variant => |vt| for (vt.alts) |alt| switch (alt) {
                .case => |cd| for (cd.args) |x| try f.occurring(x, id, list),
                .spread => {},
            },
        }
    }

    fn resolveSpread(f: *File, s: *schema.Spread) Error!void {
        var buf: [errors.quote_size]u8 = undefined;
        const shown = errors.quoteText(&buf, s.name.text);
        const ref = f.s.scope.get(s.name) orelse return f.fail(.@"unknown-type", s.at, "unknown type {s}", .{shown});
        s.ref = ref;
        switch (ref) {
            .def => |d| {
                if (d.isStd()) return f.fail(.@"invalid-spread", s.at, "{s} is a type of a standard module, which can't be spread", .{shown});
                if (d.params.len > 0) return f.fail(.@"invalid-spread", s.at, "{s} has parameters: only a named type without parameters can be spread", .{shown});
                if (d.stream) return f.fail(.@"invalid-spread", s.at, "{s} is a Stream, which can't be spread", .{shown});
                if (d.deprecated != null) try f.warn(.deprecated, s.at);
            },
            else => return f.fail(.@"invalid-spread", s.at, "{s} is not a named record or variant of this schema, so it can't be spread", .{shown}),
        }
    }

    // ── heads (spec §9 item 9) ───────────────────────────────

    /// Finds the head of `root`, and of the definitions its names lead
    /// through; one that leads to itself is `unguarded-recursion`.
    fn findHead(f: *File, root: *Def) Error!void {
        if (root.head.state == .done) return;
        var stack: std.ArrayList(*Def) = .empty;
        try stack.append(f.temp, root);
        while (stack.items.len > 0) {
            const d = stack.items[stack.items.len - 1];
            d.head.state = .visiting;
            if (try f.stepHead(d)) |other| {
                if (other.head.state == .visiting) {
                    var buf: [errors.quote_size]u8 = undefined;
                    if (!f.s.rule_runner) return f.fail(.@"unguarded-recursion", d.at, "{s} refers to itself without a record field, array element or variant payload in between", .{errors.quoteText(&buf, d.name.text)});
                    f.deferCode(.@"unguarded-recursion");
                    for (stack.items) |x| x.head = .{ .state = .done, .broken = true };
                    return;
                }
                try stack.append(f.temp, other);
                continue;
            }
            d.head.state = .done;
            _ = stack.pop();
        }
    }

    /// Unfolds the outermost names of a definition whose own heads are
    /// known; returns the first whose isn't.
    fn stepHead(f: *File, d: *Def) Error!?*Def {
        var e: *Expr = d.expr;
        var h: Head = .{ .state = .visiting };
        while (true) : (try f.step(d.at, 1)) switch (e.kind) {
            .paren => |inner| e = inner,
            .param => |p| {
                h.end = .{ .param = p.index };
                break;
            },
            .record, .variant => {
                h.end = .{ .written = .{ .expr = e, .def = d } };
                h.record = !h.secret and e.kind == .record;
                break;
            },
            .name => |n| switch (n.ref) {
                .builtin => |b| {
                    if (b != .Secret) break;
                    h.secret = true;
                    e = n.args[0];
                },
                .time, .unresolved => break,
                .def => |other| {
                    if (other.head.state != .done) return other;
                    h.secret = h.secret or other.head.secret;
                    h.broken = h.broken or other.head.broken;
                    switch (other.head.end) {
                        .param => |i| e = n.args[i],
                        else => |end| {
                            h.end = end;
                            h.record = !h.secret and other.head.record;
                            break;
                        },
                    }
                },
            },
        };
        d.head = h;
        return null;
    }

    // ── spreads (spec §14) ───────────────────────────────────

    /// The definitions of the file, each after those it copies members of;
    /// `spread-cycle` when one spreads itself. The names a spread goes
    /// through count, so a definition leads to what it spreads and, when
    /// its whole type is a name, to what that names. (Such names alone make
    /// no cycle: that is an unguarded recursion.)
    fn spreadOrder(f: *File) Error![]const *Def {
        const defs = f.s.defs;
        const State = struct { state: enum { new, open, done } = .new, edges: []const *Def = &.{} };
        const info = try f.temp.alloc(State, defs.len);
        var index: std.AutoHashMapUnmanaged(*const Def, u32) = .empty;
        for (defs, info, 0..) |d, *x, i| {
            var edges: std.ArrayList(*Def) = .empty;
            try f.spreadEdges(d.expr, true, &edges);
            x.* = .{ .edges = edges.items };
            try f.step(d.at, 1 + edges.items.len);
            try index.put(f.temp, d, @intCast(i));
        }
        var out: std.ArrayList(*Def) = .empty;
        const Frame = struct { def: u32, next: usize };
        var stack: std.ArrayList(Frame) = .empty;
        for (0..defs.len) |root| {
            if (info[root].state != .new) continue;
            info[root].state = .open;
            try stack.append(f.temp, .{ .def = @intCast(root), .next = 0 });
            while (stack.items.len > 0) {
                const top = &stack.items[stack.items.len - 1];
                const x = &info[top.def];
                if (top.next == x.edges.len) {
                    x.state = .done;
                    try out.append(f.temp, defs[top.def]);
                    _ = stack.pop();
                    continue;
                }
                top.next += 1;
                // A definition of another file is compiled already.
                const t = index.get(x.edges[top.next - 1]) orelse continue;
                switch (info[t].state) {
                    .done => {},
                    .open => {
                        var buf: [errors.quote_size]u8 = undefined;
                        if (f.s.rule_runner and defs[t].head.broken) continue;
                        return f.fail(.@"spread-cycle", defs[t].at, "{s} spreads itself, directly or through other types", .{errors.quoteText(&buf, defs[t].name.text)});
                    },
                    .new => {
                        info[t].state = .open;
                        try stack.append(f.temp, .{ .def = t, .next = 0 });
                    },
                }
            }
        }
        return out.items;
    }

    /// `outer`: the expression is among the outermost names of the
    /// definition, those of an argument that stands for them included.
    fn spreadEdges(f: *File, e: *const Expr, outer: bool, out: *std.ArrayList(*Def)) Allocator.Error!void {
        switch (e.kind) {
            .paren => |inner| try f.spreadEdges(inner, outer, out),
            .param => {},
            .name => |n| {
                var through: ?u32 = null;
                if (outer) switch (n.ref) {
                    .def => |d| {
                        try out.append(f.temp, d);
                        if (d.head.end == .param) through = d.head.end.param;
                    },
                    else => {},
                };
                for (n.args, 0..) |x, i| try f.spreadEdges(x, through == @as(u32, @intCast(i)), out);
            },
            .record => |rec| for (rec.members) |m| switch (m) {
                .field => |x| try f.spreadEdges(x.type, false, out),
                .spread => |x| try out.append(f.temp, x.ref.def),
            },
            .variant => |vt| for (vt.alts) |alt| switch (alt) {
                .case => |cd| for (cd.args) |x| try f.spreadEdges(x, false, out),
                .spread => |x| try out.append(f.temp, x.ref.def),
            },
        }
    }

    /// The record or variant a spread copies the members of.
    fn target(f: *File, s: *const schema.Spread, comptime kind: enum { record, variant }) Error!*Expr {
        const d = s.ref.def;
        if (!d.head.secret and d.head.end == .written) {
            const w = d.head.end.written;
            if (w.expr.kind == .record and kind == .record) return w.expr;
            if (w.expr.kind == .variant and kind == .variant and !w.def.isStd()) return w.expr;
        }
        var buf: [errors.quote_size]u8 = undefined;
        return f.fail(.@"invalid-spread", s.at, "{s} is not a {s} of this schema, so it can't be spread here", .{ errors.quoteText(&buf, s.name.text), @tagName(kind) });
    }

    /// The shapes of the records and variants in an expression: their
    /// members, those of their spreads copied, each counted first.
    fn shapes(f: *File, e: *Expr) Error!void {
        switch (e.kind) {
            .paren => |inner| try f.shapes(inner),
            .param => {},
            .name => |n| for (n.args) |x| try f.shapes(x),
            .record => |rec| {
                try f.recordShape(rec);
                for (rec.members) |m| if (m == .field) try f.shapes(m.field.type);
            },
            .variant => |vt| {
                try f.variantShape(vt);
                for (vt.alts) |alt| if (alt == .case) {
                    for (alt.case.args) |x| try f.shapes(x);
                };
            },
        }
    }

    fn copied(f: *File, n: usize, at: u32) Error!void {
        f.counted.entries +|= n;
        if (!f.b.charge(n, 0)) return f.tooLarge(at);
    }

    fn recordShape(f: *File, rec: *RecordExpr) Error!void {
        rec.place.order = f.nextPlace();
        try f.step(0, rec.members.len);
        var n: usize = 0;
        for (rec.members) |*m| {
            const from = switch (m.*) {
                .field => 1,
                .spread => |*s| blk: {
                    const from = (try f.target(s, .record)).kind.record.shape.fields.len;
                    try f.copied(from, s.at);
                    break :blk from;
                },
            };
            if (from == 0) continue;
            n += from;
            std.mem.swap(schema.Member, m, &rec.members[rec.filled]);
            rec.filled += 1;
        }
        try f.step(0, n);
        const fields = try f.arena.alloc(schema.Field, n);
        var i: usize = 0;
        for (rec.members[0..rec.filled]) |*m| switch (m.*) {
            .field => |*x| {
                fields[i] = .{ .name = x.name, .at = x.at, .optional = x.optional, .copied = false, .deprecated = if (x.deprecated) |*d| d else null };
                i += 1;
            },
            .spread => |*s| {
                const from = (try f.target(s, .record)).kind.record.shape.fields;
                @memcpy(fields[i..][0..from.len], from);
                for (fields[i..][0..from.len]) |*x| {
                    x.at = s.at;
                    x.copied = true;
                }
                i += from.len;
            },
        };
        const shape = &rec.shape;
        shape.fields = fields;
        for (fields) |x| {
            if (!x.optional) shape.required += 1;
            if (x.name == f.c.tag_name or x.name == f.c.args_name) shape.json_names = true;
        }
        if (try f.sortNames(schema.Field, fields, &shape.by_name)) |k| {
            var buf: [errors.quote_size]u8 = undefined;
            return f.fail(.@"duplicate-field", fields[k].at, "field {s} listed twice", .{errors.quoteText(&buf, fields[k].name.text)});
        }
    }

    fn variantShape(f: *File, vt: *VariantExpr) Error!void {
        vt.place.order = f.nextPlace();
        try f.step(0, vt.alts.len);
        var n: usize = 0;
        for (vt.alts) |*alt| {
            const from = switch (alt.*) {
                .case => 1,
                .spread => |*s| blk: {
                    const from = (try f.target(s, .variant)).kind.variant.shape.cases.len;
                    try f.copied(from, s.at);
                    if (ruleOf(s.ref.def)) try f.warn(.@"spread-drops-rule", s.at);
                    break :blk from;
                },
            };
            if (from == 0) continue;
            n += from;
            std.mem.swap(schema.Alt, alt, &vt.alts[vt.filled]);
            vt.filled += 1;
        }
        try f.step(0, n);
        const cases = try f.arena.alloc(schema.Case, n);
        var i: usize = 0;
        for (vt.alts[0..vt.filled]) |*alt| switch (alt.*) {
            .case => |*x| {
                const form: schema.Form = if (x.args.len == 0) .none else if (x.args.len == 1 and recordOf(x.args[0]) != null) .record else .positional;
                cases[i] = .{ .name = x.name, .at = x.at, .form = form, .copied = false, .deprecated = if (x.deprecated) |*d| d else null, .args = x.args };
                i += 1;
            },
            .spread => |*s| {
                const from = (try f.target(s, .variant)).kind.variant.shape.cases;
                @memcpy(cases[i..][0..from.len], from);
                for (cases[i..][0..from.len]) |*x| {
                    x.at = s.at;
                    x.copied = true;
                }
                i += from.len;
            },
        };
        vt.shape.cases = cases;
        vt.shape.is_enum = vt.closed and for (cases) |x| {
            if (x.form != .none) break false;
        } else true;
        if (try f.sortNames(schema.Case, cases, &vt.shape.by_name)) |k| {
            var buf: [errors.quote_size]u8 = undefined;
            return f.fail(.@"duplicate-tag", cases[k].at, "tag {s} listed twice", .{errors.quoteText(&buf, cases[k].name.text)});
        }
    }

    /// Whether a spread of `d` copies the cases of a type with a rule.
    fn ruleOf(d: *const Def) bool {
        return d.head.end.written.def.lang_syntax != null and d.head.end.written.expr == d.head.end.written.def.expr;
    }

    /// The record a case's one argument is, if it is one, written in place
    /// or by name (spec §15): `Secret R`, `Map v` or `Maybe R` isn't, nor a
    /// parameter of the definition, whatever stands for it.
    fn recordOf(e0: *const Expr) ?*const RecordExpr {
        var e = e0.strip();
        while (true) switch (e.kind) {
            .record => |rec| return rec,
            .name => |n| {
                if (n.ref != .def) return null;
                const h = &n.ref.def.head;
                if (h.end == .param and !h.secret) {
                    e = n.args[h.end.param].strip();
                    continue;
                }
                return if (h.record) h.end.written.expr.kind.record else null;
            },
            else => return null,
        };
    }

    fn nextPlace(f: *File) u32 {
        f.c.places += 1;
        return f.c.places;
    }

    /// Sorts the members by name; returns the second of two of one name.
    fn sortNames(f: *File, comptime T: type, members: []const T, out: *[]const u32) Error!?usize {
        const mark = f.b.names.nextMark();
        for (members, 0..) |m, i| if (!@constCast(m.name).note(mark, 0)) return i;
        const sorted = try f.arena.alloc(u32, members.len);
        for (sorted, 0..) |*x, i| x.* = @intCast(i);
        std.mem.sort(u32, sorted, members, struct {
            fn less(ms: []const T, a: u32, b: u32) bool {
                return ms[a].name.rank < ms[b].name.rank;
            }
        }.less);
        out.* = sorted;
        return null;
    }

    // ── growing recursion (spec §9 item 10) ──────────────────

    const Edge = struct { to: u32, expanding: bool };

    /// `growing-recursion`: an expanding edge of the parameter graph on a
    /// cycle.
    fn checkGrowing(f: *File) Error!void {
        const defs = f.s.defs;
        // The parameters of the file, numbered; an imported definition's
        // can't be on a cycle with them.
        var base: std.AutoHashMapUnmanaged(*const Def, u32) = .empty;
        var owner: std.ArrayList(*Def) = .empty;
        for (defs) |d| if (d.params.len > 0) {
            try base.put(f.temp, d, @intCast(owner.items.len));
            try owner.appendNTimes(f.temp, d, d.params.len);
        };
        const n = owner.items.len;
        if (n == 0) return;
        var graph: std.ArrayList(std.ArrayList(Edge)) = .empty;
        try graph.appendNTimes(f.temp, .empty, n);
        for (defs) |d| if (d.params.len > 0) {
            try f.paramEdges(d.expr, base.get(d).?, &base, null, &graph);
            try owner.appendNTimes(f.temp, d, graph.items.len - owner.items.len);
        };
        for (graph.items) |edges| try f.step(0, 1 + edges.items.len);
        const comp = try f.temp.alloc(u32, graph.items.len);
        try components(f.temp, graph.items, comp);
        for (graph.items, 0..) |edges, from| for (edges.items) |edge| {
            if (!edge.expanding or comp[from] != comp[edge.to]) continue;
            const d = owner.items[from];
            if (f.s.rule_runner) {
                f.deferCode(.@"growing-recursion");
                d.head.broken = true;
                continue;
            }
            var buf: [errors.quote_size]u8 = undefined;
            return f.fail(.@"growing-recursion", d.at, "{s}'s instances grow without bound: a parameter passes, inside a bigger type, along a cycle back to itself", .{errors.quoteText(&buf, d.name.text)});
        };
    }

    /// An occurrence of a parameter leads to the parameter of each
    /// application around it. Each argument is a node of its own between
    /// them, which leads to the parameter it is given for and to the
    /// argument around it (`around`): so an occurrence takes one edge,
    /// however deep it stands.
    fn paramEdges(f: *File, e: *const Expr, first: u32, base: *const std.AutoHashMapUnmanaged(*const Def, u32), around: ?u32, graph: *std.ArrayList(std.ArrayList(Edge))) Allocator.Error!void {
        switch (e.kind) {
            .paren => |inner| try f.paramEdges(inner, first, base, around, graph),
            .param => |p| if (around) |to| try graph.items[first + p.index].append(f.temp, .{ .to = to, .expanding = false }),
            .name => |n| {
                const to = if (n.ref == .def) base.get(n.ref.def) else null;
                for (n.args, 0..) |x, i| {
                    const t = to orelse {
                        try f.paramEdges(x, first, base, around, graph);
                        continue;
                    };
                    const node: u32 = @intCast(graph.items.len);
                    var edges: std.ArrayList(Edge) = .empty;
                    try edges.append(f.temp, .{ .to = t + @as(u32, @intCast(i)), .expanding = x.strip().kind != .param });
                    if (around) |out| try edges.append(f.temp, .{ .to = out, .expanding = false });
                    try graph.append(f.temp, edges);
                    try f.paramEdges(x, first, base, node, graph);
                }
            },
            .record => |rec| for (rec.members) |m| if (m == .field) {
                try f.paramEdges(m.field.type, first, base, around, graph);
            },
            .variant => |vt| for (vt.alts) |alt| if (alt == .case) {
                for (alt.case.args) |x| try f.paramEdges(x, first, base, around, graph);
            },
        }
    }

    /// The strongly connected component of each parameter.
    fn components(gpa: Allocator, out: []const std.ArrayList(Edge), comp: []u32) Allocator.Error!void {
        const n = out.len;
        const order = try gpa.alloc(u32, n);
        @memset(order, 0);
        const low = try gpa.alloc(u32, n);
        const open = try gpa.alloc(bool, n);
        @memset(open, false);
        var stack: std.ArrayList(u32) = .empty;
        const Frame = struct { node: u32, next: usize };
        var calls: std.ArrayList(Frame) = .empty;
        var counter: u32 = 0;
        for (0..n) |root| {
            if (order[root] != 0) continue;
            var enter: ?u32 = @intCast(root);
            while (true) {
                if (enter) |u| {
                    counter += 1;
                    order[u] = counter;
                    low[u] = counter;
                    try stack.append(gpa, u);
                    open[u] = true;
                    try calls.append(gpa, .{ .node = u, .next = 0 });
                    enter = null;
                }
                const top = &calls.items[calls.items.len - 1];
                const u = top.node;
                if (top.next < out[u].items.len) {
                    const w = out[u].items[top.next].to;
                    top.next += 1;
                    if (order[w] == 0) {
                        enter = w;
                    } else if (open[w]) low[u] = @min(low[u], order[w]);
                    continue;
                }
                if (low[u] == order[u]) while (true) {
                    const w = stack.pop().?;
                    open[w] = false;
                    comp[w] = u;
                    if (w == u) break;
                };
                _ = calls.pop();
                if (calls.items.len == 0) break;
                const parent = calls.items[calls.items.len - 1].node;
                low[parent] = @min(low[parent], low[u]);
            }
        }
    }

    /// In the batch runner: a type with a rule whose shape reaches a type
    /// the file doesn't define is `rule-invalid` (`Def.unknown`), directly or through the types it names.
    fn leaveOutBroken(f: *File) Error!void {
        const defs = f.s.defs;
        // Who names each definition.
        var users: std.AutoHashMapUnmanaged(*const Def, std.ArrayList(*Def)) = .empty;
        var work: std.ArrayList(*Def) = .empty;
        for (defs) |d| {
            var named: std.ArrayList(*Def) = .empty;
            if (try f.namesOf(d.expr, &named)) {
                d.unknown = true;
                try work.append(f.temp, d);
            }
            for (named.items) |x| {
                const gop = try users.getOrPut(f.temp, x);
                if (!gop.found_existing) gop.value_ptr.* = .empty;
                try gop.value_ptr.append(f.temp, d);
            }
        }
        while (work.pop()) |d| if (users.get(d)) |list| for (list.items) |u| {
            if (u.unknown) continue;
            u.unknown = true;
            try work.append(f.temp, u);
        };
    }

    /// Collects the definitions an expression names; whether it names a
    /// type that isn't resolved.
    fn namesOf(f: *File, e: *const Expr, out: *std.ArrayList(*Def)) Allocator.Error!bool {
        var unknown = false;
        switch (e.kind) {
            .paren => |inner| unknown = try f.namesOf(inner, out),
            .param => {},
            .name => |n| {
                if (n.ref == .unresolved) unknown = true;
                if (n.ref == .def) try out.append(f.temp, n.ref.def);
                for (n.args) |x| unknown = try f.namesOf(x, out) or unknown;
            },
            .record => |rec| for (rec.members) |m| switch (m) {
                .field => |x| unknown = try f.namesOf(x.type, out) or unknown,
                .spread => |x| try out.append(f.temp, x.ref.def),
            },
            .variant => |vt| for (vt.alts) |alt| switch (alt) {
                .case => |cd| for (cd.args) |x| {
                    unknown = try f.namesOf(x, out) or unknown;
                },
                .spread => |x| try out.append(f.temp, x.ref.def),
            },
        }
        return unknown;
    }

    // ── the graph ────────────────────────────────────────────

    /// The nodes of the definitions without parameters, and of the
    /// instances they reach.
    fn compileTypes(f: *File) Error!void {
        const c = f.c;
        for (f.s.defs) |d| {
            d.end = d;
            if (d.params.len > 0) continue;
            d.node = .{ .kind = .{ .named = d } };
            d.node.index = try c.unit(.{ .type = &d.node });
            const body = try f.arena.create(Type);
            body.index = try c.unit(.{ .type = body });
            d.body = body;
            try c.made.append(c.gpa, .{ .def = d, .node = &d.node });
            try f.queue.append(f.temp, .{ .node = body, .def = d, .args = &.{} });
        }
        var next: usize = 0;
        while (next < f.queue.items.len) : (next += 1) {
            const task = f.queue.items[next];
            f.foreign = task.def.schema != f.s;
            const e = task.def.expr.strip();
            if (task.def.head.broken) {
                task.node.kind = schema.scalars[@backingInt(schema.Builtin.Any)].kind;
            } else switch (e.kind) {
                .record, .variant => task.node.kind = try f.composite(e, task.args),
                .param, .name, .paren => {
                    task.node.kind = .{ .link = (try f.compile(e, task.args, false)).type };
                    try f.links.append(f.temp, task.node);
                },
            }
        }
        // The copied members, each record after those it copies.
        std.mem.sort(Copy, f.copies.items, {}, struct {
            fn less(_: void, a: Copy, b: Copy) bool {
                return a.order < b.order;
            }
        }.less);
        try f.unlink();
        for (f.copies.items) |x| switch (x.to) {
            .record => |r| {
                var i: usize = 0;
                try f.step(0, r.expr.filled + r.types.len);
                for (r.expr.members[0..r.expr.filled]) |m| switch (m) {
                    .field => i += 1,
                    .spread => |s| {
                        const from = s.ref.def.node.structure().kind.record.types;
                        @memcpy(r.types[i..][0..from.len], from);
                        i += from.len;
                    },
                };
            },
            .variant => |r| {
                var i: usize = 0;
                try f.step(0, r.expr.filled + r.payloads.len);
                for (r.expr.alts[0..r.expr.filled]) |alt| switch (alt) {
                    .case => i += 1,
                    .spread => |s| {
                        const from = s.ref.def.node.structure().kind.variant.payloads;
                        @memcpy(r.payloads[i..][0..from.len], from);
                        i += from.len;
                    },
                };
            },
        };
        try f.checkSecrets();
        try f.jsonNull();
        f.c.checked = f.c.units.items.len;
    }

    /// Which `Maybe`s write `None` as `null` (spec §16.3): those whose
    /// value isn't one that can be `null` itself, through names and
    /// `Secret`s, and that don't reach themselves this way.
    fn jsonNull(f: *File) Error!void {
        const State = enum { open, done };
        var state: std.AutoHashMapUnmanaged(*const schema.Variant, State) = .empty;
        var chain: std.ArrayList(*const schema.Variant) = .empty;
        for (f.c.units.items[f.c.checked..]) |u| {
            if (u != .type) continue;
            var next = maybeOf(u.type);
            while (next) |m| {
                try f.step(0, 1);
                const gop = try state.getOrPut(f.temp, m);
                if (gop.found_existing) {
                    // A chain that comes back to itself: the tagged form.
                    if (gop.value_ptr.* == .open) while (chain.pop()) |x| {
                        try state.put(f.temp, x, .done);
                        if (x == m) break;
                    };
                    break;
                }
                gop.value_ptr.* = .open;
                try chain.append(f.temp, m);
                next = maybeOf(m.payloads[1].args[0]);
            }
            while (chain.pop()) |x| {
                try state.put(f.temp, x, .done);
                const inner = maybeOf(x.payloads[1].args[0]);
                @constCast(x).uses_null = inner == null or !inner.?.uses_null;
            }
        }
    }

    fn maybeOf(t0: *const Type) ?*const schema.Variant {
        var t = t0.structure();
        while (t.kind == .builtin and t.kind.builtin.type == .Secret) t = t.kind.builtin.arg.structure();
        return if (t.kind == .variant and t.kind.variant.shape.prelude == .Maybe) t.kind.variant else null;
    }

    /// Gives each node that stands for another its kind, and each
    /// definition whose type is a name the last one it leads to.
    fn unlink(f: *File) Error!void {
        var chain: std.ArrayList(*Type) = .empty;
        for (f.links.items) |first| {
            var t: *const Type = first;
            while (t.kind == .link) : (t = t.kind.link) try chain.append(f.temp, @constCast(t));
            try f.step(0, 1 + chain.items.len);
            while (chain.pop()) |x| x.kind = t.kind;
        }
        var defs: std.ArrayList(*Def) = .empty;
        for (f.s.defs) |first| {
            if (first.params.len > 0) continue;
            var d = first;
            while (d.end == d and d.body.kind == .named) : (d = @constCast(d.names.?)) {
                d.names = d.body.kind.named;
                try defs.append(f.temp, d);
            }
            try f.step(0, 1 + defs.items.len);
            while (defs.pop()) |x| x.end = d.end;
        }
    }

    /// An argument read with those of the definition it is in. `numbered`:
    /// it is an argument itself, whose number is asked for.
    fn compile(f: *File, e0: *const Expr, args: []const Arg, numbered: bool) Error!Arg {
        const e = e0.strip();
        try f.step(e.at, 1);
        switch (e.kind) {
            .paren => unreachable,
            .param => |p| return args[p.index],
            .record, .variant => {
                const node = try f.arena.create(Type);
                node.index = try f.c.unit(.{ .type = node });
                node.kind = try f.composite(e, args);
                if (!numbered) return .{ .number = 0, .type = node };
                // The same place with the same arguments is the same type.
                const p = if (e.kind == .record) &e.kind.record.place else &e.kind.variant.place;
                try f.step(e.at, p.params.len);
                const key = try f.temp.alloc(u32, p.params.len + 1);
                key[0] = p.id;
                for (p.params, key[1..]) |i, *k| k.* = args[i].number;
                return .{ .number = try f.c.tuple(key), .type = node };
            },
            .name => |n| {
                const inner = try f.temp.alloc(Arg, n.args.len);
                const generic = n.ref == .def and n.args.len > 0;
                for (n.args, inner) |x, *o| o.* = try f.compile(x, args, numbered or generic);
                switch (n.ref) {
                    .unresolved => return .{ .number = 0, .type = &schema.scalars[@backingInt(schema.Builtin.Any)] },
                    .time => |t| {
                        const node = try f.arena.create(Type);
                        node.* = .{ .kind = .{ .time = t } };
                        node.index = try f.c.unit(.{ .type = node });
                        return .{ .number = t.def.number, .type = node };
                    },
                    .builtin => |b| {
                        if (b.arity() == 0) return .{ .number = @backingInt(b), .type = &schema.scalars[@backingInt(b)] };
                        const node = try f.arena.create(Type);
                        node.index = try f.c.unit(.{ .type = node });
                        node.kind = switch (b) {
                            .Maybe => .{ .variant = try f.preludeVariant(&schema.maybe_shape, &.{ &.{}, inner[0..1] }) },
                            .Result => .{ .variant = try f.preludeVariant(&schema.result_shape, &.{ inner[0..1], inner[1..2] }) },
                            else => .{ .builtin = .{ .type = b, .arg = inner[0].type } },
                        };
                        return .{ .number = if (numbered) try f.applied(@backingInt(b), inner) else 0, .type = node };
                    },
                    .def => |d| {
                        if (!generic) return .{ .number = d.number, .type = &d.node };
                        const number = try f.applied(d.number, inner);
                        const gop = try f.c.instances.getOrPut(f.c.gpa, number);
                        if (!gop.found_existing) {
                            f.b.enter(.{ .def = d, .name = d.name, .cost = (d.entries +| d.instances) *| schema.Cost.weight });
                            if (!f.b.charge(d.entries, 0)) return f.tooLarge(e.at);
                            d.instances += d.entries;
                            const node = try f.arena.create(Type);
                            node.index = try f.c.unit(.{ .type = node });
                            gop.value_ptr.* = node;
                            try f.c.made.append(f.c.gpa, .{ .def = d, .node = node });
                            try f.queue.append(f.temp, .{ .node = node, .def = d, .args = inner });
                        }
                        return .{ .number = number, .type = gop.value_ptr.* };
                    },
                }
            },
        }
    }

    fn applied(f: *File, what: u32, args: []const Arg) Error!u32 {
        const key = try f.temp.alloc(u32, args.len + 1);
        key[0] = what;
        for (args, key[1..]) |x, *k| k.* = x.number;
        return f.c.tuple(key);
    }

    fn preludeVariant(f: *File, shape: *const schema.VariantShape, cases: []const []const Arg) Error!*const schema.Variant {
        const payloads = try f.arena.alloc(*const Payload, cases.len);
        for (cases, payloads) |args, *p| p.* = try f.payload(args.len, args);
        const variant = try f.arena.create(schema.Variant);
        variant.* = .{ .shape = shape, .payloads = payloads };
        return variant;
    }

    fn payload(f: *File, n: usize, args: []const Arg) Error!*Payload {
        const types = try f.arena.alloc(*const Type, n);
        for (types, args) |*t, x| t.* = x.type;
        const p = try f.arena.create(Payload);
        p.* = .{ .args = types, .index = try f.c.unit(.{ .payload = p }) };
        return p;
    }

    /// A record or variant node; the types of copied members come later.
    fn composite(f: *File, e: *const Expr, args: []const Arg) Error!Type.Kind {
        if (e.kind == .record) {
            const rec = e.kind.record;
            try f.step(e.at, rec.filled);
            const types = try f.arena.alloc(*const Type, rec.shape.fields.len);
            var i: usize = 0;
            for (rec.members[0..rec.filled]) |m| switch (m) {
                .field => |x| {
                    types[i] = (try f.compile(x.type, args, false)).type;
                    i += 1;
                },
                .spread => |s| i += s.ref.def.head.end.written.expr.kind.record.shape.fields.len,
            };
            if (rec.place.spreads) try f.copies.append(f.temp, .{ .order = rec.place.order, .to = .{ .record = .{ .expr = rec, .types = types } } });
            const node = try f.arena.create(schema.Record);
            node.* = .{ .shape = &rec.shape, .types = types };
            return .{ .record = node };
        }
        const vt = e.kind.variant;
        try f.step(e.at, vt.filled);
        const payloads = try f.arena.alloc(*const Payload, vt.shape.cases.len);
        var i: usize = 0;
        for (vt.alts[0..vt.filled]) |alt| switch (alt) {
            .case => |cd| {
                if (cd.args.len == 0) {
                    payloads[i] = &schema.no_payload;
                } else {
                    const list = try f.temp.alloc(Arg, cd.args.len);
                    for (cd.args, list) |x, *o| o.* = try f.compile(x, args, false);
                    payloads[i] = try f.payload(list.len, list);
                }
                i += 1;
            },
            .spread => |s| i += s.ref.def.head.end.written.expr.kind.variant.shape.cases.len,
        };
        if (vt.place.spreads) try f.copies.append(f.temp, .{ .order = vt.place.order, .to = .{ .variant = .{ .expr = vt, .payloads = payloads } } });
        const node = try f.arena.create(schema.Variant);
        node.* = .{ .shape = &vt.shape, .payloads = payloads };
        return .{ .variant = node };
    }

    /// `Secret`s directly around each other, through names too, nest at
    /// most 4 levels (spec §14).
    fn checkSecrets(f: *File) Error!void {
        const units = f.c.units.items;
        for (units[f.c.checked..]) |u| {
            if (u != .type) continue;
            var t = u.type;
            // From the outermost of a chain that isn't too deep, at most
            // 4 steps; one that starts inside another is shorter.
            var depth: usize = 0;
            while (t.kind == .builtin and t.kind.builtin.type == .Secret) : (depth += 1) {
                if (depth == schema.max_secrets) return f.fail(.@"type-too-deep", 0, "Secrets nested more than {d} levels deep, with no field, element or payload in between", .{schema.max_secrets});
                t = t.kind.builtin.arg.structure();
            }
            try f.step(0, 1 + depth);
        }
    }

    // ── warnings ─────────────────────────────────────────────

    /// `no-json-form` (spec §16.3): a record case with a field named
    /// `_tag` or `_args`, once per case where it is written.
    fn memberWarnings(f: *File, e: *const Expr) Error!void {
        switch (e.kind) {
            .paren => |inner| try f.memberWarnings(inner),
            .param => {},
            .name => |n| for (n.args) |x| try f.memberWarnings(x),
            .record => |rec| for (rec.members) |m| if (m == .field) try f.memberWarnings(m.field.type),
            .variant => |vt| for (vt.alts) |alt| if (alt == .case) {
                for (alt.case.args) |x| try f.memberWarnings(x);
                if (alt.case.args.len != 1) continue;
                const rec = recordOf(alt.case.args[0]) orelse continue;
                if (rec.shape.json_names) try f.warn(.@"no-json-form", alt.case.at);
            },
        }
    }
};
