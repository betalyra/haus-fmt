//! Values built in code (spec §7 "Values built in code", §11): the
//! constructors. Building a value is the one step that can fail: each
//! constructor checks what it is given and the default limits of §7 when
//! the value is built (the length of each string, byte string, key and tag,
//! each number on its normalized literal, the nesting depth as §7 counts a
//! value built in code, and the size: the values it is written as). So a
//! value built with them is within the default limits, and the writers,
//! `canonical`, `hash`, `equals` and `compare` never fail on it; a reader
//! with the default limits reads its text back.
//!
//! A `Built` carries its value with its depth and size, so that building a
//! container costs one step per part, whatever the parts share:
//!
//!     const a = try haus.values.number(arena, "19.90", &d);
//!     const b = try haus.values.variant(arena, "EUR", &.{}, &d);
//!     const m = try haus.values.variant(arena, "Money", &.{ a, b }, &d);
//!     const text = try haus.stringify(arena, m.value, .{});
//!
//! Zig's `Value` is a plain union: a value made without these constructors
//! (a union literal) is not checked when it is made. Such a value is a
//! programming error (§11, "Values don't change"): the writers check it
//! again with the constructors' codes, as a safety net.

const std = @import("std");
const Allocator = std.mem.Allocator;
const v = @import("value.zig");
const Value = v.Value;
const Limits = v.Limits;
const errors = @import("errors.zig");
const Code = errors.Code;
const Diagnostic = errors.Diagnostic;
const Error = errors.Error;
const number_mod = @import("number.zig");

/// A value built with the constructors, with what §7 records of it.
pub const Built = struct {
    value: Value,
    /// Its nesting depth as §7 counts a value built in code: an array,
    /// record or variant with arguments is a level (an empty one too), a
    /// record payload `Tag { … }` one level with its record.
    depth: u32 = 0,
    /// The values it is written as (§7, "Size"): itself and every
    /// element, field value and argument inside it, as often as each is
    /// written.
    size: u64 = 1,
};

/// A field given to `record`.
pub const FieldIn = struct { key: []const u8, value: Built };

/// The limits constructors apply: the defaults of §7.
pub const limits: Limits = .{};

fn fail(diag: ?*Diagnostic, code: Code, comptime fmt: []const u8, args: anytype) Error {
    if (diag) |d| {
        d.set(code, fmt, args);
        d.line = 0;
        d.column = 0;
        d.offset = 0;
    }
    return error.Haus;
}

/// A number from a literal in any spelling (`0xFF`, `1E+05`, `1_000`),
/// normalized as the parser does (spec §2: `255`, `1e5`, `1000`); one that
/// isn't a literal is `invalid-number`, one past the number limits on its
/// normalized literal `number-too-long` or `exponent-too-large`.
pub fn number(arena: Allocator, literal: []const u8, diag: ?*Diagnostic) Error!Built {
    if (!number_mod.isLiteral(literal)) {
        return fail(diag, .@"invalid-number", "{f} is not a number literal", .{errors.quoted(literal)});
    }
    // Before it is converted (spec §7, "Work"): a long hex literal takes
    // time quadratic in its length.
    if (number_mod.normalizedLimit(literal, limits)) |code| return numberFail(diag, code);
    var text: std.ArrayList(u8) = .empty;
    try number_mod.appendNormalized(arena, &text, literal);
    if (checkNumber(text.items)) |code| return numberFail(diag, code);
    return .{ .value = .{ .number = text.items } };
}

/// The number limit a normalized literal breaks, if any.
pub fn checkNumber(normalized: []const u8) ?Code {
    return switch (number_mod.scan(normalized, 0, limits)) {
        .ok => null,
        .err => |code| if (code == .@"exponent-too-large") code else .@"number-too-long",
    };
}

fn numberFail(diag: ?*Diagnostic, code: Code) Error {
    return switch (code) {
        .@"exponent-too-large" => fail(diag, code, "exponent larger than {d}", .{limits.max_exponent}),
        else => fail(diag, .@"number-too-long", "number longer than {d} characters", .{limits.max_number_length}),
    };
}

/// The text of a string, a key or a tag, checked: UTF-8 (else
/// `cannot-encode`) and at most the string limit in characters.
fn textWithin(diag: ?*Diagnostic, s: []const u8, comptime what: []const u8, too_long: Code) Error!void {
    if (!v.validUtf8(s)) return fail(diag, .@"cannot-encode", "a " ++ what ++ " that isn't UTF-8", .{});
    // No more characters than bytes: only a long text is counted.
    if (s.len > limits.max_string_length and v.countCodePoints(s) > limits.max_string_length) return fail(diag, too_long, what ++ " longer than {d} characters", .{limits.max_string_length});
}

/// A string (UTF-8, borrowed: it must outlive the value).
pub fn string(s: []const u8, diag: ?*Diagnostic) Error!Built {
    try textWithin(diag, s, "string", .@"string-too-long");
    return .{ .value = .{ .string = s } };
}

/// A byte string (borrowed). Its hex digits count against the string
/// limit, two a byte, as written between the quotes.
pub fn bytes(b: []const u8, diag: ?*Diagnostic) Error!Built {
    if (b.len > limits.max_string_length / 2) return fail(diag, .@"string-too-long", "byte string longer than {d} characters", .{limits.max_string_length});
    return .{ .value = .{ .bytes = b } };
}

/// The depth and size of a container of `parts`, checked.
fn container(diag: ?*Diagnostic, parts: anytype, extra: u64) Error!struct { u32, u64 } {
    var depth: u32 = 0;
    var size: u64 = 1 + extra;
    for (parts) |p| {
        const b: Built = if (@TypeOf(p) == FieldIn) p.value else p;
        depth = @max(depth, b.depth);
        size +|= b.size;
    }
    if (depth + 1 > limits.max_depth) return fail(diag, .@"nesting-too-deep", "nesting deeper than {d} levels", .{limits.max_depth});
    if (size > limits.max_nodes) return fail(diag, .@"too-many-nodes", "the value is written as more than {d} values: its parts share each other", .{limits.max_nodes});
    return .{ depth + 1, size };
}

/// An array of `items` (their values copied into `arena`).
pub fn array(arena: Allocator, items: []const Built, diag: ?*Diagnostic) Error!Built {
    const depth, const size = try container(diag, items, 0);
    const out = try arena.alloc(Value, items.len);
    for (items, out) |x, *slot| slot.* = x.value;
    return .{ .value = .{ .array = out }, .depth = depth, .size = size };
}

/// A record of `fields`, in this order: each key UTF-8 and within the
/// string limit (`key-too-long`), none twice (`duplicate-key`).
pub fn record(arena: Allocator, fields: []const FieldIn, diag: ?*Diagnostic) Error!Built {
    try checkKeys(arena, fields, diag);
    const depth, const size = try container(diag, fields, 0);
    const out = try arena.alloc(v.Field, fields.len);
    for (fields, out) |f, *slot| slot.* = .{ .key = f.key, .value = f.value.value };
    return .{ .value = .{ .record = out }, .depth = depth, .size = size };
}

fn checkKeys(arena: Allocator, fields: []const FieldIn, diag: ?*Diagnostic) Error!void {
    for (fields) |f| try textWithin(diag, f.key, "record key", .@"key-too-long");
    const keys = try arena.alloc([]const u8, fields.len);
    for (fields, keys) |f, *k| k.* = f.key;
    if (try repeatedKey(arena, keys)) |i| {
        return fail(diag, .@"duplicate-key", "the key {f} is there twice", .{errors.quoted(keys[i])});
    }
}

/// The first index whose key an earlier one has, or null: found by sorting
/// the indices by key, O(n log n) whatever the keys (spec §7, "Work": no
/// hash table, whose keys could all collide).
pub fn repeatedKey(gpa: Allocator, keys: []const []const u8) Allocator.Error!?usize {
    if (keys.len < 2) return null;
    const order = try gpa.alloc(usize, keys.len);
    defer gpa.free(order);
    for (order, 0..) |*o, i| o.* = i;
    std.mem.sort(usize, order, keys, struct {
        fn less(ks: []const []const u8, a: usize, b: usize) bool {
            return switch (std.mem.order(u8, ks[a], ks[b])) {
                .lt => true,
                .gt => false,
                .eq => a < b,
            };
        }
    }.less);
    var first: ?usize = null;
    for (order[1..], order[0 .. order.len - 1]) |o, prev| {
        if (std.mem.eql(u8, keys[o], keys[prev])) {
            if (first == null or o < first.?) first = o;
        }
    }
    return first;
}

/// A variant: `tag` (`[A-Z][A-Za-z0-9_]*`, else `invalid-tag`, checked
/// first; within the string limit, else `tag-too-long`) and its
/// arguments. `Tag { … }` is a variant with one record argument: one level
/// with its record.
pub fn variant(arena: Allocator, tag: []const u8, args: []const Built, diag: ?*Diagnostic) Error!Built {
    if (!v.isTag(tag)) {
        return fail(diag, .@"invalid-tag", "{f} is not a tag: [A-Z][A-Za-z0-9_]*", .{errors.quoted(tag)});
    }
    if (tag.len > limits.max_string_length) return fail(diag, .@"tag-too-long", "tag longer than {d} characters", .{limits.max_string_length});
    const out = try arena.alloc(Value, args.len);
    for (args, out) |x, *slot| slot.* = x.value;
    const value: Value = .{ .variant = .{ .tag = tag, .args = out } };
    if (args.len == 0) return .{ .value = value };
    if (args.len == 1 and args[0].value == .record) {
        // The payload's level is the variant's: its fields one level down.
        const payload = args[0];
        const fields_depth = if (payload.depth > 0) payload.depth - 1 else 0;
        const depth = fields_depth + 1;
        const size = 1 +| payload.size;
        if (depth > limits.max_depth) return fail(diag, .@"nesting-too-deep", "nesting deeper than {d} levels", .{limits.max_depth});
        if (size > limits.max_nodes) return fail(diag, .@"too-many-nodes", "the value is written as more than {d} values: its parts share each other", .{limits.max_nodes});
        return .{ .value = value, .depth = depth, .size = size };
    }
    const depth, const size = try container(diag, args, 0);
    return .{ .value = value, .depth = depth, .size = size };
}

/// The depth and size of a value that exists, such as a parsed one or a
/// part of one (§7: a container built from a parsed part counts the
/// part's depth and size, and doesn't check its lengths again). Each
/// shared slice is measured once (`Measurer.memo`), so this is linear in
/// the distinct parts; past `limits.max_depth` levels it stops descending
/// and gives a depth over the limit.
pub const Measurer = struct {
    gpa: Allocator,
    /// By the address of a container's slice: complete measures only.
    memo: std.AutoHashMapUnmanaged(usize, Built) = .empty,

    pub fn deinit(m: *Measurer) void {
        m.memo.deinit(m.gpa);
    }

    pub fn measure(m: *Measurer, val: Value) Allocator.Error!Built {
        const r = try m.walk(val, limits.max_depth + 1);
        return .{ .value = val, .depth = r.depth, .size = r.size };
    }

    const Result = struct { depth: u32, size: u64, cut: bool = false };

    fn walk(m: *Measurer, val: Value, budget: u32) Allocator.Error!Result {
        const key: usize, const parts_len: usize = switch (val) {
            .array => |xs| .{ @intFromPtr(xs.ptr), xs.len },
            .record => |fs| .{ @intFromPtr(fs.ptr), fs.len },
            .variant => |x| .{ @intFromPtr(x.args.ptr), x.args.len },
            else => return .{ .depth = 0, .size = 1 },
        };
        if (val == .variant and parts_len == 0) return .{ .depth = 0, .size = 1 };
        if (parts_len == 0) return .{ .depth = 1, .size = 1 };
        if (m.memo.get(key)) |b| return .{ .depth = b.depth, .size = b.size };
        // Too deep already: no need to look further.
        if (budget == 0) return .{ .depth = limits.max_depth + 1, .size = 1, .cut = true };
        var r: Result = .{ .depth = 0, .size = 1 };
        switch (val) {
            .array => |xs| for (xs) |x| try m.add(&r, x, budget - 1),
            .record => |fs| for (fs) |f| try m.add(&r, f.value, budget - 1),
            .variant => |x| if (x.args.len == 1 and x.args[0] == .record) {
                // The record payload: written as a value, one level with the variant.
                r.size += 1;
                for (x.args[0].record) |f| try m.add(&r, f.value, budget - 1);
            } else for (x.args) |a| try m.add(&r, a, budget - 1),
            else => unreachable,
        }
        r.depth += 1;
        if (!r.cut) try m.memo.put(m.gpa, key, .{ .value = val, .depth = r.depth, .size = r.size });
        return r;
    }

    fn add(m: *Measurer, r: *Result, part: Value, budget: u32) Allocator.Error!void {
        const p = try m.walk(part, budget);
        r.depth = @max(r.depth, p.depth);
        // Saturated past the limit: it is over it.
        r.size = @min(r.size +| p.size, limits.max_nodes + 1);
        r.cut = r.cut or p.cut;
    }
};

/// A value that exists (parsed, or a part of one) as a `Built`, to build
/// containers from: its depth and size measured.
pub fn of(gpa: Allocator, val: Value) Allocator.Error!Built {
    var m: Measurer = .{ .gpa = gpa };
    defer m.deinit();
    return m.measure(val);
}

const testing = std.testing;

test "constructors check what they are given and the default limits" {
    var state = std.heap.ArenaAllocator.init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    var d: Diagnostic = .{};
    try testing.expectEqualStrings("255", (try number(a, "0xFF", &d)).value.number);
    try testing.expectError(error.Haus, number(a, "01", &d));
    try testing.expectEqual(Code.@"invalid-number", d.code);
    try testing.expectError(error.Haus, number(a, "1e6145", &d));
    try testing.expectEqual(Code.@"exponent-too-large", d.code);
    try testing.expectError(error.Haus, number(a, "1E+99999999999999999999", &d));
    try testing.expectEqual(Code.@"exponent-too-large", d.code);
    const digits = try a.alloc(u8, 1001);
    @memset(digits, '7');
    try testing.expectError(error.Haus, number(a, digits, &d));
    try testing.expectEqual(Code.@"number-too-long", d.code);
    // The normalized literal counts, not the one given: 16^829 has 999
    // digits, 16^830 has 1000, one too many with a sign.
    const zeros: [900]u8 = @splat('0');
    _ = try number(a, "0x1" ++ zeros[0..830], &d);
    try testing.expectError(error.Haus, number(a, "-0x1" ++ zeros[0..830], &d));
    try testing.expectError(error.Haus, number(a, "0x1" ++ zeros[0..831], &d));
    try testing.expectEqual(Code.@"number-too-long", d.code);
    try testing.expectEqualStrings("1", (try number(a, "0x" ++ zeros ++ zeros ++ "1", &d)).value.number);
    try testing.expectEqualStrings("1e5", (try number(a, "1e" ++ zeros ++ zeros ++ "5", &d)).value.number);
    try testing.expectError(error.Haus, string("\xff", &d));
    try testing.expectEqual(Code.@"cannot-encode", d.code);
    try testing.expectError(error.Haus, variant(a, "lower", &.{}, &d));
    try testing.expectEqual(Code.@"invalid-tag", d.code);
    const one = try number(a, "1", &d);
    try testing.expectError(error.Haus, record(a, &.{ .{ .key = "a", .value = one }, .{ .key = "a", .value = one } }, &d));
    try testing.expectEqual(Code.@"duplicate-key", d.code);
    // 256 levels are built, 257 are not (a record payload is one level).
    var x = try array(a, &.{}, &d);
    for (0..255) |i| x = if (i % 2 == 0) try array(a, &.{x}, &d) else try variant(a, "T", &.{try record(a, &.{.{ .key = "a", .value = x }}, &d)}, &d);
    try testing.expectEqual(@as(u32, 256), x.depth);
    try testing.expectError(error.Haus, array(a, &.{x}, &d));
    try testing.expectEqual(Code.@"nesting-too-deep", d.code);
    // x(n+1) = [x(n), x(n)]: refused where it is built.
    var y = try array(a, &.{}, &d);
    var n: usize = 0;
    while (array(a, &.{ y, y }, &d)) |z| : (n += 1) y = z else |_| {}
    try testing.expectEqual(Code.@"too-many-nodes", d.code);
    try testing.expectEqual(@as(usize, 25), n);
    // T { a: 1 } is 3 values written; a parsed value measured the same way.
    const t = try variant(a, "T", &.{try record(a, &.{.{ .key = "a", .value = one }}, &d)}, &d);
    try testing.expectEqual(@as(u64, 3), t.size);
    try testing.expectEqual(@as(u32, 1), t.depth);
    const measured = try of(testing.allocator, t.value);
    try testing.expectEqual(t.size, measured.size);
    try testing.expectEqual(t.depth, measured.depth);
}

test "a long number is refused before it is converted" {
    // Nothing is allocated for it, so nothing is converted.
    var d: Diagnostic = .{};
    const text = try testing.allocator.alloc(u8, 1 << 20);
    defer testing.allocator.free(text);
    for ([_]struct { []const u8, u8, Code }{
        .{ "0x", 'f', .@"number-too-long" },
        .{ "-0b", '1', .@"number-too-long" },
        .{ "0.", '7', .@"number-too-long" },
        .{ "1e", '9', .@"number-too-long" },
        .{ "1e-6145_", '0', .@"number-too-long" },
    }) |c| {
        @memset(text, c[1]);
        @memcpy(text[0..c[0].len], c[0]);
        try testing.expectError(error.Haus, number(testing.failing_allocator, text, &d));
        try testing.expectEqual(c[2], d.code);
    }
    try testing.expectError(error.Haus, number(testing.failing_allocator, "0b1e6145"[3..], &d));
    try testing.expectEqual(Code.@"invalid-number", d.code);
}
