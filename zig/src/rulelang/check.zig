//! Loading the rules of a schema file (rules.md §8): the checks of each
//! definition in source order, step by step (§8.2), the programs of its
//! conditions (§7.2), what it costs (§7), and the compiled rules that
//! checking a value runs (eval.zig).
//!
//! Every pass over a tree is a loop over its nodes (children before
//! parents). A function's body is entered with a stack of frames of its own
//! (`walk`), so nothing recurses from one definition to another. A body is
//! checked for kinds once, at the function's first call (§6.4), and
//! compiled once for each distinct call of a program, whose entries are
//! counted in the load cost first.

const std = @import("std");
const Allocator = std.mem.Allocator;
const errors = @import("../errors.zig");
const Error = errors.Error;
const schema = @import("../schema.zig");
const Parser = @import("../parser.zig").Parser;
const names_mod = @import("../names.zig");
const Name = names_mod.Name;
const Names = names_mod.Names;
const decoding = @import("../decode.zig");
const syntax = @import("syntax.zig");
const glushkov = @import("glushkov.zig");
const eval = @import("eval.zig");
const Kind = eval.Kind;
const Num = syntax.Num;
const Expr = syntax.Expr;
const Pattern = syntax.Pattern;
const CharSet = glushkov.CharSet;

/// The limits of rules.md §7.1.
pub const limits = struct {
    pub const tag_operations = 32;
    pub const case_operations = eval.max_operations;
    pub const character_steps = 64;
    pub const integer_digits = 18;
};

/// A definition of the file, in source order.
pub const Item = union(enum) {
    chars: *const syntax.CharsDef,
    pattern: *const syntax.PatternDef,
    func: *const syntax.FnDef,
    type: *schema.Def,
};

// ── names of the file (rules.md §3.1) ────────────────────────

/// A capture, parameter or binder named like a character set, named
/// pattern or function of the file (defined anywhere in it) is
/// `schema-syntax`, checked once the whole file is read: the first in
/// source order.
pub fn checkNames(names: *Names, p: *Parser, items: []const Item) Error!void {
    const mark = names.nextMark();
    for (items) |item| switch (item) {
        .chars => |d| _ = d.name.note(mark, 0),
        .pattern => |d| _ = d.name.note(mark, 0),
        .func => |d| _ = d.name.note(mark, 0),
        .type => {},
    };
    const Finder = struct {
        mark: u32,
        first: ?struct { at: u32, name: *const Name } = null,

        fn name(f: *@This(), n: *const Name, at: u32) void {
            if (n.mark == f.mark and (f.first == null or at < f.first.?.at)) f.first = .{ .at = at, .name = n };
        }
        fn pattern(f: *@This(), pat: Pattern) void {
            for (pat.nodes) |n| if (n.data == .capture) f.name(n.data.capture.name, n.at + 1);
        }
        fn conds(f: *@This(), list: []const syntax.Cond) void {
            for (list) |c| if (c.form == .is) f.pattern(c.form.is.pattern);
        }
    };
    var f: Finder = .{ .mark = mark };
    for (items) |item| switch (item) {
        .chars => {},
        .pattern => |d| {
            f.pattern(d.body);
            f.conds(d.conds);
        },
        .func => |d| for (d.params) |x| f.name(x.name, x.at),
        .type => |def| if (def.lang_syntax) |rule| for (rule.clauses) |cl| switch (cl.form) {
            .tag => |t| f.pattern(t.pattern),
            .case => |c| {
                for (c.binder.nodes) |b| for (b.subs) |x| if (x == .name) f.name(x.name.name, x.name.at);
                f.conds(c.conds);
            },
        },
    };
    const found = f.first orelse return;
    var buf: [errors.quote_size]u8 = undefined;
    return p.fail(.@"schema-syntax", found.at, "{s} names a character set, pattern or function of this file: give it another name", .{errors.quoteText(&buf, found.name.text)});
}

// ── what a rule costs ────────────────────────────────────────

/// A use of a pattern (§7.3).
pub const UseCost = struct { nodes: u64, positions: u64, runs: u64, width: u32 };

/// What a type's rule costs (§7.4, §7.5), kept for the sums through nested
/// binders and for the compile report.
pub const RuleCost = struct {
    /// The most operations of one of its clauses.
    operations: u64,
    /// The steps for each character of the tag, with a tag clause.
    tag_steps: ?u64,
    clauses: []const ClauseCost,
    uses: []const UseCost,
};

pub const ClauseCost = struct {
    tag: *const Name,
    at: u32,
    /// The binder's nodes: children before parents, the root last.
    nodes: []const NodeCost,
};

pub const NodeCost = struct {
    subs: []const syntax.BNode.Sub,
    /// The steps of each argument named: the clause's own, and with
    /// those of the clauses inside (`nestedSteps`).
    steps: []u64,
    total: []u64,
    /// The type a nested binder looks into.
    def: ?*const schema.Def = null,
};

/// A binder's node in the clause of a type inside.
const Inner = struct {
    clause: *const ClauseCost,
    index: usize,

    fn node(x: Inner) *const NodeCost {
        return &x.clause.nodes[x.index];
    }
};

/// The clause of a type's own rule for its one case.
fn innerClause(def: *const schema.Def) ?*const ClauseCost {
    const cost = def.rule_cost orelse return null;
    return if (cost.clauses.len > 0) &cost.clauses[0] else null;
}

/// The last step of loading rules (§8.1, item 4), when the rules of every
/// file are checked: the steps for each character of an argument that
/// nested binders reach, summed over the clauses that read it.
pub fn nestedSteps(b: *schema.Build, s: *schema.Schema) Error!void {
    var state = std.heap.ArenaAllocator.init(b.gpa);
    defer state.deinit();
    for (s.defs) |def| for ((def.rule_cost orelse continue).clauses) |*clause| {
        _ = state.reset(.retain_capacity);
        const a = state.allocator();
        // For each node, those of the clauses inside that bind the same
        // value; at most one for each level it is nested.
        const inside = try a.alloc([]const Inner, clause.nodes.len);
        inside[clause.nodes.len - 1] = &.{};
        var i = clause.nodes.len;
        while (i > 0) {
            i -= 1;
            const node = &clause.nodes[i];
            try b.step(s, clause.at, node.subs.len * (1 + inside[i].len));
            for (node.subs, node.steps, node.total, 0..) |sub, own, *total, k| switch (sub) {
                .skip => {},
                .name => {
                    total.* = own;
                    for (inside[i]) |x| total.* +|= if (x.node().subs[k] == .name) x.node().steps[k] else 0;
                    if (own > 0 and total.* > limits.character_steps) return s.fail(.@"rule-too-large", clause.at, "the clause of {f} and those of the types inside take {d} steps for each character of an argument, at most {d} (rules.md §7.5)", .{ errors.cutKey(clause.tag.text), total.*, limits.character_steps });
                },
                .nested => |n| {
                    var list: std.ArrayList(Inner) = .empty;
                    for (inside[i]) |x| if (x.node().subs[k] == .nested) {
                        try list.append(a, .{ .clause = x.clause, .index = x.node().subs[k].nested });
                    };
                    if (innerClause(clause.nodes[n].def.?)) |c| try list.append(a, .{ .clause = c, .index = @intCast(c.nodes.len - 1) });
                    inside[n] = list.items;
                },
            };
        }
    };
}

// ── the loader ───────────────────────────────────────────────

/// Checks and compiles the rules of a schema file whose types are compiled
/// (core §14): each definition in source order (§8.1), then the functions
/// no definition calls. Sets `lang_rule` of each type with a rule.
pub fn load(b: *schema.Build, s: *schema.Schema, items: []const Item) Error!*const eval.FileRules {
    var temp = std.heap.ArenaAllocator.init(b.gpa);
    defer temp.deinit();
    const a = temp.allocator();
    var l: Loader = .{ .b = b, .s = s, .gpa = b.gpa, .arena = b.arena(), .temp = a, .strings = try .init(a), .numbers = try .init(a), .file = try b.arena().create(eval.FileRules) };
    for (items, 0..) |item, order| {
        l.order = @intCast(order);
        switch (item) {
            .chars => |d| try l.charsDef(d),
            .pattern => |d| try l.patternDef(d),
            .func => |d| try l.fnDef(d),
            .type => |def| try l.typeDef(def),
        }
    }
    for (l.fns.items) |f| {
        if (!f.used) return l.invalid(f.def.at, "the function {f} is never called", .{errors.quoted(f.def.name.text)});
    }
    const patterns = try l.arena.alloc(eval.NamedPattern, l.patterns.items.len);
    for (l.patterns.items, patterns) |np, *o| o.* = .{ .conds = np.program };
    l.file.* = .{ .patterns = patterns };
    return l.file;
}

const DefRef = struct {
    kind: enum { chars, pattern, func },
    index: u32,
    order: u32,
};

/// An expression made ready: what its nodes refer to, found once, however
/// often it is compiled.
const Body = struct {
    nodes: []const syntax.ENode,
    /// By node: the function a call names, the parameter a name is, or the
    /// number of a literal or set.
    refs: []u32,
    /// Number literals compared with a compared-only number: they need not
    /// fit 64 bits (§6.6).
    exempt: []bool,
    /// Its nodes as §7.2 counts them.
    entries: u64,
};

/// A function, checked where it is defined.
const Fn = struct {
    def: *const syntax.FnDef,
    body: Body,
    used: bool = false,
    /// Its parameters' kinds and its body's, fixed at its first call (§6.4).
    kinds: ?struct { params: []const Kind, result: Kind } = null,
};

/// A named pattern, checked where it is defined, and what a use of it adds.
const NamedPattern = struct {
    size: PatternSize,
    template: glushkov.Template,
    program: eval.Program,
    /// Its captures that its conditions read.
    reads: []const bool,
    has_conds: bool,
    reads_text: Loader.Reads,
};

/// A name in scope for the conditions of a clause or a named pattern.
const Binding = struct {
    kind: Kind,
    source: union(enum) {
        binder: u32,
        capture: struct { slot: u32, absent: bool },
    },
};

const Scope = std.AutoHashMapUnmanaged(*const Name, Binding);

/// The arguments and captures a program reads, by slot.
const Slots = struct {
    binders: std.ArrayList(struct { kind: Kind, range: Interval }) = .empty,
    captures: std.ArrayList(struct { kind: Kind, range: Interval = .{}, binder: ?u32 }) = .empty,
};

const Interval = struct { lo: i128 = 0, hi: i128 = 0 };

const Loader = struct {
    b: *schema.Build,
    s: *schema.Schema,
    gpa: Allocator,
    arena: Allocator,
    /// Freed when the file's rules are loaded.
    temp: Allocator,
    order: u32 = 0,
    defs: std.AutoHashMapUnmanaged(*const Name, DefRef) = .empty,
    charsets: std.ArrayList(CharSet) = .empty,
    patterns: std.ArrayList(NamedPattern) = .empty,
    fns: std.ArrayList(Fn) = .empty,
    types: std.AutoHashMapUnmanaged(*const Name, void) = .empty,
    file: *eval.FileRules,
    /// The string and number literals of the file, each once: their number
    /// is their place, from 1.
    strings: Names,
    numbers: Names,
    literals: std.ArrayList(Literal) = .empty,
    /// The sets of `in { … }`, each once: the literals' numbers.
    sets: std.ArrayList([]const u32) = .empty,
    set_index: std.HashMapUnmanaged([]const u32, u32, SetContext, 80) = .empty,
    /// The literals, and the operations on literals alone, that conditions
    /// of the file need, each once, with what it counts (§7.4). In a key,
    /// `a`, `b` and `c` are places here.
    literal_operations: std.AutoArrayHashMapUnmanaged(Programs.Key, u64) = .empty,

    const Literal = union(enum) {
        num: struct { neg: bool, n: Num },
        str: eval.Text,
    };

    const SetContext = struct {
        seed: u64,
        pub fn hash(c: SetContext, k: []const u32) u64 {
            return std.hash.Wyhash.hash(c.seed, std.mem.sliceAsBytes(k));
        }
        pub fn eql(_: SetContext, a: []const u32, c: []const u32) bool {
            return std.mem.eql(u32, a, c);
        }
    };

    fn invalid(l: *Loader, at: u32, comptime fmt: []const u8, args: anytype) Error {
        return l.s.fail(.@"rule-invalid", at, fmt, args);
    }

    fn tooLarge(l: *Loader, at: u32, comptime fmt: []const u8, args: anytype) Error {
        return l.s.fail(.@"rule-too-large", at, fmt, args);
    }

    /// Counts entries, and the pairs of positions of a pattern, in the load
    /// cost, before the work they stand for.
    fn charge(l: *Loader, at: u32, entries: u64, pairs: u64) Error!void {
        if (!l.b.charge(entries, pairs)) return l.b.tooLarge(l.s, at);
    }

    /// Adds the operations on literals alone of `more` to `all`, those that
    /// aren't there yet.
    fn addLiterals(l: *Loader, at: u32, all: *std.AutoArrayHashMapUnmanaged(u32, void), more: []const u32) Error!void {
        try l.step(at, more.len);
        for (more) |x| try all.put(l.temp, x, {});
    }

    /// What operations on literals alone count, each once.
    fn literalCount(l: *const Loader, all: []const u32) u64 {
        var count: u64 = 0;
        for (all) |x| count +|= l.literal_operations.values()[x];
        return count;
    }

    /// Counts `n` steps, before they are taken.
    fn step(l: *Loader, at: u32, n: usize) Error!void {
        try l.b.step(l.s, at, n);
    }

    /// The characters of a `by` or `otherwise` (§4.1), in the step of kinds.
    fn textCharacters(l: *Loader, at: u32, text: ?[]const u8) Error!void {
        if (syntax.isBlank(text orelse return)) return l.invalid(at, "a by or otherwise text is empty or holds only spaces", .{});
        if (syntax.unshowable(text.?)) |c| return l.invalid(at, "a by or otherwise text holds U+{X:0>4}, a control or bidirectional character or a line separator: messages show texts as they are", .{c});
    }

    /// Its length, in the step of sizes.
    fn textLength(l: *Loader, at: u32, text: ?[]const u8) Error!void {
        if (eval.codePoints(text orelse return) > syntax.max_text_length) return l.tooLarge(at, "a by or otherwise text has more than {d} characters", .{syntax.max_text_length});
    }

    /// A character set, named pattern or function defined twice is an error
    /// of its first step (one namespace, §3.1).
    fn define(l: *Loader, name: *const Name, at: u32, kind: @FieldType(DefRef, "kind"), index: usize) Error!void {
        const gop = try l.defs.getOrPut(l.temp, name);
        if (gop.found_existing) return l.invalid(at, "{f} is defined twice", .{errors.quoted(name.text)});
        gop.value_ptr.* = .{ .kind = kind, .index = @intCast(index), .order = l.order };
    }

    /// A definition of the file before the current one.
    fn before(l: *const Loader, name: *const Name) ?DefRef {
        const d = l.defs.get(name) orelse return null;
        return if (d.order < l.order) d else null;
    }

    // ── character sets (rules.md §5.2) ───────────────────────

    fn charsDef(l: *Loader, d: *const syntax.CharsDef) Error!void {
        try l.define(d.name, d.at, .chars, l.charsets.items.len);
        l.b.enter(.{ .def = d, .name = d.name });
        const sets = try l.temp.alloc([]const glushkov.Range, d.items.len);
        var runs: usize = 0;
        for (d.items, sets) |item, *set| {
            set.* = switch (item.data) {
                .char => |t| blk: {
                    const c = oneCodePoint(t) orelse return l.invalid(item.at, "a character set's item is one character, a range or a character set", .{});
                    break :blk try l.temp.dupe(glushkov.Range, &.{.{ .lo = c, .hi = c }});
                },
                .range => |r| try l.temp.dupe(glushkov.Range, &.{try l.charRange(item.at, r.lo, r.hi)}),
                .name => |n| if (glushkov.builtin.byName(n.text)) |x| x.ranges else blk: {
                    const ref = l.before(n) orelse return l.invalid(item.at, "{f} is not a character set defined before", .{errors.quoted(n.text)});
                    if (ref.kind != .chars) return l.invalid(item.at, "{f} is not a character set", .{errors.quoted(n.text)});
                    break :blk l.charsets.items[ref.index].ranges;
                },
            };
            runs += set.len;
        }
        try l.charge(d.at, runs, 0);
        try l.step(d.at, d.items.len + runs);
        try l.charsets.append(l.temp, try glushkov.normalize(l.temp, try std.mem.concat(l.temp, glushkov.Range, sets)));
    }

    /// `"a".."f"` (rules.md §5.1).
    fn charRange(l: *Loader, at: u32, lo_text: []const u8, hi_text: []const u8) Error!glushkov.Range {
        const lo = oneCodePoint(lo_text) orelse return l.invalid(at, "each end of a range is one character", .{});
        const hi = oneCodePoint(hi_text) orelse return l.invalid(at, "each end of a range is one character", .{});
        const class = struct {
            fn of(c: u21) u8 {
                return switch (c) {
                    '0'...'9' => 1,
                    'a'...'z' => 2,
                    'A'...'Z' => 3,
                    0x80...0x10FFFF => 4,
                    else => 0,
                };
            }
        }.of;
        if (class(lo) == 0 or class(lo) != class(hi)) return l.invalid(at, "a range's ends are both digits, both lowercase or both uppercase ASCII letters, or both beyond ASCII", .{});
        if (lo > hi) return l.invalid(at, "a range's first end is after its second", .{});
        return .{ .lo = lo, .hi = hi };
    }

    // ── functions (rules.md §6.4) ────────────────────────────

    fn fnDef(l: *Loader, d: *const syntax.FnDef) Error!void {
        try l.define(d.name, d.at, .func, l.fns.items.len);
        const mark = l.b.names.nextMark();
        try l.step(d.at, d.params.len);
        for (d.params, 0..) |x, i| if (!x.name.note(mark, @intCast(i))) {
            return l.invalid(x.at, "the parameter {f} is named twice", .{errors.quoted(x.name.text)});
        };
        const body = try l.ready(d.body, mark);
        try l.fns.append(l.temp, .{ .def = d, .body = body });
    }

    /// Finds what the nodes of an expression refer to: the functions it
    /// calls (defined before, with their number of arguments), its literals,
    /// and in a function's body (`params`, its names' mark) its parameters.
    fn ready(l: *Loader, e: Expr, params: ?u32) Error!Body {
        const refs = try l.temp.alloc(u32, e.nodes.len);
        const exempt = try l.temp.alloc(bool, e.nodes.len);
        @memset(exempt, false);
        var entries: u64 = 0;
        for (e.nodes, refs) |*n, *ref| {
            try l.step(n.at, 1 + partsOf(n));
            ref.* = 0;
            if (n.data != .paren) entries += 1;
            switch (n.data) {
                .num => |x| ref.* = try l.numberLiteral(false, x),
                .neglit => |x| ref.* = try l.numberLiteral(true, x),
                .str => |t| ref.* = try l.stringLiteral(t),
                .name => |name| if (params) |mark| {
                    ref.* = name.noted(mark) orelse return l.invalid(n.at, "{f} is not a parameter of the function", .{errors.quoted(name.text)});
                },
                .coalesce => |c| {
                    if (params != null) return l.invalid(n.at, "?? applies to captures only, not in a function's body", .{});
                    ref.* = try l.literal(c.lit);
                },
                .call => |c| switch (c.callee) {
                    .has => {
                        if (params != null) return l.invalid(n.at, "has applies to captures only, not in a function's body", .{});
                        // Its argument, a name, is no node of its own (§7.2).
                        entries -= 1;
                    },
                    .len => if (c.args.len != 1) return l.invalid(n.at, "len takes one argument", .{}),
                    .user => ref.* = try l.resolveCall(n.at, c.name, c.args.len),
                },
                .bin => |x| try l.literalOperands(e.nodes, n.at, x),
                .in_set => |x| {
                    entries += x.items.len;
                    const ids = try l.temp.alloc(u32, x.items.len);
                    for (x.items, ids) |item, *id| id.* = try l.literal(item);
                    const gop = try l.set_index.getOrPutContext(l.temp, ids, .{ .seed = @intFromPtr(l) });
                    if (!gop.found_existing) {
                        gop.value_ptr.* = @intCast(l.sets.items.len);
                        try l.sets.append(l.temp, ids);
                    }
                    ref.* = gop.value_ptr.*;
                },
                else => {},
            }
        }
        return .{ .nodes = e.nodes, .refs = refs, .exempt = exempt, .entries = entries };
    }

    fn literal(l: *Loader, x: syntax.Literal) Error!u32 {
        return switch (x.data) {
            .num => |n| l.numberLiteral(n.neg, n.n),
            .str => |t| l.stringLiteral(t),
        };
    }

    /// Two number literals are one when their values are equal (§7.2).
    fn numberLiteral(l: *Loader, neg: bool, n: Num) Error!u32 {
        const zero = std.mem.eql(u8, n.digits, "0");
        const key = if (neg and !zero) try std.mem.concat(l.temp, u8, &.{ "-", n.digits }) else n.digits;
        const name = try l.numbers.intern(key);
        if (name.value == 0) {
            name.value = @intCast(l.literals.items.len + 1);
            try l.literals.append(l.temp, .{ .num = .{ .neg = neg and !zero, .n = n } });
        }
        return name.value;
    }

    fn stringLiteral(l: *Loader, t: []const u8) Error!u32 {
        const name = try l.strings.intern(t);
        if (name.value == 0) {
            name.value = @intCast(l.literals.items.len + 1);
            try l.literals.append(l.temp, .{ .str = .{ .bytes = t, .literal = name.value, .chars = eval.codePoints(t) } });
        }
        return name.value;
    }

    fn resolveCall(l: *Loader, at: u32, name: *const Name, args: usize) Error!u32 {
        const ref = l.before(name) orelse return l.invalid(at, "{f} is not a function defined before", .{errors.quoted(name.text)});
        if (ref.kind != .func) return l.invalid(at, "{f} is not a function", .{errors.quoted(name.text)});
        const f = &l.fns.items[ref.index];
        const n = f.def.params.len;
        if (n != args) return l.invalid(at, "{f} takes {d} argument{s}, not {d}", .{ errors.quoted(name.text), n, if (n == 1) "" else "s", args });
        f.used = true;
        return ref.index;
    }

    /// `*` by a number literal, `div` and `mod` by a positive one (§6.2).
    fn literalOperands(l: *Loader, nodes: []const syntax.ENode, at: u32, x: anytype) Error!void {
        const isLiteral = struct {
            fn f(n: syntax.ENode) bool {
                return n.data == .num or n.data == .neglit;
            }
        }.f;
        switch (x.op) {
            .mul => if (!isLiteral(nodes[x.l]) and !isLiteral(nodes[x.r])) return l.invalid(at, "* takes a number literal on one side (3 or -3, not (3))", .{}),
            .div, .mod => {
                const k = nodes[x.r];
                if (k.data != .num) return l.invalid(at, "div and mod take a positive number literal on the right (not negated, not in parentheses)", .{});
                if (k.data.num.value == @as(?u64, 0)) return l.invalid(at, "div and mod by zero", .{});
            },
            else => {},
        }
    }

    /// The step of kinds for an expression outside a function's body:
    /// `scope` null for the end of a capture's range, which is constant.
    fn kindOf(l: *Loader, e: Expr, scope: ?*const Scope) Error!struct { body: Body, kind: Kind } {
        const body = try l.ready(e, null);
        var kinds: Kinds = .{ .l = l, .scope = scope };
        const v = try walk(Kinds, &kinds, l, &body);
        return .{ .body = body, .kind = v.kind };
    }

    /// A condition of a clause or a named pattern.
    fn condition(l: *Loader, at: u32, e: Expr, scope: *const Scope) Error!Body {
        const x = try l.kindOf(e, scope);
        if (x.kind != .cond) return l.invalid(at, "a condition is a comparison, in, has, not, and or or", .{});
        return x.body;
    }

    // ── named patterns (rules.md §5.3) ───────────────────────

    fn patternDef(l: *Loader, d: *const syntax.PatternDef) Error!void {
        // 1. Its name.
        try l.define(d.name, d.at, .pattern, l.patterns.items.len);
        l.b.enter(.{ .def = d, .name = d.name });
        // 2. Scope and kinds.
        var scope: Scope = .empty;
        var slots: Slots = .{};
        var ps = try l.patternScope(d.body, &scope, &slots, null);
        const conds = try l.temp.alloc(Body, d.conds.len);
        for (d.conds, conds) |c, *o| switch (c.form) {
            .is => return l.invalid(c.at, "a named pattern's conditions are expressions: no is", .{}),
            .expr => |e| o.* = try l.condition(c.at, e, &scope),
        };
        for (d.conds) |c| try l.textCharacters(c.at, c.otherwise);
        // 3. Size.
        var size = try l.patternSize(&ps);
        for (d.conds) |c| try l.textLength(c.at, c.otherwise);
        const cost = l.b.cost;
        var programs: Programs = .{ .l = l, .scope = &scope, .slots = &slots };
        for (conds, d.conds) |*body, c| {
            try l.charge(c.at, body.entries, 0);
            _ = try programs.condition(body, c, &.{});
        }
        size.rule_entries +|= l.b.cost.entries - cost.entries;
        size.bound = least(size.bound, lengthBound(d.body, conds));
        // 4. Intervals.
        try l.patternIntervals(&ps, &slots);
        try programs.checkIntervals();
        // 5. Ambiguity.
        var b = glushkov.Builder.init(l.gpa, &l.b.steps);
        defer b.deinit();
        const built = l.expand(&b, &ps) catch |e| return l.stopped(d.body.at, e);
        const template = try b.template(l.temp, built.root, built.capture_tags);
        var scratch = std.heap.ArenaAllocator.init(l.gpa);
        defer scratch.deinit();
        const finished = b.finish(scratch.allocator(), built.root, null) catch |e| return l.stopped(d.body.at, e);
        const found = finished orelse return l.ambiguous(d.body.at);
        size.use.width = found.width;
        const reads = try l.temp.alloc(bool, slots.captures.items.len);
        const used = try programs.finish(reads, &.{});
        if (d.conds.len > 0) {
            size.operations +|= 1 +| used.operations;
            var literals: std.AutoArrayHashMapUnmanaged(u32, void) = .empty;
            try l.addLiterals(d.at, &literals, size.literals);
            try l.addLiterals(d.at, &literals, programs.literals.items);
            size.literals = literals.keys();
            size.character_steps +|= used.capture_steps;
        }
        size.tagged = size.tagged or d.conds.len > 0;
        try l.patterns.append(l.temp, .{ .size = size, .template = template, .program = used.program, .reads = reads, .has_conds = d.conds.len > 0, .reads_text = ps.reads });
        try l.recordUse(d);
    }

    /// The uses of the file's named patterns, for the compile report.
    fn recordUse(l: *Loader, d: *const syntax.PatternDef) Error!void {
        try l.s.pattern_uses.append(l.arena, .{ .name = d.name, .cost = l.patterns.items[l.patterns.items.len - 1].size.use });
    }

    /// The error of a pattern whose automaton isn't made.
    fn stopped(l: *Loader, at: u32, e: glushkov.Error) Error {
        return switch (e) {
            error.OutOfMemory => error.OutOfMemory,
            error.TooManySteps => schema.tooManySteps(l.s, at),
        };
    }

    fn ambiguous(l: *Loader, at: u32) Error {
        return l.invalid(at, "the pattern is ambiguous: some text has two readings", .{});
    }

    // ── patterns ─────────────────────────────────────────────

    const Resolved = union(enum) {
        none,
        set: CharSet,
        pattern: u32,
    };

    const CaptureInfo = struct {
        at: u32,
        node: u32,
        slot: u32,
        ends: ?[2]Body = null,
        programs: [2]Programs = undefined,
        range: ?[2]i64 = null,
    };

    const PatternState = struct {
        pat: Pattern,
        resolved: []Resolved,
        captures: std.ArrayList(CaptureInfo) = .empty,
        /// Whether it reads the empty text, and digits only.
        reads: Reads = undefined,
    };

    const Reads = struct { empty: bool, digits: bool };

    /// The step of scope and kinds for a pattern (§8.2): its names, ranges,
    /// counts and captures, which are added to `scope` and `slots`.
    /// `binder`: the argument it is matched with, in a clause.
    fn patternScope(l: *Loader, pat: Pattern, scope: *Scope, slots: *Slots, binder: ?u32) Error!PatternState {
        const nodes = pat.nodes;
        try l.step(pat.at, nodes.len);
        const resolved = try l.temp.alloc(Resolved, nodes.len);
        @memset(resolved, .none);
        // Names, ranges and counts.
        for (nodes, resolved) |n, *r| switch (n.data) {
            .ref => |name| r.* = if (glushkov.builtin.byName(name.text)) |set| .{ .set = set } else blk: {
                const ref = l.before(name) orelse return l.invalid(n.at, "{f} is not a character set or pattern defined before", .{errors.quoted(name.text)});
                break :blk switch (ref.kind) {
                    .chars => .{ .set = l.charsets.items[ref.index] },
                    .pattern => .{ .pattern = ref.index },
                    .func => return l.invalid(n.at, "{f} is a function, not a character set or pattern", .{errors.quoted(name.text)}),
                };
            },
            .range => |x| r.* = .{ .set = .{ .ranges = try l.temp.dupe(glushkov.Range, &.{try l.charRange(n.at, x.lo, x.hi)}) } },
            .count => |c| if (c.form == .range and less(c.m, c.n)) return l.invalid(n.at, "a count's upper end is below its lower end", .{}),
            else => {},
        };
        // Top-down: inside a repetition; inside an option or alternative.
        const Around = packed struct { repeated: bool, absent: bool };
        const around = try l.temp.alloc(Around, nodes.len);
        around[nodes.len - 1] = .{ .repeated = false, .absent = false };
        var i = nodes.len;
        while (i > 0) {
            i -= 1;
            const c = around[i];
            var buf: [1]u32 = undefined;
            for (syntax.patternChildren(nodes[i], &buf)) |k| around[k] = switch (nodes[i].data) {
                .star, .count => .{ .repeated = true, .absent = c.absent },
                .opt, .alt => .{ .repeated = c.repeated, .absent = true },
                else => c,
            };
        }
        // Bottom-up: what integer captures need.
        const reads = try l.temp.alloc(Reads, nodes.len);
        for (nodes, 0..) |n, k| reads[k] = switch (n.data) {
            .lit => |t| .{ .empty = t.len == 0, .digits = std.mem.indexOfNone(u8, t, "0123456789") == null },
            .range, .ref => switch (resolved[k]) {
                .set => |s| .{ .empty = false, .digits = s.subsetOf(glushkov.builtin.digit) },
                .pattern => |p| .{ .empty = l.patterns.items[p].reads_text.empty, .digits = l.patterns.items[p].reads_text.digits },
                .none => unreachable,
            },
            .seq, .alt => |parts| blk: {
                var x: Reads = .{ .empty = n.data == .seq, .digits = true };
                for (parts) |q| {
                    x.empty = if (n.data == .seq) x.empty and reads[q].empty else x.empty or reads[q].empty;
                    x.digits = x.digits and reads[q].digits;
                }
                break :blk x;
            },
            .opt, .star => |q| .{ .empty = true, .digits = reads[q].digits },
            .group => |q| reads[q],
            .count => |c| .{ .empty = reads[c.child].empty or c.n.value == @as(?u64, 0), .digits = reads[c.child].digits },
            .capture => |c| reads[c.child],
        };
        // Captures, and named patterns with captures or conditions.
        var ps: PatternState = .{ .pat = pat, .resolved = resolved, .reads = reads[nodes.len - 1] };
        for (nodes, 0..) |n, k| switch (n.data) {
            .ref => if (resolved[k] == .pattern and around[k].repeated and l.patterns.items[resolved[k].pattern].size.tagged) {
                return l.invalid(n.at, "a named pattern with captures or conditions can't stand in a repetition", .{});
            },
            .capture => |c| {
                if (around[k].repeated) return l.invalid(n.at, "a capture can't stand in a repetition (write p for p*1, p? for p*0..1)", .{});
                const slot: u32 = @intCast(slots.captures.items.len);
                const kind: Kind = if (c.range != null) .int else .text;
                const gop = try scope.getOrPut(l.temp, c.name);
                if (gop.found_existing) return l.invalid(n.at, "{f} is bound already", .{errors.quoted(c.name.text)});
                gop.value_ptr.* = .{ .kind = kind, .source = .{ .capture = .{ .slot = slot, .absent = around[k].absent } } };
                try slots.captures.append(l.temp, .{ .kind = kind, .binder = binder });
                var cap: CaptureInfo = .{ .at = n.at, .node = @intCast(k), .slot = slot };
                if (c.range) |r| {
                    if (!reads[c.child].digits) return l.invalid(n.at, "an integer capture reads digits only", .{});
                    if (reads[c.child].empty) return l.invalid(n.at, "an integer capture doesn't accept the empty text", .{});
                    const lo = try l.kindOf(r.lo, null);
                    const hi = try l.kindOf(r.hi, null);
                    if (lo.kind != .int or hi.kind != .int) return l.invalid(n.at, "a capture's range ends are integers", .{});
                    cap.ends = .{ lo.body, hi.body };
                }
                try ps.captures.append(l.temp, cap);
            },
            else => {},
        };
        return ps;
    }

    /// The step of sizes for a pattern: what a use of it costs (§7.3),
    /// computed without expanding it, and added to the load cost with what
    /// its ranges and named patterns add.
    fn patternSize(l: *Loader, ps: *PatternState) Error!PatternSize {
        const nodes = ps.pat.nodes;
        const Part = struct {
            nodes: u64 = 1,
            positions: u64 = 0,
            runs: u64 = 0,
            /// Its longest text and its bound (§9.2); null for none.
            longest: ?u64 = 0,
            bound: ?u64 = 0,
        };
        const parts = try l.temp.alloc(Part, nodes.len);
        var out: PatternSize = .{};
        var literals: std.AutoArrayHashMapUnmanaged(u32, void) = .empty;
        for (nodes, 0..) |n, k| parts[k] = switch (n.data) {
            .lit => |t| blk: {
                const c = eval.codePoints(t);
                break :blk .{ .nodes = 1 + c, .positions = c, .runs = c, .longest = c, .bound = c };
            },
            .range, .ref => switch (ps.resolved[k]) {
                .set => |s| .{ .positions = 1, .runs = s.ranges.len, .longest = 1, .bound = 1 },
                .pattern => |p| blk: {
                    const x = &l.patterns.items[p].size;
                    out.rule_entries +|= x.rule_entries;
                    out.operations +|= x.operations;
                    try l.addLiterals(n.at, &literals, x.literals);
                    out.character_steps +|= x.character_steps;
                    out.tagged = out.tagged or x.tagged;
                    break :blk .{ .nodes = x.use.nodes, .positions = x.use.positions, .runs = x.use.runs, .longest = x.longest, .bound = x.bound };
                },
                .none => unreachable,
            },
            .seq, .alt => |list| blk: {
                var x: Part = .{};
                for (list) |q| {
                    const y = parts[q];
                    x.nodes +|= y.nodes;
                    x.positions +|= y.positions;
                    x.runs +|= y.runs;
                    x.longest = if (n.data == .seq) sum(x.longest, y.longest) else most(x.longest, y.longest);
                    x.bound = if (n.data == .seq) sum(x.bound, y.bound) else most(x.bound, y.bound);
                }
                break :blk x;
            },
            .opt, .star => |q| blk: {
                var x = parts[q];
                x.nodes +|= 1;
                if (n.data == .star) {
                    x.bound = if (x.longest == 0) 0 else null;
                    x.longest = x.bound;
                }
                break :blk x;
            },
            .group => |q| parts[q],
            .capture => |c| blk: {
                var x = parts[c.child];
                x.nodes +|= 1;
                out.tagged = true;
                out.operations +|= 1;
                if (c.range != null) {
                    out.operations +|= 1;
                    if (x.longest == null or x.longest.? > limits.integer_digits) return l.tooLarge(n.at, "an integer capture reads at most {d} digits", .{limits.integer_digits});
                }
                break :blk x;
            },
            .count => |c| blk: {
                const x = parts[c.child];
                const least_count = c.n.capped(std.math.maxInt(u64));
                if (c.form == .open) {
                    const copies = least_count +| 1;
                    const longest: ?u64 = if (x.longest == 0) 0 else null;
                    break :blk .{ .nodes = 2 +| copies *| x.nodes, .positions = copies *| x.positions, .runs = copies *| x.runs, .longest = longest, .bound = longest };
                }
                const m = c.m.capped(std.math.maxInt(u64));
                // `p*0` counts like `p*1`: what it repeats is written.
                const copies = @max(m, 1);
                break :blk .{
                    .nodes = 1 +| copies *| x.nodes +| (m - least_count),
                    .positions = copies *| x.positions,
                    .runs = copies *| x.runs,
                    .longest = times(m, x.longest),
                    .bound = times(m, x.bound),
                };
            },
        };
        const x = parts[nodes.len - 1];
        out.use = .{ .nodes = x.nodes, .positions = x.positions, .runs = x.runs, .width = 1 };
        out.longest = x.longest;
        out.bound = x.bound;
        out.literals = literals.keys();
        try l.charge(ps.pat.at, x.nodes +| out.rule_entries, x.positions *| (x.positions +| x.runs));
        // The ends of its captures' ranges, each a program of its own.
        const cost = l.b.cost;
        for (ps.captures.items) |*cap| if (cap.ends) |*ends| for (ends, &cap.programs) |*body, *program| {
            program.* = .{ .l = l, .scope = &.empty, .slots = &.{} };
            try l.charge(cap.at, body.entries, 0);
            _ = try program.compile(body);
        };
        out.rule_entries +|= l.b.cost.entries - cost.entries;
        return out;
    }

    /// The step of intervals for a pattern: its integer captures' ranges,
    /// evaluated, fit 64 bits and are not empty.
    fn patternIntervals(l: *Loader, ps: *PatternState, slots: *Slots) Error!void {
        for (ps.captures.items) |*cap| {
            if (cap.ends == null) continue;
            const lo = try cap.programs[0].constant();
            const hi = try cap.programs[1].constant();
            if (lo > hi) return l.invalid(cap.at, "the capture's range is empty", .{});
            cap.range = .{ lo, hi };
            slots.captures.items[cap.slot].range = .{ .lo = lo, .hi = hi };
        }
    }

    const Expanded = struct { root: u32, capture_tags: []const u32 };

    /// The expansion of a pattern (§5.5), built bottom-up. Its cost is paid,
    /// so its counts are small.
    fn expand(l: *Loader, b: *glushkov.Builder, ps: *const PatternState) glushkov.Error!Expanded {
        const nodes = ps.pat.nodes;
        const roots = try l.temp.alloc(u32, nodes.len);
        var list: std.ArrayList(u32) = .empty;
        const capture_tags = try l.temp.alloc(u32, ps.captures.items.len);
        var capture: u32 = 0;
        for (nodes, 0..) |n, k| {
            list.clearRetainingCapacity();
            roots[k] = switch (n.data) {
                .lit => |t| blk: {
                    var it = std.unicode.Utf8View.initUnchecked(t).iterator();
                    while (it.nextCodepoint()) |c| try list.append(l.temp, try b.char(c));
                    break :blk try b.seqOf(list.items);
                },
                .range, .ref => switch (ps.resolved[k]) {
                    .set => |set| try b.atom(set),
                    .pattern => |p| blk: {
                        const np = &l.patterns.items[p];
                        const root, const first = try b.instantiate(&np.template);
                        if (!np.has_conds) break :blk root;
                        const caps = try l.arena.alloc(u32, np.template.capture_tags.len);
                        for (np.template.capture_tags, caps) |t, *o| o.* = t + first;
                        break :blk try b.tag(root, .{ .marker = .{ .pattern = p, .captures = caps } });
                    },
                    .none => unreachable,
                },
                .seq, .alt => |parts| blk: {
                    for (parts) |q| try list.append(l.temp, roots[q]);
                    break :blk if (n.data == .seq) try b.seqOf(list.items) else try b.altOf(list.items);
                },
                .opt => |q| try b.opt(roots[q]),
                .star => |q| try b.star(roots[q]),
                .group => |q| roots[q],
                .count => |c| try countOf(l, b, roots[c.child], c),
                .capture => |c| blk: {
                    capture_tags[capture] = b.tagCount();
                    const root = try b.tag(roots[c.child], .{ .capture = .{ .range = ps.captures.items[capture].range, .top = capture } });
                    capture += 1;
                    break :blk root;
                },
            };
        }
        return .{ .root = roots[nodes.len - 1], .capture_tags = capture_tags };
    }

    fn countOf(l: *Loader, b: *glushkov.Builder, child: u32, c: syntax.PNode.Count) glushkov.Error!u32 {
        const n: usize = @intCast(c.n.value.?);
        const m: usize = if (c.form == .open) n + 1 else @intCast(c.m.value.?);
        if (m == 0) return b.none(child);
        // Copies: the part itself first, then fresh ones.
        const copies = try l.temp.alloc(u32, m);
        copies[0] = child;
        for (copies[1..]) |*x| x.* = try b.clone(child);
        if (c.form == .open) {
            copies[n] = try b.star(copies[n]);
        } else if (m > n) {
            // n copies, then m − n copies nested in options: p (p (p)?)?
            var rest = try b.opt(copies[m - 1]);
            var j = m - 1;
            while (j > n) {
                j -= 1;
                rest = try b.opt(try b.seqOf(&.{ copies[j], rest }));
            }
            copies[n] = rest;
            return b.seqOf(copies[0 .. n + 1]);
        }
        return b.seqOf(copies);
    }

    /// A `len` bound (§9.2): the least `n` of the conditions written exactly
    /// `len(c) <= n`, with `c` the capture that is the whole pattern.
    fn lengthBound(pat: Pattern, conds: []const Body) ?u64 {
        const root = pat.nodes[pat.root()];
        if (root.data != .capture) return null;
        var best: ?u64 = null;
        for (conds) |*c| best = least(best, if (lengthCondition(c)) |x| (if (x.name == root.data.capture.name) x.bound else null) else null);
        return best;
    }

    // ── types with rules (rules.md §4, §8.2) ─────────────────

    fn typeDef(l: *Loader, def: *schema.Def) Error!void {
        // Only in the batch runner; a schema binding has reported it.
        if ((try l.types.fetchPut(l.temp, def.name, {})) != null) return l.invalid(def.at, "{f} is defined twice", .{errors.quoted(def.name.text)});
        const rule = def.lang_syntax orelse return;
        l.b.enter(.{ .def = def, .name = def.name, .cost = def.entries * schema.Cost.weight });
        var t: TypeCheck = .{ .l = l, .def = def, .rule = rule };
        try t.place();
        try t.kinds();
        try t.sizes();
        try t.intervals();
        try t.patterns();
        try t.examples();
    }
};

/// What a use of a pattern costs, and a use of a named one adds.
const PatternSize = struct {
    use: UseCost = undefined,
    /// The entries of the conditions and ranges in it (§7.2).
    rule_entries: u64 = 0,
    /// The operations after a match: captures, ranges, and uses of named
    /// patterns with their conditions (§7.4). Without `literals`.
    operations: u64 = 0,
    /// The operations on literals alone that its named patterns' conditions
    /// need, each once (`Loader.literal_operations`): their operands are the
    /// same at every use, so a clause has each of them once (§7.2).
    literals: []const u32 = &.{},
    /// The steps for each character that the conditions of its named
    /// patterns take (§7.5).
    character_steps: u64 = 0,
    /// It has captures or conditions, itself or through named patterns.
    tagged: bool = false,
    longest: ?u64 = null,
    bound: ?u64 = null,
};

/// `len(c) <= n`, exactly, as a whole condition (§9.2).
fn lengthCondition(body: *const Body) ?struct { name: *const Name, bound: u64 } {
    const top = body.nodes[body.nodes.len - 1];
    if (top.data != .cmp or top.data.cmp.op != .le) return null;
    const lhs = body.nodes[top.data.cmp.l];
    const rhs = body.nodes[top.data.cmp.r];
    if (lhs.data != .call or lhs.data.call.callee != .len) return null;
    const arg = body.nodes[lhs.data.call.args[0]];
    if (arg.data != .name or rhs.data != .num) return null;
    return .{ .name = arg.data.name, .bound = rhs.data.num.capped(std.math.maxInt(u64)) };
}

/// The checks of one type's rule, step by step (§8.2).
const TypeCheck = struct {
    l: *Loader,
    def: *schema.Def,
    rule: *const syntax.Rule,
    clauses: std.ArrayList(Clause) = .empty,
    uses: std.ArrayList(UseCost) = .empty,
    operations: u64 = 0,
    /// The first clause that takes too many steps for a character.
    slow: ?struct { clause: *const Clause, steps: u64 } = null,

    const Clause = struct {
        syntax: *const syntax.Clause,
        /// Its case's number; null for a tag clause.
        case: ?u32 = null,
        scope: Scope = .empty,
        slots: Slots = .{},
        /// The binder's nodes, and where each slot stands.
        nodes: []NodeCost = &.{},
        places: std.ArrayList(Place) = .empty,
        conds: []Cond = &.{},
        programs: Programs = undefined,
        operations: u64 = 0,
        /// For a tag clause.
        tag: ?struct { ps: Loader.PatternState, size: PatternSize } = null,
    };

    const Place = struct { node: u32, arg: u32 };

    const Cond = union(enum) {
        is: struct { binder: u32, ps: Loader.PatternState, size: PatternSize = undefined, first_capture: u32 },
        expr: Body,
        /// An expression with the result of one before it.
        again: Body,

        fn body(c: *const Cond) ?*const Body {
            return switch (c.*) {
                .is => null,
                .expr, .again => |*b| b,
            };
        }
    };

    /// A clause in a message.
    const Shown = struct {
        what: []const u8,
        name: []const u8,

        pub fn format(x: Shown, w: *std.Io.Writer) std.Io.Writer.Error!void {
            try w.print("the {s} of {f}", .{ x.what, errors.cutKey(x.name) });
        }
    };

    fn shown(t: *const TypeCheck, c: *const Clause) Shown {
        return switch (c.syntax.form) {
            .tag => .{ .what = "tag clause", .name = t.def.name.text },
            .case => |x| .{ .what = "clause", .name = x.binder.nodes[x.binder.root()].tag.text },
        };
    }

    // 1. Place.
    fn place(t: *TypeCheck) Error!void {
        const l = t.l;
        const def = t.def;
        const rule = t.rule;
        if (def.expr.kind != .variant) return l.invalid(rule.at, "a rule stands only on a variant written directly as the type; put it on a type of its own, such as `type Email = closed < Email String >`", .{});
        if (def.params.len > 0) return l.invalid(rule.at, "a rule stands only on a type without parameters", .{});
        if (def.unknown) return l.invalid(def.at, "{f} has a rule, and its shape names a type the file doesn't define", .{errors.quoted(def.name.text)});
        if (rule.clauses.len == 0) return l.invalid(rule.at, "a rule has at least one clause (where …)", .{});
        var ok = false;
        var bad = false;
        for (rule.examples) |x| if (x.ok) {
            ok = true;
        } else {
            bad = true;
        };
        if (!ok) return l.invalid(rule.at, "a rule has at least one ok example", .{});
        if (!bad) return l.invalid(rule.at, "a rule has at least one bad example", .{});
        const shape = &def.expr.kind.variant.shape;
        try l.step(rule.at, shape.cases.len + rule.clauses.len);
        const taken = try l.temp.alloc(bool, shape.cases.len);
        @memset(taken, false);
        var tagged = false;
        for (rule.clauses) |*cl| {
            var c: Clause = .{ .syntax = cl };
            switch (cl.form) {
                .tag => {
                    if (tagged) return l.invalid(cl.at, "a type has at most one tag clause", .{});
                    tagged = true;
                },
                .case => |x| {
                    const root = x.binder.nodes[x.binder.root()];
                    const k = shape.find(root.tag.text) orelse return l.invalid(root.at, "{f} is not a case of the type", .{errors.quoted(root.tag.text)});
                    if (shape.cases[k].copied) return l.invalid(root.at, "the case {f} is copied by a spread: a clause is for one written in the variant itself", .{errors.quoted(root.tag.text)});
                    if (taken[k]) return l.invalid(root.at, "two clauses for the case {f}", .{errors.quoted(root.tag.text)});
                    taken[k] = true;
                    c.case = k;
                    try t.binder(&c, x.binder, shape.cases[k].args);
                },
            }
            try t.clauses.append(l.temp, c);
        }
        if (tagged) for (t.clauses.items) |*c| if (c.case) |k| {
            if (shape.cases[k].form != .none) return l.invalid(c.syntax.at, "beside a tag clause, which refuses every case with a payload, {f} is never reached", .{t.shown(c)});
        };
    }

    /// A binder fits its case (§4.2): one sub per argument; a name for one
    /// that a rule can read; `_` for any; a nested binder for a type defined
    /// directly as a closed variant of one case.
    fn binder(t: *TypeCheck, c: *Clause, b: syntax.Binder, root_args: []const *const schema.Expr) Error!void {
        const l = t.l;
        const args = try l.temp.alloc([]const *const schema.Expr, b.nodes.len);
        args[b.nodes.len - 1] = root_args;
        // Kept for the sums of nested binders.
        c.nodes = try l.arena.alloc(NodeCost, b.nodes.len);
        c.nodes[b.nodes.len - 1].def = null;
        var i = b.nodes.len;
        while (i > 0) {
            i -= 1;
            const n = &b.nodes[i];
            try l.step(n.at, 1 + n.subs.len);
            if (n.subs.len != args[i].len) return l.invalid(n.at, "{f} has {d} argument{s}: the binder names {d}", .{ errors.quoted(n.tag.text), args[i].len, if (args[i].len == 1) "" else "s", n.subs.len });
            const steps = try l.arena.alloc(u64, 2 * n.subs.len);
            @memset(steps, 0);
            c.nodes[i] = .{ .subs = n.subs, .steps = steps[0..n.subs.len], .total = steps[n.subs.len..], .def = c.nodes[i].def };
            for (n.subs, args[i], 0..) |sub, arg, k| switch (sub) {
                .skip => {},
                .name => |x| {
                    const what = bindable(arg) orelse return l.invalid(x.at, "{f} names an argument of a type a rule can't read: skip it with _", .{errors.quoted(x.name.text)});
                    const gop = try c.scope.getOrPut(l.temp, x.name);
                    if (gop.found_existing) return l.invalid(x.at, "the binder binds {f} twice", .{errors.quoted(x.name.text)});
                    gop.value_ptr.* = .{ .kind = what.kind, .source = .{ .binder = @intCast(c.places.items.len) } };
                    try c.slots.binders.append(l.temp, .{ .kind = what.kind, .range = what.range });
                    try c.places.append(l.temp, .{ .node = @intCast(i), .arg = @intCast(k) });
                },
                .nested => |x| {
                    const inner = &b.nodes[x];
                    const def = singleCase(arg, inner.tag) orelse return l.invalid(inner.at, "{f} binds a type defined directly as a closed variant with this one case", .{errors.quoted(inner.tag.text)});
                    args[x] = def.expr.kind.variant.shape.cases[0].args;
                    c.nodes[x].def = def;
                },
            };
        }
    }

    // 2. Scope and kinds.
    fn kinds(t: *TypeCheck) Error!void {
        const l = t.l;
        for (t.clauses.items) |*c| switch (c.syntax.form) {
            .tag => |x| c.tag = .{ .ps = try l.patternScope(x.pattern, &c.scope, &c.slots, null), .size = undefined },
            .case => |x| {
                c.conds = try l.temp.alloc(Cond, x.conds.len);
                for (x.conds, c.conds) |cond, *o| switch (cond.form) {
                    .is => |is| {
                        const b = c.scope.get(is.name) orelse return l.invalid(is.name_at, "{f} is not bound by the binder", .{errors.quoted(is.name.text)});
                        if (b.source != .binder or b.kind != .text) return l.invalid(is.name_at, "is stands only on a binder name of a String", .{});
                        const first: u32 = @intCast(c.slots.captures.items.len);
                        o.* = .{ .is = .{ .binder = b.source.binder, .first_capture = first, .ps = try l.patternScope(is.pattern, &c.scope, &c.slots, b.source.binder) } };
                    },
                    .expr => |e| o.* = .{ .expr = try l.condition(cond.at, e, &c.scope) },
                };
            },
        };
        try l.textCharacters(t.rule.at, t.rule.by);
        for (t.rule.clauses) |cl| switch (cl.form) {
            .tag => |x| try l.textCharacters(cl.at, x.otherwise),
            .case => |x| for (x.conds) |cond| try l.textCharacters(cond.at, cond.otherwise),
        };
    }

    // 3. Size.
    fn sizes(t: *TypeCheck) Error!void {
        const l = t.l;
        try l.textLength(t.rule.at, t.rule.by);
        for (t.clauses.items) |*c| switch (c.syntax.form) {
            .tag => |x| {
                try l.textLength(c.syntax.at, x.otherwise);
                c.tag.?.size = try l.patternSize(&c.tag.?.ps);
                try t.limit(c, limits.tag_operations, 1 +| c.tag.?.size.operations +| l.literalCount(c.tag.?.size.literals));
            },
            .case => |x| {
                c.programs = .{ .l = l, .scope = &c.scope, .slots = &c.slots };
                var operations: u64 = 0;
                var literals: std.AutoArrayHashMapUnmanaged(u32, void) = .empty;
                for (c.nodes[0 .. c.nodes.len - 1]) |_| operations += 1;
                for (x.conds, c.conds) |cond, *o| {
                    try l.textLength(cond.at, cond.otherwise);
                    switch (o.*) {
                        .is => |*is| {
                            try l.charge(cond.at, 1, 0);
                            is.size = try l.patternSize(&is.ps);
                            operations +|= 1 +| is.size.operations;
                            try l.addLiterals(cond.at, &literals, is.size.literals);
                        },
                        .again => unreachable,
                        .expr => |*body| {
                            try l.charge(cond.at, body.entries, 0);
                            const floats = try t.floatsOf(c, body);
                            operations +|= floats.len;
                            const same = body.*;
                            if (!try c.programs.condition(body, cond, floats)) o.* = .{ .again = same };
                        },
                    }
                }
                operations +|= try c.programs.operations();
                try l.addLiterals(c.syntax.at, &literals, c.programs.literals.items);
                operations +|= l.literalCount(literals.keys());
                try t.limit(c, limits.case_operations, operations);
                c.operations = operations;
            },
        };
    }

    fn limit(t: *TypeCheck, c: *const Clause, max: u64, operations: u64) Error!void {
        t.operations = @max(t.operations, operations);
        if (operations > max) return t.l.tooLarge(c.syntax.at, "{f} takes {d} operations for one value, at most {d} (rules.md §7.4)", .{ t.shown(c), operations, max });
    }

    /// The float arguments a condition names, each once (§6.6).
    fn floatsOf(t: *TypeCheck, c: *const Clause, body: *const Body) Error![]const u32 {
        var out: std.ArrayList(u32) = .empty;
        const mark = t.l.b.names.nextMark();
        for (body.nodes) |*n| if (n.data == .name) {
            const b = c.scope.get(n.data.name).?;
            if (b.kind.float() and n.data.name.note(mark, 0)) try out.append(t.l.temp, b.source.binder);
        };
        return out.items;
    }

    // 4. Intervals.
    fn intervals(t: *TypeCheck) Error!void {
        const l = t.l;
        for (t.clauses.items) |*c| {
            if (c.tag) |*tag| try l.patternIntervals(&tag.ps, &c.slots);
            for (c.conds) |*cond| if (cond.* == .is) try l.patternIntervals(&cond.is.ps, &c.slots);
            if (c.case != null) try c.programs.checkIntervals();
        }
    }

    // 5. Patterns of every clause: ambiguity, a tag clause's tags. 6. The
    // steps for each character. Makes the compiled rule.
    fn patterns(t: *TypeCheck) Error!void {
        const l = t.l;
        const rule = try l.arena.create(eval.TypeRule);
        const cases = try l.arena.alloc(?*const eval.CaseRule, t.def.expr.kind.variant.shape.cases.len);
        @memset(cases, null);
        rule.* = .{ .by = t.rule.by, .tag = null, .cases = cases, .file = l.file };
        var costs: std.ArrayList(ClauseCost) = .empty;
        var tag_steps: ?u64 = null;
        for (t.clauses.items) |*c| switch (c.syntax.form) {
            .tag => |x| {
                const tag = &c.tag.?;
                const used, const found = try t.use(&tag.ps, &tag.size, 0, &.{});
                if (!found.only_tags) return l.invalid(x.pattern.at, "a tag clause's pattern accepts only tags: [A-Z][A-Za-z0-9_]*, never the empty text", .{});
                const steps = 2 * @as(u64, found.width) +| tag.size.character_steps;
                t.checkSteps(c, steps);
                tag_steps = steps;
                rule.tag = .{ .use = used, .operations = 1 +| tag.size.operations +| l.literalCount(tag.size.literals), .steps = steps, .otherwise = x.otherwise };
            },
            .case => |x| {
                cases[c.case.?] = try t.caseRule(c, x.conds);
                try costs.append(l.arena, .{ .tag = x.binder.nodes[x.binder.root()].tag, .at = c.syntax.at, .nodes = c.nodes });
            },
        };
        if (t.slow) |x| return t.tooManySteps(x.clause, x.steps);
        t.def.lang_rule = rule;
        const cost = try l.arena.create(RuleCost);
        cost.* = .{ .operations = t.operations, .tag_steps = tag_steps, .clauses = costs.items, .uses = try l.arena.dupe(UseCost, t.uses.items) };
        t.def.rule_cost = cost;
    }

    /// Keeps the first clause that takes too many steps: an error once the
    /// patterns of every clause are checked (§8.2, step 6).
    fn checkSteps(t: *TypeCheck, c: *const Clause, steps: u64) void {
        if (steps > limits.character_steps and t.slow == null) t.slow = .{ .clause = c, .steps = steps };
    }

    fn tooManySteps(t: *TypeCheck, c: *const Clause, steps: u64) Error {
        return t.l.tooLarge(c.syntax.at, "{f} takes {d} steps for each character of {s}, at most {d} (rules.md §7.5)", .{ t.shown(c), steps, if (c.tag == null) "an argument" else "the tag", limits.character_steps });
    }

    fn caseRule(t: *TypeCheck, c: *Clause, conds: []const syntax.Cond) Error!*const eval.CaseRule {
        const l = t.l;
        try l.step(c.syntax.at, c.places.items.len + c.nodes.len + c.conds.len);
        const steps = try l.temp.alloc(u64, c.places.items.len);
        const captures = try l.temp.alloc(bool, c.slots.captures.items.len);
        const compiled = try c.programs.finish(captures, steps);
        // The `len` bounds of the clause's conditions, by the capture.
        var bounds: std.AutoHashMapUnmanaged(*const Name, u64) = .empty;
        for (c.conds) |*cond| if (cond.body()) |body| if (lengthCondition(body)) |x| {
            const gop = try bounds.getOrPut(l.temp, x.name);
            gop.value_ptr.* = if (gop.found_existing) @min(gop.value_ptr.*, x.bound) else x.bound;
        };
        const read = try l.temp.alloc(bool, c.places.items.len);
        for (compiled.binders, read) |x, *r| r.* = x;
        var out: std.ArrayList(eval.Step) = .empty;
        for (c.conds, conds) |*cond, written| switch (cond.*) {
            .expr => try out.append(l.arena, .cond),
            .again => {},
            .is => |*is| {
                const root = is.ps.pat.nodes[is.ps.pat.root()];
                const bound = if (root.data == .capture) bounds.get(root.data.capture.name) else null;
                const used, const found = try t.use(&is.ps, &is.size, is.first_capture, captures[is.first_capture..]);
                steps[is.binder] +|= 2 * @as(u64, found.width) +| is.size.character_steps;
                read[is.binder] = true;
                try out.append(l.arena, .{ .is = .{ .binder = is.binder, .use = used, .bound = least(is.size.bound, bound), .otherwise = written.otherwise } });
            },
        };
        for (c.places.items, steps) |x, n| {
            t.checkSteps(c, n);
            c.nodes[x.node].steps[x.arg] = n;
        }
        // Only what the clause reads is reached.
        const parent = try l.temp.alloc(Place, c.nodes.len);
        for (c.nodes, 0..) |*node, i| for (node.subs, 0..) |sub, k| if (sub == .nested) {
            parent[sub.nested] = .{ .node = @intCast(i), .arg = @intCast(k) };
        };
        const root: u32 = @intCast(c.nodes.len - 1);
        const reached = try l.temp.alloc(bool, c.nodes.len);
        @memset(reached, false);
        for (c.places.items, read) |x, r| if (r) {
            var n = x.node;
            while (n != root and !reached[n]) : (n = parent[n].node) reached[n] = true;
        };
        const number = try l.temp.alloc(u32, c.nodes.len);
        number[root] = 0;
        var nested: std.ArrayList(eval.Nested) = .empty;
        var i = root;
        while (i > 0) {
            i -= 1;
            if (!reached[i]) continue;
            try nested.append(l.arena, .{ .from = number[parent[i].node], .arg = parent[i].arg });
            number[i] = @intCast(nested.items.len);
        }
        // The slots of what it reads, numbered anew.
        const slot = try l.temp.alloc(u32, c.places.items.len);
        var binders: std.ArrayList(eval.BinderSlot) = .empty;
        for (c.places.items, read, slot, c.slots.binders.items) |x, r, *s, what| if (r) {
            s.* = @intCast(binders.items.len);
            try binders.append(l.arena, .{ .from = number[x.node], .arg = x.arg, .kind = what.kind, .steps = c.nodes[x.node].steps[x.arg] });
        };
        renumber(compiled.program, slot);
        for (out.items) |*o| if (o.* == .is) {
            o.is.binder = slot[o.is.binder];
        };
        const rule = try l.arena.create(eval.CaseRule);
        rule.* = .{ .nested = nested.items, .binders = binders.items, .steps = out.items, .program = compiled.program, .captures = @intCast(captures.len), .operations = c.operations };
        if (c.nodes[root].subs.len == 0) rule.fixed = try eval.checkCase(rule, l.file, l.gpa, &.{});
        return rule;
    }

    /// The automaton of a pattern that the clause uses. `reads`: which of
    /// its captures the clause's conditions read.
    fn use(t: *TypeCheck, ps: *const Loader.PatternState, size: *PatternSize, first_capture: u32, reads: []const bool) Error!struct { eval.Use, glushkov.Builder.Finished } {
        const l = t.l;
        var b = glushkov.Builder.init(l.gpa, &l.b.steps);
        defer b.deinit();
        const expanded = l.expand(&b, ps) catch |e| return l.stopped(ps.pat.at, e);
        // The tags whose text is needed: those with a range, those a
        // condition reads, and named patterns with conditions.
        const needed = try l.temp.alloc(bool, b.tags.items.len);
        for (b.tags.items, needed) |*tag, *n| n.* = switch (tag.*) {
            .capture => |c| c.range != null or (c.top != null and c.top.? < reads.len and reads[c.top.?]),
            .marker => true,
        };
        for (b.tags.items) |*tag| if (tag.* == .marker) {
            for (tag.marker.captures, l.patterns.items[tag.marker.pattern].reads) |i, r| needed[i] = needed[i] or r;
        };
        const finished = b.finish(l.arena, expanded.root, needed) catch |e| return l.stopped(ps.pat.at, e);
        const found = finished orelse return l.ambiguous(ps.pat.at);
        size.use.width = found.width;
        try t.uses.append(l.temp, size.use);
        const tags = try l.arena.dupe(glushkov.Tag, b.tags.items);
        for (tags) |*tag| if (tag.* == .marker) {
            tag.marker.captures = try l.arena.dupe(u32, tag.marker.captures);
        };
        return .{ .{ .automaton = found.automaton, .tags = tags, .first_capture = first_capture }, found };
    }

    // 6. Examples: each a value of the type's shape (§4.4), not run (§10).
    fn examples(t: *TypeCheck) Error!void {
        const l = t.l;
        var scratch = std.heap.ArenaAllocator.init(l.gpa);
        defer scratch.deinit();
        try l.step(t.rule.at, t.rule.examples.len);
        for (t.rule.examples) |x| {
            _ = scratch.reset(.{ .retain_with_limit = 1 << 16 });
            var d: errors.Diagnostic = .{};
            _ = decoding.decode(scratch.allocator(), t.def, x.value, .{ .diagnostic = &d, .rules = false }) catch |e| switch (e) {
                error.OutOfMemory => return error.OutOfMemory,
                error.Haus => return l.invalid(x.at, "the example is not a value of {f}'s shape ({s}: {s})", .{ errors.quoted(t.def.name.text), @tagName(d.code), d.message() }),
            };
        }
    }
};

// ── helpers ──────────────────────────────────────────────────

fn oneCodePoint(t: []const u8) ?u21 {
    if (t.len == 0) return null;
    const n = std.unicode.utf8ByteSequenceLength(t[0]) catch return null;
    if (n != t.len) return null;
    return std.unicode.utf8Decode(t) catch null;
}

/// a < b, for whole numbers of any length.
fn less(a: Num, b: Num) bool {
    return names_mod.order(a.digits, b.digits) == .lt;
}

fn sum(a: ?u64, b: ?u64) ?u64 {
    return if (a != null and b != null) a.? +| b.? else null;
}

fn most(a: ?u64, b: ?u64) ?u64 {
    return if (a != null and b != null) @max(a.?, b.?) else null;
}

/// `m` times `a`; none of a part that may read nothing at all is 0.
fn times(m: u64, a: ?u64) ?u64 {
    if (m == 0) return 0;
    return if (a) |x| m *| x else null;
}

fn least(a: ?u64, b: ?u64) ?u64 {
    if (a == null) return b;
    if (b == null) return a;
    return @min(a.?, b.?);
}

/// 1 + ⌈log₂ k⌉: a lookup in a set of k elements (§7.4).
fn lookupCost(k: usize) u64 {
    return 1 + @as(u64, std.math.log2_int_ceil(usize, k));
}

/// What a binder's name stands for: an argument written as `String`,
/// `Bytes`, a number type, an `Array` or a `Map` (§4.2, §6.1).
fn bindable(arg: *const schema.Expr) ?struct { kind: Kind, range: Interval } {
    const e = arg.strip();
    if (e.kind != .name or e.kind.name.ref != .builtin) return null;
    const S = struct {
        fn int(signed: bool, bits: u7) @typeInfo(@TypeOf(bindable)).@"fn".return_type.? {
            const one: i128 = 1;
            return .{ .kind = .int, .range = if (signed) .{ .lo = -(one << (bits - 1)), .hi = (one << (bits - 1)) - 1 } else .{ .lo = 0, .hi = (one << bits) - 1 } };
        }
    };
    return switch (e.kind.name.ref.builtin) {
        .String => .{ .kind = .text, .range = .{} },
        .Bytes => .{ .kind = .bytes, .range = .{} },
        .Array, .Map => .{ .kind = .collection, .range = .{} },
        .Int8 => S.int(true, 8),
        .Int16 => S.int(true, 16),
        .Int32 => S.int(true, 32),
        .Int64 => S.int(true, 64),
        .UInt8 => S.int(false, 8),
        .UInt16 => S.int(false, 16),
        .UInt32 => S.int(false, 32),
        .Int => .{ .kind = .n_int, .range = .{} },
        .UInt64 => .{ .kind = .n_uint64, .range = .{} },
        .Decimal => .{ .kind = .n_decimal, .range = .{} },
        .Float32 => .{ .kind = .n_f32, .range = .{} },
        .Float64 => .{ .kind = .n_f64, .range = .{} },
        else => null,
    };
}

/// A type name defined directly as a closed variant with exactly one case,
/// spreads resolved, whose tag is `tag` (§4.2).
fn singleCase(arg: *const schema.Expr, tag: *const Name) ?*const schema.Def {
    const e = arg.strip();
    if (e.kind != .name or e.kind.name.args.len != 0 or e.kind.name.ref != .def) return null;
    const d = e.kind.name.ref.def;
    if (d.params.len != 0 or d.expr.kind != .variant) return null;
    const shape = &d.expr.kind.variant.shape;
    return if (shape.closed and shape.cases.len == 1 and shape.cases[0].name == tag) d else null;
}

// ── walking expressions ──────────────────────────────────────

/// How many arguments or elements a pass over a node goes through.
fn partsOf(n: *const syntax.ENode) usize {
    return switch (n.data) {
        .call => |c| c.args.len,
        .in_set => |x| x.items.len,
        else => 0,
    };
}

/// Goes over an expression, its nodes children first, entering the body of
/// a function at a call with a frame of its own. `D` gives each node its
/// value (`node`), and a call of a function that it knows already
/// (`known`); it is told the value of a body once it was entered
/// (`entered`).
fn walk(comptime D: type, d: *D, l: *Loader, body: *const Body) Error!D.Value {
    const Frame = struct { callee: ?u32, body: *const Body, args: []D.Value, values: []D.Value, next: usize = 0 };
    var frames: std.ArrayList(Frame) = .empty;
    const a = l.temp;
    try frames.append(a, .{ .callee = null, .body = body, .args = &.{}, .values = try a.alloc(D.Value, body.nodes.len) });
    outer: while (true) {
        const f = &frames.items[frames.items.len - 1];
        while (f.next < f.body.nodes.len) : (f.next += 1) {
            const n = &f.body.nodes[f.next];
            try l.step(n.at, 1 + partsOf(n));
            if (n.data == .call and n.data.call.callee == .user) {
                const callee = f.body.refs[f.next];
                const args = try a.alloc(D.Value, n.data.call.args.len);
                for (n.data.call.args, args) |i, *o| o.* = f.values[i];
                f.values[f.next] = try d.known(n.at, callee, args) orelse {
                    const inner = &l.fns.items[callee].body;
                    try frames.append(a, .{ .callee = callee, .body = inner, .args = args, .values = try a.alloc(D.Value, inner.nodes.len) });
                    continue :outer;
                };
                continue;
            }
            f.values[f.next] = try d.node(f.callee != null, f.body, f.next, f.values, f.args);
        }
        const done = frames.pop().?;
        const value = done.values[done.values.len - 1];
        if (frames.items.len == 0) return value;
        const up = &frames.items[frames.items.len - 1];
        up.values[up.next] = try d.entered(done.callee.?, done.args, value);
        up.next += 1;
    }
}

// ── kinds (rules.md §6.1, §6.2) ──────────────────────────────

const Kinds = struct {
    l: *Loader,
    /// Null for the end of a capture's range: no names.
    scope: ?*const Scope,

    const Value = struct {
        kind: Kind,
        /// A number literal or a negative literal, as written.
        literal: ?Num = null,
        /// A capture that may be absent (§6.3).
        absent: bool = false,
    };

    fn invalid(k: *Kinds, at: u32, comptime fmt: []const u8, args: anytype) Error {
        return k.l.invalid(at, fmt, args);
    }

    /// The arguments are checked where they are written; at the function's
    /// first call its body is entered, at a later one they are of the kinds
    /// of the first (§6.4).
    pub fn known(k: *Kinds, at: u32, callee: u32, args: []const Value) Error!?Value {
        const f = &k.l.fns.items[callee];
        for (args) |x| {
            try k.present(at, x);
            if (x.kind == .fraction) return k.fraction(at);
        }
        const kinds = f.kinds orelse {
            for (args) |*x| @constCast(x).* = .{ .kind = x.kind };
            return null;
        };
        for (args, kinds.params, 0..) |x, want, i| if (x.kind != want) {
            return k.invalid(at, "argument {d} of {f} is {s}, but {s} at its first call", .{ i + 1, errors.quoted(f.def.name.text), x.kind.shown(), want.shown() });
        };
        return .{ .kind = kinds.result };
    }

    pub fn entered(k: *Kinds, callee: u32, args: []const Value, result: Value) Error!Value {
        const params = try k.l.temp.alloc(Kind, args.len);
        for (args, params) |x, *o| o.* = x.kind;
        k.l.fns.items[callee].kinds = .{ .params = params, .result = result.kind };
        return .{ .kind = result.kind };
    }

    fn fraction(k: *Kinds, at: u32) Error {
        return k.invalid(at, "a number with a fraction is only compared with a Decimal", .{});
    }

    fn present(k: *Kinds, at: u32, x: Value) Error!void {
        if (x.absent) return k.invalid(at, "a capture that may be absent is used only in has(x) or x ?? d", .{});
    }

    fn int(k: *Kinds, at: u32, x: Value) Error!void {
        try k.present(at, x);
        if (x.kind == .fraction) return k.fraction(at);
        if (x.kind != .int) return k.invalid(at, "an integer is needed here, not {s}", .{x.kind.shown()});
    }

    fn cond(k: *Kinds, at: u32, x: Value) Error!void {
        try k.present(at, x);
        if (x.kind != .cond) return k.invalid(at, "a condition is needed here, not {s}", .{x.kind.shown()});
    }

    /// A literal compared with a compared-only number: a fraction with a
    /// `Decimal` only, and one that a float type holds exactly (§6.6).
    fn compared(k: *Kinds, at: u32, kind: Kind, n: Num) Error!void {
        if (n.fraction and kind != .n_decimal) return k.fraction(at);
        const bits: u6 = switch (kind) {
            .n_f64 => 53,
            .n_f32 => 24,
            else => return,
        };
        if (n.value == null or n.value.? > @as(u64, 1) << bits) return k.invalid(at, "a literal compared with {s} is at most 2^{d} in magnitude", .{ kind.shown(), bits });
    }

    fn lookup(k: *Kinds, at: u32, name: *const Name) Error!Binding {
        const scope = k.scope orelse return k.invalid(at, "a capture's range end is a constant: {f} is a name", .{errors.quoted(name.text)});
        return scope.get(name) orelse k.invalid(at, "{f} is not a name in scope here", .{errors.quoted(name.text)});
    }

    pub fn node(k: *Kinds, in_function: bool, body: *const Body, i: usize, values: []const Value, args: []const Value) Error!Value {
        const n = &body.nodes[i];
        const at = n.at;
        switch (n.data) {
            .num, .neglit => |x| return .{ .kind = if (x.fraction) .fraction else .int, .literal = x },
            .str => return .{ .kind = .text },
            .name => |name| {
                if (in_function) return args[body.refs[i]];
                const b = try k.lookup(at, name);
                return .{ .kind = b.kind, .absent = b.source == .capture and b.source.capture.absent };
            },
            .coalesce => |c| {
                const b = try k.lookup(at, c.name);
                if (b.source != .capture) return k.invalid(at, "?? applies to captures only", .{});
                switch (c.lit.data) {
                    .num => |x| {
                        if (b.kind != .int) return k.invalid(at, "the default of ?? on a text capture is a string", .{});
                        if (x.n.fraction) return k.fraction(c.lit.at);
                    },
                    .str => if (b.kind != .text) return k.invalid(at, "the default of ?? on an integer capture is a number", .{}),
                }
                return .{ .kind = b.kind };
            },
            .call => |c| switch (c.callee) {
                .len => {
                    const x = values[c.args[0]];
                    try k.present(at, x);
                    if (x.kind != .text and x.kind != .bytes and x.kind != .collection) return k.invalid(at, "len takes a text, bytes, an array or a map, not {s}", .{x.kind.shown()});
                    return .{ .kind = .int };
                },
                .has => {
                    if (c.args.len != 1 or body.nodes[c.args[0]].data != .name) return k.invalid(at, "has takes a capture", .{});
                    const b = try k.lookup(at, body.nodes[c.args[0]].data.name);
                    if (b.source != .capture) return k.invalid(at, "has applies to captures only", .{});
                    return .{ .kind = .cond };
                },
                .user => unreachable,
            },
            .neg => |x| {
                try k.int(at, values[x]);
                return .{ .kind = .int };
            },
            .not => |x| {
                try k.cond(at, values[x]);
                return .{ .kind = .cond };
            },
            .paren => |x| return .{ .kind = values[x].kind, .absent = values[x].absent },
            .bin => |x| {
                if (x.op == .@"and" or x.op == .@"or") {
                    try k.cond(at, values[x.l]);
                    try k.cond(at, values[x.r]);
                    return .{ .kind = .cond };
                }
                try k.int(at, values[x.l]);
                try k.int(at, values[x.r]);
                return .{ .kind = .int };
            },
            .cmp => |c| {
                const x = values[c.l];
                const y = values[c.r];
                try k.present(at, x);
                try k.present(at, y);
                if (x.kind == y.kind and (x.kind == .int or x.kind.comparedOnly())) return .{ .kind = .cond };
                if (x.kind == .text and y.kind == .text) {
                    if (c.op == .eq or c.op == .ne) return .{ .kind = .cond };
                    return k.invalid(at, "texts are only compared with == and !=", .{});
                }
                inline for (.{ .{ x, y, c.r }, .{ y, x, c.l } }) |p| if (p[0].kind.comparedOnly()) if (p[1].literal) |lit| {
                    try k.compared(at, p[0].kind, lit);
                    body.exempt[p[2]] = true;
                    return .{ .kind = .cond };
                };
                if (x.kind == .fraction or y.kind == .fraction) return k.fraction(at);
                return k.invalid(at, "{s} and {s} can't be compared", .{ x.kind.shown(), y.kind.shown() });
            },
            .in_range => |r| {
                const x = values[r.x];
                try k.present(at, x);
                if (x.kind.comparedOnly()) {
                    for ([_]u32{ r.lo, r.hi }) |end| {
                        const lit = values[end].literal orelse return k.invalid(at, "the ends of a range for {s} are number literals", .{x.kind.shown()});
                        try k.compared(at, x.kind, lit);
                        body.exempt[end] = true;
                    }
                    return .{ .kind = .cond };
                }
                try k.int(at, x);
                try k.int(at, values[r.lo]);
                try k.int(at, values[r.hi]);
                return .{ .kind = .cond };
            },
            .in_set => |s| {
                const x = values[s.x];
                try k.present(at, x);
                if (x.kind != .int and x.kind != .text and !x.kind.comparedOnly()) return k.invalid(at, "in {{…}} takes an integer, a text or a compared-only number, not {s}", .{x.kind.shown()});
                for (s.items) |item| {
                    if ((item.data == .str) != (x.kind == .text)) return k.invalid(item.at, "a set that {s} is looked up in holds {s} literals", .{ x.kind.shown(), if (x.kind == .text) "string" else "number" });
                    if (x.kind == .text) continue;
                    if (x.kind == .int and item.data.num.n.fraction) return k.fraction(item.at);
                    if (x.kind != .int) try k.compared(item.at, x.kind, item.data.num.n);
                }
                return .{ .kind = .cond };
            },
            .@"if" => |x| {
                try k.cond(at, values[x.c]);
                const p = values[x.a];
                const q = values[x.b];
                try k.present(at, p);
                try k.present(at, q);
                if (p.kind == .fraction or q.kind == .fraction) return k.fraction(at);
                if (p.kind != q.kind or (p.kind != .int and p.kind != .cond)) return k.invalid(at, "if takes two integers or two conditions", .{});
                return .{ .kind = p.kind };
            },
        }
    }
};

// ── programs (rules.md §7.2) ─────────────────────────────────

/// The program of the conditions of a clause or a named pattern, or of one
/// end of a capture's range, while it is built: equal operations are one,
/// and each distinct call is compiled once, its entries counted first.
const Programs = struct {
    l: *Loader,
    scope: *const Scope,
    slots: *const Slots,
    nodes: std.ArrayList(Node) = .empty,
    index: std.AutoHashMapUnmanaged(Key, u32) = .empty,
    calls: std.HashMapUnmanaged([]const u32, u32, Loader.SetContext, 80) = .empty,
    conds: std.ArrayList(struct { root: u32, otherwise: ?[]const u8, floats: []const u32 }) = .empty,
    roots: std.AutoHashMapUnmanaged(u32, void) = .empty,
    /// A literal beyond 64 bits used as an integer, found while building,
    /// reported in the step of intervals.
    unfit: ?struct { at: u32, digits: []const u8 } = null,
    /// By node, once the conditions are read (`need`): the condition that
    /// needs it first, plus 1; 0 if none does.
    needed: []u32 = &.{},
    /// By node, once the conditions are read: what a literal or an operation
    /// on literals alone is in `Loader.literal_operations`; `not_literal`
    /// for any other, and for those that no condition needs.
    literal: []u32 = &.{},
    /// The operations among them.
    literals: std.ArrayList(u32) = .empty,

    const not_literal = std.math.maxInt(u32);

    const Value = u32;

    const Op = enum(u8) {
        // Values of their own: `a` is the literal's number, or the slot.
        num,
        str,
        binder,
        capture,
        // Operations.
        neg,
        not,
        add,
        sub,
        mul,
        div,
        mod,
        @"and",
        @"or",
        @"if",
        eq,
        ne,
        lt,
        le,
        gt,
        ge,
        in_range,
        in_set,
        len,
        has,
        default,

        fn isValue(op: Op) bool {
            return @backingInt(op) <= @backingInt(Op.capture);
        }

        fn comparison(op: Op) ?syntax.CmpOp {
            return switch (op) {
                .eq => .eq,
                .ne => .ne,
                .lt => .lt,
                .le => .le,
                .gt => .gt,
                .ge => .ge,
                else => null,
            };
        }
    };

    const Key = struct { op: Op, a: u32 = 0, b: u32 = 0, c: u32 = 0 };

    const Node = struct {
        key: Key,
        /// The kind of its value.
        kind: Kind,
        at: u32,
        range: Interval = .{},

        /// Which of `a`, `b`, `c` are nodes.
        fn operands(n: *const Node) []const u32 {
            const all: *const [3]u32 = @ptrCast(&n.key.a);
            return switch (n.key.op) {
                .num, .str, .binder, .capture, .has, .default => all[0..0],
                .neg, .not, .len, .in_set => all[0..1],
                .@"if", .in_range => all[0..3],
                else => all[0..2],
            };
        }
    };

    fn add(p: *Programs, key: Key, kind: Kind, at: u32) Error!u32 {
        const gop = try p.index.getOrPut(p.l.temp, key);
        if (!gop.found_existing) {
            gop.value_ptr.* = @intCast(p.nodes.items.len);
            try p.nodes.append(p.l.temp, .{ .key = key, .kind = kind, .at = at });
        }
        return gop.value_ptr.*;
    }

    fn compile(p: *Programs, body: *const Body) Error!u32 {
        return walk(Programs, p, p.l, body);
    }

    /// Adds a condition; false when one before it has the same result, so
    /// that it takes no work of its own (its floats would, §7.4).
    fn condition(p: *Programs, body: *const Body, c: syntax.Cond, floats: []const u32) Error!bool {
        const root = try p.compile(body);
        const gop = try p.roots.getOrPut(p.l.temp, root);
        if (gop.found_existing and floats.len == 0) return false;
        try p.conds.append(p.l.temp, .{ .root = root, .otherwise = c.otherwise, .floats = floats });
        return true;
    }

    pub fn known(p: *Programs, at: u32, callee: u32, args: []const u32) Error!?u32 {
        const key = try p.l.temp.alloc(u32, args.len + 1);
        key[0] = callee;
        @memcpy(key[1..], args);
        if (p.calls.getContext(key, .{ .seed = @intFromPtr(p.l) })) |found| return found;
        try p.l.charge(at, p.l.fns.items[callee].body.entries, 0);
        return null;
    }

    pub fn entered(p: *Programs, callee: u32, args: []const u32, value: u32) Error!u32 {
        const key = try p.l.temp.alloc(u32, args.len + 1);
        key[0] = callee;
        @memcpy(key[1..], args);
        try p.calls.putContext(p.l.temp, key, value, .{ .seed = @intFromPtr(p.l) });
        return value;
    }

    pub fn node(p: *Programs, in_function: bool, body: *const Body, i: usize, values: []const u32, args: []const u32) Error!u32 {
        const n = &body.nodes[i];
        const ref = body.refs[i];
        switch (n.data) {
            .num, .neglit => |x| {
                if (!body.exempt[i]) p.fits(n.at, x);
                return p.add(.{ .op = .num, .a = ref }, .int, n.at);
            },
            .str => return p.add(.{ .op = .str, .a = ref }, .text, n.at),
            .name => |name| {
                if (in_function) return args[ref];
                const b = p.scope.get(name).?;
                return switch (b.source) {
                    .binder => |slot| p.add(.{ .op = .binder, .a = slot }, b.kind, n.at),
                    .capture => |c| p.add(.{ .op = .capture, .a = c.slot }, b.kind, n.at),
                };
            },
            .coalesce => |c| {
                const b = p.scope.get(c.name).?;
                if (c.lit.data == .num) p.fits(c.lit.at, c.lit.data.num.n);
                return p.add(.{ .op = .default, .a = b.source.capture.slot, .b = ref }, b.kind, n.at);
            },
            .call => |c| switch (c.callee) {
                .len => return p.add(.{ .op = .len, .a = values[c.args[0]] }, .int, n.at),
                .has => return p.add(.{ .op = .has, .a = p.scope.get(body.nodes[c.args[0]].data.name).?.source.capture.slot }, .cond, n.at),
                .user => unreachable,
            },
            .neg => |x| return p.add(.{ .op = .neg, .a = values[x] }, .int, n.at),
            .not => |x| return p.add(.{ .op = .not, .a = values[x] }, .cond, n.at),
            .paren => |x| return values[x],
            .bin => |x| return p.add(.{ .op = switch (x.op) {
                inline else => |op| @field(Op, @tagName(op)),
            }, .a = values[x.l], .b = values[x.r] }, if (x.op == .@"and" or x.op == .@"or") .cond else .int, n.at),
            .cmp => |x| return p.add(.{ .op = switch (x.op) {
                inline else => |op| @field(Op, @tagName(op)),
            }, .a = values[x.l], .b = values[x.r] }, .cond, n.at),
            .in_range => |x| return p.add(.{ .op = .in_range, .a = values[x.x], .b = values[x.lo], .c = values[x.hi] }, .cond, n.at),
            .in_set => |x| {
                if (p.nodes.items[values[x.x]].kind == .int) for (x.items) |lit| p.fitsSet(lit);
                return p.add(.{ .op = .in_set, .a = values[x.x], .b = ref }, .cond, n.at);
            },
            .@"if" => |x| return p.add(.{ .op = .@"if", .a = values[x.c], .b = values[x.a], .c = values[x.b] }, p.nodes.items[values[x.a]].kind, n.at),
        }
    }

    fn fits(p: *Programs, at: u32, n: Num) void {
        if (p.unfit == null and !n.fitsI64()) p.unfit = .{ .at = at, .digits = n.digits };
    }

    /// A set's element beside an integer: -2^63 fits, as it is no operand.
    fn fitsSet(p: *Programs, lit: syntax.Literal) void {
        const x = lit.data.num;
        const limit: u64 = @as(u64, std.math.maxInt(i64)) + @intFromBool(x.neg);
        if (p.unfit == null and (x.n.value orelse std.math.maxInt(u64)) > limit) p.unfit = .{ .at = lit.at, .digits = x.n.digits };
    }

    // ── what the conditions need ─────────────────────────────

    /// Marks the operations that the conditions' results need, and sums
    /// their count (§7.4), but for those on literals alone (`literals`).
    fn operations(p: *Programs) Error!u64 {
        const a = p.l.temp;
        p.needed = try a.alloc(u32, p.nodes.items.len);
        @memset(p.needed, 0);
        var count: u64 = 0;
        var work: std.ArrayList(u32) = .empty;
        for (p.conds.items, 1..) |c, which| {
            try work.append(a, c.root);
            while (work.pop()) |i| {
                if (p.needed[i] != 0) continue;
                p.needed[i] = @intCast(which);
                const n = &p.nodes.items[i];
                if (n.key.op.isValue()) continue;
                try work.appendSlice(a, n.operands());
            }
        }
        p.literal = try a.alloc(u32, p.nodes.items.len);
        // Operands stand before what takes them.
        for (p.nodes.items, p.needed, p.literal) |*n, needed, *id| {
            id.* = not_literal;
            if (needed == 0) continue;
            const cost: u64 = if (n.key.op.isValue()) 0 else if (n.key.op == .in_set) lookupCost(p.l.sets.items[n.key.b].len) else 1;
            const key = p.literalKey(n) orelse {
                count +|= cost;
                continue;
            };
            const gop = try p.l.literal_operations.getOrPut(a, key);
            gop.value_ptr.* = cost;
            id.* = @intCast(gop.index);
            if (cost > 0) try p.literals.append(a, id.*);
        }
        return count;
    }

    /// The key of a literal or an operation on literals alone, the same in
    /// every program of the file; null for any other.
    fn literalKey(p: *const Programs, n: *const Node) ?Key {
        switch (n.key.op) {
            .num, .str => return n.key,
            .binder, .capture, .has, .default => return null,
            else => {},
        }
        var key = n.key;
        const all: *[3]u32 = @ptrCast(&key.a);
        for (n.operands(), 0..) |x, k| {
            if (p.literal[x] == not_literal) return null;
            all[k] = p.literal[x];
        }
        return key;
    }

    // ── intervals (§6.5) ─────────────────────────────────────

    /// The 64-bit check: every integer operation, needed or not, gets its
    /// interval, which lies within 64 bits.
    fn checkIntervals(p: *Programs) Error!void {
        const l = p.l;
        if (p.unfit) |x| return l.invalid(x.at, "{f} is beyond the 64-bit integers", .{errors.quoted(x.digits)});
        const nodes = p.nodes.items;
        for (nodes) |*n| {
            if (n.kind != .int) continue;
            const k = n.key;
            const A = struct {
                fn of(list: []const Node, i: u32) Interval {
                    return list[i].range;
                }
            };
            n.range = switch (k.op) {
                .num => blk: {
                    const x = l.literals.items[k.a - 1].num;
                    // Another's literal of the same value, or one compared
                    // with a compared-only number, may not fit: no operation
                    // takes it as an integer.
                    const v: i128 = x.n.value orelse 0;
                    break :blk if (x.neg) .{ .lo = -v, .hi = -v } else .{ .lo = v, .hi = v };
                },
                .binder => p.slots.binders.items[k.a].range,
                .capture => p.slots.captures.items[k.a].range,
                .default => blk: {
                    const x = l.literals.items[k.b - 1].num;
                    const v: i128 = if (x.neg) -@as(i128, x.n.value.?) else x.n.value.?;
                    const r = p.slots.captures.items[k.a].range;
                    break :blk .{ .lo = @min(r.lo, v), .hi = @max(r.hi, v) };
                },
                .len => .{ .lo = 0, .hi = eval.len_max },
                .neg => .{ .lo = -A.of(nodes, k.a).hi, .hi = -A.of(nodes, k.a).lo },
                .add => .{ .lo = A.of(nodes, k.a).lo + A.of(nodes, k.b).lo, .hi = A.of(nodes, k.a).hi + A.of(nodes, k.b).hi },
                .sub => .{ .lo = A.of(nodes, k.a).lo - A.of(nodes, k.b).hi, .hi = A.of(nodes, k.a).hi - A.of(nodes, k.b).lo },
                .mul => blk: {
                    // One of them is a literal, a point.
                    const x = A.of(nodes, k.a);
                    const y = A.of(nodes, k.b);
                    const u = x.lo * y.lo;
                    const v = x.hi * y.hi;
                    break :blk .{ .lo = @min(u, v), .hi = @max(u, v) };
                },
                .div => .{ .lo = @divFloor(A.of(nodes, k.a).lo, A.of(nodes, k.b).lo), .hi = @divFloor(A.of(nodes, k.a).hi, A.of(nodes, k.b).lo) },
                .mod => .{ .lo = 0, .hi = A.of(nodes, k.b).lo - 1 },
                .@"if" => .{ .lo = @min(A.of(nodes, k.b).lo, A.of(nodes, k.c).lo), .hi = @max(A.of(nodes, k.b).hi, A.of(nodes, k.c).hi) },
                else => unreachable,
            };
            if (k.op == .num) continue;
            if (n.range.lo < std.math.minInt(i64) or n.range.hi > std.math.maxInt(i64)) return l.invalid(n.at, "the expression may leave the 64-bit integers ({d}..{d})", .{ n.range.lo, n.range.hi });
        }
    }

    /// The value of a constant integer expression, after its 64-bit check.
    fn constant(p: *Programs) Error!i64 {
        try p.checkIntervals();
        const values = try p.l.temp.alloc(i64, p.nodes.items.len);
        for (p.nodes.items, values) |*n, *v| {
            const k = n.key;
            v.* = switch (k.op) {
                .num => p.number(k.a),
                .str => 0,
                .binder, .capture, .has, .default => unreachable,
                .neg => -values[k.a],
                .not => 1 - values[k.a],
                .add => values[k.a] + values[k.b],
                .sub => values[k.a] - values[k.b],
                .mul => values[k.a] * values[k.b],
                .div => @divFloor(values[k.a], values[k.b]),
                .mod => @mod(values[k.a], values[k.b]),
                .@"and" => values[k.a] & values[k.b],
                .@"or" => values[k.a] | values[k.b],
                .@"if" => if (values[k.a] != 0) values[k.b] else values[k.c],
                .in_range => @intFromBool(values[k.b] <= values[k.a] and values[k.a] <= values[k.c]),
                .len => @intCast(p.l.literals.items[p.nodes.items[k.a].key.a - 1].str.chars.?),
                .in_set => @intFromBool(p.literalInSet(k, values[k.a])),
                .eq, .ne, .lt, .le, .gt, .ge => if (p.nodes.items[k.a].kind == .text)
                    @intFromBool((p.nodes.items[k.a].key.a == p.nodes.items[k.b].key.a) == (k.op == .eq))
                else
                    @intFromBool(eval.compare(k.op.comparison().?, std.math.order(values[k.a], values[k.b]))),
            };
        }
        return values[values.len - 1];
    }

    fn literalInSet(p: *Programs, k: Key, value: i64) bool {
        const x = &p.nodes.items[k.a];
        for (p.l.sets.items[k.b]) |id| {
            if (if (x.kind == .text) id == x.key.a else p.integer(id) == value) return true;
        }
        return false;
    }

    /// A number literal's value as a 64-bit integer.
    fn integer(p: *Programs, id: u32) ?i64 {
        const x = p.l.literals.items[id - 1].num;
        const v: i128 = x.n.value orelse return null;
        return std.math.cast(i64, if (x.neg) -v else v);
    }

    fn number(p: *Programs, id: u32) i64 {
        return p.integer(id) orelse 0;
    }

    // ── the finished program ─────────────────────────────────

    const Finished = struct {
        program: eval.Program,
        operations: u64,
        /// The steps for each character of the argument whose captures a
        /// named pattern's conditions read (§7.5).
        capture_steps: u64,
        /// The arguments its operations take.
        binders: []const bool,
    };

    /// The program the conditions run, in `arena`: only what they need, each
    /// operation with the first condition that needs it. Writes which
    /// captures it reads, and the steps it takes for each character of each
    /// argument (§7.5).
    fn finish(p: *Programs, captures: []bool, steps: []u64) Error!Finished {
        const l = p.l;
        const nodes = p.nodes.items;
        try l.b.step(l.s, 0, nodes.len);
        const count = if (p.needed.len == nodes.len) 0 else try p.operations();
        @memset(captures, false);
        @memset(steps, 0);
        const binders = try l.temp.alloc(bool, p.slots.binders.items.len);
        @memset(binders, false);
        var capture_steps: u64 = 0;
        // The operations of each condition, in the order they were made.
        const order = try l.temp.alloc(u32, nodes.len);
        for (order, 0..) |*o, i| o.* = @intCast(i);
        std.mem.sort(u32, order, p.needed, struct {
            fn before(needed: []const u32, x: u32, y: u32) bool {
                return if (needed[x] != needed[y]) needed[x] < needed[y] else x < y;
            }
        }.before);
        var emit: Emit = .{ .p = p, .registers = try l.temp.alloc(u32, nodes.len) };
        // The operations on literals alone are worked out here: a value
        // takes none of them, however often a pattern is used.
        for (nodes, p.literal, 0..) |*n, id, i| if (id != not_literal and !n.key.op.isValue()) {
            emit.registers[i] = @intCast(emit.ops.items.len);
            try emit.ops.append(l.arena, try emit.operation(n));
        };
        const results = try l.temp.alloc(i64, emit.ops.items.len);
        eval.literalOperations(&.{ .ops = emit.ops.items, .constants = emit.constants.items, .conds = &.{} }, results);
        emit = .{ .p = p, .registers = emit.registers, .results = results };
        const conds = try l.arena.alloc(eval.Cond, p.conds.items.len);
        var done: u32 = 1;
        for (order) |i| {
            const n = &nodes[i];
            if (p.needed[i] == 0) continue;
            while (done < p.needed[i]) : (done += 1) conds[done - 1].end = @intCast(emit.ops.items.len);
            switch (n.key.op) {
                .num, .str => {},
                .binder => binders[n.key.a] = true,
                .capture => captures[n.key.a] = true,
                else => if (p.literal[i] == not_literal) {
                    if (n.key.op == .has or n.key.op == .default) captures[n.key.a] = true;
                    emit.registers[i] = @intCast(emit.ops.items.len);
                    try emit.ops.append(l.arena, try emit.operation(n));
                    p.characterSteps(n, steps, &capture_steps);
                },
            }
        }
        while (done <= conds.len) : (done += 1) conds[done - 1].end = @intCast(emit.ops.items.len);
        for (conds, p.conds.items) |*o, c| {
            for (c.floats) |slot| binders[slot] = true;
            o.* = .{ .end = o.end, .value = try emit.ref(c.root), .otherwise = c.otherwise, .floats = try l.arena.dupe(u32, c.floats) };
        }
        return .{ .program = .{ .ops = emit.ops.items, .constants = emit.constants.items, .conds = conds }, .operations = count, .capture_steps = capture_steps, .binders = binders };
    }

    /// The argument whose characters a text or a number is read from.
    const Source = union(enum) { none, binder: u32, capture };

    fn source(p: *const Programs, i: u32) Source {
        const n = &p.nodes.items[i];
        return switch (n.key.op) {
            .binder => .{ .binder = n.key.a },
            .capture, .default => if (n.kind != .text) .none else if (p.slots.captures.items[n.key.a].binder) |b| .{ .binder = b } else .capture,
            else => .none,
        };
    }

    fn characterSteps(p: *const Programs, n: *const Node, steps: []u64, capture_steps: *u64) void {
        const nodes = p.nodes.items;
        const cost: u64 = switch (n.key.op) {
            .eq, .ne, .lt, .le, .gt, .ge, .in_range => 1,
            .in_set => lookupCost(p.l.sets.items[n.key.b].len),
            // Of the argument itself only: a capture's length is known.
            .len => if (nodes[n.key.a].key.op == .binder and nodes[n.key.a].kind == .text) 1 else return,
            else => return,
        };
        const first = p.source(n.key.a);
        const second: Source = if (n.key.op.comparison() != null) p.source(n.key.b) else .none;
        for ([_]Source{ first, if (std.meta.eql(first, second)) .none else second }) |s| switch (s) {
            .none => {},
            .capture => capture_steps.* +|= cost,
            .binder => |slot| switch (p.slots.binders.items[slot].kind) {
                .text, .n_int, .n_decimal => steps[slot] +|= cost,
                // Two numbers of 64 bits are compared at once.
                .n_uint64 => steps[slot] +|= if (n.key.op == .in_set) cost else 0,
                else => {},
            },
        };
    }

    /// Writes operations as eval.zig runs them.
    const Emit = struct {
        p: *Programs,
        registers: []u32,
        ops: std.ArrayList(eval.Op) = .empty,
        constants: std.ArrayList(i64) = .empty,
        /// The results of the operations on literals alone, by their
        /// registers, once they are worked out.
        results: ?[]const i64 = null,

        fn constant(e: *Emit, x: i64) Error!eval.Ref {
            try e.constants.append(e.p.l.arena, x);
            return .{ .kind = .constant, .index = @intCast(e.constants.items.len - 1) };
        }

        fn ref(e: *Emit, i: u32) Error!eval.Ref {
            const n = &e.p.nodes.items[i];
            if (e.results) |results| if (!n.key.op.isValue() and e.p.literal[i] != not_literal) return e.constant(results[e.registers[i]]);
            return switch (n.key.op) {
                .num => e.constant(e.p.number(n.key.a)),
                .binder => .{ .kind = .binder, .index = n.key.a },
                .capture => .{ .kind = .capture, .index = n.key.a },
                .str => unreachable,
                else => .{ .kind = .reg, .index = e.registers[i] },
            };
        }

        fn text(e: *Emit, i: u32) eval.TextRef {
            const n = &e.p.nodes.items[i];
            const literals = e.p.l.literals.items;
            return switch (n.key.op) {
                .str => .{ .literal = literals[n.key.a - 1].str },
                .binder => .{ .binder = n.key.a },
                .capture => .{ .capture = .{ .slot = n.key.a } },
                .default => .{ .capture = .{ .slot = n.key.a, .default = literals[n.key.b - 1].str } },
                else => unreachable,
            };
        }

        fn num(e: *Emit, i: u32) eval.NumRef {
            const n = &e.p.nodes.items[i];
            if (n.key.op == .binder) return .{ .binder = n.key.a };
            return .{ .literal = e.literal(n.key.a) };
        }

        fn literal(e: *Emit, id: u32) eval.Number {
            const x = e.p.l.literals.items[id - 1].num;
            return .of(x.neg, x.n);
        }

        /// The kind of what two operands are compared as.
        fn compared(e: *Emit, a: u32, b: u32) Kind {
            const x = e.p.nodes.items[a].kind;
            return if (x == .int) e.p.nodes.items[b].kind else x;
        }

        fn operation(e: *Emit, n: *const Node) Error!eval.Op {
            const k = n.key;
            const nodes = e.p.nodes.items;
            const isText = struct {
                fn literal(list: []const Node, i: u32) bool {
                    return list[i].key.op == .str;
                }
            };
            switch (k.op) {
                .num, .str, .binder, .capture => unreachable,
                .neg => return .{ .neg = try e.ref(k.a) },
                .not => return .{ .not = try e.ref(k.a) },
                inline .add, .sub, .mul, .div, .mod, .@"and", .@"or" => |op| return @unionInit(eval.Op, @tagName(op), .{ try e.ref(k.a), try e.ref(k.b) }),
                .@"if" => return .{ .@"if" = .{ try e.ref(k.a), try e.ref(k.b), try e.ref(k.c) } },
                .eq, .ne, .lt, .le, .gt, .ge => {
                    const op = k.op.comparison().?;
                    const kind = e.compared(k.a, k.b);
                    if (kind == .text) {
                        if (isText.literal(nodes, k.a) and isText.literal(nodes, k.b)) return .{ .known = (nodes[k.a].key.a == nodes[k.b].key.a) == (op == .eq) };
                        return .{ .cmp_text = .{ .ne = op == .ne, .a = e.text(k.a), .b = e.text(k.b) } };
                    }
                    if (kind.comparedOnly()) return .{ .cmp_num = .{ .op = op, .kind = kind, .a = e.num(k.a), .b = e.num(k.b) } };
                    return .{ .cmp = .{ .op = op, .a = try e.ref(k.a), .b = try e.ref(k.b) } };
                },
                .in_range => {
                    const kind = nodes[k.a].kind;
                    if (kind.comparedOnly()) return .{ .in_range_num = .{ .kind = kind, .x = e.num(k.a), .lo = e.num(k.b), .hi = e.num(k.c) } };
                    return .{ .in_range = .{ try e.ref(k.a), try e.ref(k.b), try e.ref(k.c) } };
                },
                .in_set => return e.set(k),
                .len => {
                    const x = &nodes[k.a];
                    if (x.kind == .text) return .{ .len_text = e.text(k.a) };
                    return .{ .len = x.key.a };
                },
                .has => return .{ .has = k.a },
                .default => {
                    // A text with a default is read where it is used.
                    if (n.kind == .text) return .{ .known = false };
                    return .{ .default = .{ .slot = k.a, .d = e.p.number(k.b) } };
                },
            }
        }

        fn set(e: *Emit, k: Key) Error!eval.Op {
            const l = e.p.l;
            const x = &e.p.nodes.items[k.a];
            const ids = l.sets.items[k.b];
            if (x.kind == .text) {
                if (x.key.op == .str) return .{ .known = std.mem.indexOfScalar(u32, ids, x.key.a) != null };
                const texts = try l.arena.alloc([]const u8, ids.len);
                for (ids, texts) |id, *t| t.* = l.literals.items[id - 1].str.bytes;
                std.mem.sort([]const u8, texts, {}, struct {
                    fn before(_: void, a: []const u8, b: []const u8) bool {
                        return names_mod.order(a, b) == .lt;
                    }
                }.before);
                const literals = try l.arena.dupe(u32, ids);
                std.mem.sort(u32, literals, {}, std.sort.asc(u32));
                const s = try l.arena.create(eval.TextSet);
                s.* = .{ .texts = texts, .literals = literals };
                return .{ .in_texts = .{ .x = e.text(k.a), .set = s } };
            }
            if (x.kind == .int) {
                var list: std.ArrayList(i64) = .empty;
                for (ids) |id| if (e.p.integer(id)) |v| try list.append(l.arena, v);
                std.mem.sort(i64, list.items, {}, std.sort.asc(i64));
                return .{ .in_ints = .{ .x = try e.ref(k.a), .set = list.items } };
            }
            const list = try l.arena.alloc(eval.Number, ids.len);
            for (ids, list) |id, *o| o.* = e.literal(id);
            std.mem.sort(eval.Number, list, x.kind.float(), struct {
                fn before(float: bool, a: eval.Number, b: eval.Number) bool {
                    return (if (float) eval.orderFloats(a, b) else eval.orderDecimals(a, b)) == .lt;
                }
            }.before);
            return .{ .in_nums = .{ .kind = x.kind, .x = e.num(k.a), .set = list } };
        }
    };
};

/// Gives the arguments a program reads their numbers in the compiled rule.
fn renumber(p: eval.Program, slot: []const u32) void {
    const S = struct {
        slot: []const u32,

        fn ref(s: @This(), x: *eval.Ref) void {
            if (x.kind == .binder) x.index = s.slot[x.index];
        }
        fn text(s: @This(), x: *eval.TextRef) void {
            if (x.* == .binder) x.binder = s.slot[x.binder];
        }
        fn num(s: @This(), x: *eval.NumRef) void {
            if (x.* == .binder) x.binder = s.slot[x.binder];
        }
    };
    const s: S = .{ .slot = slot };
    for (@constCast(p.ops)) |*op| switch (op.*) {
        .neg, .not => |*x| s.ref(x),
        .add, .sub, .mul, .div, .mod, .@"and", .@"or" => |*x| for (x) |*r| s.ref(r),
        .@"if", .in_range => |*x| for (x) |*r| s.ref(r),
        .cmp => |*x| {
            s.ref(&x.a);
            s.ref(&x.b);
        },
        .cmp_text => |*x| {
            s.text(&x.a);
            s.text(&x.b);
        },
        .cmp_num => |*x| {
            s.num(&x.a);
            s.num(&x.b);
        },
        .in_range_num => |*x| s.num(&x.x),
        .in_ints => |*x| s.ref(&x.x),
        .in_texts => |*x| s.text(&x.x),
        .in_nums => |*x| s.num(&x.x),
        .len_text => |*x| s.text(x),
        .len => |*x| x.* = slot[x.*],
        .has, .default, .known => {},
    };
    for (@constCast(p.conds)) |*c| {
        s.ref(&c.value);
        for (@constCast(c.floats)) |*x| x.* = slot[x.*];
    }
}
