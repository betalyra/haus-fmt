//! A loaded rule, and checking a value with it (rules.md §9).
//!
//! The conditions of a clause are programs of operations over registers:
//! each operation is computed at most once for a value, and only those a
//! condition needs are there at all (§7.2). Texts are never computed: a
//! text is an argument, a capture of one, or a literal of the schema.

const std = @import("std");
const Allocator = std.mem.Allocator;
const glushkov = @import("glushkov.zig");
const Automaton = glushkov.Automaton;
const syntax = @import("syntax.zig");
const names = @import("../names.zig");

/// The kinds of expressions (rules.md §6.1).
pub const Kind = enum {
    int,
    text,
    bytes,
    collection,
    cond,
    fraction,
    n_int,
    n_uint64,
    n_decimal,
    n_f32,
    n_f64,

    /// Compared with others of its type and with literals only (§6.6).
    pub fn comparedOnly(k: Kind) bool {
        return switch (k) {
            .n_int, .n_uint64, .n_decimal, .n_f32, .n_f64 => true,
            else => false,
        };
    }

    pub fn float(k: Kind) bool {
        return k == .n_f32 or k == .n_f64;
    }

    /// As a message names it.
    pub fn shown(k: Kind) []const u8 {
        return switch (k) {
            .int => "an integer",
            .text => "a text",
            .bytes => "bytes",
            .collection => "an array or a map",
            .cond => "a condition",
            .fraction => "a number with a fraction",
            .n_int => "an Int",
            .n_uint64 => "a UInt64",
            .n_decimal => "a Decimal",
            .n_f32 => "a Float32",
            .n_f64 => "a Float64",
        };
    }
};

// ── what a rule reads ────────────────────────────────────────

/// The value a binder's name stands for.
pub const RVal = union(enum) {
    int: i64,
    text: []const u8,
    /// The length of bytes, an array or a map.
    size: usize,
    float: f64,
    /// `Int`, `UInt64` and `Decimal`: the normalized literal (spec §2).
    dec: []const u8,
};

/// A text while a value is checked. A literal of the schema is known by
/// its number: two are equal when their numbers are.
pub const Text = struct {
    bytes: []const u8,
    /// 1 and up for a literal.
    literal: u32 = 0,
    /// Its characters, when they are known.
    chars: ?usize = null,

    fn eql(a: Text, b: Text) bool {
        if (a.literal != 0 and b.literal != 0) return a.literal == b.literal;
        return a.bytes.len == b.bytes.len and std.mem.eql(u8, a.bytes, b.bytes);
    }
};

/// Where a text comes from.
pub const TextRef = union(enum) {
    literal: Text,
    binder: u32,
    /// With a default (`x ?? "d"`), that when it took no part.
    capture: struct { slot: u32, default: ?Text = null },
};

/// A compared-only number (§6.6).
pub const NumRef = union(enum) {
    binder: u32,
    literal: Number,
};

/// A number literal compared with one: as a decimal, and as a float, which
/// is exact where it is compared with one.
pub const Number = struct {
    dec: Dec,
    float: f64,

    pub fn of(neg: bool, n: syntax.Num) Number {
        // Those compared with a float are at most 2⁵³.
        const x: f64 = if (n.value != null and n.whole()) @floatFromInt(n.value.?) else 0;
        return .{ .dec = .of(neg, n.digits), .float = if (neg) -x else x };
    }
};

/// An integer or a condition (0 or 1): a register, an operation's result;
/// a constant; or an integer argument or capture.
pub const Ref = struct {
    kind: enum(u2) { reg, constant, binder, capture },
    index: u32,
};

/// An operation; it writes the register of its own number.
pub const Op = union(enum) {
    neg: Ref,
    not: Ref,
    add: [2]Ref,
    sub: [2]Ref,
    mul: [2]Ref,
    div: [2]Ref,
    mod: [2]Ref,
    @"and": [2]Ref,
    @"or": [2]Ref,
    @"if": [3]Ref,
    cmp: struct { op: syntax.CmpOp, a: Ref, b: Ref },
    cmp_text: struct { ne: bool, a: TextRef, b: TextRef },
    cmp_num: struct { op: syntax.CmpOp, kind: Kind, a: NumRef, b: NumRef },
    in_range: [3]Ref,
    in_range_num: struct { kind: Kind, x: NumRef, lo: NumRef, hi: NumRef },
    /// Sorted; numbers beyond 64 bits are left out: no integer is one.
    in_ints: struct { x: Ref, set: []const i64 },
    in_texts: struct { x: TextRef, set: *const TextSet },
    in_nums: struct { kind: Kind, x: NumRef, set: []const Number },
    len_text: TextRef,
    /// `len` of bytes or a collection.
    len: u32,
    has: u32,
    /// `x ?? d`, for an integer capture.
    default: struct { slot: u32, d: i64 },
    /// An operation on literals of the schema only.
    known: bool,
};

/// The texts of an `in { … }`, sorted by length and bytes, and by the
/// numbers of the literals.
pub const TextSet = struct {
    texts: []const []const u8,
    literals: []const u32,

    fn contains(s: *const TextSet, x: Text) bool {
        if (x.literal != 0) return search(u32, s.literals, x.literal, struct {
            fn order(a: u32, b: u32) std.math.Order {
                return std.math.order(a, b);
            }
        }.order);
        return search([]const u8, s.texts, x.bytes, names.order);
    }
};

fn search(comptime T: type, sorted: []const T, x: T, comptime order: fn (T, T) std.math.Order) bool {
    var lo: usize = 0;
    var hi: usize = sorted.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        switch (order(x, sorted[mid])) {
            .eq => return true,
            .lt => hi = mid,
            .gt => lo = mid + 1,
        }
    }
    return false;
}

/// A condition of a program: the operations it needs and those before it
/// don't, up to `end`, and its value.
pub const Cond = struct {
    end: u32,
    value: Ref,
    otherwise: ?[]const u8,
    /// The float arguments whose names the condition writes: a NaN in one
    /// fails it (§6.6).
    floats: []const u32,
};

pub const Program = struct {
    ops: []const Op,
    constants: []const i64,
    conds: []const Cond,
};

// ── rules ────────────────────────────────────────────────────

/// A named pattern with conditions, as its uses run it (§9.2): the
/// captures of its program are its own, by their index.
pub const NamedPattern = struct {
    conds: Program,
};

/// The definitions of one file that its rules use at run time.
pub const FileRules = struct {
    patterns: []const NamedPattern,
};

/// A pattern as a clause uses it.
pub const Use = struct {
    automaton: Automaton,
    tags: []const glushkov.Tag,
    /// The clause's capture slot of the pattern's own first capture.
    first_capture: u32,
};

pub const Step = union(enum) {
    /// `s is p`.
    is: struct {
        binder: u32,
        use: Use,
        /// The bound of length first (§9.2), if any.
        bound: ?u64,
        otherwise: ?[]const u8,
    },
    /// The next condition of the clause's program.
    cond,
};

/// A value inside the case that a nested binder reaches.
pub const Nested = struct {
    /// The arguments it is among: 0 for the case's own, else a nested
    /// binder's number before it, plus 1.
    from: u32,
    arg: u32,
};

/// An argument that the clause reads.
pub const BinderSlot = struct {
    from: u32,
    arg: u32,
    kind: Kind,
    /// The steps the clause takes for each of its characters (§7.5), and
    /// below the operations for each value (§7.4): for the decoder's meter.
    steps: u64 = 0,
};

pub const CaseRule = struct {
    nested: []const Nested,
    binders: []const BinderSlot,
    steps: []const Step,
    program: Program,
    captures: u32,
    operations: u64,
    /// The verdict of a clause for a case without payload, which reads
    /// nothing of a value: found when the schema is loaded (§7.4).
    fixed: ?Verdict = null,
};

pub const TagRule = struct {
    use: Use,
    operations: u64,
    steps: u64,
    otherwise: ?[]const u8,
};

/// A type's rule, loaded and checked.
pub const TypeRule = struct {
    by: []const u8,
    tag: ?TagRule,
    /// The clause of each case of the type, by the case's number.
    cases: []const ?*const CaseRule,
    file: *const FileRules,
};

/// The message of a failure (§9.3): a fixed or written text, or length first.
pub const Message = union(enum) {
    text: []const u8,
    longer: u64,

    pub fn format(m: Message, w: *std.Io.Writer) std.Io.Writer.Error!void {
        switch (m) {
            .text => |t| try w.writeAll(t),
            .longer => |n| try w.print("longer than {d} characters", .{n}),
        }
    }
};

pub const Verdict = union(enum) {
    ok,
    rejected: Message,

    fn no(text: []const u8) Verdict {
        return .{ .rejected = .{ .text = text } };
    }
};

pub const does_not_match = "does not match";
pub const out_of_range = "a capture is out of its range";
pub const does_not_hold = "a condition does not hold";

// ── checking a value ─────────────────────────────────────────

/// The most operations of a clause (§7.4), and so the most registers of
/// its programs, captures and binder names it reads.
pub const max_operations = 96;

/// A capture's value in a match.
const Capture = struct {
    /// Null when it took no part.
    text: ?Text = null,
    int: i64 = 0,
};

/// What the operations of a program read.
const Values = struct {
    binders: []const RVal = &.{},
    captures: []const Capture = &.{},
};

/// Step 1 of §9.1: a tag clause accepts a value without payload whose tag
/// its pattern accepts, checked as `s is p` without length first.
pub noinline fn checkTag(rule: *const TypeRule, gpa: Allocator, tag: []const u8, has_payload: bool) Allocator.Error!Verdict {
    const tc = &(rule.tag orelse return .ok);
    if (has_payload) return .no(tc.otherwise orelse does_not_match);
    return match(&tc.use, rule.file, gpa, tag, tc.otherwise, &.{});
}

/// Step 2 of §9.1: the conditions of a case clause, in source order, with
/// the arguments it reads in `binders`, by slot. Never inlined: its buffers
/// stay out of the frames of the recursive decoder (spec §7.3).
pub noinline fn checkCase(case: *const CaseRule, file: *const FileRules, gpa: Allocator, binders: []const RVal) Allocator.Error!Verdict {
    if (case.fixed) |v| return v;
    var room: Room(Capture) = undefined;
    const captures = try room.take(gpa, case.captures);
    defer room.free(gpa);
    @memset(captures, .{});
    var regs: Room(i64) = undefined;
    var run: Run = .{ .program = &case.program, .values = .{ .binders = binders, .captures = captures }, .regs = try regs.take(gpa, case.program.ops.len) };
    defer regs.free(gpa);
    defer run.deinit();
    for (case.steps) |*step| switch (step.*) {
        .is => |*is| {
            const s = binders[is.binder].text;
            if (is.bound) |n| if (longerThan(s, n)) return .{ .rejected = .{ .longer = n } };
            const v = try match(&is.use, file, gpa, s, is.otherwise, captures[is.use.first_capture..]);
            if (v != .ok) return v;
        },
        .cond => if (!try run.next(gpa)) return .no(run.failed().otherwise orelse does_not_hold),
    };
    return .ok;
}

/// Room for some items while a value is checked: on the stack for a few,
/// else from the allocator. The part on the stack is small, since a safe
/// build fills it whenever it is made.
pub fn Room(comptime T: type) type {
    return struct {
        few: [8]T,
        items: []T,

        const Self = @This();

        pub fn take(r: *Self, gpa: Allocator, n: usize) Allocator.Error![]T {
            r.items = if (n <= r.few.len) r.few[0..n] else try gpa.alloc(T, n);
            return r.items;
        }

        pub fn free(r: *Self, gpa: Allocator) void {
            if (r.items.len > r.few.len) gpa.free(r.items);
        }
    };
}

/// Whether `s` has more than `n` characters; stops counting past n.
fn longerThan(s: []const u8, n: u64) bool {
    if (s.len <= n) return false;
    var count: u64 = 0;
    for (s) |c| {
        count += @intFromBool(c & 0xC0 != 0x80);
        if (count > n) return true;
    }
    return false;
}

/// The match of a pattern and the checks after it, in post-order (§9.2).
/// The texts of the pattern's own captures go to `captures`.
noinline fn match(use: *const Use, file: *const FileRules, gpa: Allocator, s: []const u8, otherwise: ?[]const u8, captures: []Capture) Allocator.Error!Verdict {
    var trail: Automaton.Trail = .{};
    defer trail.deinit(gpa);
    if (!try use.automaton.match(gpa, s, &trail)) return .no(otherwise orelse does_not_match);
    if (use.automaton.zone.len == 0) return .ok;
    // Each needed tag's value, found once.
    var room: Room(Capture) = undefined;
    const values = try room.take(gpa, use.tags.len);
    defer room.free(gpa);
    for (use.tags, use.automaton.spots, values, 0..) |*tag, spot, *value, t| {
        value.* = .{};
        if (spot == null) continue;
        const span = use.automaton.span(&trail, t) orelse continue;
        const text = s[span.start..span.end];
        value.text = .{ .bytes = text, .chars = span.chars };
        switch (tag.*) {
            .capture => |*c| {
                if (c.range) |r| {
                    value.int = digitsValue(text);
                    if (value.int < r[0] or value.int > r[1]) return .no(otherwise orelse out_of_range);
                }
                if (c.top) |k| if (k < captures.len) {
                    captures[k] = value.*;
                };
            },
            .marker => |*m| {
                if (try conditions(&file.patterns[m.pattern].conds, gpa, m.captures, values)) |cond| return .no(cond.otherwise orelse otherwise orelse does_not_hold);
            },
        }
    }
    return .ok;
}

/// The first condition of a named pattern that fails, over the values of
/// its own captures (the tags `own`).
fn conditions(program: *const Program, gpa: Allocator, own: []const u32, values: []const Capture) Allocator.Error!?*const Cond {
    var room: Room(Capture) = undefined;
    const captures = try room.take(gpa, own.len);
    defer room.free(gpa);
    for (own, captures) |i, *o| o.* = values[i];
    var regs: Room(i64) = undefined;
    var run: Run = .{ .program = program, .values = .{ .captures = captures }, .regs = try regs.take(gpa, program.ops.len) };
    defer regs.free(gpa);
    defer run.deinit();
    for (program.conds) |*cond| if (!try run.next(gpa)) return cond;
    return null;
}

/// Works out the operations of a program that takes nothing of a value.
pub fn literalOperations(program: *const Program, results: []i64) void {
    var run: Run = .{ .program = program, .values = .{}, .regs = results };
    std.debug.assert(run.compute(0, @intCast(results.len)));
}

/// The number decimal digits spell (an integer capture: at most 18 digits,
/// §5.4).
fn digitsValue(text: []const u8) i64 {
    var x: i64 = 0;
    for (text) |c| x = x * 10 + (c - '0');
    return x;
}

// ── programs ─────────────────────────────────────────────────

const Big = std.math.big.int.Managed;

/// Registers of any size, all that is allocated for them in one arena.
/// A value has at most 96 operations, so they are few and at most 6,300 bits.
const Wide = struct {
    arena: std.heap.ArenaAllocator,
    regs: []Big = &.{},
};

/// A program run condition by condition.
const Run = struct {
    program: *const Program,
    values: Values,
    cond: u32 = 0,
    done: u32 = 0,
    regs: []i64,
    /// The registers when a length is beyond the default text limit, for
    /// which the 64-bit check was made (§6.5).
    wide: ?Wide = null,

    fn deinit(r: *Run) void {
        if (r.wide) |*w| w.arena.deinit();
    }

    /// Whether the next condition holds.
    fn next(r: *Run, gpa: Allocator) Allocator.Error!bool {
        const cond = &r.program.conds[r.cond];
        r.cond += 1;
        for (cond.floats) |slot| if (std.math.isNan(r.values.binders[slot].float)) return false;
        if (r.wide == null) {
            if (r.compute(r.done, cond.end)) {
                r.done = cond.end;
                return r.get(cond.value) != 0;
            }
            r.wide = .{ .arena = .init(gpa) };
            r.wide.?.regs = try r.wide.?.arena.allocator().alloc(Big, r.regs.len);
            r.done = 0;
        }
        try r.computeWide(&r.wide.?, r.done, cond.end);
        r.done = cond.end;
        return !(try r.getBig(&r.wide.?, cond.value)).eqlZero();
    }

    /// The condition that has just failed.
    fn failed(r: *const Run) *const Cond {
        return &r.program.conds[r.cond - 1];
    }

    inline fn get(r: *const Run, x: Ref) i64 {
        return switch (x.kind) {
            .reg => r.regs[x.index],
            .constant => r.program.constants[x.index],
            .binder => r.values.binders[x.index].int,
            .capture => r.values.captures[x.index].int,
        };
    }

    /// Computes the operations from `from` up to `to`; false when a length
    /// is too large for 64 bits. No operation can fail: the 64-bit check
    /// proved that every result fits, and the literals of `div` and `mod`
    /// are positive.
    fn compute(r: *Run, from: u32, to: u32) bool {
        for (r.program.ops[from..to], r.regs[from..to]) |*op, *out| out.* = switch (op.*) {
            .neg => |a| -r.get(a),
            .not => |a| @intFromBool(r.get(a) == 0),
            .add => |x| r.get(x[0]) + r.get(x[1]),
            .sub => |x| r.get(x[0]) - r.get(x[1]),
            .mul => |x| r.get(x[0]) * r.get(x[1]),
            .div => |x| @divFloor(r.get(x[0]), r.get(x[1])),
            .mod => |x| @mod(r.get(x[0]), r.get(x[1])),
            .@"and" => |x| r.get(x[0]) & r.get(x[1]),
            .@"or" => |x| r.get(x[0]) | r.get(x[1]),
            .@"if" => |x| r.get(if (r.get(x[0]) != 0) x[1] else x[2]),
            .cmp => |*x| @intFromBool(compare(x.op, std.math.order(r.get(x.a), r.get(x.b)))),
            .in_range => |x| blk: {
                const a = r.get(x[0]);
                break :blk @intFromBool(r.get(x[1]) <= a and a <= r.get(x[2]));
            },
            .in_ints => |*x| @intFromBool(search(i64, x.set, r.get(x.x), orderInts)),
            .len => |slot| blk: {
                const n = r.values.binders[slot].size;
                if (n > len_max) return false;
                break :blk @intCast(n);
            },
            .len_text => |x| blk: {
                const t = r.text(x);
                const n = t.chars orelse codePoints(t.bytes);
                if (n > len_max) return false;
                break :blk @intCast(n);
            },
            .has => |slot| @intFromBool(r.values.captures[slot].text != null),
            .default => |x| if (r.values.captures[x.slot].text != null) r.values.captures[x.slot].int else x.d,
            .known => |x| @intFromBool(x),
            .cmp_text => |*x| @intFromBool(r.text(x.a).eql(r.text(x.b)) != x.ne),
            .in_texts => |*x| @intFromBool(x.set.contains(r.text(x.x))),
            .cmp_num, .in_range_num, .in_nums => @intFromBool(r.number(op)),
        };
        return true;
    }

    /// `compute` for integers of any size. What isn't about them is computed
    /// as there, into the register of 64 bits.
    noinline fn computeWide(r: *Run, w: *Wide, from: u32, to: u32) Allocator.Error!void {
        const gpa = w.arena.allocator();
        for (r.program.ops[from..to], w.regs[from..to], from..) |*op, *out, i| {
            out.* = try .init(gpa);
            switch (op.*) {
                .neg => |x| {
                    try out.copy((try r.getBig(w, x)).toConst());
                    out.negate();
                },
                .add => |x| try out.add(&try r.getBig(w, x[0]), &try r.getBig(w, x[1])),
                .sub => |x| try out.sub(&try r.getBig(w, x[0]), &try r.getBig(w, x[1])),
                .mul => |x| try out.mul(&try r.getBig(w, x[0]), &try r.getBig(w, x[1])),
                .div, .mod => |x| {
                    var other: Big = try .init(gpa);
                    const q, const rest = if (op.* == .div) .{ out, &other } else .{ &other, out };
                    try q.divFloor(rest, &try r.getBig(w, x[0]), &try r.getBig(w, x[1]));
                },
                .not => |x| try out.set(@intFromBool((try r.getBig(w, x)).eqlZero())),
                .@"and" => |x| try out.set(@intFromBool(!(try r.getBig(w, x[0])).eqlZero() and !(try r.getBig(w, x[1])).eqlZero())),
                .@"or" => |x| try out.set(@intFromBool(!(try r.getBig(w, x[0])).eqlZero() or !(try r.getBig(w, x[1])).eqlZero())),
                .@"if" => |x| try out.copy((try r.getBig(w, if ((try r.getBig(w, x[0])).eqlZero()) x[2] else x[1])).toConst()),
                .cmp => |*x| try out.set(@intFromBool(compare(x.op, (try r.getBig(w, x.a)).order(try r.getBig(w, x.b))))),
                .in_range => |x| {
                    const a = try r.getBig(w, x[0]);
                    try out.set(@intFromBool((try r.getBig(w, x[1])).order(a) != .gt and a.order(try r.getBig(w, x[2])) != .gt));
                },
                .in_ints => |*x| try out.set(if ((try r.getBig(w, x.x)).toInt(i64)) |a| @intFromBool(search(i64, x.set, a, orderInts)) else |_| 0),
                .len => |slot| try out.set(r.values.binders[slot].size),
                .len_text => |x| {
                    const t = r.text(x);
                    try out.set(t.chars orelse codePoints(t.bytes));
                },
                .has, .default, .known, .cmp_text, .in_texts, .cmp_num, .in_range_num, .in_nums => {
                    std.debug.assert(r.compute(@intCast(i), @intCast(i + 1)));
                    try out.set(r.regs[i]);
                },
            }
        }
    }

    fn getBig(r: *const Run, w: *Wide, x: Ref) Allocator.Error!Big {
        return if (x.kind == .reg) w.regs[x.index] else .initSet(w.arena.allocator(), r.get(x));
    }

    fn text(r: *const Run, t: TextRef) Text {
        return switch (t) {
            .literal => |x| x,
            .binder => |slot| .{ .bytes = r.values.binders[slot].text },
            .capture => |c| r.values.captures[c.slot].text orelse c.default.?,
        };
    }

    noinline fn number(r: *const Run, op: *const Op) bool {
        return switch (op.*) {
            .cmp_num => |*x| compare(x.op, r.order(x.kind, x.a, x.b)),
            .in_range_num => |*x| r.order(x.kind, x.lo, x.x) != .gt and r.order(x.kind, x.x, x.hi) != .gt,
            .in_nums => |*x| if (x.kind.float())
                search(Number, x.set, .{ .float = r.values.binders[x.x.binder].float, .dec = undefined }, orderFloats)
            else
                search(Number, x.set, .{ .float = 0, .dec = .parse(r.values.binders[x.x.binder].dec) }, orderDecimals),
            else => unreachable,
        };
    }

    fn order(r: *const Run, kind: Kind, a: NumRef, b: NumRef) std.math.Order {
        if (kind.float()) return std.math.order(r.float(a), r.float(b));
        return Dec.order(r.dec(a), r.dec(b));
    }

    fn float(r: *const Run, x: NumRef) f64 {
        return switch (x) {
            .literal => |n| n.float,
            .binder => |slot| r.values.binders[slot].float,
        };
    }

    fn dec(r: *const Run, x: NumRef) Dec {
        return switch (x) {
            .literal => |n| n.dec,
            .binder => |slot| .parse(r.values.binders[slot].dec),
        };
    }
};

/// The interval of `len` (§6.5): the default text limit of core §7.
pub const len_max = 16 * 1024 * 1024;

fn orderInts(a: i64, b: i64) std.math.Order {
    return std.math.order(a, b);
}

pub fn orderFloats(a: Number, b: Number) std.math.Order {
    return std.math.order(a.float, b.float);
}

pub fn orderDecimals(a: Number, b: Number) std.math.Order {
    return Dec.order(a.dec, b.dec);
}

pub fn compare(op: syntax.CmpOp, o: std.math.Order) bool {
    return switch (op) {
        .eq => o == .eq,
        .ne => o != .eq,
        .lt => o == .lt,
        .le => o != .gt,
        .gt => o == .gt,
        .ge => o != .lt,
    };
}

/// The code points of a text (valid UTF-8): its bytes but continuations.
pub fn codePoints(text: []const u8) usize {
    var n: usize = 0;
    for (text) |c| n += @intFromBool(c & 0xC0 != 0x80);
    return n;
}

// ── decimals ─────────────────────────────────────────────────

/// An exact decimal number, taken apart so that two are compared digit by
/// digit, whatever their exponents (§9.6).
pub const Dec = struct {
    sign: i2,
    /// Its digits from the first to the last that isn't 0, with the point
    /// if it lies between them.
    digits: []const u8,
    /// The power of ten of the first digit.
    top: i64,

    /// Of a normalized literal (spec §2: `-`? digits [`.` digits]
    /// [`e` `-`? digits]).
    pub fn parse(s: []const u8) Dec {
        const neg = s[0] == '-';
        const body = s[@intFromBool(neg)..];
        const e = std.mem.indexOfScalar(u8, body, 'e') orelse return of(neg, body);
        var d = of(neg, body[0..e]);
        if (d.sign != 0) d.top += std.fmt.parseInt(i64, body[e + 1 ..], 10) catch unreachable; // within the exponent limit
        return d;
    }

    /// Of digits with an optional fraction.
    pub fn of(neg: bool, digits: []const u8) Dec {
        const first = std.mem.indexOfNone(u8, digits, "0.") orelse return .{ .sign = 0, .digits = "", .top = 0 };
        const last = std.mem.lastIndexOfNone(u8, digits, "0.").?;
        const point: i64 = @intCast(std.mem.indexOfScalar(u8, digits, '.') orelse digits.len);
        const at: i64 = @intCast(first);
        return .{ .sign = if (neg) -1 else 1, .digits = digits[first .. last + 1], .top = if (at < point) point - at - 1 else point - at };
    }

    pub fn order(a: Dec, b: Dec) std.math.Order {
        if (a.sign != b.sign) return std.math.order(a.sign, b.sign);
        const o = if (a.top != b.top) std.math.order(a.top, b.top) else digitOrder(a.digits, b.digits);
        return if (a.sign < 0) o.invert() else o;
    }

    fn digitOrder(a: []const u8, b: []const u8) std.math.Order {
        var i: usize = 0;
        var j: usize = 0;
        while (true) : ({
            i += 1;
            j += 1;
        }) {
            if (i < a.len and a[i] == '.') i += 1;
            if (j < b.len and b[j] == '.') j += 1;
            if (i == a.len or j == b.len) return std.math.order(a.len - i, b.len - j);
            if (a[i] != b[j]) return std.math.order(a[i], b[j]);
        }
    }
};

test "decimal comparison" {
    const t = std.testing;
    const Order = std.math.Order;
    const cases = [_]struct { []const u8, []const u8, Order }{
        .{ "19.90", "19.9", .eq },
        .{ "-0", "0.00e5", .eq },
        .{ "-1", "0", .lt },
        .{ "1e3", "999.9", .gt },
        .{ "-1e3", "-999.9", .lt },
        .{ "100", "1e2", .eq },
        .{ "0.05", "0.5", .lt },
        .{ "0.05", "5e-2", .eq },
        .{ "1.05", "1.049", .gt },
        .{ "1234", "12.34e2", .eq },
        .{ "12", "1.25", .gt },
        .{ "12345678901234567890", "99999999999999999999", .lt },
    };
    for (cases) |c| {
        try t.expectEqual(c[2], Dec.order(.parse(c[0]), .parse(c[1])));
        try t.expectEqual(c[2].invert(), Dec.order(.parse(c[1]), .parse(c[0])));
    }
}
