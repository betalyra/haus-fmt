//! Loading the rules of a schema file (rules.md §8): the checks of each
//! definition in source order, step by step (§8.2), with the kinds of §6,
//! the limits of §7 and the 64-bit check of §6.5, and the compiled rules
//! that checking a value runs (eval.zig).
//!
//! Every pass over a tree is a loop over its nodes (children before
//! parents): bottom-up passes run forward, top-down passes backward. Calls
//! are entered with an explicit stack of frames (`Interp`), so nothing
//! recurses. A function's first call fixes its parameters' kinds, and its
//! body is checked for kinds there, once (§6.4); intervals are worked out
//! per call, memoized by the callee and its arguments' intervals.

const std = @import("std");
const Allocator = std.mem.Allocator;
const errors = @import("../errors.zig");
const Error = errors.Error;
const Code = errors.Code;
const Parser = @import("../parser.zig").Parser;
const schema = @import("../schema.zig");
const decoding = @import("../decode.zig");
const syntax = @import("syntax.zig");
const glushkov = @import("glushkov.zig");
const eval = @import("eval.zig");
const Kind = eval.Kind;
const Num = syntax.Num;
const ENode = syntax.ENode;
const Expr = syntax.Expr;
const PNode = syntax.PNode;
const Pattern = syntax.Pattern;
const CharSet = glushkov.CharSet;

/// The limits of rules.md §7.
pub const limits = struct {
    pub const positions = 1024;
    pub const tagged_positions = 256;
    pub const count = 255;
    pub const pattern_nodes = 65536;
    pub const captures = 32;
    pub const integer_digits = 18;
    pub const condition_nodes = 4096;
    pub const is_per_clause = 256;
    pub const fn_params = 32;
    pub const chars_runs = 4096;
    pub const depth = 128;
    pub const examples = 64;
    /// `len(x)`: the string limit of core §7.
    pub const len_max = 16 * 1024 * 1024;
};

/// A definition of the file, in source order.
pub const Item = union(enum) {
    chars: *const syntax.CharsDef,
    pattern: *const syntax.PatternDef,
    func: *const syntax.FnDef,
    type: *schema.Def,
};

// ── step 1: names of the file (rules.md §3.1) ────────────────

/// A capture, parameter or binder named like a character set, named
/// pattern or function of the file (defined anywhere in it) is
/// `schema-syntax`, checked once the whole file is read: the first in
/// source order.
pub fn checkNames(gpa: Allocator, p: *Parser, items: []const Item) Error!void {
    var defined: std.StringHashMapUnmanaged(void) = .empty;
    defer defined.deinit(gpa);
    for (items) |item| switch (item) {
        .chars => |d| try defined.put(gpa, d.name, {}),
        .pattern => |d| try defined.put(gpa, d.name, {}),
        .func => |d| try defined.put(gpa, d.name, {}),
        .type => {},
    };
    if (defined.count() == 0) return;
    var first: ?struct { at: u32, name: []const u8 } = null;
    const note = struct {
        fn f(best: anytype, defs: *const std.StringHashMapUnmanaged(void), name: []const u8, at: u32) void {
            if (!defs.contains(name)) return;
            if (best.* == null or at < best.*.?.at) best.* = .{ .at = at, .name = name };
        }
    }.f;
    const patternNames = struct {
        fn f(best: anytype, defs: *const std.StringHashMapUnmanaged(void), pat: Pattern) void {
            for (pat.nodes) |n| if (n.data == .capture) note(best, defs, n.data.capture.name, n.at + 1);
        }
    }.f;
    const condNames = struct {
        fn f(best: anytype, defs: *const std.StringHashMapUnmanaged(void), conds: []const syntax.Cond) void {
            for (conds) |c| if (c.form == .is) patternNames(best, defs, c.form.is.pattern);
        }
    }.f;
    for (items) |item| switch (item) {
        .chars => {},
        .pattern => |d| {
            patternNames(&first, &defined, d.body);
            condNames(&first, &defined, d.conds);
        },
        .func => |d| for (d.params) |prm| note(&first, &defined, prm.name, prm.at),
        .type => |def| if (def.lang_syntax) |rule| for (rule.clauses) |cl| switch (cl.form) {
            .tag => |t| patternNames(&first, &defined, t.pattern),
            .case => |c| {
                for (c.binder.nodes) |b| for (b.subs) |s| if (s == .name) note(&first, &defined, s.name.name, s.name.at);
                condNames(&first, &defined, c.conds);
            },
        },
    };
    if (first) |f| {
        var buf: [errors.quote_size]u8 = undefined;
        return p.fail(.@"schema-syntax", f.at, "{s} names a character set, pattern or function of this file: give it another name", .{errors.quoteText(&buf, f.name)});
    }
}

// ── the loader ───────────────────────────────────────────────

pub const Options = struct {
    /// The batch runner of rules.md Appendix A: a type defined twice is
    /// `rule-invalid` (a schema binding reports `duplicate-type` first).
    runner: bool = false,
    /// The schema's load cost budget (§7.8), shared by its files; null: one
    /// of the file's own.
    budget: ?*schema.LoadBudget = null,
    /// Where the cost of the file's own uses is written.
    cost: ?*u64 = null,
};

/// Checks and compiles the rules of a schema file whose types are resolved
/// (core §14): each definition in source order (§8.1), then the functions
/// no definition calls. Sets `lang_rule` of each type with a rule.
pub fn load(arena: Allocator, gpa: Allocator, p: *Parser, items: []const Item, options: Options) Error!*const eval.FileRules {
    var own_budget: schema.LoadBudget = .{};
    var l: Loader = .{ .arena = arena, .gpa = gpa, .p = p, .items = items, .options = options, .budget = options.budget orelse &own_budget };
    defer l.deinit();
    defer if (options.cost) |c| {
        c.* = l.own_cost;
    };
    for (items, 0..) |item, order| {
        l.order = @intCast(order);
        switch (item) {
            .chars => |d| try l.charsDef(d),
            .pattern => |d| try l.patternDef(d),
            .func => |d| try l.fnDef(d),
            .type => |def| try l.typeDef(def),
        }
    }
    // Step 3 of §8.1: the functions no definition calls.
    for (l.fns.items) |f| {
        if (!f.used) return l.invalid(f.def.at, "the function {s} is never called", .{f.def.name});
    }
    const file = try arena.create(eval.FileRules);
    const patterns = try arena.alloc(eval.NamedPattern, l.npats.items.len);
    for (l.npats.items, patterns) |np, *o| o.* = np.compiled;
    file.* = .{ .patterns = patterns };
    for (l.pending.items) |pend| pend.rule.file = file;
    return file;
}

const DefKind = enum { chars, pattern, func };

const DefRef = struct {
    kind: DefKind,
    index: u32,
    order: u32,
};

/// A function, checked where it is defined.
const Fn = struct {
    def: *const syntax.FnDef,
    order: u32,
    used: bool = false,
    /// For the counts of §7.4 and §7.5: the body's nodes with each
    /// parameter counting nothing, each parameter's occurrences (after
    /// inlining the body's own calls), the body's depth with parameters as
    /// names, and each parameter's deepest level (null: unused).
    base_nodes: u64 = 0,
    uses: []u64 = &.{},
    depth: u64 = 0,
    levels: []?u64 = &.{},
    /// The callee of each call node of the body, by node.
    callees: []u32 = &.{},
    /// Its parameters' kinds and its body's kind, fixed at its first call
    /// (§6.4); null before.
    kinds: ?FnKinds = null,
};

const FnKinds = struct {
    params: []const Kind,
    result: Kind,
};

/// A named pattern, checked where it is defined.
const NP = struct {
    def: *const syntax.PatternDef,
    order: u32,
    summary: Summary,
    template: glushkov.Template,
    compiled: eval.NamedPattern,
};

/// What a use of a named pattern counts (rules.md §7, §9.2).
const Summary = struct {
    positions: u64,
    /// R of §7.8.
    runs: u64,
    nodes: u64,
    /// Its body's depth (a reference adds 1).
    depth: u64,
    /// Captures and markers inside it, its own marker included.
    captures: u64,
    has_conds: bool,
    /// A capture or a named pattern with conditions anywhere in it, or
    /// conditions of its own.
    tagged: bool,
    nullable: bool,
    digits: bool,
    longest: ?u64,
    bound: ?u64,
    /// The nodes of its own conditions and of those of the named patterns
    /// it uses.
    cond_nodes: u64,
};

/// A clause or named pattern's name in scope for its conditions.
const Binding = struct {
    kind: Kind,
    lo: i128 = 0,
    hi: i128 = 0,
    source: union(enum) {
        binder: u32,
        capture: struct { slot: u32, absent: bool },
    },
};

const Scope = std.StringHashMapUnmanaged(Binding);

const PendingRule = struct { rule: *eval.TypeRule };

const Loader = struct {
    arena: Allocator,
    gpa: Allocator,
    p: *Parser,
    items: []const Item,
    options: Options,
    order: u32 = 0,
    defs: std.StringHashMapUnmanaged(DefRef) = .empty,
    charsets: std.ArrayList(CharSet) = .empty,
    npats: std.ArrayList(NP) = .empty,
    fns: std.ArrayList(Fn) = .empty,
    types: std.StringHashMapUnmanaged(void) = .empty,
    pending: std.ArrayList(PendingRule) = .empty,
    budget: *schema.LoadBudget,
    /// The cost of this file's uses so far.
    own_cost: u64 = 0,

    /// Counts a use of a pattern in the schema's load cost (§7.8), before
    /// its automaton is built: `N + P × (P + R)`, saturating; the use that
    /// brings the sum above 2²⁴ is `rule-too-large`.
    fn chargeUse(l: *Loader, at: u32, s: PatSize) Error!void {
        const cost = s.nodes +| (s.positions *| (s.positions +| s.runs));
        l.own_cost +|= cost;
        if (!l.budget.charge(cost)) return l.tooLarge(at, "this pattern brings the schema's load cost above 2^24: {d} for this use (nodes + positions × (positions + runs), spec/rules.md §7.8)", .{cost});
    }

    fn deinit(l: *Loader) void {
        l.defs.deinit(l.gpa);
        l.charsets.deinit(l.gpa);
        l.npats.deinit(l.gpa);
        l.fns.deinit(l.gpa);
        l.types.deinit(l.gpa);
        l.pending.deinit(l.gpa);
    }

    fn invalid(l: *Loader, at: u32, comptime fmt: []const u8, args: anytype) Error {
        return l.p.fail(.@"rule-invalid", at, fmt, args);
    }

    fn tooLarge(l: *Loader, at: u32, comptime fmt: []const u8, args: anytype) Error {
        return l.p.fail(.@"rule-too-large", at, fmt, args);
    }

    /// A text (`by`, `otherwise`) holds, after its escapes, no control
    /// character, no bidirectional control, and neither U+2028 nor U+2029
    /// (rules.md §4.1): else `rule-invalid`, at what it belongs to.
    fn textChars(l: *Loader, at: u32, text: ?[]const u8) Error!void {
        const t = text orelse return;
        var it = std.unicode.Utf8View.initUnchecked(t).iterator();
        while (it.nextCodepoint()) |c| {
            if (c < 0x20 or (c >= 0x7F and c <= 0x9F) or (c >= 0x202A and c <= 0x202E) or (c >= 0x2066 and c <= 0x2069) or c == 0x2028 or c == 0x2029) {
                return l.invalid(at, "a by or otherwise text holds U+{X:0>4}, a control or bidirectional character or a line separator: tools show texts as they are", .{c});
            }
        }
    }

    /// A text has at most 512 characters, code points after escapes
    /// (rules.md §4.1): else `rule-too-large`.
    fn textLength(l: *Loader, at: u32, text: ?[]const u8) Error!void {
        const t = text orelse return;
        if (codePoints(t) > syntax.max_text_length) return l.tooLarge(at, "a by or otherwise text has more than {d} characters", .{syntax.max_text_length});
    }

    /// Step 1 of a character set, a named pattern or a function: its name
    /// defined twice (one namespace, rules.md §3.1).
    fn define(l: *Loader, name: []const u8, at: u32, kind: DefKind, index: usize) Error!void {
        const gop = try l.defs.getOrPut(l.gpa, name);
        if (gop.found_existing) return l.invalid(at, "{s} is defined twice", .{name});
        gop.value_ptr.* = .{ .kind = kind, .index = @intCast(index), .order = l.order };
    }

    /// A definition of the file defined before the current one.
    fn before(l: *const Loader, name: []const u8) ?DefRef {
        const d = l.defs.get(name) orelse return null;
        return if (d.order < l.order) d else null;
    }

    // ── character sets (rules.md §5.2) ───────────────────────

    fn charsDef(l: *Loader, d: *const syntax.CharsDef) Error!void {
        try l.define(d.name, d.at, .chars, l.charsets.items.len);
        var ranges: std.ArrayList(glushkov.Range) = .empty;
        defer ranges.deinit(l.gpa);
        var runs: usize = 0;
        for (d.items) |item| switch (item.data) {
            .char => |t| {
                const cp = oneCodePoint(t) orelse return l.invalid(item.at, "a character set's item is one character, a range or a character set", .{});
                runs +|= 1;
                if (runs > limits.chars_runs) return l.tooLarge(d.at, "character set {s} expands to more than {d} runs", .{ d.name, limits.chars_runs });
                try ranges.append(l.gpa, .{ .lo = cp, .hi = cp });
            },
            .range => |r| {
                const rr = try l.charRange(item.at, r.lo, r.hi);
                runs +|= 1;
                if (runs > limits.chars_runs) return l.tooLarge(d.at, "character set {s} expands to more than {d} runs", .{ d.name, limits.chars_runs });
                try ranges.append(l.gpa, rr);
            },
            .name => |n| {
                const set = glushkov.builtin.byName(n) orelse blk: {
                    const ref = l.before(n) orelse return l.invalid(item.at, "{s} is not a character set defined before", .{n});
                    if (ref.kind != .chars) return l.invalid(item.at, "{s} is not a character set", .{n});
                    break :blk l.charsets.items[ref.index];
                };
                runs +|= set.ranges.len;
                if (runs > limits.chars_runs) return l.tooLarge(d.at, "character set {s} expands to more than {d} runs", .{ d.name, limits.chars_runs });
                try ranges.appendSlice(l.gpa, set.ranges);
            },
        };
        try l.charsets.append(l.gpa, try glushkov.normalize(l.arena, try l.arena.dupe(glushkov.Range, ranges.items)));
    }

    /// `"a".."f"` (rules.md §5.1).
    fn charRange(l: *Loader, at: u32, lo_text: []const u8, hi_text: []const u8) Error!glushkov.Range {
        const lo = oneCodePoint(lo_text) orelse return l.invalid(at, "each end of a range is one character", .{});
        const hi = oneCodePoint(hi_text) orelse return l.invalid(at, "each end of a range is one character", .{});
        const class = struct {
            fn of(c: u21) u8 {
                if (c >= '0' and c <= '9') return 1;
                if (c >= 'a' and c <= 'z') return 2;
                if (c >= 'A' and c <= 'Z') return 3;
                if (c >= 0x80) return 4;
                return 0;
            }
        }.of;
        if (class(lo) == 0 or class(lo) != class(hi)) return l.invalid(at, "a range's ends are both digits, both lowercase or both uppercase ASCII letters, or both beyond ASCII", .{});
        if (lo > hi) return l.invalid(at, "a range's first end is after its second", .{});
        return .{ .lo = lo, .hi = hi };
    }

    // ── functions (rules.md §6.4) ────────────────────────────

    fn fnDef(l: *Loader, d: *const syntax.FnDef) Error!void {
        try l.define(d.name, d.at, .func, l.fns.items.len);
        for (d.params, 0..) |prm, i| for (d.params[0..i]) |q| if (std.mem.eql(u8, prm.name, q.name)) {
            return l.invalid(prm.at, "the parameter {s} is named twice", .{prm.name});
        };
        const nodes = d.body.nodes;
        const callees = try l.arena.alloc(u32, nodes.len);
        @memset(callees, 0);
        for (nodes, 0..) |n, i| switch (n.data) {
            .name => |name| if (paramIndex(d, name) == null) return l.invalid(n.at, "{s} is not a parameter of {s}", .{ name, d.name }),
            .coalesce => return l.invalid(n.at, "?? applies to captures only, not in a function's body", .{}),
            .call => |c| switch (c.callee) {
                .has => return l.invalid(n.at, "has applies to captures only, not in a function's body", .{}),
                .len => if (c.args.len != 1) return l.invalid(n.at, "len takes one argument", .{}),
                .user => callees[i] = try l.resolveCall(n.at, c.name, c.args.len),
            },
            .bin => |b| try l.literalOperands(nodes, n.at, b),
            else => {},
        };
        var f: Fn = .{ .def = d, .order = l.order, .callees = callees };
        if (d.params.len > limits.fn_params) return l.tooLarge(d.at, "function {s} has more than {d} parameters", .{ d.name, limits.fn_params });
        try l.fnCounts(&f);
        try l.fns.append(l.gpa, f);
    }

    /// A user call: a function defined before, with as many arguments as
    /// it has parameters. Marks it used.
    fn resolveCall(l: *Loader, at: u32, name: []const u8, args: usize) Error!u32 {
        const ref = l.before(name) orelse return l.invalid(at, "{s} is not a function defined before", .{name});
        if (ref.kind != .func) return l.invalid(at, "{s} is not a function", .{name});
        const f = &l.fns.items[ref.index];
        if (f.def.params.len != args) return l.invalid(at, "{s} takes {d} argument{s}, not {d}", .{ name, f.def.params.len, if (f.def.params.len == 1) "" else "s", args });
        f.used = true;
        return ref.index;
    }

    /// `*` by a number literal, `div` and `mod` by a positive one (§6.2).
    fn literalOperands(l: *Loader, nodes: []const ENode, at: u32, b: anytype) Error!void {
        switch (b.op) {
            .mul => {
                const lit = struct {
                    fn f(n: ENode) bool {
                        return n.data == .num or n.data == .neglit;
                    }
                }.f;
                if (!lit(nodes[b.l]) and !lit(nodes[b.r])) return l.invalid(at, "* takes a number literal on one side (3 or -3, not (3))", .{});
            },
            .div, .mod => {
                const k = nodes[b.r];
                if (k.data != .num) return l.invalid(at, "div and mod take a positive number literal on the right (not negated, not in parentheses)", .{});
                if (k.data.num.value == @as(?u64, 0)) return l.invalid(at, "div and mod by zero", .{});
            },
            else => {},
        }
    }

    /// The counts of a function's body (§7.4, §7.5): bottom-up for its
    /// nodes and depth, top-down for each parameter's uses and level.
    fn fnCounts(l: *Loader, f: *Fn) Error!void {
        const d = f.def;
        const nodes = d.body.nodes;
        const sizes = try l.gpa.alloc(Size, nodes.len);
        defer l.gpa.free(sizes);
        for (nodes, 0..) |_, i| sizes[i] = l.nodeSize(nodes, sizes, @intCast(i), f.callees, true);
        const root = d.body.root();
        f.base_nodes = sizes[root].nodes;
        f.depth = sizes[root].depth;
        // Top-down: each node's multiplicity and level.
        const mult = try l.gpa.alloc(u64, nodes.len);
        defer l.gpa.free(mult);
        const level = try l.gpa.alloc(u64, nodes.len);
        defer l.gpa.free(level);
        mult[root] = 1;
        level[root] = 0;
        f.uses = try l.arena.alloc(u64, d.params.len);
        @memset(f.uses, 0);
        f.levels = try l.arena.alloc(?u64, d.params.len);
        @memset(f.levels, null);
        var i = nodes.len;
        while (i > 0) {
            i -= 1;
            const n = nodes[i];
            const m = mult[i];
            const lv = level[i];
            switch (n.data) {
                .name => |name| {
                    const j = paramIndex(d, name).?;
                    f.uses[j] +|= m;
                    f.levels[j] = @max(f.levels[j] orelse 0, lv);
                },
                .paren, .not, .neg => |c| {
                    mult[c] = m;
                    level[c] = lv + 1;
                },
                .call => |c| switch (c.callee) {
                    .len, .has => for (c.args) |a| {
                        mult[a] = m;
                        level[a] = lv + 1;
                    },
                    .user => {
                        const g = &l.fns.items[f.callees[i]];
                        for (c.args, 0..) |a, k| {
                            mult[a] = m *| @max(g.uses[k], 1);
                            level[a] = lv + 1 + (g.levels[k] orelse 0);
                        }
                    },
                },
                .@"if" => |x| for ([_]u32{ x.c, x.a, x.b }) |c| {
                    mult[c] = m;
                    level[c] = lv + 1;
                },
                else => {
                    var buf: [3]u32 = undefined;
                    for (syntax.exprChildren(n, &buf)) |c| {
                        mult[c] = m;
                        level[c] = lv;
                    }
                },
            }
        }
    }

    const Size = struct { nodes: u64, depth: u64 };

    /// The nodes (§7.4) and depth (§7.5) of an expression node, its
    /// children's known; calls counted with their functions' counts.
    /// `params_free`: a name counts nothing (a function's own parameter).
    fn nodeSize(l: *const Loader, nodes: []const ENode, sizes: []const Size, i: u32, callees: []const u32, params_free: bool) Size {
        const n = nodes[i];
        return switch (n.data) {
            .num, .neglit, .str, .coalesce => .{ .nodes = 1, .depth = 0 },
            .name => .{ .nodes = if (params_free) 0 else 1, .depth = 0 },
            .paren => |c| .{ .nodes = sizes[c].nodes, .depth = sizes[c].depth +| 1 },
            .not, .neg => |c| .{ .nodes = sizes[c].nodes +| 1, .depth = sizes[c].depth +| 1 },
            .bin => |b| .{ .nodes = 1 +| sizes[b.l].nodes +| sizes[b.r].nodes, .depth = @max(sizes[b.l].depth, sizes[b.r].depth) },
            .cmp => |b| .{ .nodes = 1 +| sizes[b.l].nodes +| sizes[b.r].nodes, .depth = @max(sizes[b.l].depth, sizes[b.r].depth) },
            .in_range => |r| .{ .nodes = 1 +| sizes[r.x].nodes +| sizes[r.lo].nodes +| sizes[r.hi].nodes, .depth = @max(sizes[r.x].depth, sizes[r.lo].depth, sizes[r.hi].depth) },
            .in_set => |s| .{ .nodes = 1 +| sizes[s.x].nodes +| @as(u64, s.items.len), .depth = sizes[s.x].depth },
            .@"if" => |x| .{ .nodes = 1 +| sizes[x.c].nodes +| sizes[x.a].nodes +| sizes[x.b].nodes, .depth = 1 +| @max(sizes[x.c].depth, sizes[x.a].depth, sizes[x.b].depth) },
            .call => |c| switch (c.callee) {
                // has(x) counts 1 (§7.4); len(e) 1 plus e.
                .has => .{ .nodes = 1, .depth = 0 },
                .len => blk: {
                    var s: Size = .{ .nodes = 1, .depth = 1 };
                    for (c.args) |a| {
                        s.nodes +|= sizes[a].nodes;
                        s.depth = @max(s.depth, 1 +| sizes[a].depth);
                    }
                    break :blk s;
                },
                .user => blk: {
                    const g = &l.fns.items[callees[i]];
                    var s: Size = .{ .nodes = g.base_nodes, .depth = g.depth };
                    for (c.args, 0..) |a, k| {
                        s.nodes +|= @max(g.uses[k], 1) *| sizes[a].nodes;
                        s.depth = @max(s.depth, (g.levels[k] orelse 0) +| sizes[a].depth);
                    }
                    s.depth +|= 1;
                    break :blk s;
                },
            },
        };
    }

    /// The nodes and depth of an expression outside a function's body
    /// (calls resolved by `typeExpr`).
    fn exprSize(l: *Loader, e: Expr, callees: []const u32) Error!Size {
        const sizes = try l.gpa.alloc(Size, e.nodes.len);
        defer l.gpa.free(sizes);
        for (e.nodes, 0..) |_, i| sizes[i] = l.nodeSize(e.nodes, sizes, @intCast(i), callees, false);
        return sizes[e.root()];
    }

    // ── kinds and intervals of expressions ───────────────────

    /// Step 2 for an expression outside a function's body: its calls
    /// resolved (defined before, arity, marked used), its literal operands,
    /// then its kinds (§6.1, §6.2) with `scope`. Returns the callees by
    /// node and the root's kind.
    fn typeExpr(l: *Loader, e: Expr, scope: *const Scope, constant: bool) Error!struct { callees: []u32, kind: Kind } {
        const callees = try l.arena.alloc(u32, e.nodes.len);
        @memset(callees, 0);
        for (e.nodes, 0..) |n, i| switch (n.data) {
            .call => |c| if (c.callee == .user) {
                callees[i] = try l.resolveCall(n.at, c.name, c.args.len);
            },
            .bin => |b| try l.literalOperands(e.nodes, n.at, b),
            else => {},
        };
        var typer: Typer = .{ .l = l, .scope = scope, .intervals = false, .constant = constant };
        const v = try runInterp(Typer, &typer, l, e, callees);
        return .{ .callees = callees, .kind = v.kind };
    }

    /// Step 4 for an expression: its 64-bit check (§6.5).
    fn checkIntervals(l: *Loader, e: Expr, callees: []const u32, scope: *const Scope) Error!TVal {
        var typer: Typer = .{ .l = l, .scope = scope, .intervals = true, .constant = false };
        return runInterp(Typer, &typer, l, e, callees);
    }

    /// The value of a constant integer expression (a capture's range end),
    /// after its 64-bit check.
    fn constValue(l: *Loader, e: Expr, callees: []const u32) Error!i64 {
        const empty: Scope = .empty;
        _ = try l.checkIntervals(e, callees, &empty);
        var c: Const = .{ .l = l };
        const v = try runInterp(Const, &c, l, e, callees);
        return v.int;
    }

    /// The program of conditions that follow each other (eval.zig).
    fn compile(l: *Loader, sources: []const Source, scope: *const Scope) Error!eval.Program {
        return compileConds(l, sources, scope);
    }

    // ── named patterns (rules.md §5.3) ───────────────────────

    fn patternDef(l: *Loader, d: *const syntax.PatternDef) Error!void {
        // 1. Its name.
        try l.define(d.name, d.at, .pattern, l.npats.items.len);
        // 2. Scope and kinds.
        var ps = try l.patternScope(d.body, null);
        defer ps.deinit(l.gpa);
        var scope: Scope = .empty;
        defer scope.deinit(l.gpa);
        for (ps.captures.items, 0..) |cap, k| {
            try scope.put(l.gpa, cap.name, .{ .kind = if (cap.integer) .int else .text, .source = .{ .capture = .{ .slot = @intCast(k), .absent = cap.absent } } });
        }
        const conds = try l.gpa.alloc(CondState, d.conds.len);
        defer l.gpa.free(conds);
        for (d.conds, conds) |c, *cs| {
            const e = switch (c.form) {
                .is => return l.invalid(c.at, "a named pattern's conditions are expressions: no is", .{}),
                .expr => |e| e,
            };
            const t = try l.typeExpr(e, &scope, false);
            if (t.kind != .cond) return l.invalid(c.at, "a condition is a comparison, in, has, not, and or or", .{});
            cs.* = .{ .expr = e, .callees = t.callees };
        }
        // The characters of its texts (§4.1).
        for (d.conds) |c| try l.textChars(c.at, c.otherwise);
        // 3. Size, at the definition (§7.6).
        var cond_nodes: u64 = 0;
        for (d.conds, conds) |c, cs| {
            const s = try l.exprSize(cs.expr, cs.callees);
            if (s.depth > limits.depth) return l.tooLarge(c.at, "a condition nested deeper than {d} levels", .{limits.depth});
            cond_nodes +|= s.nodes;
        }
        const own_bound = lenBound(d.body, d.conds);
        const sum = try l.patternSize(&ps, .{ .own_conds = d.conds.len > 0 });
        cond_nodes +|= sum.cond_nodes;
        if (cond_nodes > limits.condition_nodes) return l.tooLarge(d.at, "the conditions of {s} have more than {d} nodes", .{ d.name, limits.condition_nodes });
        for (d.conds) |c| try l.textLength(c.at, c.otherwise);
        // Its cost, as a use of its own (§7.8).
        try l.chargeUse(d.at, sum);
        // 4. Intervals.
        try l.patternIntervals(&ps);
        for (ps.captures.items) |cap| if (cap.integer) {
            const b = scope.getPtr(cap.name).?;
            b.lo = cap.lo;
            b.hi = cap.hi;
        };
        for (conds) |cs| _ = try l.checkIntervals(cs.expr, cs.callees, &scope);
        // 5. Ambiguity, and the template its uses copy.
        var b = try glushkov.Builder.init(l.gpa);
        defer b.deinit();
        const built = try l.buildPattern(&b, &ps);
        const template = try b.template(l.arena, built.root, built.capture_tags);
        var scratch = std.heap.ArenaAllocator.init(l.gpa);
        defer scratch.deinit();
        if (try b.finish(scratch.allocator(), built.root) == null) return l.invalid(d.body.at, "the pattern is ambiguous: some text has two readings", .{});
        // Compiled: its conditions, run by its markers.
        const sources = try l.gpa.alloc(Source, d.conds.len);
        defer l.gpa.free(sources);
        for (d.conds, conds, sources) |c, cs, *o| o.* = .{ .expr = cs.expr, .callees = cs.callees, .otherwise = c.otherwise };
        const progs = try l.compile(sources, &scope);
        const summary: Summary = .{
            .positions = sum.positions,
            .runs = sum.runs,
            .nodes = sum.nodes,
            .depth = sum.depth,
            .captures = sum.captures +| @intFromBool(d.conds.len > 0),
            .has_conds = d.conds.len > 0,
            .tagged = sum.tagged or d.conds.len > 0,
            .nullable = sum.nullable,
            .digits = sum.digits,
            .longest = sum.longest,
            .bound = minBound(sum.bound, own_bound),
            .cond_nodes = cond_nodes,
        };
        try l.npats.append(l.gpa, .{ .def = d, .order = l.order, .summary = summary, .template = template, .compiled = .{ .name = d.name, .conds = progs } });
    }

    // ── patterns ─────────────────────────────────────────────

    const Resolved = union(enum) {
        none,
        set: CharSet,
        pattern: u32,
    };

    const CaptureInfo = struct {
        name: []const u8,
        at: u32,
        node: u32,
        integer: bool,
        absent: bool,
        lo_callees: []u32 = &.{},
        hi_callees: []u32 = &.{},
        lo: i64 = 0,
        hi: i64 = 0,
    };

    const PatState = struct {
        pat: Pattern,
        resolved: []Resolved,
        captures: std.ArrayList(CaptureInfo) = .empty,

        fn deinit(ps: *PatState, gpa: Allocator) void {
            gpa.free(ps.resolved);
            ps.captures.deinit(gpa);
        }
    };

    /// Step 2 for a pattern (§8.2): its names, ranges, counts, captures and
    /// integer captures. `taken`: the names a capture can't have (the
    /// clause's binder names and earlier captures).
    fn patternScope(l: *Loader, pat: Pattern, taken: ?*const Scope) Error!PatState {
        const nodes = pat.nodes;
        var ps: PatState = .{ .pat = pat, .resolved = try l.gpa.alloc(Resolved, nodes.len) };
        errdefer ps.deinit(l.gpa);
        @memset(ps.resolved, .none);
        // Names, ranges and counts.
        for (nodes, 0..) |n, i| switch (n.data) {
            .ref => |name| {
                ps.resolved[i] = if (glushkov.builtin.byName(name)) |set| .{ .set = set } else blk: {
                    const ref = l.before(name) orelse return l.invalid(n.at, "{s} is not a character set or pattern defined before", .{name});
                    break :blk switch (ref.kind) {
                        .chars => .{ .set = l.charsets.items[ref.index] },
                        .pattern => .{ .pattern = ref.index },
                        .func => return l.invalid(n.at, "{s} is a function, not a character set or pattern", .{name}),
                    };
                };
            },
            .range => |r| ps.resolved[i] = .{ .set = try l.oneRange(n.at, r.lo, r.hi) },
            .count => |c| if (c.form == .range and numLess(c.m, c.n)) return l.invalid(n.at, "a count's upper end is below its lower end", .{}),
            else => {},
        };
        // Top-down: inside a repetition; inside an option or alternative.
        const ctx = try l.gpa.alloc(packed struct { rep: bool, absent: bool }, nodes.len);
        defer l.gpa.free(ctx);
        ctx[nodes.len - 1] = .{ .rep = false, .absent = false };
        var i = nodes.len;
        while (i > 0) {
            i -= 1;
            const c = ctx[i];
            var buf: [1]u32 = undefined;
            const kids = syntax.patternChildren(nodes[i], &buf);
            for (kids) |k| ctx[k] = switch (nodes[i].data) {
                .star, .count => .{ .rep = true, .absent = c.absent },
                .opt, .alt => .{ .rep = c.rep, .absent = true },
                else => c,
            };
        }
        // Bottom-up: what integer captures need.
        const info = try l.gpa.alloc(struct { nullable: bool, digits: bool }, nodes.len);
        defer l.gpa.free(info);
        for (nodes, 0..) |n, k| {
            info[k] = switch (n.data) {
                .lit => |t| .{ .nullable = t.len == 0, .digits = allDigits(t) },
                .range, .ref => switch (ps.resolved[k]) {
                    .set => |s| .{ .nullable = false, .digits = s.subsetOf(glushkov.builtin.digit) },
                    .pattern => |pi| .{ .nullable = l.npats.items[pi].summary.nullable, .digits = l.npats.items[pi].summary.digits },
                    .none => unreachable,
                },
                .seq => |parts| blk: {
                    var x: @TypeOf(info[0]) = .{ .nullable = true, .digits = true };
                    for (parts) |q| {
                        x.nullable = x.nullable and info[q].nullable;
                        x.digits = x.digits and info[q].digits;
                    }
                    break :blk x;
                },
                .alt => |parts| blk: {
                    var x: @TypeOf(info[0]) = .{ .nullable = false, .digits = true };
                    for (parts) |q| {
                        x.nullable = x.nullable or info[q].nullable;
                        x.digits = x.digits and info[q].digits;
                    }
                    break :blk x;
                },
                .opt, .star => |q| .{ .nullable = true, .digits = info[q].digits },
                .group => |q| info[q],
                .count => |c| .{ .nullable = info[c.child].nullable or c.n.value == @as(?u64, 0), .digits = info[c.child].digits },
                .capture => |c| info[c.child],
            };
        }
        // Captures and tagged named patterns.
        for (nodes, 0..) |n, k| switch (n.data) {
            .ref => if (ps.resolved[k] == .pattern and ctx[k].rep and l.npats.items[ps.resolved[k].pattern].summary.tagged) {
                return l.invalid(n.at, "a named pattern with captures or conditions can't stand in a repetition", .{});
            },
            .capture => |c| {
                if (ctx[k].rep) return l.invalid(n.at, "a capture can't stand in a repetition (write p for p*1, p? for p*0..1)", .{});
                for (ps.captures.items) |other| if (std.mem.eql(u8, other.name, c.name)) return l.invalid(n.at, "the capture {s} is bound twice", .{c.name});
                if (taken) |t| if (t.contains(c.name)) return l.invalid(n.at, "{s} is already bound in this clause", .{c.name});
                var cap: CaptureInfo = .{ .name = c.name, .at = n.at, .node = @intCast(k), .integer = c.range != null, .absent = ctx[k].absent };
                if (c.range) |r| {
                    if (!info[c.child].digits) return l.invalid(n.at, "an integer capture reads digits only", .{});
                    if (info[c.child].nullable) return l.invalid(n.at, "an integer capture doesn't accept the empty text", .{});
                    const empty: Scope = .empty;
                    const lo = try l.typeExpr(r.lo, &empty, true);
                    const hi = try l.typeExpr(r.hi, &empty, true);
                    if (lo.kind != .int or hi.kind != .int) return l.invalid(n.at, "a capture's range ends are integers", .{});
                    cap.lo_callees = lo.callees;
                    cap.hi_callees = hi.callees;
                }
                try ps.captures.append(l.gpa, cap);
            },
            else => {},
        };
        return ps;
    }

    fn oneRange(l: *Loader, at: u32, lo: []const u8, hi: []const u8) Error!CharSet {
        const r = try l.charRange(at, lo, hi);
        const ranges = try l.arena.alloc(glushkov.Range, 1);
        ranges[0] = r;
        return .{ .ranges = ranges };
    }

    const SizeOptions = struct {
        /// A named pattern with conditions of its own, at its definition
        /// (its own marker counts, §7.6).
        own_conds: bool = false,
    };

    const PatSize = struct {
        positions: u64,
        /// R of §7.8: the runs of each position's set, summed.
        runs: u64,
        nodes: u64,
        depth: u64,
        captures: u64,
        tagged: bool,
        nullable: bool,
        digits: bool,
        longest: ?u64,
        bound: ?u64,
        cond_nodes: u64,
    };

    /// Step 3 for a pattern (§7.1–§7.5): counts, positions, nodes,
    /// captures, digits of integer captures, depth. Returns its counts.
    fn patternSize(l: *Loader, ps: *const PatState, opts: SizeOptions) Error!PatSize {
        const nodes = ps.pat.nodes;
        for (nodes) |n| if (n.data == .count) {
            const c = n.data.count;
            if (c.n.capped(limits.count + 1) > limits.count or c.m.capped(limits.count + 1) > limits.count) {
                return l.tooLarge(n.at, "a count is at most {d}", .{limits.count});
            }
        };
        const s = try l.gpa.alloc(PatSize, nodes.len);
        defer l.gpa.free(s);
        var cap_index: usize = 0;
        for (nodes, 0..) |n, k| {
            s[k] = switch (n.data) {
                .lit => |t| blk: {
                    const cps = codePoints(t);
                    break :blk .{ .positions = cps, .runs = cps, .nodes = 1 + cps, .depth = 0, .captures = 0, .tagged = false, .nullable = cps == 0, .digits = allDigits(t), .longest = cps, .bound = cps, .cond_nodes = 0 };
                },
                .range, .ref => switch (ps.resolved[k]) {
                    // A set counts its maximal runs (§7.8): its ranges,
                    // merged when its definition was read.
                    .set => |set| .{ .positions = 1, .runs = set.ranges.len, .nodes = 1, .depth = 0, .captures = 0, .tagged = false, .nullable = false, .digits = set.subsetOf(glushkov.builtin.digit), .longest = 1, .bound = 1, .cond_nodes = 0 },
                    .pattern => |pi| blk: {
                        const sm = l.npats.items[pi].summary;
                        break :blk .{ .positions = sm.positions, .runs = sm.runs, .nodes = sm.nodes, .depth = sm.depth +| 1, .captures = sm.captures, .tagged = sm.tagged, .nullable = sm.nullable, .digits = sm.digits, .longest = sm.longest, .bound = sm.bound, .cond_nodes = sm.cond_nodes };
                    },
                    .none => unreachable,
                },
                .seq, .alt => |parts| blk: {
                    const is_seq = n.data == .seq;
                    var x: PatSize = .{ .positions = 0, .runs = 0, .nodes = 1, .depth = 0, .captures = 0, .tagged = false, .nullable = is_seq, .digits = true, .longest = 0, .bound = 0, .cond_nodes = 0 };
                    for (parts) |q| {
                        const y = s[q];
                        x.positions +|= y.positions;
                        x.runs +|= y.runs;
                        x.nodes +|= y.nodes;
                        x.depth = @max(x.depth, y.depth);
                        x.captures +|= y.captures;
                        x.tagged = x.tagged or y.tagged;
                        x.nullable = if (is_seq) x.nullable and y.nullable else x.nullable or y.nullable;
                        x.digits = x.digits and y.digits;
                        x.longest = if (is_seq) addOpt(x.longest, y.longest) else maxOpt(x.longest, y.longest);
                        x.bound = if (is_seq) addOpt(x.bound, y.bound) else maxOpt(x.bound, y.bound);
                        x.cond_nodes +|= y.cond_nodes;
                    }
                    break :blk x;
                },
                .opt => |q| blk: {
                    var x = s[q];
                    x.nodes +|= 1;
                    x.nullable = true;
                    break :blk x;
                },
                .star => |q| blk: {
                    var x = s[q];
                    x.nodes +|= 1;
                    x.nullable = true;
                    const empty = s[q].longest == @as(?u64, 0);
                    x.longest = if (empty) 0 else null;
                    x.bound = if (empty) 0 else null;
                    break :blk x;
                },
                .group => |q| blk: {
                    var x = s[q];
                    x.depth +|= 1;
                    break :blk x;
                },
                .count => |c| blk: {
                    const y = s[c.child];
                    const nn = c.n.capped(limits.count);
                    const m = c.m.capped(limits.count);
                    var x = y;
                    x.nullable = y.nullable or nn == 0;
                    switch (c.form) {
                        .exact, .range => {
                            x.positions = m *| y.positions;
                            x.runs = m *| y.runs;
                            x.nodes = 1 +| (m *| y.nodes) +| (m - nn);
                            x.captures = m *| y.captures;
                            x.cond_nodes = m *| y.cond_nodes;
                            x.longest = if (m == 0) 0 else mulOpt(m, y.longest);
                            x.bound = if (m == 0) 0 else mulOpt(m, y.bound);
                        },
                        .open => {
                            x.positions = (nn +| 1) *| y.positions;
                            x.runs = (nn +| 1) *| y.runs;
                            x.nodes = 1 +| (nn *| y.nodes) +| 1 +| y.nodes;
                            x.captures = (nn +| 1) *| y.captures;
                            x.cond_nodes = (nn +| 1) *| y.cond_nodes;
                            const empty = y.longest == @as(?u64, 0);
                            x.longest = if (empty) 0 else null;
                            x.bound = if (empty) 0 else null;
                        },
                    }
                    break :blk x;
                },
                .capture => |c| blk: {
                    var x = s[c.child];
                    x.nodes +|= 1;
                    x.captures +|= 1;
                    x.tagged = true;
                    var depth = x.depth;
                    if (c.range) |r| {
                        const cap = ps.captures.items[cap_index];
                        if (s[c.child].longest == null or s[c.child].longest.? > limits.integer_digits) {
                            return l.tooLarge(n.at, "an integer capture has at most {d} digits", .{limits.integer_digits});
                        }
                        // Its ends count as condition nodes (§7.4), before
                        // anything is evaluated.
                        const lo = try l.exprSize(r.lo, cap.lo_callees);
                        const hi = try l.exprSize(r.hi, cap.hi_callees);
                        depth = @max(depth, lo.depth, hi.depth);
                        x.cond_nodes +|= lo.nodes +| hi.nodes;
                    }
                    cap_index += 1;
                    x.depth = depth +| 1;
                    break :blk x;
                },
            };
        }
        const root = s[nodes.len - 1];
        const tagged = root.tagged or opts.own_conds;
        const max_positions: u64 = if (tagged) limits.tagged_positions else limits.positions;
        const at = ps.pat.at;
        if (root.positions > max_positions) return l.tooLarge(at, "a pattern{s} has at most {d} positions", .{ if (tagged) " with captures or named patterns with conditions" else "", max_positions });
        if (root.nodes > limits.pattern_nodes) return l.tooLarge(at, "a pattern has at most {d} nodes", .{limits.pattern_nodes});
        if (root.captures +| @intFromBool(opts.own_conds) > limits.captures) return l.tooLarge(at, "a pattern has at most {d} captures", .{limits.captures});
        if (root.depth > limits.depth) return l.tooLarge(at, "a pattern nested deeper than {d} levels", .{limits.depth});
        return root;
    }

    /// Step 4 for a pattern: its integer captures' ranges, evaluated, fit
    /// 64 bits and not empty.
    fn patternIntervals(l: *Loader, ps: *PatState) Error!void {
        for (ps.captures.items) |*cap| {
            if (!cap.integer) continue;
            const r = ps.pat.nodes[cap.node].data.capture.range.?;
            cap.lo = try l.constValue(r.lo, cap.lo_callees);
            cap.hi = try l.constValue(r.hi, cap.hi_callees);
            if (cap.lo > cap.hi) return l.invalid(cap.at, "the capture's range is empty", .{});
        }
    }

    const Built = struct { root: u32, capture_tags: []const u32 };

    /// The expansion of a pattern (§5.5), built bottom-up; the parts in a
    /// repetition of zero copies are not built.
    fn buildPattern(l: *Loader, b: *glushkov.Builder, ps: *const PatState) Error!Built {
        const nodes = ps.pat.nodes;
        const live = try l.gpa.alloc(bool, nodes.len);
        defer l.gpa.free(live);
        live[nodes.len - 1] = true;
        var i = nodes.len;
        while (i > 0) {
            i -= 1;
            var buf: [1]u32 = undefined;
            const zero = nodes[i].data == .count and nodes[i].data.count.m.value == @as(?u64, 0);
            for (syntax.patternChildren(nodes[i], &buf)) |k| live[k] = live[i] and !zero;
        }
        const frags = try l.gpa.alloc(u32, nodes.len);
        defer l.gpa.free(frags);
        var parts_buf: std.ArrayList(u32) = .empty;
        defer parts_buf.deinit(l.gpa);
        const capture_tags = try l.arena.alloc(u32, ps.captures.items.len);
        var cap_index: u32 = 0;
        for (nodes, 0..) |n, k| {
            if (!live[k]) {
                if (n.data == .capture) cap_index += 1;
                continue;
            }
            frags[k] = switch (n.data) {
                .lit => |t| blk: {
                    parts_buf.clearRetainingCapacity();
                    var it = std.unicode.Utf8View.initUnchecked(t).iterator();
                    while (it.nextCodepoint()) |cp| {
                        const one = try l.arena.alloc(glushkov.Range, 1);
                        one[0] = .{ .lo = cp, .hi = cp };
                        try parts_buf.append(l.gpa, try b.atom(.{ .ranges = one }));
                    }
                    break :blk try b.seqOf(parts_buf.items);
                },
                .range, .ref => switch (ps.resolved[k]) {
                    .set => |set| try b.atom(set),
                    .pattern => |pi| blk: {
                        const np = &l.npats.items[pi];
                        const inst = try b.instantiate(&np.template);
                        if (!np.summary.has_conds) break :blk inst[0];
                        const caps = try l.arena.alloc(u32, np.template.capture_tags.len);
                        for (np.template.capture_tags, caps) |t, *o| o.* = t + inst[1];
                        break :blk try b.tag(inst[0], .{ .marker = .{ .pattern = pi, .captures = caps } });
                    },
                    .none => unreachable,
                },
                .seq, .alt => |parts| blk: {
                    parts_buf.clearRetainingCapacity();
                    for (parts) |q| try parts_buf.append(l.gpa, frags[q]);
                    break :blk if (n.data == .seq) try b.seqOf(parts_buf.items) else try b.altOf(parts_buf.items);
                },
                .opt => |q| try b.opt(frags[q]),
                .star => |q| try b.star(frags[q]),
                .group => |q| frags[q],
                .count => |c| try countFrag(b, frags[c.child], c),
                .capture => |c| blk: {
                    const cap = ps.captures.items[cap_index];
                    capture_tags[cap_index] = b.tagCount();
                    const f = try b.tag(frags[c.child], .{ .capture = .{ .range = if (cap.integer) .{ cap.lo, cap.hi } else null, .top = cap_index } });
                    cap_index += 1;
                    break :blk f;
                },
            };
        }
        return .{ .root = frags[nodes.len - 1], .capture_tags = capture_tags };
    }

    fn countFrag(b: *glushkov.Builder, child: u32, c: PNode.Count) Error!u32 {
        const n: u32 = @intCast(c.n.value.?);
        const m: u32 = @intCast(c.m.value.?);
        if (m == 0 and c.form != .open) return b.empty();
        // Copies: the child itself first, then fresh ones.
        var used = false;
        const S = struct {
            fn next(bb: *glushkov.Builder, ch: u32, u: *bool) Error!u32 {
                if (!u.*) {
                    u.* = true;
                    return ch;
                }
                return bb.clone(ch);
            }
        };
        var parts: std.ArrayList(u32) = .empty;
        defer parts.deinit(b.gpa);
        var k: u32 = 0;
        while (k < n) : (k += 1) try parts.append(b.gpa, try S.next(b, child, &used));
        switch (c.form) {
            .exact => {},
            .open => try parts.append(b.gpa, try b.star(try S.next(b, child, &used))),
            .range => if (m > n) {
                // n copies, then m − n copies nested in options: p (p (p)?)?
                const copies = try b.gpa.alloc(u32, m - n);
                defer b.gpa.free(copies);
                for (copies) |*cp| cp.* = try S.next(b, child, &used);
                var t = try b.opt(copies[copies.len - 1]);
                var j = copies.len - 1;
                while (j > 0) {
                    j -= 1;
                    t = try b.opt(try b.seq(copies[j], t));
                }
                try parts.append(b.gpa, t);
            },
        }
        return b.seqOf(parts.items);
    }

    // ── types with rules (rules.md §4, §8.2) ─────────────────

    fn typeDef(l: *Loader, def: *schema.Def) Error!void {
        const first = !(try l.types.fetchPut(l.gpa, def.name, {}) != null);
        if (l.options.runner and !first) return l.invalid(def.at, "{s} is defined twice", .{def.name});
        const rule = def.lang_syntax orelse return;
        var tc: TypeCheck = .{ .l = l, .def = def, .rule = rule };
        defer tc.deinit();
        try tc.run();
    }
};

const CondState = struct { expr: Expr, callees: []u32 };

/// The checks of one type's rule, step by step (§8.2).
const TypeCheck = struct {
    l: *Loader,
    def: *schema.Def,
    rule: *const syntax.Rule,
    variant: *const schema.VariantType = undefined,
    clauses: std.ArrayList(ClauseState) = .empty,

    const ClauseState = struct {
        clause: *const syntax.Clause,
        case: ?*const schema.CaseDecl = null,
        /// Binder slots and the names they bind.
        slots: std.ArrayList(eval.BinderSlot) = .empty,
        scope: Scope = .empty,
        conds: std.ArrayList(CState) = .empty,
        /// For a tag clause.
        tag: ?Loader.PatState = null,
        captures: std.ArrayList(bool) = .empty,
    };

    const CState = union(enum) {
        is: struct { binder: u32, ps: Loader.PatState, first_capture: u32 },
        expr: CondState,
    };

    fn deinit(t: *TypeCheck) void {
        const gpa = t.l.gpa;
        for (t.clauses.items) |*c| {
            c.slots.deinit(gpa);
            c.scope.deinit(gpa);
            for (c.conds.items) |*cs| if (cs.* == .is) cs.is.ps.deinit(gpa);
            c.conds.deinit(gpa);
            if (c.tag) |*ps| ps.deinit(gpa);
            c.captures.deinit(gpa);
        }
        t.clauses.deinit(gpa);
    }

    fn run(t: *TypeCheck) Error!void {
        try t.place();
        try t.scopeAndKinds();
        try t.size();
        try t.intervals();
        const compiled = try t.patterns();
        try t.examples();
        t.def.lang_rule = compiled;
    }

    // 1. Place.
    fn place(t: *TypeCheck) Error!void {
        const l = t.l;
        const def = t.def;
        const rule = t.rule;
        if (def.body.kind != .variant) return l.invalid(rule.at, "a rule stands only on a variant written directly as the type", .{});
        if (def.params.len > 0) return l.invalid(rule.at, "a rule stands only on a type without parameters", .{});
        // Only in the batch runner, which loads a file with unknown types
        // (Appendix A): a type with a rule needs its shape.
        if (try namesUnknown(l.gpa, def)) return l.invalid(def.at, "{s} has a rule, and its shape names a type the file doesn't define", .{def.name});
        if (rule.clauses.len == 0) return l.invalid(rule.at, "a rule has at least one clause (where …)", .{});
        var ok = false;
        var bad = false;
        for (rule.examples) |ex| {
            if (ex.ok) ok = true else bad = true;
        }
        if (!ok) return l.invalid(rule.at, "a rule has at least one ok example", .{});
        if (!bad) return l.invalid(rule.at, "a rule has at least one bad example", .{});
        t.variant = def.body.kind.variant;
        var tag_clauses: usize = 0;
        for (rule.clauses) |*cl| {
            var cs: ClauseState = .{ .clause = cl };
            switch (cl.form) {
                .tag => {
                    tag_clauses += 1;
                    if (tag_clauses > 1) return l.invalid(cl.at, "a type has at most one tag clause", .{});
                },
                .case => |c| {
                    const root = c.binder.nodes[c.binder.root()];
                    const case = for (t.variant.alts) |*a| {
                        if (a.* == .case and std.mem.eql(u8, a.case.tag, root.tag)) break &a.case;
                    } else return l.invalid(root.at, "{s} is not a case written in the variant", .{root.tag});
                    for (t.clauses.items) |other| if (other.case == case) return l.invalid(root.at, "two clauses for the case {s}", .{root.tag});
                    cs.case = case;
                    try t.binder(&cs, c.binder);
                },
            }
            try t.clauses.append(l.gpa, cs);
        }
    }

    /// A binder fits its case (§4.2): one sub per argument; a name for a
    /// `String`, `Bytes` or number argument; `_` for any; a nested binder
    /// for a type defined directly as a closed variant of one case.
    fn binder(t: *TypeCheck, cs: *ClauseState, b: syntax.Binder) Error!void {
        const l = t.l;
        const nodes = b.nodes;
        const Assigned = struct { args: []const *schema.Expr, path: []const u32 };
        const assigned = try l.gpa.alloc(Assigned, nodes.len);
        defer l.gpa.free(assigned);
        assigned[nodes.len - 1] = .{ .args = cs.case.?.args, .path = &.{} };
        var i = nodes.len;
        while (i > 0) {
            i -= 1;
            const n = nodes[i];
            const a = assigned[i];
            if (n.subs.len != a.args.len) return l.invalid(n.at, "{s} has {d} argument{s}: the binder names {d}", .{ n.tag, a.args.len, if (a.args.len == 1) "" else "s", n.subs.len });
            for (n.subs, a.args, 0..) |sub, arg, k| {
                const path = try l.arena.alloc(u32, a.path.len + 1);
                @memcpy(path[0..a.path.len], a.path);
                path[a.path.len] = @intCast(k);
                switch (sub) {
                    .skip => {},
                    .name => |nm| {
                        const kind = bindable(arg) orelse return l.invalid(nm.at, "{s} names an argument of a type a rule can't read: skip it with _", .{nm.name});
                        if (cs.scope.contains(nm.name)) return l.invalid(nm.at, "the binder binds {s} twice", .{nm.name});
                        const range = intRange(arg);
                        try cs.scope.put(l.gpa, nm.name, .{ .kind = kind, .lo = range[0], .hi = range[1], .source = .{ .binder = @intCast(cs.slots.items.len) } });
                        try cs.slots.append(l.gpa, .{ .path = path, .kind = kind });
                    },
                    .nested => |ni| {
                        const inner = nodes[ni];
                        const case = singleCase(arg, inner.tag) orelse return l.invalid(inner.at, "{s} binds a type defined directly as a closed variant whose one case is {s}", .{ inner.tag, inner.tag });
                        assigned[ni] = .{ .args = case.args, .path = path };
                    },
                }
            }
        }
    }

    // 2. Scope and kinds.
    fn scopeAndKinds(t: *TypeCheck) Error!void {
        const l = t.l;
        for (t.clauses.items) |*cs| switch (cs.clause.form) {
            .tag => |tc| cs.tag = try l.patternScope(tc.pattern, null),
            .case => |c| for (c.conds) |cond| switch (cond.form) {
                .is => |is| {
                    const b = cs.scope.get(is.name) orelse return l.invalid(is.name_at, "{s} is not bound by the binder", .{is.name});
                    if (b.source != .binder or b.kind != .text) return l.invalid(is.name_at, "is stands only on a binder name of a String", .{});
                    const ps = try l.patternScope(is.pattern, &cs.scope);
                    const first: u32 = @intCast(cs.captures.items.len);
                    for (ps.captures.items) |cap| {
                        const slot: u32 = @intCast(cs.captures.items.len);
                        try cs.captures.append(l.gpa, cap.integer);
                        try cs.scope.put(l.gpa, cap.name, .{ .kind = if (cap.integer) .int else .text, .source = .{ .capture = .{ .slot = slot, .absent = cap.absent } } });
                    }
                    try cs.conds.append(l.gpa, .{ .is = .{ .binder = b.source.binder, .ps = ps, .first_capture = first } });
                },
                .expr => |e| {
                    const ty = try l.typeExpr(e, &cs.scope, false);
                    if (ty.kind != .cond) return l.invalid(cond.at, "a condition is a comparison, in, has, not, and or or", .{});
                    try cs.conds.append(l.gpa, .{ .expr = .{ .expr = e, .callees = ty.callees } });
                },
            },
        };
        // The characters of its texts, the `by` and each `otherwise` (§4.1).
        try l.textChars(t.rule.at, t.rule.by);
        for (t.rule.clauses) |cl| switch (cl.form) {
            .tag => |tc| try l.textChars(cl.at, tc.otherwise),
            .case => |c| for (c.conds) |cond| try l.textChars(cond.at, cond.otherwise),
        };
    }

    // 3. Size.
    fn size(t: *TypeCheck) Error!void {
        const l = t.l;
        // The uses (each `is` and tag clause) and their sizes, counted in
        // the load cost last (§8.2 step 3, §7.8).
        var uses: std.ArrayList(struct { at: u32, size: Loader.PatSize }) = .empty;
        defer uses.deinit(l.gpa);
        for (t.clauses.items) |*cs| switch (cs.clause.form) {
            .tag => |tc| {
                const s = try l.patternSize(&cs.tag.?, .{});
                if (s.cond_nodes > limits.condition_nodes) return l.tooLarge(cs.clause.at, "the clause's conditions have more than {d} nodes", .{limits.condition_nodes});
                try uses.append(l.gpa, .{ .at = tc.pattern.at, .size = s });
            },
            .case => |c| {
                const bd = blk: {
                    const depths = try l.gpa.alloc(u32, c.binder.nodes.len);
                    defer l.gpa.free(depths);
                    var best: u32 = 0;
                    for (c.binder.nodes, 0..) |bn, idx| {
                        var md: u32 = 0;
                        for (bn.subs) |s| if (s == .nested) {
                            md = @max(md, depths[s.nested] + 1);
                        };
                        depths[idx] = md;
                        best = @max(best, md);
                    }
                    break :blk best;
                };
                if (bd > limits.depth) return l.tooLarge(cs.clause.at, "binder nested deeper than {d} levels", .{limits.depth});
                var nodes: u64 = 0;
                var is_count: usize = 0;
                for (cs.conds.items, c.conds) |st, cond| switch (st) {
                    .is => |is| {
                        is_count += 1;
                        if (is_count > limits.is_per_clause) return l.tooLarge(cond.at, "more than {d} 'is' conditions in one clause", .{limits.is_per_clause});
                        const s = try l.patternSize(&is.ps, .{});
                        nodes +|= s.cond_nodes;
                        try uses.append(l.gpa, .{ .at = cond.form.is.pattern.at, .size = s });
                    },
                    .expr => |e| {
                        const s = try l.exprSize(e.expr, e.callees);
                        if (s.depth > limits.depth) return l.tooLarge(cond.at, "a condition nested deeper than {d} levels", .{limits.depth});
                        nodes +|= s.nodes;
                    },
                };
                if (nodes > limits.condition_nodes) return l.tooLarge(cs.clause.at, "the clause's conditions have more than {d} nodes", .{limits.condition_nodes});
            },
        };
        var oks: usize = 0;
        var bads: usize = 0;
        for (t.rule.examples) |ex| {
            if (ex.ok) oks += 1 else bads += 1;
        }
        if (oks > limits.examples or bads > limits.examples) return l.tooLarge(t.rule.at, "a rule has at most {d} examples of each kind", .{limits.examples});
        // The length of its texts (§4.1).
        try l.textLength(t.rule.at, t.rule.by);
        for (t.rule.clauses) |cl| switch (cl.form) {
            .tag => |tc| try l.textLength(cl.at, tc.otherwise),
            .case => |c| for (c.conds) |cond| try l.textLength(cond.at, cond.otherwise),
        };
        // The cost of each use, in source order (§7.8).
        for (uses.items) |u| try l.chargeUse(u.at, u.size);
    }

    // 4. Intervals.
    fn intervals(t: *TypeCheck) Error!void {
        const l = t.l;
        for (t.clauses.items) |*cs| {
            if (cs.tag) |*ps| try l.patternIntervals(ps);
            for (cs.conds.items) |*st| switch (st.*) {
                .is => |*is| {
                    try l.patternIntervals(&is.ps);
                    for (is.ps.captures.items) |cap| if (cap.integer) {
                        const b = cs.scope.getPtr(cap.name).?;
                        b.lo = cap.lo;
                        b.hi = cap.hi;
                    };
                },
                .expr => |e| _ = try l.checkIntervals(e.expr, e.callees, &cs.scope),
            };
        }
    }

    // 5. Patterns: ambiguity, and a tag clause's tags. Compiles the rule.
    fn patterns(t: *TypeCheck) Error!*eval.TypeRule {
        const l = t.l;
        const out = try l.arena.create(eval.TypeRule);
        var cases: std.ArrayList(eval.CaseRule) = .empty;
        var tag_rule: ?eval.TagRule = null;
        for (t.clauses.items) |*cs| switch (cs.clause.form) {
            .tag => |tc| {
                const a = try t.automaton(&cs.tag.?);
                if (!a.acceptsOnlyTags()) return l.invalid(tc.pattern.at, "a tag clause's pattern accepts only tags: [A-Z][A-Za-z0-9_]*, never the empty text", .{});
                tag_rule = .{ .automaton = a, .otherwise = tc.otherwise };
            },
            .case => |c| {
                var conds: std.ArrayList(eval.CondRule) = .empty;
                // Expressions that follow each other are one program.
                var group: std.ArrayList(Source) = .empty;
                defer group.deinit(l.gpa);
                for (cs.conds.items, c.conds) |*st, cond| switch (st.*) {
                    .is => |*is| {
                        if (group.items.len > 0) try conds.append(l.arena, .{ .expr = try l.compile(group.items, &cs.scope) });
                        group.clearRetainingCapacity();
                        const a = try t.automaton(&is.ps);
                        const slots = try l.arena.alloc(u32, is.ps.captures.items.len);
                        for (slots, 0..) |*s, k| s.* = is.first_capture + @as(u32, @intCast(k));
                        const bound = minBound((try l.patternSize(&is.ps, .{})).bound, lenBound(is.ps.pat, c.conds));
                        try conds.append(l.arena, .{ .is = .{ .binder = is.binder, .automaton = a, .bound = bound, .otherwise = cond.otherwise, .capture_slots = slots } });
                    },
                    .expr => |e| try group.append(l.gpa, .{ .expr = e.expr, .callees = e.callees, .otherwise = cond.otherwise }),
                };
                if (group.items.len > 0) try conds.append(l.arena, .{ .expr = try l.compile(group.items, &cs.scope) });
                const root = c.binder.nodes[c.binder.root()];
                try cases.append(l.arena, .{
                    .tag = root.tag,
                    .binders = try l.arena.dupe(eval.BinderSlot, cs.slots.items),
                    .conds = conds.items,
                    .captures = try l.arena.dupe(bool, cs.captures.items),
                });
            },
        };
        out.* = .{ .by = t.rule.by, .tag = tag_rule, .cases = cases.items, .file = undefined };
        try l.pending.append(l.gpa, .{ .rule = out });
        return out;
    }

    fn automaton(t: *TypeCheck, ps: *const Loader.PatState) Error!glushkov.Automaton {
        const l = t.l;
        var b = try glushkov.Builder.init(l.gpa);
        defer b.deinit();
        const built = try l.buildPattern(&b, ps);
        var a = (try b.finish(l.arena, built.root)) orelse return l.invalid(ps.pat.at, "the pattern is ambiguous: some text has two readings", .{});
        a.dfa = try a.determinize(l.arena, l.gpa);
        return a;
    }

    // 6. Examples: each a value of the type's shape (§4.4), not run (§10).
    fn examples(t: *TypeCheck) Error!void {
        const l = t.l;
        var scratch = std.heap.ArenaAllocator.init(l.gpa);
        defer scratch.deinit();
        for (t.rule.examples) |ex| {
            _ = scratch.reset(.retain_capacity);
            var d: errors.Diagnostic = .{};
            _ = decoding.decode(scratch.allocator(), t.def, ex.value, .{ .diagnostic = &d, .rules = false }) catch |e| switch (e) {
                error.OutOfMemory => return error.OutOfMemory,
                error.Haus => return l.invalid(ex.at, "the example is not a value of {s}'s shape ({s}: {s})", .{ t.def.name, @tagName(d.code), d.message() }),
            };
        }
    }
};

// ── helpers ──────────────────────────────────────────────────

/// Whether the shape of `def`, through the types it names, names a type
/// that isn't resolved (an unknown type, which only the batch runner
/// loads).
pub fn namesUnknown(gpa: Allocator, def: *const schema.Def) Allocator.Error!bool {
    var work: std.ArrayList(*const schema.Expr) = .empty;
    defer work.deinit(gpa);
    var seen: std.AutoHashMapUnmanaged(*const schema.Def, void) = .empty;
    defer seen.deinit(gpa);
    try seen.put(gpa, def, {});
    try work.append(gpa, def.body);
    while (work.pop()) |e| switch (e.kind) {
        .param => {},
        .paren => |inner| try work.append(gpa, inner),
        .name => |n| {
            switch (n.ref) {
                .unresolved => return true,
                .def => |d| if (!(try seen.getOrPut(gpa, d)).found_existing) try work.append(gpa, d.body),
                else => {},
            }
            try work.appendSlice(gpa, n.args);
        },
        .record => |rec| for (rec.members) |m| switch (m) {
            .field => |f| try work.append(gpa, f.type),
            .spread => |s| if (s.ref == .def and !(try seen.getOrPut(gpa, s.ref.def)).found_existing) try work.append(gpa, s.ref.def.body),
        },
        .variant => |vt| for (vt.alts) |a| switch (a) {
            .case => |cd| try work.appendSlice(gpa, cd.args),
            .spread => |s| if (s.ref == .def and !(try seen.getOrPut(gpa, s.ref.def)).found_existing) try work.append(gpa, s.ref.def.body),
        },
    };
    return false;
}

fn paramIndex(d: *const syntax.FnDef, name: []const u8) ?usize {
    for (d.params, 0..) |prm, i| if (std.mem.eql(u8, prm.name, name)) return i;
    return null;
}

fn oneCodePoint(t: []const u8) ?u21 {
    if (t.len == 0) return null;
    const n = std.unicode.utf8ByteSequenceLength(t[0]) catch return null;
    if (n != t.len) return null;
    return std.unicode.utf8Decode(t) catch null;
}

fn codePoints(t: []const u8) u64 {
    var n: u64 = 0;
    for (t) |c| {
        if ((c & 0xC0) != 0x80) n += 1;
    }
    return n;
}

fn allDigits(t: []const u8) bool {
    for (t) |c| if (c < '0' or c > '9') return false;
    return true;
}

/// a < b, for numbers of any length.
fn numLess(a: Num, b: Num) bool {
    if (a.digits.len != b.digits.len) return a.digits.len < b.digits.len;
    return std.mem.order(u8, a.digits, b.digits) == .lt;
}

fn addOpt(a: ?u64, b: ?u64) ?u64 {
    return if (a != null and b != null) a.? +| b.? else null;
}

fn maxOpt(a: ?u64, b: ?u64) ?u64 {
    return if (a != null and b != null) @max(a.?, b.?) else null;
}

fn mulOpt(m: u64, a: ?u64) ?u64 {
    return if (a) |x| m *| x else null;
}

fn minBound(a: ?u64, b: ?u64) ?u64 {
    if (a == null) return b;
    if (b == null) return a;
    return @min(a.?, b.?);
}

/// A `len` bound (§9.2): a condition written exactly `len(c) <= n`, with
/// `c` the capture that is the whole pattern (`{c: …}`). The smallest.
fn lenBound(pat: Pattern, conds: []const syntax.Cond) ?u64 {
    const root = pat.nodes[pat.root()];
    if (root.data != .capture) return null;
    const name = root.data.capture.name;
    var best: ?u64 = null;
    for (conds) |c| {
        const e = switch (c.form) {
            .expr => |e| e,
            .is => continue,
        };
        const top = e.nodes[e.root()];
        if (top.data != .cmp or top.data.cmp.op != .le) continue;
        const lhs = e.nodes[top.data.cmp.l];
        const rhs = e.nodes[top.data.cmp.r];
        if (lhs.data != .call or lhs.data.call.callee != .len or lhs.data.call.args.len != 1) continue;
        const arg = e.nodes[lhs.data.call.args[0]];
        if (arg.data != .name or !std.mem.eql(u8, arg.data.name, name)) continue;
        if (rhs.data != .num) continue;
        best = minBound(best, rhs.data.num.value orelse std.math.maxInt(u64));
    }
    return best;
}

/// The kind of a binder name of an argument written as `String`, `Bytes`
/// or a number type of the prelude, in parentheses or not (§4.2, §6.1).
fn bindable(arg: *const schema.Expr) ?Kind {
    const e = arg.strip();
    if (e.kind != .name or e.kind.name.args.len != 0) return null;
    return switch (e.kind.name.ref) {
        .builtin => |b| switch (b) {
            .String => .text,
            .Bytes => .bytes,
            .Int8, .Int16, .Int32, .Int64, .UInt8, .UInt16, .UInt32 => .int,
            .Int => .n_int,
            .UInt64 => .n_uint64,
            .Decimal => .n_decimal,
            .Float32 => .n_f32,
            .Float64 => .n_f64,
            else => null,
        },
        else => null,
    };
}

fn intRange(arg: *const schema.Expr) [2]i128 {
    const e = arg.strip();
    if (e.kind != .name or e.kind.name.ref != .builtin) return .{ 0, 0 };
    return switch (e.kind.name.ref.builtin) {
        .Int8 => .{ -(1 << 7), (1 << 7) - 1 },
        .Int16 => .{ -(1 << 15), (1 << 15) - 1 },
        .Int32 => .{ -(1 << 31), (1 << 31) - 1 },
        .Int64 => .{ -(1 << 63), (1 << 63) - 1 },
        .UInt8 => .{ 0, (1 << 8) - 1 },
        .UInt16 => .{ 0, (1 << 16) - 1 },
        .UInt32 => .{ 0, (1 << 32) - 1 },
        else => .{ 0, 0 },
    };
}

/// The one case of a type name defined directly as a closed variant with
/// exactly one case (spreads resolved), whose tag is `tag` (§4.2).
fn singleCase(arg: *const schema.Expr, tag: []const u8) ?*const schema.Case {
    const e = arg.strip();
    if (e.kind != .name or e.kind.name.args.len != 0 or e.kind.name.ref != .def) return null;
    const d = e.kind.name.ref.def;
    if (d.params.len != 0 or d.prelude != .none or d.body.kind != .variant) return null;
    const vt = d.body.kind.variant;
    if (!vt.closed or vt.cases.len != 1 or !std.mem.eql(u8, vt.cases[0].tag, tag)) return null;
    return &vt.cases[0];
}

// ── the interpreter ──────────────────────────────────────────

/// Runs the abstract interpretation `D` over an expression outside a
/// function's body, entering calls with a stack of frames (no recursion)
/// and memoizing each call by its callee and what `D` knows of its
/// arguments (§6.4). A `D` with `known` and `entered` keeps what it learns
/// of a function past this expression: `known` gives a call's value
/// without entering the body, `entered` is told the body's value at its
/// call.
fn runInterp(comptime D: type, d: *D, l: *Loader, e: Expr, callees: []const u32) Error!D.Val {
    const Frame = struct {
        func: ?u32,
        expr: Expr,
        callees: []const u32,
        env: []D.Val,
        vals: []D.Val,
        pc: u32,
        key: []u8,
    };
    const gpa = l.gpa;
    var memo: std.StringHashMapUnmanaged(D.Val) = .empty;
    var frames: std.ArrayList(Frame) = .empty;
    defer {
        var it = memo.keyIterator();
        while (it.next()) |k| gpa.free(k.*);
        memo.deinit(gpa);
        for (frames.items) |f| {
            gpa.free(f.env);
            gpa.free(f.vals);
            gpa.free(f.key);
        }
        frames.deinit(gpa);
    }
    try frames.append(gpa, .{ .func = null, .expr = e, .callees = callees, .env = try gpa.alloc(D.Val, 0), .vals = try gpa.alloc(D.Val, e.nodes.len), .pc = 0, .key = try gpa.alloc(u8, 0) });
    var key_buf: std.ArrayList(u8) = .empty;
    defer key_buf.deinit(gpa);
    outer: while (true) {
        const f = &frames.items[frames.items.len - 1];
        while (f.pc < f.expr.nodes.len) {
            const n = f.expr.nodes[f.pc];
            if (n.data == .call and n.data.call.callee == .user) {
                const callee = f.callees[f.pc];
                const call = n.data.call;
                for (call.args) |a| try d.callArgs(n.at, f.vals[a .. a + 1]);
                if (@hasDecl(D, "known")) {
                    if (try d.known(n.at, callee, f.vals, call.args)) |res| {
                        f.vals[f.pc] = try d.ret(f.expr, f.pc, call.args.len, res);
                        f.pc += 1;
                        continue;
                    }
                }
                key_buf.clearRetainingCapacity();
                try key_buf.appendSlice(gpa, std.mem.asBytes(&callee));
                for (call.args) |a| try d.key(f.vals[a], &key_buf);
                if (memo.get(key_buf.items)) |res| {
                    f.vals[f.pc] = try d.ret(f.expr, f.pc, call.args.len, res);
                    f.pc += 1;
                    continue;
                }
                // A frame for the callee's body, its parameters bound.
                const g = &l.fns.items[callee];
                const caller_vals = f.vals; // `f` moves if `frames` grows
                try frames.ensureUnusedCapacity(gpa, 1);
                const args = try gpa.alloc(D.Val, call.args.len);
                errdefer gpa.free(args);
                for (call.args, args) |a, *o| o.* = caller_vals[a];
                const vals = try gpa.alloc(D.Val, g.def.body.nodes.len);
                errdefer gpa.free(vals);
                const key = try gpa.dupe(u8, key_buf.items);
                frames.appendAssumeCapacity(.{ .func = callee, .expr = g.def.body, .callees = g.callees, .env = args, .vals = vals, .pc = 0, .key = key });
                continue :outer;
            }
            f.vals[f.pc] = try d.node(f.func, f.expr, f.pc, f.vals, f.env);
            f.pc += 1;
        }
        // The frame is done.
        if (@hasDecl(D, "entered")) {
            if (f.func) |callee| try d.entered(callee, f.env, f.vals[f.expr.root()]);
        }
        const done = frames.pop().?;
        const result = done.vals[done.expr.root()];
        gpa.free(done.env);
        gpa.free(done.vals);
        if (frames.items.len == 0) {
            gpa.free(done.key);
            return result;
        }
        const gop = try memo.getOrPut(gpa, done.key);
        if (gop.found_existing) gpa.free(done.key);
        gop.value_ptr.* = result;
        const parent = &frames.items[frames.items.len - 1];
        const call = parent.expr.nodes[parent.pc].data.call;
        parent.vals[parent.pc] = try d.ret(parent.expr, parent.pc, call.args.len, result);
        parent.pc += 1;
    }
}

// ── kinds and intervals (rules.md §6.1, §6.2, §6.5) ──────────

const LitNum = struct { neg: bool, n: Num };

const TVal = struct {
    kind: Kind,
    /// A number literal or a negative literal, as written.
    lit: ?LitNum = null,
    /// A capture that may be absent (§6.3).
    absent: bool = false,
    lo: i128 = 0,
    hi: i128 = 0,
};

const i64_min: i128 = std.math.minInt(i64);
const i64_max: i128 = std.math.maxInt(i64);

const Typer = struct {
    l: *Loader,
    scope: *const Scope,
    /// Step 4: intervals and the 64-bit check; step 2 otherwise.
    intervals: bool,
    /// A capture's range end: no names.
    constant: bool,

    const Val = TVal;

    fn invalid(t: *Typer, at: u32, comptime fmt: []const u8, args: anytype) Error {
        return t.l.invalid(at, fmt, args);
    }

    fn key(t: *Typer, v: TVal, out: *std.ArrayList(u8)) Error!void {
        try out.append(t.l.gpa, @backingInt(v.kind));
        if (t.intervals) {
            try out.appendSlice(t.l.gpa, std.mem.asBytes(&v.lo));
            try out.appendSlice(t.l.gpa, std.mem.asBytes(&v.hi));
        }
    }

    /// An argument is checked where it is written (§6.4): a capture that
    /// may be absent is no argument.
    fn callArgs(t: *Typer, at: u32, args: []const TVal) Error!void {
        for (args) |a| try t.operand(at, a);
    }

    /// Step 2 at a call of a function called before: its arguments are of
    /// the kinds of its first call (§6.4), and the call is of its body's
    /// kind. Intervals are worked out per call (null: enter the body).
    pub fn known(t: *Typer, at: u32, callee: u32, vals: []const TVal, args: []const u32) Error!?TVal {
        if (t.intervals) return null;
        const g = t.l.fns.items[callee];
        const fixed = g.kinds orelse return null;
        for (args, fixed.params, 0..) |a, k, i| if (vals[a].kind != k) {
            return t.invalid(at, "argument {d} of {s} is {s}, but {s} at its first call", .{ i + 1, g.def.name, @tagName(vals[a].kind), @tagName(k) });
        };
        return .{ .kind = fixed.result };
    }

    /// Step 2 at a function's first call: its parameters' kinds are fixed,
    /// and its body's kind with them.
    pub fn entered(t: *Typer, callee: u32, env: []const TVal, result: TVal) Error!void {
        if (t.intervals) return;
        const g = &t.l.fns.items[callee];
        if (g.kinds != null) return;
        const params = try t.l.arena.alloc(Kind, env.len);
        for (env, params) |v, *k| k.* = v.kind;
        g.kinds = .{ .params = params, .result = result.kind };
    }

    fn ret(_: *Typer, _: Expr, _: u32, _: usize, result: TVal) Error!TVal {
        return .{ .kind = result.kind, .lo = result.lo, .hi = result.hi };
    }

    fn fits(t: *Typer, at: u32, lo: i128, hi: i128) Error!TVal {
        if (!t.intervals) return .{ .kind = .int };
        if (lo < i64_min or hi > i64_max) return t.invalid(at, "the expression may leave the 64-bit integers ({d}..{d})", .{ lo, hi });
        return .{ .kind = .int, .lo = lo, .hi = hi };
    }

    fn literal(t: *Typer, at: u32, n: Num, neg: bool) Error!TVal {
        if (t.intervals and !n.fitsI64()) return t.invalid(at, "{s} is beyond the 64-bit integers", .{n.digits});
        const x: i128 = if (n.value) |val| @intCast(val) else 0;
        const v: i128 = if (neg) -x else x;
        return .{ .kind = .int, .lit = .{ .neg = neg, .n = n }, .lo = v, .hi = v };
    }

    /// A literal compared with a float: exactly representable (§6.6).
    fn floatBound(t: *Typer, at: u32, kind: Kind, n: Num) Error!void {
        const max: u64 = if (kind == .n_f64) 1 << 53 else if (kind == .n_f32) 1 << 24 else return;
        if (n.value == null or n.value.? > max) return t.invalid(at, "a literal compared with a {s} is at most 2^{d} in magnitude", .{ if (kind == .n_f64) "Float64" else "Float32", @as(u8, if (kind == .n_f64) 53 else 24) });
    }

    fn operand(t: *Typer, at: u32, v: TVal) Error!void {
        if (v.absent) return t.invalid(at, "a capture that may be absent is used only in has(x) or x ?? d", .{});
    }

    fn int(t: *Typer, at: u32, v: TVal) Error!void {
        try t.operand(at, v);
        if (v.kind != .int) return t.invalid(at, "an integer is needed here", .{});
    }

    fn cond(t: *Typer, at: u32, v: TVal) Error!void {
        try t.operand(at, v);
        if (v.kind != .cond) return t.invalid(at, "a condition is needed here", .{});
    }

    fn node(t: *Typer, func: ?u32, e: Expr, i: u32, vals: []const TVal, env: []const TVal) Error!TVal {
        const n = e.nodes[i];
        const at = n.at;
        switch (n.data) {
            .num => |num| return t.literal(at, num, false),
            .neglit => |num| return t.literal(at, num, true),
            .str => return .{ .kind = .text },
            .name => |name| {
                if (func) |fi| {
                    const j = paramIndex(t.l.fns.items[fi].def, name).?;
                    return .{ .kind = env[j].kind, .lo = env[j].lo, .hi = env[j].hi };
                }
                if (t.constant) return t.invalid(at, "a capture's range end is a constant: {s} is a name", .{name});
                const b = t.scope.get(name) orelse return t.invalid(at, "{s} is not a name in scope here", .{name});
                return .{ .kind = b.kind, .absent = b.source == .capture and b.source.capture.absent, .lo = b.lo, .hi = b.hi };
            },
            .coalesce => |c| {
                if (t.constant) return t.invalid(at, "a capture's range end is a constant: {s} is a name", .{c.name});
                const b = t.scope.get(c.name) orelse return t.invalid(at, "{s} is not a name in scope here", .{c.name});
                if (b.source != .capture) return t.invalid(at, "?? applies to captures only", .{});
                switch (c.lit.data) {
                    .int => |li| {
                        if (b.kind != .int) return t.invalid(at, "the default of ?? on a text capture is a string", .{});
                        if (t.intervals and !li.n.fitsI64()) return t.invalid(c.lit.at, "{s} is beyond the 64-bit integers", .{li.n.digits});
                        const x: i128 = if (li.n.value) |val| @intCast(val) else 0;
                        const d: i128 = if (li.neg) -x else x;
                        return t.fits(at, @min(b.lo, d), @max(b.hi, d));
                    },
                    .str => {
                        if (b.kind != .text) return t.invalid(at, "the default of ?? on an integer capture is a number", .{});
                        return .{ .kind = .text };
                    },
                }
            },
            .call => |c| switch (c.callee) {
                .len => {
                    if (c.args.len != 1) return t.invalid(at, "len takes one argument", .{});
                    const a = vals[c.args[0]];
                    try t.operand(at, a);
                    if (a.kind != .text and a.kind != .bytes) return t.invalid(at, "len takes a text or bytes", .{});
                    return .{ .kind = .int, .lo = 0, .hi = limits.len_max };
                },
                .has => {
                    if (c.args.len != 1) return t.invalid(at, "has takes one capture", .{});
                    const a = e.nodes[c.args[0]];
                    if (t.constant) return t.invalid(at, "a capture's range end is a constant", .{});
                    if (a.data != .name) return t.invalid(at, "has takes a capture", .{});
                    const b = t.scope.get(a.data.name) orelse return t.invalid(at, "{s} is not a name in scope here", .{a.data.name});
                    if (b.source != .capture) return t.invalid(at, "has applies to captures only", .{});
                    return .{ .kind = .cond };
                },
                .user => unreachable,
            },
            .neg => |c| {
                const a = vals[c];
                try t.int(at, a);
                if (!t.intervals) return .{ .kind = .int };
                return t.fits(at, -a.hi, -a.lo);
            },
            .not => |c| {
                try t.cond(at, vals[c]);
                return .{ .kind = .cond };
            },
            .paren => |c| {
                var v = vals[c];
                v.lit = null;
                return v;
            },
            .bin => |b| {
                const x = vals[b.l];
                const y = vals[b.r];
                switch (b.op) {
                    .@"and", .@"or" => {
                        try t.cond(at, x);
                        try t.cond(at, y);
                        return .{ .kind = .cond };
                    },
                    .add, .sub => {
                        try t.int(at, x);
                        try t.int(at, y);
                        if (!t.intervals) return .{ .kind = .int };
                        return if (b.op == .add) t.fits(at, x.lo + y.lo, x.hi + y.hi) else t.fits(at, x.lo - y.hi, x.hi - y.lo);
                    },
                    .mul => {
                        try t.int(at, x);
                        try t.int(at, y);
                        if (!t.intervals) return .{ .kind = .int };
                        const k = if (x.lit != null) x else y;
                        const v = if (x.lit != null) y else x;
                        const a = v.lo * k.lo;
                        const c = v.hi * k.lo;
                        return t.fits(at, @min(a, c), @max(a, c));
                    },
                    .div, .mod => {
                        try t.int(at, x);
                        try t.int(at, y);
                        if (!t.intervals) return .{ .kind = .int };
                        const k = y.lo;
                        if (b.op == .mod) return t.fits(at, 0, @max(k - 1, 0));
                        if (k <= 0) return t.fits(at, x.lo, x.hi);
                        return t.fits(at, @divFloor(x.lo, k), @divFloor(x.hi, k));
                    },
                }
            },
            .cmp => |c| {
                const x = vals[c.l];
                const y = vals[c.r];
                try t.operand(at, x);
                try t.operand(at, y);
                const ordered = c.op != .eq and c.op != .ne;
                if (x.kind == .int and y.kind == .int) return .{ .kind = .cond };
                if (x.kind == .text and y.kind == .text and !ordered) return .{ .kind = .cond };
                if (x.kind.comparedOnly() and x.kind == y.kind) return .{ .kind = .cond };
                if (x.kind.comparedOnly() and y.lit != null) {
                    try t.floatBound(at, x.kind, y.lit.?.n);
                    return .{ .kind = .cond };
                }
                if (y.kind.comparedOnly() and x.lit != null) {
                    try t.floatBound(at, y.kind, x.lit.?.n);
                    return .{ .kind = .cond };
                }
                return t.invalid(at, "these operands can't be compared", .{});
            },
            .in_range => |r| {
                const x = vals[r.x];
                const lo = vals[r.lo];
                const hi = vals[r.hi];
                try t.operand(at, x);
                try t.operand(at, lo);
                try t.operand(at, hi);
                if (x.kind == .int and lo.kind == .int and hi.kind == .int) return .{ .kind = .cond };
                if (x.kind.comparedOnly() and lo.lit != null and hi.lit != null) {
                    try t.floatBound(at, x.kind, lo.lit.?.n);
                    try t.floatBound(at, x.kind, hi.lit.?.n);
                    return .{ .kind = .cond };
                }
                return t.invalid(at, "in a..b takes an integer and integer ends, or a compared-only number and number literals", .{});
            },
            .in_set => |s| {
                const x = vals[s.x];
                try t.operand(at, x);
                for (s.items) |item| switch (x.kind) {
                    .int => if (item.data != .int) return t.invalid(item.at, "a set compared with an integer holds number literals", .{}),
                    .text => if (item.data != .str) return t.invalid(item.at, "a set compared with a text holds string literals", .{}),
                    .n_int, .n_uint64, .n_decimal, .n_f32, .n_f64 => {
                        if (item.data != .int) return t.invalid(item.at, "a set compared with a number holds number literals", .{});
                        try t.floatBound(item.at, x.kind, item.data.int.n);
                    },
                    else => return t.invalid(at, "in {{…}} takes an integer, a text or a compared-only number", .{}),
                };
                return .{ .kind = .cond };
            },
            .@"if" => |f| {
                try t.cond(at, vals[f.c]);
                const a = vals[f.a];
                const b = vals[f.b];
                try t.operand(at, a);
                try t.operand(at, b);
                if (a.kind != b.kind or (a.kind != .int and a.kind != .cond)) return t.invalid(at, "if takes two integers or two conditions", .{});
                if (a.kind == .cond) return .{ .kind = .cond };
                if (!t.intervals) return .{ .kind = .int };
                return t.fits(at, @min(a.lo, b.lo), @max(a.hi, b.hi));
            },
        }
    }
};

// ── constants (capture ranges, §5.4) ─────────────────────────

const CVal = union(enum) {
    int: i64,
    bool: bool,
    text: []const u8,
};

const Const = struct {
    l: *Loader,

    const Val = CVal;

    fn key(c: *Const, v: CVal, out: *std.ArrayList(u8)) Error!void {
        const gpa = c.l.gpa;
        switch (v) {
            .int => |x| {
                try out.append(gpa, 0);
                try out.appendSlice(gpa, std.mem.asBytes(&x));
            },
            .bool => |x| try out.appendSlice(gpa, &.{ 1, @intFromBool(x) }),
            .text => |x| {
                try out.append(gpa, 2);
                const len: u64 = x.len;
                try out.appendSlice(gpa, std.mem.asBytes(&len));
                try out.appendSlice(gpa, x);
            },
        }
    }

    fn callArgs(_: *Const, _: u32, _: []const CVal) Error!void {}

    fn ret(_: *Const, _: Expr, _: u32, _: usize, result: CVal) Error!CVal {
        return result;
    }

    fn node(c: *Const, func: ?u32, e: Expr, i: u32, vals: []const CVal, env: []const CVal) Error!CVal {
        const n = e.nodes[i];
        return switch (n.data) {
            .num => |x| .{ .int = @intCast(x.value.?) },
            .neglit => |x| .{ .int = -@as(i64, @intCast(x.value.?)) },
            .str => |s| .{ .text = s },
            .name => |name| env[paramIndex(c.l.fns.items[func.?].def, name).?],
            .coalesce => unreachable,
            .call => |call| switch (call.callee) {
                .len => .{ .int = @intCast(codePoints(vals[call.args[0]].text)) },
                else => unreachable,
            },
            .neg => |x| .{ .int = -vals[x].int },
            .not => |x| .{ .bool = !vals[x].bool },
            .paren => |x| vals[x],
            .bin => |b| blk: {
                const x = vals[b.l];
                const y = vals[b.r];
                break :blk switch (b.op) {
                    .add => .{ .int = x.int + y.int },
                    .sub => .{ .int = x.int - y.int },
                    .mul => .{ .int = x.int * y.int },
                    .div => .{ .int = @divFloor(x.int, y.int) },
                    .mod => .{ .int = @mod(x.int, y.int) },
                    .@"and" => .{ .bool = x.bool and y.bool },
                    .@"or" => .{ .bool = x.bool or y.bool },
                };
            },
            .cmp => |cm| blk: {
                const x = vals[cm.l];
                const y = vals[cm.r];
                const ord = if (x == .int) std.math.order(x.int, y.int) else std.mem.order(u8, x.text, y.text);
                break :blk .{ .bool = switch (cm.op) {
                    .eq => ord == .eq,
                    .ne => ord != .eq,
                    .lt => ord == .lt,
                    .le => ord != .gt,
                    .gt => ord == .gt,
                    .ge => ord != .lt,
                } };
            },
            .in_range => |r| .{ .bool = vals[r.lo].int <= vals[r.x].int and vals[r.x].int <= vals[r.hi].int },
            .in_set => |s| blk: {
                const x = vals[s.x];
                for (s.items) |item| switch (item.data) {
                    .int => |li| if (x == .int and li.n.value != null) {
                        const v: i128 = if (li.neg) -@as(i128, li.n.value.?) else li.n.value.?;
                        if (v == x.int) break :blk .{ .bool = true };
                    },
                    .str => |str| if (x == .text and std.mem.eql(u8, str, x.text)) break :blk .{ .bool = true },
                };
                break :blk .{ .bool = false };
            },
            .@"if" => |f| if (vals[f.c].bool) vals[f.a] else vals[f.b],
        };
    }
};

// ── compiling conditions (eval.Program) ──────────────────────

/// What a compiled expression is: its kind, the literal it was written as,
/// and where its value is.
const IVal = struct {
    kind: Kind,
    /// A number literal or a negative literal, as written.
    lit: ?LitNum = null,
    src: Src,

    const Src = union(enum) {
        /// An integer or a condition (0 or 1) known when the rule is
        /// loaded: a literal or a folded expression.
        konst: i64,
        /// A register: an instruction's, or a constant's (`Inline.const_bit`).
        reg: u32,
        /// `has(x) or has(y) or …`: whether any capture of a mask of slots
        /// took part.
        present: u64,
        /// A register or `present`: an `or` chain whose `has` terms are
        /// gathered into one mask.
        reg_or_present: struct { reg: u32, mask: u64 },
        /// `x mod k`, compiled where it is used: compared with a constant,
        /// one instruction.
        mod: struct { x: u32, k: i64 },
        text: eval.TextRef,
        num: eval.NumRef,
        bytes: u32,
        /// A literal beyond 64 bits, compared only as written (§6.6).
        none,
    };

    fn konst(kind: Kind, x: i64) IVal {
        return .{ .kind = kind, .src = .{ .konst = x } };
    }

    fn known(v: IVal) ?i64 {
        return if (v.src == .konst) v.src.konst else null;
    }
};

const Inline = struct {
    l: *Loader,
    scope: *const Scope,
    insts: std.ArrayList(eval.Inst) = .empty,
    consts: std.ArrayList(i64) = .empty,
    const_index: std.AutoHashMapUnmanaged(i64, u32) = .empty,
    texts: std.ArrayList(eval.TextRef) = .empty,
    nums: std.ArrayList(eval.NumRef) = .empty,
    int_sets: std.ArrayList([]const i64) = .empty,
    text_sets: std.ArrayList([]const []const u8) = .empty,
    num_sets: std.ArrayList([]const eval.NumLit) = .empty,
    loads: std.ArrayList(u32) = .empty,
    load_index: std.AutoHashMapUnmanaged(u32, u32) = .empty,

    const Val = IVal;
    const Op = eval.Inst.Op;

    /// Mark a constant's and a loaded capture's register while compiling;
    /// once compiled, the constants come first, then the loaded captures,
    /// then the instructions' registers (`relocate`).
    const const_bit: u32 = 1 << 31;
    const load_bit: u32 = 1 << 30;

    fn deinit(c: *Inline) void {
        c.const_index.deinit(c.l.gpa);
        c.load_index.deinit(c.l.gpa);
    }

    /// The register of an integer capture's value, loaded before the
    /// program runs (0 when it took no part: then only `has` reads it).
    fn load(c: *Inline, slot: u32) Error!IVal {
        const gop = try c.load_index.getOrPut(c.l.gpa, slot);
        if (!gop.found_existing) {
            gop.value_ptr.* = @intCast(c.loads.items.len);
            try c.loads.append(c.l.arena, slot);
        }
        return .{ .kind = .int, .src = .{ .reg = load_bit | gop.value_ptr.* } };
    }

    fn key(c: *Inline, v: IVal, out: *std.ArrayList(u8)) Error!void {
        const gpa = c.l.gpa;
        try out.append(gpa, @backingInt(v.src));
        switch (v.src) {
            .konst => |k| try out.appendSlice(gpa, std.mem.asBytes(&k)),
            .reg, .bytes => |r| try out.appendSlice(gpa, std.mem.asBytes(&r)),
            .present => |m| try out.appendSlice(gpa, std.mem.asBytes(&m)),
            .reg_or_present => |rp| {
                try out.appendSlice(gpa, std.mem.asBytes(&rp.reg));
                try out.appendSlice(gpa, std.mem.asBytes(&rp.mask));
            },
            .mod => |m| {
                try out.appendSlice(gpa, std.mem.asBytes(&m.x));
                try out.appendSlice(gpa, std.mem.asBytes(&m.k));
            },
            .text => |t| {
                try out.append(gpa, @backingInt(t));
                switch (t) {
                    .lit => |s| try appendText(gpa, out, s),
                    .binder => |b| try out.appendSlice(gpa, std.mem.asBytes(&b)),
                    .capture => |cap| {
                        try out.appendSlice(gpa, std.mem.asBytes(&cap.slot));
                        try out.append(gpa, @intFromBool(cap.default != null));
                        if (cap.default) |d| try appendText(gpa, out, d);
                    },
                }
            },
            .num => |n| switch (n) {
                .binder => |b| try out.appendSlice(gpa, std.mem.asBytes(&b)),
                .lit => |lit| {
                    try out.append(gpa, @intFromBool(lit.neg));
                    try appendText(gpa, out, lit.digits);
                },
            },
            .none => try appendText(gpa, out, v.lit.?.n.digits),
        }
    }

    fn appendText(gpa: Allocator, out: *std.ArrayList(u8), s: []const u8) Error!void {
        const len: u64 = s.len;
        try out.appendSlice(gpa, std.mem.asBytes(&len));
        try out.appendSlice(gpa, s);
    }

    fn callArgs(_: *Inline, _: u32, _: []const IVal) Error!void {}

    /// A call's value is never a literal (§6.2).
    fn ret(_: *Inline, _: Expr, _: u32, _: usize, result: IVal) Error!IVal {
        return .{ .kind = result.kind, .src = result.src };
    }

    fn emit(c: *Inline, inst: eval.Inst, kind: Kind) Error!IVal {
        try c.insts.append(c.l.arena, inst);
        return .{ .kind = kind, .src = .{ .reg = @intCast(c.insts.items.len - 1) } };
    }

    /// The register of an integer or a condition.
    fn reg(c: *Inline, v: IVal) Error!u32 {
        return switch (v.src) {
            .reg => |r| r,
            .konst => |k| blk: {
                const gop = try c.const_index.getOrPut(c.l.gpa, k);
                if (!gop.found_existing) {
                    gop.value_ptr.* = @intCast(c.consts.items.len);
                    try c.consts.append(c.l.arena, k);
                }
                break :blk const_bit | gop.value_ptr.*;
            },
            .present => |m| (try c.emit(.{ .op = .has_any, .a = @truncate(m), .b = @intCast(m >> 32) }, .cond)).src.reg,
            .reg_or_present => |rp| (try c.emit(.{ .op = .@"or", .a = rp.reg, .b = try c.reg(.{ .kind = .cond, .src = .{ .present = rp.mask } }) }, .cond)).src.reg,
            .mod => |m| (try c.emit(.{ .op = .mod, .a = m.x, .b = try c.reg(IVal.konst(.int, m.k)) }, .int)).src.reg,
            else => unreachable,
        };
    }

    fn add(c: *Inline, comptime T: type, list: *std.ArrayList(T), x: T) Error!u32 {
        try list.append(c.l.arena, x);
        return @intCast(list.items.len - 1);
    }

    fn text(c: *Inline, v: IVal) Error!u32 {
        return c.add(eval.TextRef, &c.texts, v.src.text);
    }

    fn numLit(lit: LitNum) eval.NumLit {
        const x: f64 = if (lit.n.value) |val| @floatFromInt(val) else std.math.inf(f64);
        return .{ .neg = lit.neg, .digits = lit.n.digits, .float = if (lit.neg) -x else x };
    }

    /// A compared-only operand: a binder's argument or a literal as written.
    fn num(c: *Inline, v: IVal) Error!u32 {
        return c.add(eval.NumRef, &c.nums, if (v.src == .num) v.src.num else .{ .lit = numLit(v.lit.?) });
    }

    fn node(c: *Inline, func: ?u32, e: Expr, i: u32, vals: []const IVal, env: []const IVal) Error!IVal {
        const n = e.nodes[i];
        switch (n.data) {
            .num, .neglit => |x| {
                const neg = n.data == .neglit;
                const lit: LitNum = .{ .neg = neg, .n = x };
                if (!x.fitsI64()) return .{ .kind = .int, .lit = lit, .src = .none };
                var r = IVal.konst(.int, litValue(lit));
                r.lit = lit;
                return r;
            },
            .str => |s| return .{ .kind = .text, .src = .{ .text = .{ .lit = s } } },
            .name => |name| {
                if (func) |fi| return env[paramIndex(c.l.fns.items[fi].def, name).?];
                const b = c.scope.get(name).?;
                switch (b.source) {
                    .binder => |slot| return switch (b.kind) {
                        .int => c.emit(.{ .op = .binder, .a = slot }, .int),
                        .text => .{ .kind = .text, .src = .{ .text = .{ .binder = slot } } },
                        .bytes => .{ .kind = .bytes, .src = .{ .bytes = slot } },
                        else => .{ .kind = b.kind, .src = .{ .num = .{ .binder = slot } } },
                    },
                    .capture => |cap| return switch (b.kind) {
                        .int => c.load(cap.slot),
                        else => .{ .kind = .text, .src = .{ .text = .{ .capture = .{ .slot = cap.slot, .default = null } } } },
                    },
                }
            },
            .coalesce => |co| {
                const b = c.scope.get(co.name).?;
                const slot = b.source.capture.slot;
                return switch (co.lit.data) {
                    .int => |li| c.emit(.{ .op = .capture_or, .a = slot, .b = try c.reg(IVal.konst(.int, litValue(.{ .neg = li.neg, .n = li.n }))) }, .int),
                    .str => |s| .{ .kind = .text, .src = .{ .text = .{ .capture = .{ .slot = slot, .default = s } } } },
                };
            },
            .call => |call| switch (call.callee) {
                .len => {
                    const x = vals[call.args[0]];
                    return switch (x.src) {
                        .text => |t| if (t == .lit) IVal.konst(.int, @intCast(codePoints(t.lit))) else c.emit(.{ .op = .len, .a = try c.text(x) }, .int),
                        .bytes => |b| c.emit(.{ .op = .len_bytes, .a = b }, .int),
                        else => unreachable,
                    };
                },
                .has => {
                    const slot = c.scope.get(e.nodes[call.args[0]].data.name).?.source.capture.slot;
                    if (slot < 64) return .{ .kind = .cond, .src = .{ .present = @as(u64, 1) << @intCast(slot) } };
                    return c.emit(.{ .op = .has, .a = slot }, .cond);
                },
                .user => unreachable,
            },
            .neg => |x| {
                if (vals[x].known()) |k| return IVal.konst(.int, -k);
                return c.emit(.{ .op = .neg, .a = try c.reg(vals[x]) }, .int);
            },
            .not => |x| {
                if (vals[x].known()) |k| return IVal.konst(.cond, @intFromBool(k == 0));
                return c.emit(.{ .op = .not, .a = try c.reg(vals[x]) }, .cond);
            },
            .paren => |x| return .{ .kind = vals[x].kind, .src = vals[x].src },
            .bin => |b| return c.binary(b.op, vals[b.l], vals[b.r]),
            .cmp => |cm| {
                const x = vals[cm.l];
                const y = vals[cm.r];
                const kind = if (x.kind.comparedOnly()) x.kind else if (y.kind.comparedOnly()) y.kind else x.kind;
                if (kind.comparedOnly()) return c.emit(.{ .op = .cmp_num, .cmp = cm.op, .kind = kind, .a = try c.num(x), .b = try c.num(y) }, .cond);
                if (kind == .text) return c.emit(.{ .op = .cmp_text, .cmp = cm.op, .a = try c.text(x), .b = try c.text(y) }, .cond);
                if (x.known() != null and y.known() != null) return IVal.konst(.cond, @intFromBool(eval.compare(cm.op, std.math.order(x.known().?, y.known().?))));
                if (cm.op == .eq or cm.op == .ne) {
                    if (try c.modCompared(cm.op, x, y)) |v| return v;
                    if (try c.modCompared(cm.op, y, x)) |v| return v;
                }
                const op: Op = switch (cm.op) {
                    .eq => .eq,
                    .ne => .ne,
                    .lt => .lt,
                    .le => .le,
                    .gt => .gt,
                    .ge => .ge,
                };
                return c.emit(.{ .op = op, .a = try c.reg(x), .b = try c.reg(y) }, .cond);
            },
            .in_range => |r| {
                const x = vals[r.x];
                const lo = vals[r.lo];
                const hi = vals[r.hi];
                if (x.kind.comparedOnly()) return c.emit(.{ .op = .in_range_num, .kind = x.kind, .a = try c.num(x), .b = try c.num(lo), .c = try c.num(hi) }, .cond);
                if (x.known() != null and lo.known() != null and hi.known() != null) {
                    return IVal.konst(.cond, @intFromBool(lo.known().? <= x.known().? and x.known().? <= hi.known().?));
                }
                return c.emit(.{ .op = .in_range, .a = try c.reg(x), .b = try c.reg(lo), .c = try c.reg(hi) }, .cond);
            },
            .in_set => |s| {
                const x = vals[s.x];
                const arena = c.l.arena;
                switch (x.kind) {
                    .int => {
                        var ints: std.ArrayList(i64) = .empty;
                        // A literal beyond 64 bits matches no integer (§6.5).
                        for (s.items) |item| if (item.data.int.n.fitsI64()) try ints.append(arena, litValue(.{ .neg = item.data.int.neg, .n = item.data.int.n }));
                        if (x.known()) |k| return IVal.konst(.cond, @intFromBool(std.mem.indexOfScalar(i64, ints.items, k) != null));
                        return c.emit(.{ .op = .in_set, .a = try c.reg(x), .b = try c.add([]const i64, &c.int_sets, ints.items) }, .cond);
                    },
                    .text => {
                        const texts = try arena.alloc([]const u8, s.items.len);
                        for (s.items, texts) |item, *t| t.* = item.data.str;
                        return c.emit(.{ .op = .in_set_text, .a = try c.text(x), .b = try c.add([]const []const u8, &c.text_sets, texts) }, .cond);
                    },
                    else => {
                        const nums = try arena.alloc(eval.NumLit, s.items.len);
                        for (s.items, nums) |item, *o| o.* = numLit(.{ .neg = item.data.int.neg, .n = item.data.int.n });
                        return c.emit(.{ .op = .in_set_num, .kind = x.kind, .a = try c.num(x), .b = try c.add([]const eval.NumLit, &c.num_sets, nums) }, .cond);
                    },
                }
            },
            .@"if" => |f| {
                const a = vals[f.a];
                const b = vals[f.b];
                if (vals[f.c].known()) |k| {
                    const pick = if (k != 0) a else b;
                    return .{ .kind = a.kind, .src = pick.src };
                }
                return c.emit(.{ .op = .@"if", .a = try c.reg(vals[f.c]), .b = try c.reg(a), .c = try c.reg(b) }, a.kind);
            },
        }
    }

    /// An arithmetic or logical operator, folded when its operands are
    /// known (no operation is partial, §9.4, and every result fits, §6.5).
    fn binary(c: *Inline, op: syntax.BinOp, x: IVal, y: IVal) Error!IVal {
        switch (op) {
            .add, .sub => {
                if (x.known() != null and y.known() != null) {
                    return IVal.konst(.int, if (op == .add) x.known().? + y.known().? else x.known().? - y.known().?);
                }
                return c.emit(.{ .op = if (op == .add) .add else .sub, .a = try c.reg(x), .b = try c.reg(y) }, .int);
            },
            .mul => {
                // One operand is a literal (§6.2).
                const k = if (x.lit != null) x else y;
                const v = if (x.lit != null) y else x;
                const factor = litValue(k.lit.?);
                if (v.known()) |a| return IVal.konst(.int, a * factor);
                return c.emit(.{ .op = .mul, .a = try c.reg(v), .b = try c.reg(IVal.konst(.int, factor)) }, .int);
            },
            .div, .mod => {
                const k = litValue(y.lit.?);
                if (x.known()) |a| return IVal.konst(.int, if (op == .div) @divFloor(a, k) else @mod(a, k));
                if (op == .mod) return .{ .kind = .int, .src = .{ .mod = .{ .x = try c.reg(x), .k = k } } };
                return c.emit(.{ .op = .div, .a = try c.reg(x), .b = try c.reg(IVal.konst(.int, k)) }, .int);
            },
            .@"and", .@"or" => {
                // A known side decides, or leaves the other (§9.4: both
                // sides may be evaluated or not).
                if (op == .@"or") {
                    if (try c.orPresent(x, y)) |v| return v;
                    if (try c.orPresent(y, x)) |v| return v;
                }
                const decides: i64 = if (op == .@"and") 0 else 1;
                if (x.known()) |a| return if (a == decides) IVal.konst(.cond, decides) else .{ .kind = .cond, .src = y.src };
                if (y.known()) |b| return if (b == decides) IVal.konst(.cond, decides) else .{ .kind = .cond, .src = x.src };
                return c.emit(.{ .op = if (op == .@"and") .@"and" else .@"or", .a = try c.reg(x), .b = try c.reg(y) }, .cond);
            },
        }
    }

    /// `x mod k == n` or `!=` with `n` known: one instruction.
    fn modCompared(c: *Inline, op: syntax.CmpOp, x: IVal, y: IVal) Error!?IVal {
        if (x.src != .mod) return null;
        const n = y.known() orelse return null;
        const m = x.src.mod;
        return try c.emit(.{ .op = if (op == .eq) .mod_eq else .mod_ne, .a = m.x, .b = try c.reg(IVal.konst(.int, m.k)), .c = try c.reg(IVal.konst(.int, n)) }, .cond);
    }

    /// `x or y` with `y` a mask of `has` terms: the masks gathered.
    fn orPresent(c: *Inline, x: IVal, y: IVal) Error!?IVal {
        if (y.src != .present) return null;
        const mask = y.src.present;
        return .{ .kind = .cond, .src = switch (x.src) {
            .present => |m| .{ .present = m | mask },
            .reg_or_present => |rp| .{ .reg_or_present = .{ .reg = rp.reg, .mask = rp.mask | mask } },
            .konst => return null,
            else => .{ .reg_or_present = .{ .reg = try c.reg(x), .mask = mask } },
        } };
    }

    fn litValue(lit: LitNum) i64 {
        const v: i64 = @intCast(lit.n.value.?);
        return if (lit.neg) -v else v;
    }

    /// Gives every register its place: the constants first, then the
    /// instructions'.
    fn relocate(c: *Inline, r: u32) u32 {
        const consts: u32 = @intCast(c.consts.items.len);
        if (r & const_bit != 0) return r & ~const_bit;
        if (r & load_bit != 0) return consts + (r & ~load_bit);
        return consts + @as(u32, @intCast(c.loads.items.len)) + r;
    }

    fn relocateAll(c: *Inline) void {
        for (c.insts.items) |*inst| {
            const regs = inst.op.registers();
            if (regs[0]) inst.a = c.relocate(inst.a);
            if (regs[1]) inst.b = c.relocate(inst.b);
            if (regs[2]) inst.c = c.relocate(inst.c);
        }
    }
};

/// A condition to compile: its expression, its calls' callees and its
/// message.
const Source = struct {
    expr: Expr,
    callees: []const u32,
    otherwise: ?[]const u8,
};

/// The program of conditions that follow each other, their functions
/// inlined (identical calls of one condition shared) and their constants
/// folded.
fn compileConds(l: *Loader, sources: []const Source, scope: *const Scope) Error!eval.Program {
    var c: Inline = .{ .l = l, .scope = scope };
    defer c.deinit();
    const conds = try l.arena.alloc(eval.Cond, sources.len);
    for (sources, conds) |src, *cond| {
        const root = try runInterp(Inline, &c, l, src.expr, src.callees);
        var nan: std.ArrayList(u32) = .empty;
        for (src.expr.nodes) |n| if (n.data == .name) {
            const b = scope.get(n.data.name) orelse continue;
            if (b.source == .binder and b.kind.float()) {
                if (std.mem.indexOfScalar(u32, nan.items, b.source.binder) == null) try nan.append(l.arena, b.source.binder);
            }
        };
        cond.* = .{ .reg = try c.reg(root), .otherwise = src.otherwise, .nan_binders = nan.items };
    }
    c.relocateAll();
    for (conds) |*cond| cond.reg = c.relocate(cond.reg);
    try c.insts.append(l.arena, .{ .op = .end });
    return .{
        .consts = c.consts.items,
        .loads = c.loads.items,
        .insts = c.insts.items,
        .texts = c.texts.items,
        .nums = c.nums.items,
        .int_sets = c.int_sets.items,
        .text_sets = c.text_sets.items,
        .num_sets = c.num_sets.items,
        .conds = conds,
    };
}
