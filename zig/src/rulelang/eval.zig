//! Checking a value against a loaded rule (rules.md §9): the compiled form
//! of a type's rule, the evaluation of its conditions and patterns, and the
//! messages of §9.3.
//!
//! Conditions are compiled with their functions inlined (at most 4096 nodes,
//! §7.4) into a list of instructions in which every operand comes before its
//! use, so evaluating one is a loop over the list: no recursion, no failure
//! (§9.4). Patterns are position automata (glushkov.zig).

const std = @import("std");
const Allocator = std.mem.Allocator;
const glushkov = @import("glushkov.zig");
const Automaton = glushkov.Automaton;
const syntax = @import("syntax.zig");

/// The kind of an expression (rules.md §6.1).
pub const Kind = enum {
    int,
    text,
    bytes,
    cond,
    /// Compared-only numbers, one kind per type (§6.6).
    n_int,
    n_uint64,
    n_decimal,
    n_f32,
    n_f64,

    pub fn comparedOnly(k: Kind) bool {
        return switch (k) {
            .n_int, .n_uint64, .n_decimal, .n_f32, .n_f64 => true,
            else => false,
        };
    }

    pub fn float(k: Kind) bool {
        return k == .n_f32 or k == .n_f64;
    }
};

/// A number literal compared with a compared-only number: its sign and
/// digits, and its value as a float (exact: §6.6 bounds it for floats).
pub const NumLit = struct {
    neg: bool,
    digits: []const u8,
    float: f64,
};

/// A value while a condition is evaluated.
pub const RVal = union(enum) {
    int: i64,
    bool: bool,
    text: []const u8,
    bytes: []const u8,
    /// A compared-only number.
    num: Number,
};

pub const Number = union(enum) {
    float: f64,
    /// `Int`, `UInt64` and `Decimal`: the normalized literal (spec §2).
    dec: []const u8,
};

pub const Inst = union(enum) {
    int: i64,
    text: []const u8,
    binder: u32,
    /// A capture's value; with a default (`x ?? d`), the default when it
    /// took no part.
    capture: struct { slot: u32, default: ?RVal },
    has: u32,
    len: u32,
    neg: u32,
    not: u32,
    add: [2]u32,
    sub: [2]u32,
    mul: struct { x: u32, k: i64 },
    div: struct { x: u32, k: i64 },
    mod: struct { x: u32, k: i64 },
    @"and": [2]u32,
    @"or": [2]u32,
    /// A comparison; a compared-only number may stand against a literal
    /// on either side (then `l` or `r` is unused).
    cmp: struct { op: syntax.CmpOp, kind: Kind, l: Operand, r: Operand },
    in_range: struct { kind: Kind, x: u32, lo: Operand, hi: Operand },
    in_set: struct { kind: Kind, x: u32, ints: []const i64, texts: []const []const u8, nums: []const NumLit },
    @"if": struct { c: u32, a: u32, b: u32 },
};

pub const Operand = union(enum) {
    inst: u32,
    lit: NumLit,
};

/// A compiled condition.
pub const Program = struct {
    insts: []const Inst,
    root: u32,
    otherwise: ?[]const u8,
    /// The binder slots of floats whose names the condition writes: a NaN
    /// in one fails the condition (§6.6).
    nan_binders: []const u32,
};

/// A named pattern with conditions, as its markers run it (§9.2).
pub const NamedPattern = struct {
    name: []const u8,
    conds: []const Program,
    /// Its own captures: whether each is an integer one.
    integer: []const bool,
};

/// The definitions of one file that its rules use at run time.
pub const FileRules = struct {
    patterns: []const NamedPattern,
};

pub const IsCheck = struct {
    binder: u32,
    automaton: Automaton,
    /// The bound of length first (§9.2), if any.
    bound: ?u64,
    otherwise: ?[]const u8,
    /// The clause's capture slot of each capture written in the pattern.
    capture_slots: []const u32,
};

pub const CondRule = union(enum) {
    is: IsCheck,
    expr: Program,
};

/// A name a binder binds: the path of argument indices from the case to
/// its argument (nested binders), and its kind.
pub const BinderSlot = struct {
    path: []const u32,
    kind: Kind,
};

pub const CaseRule = struct {
    tag: []const u8,
    binders: []const BinderSlot,
    conds: []const CondRule,
    /// The clause's captures (each `is`'s, in order): whether each is an
    /// integer one.
    captures: []const bool,
};

pub const TagRule = struct {
    automaton: Automaton,
    otherwise: ?[]const u8,
};

/// A type's rule, loaded and checked.
pub const TypeRule = struct {
    by: []const u8,
    tag: ?TagRule,
    cases: []const CaseRule,
    file: *const FileRules,

    pub fn caseFor(r: *const TypeRule, tag: []const u8) ?*const CaseRule {
        for (r.cases) |*c| if (std.mem.eql(u8, c.tag, tag)) return c;
        return null;
    }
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
};

pub const does_not_match = "does not match";
pub const out_of_range = "a capture is out of its range";
pub const does_not_hold = "a condition does not hold";

/// What a check needs while it runs (the automaton's states, a condition's
/// values, all freed when it ends) comes from this many bytes on the stack
/// first, and only past them from the allocator it is given. `checkTag`
/// and `checkCase` are never inlined, so the buffer stays out of the frames
/// of the recursive decoder that calls them (spec §7).
const scratch_bytes = 4096;

fn orElse(a: ?[]const u8, b: []const u8) []const u8 {
    return a orelse b;
}

// ── tags and cases ───────────────────────────────────────────

/// Step 1 of §9.1: a tag clause accepts a value without payload whose tag
/// its pattern accepts, checked as `s is p` without length first.
pub noinline fn checkTag(rule: *const TypeRule, gpa: Allocator, tag: []const u8, has_payload: bool) Allocator.Error!Verdict {
    const tc = &(rule.tag orelse return .ok);
    if (has_payload) return .{ .rejected = .{ .text = orElse(tc.otherwise, does_not_match) } };
    var buf: [scratch_bytes]u8 align(16) = undefined;
    var scratch: std.heap.BufferFirstAllocator = .init(&buf, gpa);
    return tagVerdict(tc, rule.file, scratch.allocator(), tag);
}

fn tagVerdict(tc: *const TagRule, file: *const FileRules, gpa: Allocator, tag: []const u8) Allocator.Error!Verdict {
    var result = try matchPattern(&tc.automaton, file, gpa, tag, tc.otherwise);
    defer result.deinit(gpa);
    return result.verdict;
}

/// Step 2 of §9.1: the conditions of a case clause, in source order, with
/// the binder's names bound to `binders` (by slot).
pub noinline fn checkCase(case: *const CaseRule, file: *const FileRules, gpa: Allocator, binders: []const RVal) Allocator.Error!Verdict {
    var buf: [scratch_bytes]u8 align(16) = undefined;
    var scratch: std.heap.BufferFirstAllocator = .init(&buf, gpa);
    return caseVerdict(case, file, scratch.allocator(), binders);
}

fn caseVerdict(case: *const CaseRule, file: *const FileRules, gpa: Allocator, binders: []const RVal) Allocator.Error!Verdict {
    const captures = try gpa.alloc(?RVal, case.captures.len);
    defer gpa.free(captures);
    @memset(captures, null);
    for (case.conds) |*c| switch (c.*) {
        .is => |*is| {
            const s = binders[is.binder].text;
            if (is.bound) |n| {
                if (longerThan(s, n)) return .{ .rejected = .{ .longer = n } };
            }
            var result = try matchPattern(&is.automaton, file, gpa, s, is.otherwise);
            defer result.deinit(gpa);
            if (result.verdict != .ok) return result.verdict;
            for (is.capture_slots, 0..) |slot, k| captures[slot] = result.top[k];
        },
        .expr => |*prog| {
            if (!try holds(prog, gpa, binders, captures)) return .{ .rejected = .{ .text = orElse(prog.otherwise, does_not_hold) } };
        },
    };
    return .ok;
}

/// Whether `s` has more than `n` code points; stops counting past n.
fn longerThan(s: []const u8, n: u64) bool {
    if (s.len <= n) return false;
    var count: u64 = 0;
    for (s) |c| {
        if ((c & 0xC0) != 0x80) {
            count += 1;
            if (count > n) return true;
        }
    }
    return false;
}

const MatchResult = struct {
    verdict: Verdict,
    /// The values of the captures written in the pattern (null: no part).
    top: []?RVal,

    fn deinit(m: *MatchResult, gpa: Allocator) void {
        gpa.free(m.top);
    }
};

/// The match of a pattern and the checks after it, in post-order (§9.2).
fn matchPattern(a: *const Automaton, file: *const FileRules, gpa: Allocator, s: []const u8, otherwise: ?[]const u8) Allocator.Error!MatchResult {
    var tops: usize = 0;
    for (a.tags) |t| if (t == .capture and t.capture.top != null) {
        tops = @max(tops, t.capture.top.? + 1);
    };
    const top = try gpa.alloc(?RVal, tops);
    errdefer gpa.free(top);
    @memset(top, null);
    const spans = try a.match(gpa, s) orelse return .{ .verdict = .{ .rejected = .{ .text = orElse(otherwise, does_not_match) } }, .top = top };
    defer gpa.free(spans);
    for (a.tags, 0..) |t, i| {
        if (!spans[i].took()) continue;
        switch (t) {
            .capture => |c| {
                if (c.range) |r| {
                    const x = digitsValue(s[spans[i].start..spans[i].end]);
                    if (x < r[0] or x > r[1]) return .{ .verdict = .{ .rejected = .{ .text = orElse(otherwise, out_of_range) } }, .top = top };
                }
            },
            .marker => |m| {
                const np = &file.patterns[m.pattern];
                const vals = try gpa.alloc(?RVal, m.captures.len);
                defer gpa.free(vals);
                for (m.captures, vals, np.integer) |tag_id, *val, integer| val.* = captureValue(s, spans[tag_id], integer);
                for (np.conds) |*prog| {
                    if (!try holds(prog, gpa, &.{}, vals)) {
                        return .{ .verdict = .{ .rejected = .{ .text = prog.otherwise orelse orElse(otherwise, does_not_hold) } }, .top = top };
                    }
                }
            },
        }
    }
    for (a.tags, 0..) |t, i| {
        if (t != .capture) continue;
        const k = t.capture.top orelse continue;
        top[k] = captureValue(s, spans[i], t.capture.range != null);
    }
    return .{ .verdict = .ok, .top = top };
}

fn captureValue(s: []const u8, span: Automaton.Span, integer: bool) ?RVal {
    if (!span.took()) return null;
    const text = s[span.start..span.end];
    return if (integer) .{ .int = digitsValue(text) } else .{ .text = text };
}

/// The number decimal digits spell (an integer capture: at most 18 digits,
/// §5.4).
fn digitsValue(text: []const u8) i64 {
    var x: i64 = 0;
    for (text) |c| x = x * 10 + (c - '0');
    return x;
}

// ── conditions ───────────────────────────────────────────────

/// Whether a condition holds: a NaN among the floats it names fails it
/// (§6.6), and otherwise its value.
pub fn holds(prog: *const Program, gpa: Allocator, binders: []const RVal, captures: []const ?RVal) Allocator.Error!bool {
    for (prog.nan_binders) |slot| switch (binders[slot]) {
        .num => |n| if (n == .float and std.math.isNan(n.float)) return false,
        else => {},
    };
    const vals = try gpa.alloc(RVal, prog.insts.len);
    defer gpa.free(vals);
    for (prog.insts, 0..) |*inst, i| vals[i] = evalInst(inst, vals, binders, captures);
    return vals[prog.root].bool;
}

fn evalInst(inst: *const Inst, vals: []const RVal, binders: []const RVal, captures: []const ?RVal) RVal {
    return switch (inst.*) {
        .int => |x| .{ .int = x },
        .text => |t| .{ .text = t },
        .binder => |b| binders[b],
        // A capture that took no part, without a default, is the argument
        // of `has` (§6.3): its value is never read.
        .capture => |c| captures[c.slot] orelse c.default orelse .{ .int = 0 },
        .has => |slot| .{ .bool = captures[slot] != null },
        .len => |x| .{ .int = switch (vals[x]) {
            .text => |t| @intCast(std.unicode.utf8CountCodepoints(t) catch t.len),
            .bytes => |b| @intCast(b.len),
            else => unreachable,
        } },
        // The 64-bit check (§6.5) proved every result fits.
        .neg => |x| .{ .int = -vals[x].int },
        .not => |x| .{ .bool = !vals[x].bool },
        .add => |o| .{ .int = vals[o[0]].int + vals[o[1]].int },
        .sub => |o| .{ .int = vals[o[0]].int - vals[o[1]].int },
        .mul => |m| .{ .int = vals[m.x].int * m.k },
        .div => |m| .{ .int = @divFloor(vals[m.x].int, m.k) },
        .mod => |m| .{ .int = @mod(vals[m.x].int, m.k) },
        .@"and" => |o| .{ .bool = vals[o[0]].bool and vals[o[1]].bool },
        .@"or" => |o| .{ .bool = vals[o[0]].bool or vals[o[1]].bool },
        .cmp => |*c| .{
            .bool = switch (c.kind) {
                // Integers are compared without the operands' general form:
                // their operands are values of the program (sideFor).
                .int => compare(c.op, std.math.order(vals[c.l.inst].int, vals[c.r.inst].int)),
                else => compare(c.op, order(c.kind, operand(c.l, vals), operand(c.r, vals))),
            },
        },
        .in_range => |*r| .{ .bool = switch (r.kind) {
            .int => vals[r.lo.inst].int <= vals[r.x].int and vals[r.x].int <= vals[r.hi.inst].int,
            else => blk: {
                const x: Side = .{ .val = vals[r.x] };
                break :blk order(r.kind, operand(r.lo, vals), x) != .gt and order(r.kind, x, operand(r.hi, vals)) != .gt;
            },
        } },
        .in_set => |*s| .{ .bool = inSet(s.kind, vals[s.x], s.ints, s.texts, s.nums) },
        .@"if" => |f| if (vals[f.c].bool) vals[f.a] else vals[f.b],
    };
}

const Side = union(enum) { val: RVal, lit: NumLit };

fn operand(o: Operand, vals: []const RVal) Side {
    return switch (o) {
        .inst => |i| .{ .val = vals[i] },
        .lit => |l| .{ .lit = l },
    };
}

fn compare(op: syntax.CmpOp, o: ?std.math.Order) bool {
    const ord = o orelse return op == .ne;
    return switch (op) {
        .eq => ord == .eq,
        .ne => ord != .eq,
        .lt => ord == .lt,
        .le => ord != .gt,
        .gt => ord == .gt,
        .ge => ord != .lt,
    };
}

/// The order of two operands of one kind; null when a float is NaN (only
/// reached through a function's body: §6.6 fails the condition first).
fn order(kind: Kind, a: Side, b: Side) ?std.math.Order {
    switch (kind) {
        .int => return std.math.order(a.val.int, b.val.int),
        .text => return std.mem.order(u8, a.val.text, b.val.text),
        .n_f32, .n_f64 => {
            const x = floatOf(a);
            const y = floatOf(b);
            if (std.math.isNan(x) or std.math.isNan(y)) return null;
            return std.math.order(x, y);
        },
        .n_int, .n_uint64, .n_decimal => return compareDecimal(decimalOf(a), decimalOf(b)),
        else => unreachable,
    }
}

fn floatOf(s: Side) f64 {
    return switch (s) {
        .lit => |l| l.float,
        .val => |v| v.num.float,
    };
}

const Dec = struct { neg: bool, digits: []const u8, exp: i64 };

fn decimalOf(s: Side) Dec {
    return switch (s) {
        .lit => |l| .{ .neg = l.neg, .digits = l.digits, .exp = 0 },
        .val => |v| parseDecimal(v.num.dec),
    };
}

/// A normalized literal (spec §2: `-`? digits [`.` digits] [`e` `-`? digits])
/// as its digits and a power of ten.
fn parseDecimal(s: []const u8) Dec {
    var neg = false;
    var i: usize = 0;
    if (i < s.len and s[i] == '-') {
        neg = true;
        i += 1;
    }
    const start = i;
    while (i < s.len and s[i] != 'e') i += 1;
    const mantissa = s[start..i];
    var exp: i64 = 0;
    if (i < s.len) {
        const e = std.fmt.parseInt(i64, s[i + 1 ..], 10) catch 0;
        exp = e;
    }
    // The fraction's digits lower the exponent; the point is dropped by
    // comparing digit strings with their exponents (below).
    if (std.mem.indexOfScalar(u8, mantissa, '.')) |dot| {
        exp -= @intCast(mantissa.len - dot - 1);
        return .{ .neg = neg, .digits = mantissa, .exp = exp };
    }
    return .{ .neg = neg, .digits = mantissa, .exp = exp };
}

/// The significant digits of a mantissa (the point skipped): leading and
/// trailing zeros dropped, with the exponent adjusted for the trailing ones.
const Sig = struct {
    text: []const u8,
    exp: i64,

    fn digitAt(s: Sig, k: usize) u8 {
        // The k-th significant digit, skipping a point.
        var seen: usize = 0;
        for (s.text) |c| {
            if (c == '.') continue;
            if (seen == k) return c;
            seen += 1;
        }
        return '0';
    }
};

fn significant(d: Dec) ?struct { first: usize, count: usize, exp: i64, text: []const u8 } {
    // Digits without the point.
    var count: usize = 0;
    for (d.digits) |c| {
        if (c != '.') count += 1;
    }
    // Leading zeros.
    var lead: usize = 0;
    var k: usize = 0;
    for (d.digits) |c| {
        if (c == '.') continue;
        if (c != '0') break;
        lead += 1;
        k += 1;
    }
    if (lead == count) return null; // zero
    var trail: usize = 0;
    var j = d.digits.len;
    while (j > 0) {
        j -= 1;
        const c = d.digits[j];
        if (c == '.') continue;
        if (c != '0') break;
        trail += 1;
    }
    return .{ .first = lead, .count = count - lead - trail, .exp = d.exp + @as(i64, @intCast(trail)), .text = d.digits };
}

fn nthDigit(text: []const u8, n: usize) u8 {
    var seen: usize = 0;
    for (text) |c| {
        if (c == '.') continue;
        if (seen == n) return c;
        seen += 1;
    }
    return '0';
}

/// Compares two exact decimal numbers.
pub fn compareDecimal(a: Dec, b: Dec) std.math.Order {
    const sa = significant(a);
    const sb = significant(b);
    if (sa == null and sb == null) return .eq;
    const a_neg = sa != null and a.neg;
    const b_neg = sb != null and b.neg;
    if (sa == null) return if (b_neg) .gt else .lt;
    if (sb == null) return if (a_neg) .lt else .gt;
    if (a_neg != b_neg) return if (a_neg) .lt else .gt;
    const mag = compareMagnitude(sa.?, sb.?);
    return if (a_neg) mag.invert() else mag;
}

fn compareMagnitude(a: anytype, b: anytype) std.math.Order {
    // The power of ten of the leading digit.
    const top_a = @as(i64, @intCast(a.count)) + a.exp;
    const top_b = @as(i64, @intCast(b.count)) + b.exp;
    if (top_a != top_b) return std.math.order(top_a, top_b);
    const n = @max(a.count, b.count);
    var k: usize = 0;
    while (k < n) : (k += 1) {
        const x: u8 = if (k < a.count) nthDigit(a.text, a.first + k) else '0';
        const y: u8 = if (k < b.count) nthDigit(b.text, b.first + k) else '0';
        if (x != y) return std.math.order(x, y);
    }
    return .eq;
}

fn inSet(kind: Kind, x: RVal, ints: []const i64, texts: []const []const u8, nums: []const NumLit) bool {
    switch (kind) {
        .int => {
            for (ints) |i| if (i == x.int) return true;
            return false;
        },
        .text => {
            for (texts) |t| if (std.mem.eql(u8, t, x.text)) return true;
            return false;
        },
        else => {
            for (nums) |l| if (order(kind, .{ .val = x }, .{ .lit = l }) == .eq) return true;
            return false;
        },
    }
}

test "decimal comparison" {
    const t = std.testing;
    try t.expectEqual(std.math.Order.eq, compareDecimal(parseDecimal("19.90"), parseDecimal("19.9")));
    try t.expectEqual(std.math.Order.eq, compareDecimal(parseDecimal("-0"), parseDecimal("0.00e5")));
    try t.expectEqual(std.math.Order.lt, compareDecimal(parseDecimal("-1"), parseDecimal("0")));
    try t.expectEqual(std.math.Order.gt, compareDecimal(parseDecimal("1e3"), parseDecimal("999.9")));
    try t.expectEqual(std.math.Order.lt, compareDecimal(parseDecimal("-1e3"), parseDecimal("-999.9")));
    try t.expectEqual(std.math.Order.eq, compareDecimal(parseDecimal("100"), .{ .neg = false, .digits = "100", .exp = 0 }));
    try t.expectEqual(std.math.Order.lt, compareDecimal(parseDecimal("12345678901234567890"), .{ .neg = false, .digits = "99999999999999999999", .exp = 0 }));
}
