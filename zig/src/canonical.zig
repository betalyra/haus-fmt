//! The canonical form, equality, order and hashes (spec §2, §12).

const std = @import("std");
const Allocator = std.mem.Allocator;
const v = @import("value.zig");
const Value = v.Value;
const Field = v.Field;
const Limits = v.Limits;
const errors = @import("errors.zig");
const Code = errors.Code;
const Diagnostic = errors.Diagnostic;
const Error = errors.Error;
const number = @import("number.zig");
const keys = @import("keys.zig");
const Hashes = keys.Hashes;

/// Options for writing values: the canonical form, the layouts' writers,
/// equality and hashing.
///
/// Zig's `Value` is a plain union that code can build past any constructor,
/// so a value is checked where it is written (spec §11, "Values built in
/// code": a binding whose values can be forged checks them again, with the
/// codes a constructor uses): a number that isn't a normalized literal
/// (`invalid-number`), a string or key that isn't UTF-8 (`cannot-encode`), a
/// tag that isn't one (`invalid-tag`), duplicate keys (`duplicate-key`) and
/// a value whose parts share each other so often that it is written longer
/// than the text limit (`text-too-long`) are errors everywhere. Writers also
/// apply the number limits and the depth limit of spec §7 in `limits`; the
/// canonical form, hashing, equality and order don't (spec §12).
///
/// The length a writer allows is 8 times the text limit (spec §11,
/// "Plain-data values"): a parsed value is written at most that much longer
/// than its text (§7.2), so one parsed within a limit is always written with
/// it. Only the pretty layout, whose own text has the limit, refuses one.
pub const WriteOptions = struct {
    limits: Limits = .{},
    diagnostic: ?*Diagnostic = null,
};

/// What a writer into a sink fails with: the value's mistake, or the sink's.
pub const SinkError = Error || std.Io.Writer.Error;

/// The error of a writer without a sink.
pub fn unsunk(e: SinkError) Error {
    return switch (e) {
        error.Haus => error.Haus,
        error.OutOfMemory => error.OutOfMemory,
        error.WriteFailed => unreachable,
    };
}

/// Passes the text written so far on to the sink, once there is a piece of
/// some size.
pub fn passOn(out: *std.ArrayList(u8), sink: ?*std.Io.Writer) std.Io.Writer.Error!void {
    if (sink) |w| if (out.items.len >= 4096) {
        try w.writeAll(out.items);
        out.clearRetainingCapacity();
    };
}

pub fn failValue(diag: ?*Diagnostic, code: Code, comptime fmt: []const u8, args: anytype) Error {
    if (diag) |d| {
        d.set(code, fmt, args);
        d.line = 0;
        d.column = 0;
        d.offset = 0;
    }
    return error.Haus;
}

/// Measures one top-level value while it is written, and checks what a
/// value built in code can get wrong.
pub const Checker = struct {
    options: WriteOptions,
    /// Writers check the number limits and the depth of spec §7 too.
    writer: bool = false,
    /// The value's index in a stream written or in `hashAll`: the text
    /// limit's place is then `$[i]`, else `$` (errors.md).
    index: ?usize = null,
    /// The most characters the value may be written with.
    max: u64,
    /// Whether the characters are those of the canonical form; else what
    /// escapes add isn't counted, for a layout whose block strings need none.
    canonical: bool = true,
    /// The characters written so far.
    length: u64 = 0,

    /// The checker of a writer (spec §11, "Plain-data values").
    pub fn init(options: WriteOptions, writer: bool, index: ?usize) Checker {
        return .{ .options = options, .writer = writer, .index = index, .max = options.limits.max_text_length *| 8 };
    }

    /// The checker of the pretty layout, whose text is at least as long as
    /// what is counted here, and has the text limit.
    pub fn pretty(options: WriteOptions, index: ?usize) Checker {
        return .{ .options = options, .writer = true, .index = index, .max = options.limits.max_text_length, .canonical = false };
    }

    /// The checker of a value that is built (spec §7.2, "Length"): a comma
    /// and a line break may follow it.
    fn built(options: WriteOptions, index: ?usize) Checker {
        return .{ .options = options, .writer = true, .index = index, .max = options.limits.max_text_length -| 2 };
    }

    pub fn add(c: *Checker, n: u64) Error!void {
        c.length +|= n;
        if (c.length > c.max) return c.tooLong();
    }

    fn tooLong(c: *Checker) Error {
        if (c.options.diagnostic) |d| {
            failValue(d, .@"text-too-long", "the value is written as more than {d} characters", .{c.max}) catch {};
            var buf: [32]u8 = undefined;
            d.setPath(if (c.index) |i| std.fmt.bufPrint(&buf, "$[{d}]", .{i}) catch "$" else "$");
        }
        return error.Haus;
    }

    /// Called for every value at nesting `depth` (the levels of spec §7 it
    /// sits in). Returns whether it is written as it is: a string without
    /// escapes, or a record (also a record payload) whose keys are all bare.
    pub fn visit(c: *Checker, val: Value, depth: u32) Error!bool {
        const diag = c.options.diagnostic;
        const limits = c.options.limits;
        switch (val) {
            .number => |n| {
                try c.add(n.len);
                if (!number.isNormalized(n)) return failValue(diag, .@"invalid-number", "{f} is not a normalized number literal", .{errors.quoted(n)});
                // A normalized literal is decimal, without separators: only
                // its length and exponent can break a limit.
                if (c.writer and (n.len > limits.max_number_length or std.mem.indexOfScalar(u8, n, 'e') != null)) switch (number.scan(n, 0, limits)) {
                    .err => |code| return switch (code) {
                        .@"exponent-too-large" => failValue(diag, code, "exponent larger than {d}", .{limits.max_exponent}),
                        else => failValue(diag, .@"number-too-long", "number longer than {d} characters", .{limits.max_number_length}),
                    },
                    .ok => {},
                };
                return true;
            },
            .string => |s| {
                const t = measure(s) orelse return failValue(diag, .@"cannot-encode", "a string that isn't UTF-8", .{});
                try c.add(2 + t.characters + if (c.canonical) t.escapes else 0);
                return t.escapes == 0;
            },
            .bytes => |b| {
                try c.add(3 + 2 * b.len);
                return true;
            },
            .array => |xs| {
                try c.add(2 + (xs.len -| 1));
                try c.deep(depth + 1);
                return true;
            },
            .record => |fs| {
                try c.add(2 + (fs.len -| 1));
                try c.deep(depth + 1);
                return c.checkKeys(fs);
            },
            .variant => |x| {
                // The commas of a record payload, which has no visit of its own.
                const payload: ?[]const Field = if (x.args.len == 1 and x.args[0] == .record) x.args[0].record else null;
                try c.add(x.tag.len + if (x.args.len == 0) 0 else 1 + x.args.len + if (payload) |fs| fs.len -| 1 else 0);
                if (!v.isTag(x.tag)) return failValue(diag, .@"invalid-tag", "{f} is not a tag", .{errors.quoted(x.tag)});
                if (x.args.len > 0) try c.deep(depth + 1);
                return if (payload) |fs| c.checkKeys(fs) else true;
            },
        }
    }

    /// The depth limit, for a container whose parts are at `level`.
    fn deep(c: *Checker, level: u32) Error!void {
        const max = c.options.limits.max_depth;
        if (c.writer and level > max) return failValue(c.options.diagnostic, .@"nesting-too-deep", "nesting deeper than {d} levels", .{max});
    }

    /// A record's keys (also a record payload's, which has no `visit` of
    /// its own): UTF-8. Returns whether all are bare.
    fn checkKeys(c: *Checker, fields: []const Field) Error!bool {
        var bare = true;
        for (fields) |f| {
            if (v.isBareKey(f.key)) {
                try c.add(1 + f.key.len);
                continue;
            }
            bare = false;
            const t = measure(f.key) orelse return failValue(c.options.diagnostic, .@"cannot-encode", "a record key that isn't UTF-8", .{});
            try c.add(1 + if (c.canonical) 2 + t.characters + t.escapes else t.characters);
        }
        return bare;
    }

    /// The level a value's children are at: a record payload `Tag { … }`
    /// is one level, as the shorter spelling (spec §7).
    pub fn childDepth(val: Value, depth: u32) u32 {
        return switch (val) {
            .array, .record => depth + 1,
            .variant => |x| if (x.args.len > 0) depth + 1 else depth,
            else => depth,
        };
    }
};

/// The fields of a record sorted by key (code points, which is the order of
/// UTF-8 bytes), into `out`; `duplicate-key` if two keys are equal.
pub fn sortedFields(gpa: Allocator, fields: []const Field, diag: ?*Diagnostic) Error![]const Field {
    const sorted = try gpa.dupe(Field, fields);
    errdefer gpa.free(sorted);
    std.sort.pdq(Field, sorted, {}, struct {
        fn less(_: void, a: Field, b: Field) bool {
            return std.mem.order(u8, a.key, b.key) == .lt;
        }
    }.less);
    var i: usize = 1;
    while (i < sorted.len) : (i += 1) {
        if (std.mem.eql(u8, sorted[i - 1].key, sorted[i].key)) {
            return failValue(diag, .@"duplicate-key", "duplicate key {f}", .{errors.quoted(sorted[i].key)});
        }
    }
    return sorted;
}

/// `duplicate-key` if two keys of a record are equal, as `sortedFields`
/// reports it: the first duplicate in key order. It decides wherever the
/// keys' hashes don't tell them apart, so keys made to collide cost a sort.
pub fn checkUniqueKeys(gpa: Allocator, fields: []const Field, diag: ?*Diagnostic) Error!void {
    if (fields.len < 2) return;
    if (fields.len <= keys.pairwise) {
        for (fields[1..], 1..) |a, i| {
            for (fields[0..i]) |b| {
                if (std.mem.eql(u8, a.key, b.key)) return gpa.free(try sortedFields(gpa, fields, diag));
            }
        }
    } else if (!try distinctHashes(gpa, fields)) gpa.free(try sortedFields(gpa, fields, diag));
}

/// Whether the hashes tell all keys apart. Never inlined: its table would
/// grow the frames of the recursive writers (spec §7).
noinline fn distinctHashes(gpa: Allocator, fields: []const Field) Allocator.Error!bool {
    var small: [128]u64 = undefined;
    const size = try Hashes.sizeFor(fields.len);
    const slots = if (size <= small.len) small[0..size] else try gpa.alloc(u64, size);
    defer if (size > small.len) gpa.free(slots);
    var hashes: Hashes = .init(slots);
    for (fields) |f| if (!hashes.add(f.key)) return false;
    return true;
}

/// Whether a character is written as an escape in every string (spec §11,
/// §12): control characters, bidi controls, U+2028 and U+2029.
pub fn mustEscape(cp: u21) bool {
    return v.isControl(cp) or v.isBidi(cp) or cp == 0x2028 or cp == 0x2029;
}

/// Appends a text that is short as a rule (a key, a tag, a number), without
/// a call to copy it.
pub fn appendShort(gpa: Allocator, out: *std.ArrayList(u8), s: []const u8) Allocator.Error!void {
    try out.ensureUnusedCapacity(gpa, s.len);
    appendShortAssumeCapacity(out, s);
}

fn appendShortAssumeCapacity(out: *std.ArrayList(u8), s: []const u8) void {
    const to = out.addManyAsSliceAssumeCapacity(s.len);
    inline for (.{ 8, 4, 2, 1 }) |n| {
        // Two pieces that overlap unless they are the whole.
        if (s.len >= n and s.len <= 2 * n) {
            const first = s[0..n].*;
            const last = s[s.len - n ..][0..n].*;
            to[0..n].* = first;
            to[s.len - n ..][0..n].* = last;
            return;
        }
    }
    @memcpy(to, s);
}

/// Appends a string as `"…"` with the minimal escapes of spec §12 (the
/// same in every layout, spec §11).
pub fn appendQuoted(gpa: Allocator, out: *std.ArrayList(u8), s: []const u8) Allocator.Error!void {
    try out.ensureUnusedCapacity(gpa, s.len + 2);
    out.appendAssumeCapacity('"');
    // `s[run..i]` needs no escape: it is copied as it is.
    var run: usize = 0;
    var i: usize = 0;
    while (true) {
        i = v.plainEnd(s, i);
        if (i == s.len) break;
        const d = v.decode(s, i);
        if (s[i] >= 0x80 and !mustEscape(d.cp)) {
            i += d.len;
            continue;
        }
        try out.appendSlice(gpa, s[run..i]);
        try appendEscaped(gpa, out, d.cp, s[i .. i + d.len]);
        i += d.len;
        run = i;
    }
    try out.appendSlice(gpa, s[run..]);
    try out.append(gpa, '"');
}

/// Appends a string that needs no escape (`Checker.visit`) as `"…"`.
pub fn appendPlain(gpa: Allocator, out: *std.ArrayList(u8), s: []const u8) Allocator.Error!void {
    try out.ensureUnusedCapacity(gpa, s.len + 2);
    out.appendAssumeCapacity('"');
    appendShortAssumeCapacity(out, s);
    out.appendAssumeCapacity('"');
}

/// One character of a `"…"` string, escaped where it must be.
pub fn appendEscaped(gpa: Allocator, out: *std.ArrayList(u8), cp: u21, raw: []const u8) Allocator.Error!void {
    switch (cp) {
        '"' => try out.appendSlice(gpa, "\\\""),
        '\\' => try out.appendSlice(gpa, "\\\\"),
        '\n' => try out.appendSlice(gpa, "\\n"),
        '\r' => try out.appendSlice(gpa, "\\r"),
        '\t' => try out.appendSlice(gpa, "\\t"),
        else => if (mustEscape(cp)) try appendUnicodeEscape(gpa, out, cp) else try out.appendSlice(gpa, raw),
    }
}

pub fn appendUnicodeEscape(gpa: Allocator, out: *std.ArrayList(u8), cp: u21) Allocator.Error!void {
    var buf: [12]u8 = undefined;
    try out.appendSlice(gpa, std.fmt.bufPrint(&buf, "\\u{{{X}}}", .{cp}) catch unreachable);
}

/// The characters of a string, and how many more its `"…"` form has for
/// escapes: none means that its bytes are written as they are.
const Measure = struct { characters: u64, escapes: u64 };

/// Measures a string in one walk; null when it isn't UTF-8.
fn measure(s: []const u8) ?Measure {
    var m: Measure = .{ .characters = s.len, .escapes = 0 };
    var i: usize = 0;
    while (true) {
        i = v.plainEnd(s, i);
        // The characters that aren't plain often stand side by side.
        while (true) {
            if (i == s.len) return m;
            const c = s[i];
            if (c >= 0x80) {
                const n = v.utf8Sequence(s, i) orelse return null;
                m.characters -= n - 1;
                // C1 controls start with C2, bidi controls and separators with E2.
                if ((c == 0xC2 or c == 0xE2) and mustEscape(v.decode(s, i).cp)) m.escapes += escapeLength(v.decode(s, i).cp) - 1;
                i += n;
                continue;
            }
            switch (c) {
                '"', '\\', '\n', '\r', '\t' => m.escapes += 1,
                0...8, 11, 12, 14...0x1F, 0x7F => m.escapes += escapeLength(c) - 1,
                else => break,
            }
            i += 1;
        }
    }
}

/// The characters of `\u{1B}`: four around the digits.
fn escapeLength(cp: u21) u64 {
    return 4 + std.math.log2_int(u21, @max(cp, 1)) / 4 + 1;
}

/// The characters of `appendQuoted`'s result (for a string that isn't UTF-8,
/// which has none, its bytes).
pub fn quotedLength(s: []const u8) u64 {
    const m = measure(s) orelse Measure{ .characters = s.len, .escapes = 0 };
    return 2 + m.characters + m.escapes;
}

/// The characters of `appendKey`'s result.
pub fn keyLength(key: []const u8) u64 {
    return if (v.isBareKey(key)) key.len else quotedLength(key);
}

/// A key: bare if it is an identifier, else a string.
pub fn appendKey(gpa: Allocator, out: *std.ArrayList(u8), key: []const u8) Allocator.Error!void {
    if (v.isBareKey(key)) return appendShort(gpa, out, key);
    return appendQuoted(gpa, out, key);
}

pub fn appendHex(gpa: Allocator, out: *std.ArrayList(u8), bytes: []const u8) Allocator.Error!void {
    const digits = "0123456789abcdef";
    try out.ensureUnusedCapacity(gpa, 2 * bytes.len);
    for (bytes) |b| out.appendSliceAssumeCapacity(&.{ digits[b >> 4], digits[b & 15] });
}

/// A container the canonical writer has opened: what is left to write in
/// it. A record's fields are a sorted copy, owned by the writer.
const Frame = struct {
    values: []const Value = &.{},
    fields: []const Field = &.{},
    record: bool,
    /// Where the parts are, in the value.
    at: usize,
    next: usize = 0,
    close: u8,
};

/// Writes the canonical form with a stack of its own rather than the call
/// stack: the canonical form has no depth limit (spec §12), so a value built
/// in code can be nested deeper than a call stack holds. Each frame is one
/// level of spec §7, so the stack's height is the depth a writer checks. A
/// value that contains itself has no end: it is found by comparing each frame
/// with one below it, `mark`, which is moved up when the stack has doubled
/// (Brent's algorithm), before the stack is large.
fn writeCanonical(gpa: Allocator, out: *std.ArrayList(u8), root: Value, checker: *Checker, sink: ?*std.Io.Writer) SinkError!void {
    var stack: std.ArrayList(Frame) = .empty;
    defer {
        for (stack.items) |f| if (f.record) gpa.free(f.fields);
        stack.deinit(gpa);
    }
    try openValue(gpa, out, root, checker, &stack);
    var mark: usize = 0;
    var height: usize = 0;
    while (stack.items.len > 0) {
        try passOn(out, sink);
        const top = &stack.items[stack.items.len - 1];
        if (stack.items.len > height) {
            const below = &stack.items[mark];
            const same = below.at == top.at and below.record == top.record and
                below.values.len == top.values.len and below.fields.len == top.fields.len;
            if (same and mark + 1 < stack.items.len and top.values.len + top.fields.len > 0) return checker.tooLong();
            if (stack.items.len > 2 * mark + 1) mark = stack.items.len - 1;
        } else mark = @min(mark, stack.items.len - 1);
        height = stack.items.len;
        const len = if (top.record) top.fields.len else top.values.len;
        if (top.next == len) {
            try out.append(gpa, top.close);
            if (top.record) gpa.free(top.fields);
            stack.items.len -= 1;
            continue;
        }
        if (top.next > 0) try out.append(gpa, ',');
        const child = if (top.record) blk: {
            const f = top.fields[top.next];
            try appendKey(gpa, out, f.key);
            try out.append(gpa, ':');
            break :blk f.value;
        } else top.values[top.next];
        top.next += 1;
        try openValue(gpa, out, child, checker, &stack);
    }
}

/// Writes a value, or its opening and pushes its frame.
fn openValue(gpa: Allocator, out: *std.ArrayList(u8), val: Value, checker: *Checker, stack: *std.ArrayList(Frame)) Error!void {
    const plain = try checker.visit(val, @intCast(@min(stack.items.len, std.math.maxInt(u32) - 1)));
    switch (val) {
        .number => |n| try appendShort(gpa, out, n),
        .string => |s| try if (plain) appendPlain(gpa, out, s) else appendQuoted(gpa, out, s),
        .bytes => |b| {
            try out.appendSlice(gpa, "x\"");
            try appendHex(gpa, out, b);
            try out.append(gpa, '"');
        },
        .array => |items| {
            try out.append(gpa, '[');
            try stack.append(gpa, .{ .values = items, .record = false, .at = @intFromPtr(items.ptr), .close = ']' });
        },
        .record => |fields| try openRecord(gpa, out, fields, checker, stack),
        .variant => |x| {
            try out.appendSlice(gpa, x.tag);
            if (x.args.len == 1 and x.args[0] == .record) {
                // `Tag{…}`: the record is the payload's level, not one more.
                try openRecord(gpa, out, x.args[0].record, checker, stack);
            } else if (x.args.len > 0) {
                try out.append(gpa, '(');
                try stack.append(gpa, .{ .values = x.args, .record = false, .at = @intFromPtr(x.args.ptr), .close = ')' });
            }
        },
    }
}

fn openRecord(gpa: Allocator, out: *std.ArrayList(u8), fields: []const Field, checker: *Checker, stack: *std.ArrayList(Frame)) Error!void {
    try stack.ensureUnusedCapacity(gpa, 1);
    const sorted = try sortedFields(gpa, fields, checker.options.diagnostic);
    stack.appendAssumeCapacity(.{ .fields = sorted, .record = true, .at = @intFromPtr(fields.ptr), .close = '}' });
    try out.append(gpa, '{');
}

/// Appends the canonical form of a value (spec §12).
pub fn appendCanonical(gpa: Allocator, out: *std.ArrayList(u8), val: Value, options: WriteOptions) Error!void {
    var checker = Checker.init(options, false, null);
    writeCanonical(gpa, out, val, &checker, null) catch |e| return unsunk(e);
}

/// Appends the canonical text of a value, checked as a writer checks it
/// (every limit of spec §7): for writers that write the value in another
/// form and check it this way first (self-describing JSON).
pub fn appendChecked(gpa: Allocator, out: *std.ArrayList(u8), val: Value, options: WriteOptions) Error!void {
    var checker = Checker.init(options, true, null);
    writeCanonical(gpa, out, val, &checker, null) catch |e| return unsunk(e);
}

/// Checks a value that an encoder builds: every limit of spec §7, its length
/// among them (§7.2), and what a value built in code can get wrong. When the
/// walk finds a mistake, the value is written to report it (which checks a
/// record's fields in key order).
pub fn checkWritable(gpa: Allocator, val: Value, options: WriteOptions) Error!void {
    return checkWritableAt(gpa, val, options, null);
}

/// `checkWritable` for the i-th value of a stream.
pub fn checkWritableAt(gpa: Allocator, val: Value, options: WriteOptions, index: ?usize) Error!void {
    // The walk recurses once per level: only within the depth this binding supports.
    if (options.limits.max_depth <= Limits.supported_depth) {
        var checker = Checker.built(.{ .limits = options.limits }, index);
        if (checkTree(gpa, &checker, val, 0)) |_| return else |e| switch (e) {
            error.OutOfMemory => return e,
            error.Haus => {},
        }
    }
    var sink: std.ArrayList(u8) = .empty;
    defer sink.deinit(gpa);
    var checker = Checker.built(options, index);
    writeCanonical(gpa, &sink, val, &checker, null) catch |e| return unsunk(e);
}

fn checkTree(gpa: Allocator, checker: *Checker, val: Value, depth: u32) Error!void {
    _ = try checker.visit(val, depth);
    const inner = Checker.childDepth(val, depth);
    switch (val) {
        .array => |items| for (items) |x| try checkTree(gpa, checker, x, inner),
        .record => |fields| try checkFields(gpa, checker, fields, inner),
        .variant => |x| if (x.args.len == 1 and x.args[0] == .record) {
            try checkFields(gpa, checker, x.args[0].record, inner);
        } else for (x.args) |a| try checkTree(gpa, checker, a, inner),
        else => {},
    }
}

fn checkFields(gpa: Allocator, checker: *Checker, fields: []const Field, depth: u32) Error!void {
    try checkUniqueKeys(gpa, fields, null);
    for (fields) |f| try checkTree(gpa, checker, f.value, depth);
}

/// The canonical form of a value (spec §12). The caller owns the result.
pub fn canonical(gpa: Allocator, val: Value, options: WriteOptions) Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try appendCanonical(gpa, &out, val, options);
    return out.toOwnedSlice(gpa);
}

/// Writes the canonical form of a value into `sink`, in pieces.
pub fn canonicalTo(gpa: Allocator, sink: *std.Io.Writer, val: Value, options: WriteOptions) SinkError!void {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    var checker = Checker.init(options, false, null);
    try writeCanonical(gpa, &out, val, &checker, sink);
    try sink.writeAll(out.items);
}

/// `hash(value)`: the SHA-256 of the canonical form as 64 lowercase hex
/// digits (spec §12).
pub fn hash(gpa: Allocator, val: Value, options: WriteOptions) Error![64]u8 {
    return hashValues(gpa, &.{val}, options, false);
}

/// `hashAll(values)`: the SHA-256 of the canonical forms joined by `,`
/// (spec §12). `hashAll(&.{v})` is `hash(v)`; no values hash as the empty
/// text. The text limit applies to each value on its own, at `$[i]`.
pub fn hashAll(gpa: Allocator, values: []const Value, options: WriteOptions) Error![64]u8 {
    return hashValues(gpa, values, options, true);
}

/// A sink that hashes what is written.
const Hasher = struct {
    sha: std.crypto.hash.sha2.Sha256 = .init(.{}),
    writer: std.Io.Writer = .{ .buffer = &.{}, .vtable = &.{ .drain = drain } },

    fn drain(w: *std.Io.Writer, data: []const []const u8, splat: usize) std.Io.Writer.Error!usize {
        const h: *Hasher = @alignCast(@fieldParentPtr("writer", w));
        var n: usize = 0;
        for (data, 0..) |piece, i| {
            for (0..if (i + 1 == data.len) splat else 1) |_| {
                h.sha.update(piece);
                n += piece.len;
            }
        }
        return n;
    }
};

fn hashValues(gpa: Allocator, values: []const Value, options: WriteOptions, indexed: bool) Error![64]u8 {
    // Hashed in pieces, never held whole.
    var h: Hasher = .{};
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    for (values, 0..) |val, i| {
        out.clearRetainingCapacity();
        if (i > 0) try out.append(gpa, ',');
        var checker = Checker.init(options, false, if (indexed) i else null);
        writeCanonical(gpa, &out, val, &checker, &h.writer) catch |e| return unsunk(e);
        h.sha.update(out.items);
    }
    var digest: [32]u8 = undefined;
    h.sha.final(&digest);
    return std.fmt.bytesToHex(digest, .lower);
}

/// `equals(a, b)`: equality of spec §2.
pub fn equals(gpa: Allocator, a: Value, b: Value, options: WriteOptions) Error!bool {
    return try compare(gpa, a, b, options) == .eq;
}

/// `compare(a, b)`: the order of the canonical forms' bytes, shorter first
/// when one is a prefix of the other (spec §12).
pub fn compare(gpa: Allocator, a: Value, b: Value, options: WriteOptions) Error!std.math.Order {
    const ca = try canonical(gpa, a, options);
    defer gpa.free(ca);
    const cb = try canonical(gpa, b, options);
    defer gpa.free(cb);
    return std.mem.order(u8, ca, cb);
}

test "canonical form of the spec's example" {
    const gpa = std.testing.allocator;
    const fields = [_]Field{
        .{ .key = "total", .value = .{ .number = "19.90" } },
        .{ .key = "id", .value = .{ .number = "255" } },
        .{ .key = "x-y", .value = .{ .number = "1e5" } },
        .{ .key = "p", .value = .{ .variant = .{ .tag = "Point", .args = &.{ .{ .number = "1" }, .{ .number = "2" } } } } },
    };
    const order = Value{ .variant = .{ .tag = "Order", .args = &.{.{ .record = &fields }} } };
    const c = try canonical(gpa, order, .{});
    defer gpa.free(c);
    try std.testing.expectEqualStrings("Order{id:255,p:Point(1,2),total:19.90,\"x-y\":1e5}", c);
}

test "values built in code are checked" {
    const gpa = std.testing.allocator;
    var d: Diagnostic = .{};
    try std.testing.expectError(error.Haus, canonical(gpa, .{ .number = "0xFF" }, .{ .diagnostic = &d }));
    try std.testing.expectEqual(Code.@"invalid-number", d.code);
    try std.testing.expectError(error.Haus, canonical(gpa, Value.tag("lower"), .{ .diagnostic = &d }));
    try std.testing.expectEqual(Code.@"invalid-tag", d.code);
    // The tag rule first: a tag that isn't UTF-8 is `invalid-tag`, not
    // `cannot-encode` (spec §11).
    try std.testing.expectError(error.Haus, canonical(gpa, Value.tag("A\xff"), .{ .diagnostic = &d }));
    try std.testing.expectEqual(Code.@"invalid-tag", d.code);
    try std.testing.expectError(error.Haus, canonical(gpa, .{ .string = "\xff" }, .{ .diagnostic = &d }));
    try std.testing.expectEqual(Code.@"cannot-encode", d.code);
    const dup = [_]Field{ .{ .key = "a", .value = .{ .number = "1" } }, .{ .key = "a", .value = .{ .number = "2" } } };
    try std.testing.expectError(error.Haus, canonical(gpa, .{ .record = &dup }, .{ .diagnostic = &d }));
    try std.testing.expectEqual(Code.@"duplicate-key", d.code);
}

test "the canonical form has only the text limit" {
    const gpa = std.testing.allocator;
    // A value whose arrays share their element: 4 · 2^k − 3 characters.
    var levels: [20]Value = undefined;
    levels[0] = .{ .number = "1" };
    var pairs: [19][2]Value = undefined;
    for (1..20) |i| {
        pairs[i - 1] = .{ levels[i - 1], levels[i - 1] };
        levels[i] = .{ .array = &pairs[i - 1] };
    }
    var d: Diagnostic = .{};
    const small: Limits = .{ .max_text_length = 1000 };
    try std.testing.expectError(error.Haus, canonical(gpa, levels[19], .{ .limits = small, .diagnostic = &d }));
    try std.testing.expectEqual(Code.@"text-too-long", d.code);
    try std.testing.expectEqualStrings("$", d.path());
    try std.testing.expectError(error.Haus, hashAll(gpa, &.{ levels[1], levels[19] }, .{ .limits = small, .diagnostic = &d }));
    try std.testing.expectEqualStrings("$[1]", d.path());
    try std.testing.expectError(error.Haus, compare(gpa, levels[1], levels[19], .{ .limits = small, .diagnostic = &d }));
    try std.testing.expectEqual(Code.@"text-too-long", d.code);
    // 2045 characters: within the limit, whatever its depth.
    const c = try canonical(gpa, levels[9], .{ .limits = .{ .max_text_length = 2045, .max_depth = 1 } });
    defer gpa.free(c);
    // No number limit either.
    const long = try canonical(gpa, .{ .number = "1e99999" }, .{});
    defer gpa.free(long);
    try std.testing.expectEqualStrings("1e99999", long);
}

fn repeated(comptime s: []const u8, comptime n: usize) []const u8 {
    comptime var out: []const u8 = "";
    inline for (0..n) |_| out = out ++ s;
    return out;
}

test "a value parsed within a text limit is written with it, up to 8 times as long" {
    @setEvalBranchQuota(10_000);
    const gpa = std.testing.allocator;
    const root = @import("root.zig");
    const write = @import("write.zig");
    var d: Diagnostic = .{};
    for ([_][]const u8{
        comptime "0x" ++ repeated("F", 829), // 999 decimal digits
        comptime "[" ++ repeated("0xFFFFFFFFFFFFFFFF,", 40) ++ "]",
        comptime "\"" ++ repeated("\u{2028}", 300) ++ "\"", // each written as \u{2028}
        comptime "{ \"\u{2028}\": \"\"\"\n\"\"" ++ repeated("\t", 99) ++ "\n\"\"\" }",
        "T { a: 1, b: 2, c: 3 }",
    }) |text| {
        const limits: Limits = .{ .max_text_length = v.countCodePoints(text) };
        const options: WriteOptions = .{ .limits = limits, .diagnostic = &d };
        const parsed = try root.parseAll(gpa, text, .{ .limits = limits, .diagnostic = &d });
        defer parsed.deinit();
        const val = parsed.value[0];
        const c = try canonical(gpa, val, options);
        defer gpa.free(c);
        _ = try hash(gpa, val, options);
        try std.testing.expect(try equals(gpa, val, val, options));
        gpa.free(try write.stringify(gpa, val, .{ .layout = .minimised, .write = options }));
        gpa.free(try write.stringify(gpa, val, .{ .layout = .compact, .write = options }));
        gpa.free(try @import("json.zig").toHausJson(gpa, val, options));
        // Counted as it is written: at 8 times the limit, and one over.
        const eighth = std.math.divCeil(u64, v.countCodePoints(c), 8) catch unreachable;
        gpa.free(try canonical(gpa, val, .{ .limits = .{ .max_text_length = eighth } }));
        try std.testing.expectError(error.Haus, canonical(gpa, val, .{ .limits = .{ .max_text_length = eighth - 1 }, .diagnostic = &d }));
        try std.testing.expectEqual(Code.@"text-too-long", d.code);
    }
}

test "a depth limit of 0 is for values without nesting" {
    const gpa = std.testing.allocator;
    const root = @import("root.zig");
    var d: Diagnostic = .{};
    const flat: Limits = .{ .max_depth = 0 };
    const one = try root.parseAll(gpa, "1", .{ .limits = flat });
    one.deinit();
    try std.testing.expectError(error.Haus, root.parseAll(gpa, "[]", .{ .limits = flat, .diagnostic = &d }));
    try std.testing.expectEqual(Code.@"nesting-too-deep", d.code);
}

test "a value that contains itself is text-too-long" {
    const gpa = std.testing.allocator;
    const write = @import("write.zig");
    var items = [_]Value{ .{ .number = "1" }, .{ .array = &.{} }, undefined };
    items[2] = .{ .array = &items };
    // Through three containers, after some that don't belong to the cycle.
    var fields = [_]Field{.{ .key = "a", .value = undefined }};
    const args = [_]Value{.{ .array = &.{.{ .record = &fields }} }};
    fields[0].value = .{ .variant = .{ .tag = "T", .args = &args } };
    const outside = Value{ .array = &.{ .{ .array = &.{.{ .number = "1" }} }, .{ .variant = .{ .tag = "U", .args = &.{.{ .record = &fields }} } } } };
    var d: Diagnostic = .{};
    const options: WriteOptions = .{ .diagnostic = &d };
    for ([_]Value{ items[2], outside }) |val| {
        try std.testing.expectError(error.Haus, canonical(gpa, val, options));
        try std.testing.expectEqual(Code.@"text-too-long", d.code);
        try std.testing.expectError(error.Haus, hash(gpa, val, options));
        try std.testing.expectEqual(Code.@"text-too-long", d.code);
        // Writers have a depth limit too, which it is over sooner.
        for ([_]write.Layout{ .pretty, .compact, .minimised }) |layout| {
            try std.testing.expectError(error.Haus, write.stringify(gpa, val, .{ .layout = layout, .write = options }));
            try std.testing.expectEqual(Code.@"nesting-too-deep", d.code);
        }
    }
    // The same parts side by side, and one slice inside another, are no cycle.
    const pair = [_]Value{ .{ .array = items[0..2] }, .{ .array = items[0..2] } };
    const two = Value{ .array = &.{ .{ .array = &pair }, .{ .array = pair[0..1] } } };
    const c = try canonical(gpa, two, options);
    defer gpa.free(c);
    try std.testing.expectEqualStrings("[[[1,[]],[1,[]]],[[1,[]]]]", c);
}

test "the canonical form of a value deeper than a call stack" {
    const gpa = std.testing.allocator;
    const n = 200_000;
    const chain = try gpa.alloc(Value, n);
    defer gpa.free(chain);
    chain[0] = .{ .number = "0" };
    for (1..n) |i| chain[i] = .{ .array = chain[i - 1 .. i] };
    const c = try canonical(gpa, chain[n - 1], .{});
    defer gpa.free(c);
    try std.testing.expectEqual(@as(usize, 2 * (n - 1) + 1), c.len);
}

test "hashAll of nothing is the hash of the empty text" {
    const h = try hashAll(std.testing.allocator, &.{}, .{});
    try std.testing.expectEqualStrings("e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", &h);
}
