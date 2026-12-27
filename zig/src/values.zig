//! Values built in code (spec §7 "Values built in code", §11): the
//! constructors. Building a value is the one step that can fail: each
//! constructor checks what it is given and the limits of §7 when the value
//! is built (each number on its normalized literal, the nesting depth as §7
//! counts a value built in code, and the length: that of the text it is
//! written as). So `canonical`, `hash`, `equals`, `compare` and the writers
//! never fail on a value built with them, but for the pretty layout's text
//! limit; a reader with the same limits reads its canonical text back.
//!
//! A `Built` carries its value with its depth and length, so that building
//! a container costs one step per part, whatever the parts share:
//!
//!     const a = try haus.values.number(arena, "19.90", &d);
//!     const b = try haus.values.variant(arena, "EUR", &.{}, &d);
//!     const m = try haus.values.variant(arena, "Money", &.{ a, b }, &d);
//!     const text = try haus.stringify(arena, m.value, .{});
//!
//! These use the default limits; a `Builder` has limits of its own:
//!
//!     const b: haus.values.Builder = .{ .arena = arena, .limits = .{ .max_text_length = 1 << 30 } };
//!     const big = try b.string(text);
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
const canonical = @import("canonical.zig");

/// A value built with the constructors, with what §7 records of it.
pub const Built = struct {
    value: Value,
    /// Its nesting depth as §7 counts a value built in code: an array,
    /// record or variant with arguments is a level (an empty one too), a
    /// record payload `Tag { … }` one level with its record.
    depth: u32 = 0,
    /// The characters of its canonical form (§7.2, "Length"), in which a
    /// part that stands in several places counts in each.
    length: u64,
};

/// A field given to `record`.
pub const FieldIn = struct { key: []const u8, value: Built };

/// The canonical text of a value, and in a file the comma and the line
/// break after it (§7.2).
const around = 2;

pub const Builder = struct {
    arena: Allocator,
    limits: Limits = .{},
    diagnostic: ?*Diagnostic = null,

    fn fail(b: Builder, code: Code, comptime fmt: []const u8, args: anytype) Error {
        if (b.diagnostic) |d| {
            d.set(code, fmt, args);
            d.line = 0;
            d.column = 0;
            d.offset = 0;
        }
        return error.Haus;
    }

    fn within(b: Builder, length: u64) Error!void {
        if (length +| around > b.limits.max_text_length) return b.fail(.@"text-too-long", "the value is written as more than {d} characters", .{b.limits.max_text_length});
    }

    /// A number from a literal in any spelling (`0xFF`, `1E+05`, `1_000`),
    /// normalized as the parser does (spec §2: `255`, `1e5`, `1000`); one
    /// that isn't a literal is `invalid-number`, one past the number limits
    /// on its normalized literal `number-too-long` or `exponent-too-large`.
    pub fn number(b: Builder, literal: []const u8) Error!Built {
        if (!number_mod.isLiteral(literal)) return b.fail(.@"invalid-number", "{f} is not a number literal", .{errors.quoted(literal)});
        // Before it is converted (spec §7.1): a long hex literal takes time
        // quadratic in its length.
        if (number_mod.normalizedLimit(literal, b.limits)) |code| return b.numberFail(code);
        var text: std.ArrayList(u8) = .empty;
        try number_mod.appendNormalized(b.arena, &text, literal);
        if (checkNumber(text.items, b.limits)) |code| return b.numberFail(code);
        try b.within(text.items.len);
        return .{ .value = .{ .number = text.items }, .length = text.items.len };
    }

    fn numberFail(b: Builder, code: Code) Error {
        return switch (code) {
            .@"exponent-too-large" => b.fail(code, "exponent larger than {d}", .{b.limits.max_exponent}),
            else => b.fail(.@"number-too-long", "number longer than {d} characters", .{b.limits.max_number_length}),
        };
    }

    /// A string (UTF-8, else `cannot-encode`; borrowed: it must outlive the
    /// value).
    pub fn string(b: Builder, s: []const u8) Error!Built {
        if (!v.validUtf8(s)) return b.fail(.@"cannot-encode", "a string that isn't UTF-8", .{});
        const length = canonical.quotedLength(s);
        try b.within(length);
        return .{ .value = .{ .string = s }, .length = length };
    }

    /// A byte string (borrowed).
    pub fn bytes(b: Builder, data: []const u8) Error!Built {
        const length = 3 + 2 * @as(u64, data.len);
        try b.within(length);
        return .{ .value = .{ .bytes = data }, .length = length };
    }

    /// The depth and length of a container of `parts` between two brackets.
    fn container(b: Builder, parts: anytype, outside: u64) Error!struct { u32, u64 } {
        var depth: u32 = 0;
        var length: u64 = outside +| 2 +| (parts.len -| 1);
        for (parts) |p| {
            const x: Built = if (@TypeOf(p) == FieldIn) p.value else p;
            depth = @max(depth, x.depth);
            length +|= x.length;
            if (@TypeOf(p) == FieldIn) length +|= canonical.keyLength(p.key) + 1;
        }
        try b.deep(depth + 1);
        try b.within(length);
        return .{ depth + 1, length };
    }

    fn deep(b: Builder, depth: u32) Error!void {
        if (depth > b.limits.max_depth) return b.fail(.@"nesting-too-deep", "nesting deeper than {d} levels", .{b.limits.max_depth});
    }

    /// An array of `items` (their values copied into the arena).
    pub fn array(b: Builder, items: []const Built) Error!Built {
        const depth, const length = try b.container(items, 0);
        const out = try b.arena.alloc(Value, items.len);
        for (items, out) |x, *slot| slot.* = x.value;
        return .{ .value = .{ .array = out }, .depth = depth, .length = length };
    }

    /// A record of `fields`, in this order: each key UTF-8, none twice
    /// (`duplicate-key`).
    pub fn record(b: Builder, fields: []const FieldIn) Error!Built {
        const keys = try b.arena.alloc([]const u8, fields.len);
        for (fields, keys) |f, *k| {
            if (!v.validUtf8(f.key)) return b.fail(.@"cannot-encode", "a record key that isn't UTF-8", .{});
            k.* = f.key;
        }
        if (try repeatedKey(b.arena, keys)) |i| return b.fail(.@"duplicate-key", "the key {f} is there twice", .{errors.quoted(keys[i])});
        const depth, const length = try b.container(fields, 0);
        const out = try b.arena.alloc(v.Field, fields.len);
        for (fields, out) |f, *slot| slot.* = .{ .key = f.key, .value = f.value.value };
        return .{ .value = .{ .record = out }, .depth = depth, .length = length };
    }

    /// A variant: `tag` (`[A-Z][A-Za-z0-9_]*`, else `invalid-tag`) and its
    /// arguments. `Tag { … }` is a variant with one record argument: one
    /// level with its record.
    pub fn variant(b: Builder, tag: []const u8, args: []const Built) Error!Built {
        if (!v.isTag(tag)) return b.fail(.@"invalid-tag", "{f} is not a tag: [A-Z][A-Za-z0-9_]*", .{errors.quoted(tag)});
        const out = try b.arena.alloc(Value, args.len);
        for (args, out) |x, *slot| slot.* = x.value;
        const value: Value = .{ .variant = .{ .tag = tag, .args = out } };
        if (args.len == 0 or (args.len == 1 and args[0].value == .record)) {
            const payload: Built = if (args.len == 0) .{ .value = value, .length = 0 } else args[0];
            const depth = if (args.len == 0) 0 else @max(payload.depth, 1);
            const length = tag.len +| payload.length;
            try b.deep(depth);
            try b.within(length);
            return .{ .value = value, .depth = depth, .length = length };
        }
        const depth, const length = try b.container(args, tag.len);
        return .{ .value = value, .depth = depth, .length = length };
    }
};

/// The number limit a normalized literal breaks, if any.
pub fn checkNumber(normalized: []const u8, limits: Limits) ?Code {
    return switch (number_mod.scan(normalized, 0, limits)) {
        .ok => null,
        .err => |code| if (code == .@"exponent-too-large") code else .@"number-too-long",
    };
}

// The constructors with the default limits: `Builder`'s.

pub fn number(arena: Allocator, literal: []const u8, diag: ?*Diagnostic) Error!Built {
    return (Builder{ .arena = arena, .diagnostic = diag }).number(literal);
}

pub fn string(s: []const u8, diag: ?*Diagnostic) Error!Built {
    return (Builder{ .arena = undefined, .diagnostic = diag }).string(s);
}

pub fn bytes(b: []const u8, diag: ?*Diagnostic) Error!Built {
    return (Builder{ .arena = undefined, .diagnostic = diag }).bytes(b);
}

pub fn array(arena: Allocator, items: []const Built, diag: ?*Diagnostic) Error!Built {
    return (Builder{ .arena = arena, .diagnostic = diag }).array(items);
}

pub fn record(arena: Allocator, fields: []const FieldIn, diag: ?*Diagnostic) Error!Built {
    return (Builder{ .arena = arena, .diagnostic = diag }).record(fields);
}

pub fn variant(arena: Allocator, tag: []const u8, args: []const Built, diag: ?*Diagnostic) Error!Built {
    return (Builder{ .arena = arena, .diagnostic = diag }).variant(tag, args);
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

/// The depth and length of a value that exists, such as a parsed one or a
/// part of one (§7.2: a container built from a parsed part counts the
/// part's depth and length, and checks nothing else about it again). Each
/// shared slice is measured once (`Measurer.memo`), so this is linear in
/// the distinct parts; past `limits.max_depth` levels it stops descending
/// and gives a depth over the limit.
pub const Measurer = struct {
    gpa: Allocator,
    limits: Limits = .{},
    /// By the slice of a container or a long string: complete measures only.
    memo: std.AutoHashMapUnmanaged(Part, Result) = .empty,

    /// A slice: two that begin at one address are the same only with one
    /// length, and an array's items can be a variant's arguments.
    const Part = struct { address: usize, len: usize, kind: std.meta.Tag(Value) };

    pub fn deinit(m: *Measurer) void {
        m.memo.deinit(m.gpa);
    }

    pub fn measure(m: *Measurer, val: Value) Allocator.Error!Built {
        // It recurses for each level, at most as many as this binding supports.
        const r = try m.walk(val, @min(m.limits.max_depth, Limits.supported_depth) + 1);
        return .{ .value = val, .depth = r.depth, .length = r.length };
    }

    /// For a container, its length without what stands before its bracket.
    const Result = struct { depth: u32, length: u64, cut: bool = false };

    fn walk(m: *Measurer, val: Value, budget: u32) Allocator.Error!Result {
        const address: usize, const parts_len: usize, const outside: u64 = switch (val) {
            .array => |xs| .{ @intFromPtr(xs.ptr), xs.len, 0 },
            .record => |fs| .{ @intFromPtr(fs.ptr), fs.len, 0 },
            .variant => |x| .{ @intFromPtr(x.args.ptr), x.args.len, x.tag.len },
            .number => |n| return .{ .depth = 0, .length = n.len },
            .string => |s| {
                // A long one that stands in many places is read once.
                if (s.len < 256) return .{ .depth = 0, .length = canonical.quotedLength(s) };
                const gop = try m.memo.getOrPut(m.gpa, .{ .address = @intFromPtr(s.ptr), .len = s.len, .kind = .string });
                if (!gop.found_existing) gop.value_ptr.* = .{ .depth = 0, .length = canonical.quotedLength(s) };
                return gop.value_ptr.*;
            },
            .bytes => |b| return .{ .depth = 0, .length = 3 + 2 * @as(u64, b.len) },
        };
        if (parts_len == 0) return if (val == .variant) .{ .depth = 0, .length = outside } else .{ .depth = 1, .length = 2 };
        const key: Part = .{ .address = address, .len = parts_len, .kind = val };
        if (m.memo.get(key)) |r| return .{ .depth = r.depth, .length = r.length +| outside };
        // Too deep already: no need to look further.
        if (budget == 0) return .{ .depth = m.limits.max_depth +| 1, .length = 0, .cut = true };
        var r: Result = .{ .depth = 0, .length = 1 + @as(u64, parts_len) };
        switch (val) {
            .array => |xs| for (xs) |x| try m.add(&r, x, budget - 1),
            .record => |fs| try m.fields(&r, fs, budget),
            .variant => |x| if (x.args.len == 1 and x.args[0] == .record) {
                // One level with its record, and no parentheses.
                r.length = 1 + @max(x.args[0].record.len, 1);
                try m.fields(&r, x.args[0].record, budget);
            } else for (x.args) |a| try m.add(&r, a, budget - 1),
            else => unreachable,
        }
        r.depth +|= 1;
        if (!r.cut) try m.memo.put(m.gpa, key, r);
        r.length +|= outside;
        return r;
    }

    fn fields(m: *Measurer, r: *Result, list: []const v.Field, budget: u32) Allocator.Error!void {
        for (list) |f| {
            r.length +|= canonical.keyLength(f.key) + 1;
            try m.add(r, f.value, budget - 1);
        }
    }

    fn add(m: *Measurer, r: *Result, part: Value, budget: u32) Allocator.Error!void {
        const p = try m.walk(part, budget);
        r.depth = @max(r.depth, p.depth);
        r.length +|= p.length;
        r.cut = r.cut or p.cut;
    }
};

/// A value that exists (parsed, or a part of one) as a `Built`, to build
/// containers from: its depth and length measured.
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
    try testing.expectEqual(Code.@"text-too-long", d.code);
    // 5 · 2ⁿ − 3 characters, and 2 around them.
    try testing.expectEqual(@as(usize, 21), n);
    // `T{a:1}`; a parsed value measured the same way.
    const t = try variant(a, "T", &.{try record(a, &.{.{ .key = "a", .value = one }}, &d)}, &d);
    try testing.expectEqual(@as(u64, 6), t.length);
    try testing.expectEqual(@as(u32, 1), t.depth);
    const measured = try of(testing.allocator, t.value);
    try testing.expectEqual(t.length, measured.length);
    try testing.expectEqual(t.depth, measured.depth);
}

test "slices that begin at one address are measured apart" {
    const a = testing.allocator;
    const long: [600]u8 = @splat('x');
    const items = [_]Value{ .{ .string = long[0..300] }, .{ .string = &long }, .{ .number = "1" } };
    const xs: []const Value = &items;
    const parts = [_]Value{ .{ .array = xs[0..1] }, .{ .array = xs }, .{ .variant = .{ .tag = "T", .args = xs[0..2] } }, .{ .variant = .{ .tag = "T", .args = xs } }, .{ .array = xs[0..2] } };
    var state = std.heap.ArenaAllocator.init(a);
    defer state.deinit();
    const together = try of(a, .{ .array = &parts });
    const text = try canonical.canonical(state.allocator(), together.value, .{});
    try testing.expectEqual(text.len, together.length);
    // However large the depth limit: no overflow, and no more levels than are supported.
    var m: Measurer = .{ .gpa = a, .limits = .{ .max_depth = std.math.maxInt(u32) } };
    defer m.deinit();
    try testing.expectEqual(@as(u32, 2), (try m.measure(.{ .array = &parts })).depth);
    var deep: Value = .{ .array = &.{} };
    for (0..Limits.supported_depth) |_| {
        const one = try state.allocator().alloc(Value, 1);
        one[0] = deep;
        deep = .{ .array = one };
    }
    try testing.expect((try m.measure(deep)).depth > Limits.supported_depth);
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
