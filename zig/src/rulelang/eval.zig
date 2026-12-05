//! Checking a value against a loaded rule (rules.md §9): the compiled form
//! of a type's rule, the evaluation of its conditions and patterns, and the
//! messages of §9.3.
//!
//! Conditions are compiled with their functions inlined (at most 4096 nodes,
//! §7.4) and their constants folded into a list of instructions over
//! registers, in which every operand comes before its use, so evaluating one
//! is a loop over the list: no recursion, no failure (§9.4). Patterns are
//! position automata with their states cached (glushkov.zig).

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

/// A text a condition reads. Texts are never computed (§6.2): each is a
/// literal, a binder's argument or a capture.
pub const TextRef = union(enum) {
    lit: []const u8,
    binder: u32,
    /// A text capture; with a default (`x ?? "d"`), the default when it
    /// took no part.
    capture: struct { slot: u32, default: ?[]const u8 },
};

/// A compared-only number (§6.6): a binder's argument or a literal.
pub const NumRef = union(enum) {
    binder: u32,
    lit: NumLit,
};

/// An instruction of a condition. Integers and conditions (0 or 1) are
/// registers: a program's constants first, then the integer captures it
/// reads, then one per instruction, written by it from registers before it.
/// Texts, compared-only numbers and sets are read from the program's
/// tables.
pub const Inst = struct {
    op: Op,
    /// The comparison of `cmp_text` and `cmp_num`.
    cmp: syntax.CmpOp = .eq,
    /// The kind of compared-only numbers.
    kind: Kind = .int,
    a: u32 = 0,
    b: u32 = 0,
    c: u32 = 0,

    /// What `a`, `b` and `c` are: registers unless said otherwise.
    pub const Op = enum(u8) {
        /// `a`: a binder slot.
        binder,
        /// `x ?? d` on an integer capture; `a`: its slot, `b`: d.
        capture_or,
        /// `a`: a capture slot.
        has,
        /// Whether any of the captures took part: `a`, `b` the low and high
        /// words of a mask of slots.
        has_any,
        /// `a`: a text.
        len,
        /// `a`: a binder slot.
        len_bytes,
        neg,
        not,
        add,
        sub,
        mul,
        div,
        mod,
        /// `a mod b == c`, `a mod b != c`.
        mod_eq,
        mod_ne,
        @"and",
        @"or",
        eq,
        ne,
        lt,
        le,
        gt,
        ge,
        /// `a`, `b`: texts.
        cmp_text,
        /// `a`, `b`: numbers.
        cmp_num,
        /// `a` in `b`..`c`.
        in_range,
        /// `a`, `b`, `c`: numbers.
        in_range_num,
        /// `b`: a set of integers.
        in_set,
        /// `a`: a text, `b`: a set of texts.
        in_set_text,
        /// `a`: a number, `b`: a set of numbers.
        in_set_num,
        /// `if a then b else c`.
        @"if",
        /// The last instruction of a program.
        end,

        /// Which of `a`, `b`, `c` are registers.
        pub fn registers(op: Op) [3]bool {
            return switch (op) {
                .binder, .has, .has_any, .len, .len_bytes, .cmp_text, .cmp_num, .in_range_num, .in_set_text, .in_set_num, .end => .{ false, false, false },
                .capture_or => .{ false, true, false },
                .neg, .not, .in_set => .{ true, false, false },
                .add, .sub, .mul, .div, .mod, .@"and", .@"or", .eq, .ne, .lt, .le, .gt, .ge => .{ true, true, false },
                .in_range, .@"if", .mod_eq, .mod_ne => .{ true, true, true },
            };
        }
    };
};

/// Conditions that follow each other, compiled together: they share their
/// registers and are evaluated at once (nothing is partial, §9.4), then
/// checked in source order.
pub const Program = struct {
    /// The first registers.
    consts: []const i64,
    /// The next registers: the values of these integer captures (slots).
    loads: []const u32,
    insts: []const Inst,
    texts: []const TextRef,
    nums: []const NumRef,
    int_sets: []const []const i64,
    text_sets: []const []const []const u8,
    num_sets: []const []const NumLit,
    conds: []const Cond,
};

pub const Cond = struct {
    /// The register of the condition's value.
    reg: u32,
    otherwise: ?[]const u8,
    /// The binder slots of floats whose names the condition writes: a NaN
    /// in one fails the condition (§6.6).
    nan_binders: []const u32,
};

/// A named pattern with conditions, as its markers run it (§9.2).
pub const NamedPattern = struct {
    name: []const u8,
    /// Its conditions, over its own captures by their index.
    conds: Program,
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

fn orElse(a: ?[]const u8, b: []const u8) []const u8 {
    return a orelse b;
}

// ── tags and cases ───────────────────────────────────────────
//
// What a check needs while it runs (the tags' spans and values, a program's
// registers, the states read where a reading is followed back) is on the
// stack up to fixed sizes, and only past them from the allocator it is
// given, freed in the reverse order before the check ends. `checkCase` and
// the tag clause's match are never inlined, so these buffers stay out of
// the frames of the recursive decoder that calls them (spec §7).

/// Step 1 of §9.1: a tag clause accepts a value without payload whose tag
/// its pattern accepts, checked as `s is p` without length first.
pub fn checkTag(rule: *const TypeRule, gpa: Allocator, tag: []const u8, has_payload: bool) Allocator.Error!Verdict {
    const tc = &(rule.tag orelse return .ok);
    if (has_payload) return .{ .rejected = .{ .text = orElse(tc.otherwise, does_not_match) } };
    return tagVerdict(tc, rule.file, gpa, tag);
}

noinline fn tagVerdict(tc: *const TagRule, file: *const FileRules, gpa: Allocator, tag: []const u8) Allocator.Error!Verdict {
    var message: []const u8 = undefined;
    if (try matchPattern(&tc.automaton, file, gpa, tag, tc.otherwise, &.{}, &.{}, &message)) return .ok;
    return .{ .rejected = .{ .text = message } };
}

/// Step 2 of §9.1: the conditions of a case clause, in source order, with
/// the binder's names bound to `binders` (by slot).
pub noinline fn checkCase(case: *const CaseRule, file: *const FileRules, gpa: Allocator, binders: []const RVal) Allocator.Error!Verdict {
    // Each `is` writes its captures before a condition after it reads them
    // (§5.4).
    const count = case.captures.len;
    var capture_buf: [max_tags]Capture = undefined;
    const captures = if (count <= max_tags) capture_buf[0..count] else try gpa.alloc(Capture, count);
    defer if (count > max_tags) gpa.free(captures);
    for (case.conds) |*c| switch (c.*) {
        .is => |*is| {
            const s = binders[is.binder].text;
            if (is.bound) |n| {
                if (longerThan(s, n)) return .{ .rejected = .{ .longer = n } };
            }
            var message: []const u8 = undefined;
            if (!try matchPattern(&is.automaton, file, gpa, s, is.otherwise, captures, is.capture_slots, &message)) return .{ .rejected = .{ .text = message } };
        },
        .expr => |*prog| {
            if (try failing(prog, gpa, binders, captures)) |cond| return .{ .rejected = .{ .text = orElse(cond.otherwise, does_not_hold) } };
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

/// A capture's value in a match: the text it read, and the number its
/// digits spell when it is an integer capture.
pub const Capture = struct {
    /// Null when it took no part.
    text: ?[]const u8,
    int: i64 = 0,

    pub const none: Capture = .{ .text = null };

    fn took(c: Capture) bool {
        return c.text != null;
    }
};

/// The most tags of an `is` or tag clause's pattern: the captures and
/// markers of one pattern (rules.md §7.1). More take memory from `gpa`.
const max_tags = 32;

/// The match of a pattern and the checks after it, in post-order (§9.2):
/// whether they hold, else the failure's message in `message`. When they
/// hold, the values of the captures written in the pattern go to `captures`
/// at their `slots`. (A message, not a `Verdict`: copying unions costs more
/// than building one where it is returned.)
fn matchPattern(a: *const Automaton, file: *const FileRules, gpa: Allocator, s: []const u8, otherwise: ?[]const u8, captures: []Capture, slots: []const u32, message: *[]const u8) Allocator.Error!bool {
    const nt = a.tags.len;
    var span_buf: [max_tags]Automaton.Span = @splat(.none);
    const spans = if (nt <= max_tags) span_buf[0..nt] else try gpa.alloc(Automaton.Span, nt);
    defer if (nt > max_tags) gpa.free(spans);
    if (nt > max_tags) @memset(spans, .none);
    if (!try a.match(gpa, s, spans)) {
        message.* = orElse(otherwise, does_not_match);
        return false;
    }
    // Each tag's value, read once (markers have none).
    var val_buf: [max_tags]Capture = undefined;
    const vals = if (nt <= max_tags) val_buf[0..nt] else try gpa.alloc(Capture, nt);
    defer if (nt > max_tags) gpa.free(vals);
    for (a.tags, spans, vals) |*t, span, *val| {
        val.* = .none;
        if (!span.took()) continue;
        switch (t.*) {
            .capture => |*c| {
                const text = s[span.start..span.end];
                val.* = .{ .text = text };
                if (c.range) |r| {
                    const x = digitsValue(text);
                    if (x < r[0] or x > r[1]) {
                        message.* = orElse(otherwise, out_of_range);
                        return false;
                    }
                    val.int = x;
                }
            },
            .marker => |*m| {
                var own_buf: [max_tags]Capture = undefined;
                const own = if (m.captures.len <= max_tags) own_buf[0..m.captures.len] else try gpa.alloc(Capture, m.captures.len);
                defer if (m.captures.len > max_tags) gpa.free(own);
                for (m.captures, own) |tag_id, *o| o.* = vals[tag_id];
                if (try failing(&file.patterns[m.pattern].conds, gpa, &.{}, own)) |cond| {
                    message.* = cond.otherwise orelse orElse(otherwise, does_not_hold);
                    return false;
                }
            },
        }
    }
    // A tag clause's captures are seen by nothing (no slots).
    if (slots.len > 0) for (a.tags, vals) |*t, val| {
        if (t.* != .capture) continue;
        const k = t.capture.top orelse continue;
        captures[slots[k]] = val;
    };
    return true;
}

/// The number decimal digits spell (an integer capture: at most 18 digits,
/// §5.4).
fn digitsValue(text: []const u8) i64 {
    // Two digits at a time: half the chain of multiplications.
    var x: i64 = 0;
    var i: usize = text.len % 2;
    if (i == 1) x = text[0] - '0';
    while (i < text.len) : (i += 2) x = x * 100 + @as(i64, text[i] - '0') * 10 + (text[i + 1] - '0');
    return x;
}

// ── conditions ───────────────────────────────────────────────

/// The registers of a program up to this many come from the stack.
const stack_registers = 64;

/// The first of a program's conditions that fails, in source order, or
/// null when all hold. A NaN among the floats a condition names fails it
/// (§6.6); otherwise its value decides.
pub fn failing(prog: *const Program, gpa: Allocator, binders: []const RVal, captures: []const Capture) Allocator.Error!?*const Cond {
    const n = prog.consts.len + prog.loads.len + prog.insts.len;
    var buf: [stack_registers]i64 = undefined;
    const regs = if (n <= stack_registers) buf[0..n] else try gpa.alloc(i64, n);
    defer if (n > stack_registers) gpa.free(regs);
    run(prog, regs, binders, captures);
    for (prog.conds) |*cond| {
        for (cond.nan_binders) |slot| switch (binders[slot]) {
            .num => |x| if (x == .float and std.math.isNan(x.float)) return cond,
            else => {},
        };
        if (regs[cond.reg] == 0) return cond;
    }
    return null;
}

/// Fills the registers: the constants, then each instruction's value. Each
/// instruction jumps to the next itself (a labeled switch), so each has its
/// own prediction of what follows.
fn run(prog: *const Program, regs: []i64, binders: []const RVal, captures: []const Capture) void {
    // A loop, not a call: programs have few constants.
    for (regs[0..prog.consts.len], prog.consts) |*r, x| r.* = x;
    for (regs[prog.consts.len..][0..prog.loads.len], prog.loads) |*r, slot| r.* = captures[slot].int;
    const insts = prog.insts;
    const out = regs[prog.consts.len + prog.loads.len ..];
    var pc: usize = 0;
    run: switch (insts[0].op) {
        .end => {},
        inline else => |op| {
            out[pc] = value(op, prog, &insts[pc], regs, binders, captures);
            pc += 1;
            continue :run insts[pc].op;
        },
    }
}

/// The value of an instruction of the operation `op`.
inline fn value(comptime op: Inst.Op, prog: *const Program, inst: *const Inst, regs: []const i64, binders: []const RVal, captures: []const Capture) i64 {
    const a = inst.a;
    const b = inst.b;
    return switch (op) {
        .binder => binders[a].int,
        .capture_or => if (captures[a].took()) captures[a].int else regs[b],
        .has => @intFromBool(captures[a].took()),
        .has_any => blk: {
            var mask = @as(u64, b) << 32 | a;
            while (mask != 0) : (mask &= mask - 1) {
                if (captures[@ctz(mask)].took()) break :blk 1;
            }
            break :blk 0;
        },
        .len => @intCast(codePoints(textOf(prog.texts[a], binders, captures))),
        .len_bytes => @intCast(binders[a].bytes.len),
        // The 64-bit check (§6.5) proved every result fits, and `k` of
        // `div` and `mod` is positive.
        .neg => -regs[a],
        .not => @intFromBool(regs[a] == 0),
        .add => regs[a] + regs[b],
        .sub => regs[a] - regs[b],
        .mul => regs[a] * regs[b],
        .div => @divFloor(regs[a], regs[b]),
        .mod => @mod(regs[a], regs[b]),
        .mod_eq => @intFromBool(@mod(regs[a], regs[b]) == regs[inst.c]),
        .mod_ne => @intFromBool(@mod(regs[a], regs[b]) != regs[inst.c]),
        .@"and" => regs[a] & regs[b],
        .@"or" => regs[a] | regs[b],
        .eq => @intFromBool(regs[a] == regs[b]),
        .ne => @intFromBool(regs[a] != regs[b]),
        .lt => @intFromBool(regs[a] < regs[b]),
        .le => @intFromBool(regs[a] <= regs[b]),
        .gt => @intFromBool(regs[a] > regs[b]),
        .ge => @intFromBool(regs[a] >= regs[b]),
        .cmp_text => blk: {
            const x = textOf(prog.texts[a], binders, captures);
            const y = textOf(prog.texts[b], binders, captures);
            break :blk @intFromBool(switch (inst.cmp) {
                .eq => std.mem.eql(u8, x, y),
                .ne => !std.mem.eql(u8, x, y),
                else => compare(inst.cmp, std.mem.order(u8, x, y)),
            });
        },
        .in_range => @intFromBool(regs[b] <= regs[a] and regs[a] <= regs[inst.c]),
        .in_set => blk: {
            for (prog.int_sets[b]) |x| if (x == regs[a]) break :blk 1;
            break :blk 0;
        },
        .@"if" => if (regs[a] != 0) regs[b] else regs[inst.c],
        .cmp_num, .in_range_num, .in_set_text, .in_set_num => readInst(prog, inst, binders, captures),
        .end => unreachable,
    };
}

/// The code points of a text (valid UTF-8): its bytes but continuations.
fn codePoints(text: []const u8) usize {
    var n: usize = 0;
    for (text) |c| n += @intFromBool(c & 0xC0 != 0x80);
    return n;
}

/// The instructions that read compared-only numbers and sets of texts:
/// out of the loop over registers.
noinline fn readInst(prog: *const Program, inst: *const Inst, binders: []const RVal, captures: []const Capture) i64 {
    const a = inst.a;
    const b = inst.b;
    return switch (inst.op) {
        .cmp_num => @intFromBool(compare(inst.cmp, order(inst.kind, numOf(prog.nums[a], binders), numOf(prog.nums[b], binders)))),
        .in_range_num => blk: {
            const x = numOf(prog.nums[a], binders);
            break :blk @intFromBool(order(inst.kind, numOf(prog.nums[b], binders), x) != .gt and order(inst.kind, x, numOf(prog.nums[inst.c], binders)) != .gt);
        },
        .in_set_text => blk: {
            const x = textOf(prog.texts[a], binders, captures);
            for (prog.text_sets[b]) |t| if (std.mem.eql(u8, t, x)) break :blk 1;
            break :blk 0;
        },
        .in_set_num => blk: {
            const x = numOf(prog.nums[a], binders);
            for (prog.num_sets[b]) |l| if (order(inst.kind, x, .{ .lit = l }) == .eq) break :blk 1;
            break :blk 0;
        },
        else => unreachable,
    };
}

fn textOf(t: TextRef, binders: []const RVal, captures: []const Capture) []const u8 {
    return switch (t) {
        .lit => |s| s,
        .binder => |b| binders[b].text,
        // Without a default, a capture that is always present.
        .capture => |c| captures[c.slot].text orelse c.default.?,
    };
}

const Side = union(enum) { val: RVal, lit: NumLit };

fn numOf(n: NumRef, binders: []const RVal) Side {
    return switch (n) {
        .binder => |b| .{ .val = binders[b] },
        .lit => |l| .{ .lit = l },
    };
}

pub fn compare(op: syntax.CmpOp, o: ?std.math.Order) bool {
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
