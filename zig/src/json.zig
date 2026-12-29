//! The JSON mappings (spec §16): JSON import (§16.1), self-describing JSON
//! (§16.2), schema-based JSON (§16.3) and JSON Lines.
//!
//! JSON is read into a tree first (I-JSON, RFC 7493: no duplicate member
//! names, no unpaired surrogates; number tokens kept as written and held to
//! the number limits of §7), then mapped. An error in the JSON text is at
//! `$` with its line and column; an error in the mapping is at its place in
//! the JSON (§16.3 "Places": member names and array indexes from the root).

const std = @import("std");
const Allocator = std.mem.Allocator;
const v = @import("value.zig");
const Value = v.Value;
const Limits = v.Limits;
const errors = @import("errors.zig");
const Code = errors.Code;
const Diagnostic = errors.Diagnostic;
const Error = errors.Error;
const number = @import("number.zig");
const trieIndex = @import("parser.zig").trieIndex;
const checkLimits = @import("root.zig").checkLimits;
const canonical = @import("canonical.zig");
const schema_mod = @import("schema.zig");
const Type = schema_mod.Type;
const Def = schema_mod.Def;
const decode_mod = @import("decode.zig");
const Decoded = decode_mod.Decoded;
const Path = decode_mod.Path;

// ── the JSON tree ────────────────────────────────────────────

const TrieNode = struct {
    child: u32 = 0,
    sibling: u32 = 0,
    byte: u8 = 0,
    terminal: bool = false,
};

pub const Json = union(enum) {
    null,
    bool: bool,
    /// The number token as written.
    number: []const u8,
    string: []const u8,
    array: []const Json,
    /// Members in the order they were written; names are unique.
    object: []const Member,

    pub const Member = struct { name: []const u8, value: Json };

    pub fn get(j: Json, name: []const u8) ?Json {
        if (j != .object) return null;
        for (j.object) |m| if (std.mem.eql(u8, m.name, name)) return m.value;
        return null;
    }
};

pub const ReadOptions = struct {
    limits: Limits = .{},
    diagnostic: ?*Diagnostic = null,
};

/// What JSON text the reader accepts besides RFC 8259.
const Flavor = struct {
    /// Self-describing JSON: raw DEL, C1 and bidi controls are rejected (§16).
    strict_controls: bool,
    /// The deepest JSON nesting accepted.
    max_depth: u32,
};

const Reader = struct {
    arena: Allocator,
    gpa: Allocator,
    text: []const u8,
    pos: usize = 0,
    flavor: Flavor,
    limits: Limits,
    diag: ?*Diagnostic,
    depth: u32 = 0,
    chars: std.ArrayList(u8) = .empty,
    /// The member names of the open objects, as a trie (duplicates found in
    /// linear time, §7): children are lists of siblings.
    trie: std.ArrayList(TrieNode) = .empty,
    /// The line of `text[0]` (JSON Lines: the line in the stream).
    base_line: u64 = 1,

    fn fail(r: *Reader, code: Code, at: usize, comptime fmt: []const u8, args: anytype) Error {
        if (r.diag) |d| {
            d.set(code, fmt, args);
            var line = r.base_line;
            var start: usize = 0;
            for (r.text[0..@min(at, r.text.len)], 0..) |c, i| if (c == '\n') {
                line += 1;
                start = i + 1;
            };
            d.line = line;
            d.column = 1 + v.countCodePoints(r.text[start..@min(at, r.text.len)]);
            d.offset = at;
            d.setPath("$");
        }
        return error.Haus;
    }

    fn syntax(r: *Reader, comptime what: []const u8) Error {
        return r.missing(r.pos, r.pos, what);
    }

    /// A number that breaks off: no digit at `i`, where its grammar needs
    /// one. The error is at the number's first character (spec §8).
    fn brokenNumber(r: *Reader, start: usize, i: usize, comptime what: []const u8) Error {
        return r.missing(start, i, what);
    }

    /// `what` isn't at `i`: an error at `at`.
    fn missing(r: *Reader, at: usize, i: usize, comptime what: []const u8) Error {
        if (i >= r.text.len) return r.fail(.@"json-syntax", at, "expected " ++ what ++ ", found the end of the text", .{});
        var buf: [16]u8 = undefined;
        return r.fail(.@"json-syntax", at, "expected " ++ what ++ ", found {s}", .{errors.quoteChar(&buf, v.decode(r.text, i).cp)});
    }

    fn ws(r: *Reader) void {
        while (r.pos < r.text.len) switch (r.text[r.pos]) {
            ' ', '\t', '\n', '\r' => r.pos += 1,
            else => return,
        };
    }

    fn document(r: *Reader) Error!Json {
        if (std.mem.startsWith(u8, r.text, "\xEF\xBB\xBF")) r.pos = 3;
        r.ws();
        const j = try r.value();
        r.ws();
        if (r.pos < r.text.len) return r.syntax("the end of the text after the value");
        return j;
    }

    fn enter(r: *Reader) Error!void {
        r.depth += 1;
        if (r.depth > r.flavor.max_depth) return r.fail(.@"nesting-too-deep", r.pos, "JSON nested deeper than {d} levels", .{r.flavor.max_depth});
    }

    fn value(r: *Reader) Error!Json {
        if (r.pos >= r.text.len) return r.syntax("a JSON value");
        switch (r.text[r.pos]) {
            '{' => return r.object(),
            '[' => return r.array(),
            '"' => return .{ .string = try r.string() },
            '-', '0'...'9' => return .{ .number = try r.numberToken() },
            't' => return r.literal("true", .{ .bool = true }),
            'f' => return r.literal("false", .{ .bool = false }),
            'n' => return r.literal("null", .null),
            else => return r.syntax("a JSON value"),
        }
    }

    fn literal(r: *Reader, word: []const u8, j: Json) Error!Json {
        if (!std.mem.startsWith(u8, r.text[r.pos..], word)) return r.syntax("a JSON value");
        r.pos += word.len;
        return j;
    }

    fn array(r: *Reader) Error!Json {
        try r.enter();
        r.pos += 1;
        var items: std.ArrayList(Json) = .empty;
        r.ws();
        if (r.pos < r.text.len and r.text[r.pos] == ']') {
            r.pos += 1;
            r.depth -= 1;
            return .{ .array = &.{} };
        }
        while (true) {
            r.ws();
            try items.append(r.arena, try r.value());
            r.ws();
            if (r.pos >= r.text.len) return r.syntax("',' or ']'");
            if (r.text[r.pos] == ',') {
                r.pos += 1;
                continue;
            }
            if (r.text[r.pos] == ']') break;
            return r.syntax("',' or ']'");
        }
        r.pos += 1;
        r.depth -= 1;
        return .{ .array = items.items };
    }

    /// Inserts a name into the object's trie; false if it was there.
    fn insertName(r: *Reader, root: u32, name: []const u8) Allocator.Error!bool {
        var node = root;
        for (name) |b| {
            var child = r.trie.items[node].child;
            while (child != 0 and r.trie.items[child].byte != b) child = r.trie.items[child].sibling;
            if (child == 0) {
                child = try trieIndex(r.trie.items.len);
                try r.trie.append(r.gpa, .{ .byte = b, .sibling = r.trie.items[node].child });
                r.trie.items[node].child = child;
            }
            node = child;
        }
        if (r.trie.items[node].terminal) return false;
        r.trie.items[node].terminal = true;
        return true;
    }

    fn object(r: *Reader) Error!Json {
        try r.enter();
        r.pos += 1;
        var members: std.ArrayList(Json.Member) = .empty;
        r.ws();
        if (r.pos < r.text.len and r.text[r.pos] == '}') {
            r.pos += 1;
            r.depth -= 1;
            return .{ .object = &.{} };
        }
        const mark = r.trie.items.len;
        defer r.trie.shrinkRetainingCapacity(mark);
        const root = try trieIndex(mark);
        try r.trie.append(r.gpa, .{});
        while (true) {
            r.ws();
            if (r.pos >= r.text.len or r.text[r.pos] != '"') return r.syntax("a member name");
            const name_at = r.pos;
            const name = try r.string();
            // I-JSON: no duplicate names, compared after their escapes are
            // read; found as soon as the name is read.
            if (!try r.insertName(root, name)) {
                return r.fail(.@"duplicate-key", name_at, "duplicate member name {f}", .{errors.quoted(name)});
            }
            r.ws();
            if (r.pos >= r.text.len or r.text[r.pos] != ':') return r.syntax("':'");
            r.pos += 1;
            r.ws();
            try members.append(r.arena, .{ .name = name, .value = try r.value() });
            r.ws();
            if (r.pos >= r.text.len) return r.syntax("',' or '}}'");
            if (r.text[r.pos] == ',') {
                r.pos += 1;
                continue;
            }
            if (r.text[r.pos] == '}') break;
            return r.syntax("',' or '}}'");
        }
        r.pos += 1;
        r.depth -= 1;
        return .{ .object = members.items };
    }

    /// Exactly four hex digits (spec §16): no sign, no `_`, no prefix,
    /// which `std.fmt.parseInt` would accept.
    fn hex4(r: *Reader, at: usize) ?u16 {
        if (at + 4 > r.text.len) return null;
        var x: u16 = 0;
        for (r.text[at .. at + 4]) |c| {
            const d = std.fmt.charToDigit(c, 16) catch return null;
            x = x * 16 + d;
        }
        return x;
    }

    fn string(r: *Reader) Error![]const u8 {
        const open = r.pos;
        var i = r.pos + 1;
        r.chars.clearRetainingCapacity();
        while (true) {
            if (i >= r.text.len) return r.fail(.@"unterminated-string", open, "unterminated string", .{});
            const c = r.text[i];
            if (c == '"') break;
            if (c == '\\') {
                if (i + 1 >= r.text.len) return r.fail(.@"invalid-escape", i, "invalid escape: '\\' at the end of the text", .{});
                const e = r.text[i + 1];
                const simple: ?u8 = switch (e) {
                    '"' => '"',
                    '\\' => '\\',
                    '/' => '/',
                    'b' => 8,
                    'f' => 12,
                    'n' => '\n',
                    'r' => '\r',
                    't' => '\t',
                    else => null,
                };
                if (simple) |s| {
                    try r.chars.append(r.gpa, s);
                    i += 2;
                } else if (e == 'u') {
                    const hi = r.hex4(i + 2) orelse return r.fail(.@"invalid-unicode-escape", i, "\\u needs four hex digits", .{});
                    var cp: u21 = hi;
                    var len: usize = 6;
                    if (hi >= 0xD800 and hi <= 0xDBFF) {
                        if (i + 7 < r.text.len and r.text[i + 6] == '\\' and r.text[i + 7] == 'u') {
                            const lo = r.hex4(i + 8) orelse return r.fail(.@"invalid-unicode-escape", i + 6, "\\u needs four hex digits", .{});
                            if (lo < 0xDC00 or lo > 0xDFFF) return r.fail(.@"unpaired-surrogate", i, "a high surrogate \\u{X:0>4} without its low half", .{hi});
                            cp = 0x10000 + ((@as(u21, hi) - 0xD800) << 10) + (lo - 0xDC00);
                            len = 12;
                        } else return r.fail(.@"unpaired-surrogate", i, "a high surrogate \\u{X:0>4} without its low half", .{hi});
                    } else if (hi >= 0xDC00 and hi <= 0xDFFF) {
                        return r.fail(.@"unpaired-surrogate", i, "a low surrogate \\u{X:0>4} without its high half", .{hi});
                    }
                    var buf: [4]u8 = undefined;
                    const n = std.unicode.utf8Encode(cp, &buf) catch unreachable;
                    try r.chars.appendSlice(r.gpa, buf[0..n]);
                    i += len;
                } else {
                    var buf: [16]u8 = undefined;
                    return r.fail(.@"invalid-escape", i, "invalid escape: '\\' followed by {s}", .{errors.quoteChar(&buf, v.decode(r.text, i + 1).cp)});
                }
            } else {
                const d = v.decode(r.text, i);
                if (d.cp < 0x20) return r.fail(.@"control-character", i, "raw control character U+{X:0>4} in a JSON string", .{d.cp});
                if (r.flavor.strict_controls) {
                    if (v.isControl(d.cp)) return r.fail(.@"control-character", i, "raw control character U+{X:0>4}: self-describing JSON escapes it", .{d.cp});
                    if (v.isBidi(d.cp)) return r.fail(.@"bidi-control", i, "raw bidirectional control U+{X:0>4}: self-describing JSON escapes it", .{d.cp});
                }
                try r.chars.appendSlice(r.gpa, r.text[i .. i + d.len]);
                i += d.len;
            }
        }
        r.pos = i + 1;
        return r.arena.dupe(u8, r.chars.items);
    }

    /// A JSON number token, held to the number limits (§16 "Limits").
    fn numberToken(r: *Reader) Error![]const u8 {
        const start = r.pos;
        var i = start;
        const t = r.text;
        if (t[i] == '-') i += 1;
        if (i >= t.len or !std.ascii.isDigit(t[i])) return r.brokenNumber(start, i, "a digit");
        if (t[i] == '0') {
            i += 1;
        } else while (i < t.len and std.ascii.isDigit(t[i])) i += 1;
        if (i < t.len and t[i] == '.') {
            i += 1;
            const f = i;
            while (i < t.len and std.ascii.isDigit(t[i])) i += 1;
            if (i == f) {
                return r.brokenNumber(start, i, "a digit after '.'");
            }
        }
        if (i < t.len and (t[i] == 'e' or t[i] == 'E')) {
            i += 1;
            if (i < t.len and (t[i] == '+' or t[i] == '-')) i += 1;
            const f = i;
            while (i < t.len and std.ascii.isDigit(t[i])) i += 1;
            if (i == f) {
                return r.brokenNumber(start, i, "a digit in the exponent");
            }
        }
        const token = t[start..i];
        try checkNumberLimits(token, r.limits, r, start);
        r.pos = i;
        return token;
    }
};

/// The number limits of §7 on a decimal literal as written: its length and
/// the absolute value of its exponent.
fn numberLimitCode(token: []const u8, limits: Limits) ?Code {
    if (v.countCodePoints(token) > limits.max_number_length) return .@"number-too-long";
    if (std.mem.indexOfAny(u8, token, "eE")) |e| {
        var digits = token[e + 1 ..];
        if (digits.len > 0 and (digits[0] == '+' or digits[0] == '-')) digits = digits[1..];
        const trimmed = std.mem.trimStart(u8, digits, "0");
        // More digits than any u32 limit has: beyond it, without parsing.
        if (trimmed.len > 10) return .@"exponent-too-large";
        const x = std.fmt.parseInt(u64, if (trimmed.len == 0) "0" else trimmed, 10) catch return .@"exponent-too-large";
        if (x > limits.max_exponent) return .@"exponent-too-large";
    }
    return null;
}

fn checkNumberLimits(token: []const u8, limits: Limits, r: *Reader, at: usize) Error!void {
    if (numberLimitCode(token, limits)) |code| return switch (code) {
        .@"number-too-long" => r.fail(code, at, "number longer than {d} characters", .{limits.max_number_length}),
        else => r.fail(code, at, "exponent larger than {d}", .{limits.max_exponent}),
    };
}

/// A JSON text before it is parsed (§16 "Limits"): its length and UTF-8.
fn checkText(text: []const u8, options: ReadOptions) Error!void {
    @import("root.zig").checkText(text, options.limits, options.diagnostic) catch |e| {
        if (options.diagnostic) |d| d.setPath("$");
        return e;
    };
}

fn readJson(arena: Allocator, gpa: Allocator, text: []const u8, flavor: Flavor, options: ReadOptions) Error!Json {
    try checkText(text, options);
    var r: Reader = .{ .arena = arena, .gpa = gpa, .text = text, .flavor = flavor, .limits = options.limits, .diag = options.diagnostic };
    defer r.chars.deinit(gpa);
    defer r.trie.deinit(gpa);
    return r.document();
}

/// The deepest JSON this binding reads: self-describing JSON (§16.2) of a
/// value of the supported depth (spec §7).
pub const supported_depth = 4 * Limits.supported_depth + 2;

/// Reads any JSON text (RFC 8259, I-JSON), nested at most `max_depth` deep
/// (`unsupported-depth` above `supported_depth`).
pub fn parse(arena: Allocator, gpa: Allocator, text: []const u8, max_depth: u32, options: ReadOptions) Error!Json {
    if (max_depth > supported_depth) return canonical.failValue(options.diagnostic, .@"unsupported-depth", "a JSON depth limit of {d} is above the {d} levels this binding supports", .{ max_depth, supported_depth });
    return readJson(arena, gpa, text, .{ .strict_controls = false, .max_depth = max_depth }, options);
}

// ── mapping errors ───────────────────────────────────────────

/// Never inlined: its buffer would grow the frames of the recursive
/// readers that call it (spec §7, the stack needed at the supported depth).
noinline fn failAt(arena: Allocator, diag: ?*Diagnostic, code: Code, path: *const Path, comptime fmt: []const u8, args: anytype) Error {
    if (diag) |d| {
        d.set(code, fmt, args);
        d.line = 0;
        d.column = 0;
        d.offset = 0;
        path.setIn(d, arena, null);
    }
    return error.Haus;
}

/// The depth of a value as values built in code count it (§7: a record
/// payload is one level), checked against the limit (§16 "Limits").
fn checkDepth(val: Value, limits: Limits, diag: ?*Diagnostic) Error!void {
    if (depthOf(val, 0, limits.max_depth) > limits.max_depth) {
        if (diag) |d| {
            d.set(.@"nesting-too-deep", "the value is nested deeper than {d} levels", .{limits.max_depth});
            d.line = 0;
            d.column = 0;
            d.setPath("$");
        }
        return error.Haus;
    }
}

fn depthOf(val: Value, depth: u32, max: u32) u32 {
    if (depth > max) return depth;
    return switch (val) {
        .array => |items| blk: {
            var m = depth + 1;
            for (items) |x| m = @max(m, depthOf(x, depth + 1, max));
            break :blk m;
        },
        .record => |fields| blk: {
            var m = depth + 1;
            for (fields) |f| m = @max(m, depthOf(f.value, depth + 1, max));
            break :blk m;
        },
        .variant => |x| blk: {
            if (x.args.len == 0) break :blk depth;
            var m = depth + 1;
            if (x.args.len == 1 and x.args[0] == .record) {
                for (x.args[0].record) |f| m = @max(m, depthOf(f.value, depth + 1, max));
            } else for (x.args) |a| {
                m = @max(m, depthOf(a, depth + 1, max));
            }
            break :blk m;
        },
        else => depth,
    };
}

fn normalized(arena: Allocator, token: []const u8) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try number.appendNormalized(arena, &out, token);
    return out.items;
}

// ── JSON import (§16.1) ──────────────────────────────────────

fn importValue(arena: Allocator, j: Json) Allocator.Error!Value {
    return switch (j) {
        .null => Value.tag("None"),
        .bool => |b| Value.tag(if (b) "True" else "False"),
        .number => |n| .{ .number = try normalized(arena, n) },
        .string => |s| .{ .string = s },
        .array => |items| blk: {
            const out = try arena.alloc(Value, items.len);
            for (items, 0..) |x, i| out[i] = try importValue(arena, x);
            break :blk .{ .array = out };
        },
        .object => |members| blk: {
            const out = try arena.alloc(v.Field, members.len);
            for (members, 0..) |m, i| out[i] = .{ .key = m.name, .value = try importValue(arena, m.value) };
            break :blk .{ .record = out };
        },
    };
}

/// Reads any JSON text as a haus value (§16.1): nothing in it is special.
pub fn importJson(arena: Allocator, gpa: Allocator, text: []const u8, options: ReadOptions) Error!Value {
    try checkLimits(options.limits, options.diagnostic);
    const j = try readJson(arena, gpa, text, .{ .strict_controls = false, .max_depth = options.limits.max_depth }, options);
    return importValue(arena, j);
}

// ── self-describing JSON (§16.2) ─────────────────────────────

fn hausValue(arena: Allocator, j: Json, path: *const Path, options: ReadOptions) Error!Value {
    const diag = options.diagnostic;
    switch (j) {
        .string => |s| return .{ .string = s },
        .array => |items| {
            const out = try arena.alloc(Value, items.len);
            for (items, 0..) |x, i| {
                const p = path.index(i);
                out[i] = try hausValue(arena, x, &p, options);
            }
            return .{ .array = out };
        },
        .object => |members| {
            if (members.len == 1 and std.mem.eql(u8, members[0].name, "_num")) {
                const p = path.key("_num");
                const n = members[0].value;
                if (n != .string) return failAt(arena, diag, .@"haus-json-number", &p, "_num is not a string", .{});
                if (!number.isNormalized(n.string)) {
                    return failAt(arena, diag, .@"haus-json-number", &p, "{f} is not a normalized number literal", .{errors.quoted(n.string)});
                }
                if (numberLimitCode(n.string, options.limits)) |code| return failAt(arena, diag, code, &p, "the number is outside the limits", .{});
                return .{ .number = n.string };
            }
            if (members.len == 1 and std.mem.eql(u8, members[0].name, "_bytes")) {
                const p = path.key("_bytes");
                const b = members[0].value;
                if (b != .string or b.string.len % 2 != 0) return failAt(arena, diag, .@"haus-json-bytes", &p, "_bytes is not two lowercase hex digits per byte", .{});
                for (b.string) |c| if (!((c >= '0' and c <= '9') or (c >= 'a' and c <= 'f'))) {
                    return failAt(arena, diag, .@"haus-json-bytes", &p, "_bytes is not two lowercase hex digits per byte", .{});
                };
                const out = try arena.alloc(u8, b.string.len / 2);
                _ = std.fmt.hexToBytes(out, b.string) catch unreachable;
                return .{ .bytes = out };
            }
            if (members.len == 1 and std.mem.eql(u8, members[0].name, "_rec")) {
                const p = path.key("_rec");
                const rec = members[0].value;
                if (rec != .object) return failAt(arena, diag, .@"haus-json-form", &p, "_rec is not an object", .{});
                const out = try arena.alloc(v.Field, rec.object.len);
                for (rec.object, 0..) |m, i| {
                    const q = p.key(m.name);
                    out[i] = .{ .key = m.name, .value = try hausValue(arena, m.value, &q, options) };
                }
                return .{ .record = out };
            }
            const tag = j.get("_tag");
            const args = j.get("_args");
            if (tag != null and (members.len == 1 or (members.len == 2 and args != null))) {
                if (tag.? != .string or !v.isTag(tag.?.string)) return failAt(arena, diag, .@"invalid-tag", path, "_tag is not a tag", .{});
                if (args) |a| {
                    const p = path.key("_args");
                    if (a != .array or a.array.len == 0) return failAt(arena, diag, .@"haus-json-form", &p, "_args is not a non-empty array", .{});
                    const out = try arena.alloc(Value, a.array.len);
                    for (a.array, 0..) |x, i| {
                        const q = p.index(i);
                        out[i] = try hausValue(arena, x, &q, options);
                    }
                    return .{ .variant = .{ .tag = tag.?.string, .args = out } };
                }
                return Value.tag(tag.?.string);
            }
            return failAt(arena, diag, .@"haus-json-form", path, "an object that is none of the forms of self-describing JSON", .{});
        },
        .number => return failAt(arena, diag, .@"haus-json-form", path, "a bare number: write {{\"_num\": \"…\"}}", .{}),
        .bool => return failAt(arena, diag, .@"haus-json-form", path, "true or false: write {{\"_tag\": \"True\"}}", .{}),
        .null => return failAt(arena, diag, .@"haus-json-form", path, "null: write {{\"_tag\": \"None\"}}", .{}),
    }
}

fn envelope(arena: Allocator, j: Json, path: *const Path, options: ReadOptions) Error!Value {
    const diag = options.diagnostic;
    if (j != .object or j.object.len != 2) return failAt(arena, diag, .@"haus-json-form", path, "not an envelope {{\"_haus\": 1, \"_value\": …}}", .{});
    const version = j.get("_haus") orelse return failAt(arena, diag, .@"haus-json-form", path, "not an envelope {{\"_haus\": 1, \"_value\": …}}", .{});
    const val = j.get("_value") orelse return failAt(arena, diag, .@"haus-json-form", path, "not an envelope {{\"_haus\": 1, \"_value\": …}}", .{});
    if (version != .number or !std.mem.eql(u8, version.number, "1")) {
        const p = path.key("_haus");
        return failAt(arena, diag, .@"haus-json-version", &p, "_haus is not 1, the only version of the form", .{});
    }
    const p = path.key("_value");
    const out = try hausValue(arena, val, &p, options);
    try checkDepth(out, options.limits, diag);
    return out;
}

fn hausFlavor(limits: Limits) Flavor {
    return .{ .strict_controls = true, .max_depth = 4 * limits.max_depth + 2 };
}

/// Reads self-describing JSON (§16.2): an envelope around one value.
pub fn fromHausJson(arena: Allocator, gpa: Allocator, text: []const u8, options: ReadOptions) Error!Value {
    try checkLimits(options.limits, options.diagnostic);
    const j = try readJson(arena, gpa, text, hausFlavor(options.limits), options);
    return envelope(arena, j, &Path.root, options);
}

/// Reads JSON Lines of self-describing JSON (§16 "Streams"): one envelope
/// per line. An error in a line's text is at `$`, with its line and column in
/// the stream; the path of one in what the line's JSON says starts with the
/// line's index (`$[3]`).
pub fn fromHausJsonLines(arena: Allocator, gpa: Allocator, text: []const u8, options: ReadOptions) Error![]const Value {
    try checkLimits(options.limits, options.diagnostic);
    var out: std.ArrayList(Value) = .empty;
    const mark = "\xEF\xBB\xBF";
    // A byte order mark alone is no line; one at the start is a character of
    // the first line, for the places of errors, but ignored.
    var rest = if (std.mem.eql(u8, text, mark)) "" else text;
    var index: usize = 0;
    var line_no: u64 = 1;
    while (rest.len > 0) : (index += 1) {
        const nl = std.mem.indexOfScalar(u8, rest, '\n');
        var line = if (nl) |k| rest[0..k] else rest;
        rest = if (nl) |k| rest[k + 1 ..] else rest[rest.len..];
        if (line.len > 0 and line[line.len - 1] == '\r') line = line[0 .. line.len - 1];
        const p = Path.root.index(index);
        try checkLine(line, line_no, options);
        const json = if (index == 0 and std.mem.startsWith(u8, line, mark)) line[mark.len..] else line;
        if (std.mem.trim(u8, json, " \t").len == 0) {
            if (options.diagnostic) |d| {
                d.set(.@"json-syntax", "line {d} is empty: no JSON text", .{line_no});
                d.line = line_no;
                // The end of the line; a byte order mark is a character of it.
                d.column = 1 + v.countCodePoints(line);
                d.setPath("$");
            }
            return error.Haus;
        }
        if (std.mem.startsWith(u8, json, mark)) {
            if (options.diagnostic) |d| {
                d.set(.@"json-syntax", "a byte order mark at the start of line {d}", .{line_no});
                d.line = line_no;
                d.column = if (json.len < line.len) 2 else 1;
                d.setPath("$");
            }
            return error.Haus;
        }
        var r: Reader = .{ .arena = arena, .gpa = gpa, .text = line, .flavor = hausFlavor(options.limits), .limits = options.limits, .diag = options.diagnostic, .base_line = line_no };
        defer r.chars.deinit(gpa);
        defer r.trie.deinit(gpa);
        const j = try r.document();
        try out.append(arena, try envelope(arena, j, &p, options));
        line_no += 1;
    }
    return out.items;
}

/// The text limit applies to each line, its end not counted.
fn checkLine(line: []const u8, line_no: u64, options: ReadOptions) Error!void {
    checkText(line, options) catch |e| {
        if (options.diagnostic) |d| if (d.line != 0) {
            d.line = line_no;
        };
        return e;
    };
}

/// Appends `s` as a JSON string, escaping what §16 asks writers to escape.
pub fn appendString(gpa: Allocator, out: *std.ArrayList(u8), s: []const u8) Allocator.Error!void {
    try out.append(gpa, '"');
    var i: usize = 0;
    while (i < s.len) {
        const d = v.decode(s, i);
        switch (d.cp) {
            '"' => try out.appendSlice(gpa, "\\\""),
            '\\' => try out.appendSlice(gpa, "\\\\"),
            '\n' => try out.appendSlice(gpa, "\\n"),
            '\r' => try out.appendSlice(gpa, "\\r"),
            '\t' => try out.appendSlice(gpa, "\\t"),
            else => if (v.isControl(d.cp) or v.isBidi(d.cp) or d.cp == 0x2028 or d.cp == 0x2029) {
                try out.print(gpa, "\\u{x:0>4}", .{d.cp});
            } else try out.appendSlice(gpa, s[i .. i + d.len]),
        }
        i += d.len;
    }
    try out.append(gpa, '"');
}

/// The self-describing form of a value, without the envelope.
pub fn appendHausValue(gpa: Allocator, out: *std.ArrayList(u8), val: Value) Allocator.Error!void {
    switch (val) {
        .string => |s| try appendString(gpa, out, s),
        .number => |n| {
            try out.appendSlice(gpa, "{\"_num\":");
            try appendString(gpa, out, n);
            try out.append(gpa, '}');
        },
        .bytes => |b| {
            try out.appendSlice(gpa, "{\"_bytes\":\"");
            for (b) |byte| try out.print(gpa, "{x:0>2}", .{byte});
            try out.appendSlice(gpa, "\"}");
        },
        .array => |items| {
            try out.append(gpa, '[');
            for (items, 0..) |x, i| {
                if (i > 0) try out.append(gpa, ',');
                try appendHausValue(gpa, out, x);
            }
            try out.append(gpa, ']');
        },
        .record => |fields| {
            try out.appendSlice(gpa, "{\"_rec\":{");
            for (fields, 0..) |f, i| {
                if (i > 0) try out.append(gpa, ',');
                try appendString(gpa, out, f.key);
                try out.append(gpa, ':');
                try appendHausValue(gpa, out, f.value);
            }
            try out.appendSlice(gpa, "}}");
        },
        .variant => |x| {
            try out.appendSlice(gpa, "{\"_tag\":");
            try appendString(gpa, out, x.tag);
            if (x.args.len > 0) {
                try out.appendSlice(gpa, ",\"_args\":[");
                for (x.args, 0..) |a, i| {
                    if (i > 0) try out.append(gpa, ',');
                    try appendHausValue(gpa, out, a);
                }
                try out.append(gpa, ']');
            }
            try out.append(gpa, '}');
        },
    }
}

/// Writes a value as self-describing JSON (§16.2), in its envelope. The
/// value is checked as written (values built in code, §11).
pub fn toHausJson(gpa: Allocator, val: Value, options: canonical.WriteOptions) Error![]u8 {
    try checkLimits(options.limits, options.diagnostic);
    var sink: std.ArrayList(u8) = .empty;
    defer sink.deinit(gpa);
    try canonical.appendChecked(gpa, &sink, val, options);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, "{\"_haus\":1,\"_value\":");
    try appendHausValue(gpa, &out, val);
    try out.append(gpa, '}');
    return out.toOwnedSlice(gpa);
}

// ── schema-based JSON (§16.3) ────────────────────────────────

/// The JSON form of `std/uuid`'s `Uuid` is its string (§16.3).
fn isUuid(t: *const Type) bool {
    return t.kind == .named and t.kind.named.end.isStdUuid();
}

fn appendBase64(gpa: Allocator, out: *std.ArrayList(u8), bytes: []const u8) Allocator.Error!void {
    const enc = std.base64.standard.Encoder;
    const start = out.items.len;
    try out.resize(gpa, start + enc.calcSize(bytes.len));
    _ = enc.encode(out.items[start..], bytes);
}

const Writer = struct {
    arena: Allocator,
    gpa: Allocator,
    out: *std.ArrayList(u8),
    diag: ?*Diagnostic,
    reveal_secrets: bool,

    fn put(w: *Writer, s: []const u8) Allocator.Error!void {
        try w.out.appendSlice(w.gpa, s);
    }

    fn write(w: *Writer, t: *const Type, d: Decoded, path: *const Path) Error!void {
        if (isUuid(t)) return appendString(w.gpa, w.out, d.variant.args[0].string);
        switch (t.structure().kind) {
            .record => |rec| return w.record(rec, d.record, path),
            .variant => |vt| {
                if (vt.uses_null) {
                    if (d.variant.args.len == 0) return w.put("null");
                    const p = path.index(0);
                    return w.write(vt.payloads[1].args[0], d.variant.args[0], &p);
                }
                return w.variant(vt, d, path);
            },
            .time => return appendString(w.gpa, w.out, d.time.text),
            .builtin => |b| return w.builtin(b.type, b.arg, d, path),
            .named, .link => unreachable,
        }
    }

    fn builtin(w: *Writer, b: schema_mod.Builtin, arg: *const Type, d: Decoded, path: *const Path) Error!void {
        switch (b) {
            .String => try appendString(w.gpa, w.out, d.string),
            .Bytes => {
                try w.put("\"");
                try appendBase64(w.gpa, w.out, d.bytes);
                try w.put("\"");
            },
            .Int8, .Int16, .Int32, .UInt8, .UInt16, .UInt32 => try w.put(d.int),
            .Int, .Int64, .UInt64 => try appendString(w.gpa, w.out, d.int),
            .Float64, .Float32 => {
                const x: f64 = if (b == .Float64) d.float64 else d.float32;
                if (std.math.isNan(x)) return w.put("\"NaN\"");
                if (std.math.isInf(x)) return w.put(if (x > 0) "\"Infinity\"" else "\"-Infinity\"");
                var buf: [64]u8 = undefined;
                try w.put(if (b == .Float64) decode_mod.formatFloat(f64, d.float64, &buf) else decode_mod.formatFloat(f32, d.float32, &buf));
            },
            .Decimal => try appendString(w.gpa, w.out, d.decimal),
            .Bool => try w.put(if (std.mem.eql(u8, d.variant.tag, "True")) "true" else "false"),
            .Any => try appendHausValue(w.gpa, w.out, d.any),
            // Refused unless the writer was told to reveal secrets (spec
            // §15, "Encoding a secret"), as `toJson`'s check already did.
            .Secret => {
                if (!w.reveal_secrets) return failAt(w.arena, w.diag, .@"cannot-encode", path, "a Secret is not written unless the writer is told to reveal secrets (reveal_secrets); the value is not shown", .{});
                // Its error would say something of the value (spec §15).
                w.write(arg, d.reveal(), path) catch |e| switch (e) {
                    error.Haus => return failAt(w.arena, w.diag, .@"invalid-secret", path, "the value of this Secret can't be written for its type (the value is not shown)", .{}),
                    else => return e,
                };
            },
            .Array => {
                try w.put("[");
                for (d.array, 0..) |x, i| {
                    if (i > 0) try w.put(",");
                    const p = path.index(i);
                    try w.write(arg, x, &p);
                }
                try w.put("]");
            },
            .Map => {
                try w.put("{");
                for (d.map, 0..) |e, i| {
                    if (i > 0) try w.put(",");
                    try appendString(w.gpa, w.out, e.key);
                    try w.put(":");
                    const p = path.key(e.key);
                    try w.write(arg, e.value, &p);
                }
                try w.put("}");
            },
            .Stream, .Maybe, .Result => unreachable,
        }
    }

    fn fields(w: *Writer, rec: *const schema_mod.Record, entries: []const Decoded.Entry, path: *const Path, first: bool) Error!void {
        var sep = !first;
        var guess: usize = 0;
        for (entries) |e| {
            const k = rec.shape.find(e.key, guess).?;
            guess = k + 1;
            if (sep) try w.put(",");
            sep = true;
            try appendString(w.gpa, w.out, e.key);
            try w.put(":");
            const p = path.key(e.key);
            try w.write(rec.types[k], e.value, &p);
        }
    }

    fn record(w: *Writer, rec: *const schema_mod.Record, entries: []const Decoded.Entry, path: *const Path) Error!void {
        try w.put("{");
        try w.fields(rec, entries, path, true);
        try w.put("}");
    }

    fn variant(w: *Writer, vt: *const schema_mod.Variant, d: Decoded, path: *const Path) Error!void {
        if (d == .unknown) {
            try w.put("{\"_tag\":");
            try appendString(w.gpa, w.out, d.unknown.tag);
            if (d.unknown.args.len > 0) {
                try w.put(",\"_args\":[");
                for (d.unknown.args, 0..) |a, i| {
                    if (i > 0) try w.put(",");
                    try appendHausValue(w.gpa, w.out, a);
                }
                try w.put("]");
            }
            return w.put("}");
        }
        const t = d.variant;
        if (vt.shape.is_enum) return appendString(w.gpa, w.out, t.tag);
        const k = vt.shape.find(t.tag).?;
        const types = vt.payloads[k].args;
        switch (vt.shape.cases[k].form) {
            .none => {
                try w.put("{\"_tag\":");
                try appendString(w.gpa, w.out, t.tag);
                try w.put("}");
            },
            .record => {
                const rec = types[0].structure().kind.record;
                if (rec.shape.json_names) {
                    return failAt(w.arena, w.diag, .@"no-json-form", path, "{f} has a field named _tag or _args: it has no schema-based JSON form", .{errors.quoted(t.tag)});
                }
                try w.put("{\"_tag\":");
                try appendString(w.gpa, w.out, t.tag);
                try w.fields(rec, t.args[0].record, path, false);
                try w.put("}");
            },
            .positional => {
                try w.put("{\"_tag\":");
                try appendString(w.gpa, w.out, t.tag);
                if (types.len == 1) {
                    try w.put(",\"value\":");
                    const p = path.index(0);
                    try w.write(types[0], t.args[0], &p);
                } else {
                    try w.put(",\"values\":[");
                    for (t.args, 0..) |a, i| {
                        if (i > 0) try w.put(",");
                        const p = path.index(i);
                        try w.write(types[i], a, &p);
                    }
                    try w.put("]");
                }
                try w.put("}");
            },
        }
    }
};

pub const WriteJsonOptions = struct {
    diagnostic: ?*Diagnostic = null,
    /// Whether every `Secret` is written in full (spec §15, "Encoding a
    /// secret", `revealSecrets`). Off by default: a secret is refused,
    /// `cannot-encode` at the secret, without its value.
    reveal_secrets: bool = false,
};

/// Writes a decoded value of `def` as schema-based JSON (§16.3). It may
/// hold codecs' host values (§13.4). A `Secret` is refused
/// (`cannot-encode` at the secret) unless `options.reveal_secrets` is set.
pub fn toJson(gpa: Allocator, def: *const Def, d: Decoded, options: WriteJsonOptions) Error![]u8 {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    defer if (options.diagnostic) |dg| dg.dropLongPath();
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var w: Writer = .{ .arena = arena_state.allocator(), .gpa = gpa, .out = &out, .diag = options.diagnostic, .reveal_secrets = options.reveal_secrets };
    // A value a type's rule rejects is not written (packages.md §6:
    // `cannot-encode`, at the type's place); nor a secret, unless told to
    // reveal it, nor a value built in code at a secret's place.
    // Host values of codecs (§13.4) are written as their codec encodes them.
    const plain = try decode_mod.encodeDecoded(arena_state.allocator(), def, d, .{ .diagnostic = options.diagnostic, .reveal_secrets = options.reveal_secrets });
    try w.write(if (def.stream) def.body else &def.node, plain, &Path.root);
    return out.toOwnedSlice(gpa);
}

// ── reading schema-based JSON ────────────────────────────────

const JsonReader = struct {
    arena: Allocator,
    diag: ?*Diagnostic,
    options: ReadOptions,
    /// The steps its rules took. The text read bounds them (§15, "The cost
    /// of decoding"), which `fromJson` checks at the end.
    steps: u64 = 0,

    fn fail(r: *JsonReader, code: Code, path: *const Path, comptime fmt: []const u8, args: anytype) Error {
        return failAt(r.arena, r.diag, code, path, fmt, args);
    }

    fn kindName(j: Json) []const u8 {
        return switch (j) {
            .null => "null",
            .bool => "true or false",
            .number => "a number",
            .string => "a string",
            .array => "an array",
            .object => "an object",
        };
    }

    noinline fn mismatch(r: *JsonReader, path: *const Path, comptime expected: []const u8, j: Json) Error {
        return r.fail(.@"type-mismatch", path, "expected " ++ expected ++ ", found {s}", .{kindName(j)});
    }

    noinline fn failMissingField(r: *JsonReader, path: *const Path, key: []const u8) Error {
        return r.fail(.@"missing-field", path, "missing field {f}", .{errors.quoted(key)});
    }

    noinline fn failUnknownTag(r: *JsonReader, vt: *const schema_mod.Variant, path: *const Path, tag: []const u8) Error {
        if (vt.holds_secret) return r.fail(.@"unknown-tag", path, "not a tag of this closed variant", .{});
        return r.fail(.@"unknown-tag", path, "{f} is not a tag of this closed variant", .{errors.quoted(tag)});
    }

    noinline fn failPayload(r: *JsonReader, vt: *const schema_mod.Variant, path: *const Path, tag: []const u8, want: usize) Error {
        if (vt.holds_secret) return r.fail(.@"wrong-payload", path, "the tag takes {d} values", .{want});
        return r.fail(.@"wrong-payload", path, "{f} takes {d} values", .{ errors.quoted(tag), want });
    }

    /// A std/time value's JSON form, its string (spec §16.3), checked with
    /// the type's rule: `invalid-time` when it rejects it.
    noinline fn timeString(r: *JsonReader, t: *const schema_mod.TimeType, j: Json, path: *const Path) Error!Decoded {
        if (j != .string) return r.mismatch(path, "a string", j);
        switch (try decode_mod.timeRule(r.arena, t, j.string, &r.steps)) {
            .ok => {},
            .rejected => |m| return r.fail(.@"invalid-time", path, "not a valid {s}: {f}", .{ t.kind.typeName(), m }),
        }
        return .{ .time = .{ .kind = t.kind, .text = j.string } };
    }

    /// `std/uuid`'s `Uuid` JSON form: a bare string (spec §16.3), checked
    /// with the type's rule (`rule-rejected` with `std/uuid#Uuid`).
    noinline fn uuidString(r: *JsonReader, def: *const Def, j: Json, path: *const Path) Error!Decoded {
        if (j != .string) return r.mismatch(path, "a string", j);
        const args = try r.arena.alloc(Decoded, 1);
        args[0] = .{ .string = j.string };
        const d: Decoded = .{ .variant = .{ .tag = "Uuid", .args = args } };
        try r.checkRule(def, d, path);
        return d;
    }

    /// Reads `j` as a value of `t`, then checks the rule of the type its
    /// names stand for (packages.md §6: a rule is checked where a binding
    /// decodes haus JSON).
    fn read(r: *JsonReader, t: *const Type, j: Json, path: *const Path) Error!Decoded {
        if (t.kind == .named and decode_mod.hasRule(t.kind.named)) return r.ruled(t.kind.named.end, j, path);
        return r.readValue(t, j, path);
    }

    /// A step of its own, which keeps the frame of the recursion small.
    noinline fn ruled(r: *JsonReader, def: *const Def, j: Json, path: *const Path) Error!Decoded {
        if (def.isStdUuid()) return r.uuidString(def, j, path);
        const d = try @call(.never_inline, readValue, .{ r, def.body, j, path });
        try r.checkRule(def, d, path);
        return d;
    }

    /// The type's rule (spec/rules.md §9).
    noinline fn checkRule(r: *JsonReader, def: *const Def, d: Decoded, path: *const Path) Error!void {
        switch (try decode_mod.langRule(r.arena, def, d, &r.steps)) {
            .ok => {},
            .rejected => |m| {
                const err = r.fail(.@"rule-rejected", path, "{f}", .{m});
                if (r.diag) |dg| dg.setTypeId(def.id);
                return err;
            },
        }
    }

    fn readValue(r: *JsonReader, t: *const Type, j: Json, path: *const Path) Error!Decoded {
        switch (t.structure().kind) {
            .record => |rec| {
                if (j != .object) return r.mismatch(path, "an object", j);
                return .{ .record = try r.recordFields(rec, j.object, path, null) };
            },
            .variant => |vt| {
                if (vt.uses_null) {
                    if (j == .null) return .{ .variant = .{ .tag = "None" } };
                    const args = try r.arena.alloc(Decoded, 1);
                    args[0] = try r.read(vt.payloads[1].args[0], j, path);
                    return .{ .variant = .{ .tag = "Some", .args = args } };
                }
                return r.variant(vt, j, path);
            },
            .time => |x| return r.timeString(x, j, path),
            .builtin => |b| return r.builtin(b.type, b.arg, j, path),
            .named, .link => unreachable,
        }
    }

    noinline fn bigInteger(r: *JsonReader, b: schema_mod.Builtin, j: Json, path: *const Path) Error!Decoded {
        if (j != .string) return r.mismatch(path, "a string holding an integer", j);
        const s = j.string;
        // -?(0|[1-9][0-9]*)
        const body = if (s.len > 0 and s[0] == '-') s[1..] else s;
        const whole = body.len > 0 and (std.mem.eql(u8, body, "0") or (body[0] >= '1' and body[0] <= '9')) and for (body) |c| {
            if (!std.ascii.isDigit(c)) break false;
        } else true;
        if (!whole) {
            if (isJsonNumber(s)) return r.fail(.@"not-an-integer", path, "{f} is not a whole number", .{errors.quoted(s)});
            return r.fail(.@"invalid-number", path, "{f} is not an integer", .{errors.quoted(s)});
        }
        const text = if (std.mem.eql(u8, s, "-0")) "0" else s;
        if (b == .Int) {
            if (v.countCodePoints(text) > r.options.limits.max_number_length) return r.fail(.@"number-too-long", path, "integer longer than {d} characters", .{r.options.limits.max_number_length});
            return .{ .int = text };
        }
        const val: Value = .{ .number = text };
        return decode_mod.decodeType(r.arena, &schema_mod.scalars[@backingInt(b)], val, .{ .diagnostic = r.diag, .base = path });
    }

    noinline fn builtinScalar(r: *JsonReader, b: schema_mod.Builtin, j: Json, path: *const Path) Error!Decoded {
        switch (b) {
            .String => return if (j == .string) .{ .string = j.string } else r.mismatch(path, "a string", j),
            .Bytes => {
                if (j != .string) return r.mismatch(path, "a base64 string", j);
                return .{ .bytes = decodeBase64(r.arena, j.string) orelse return r.fail(.@"invalid-base64", path, "not canonical base64 with padding", .{}) };
            },
            .Int8, .Int16, .Int32, .UInt8, .UInt16, .UInt32 => {
                if (j != .number) return r.mismatch(path, "a number", j);
                return decode_mod.decodeType(r.arena, &schema_mod.scalars[@backingInt(b)], .{ .number = try normalized(r.arena, j.number) }, .{ .diagnostic = r.diag, .base = path });
            },
            .Int, .Int64, .UInt64 => return r.bigInteger(b, j, path),
            .Float64, .Float32 => {
                if (j == .string) {
                    const s = j.string;
                    const x: ?f64 = if (std.mem.eql(u8, s, "NaN")) std.math.nan(f64) else if (std.mem.eql(u8, s, "Infinity")) std.math.inf(f64) else if (std.mem.eql(u8, s, "-Infinity")) -std.math.inf(f64) else null;
                    if (x) |f| return if (b == .Float64) .{ .float64 = f } else .{ .float32 = @floatCast(f) };
                    return r.fail(.@"type-mismatch", path, "expected a number, \"NaN\", \"Infinity\" or \"-Infinity\", found {f}", .{errors.quoted(s)});
                }
                if (j != .number) return r.mismatch(path, "a number", j);
                return decode_mod.decodeType(r.arena, &schema_mod.scalars[@backingInt(b)], .{ .number = try normalized(r.arena, j.number) }, .{ .diagnostic = r.diag, .base = path });
            },
            .Decimal => {
                if (j != .string) return r.mismatch(path, "a string holding a number", j);
                if (!isJsonNumber(j.string)) return r.fail(.@"invalid-number", path, "{f} is not a JSON number literal", .{errors.quoted(j.string)});
                if (numberLimitCode(j.string, r.options.limits)) |code| return r.fail(code, path, "the number is outside the limits", .{});
                return .{ .decimal = try normalized(r.arena, j.string) };
            },
            .Any => return .{ .any = try hausValue(r.arena, j, path, r.options) },
            .Bool => {
                if (j != .bool) return r.mismatch(path, "true or false", j);
                return .{ .variant = .{ .tag = if (j.bool) "True" else "False" } };
            },
            .Stream => return r.fail(.@"type-mismatch", path, "a Stream describes a whole file", .{}),
            .Secret, .Array, .Map, .Maybe, .Result => unreachable,
        }
    }

    fn builtin(r: *JsonReader, b: schema_mod.Builtin, arg: *const Type, j: Json, path: *const Path) Error!Decoded {
        switch (b) {
            .Secret => {
                const inner = r.read(arg, j, path) catch |e| switch (e) {
                    error.Haus => return r.fail(.@"invalid-secret", path, "the value of this Secret is not valid for its type (the value is not shown)", .{}),
                    else => return e,
                };
                const box = try r.arena.create(Decoded);
                box.* = inner;
                return .{ .secret = .of(box) };
            },
            .Array => {
                if (j != .array) return r.mismatch(path, "an array", j);
                const out = try r.arena.alloc(Decoded, j.array.len);
                for (j.array, 0..) |x, i| {
                    const p = path.index(i);
                    out[i] = try r.read(arg, x, &p);
                }
                return .{ .array = out };
            },
            .Map => {
                if (j != .object) return r.mismatch(path, "an object", j);
                const out = try r.arena.alloc(Decoded.Entry, j.object.len);
                for (j.object, 0..) |m, i| {
                    const p = path.key(m.name);
                    out[i] = .{ .key = m.name, .value = try r.read(arg, m.value, &p) };
                }
                return .{ .map = out };
            },
            else => return r.builtinScalar(b, j, path),
        }
    }

    /// The fields of a record from an object's members; `skip` is a member
    /// that isn't a field (`_tag` beside a record case's fields).
    fn recordFields(r: *JsonReader, rec: *const schema_mod.Record, members: []const Json.Member, path: *const Path, skip: ?[]const u8) Error![]const Decoded.Entry {
        const shape = rec.shape;
        const absent = std.math.maxInt(u32);
        const slots = try r.arena.alloc(u32, members.len);
        var required: u32 = 0;
        var guess: usize = 0;
        for (members, slots) |m, *slot| {
            slot.* = shape.find(m.name, guess) orelse absent;
            if (slot.* == absent) continue;
            guess = slot.* + 1;
            if (!shape.fields[slot.*].optional) required += 1;
        }
        if (required < shape.required) return r.missing(shape, slots, path);
        var out: std.ArrayList(Decoded.Entry) = .empty;
        try out.ensureTotalCapacity(r.arena, members.len);
        for (members, slots) |m, slot| {
            if (skip) |s| if (std.mem.eql(u8, m.name, s)) continue;
            const p = path.key(m.name);
            if (slot != absent) {
                out.appendAssumeCapacity(.{ .key = m.name, .value = try r.read(rec.types[slot], m.value, &p) });
            } else if (shape.closed) {
                return r.fail(.@"unknown-field", &p, "not a field of this closed record", .{});
            }
        }
        return out.items;
    }

    /// `missing-field` for the first required field that no slot names.
    noinline fn missing(r: *JsonReader, shape: *const schema_mod.RecordShape, slots: []const u32, path: *const Path) Error {
        var present = try std.DynamicBitSetUnmanaged.initEmpty(r.arena, shape.fields.len);
        for (slots) |slot| if (slot < shape.fields.len) present.set(slot);
        for (shape.fields, 0..) |f, k| if (!f.optional and !present.isSet(k)) return r.failMissingField(path, f.name.text);
        unreachable;
    }

    noinline fn variantEnum(r: *JsonReader, vt: *const schema_mod.Variant, j: Json, path: *const Path) Error!Decoded {
        if (j != .string) return r.mismatch(path, "a string (a tag)", j);
        if (!v.isTag(j.string)) return r.fail(.@"invalid-tag", path, "{f} is not a tag", .{errors.quoted(j.string)});
        if (vt.shape.find(j.string) == null) return r.fail(.@"unknown-tag", path, "{f} is not a tag of this closed variant", .{errors.quoted(j.string)});
        return .{ .variant = .{ .tag = j.string } };
    }

    fn variant(r: *JsonReader, vt: *const schema_mod.Variant, j: Json, path: *const Path) Error!Decoded {
        if (vt.shape.is_enum) return r.variantEnum(vt, j, path);
        if (j != .object) return r.mismatch(path, "an object with \"_tag\"", j);
        const tag_json = j.get("_tag") orelse return r.fail(.@"missing-member", path, "missing member \"_tag\"", .{});
        if (tag_json != .string or !v.isTag(tag_json.string)) return r.fail(.@"invalid-tag", path, "\"_tag\" is not a tag", .{});
        const tag = tag_json.string;
        const k = vt.shape.find(tag) orelse {
            if (vt.shape.closed) return r.failUnknownTag(vt, path, tag);
            return r.unknown(j, tag, path);
        };
        const types = vt.payloads[k].args;
        switch (vt.shape.cases[k].form) {
            .none => {
                for (j.object) |m| if (!std.mem.eql(u8, m.name, "_tag")) {
                    const p = path.key(m.name);
                    return r.fail(.@"unexpected-member", &p, "the tag takes no payload", .{});
                };
                return .{ .variant = .{ .tag = tag } };
            },
            .record => {
                const rec = types[0].structure().kind.record;
                if (rec.shape.json_names) {
                    return r.fail(.@"no-json-form", path, "{f} has a field named _tag or _args: it has no schema-based JSON form", .{errors.quoted(tag)});
                }
                const entries = try r.recordFields(rec, j.object, path, "_tag");
                const args = try r.arena.alloc(Decoded, 1);
                args[0] = .{ .record = entries };
                return .{ .variant = .{ .tag = tag, .args = args } };
            },
            .positional => {
                const name = if (types.len == 1) "value" else "values";
                const payload = j.get(name) orelse return r.fail(.@"missing-member", path, "missing member \"{s}\"", .{name});
                for (j.object) |m| if (!std.mem.eql(u8, m.name, "_tag") and !std.mem.eql(u8, m.name, name)) {
                    const p = path.key(m.name);
                    return r.fail(.@"unexpected-member", &p, "unexpected member beside \"_tag\" and \"{s}\"", .{name});
                };
                const args = try r.arena.alloc(Decoded, types.len);
                const pp = path.key(name);
                if (types.len == 1) {
                    args[0] = try r.read(types[0], payload, &pp);
                } else {
                    if (payload != .array or payload.array.len != types.len) return r.failPayload(vt, path, tag, types.len);
                    for (payload.array, 0..) |x, i| {
                        const p = pp.index(i);
                        args[i] = try r.read(types[i], x, &p);
                    }
                }
                return .{ .variant = .{ .tag = tag, .args = args } };
            },
        }
    }

    /// A tag an open variant doesn't list (§16.3): bare, with `_args`, or
    /// with other members read as a record payload by the import.
    noinline fn unknown(r: *JsonReader, j: Json, tag: []const u8, path: *const Path) Error!Decoded {
        const members = j.object;
        if (members.len == 1) return .{ .unknown = .{ .tag = tag } };
        if (members.len == 2) if (j.get("_args")) |a| {
            const p = path.key("_args");
            if (a != .array or a.array.len == 0) return r.fail(.@"haus-json-form", &p, "\"_args\" is not a non-empty array", .{});
            const out = try r.arena.alloc(Value, a.array.len);
            for (a.array, 0..) |x, i| {
                const q = p.index(i);
                out[i] = try hausValue(r.arena, x, &q, r.options);
            }
            return .{ .unknown = .{ .tag = tag, .args = out } };
        };
        const fields = try r.arena.alloc(v.Field, members.len - 1);
        var i: usize = 0;
        for (members) |m| {
            if (std.mem.eql(u8, m.name, "_tag")) continue;
            fields[i] = .{ .key = m.name, .value = try importValue(r.arena, m.value) };
            i += 1;
        }
        const args = try r.arena.alloc(Value, 1);
        args[0] = .{ .record = fields };
        return .{ .unknown = .{ .tag = tag, .args = args } };
    }
};

/// A JSON number literal (RFC 8259), as `Decimal` strings hold.
fn isJsonNumber(s: []const u8) bool {
    var i: usize = 0;
    if (i < s.len and s[i] == '-') i += 1;
    if (i >= s.len or !std.ascii.isDigit(s[i])) return false;
    if (s[i] == '0') {
        i += 1;
    } else while (i < s.len and std.ascii.isDigit(s[i])) i += 1;
    if (i < s.len and s[i] == '.') {
        i += 1;
        const f = i;
        while (i < s.len and std.ascii.isDigit(s[i])) i += 1;
        if (i == f) return false;
    }
    if (i < s.len and (s[i] == 'e' or s[i] == 'E')) {
        i += 1;
        if (i < s.len and (s[i] == '+' or s[i] == '-')) i += 1;
        const f = i;
        while (i < s.len and std.ascii.isDigit(s[i])) i += 1;
        if (i == f) return false;
    }
    return i == s.len;
}

/// Canonical base64 with padding (RFC 4648 §4): no whitespace, no URL
/// alphabet, zero pad bits.
fn decodeBase64(arena: Allocator, s: []const u8) ?[]const u8 {
    const dec = std.base64.standard.Decoder;
    const n = dec.calcSizeForSlice(s) catch return null;
    const out = arena.alloc(u8, n) catch return null;
    dec.decode(out, s) catch return null;
    // Canonical: encoding gives the same text back (zero pad bits).
    var check_buf: std.ArrayList(u8) = .empty;
    appendBase64(arena, &check_buf, out) catch return null;
    if (!std.mem.eql(u8, check_buf.items, s)) return null;
    return out;
}

/// Reads schema-based JSON with `def` (§16.3): the decoded value, as
/// decoding the haus value would give it.
pub fn fromJson(arena: Allocator, gpa: Allocator, def: *const Def, text: []const u8, options: ReadOptions) Error!Decoded {
    try checkLimits(options.limits, options.diagnostic);
    const j = try readJson(arena, gpa, text, .{ .strict_controls = false, .max_depth = 4 * options.limits.max_depth + 1 }, options);
    var r: JsonReader = .{ .arena = arena, .diag = options.diagnostic, .options = options };
    const d = try r.read(if (def.stream) def.body else &def.node, j, &Path.root);
    if (r.steps > 1024 + 289 * @as(u64, text.len)) return r.fail(.@"step-budget", &Path.root, "decoding took more steps than the input allows", .{});
    // The limits apply to the value the result encodes to (§16 "Limits").
    try checkDepth(try decode_mod.toValueRevealed(arena, d, options.diagnostic), options.limits, options.diagnostic);
    return d;
}

test "a package's rules are checked reading and writing schema-based JSON" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const text_of_schema = try std.mem.concat(a, u8, &.{ @import("official.zig").money.schema, "\ntype T = { m: Money, c: Currency }" });
    const s = try schema_mod.load(a, text_of_schema, .{ .module = "@haus-fmt/money@1" });
    var d: Diagnostic = .{};
    const t = s.get("T").?;
    const ok = try decode_mod.decodeText(a, a, t, "{ m: Money(1.5, EUR), c: CHF }", .{ .diagnostic = &d });
    const text = try toJson(a, t, ok, .{ .diagnostic = &d });
    _ = try fromJson(a, a, t, text, .{ .diagnostic = &d });
    try std.testing.expectError(error.Haus, fromJson(a, a, t, try std.mem.replaceOwned(u8, a, text, "CHF", "Chf"), .{ .diagnostic = &d }));
    try std.testing.expectEqual(Code.@"rule-rejected", d.code);
    try std.testing.expectEqualStrings("$.c", d.path());
    try std.testing.expectEqualStrings("@haus-fmt/money@1#Currency", d.typeId());
    try std.testing.expectError(error.Haus, fromJson(a, a, s.get("Currency").?, "{\"_tag\": \"Chf\"}", .{ .diagnostic = &d }));
    try std.testing.expectEqual(Code.@"rule-rejected", d.code);
    const bad: Decoded = .{ .record = &.{ .{ .key = "m", .value = ok.get("m").? }, .{ .key = "c", .value = .{ .unknown = .{ .tag = "Chf" } } } } };
    try std.testing.expectError(error.Haus, toJson(a, t, bad, .{ .diagnostic = &d }));
    try std.testing.expectEqual(Code.@"cannot-encode", d.code);
}

test "std/uuid#Uuid schema-based JSON is a bare string directly, through aliases and generics" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const s = try schema_mod.load(a,
        \\import std/uuid (Uuid)
        \\type Id = Uuid
        \\type Box a = { item: a }
        \\type UuidBox = Box Uuid
        \\type Opt2 a = Maybe a
        \\type OptUuid = Opt2 Uuid
        \\type SecretId = Secret Uuid
        \\type UserUuid = closed < Uuid String >
    , .{});
    const id_str = "0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57";
    const id_json = "\"" ++ id_str ++ "\"";
    var d: Diagnostic = .{};

    // Direct std/uuid#Uuid definition itself
    const uuid_def = s.lookup("Uuid").?.def;
    const direct = try fromJson(a, a, uuid_def, id_json, .{ .diagnostic = &d });
    try std.testing.expectEqualStrings(id_json, try toJson(a, uuid_def, direct, .{ .diagnostic = &d }));
    try std.testing.expectError(error.Haus, fromJson(a, a, uuid_def, "\"not-a-uuid\"", .{ .diagnostic = &d }));
    try std.testing.expectEqual(Code.@"rule-rejected", d.code);
    try std.testing.expectEqualStrings("std/uuid#Uuid", d.typeId());
    try std.testing.expectEqualStrings("$", d.path());

    // Through generic parameter (record and Maybe)
    const box = s.get("UuidBox").?;
    const boxed = try fromJson(a, a, box, "{\"item\":" ++ id_json ++ "}", .{ .diagnostic = &d });
    try std.testing.expectEqualStrings("{\"item\":" ++ id_json ++ "}", try toJson(a, box, boxed, .{ .diagnostic = &d }));
    try std.testing.expectError(error.Haus, fromJson(a, a, box, "{\"item\":\"not-a-uuid\"}", .{ .diagnostic = &d }));
    try std.testing.expectEqual(Code.@"rule-rejected", d.code);
    try std.testing.expectEqualStrings("std/uuid#Uuid", d.typeId());
    try std.testing.expectEqualStrings("$.item", d.path());

    const opt = s.get("OptUuid").?;
    try std.testing.expectError(error.Haus, fromJson(a, a, opt, "\"not-a-uuid\"", .{ .diagnostic = &d }));
    try std.testing.expectEqual(Code.@"rule-rejected", d.code);
    try std.testing.expectEqualStrings("std/uuid#Uuid", d.typeId());

    // Secret Uuid masks rule-rejected as invalid-secret
    const sec = s.get("SecretId").?;
    try std.testing.expectError(error.Haus, fromJson(a, a, sec, "\"not-a-uuid\"", .{ .diagnostic = &d }));
    try std.testing.expectEqual(Code.@"invalid-secret", d.code);
    try std.testing.expectEqualStrings("", d.typeId());

    // User's own closed < Uuid String > stays a variant
    const user = s.get("UserUuid").?;
    const uv = try fromJson(a, a, user, "{\"_tag\":\"Uuid\",\"value\":\"not-a-uuid\"}", .{ .diagnostic = &d });
    try std.testing.expectEqualStrings("{\"_tag\":\"Uuid\",\"value\":\"not-a-uuid\"}", try toJson(a, user, uv, .{ .diagnostic = &d }));
}

test "JSON Lines: a line's characters are counted before an invalid byte, without a byte order mark" {
    const t = std.testing;
    var arena_state = std.heap.ArenaAllocator.init(t.allocator);
    defer arena_state.deinit();
    const line = "{\"_haus\":1,\"_value\":[]}"; // 23 characters
    const mark = "\xEF\xBB\xBF";
    var diag: Diagnostic = .{};
    const options: ReadOptions = .{ .limits = .{ .max_text_length = line.len }, .diagnostic = &diag };
    try t.expectEqual(0, (try fromHausJsonLines(arena_state.allocator(), t.allocator, mark, options)).len);
    try t.expectEqual(1, (try fromHausJsonLines(arena_state.allocator(), t.allocator, mark ++ line ++ "\r\n", options)).len);
    for ([_]struct { []const u8, Code, u64 }{
        .{ line ++ "\xFF\n", .@"invalid-utf8", 0 }, // without a place, as in every text
        .{ line ++ " \xFF\n", .@"text-too-long", 1 },
        // Before that byte, a carriage return is no line end.
        .{ line ++ "\r\xFF\n", .@"text-too-long", 1 },
        .{ mark ++ line ++ "\xFF\n", .@"invalid-utf8", 0 },
        .{ mark ++ line ++ " \xFF\n", .@"text-too-long", 2 },
        .{ mark ++ "[1,,2]\n", .@"json-syntax", 5 },
        .{ mark ++ "\n", .@"json-syntax", 2 },
    }) |c| {
        diag = .{};
        try t.expectError(error.Haus, fromHausJsonLines(arena_state.allocator(), t.allocator, c[0], options));
        try t.expectEqual(c[1], diag.code);
        try t.expectEqual(@min(c[2], 1), diag.line);
        try t.expectEqual(c[2], diag.column);
    }
}

test "base64 is canonical" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    try std.testing.expectEqualSlices(u8, &.{ 0x0b, 0x34 }, decodeBase64(a, "CzQ=").?);
    try std.testing.expect(decodeBase64(a, "CzR=") == null);
    try std.testing.expect(decodeBase64(a, "CzQ") == null);
    try std.testing.expect(decodeBase64(a, "Cz Q=") == null);
    try std.testing.expect(decodeBase64(a, "-_8=") == null);
}

test "JSON is read with three of I-JSON's restrictions only (spec §16)" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // Noncharacters are characters: raw and escaped.
    const raw = try importJson(a, a, "[\"\u{FDD0}\", \"\\uFDD0\", \"\\uDBFF\\uDFFF\"]", .{});
    try std.testing.expectEqualStrings("\u{FDD0}", raw.array[0].string);
    try std.testing.expectEqualStrings("\u{FDD0}", raw.array[1].string);
    try std.testing.expectEqualStrings("\u{10FFFF}", raw.array[2].string);
    // Numbers of any size and precision, within the limits of §7.
    const big = try importJson(a, a, "[123456789012345678901234567890.123456789012345678901234567890, 1e400]", .{});
    try std.testing.expectEqualStrings("123456789012345678901234567890.123456789012345678901234567890", big.array[0].number);
    try std.testing.expectEqualStrings("1e400", big.array[1].number);
    const hj = try fromHausJson(a, a, "{\"_haus\": 1, \"_value\": \"\u{FFFE}\"}", .{});
    try std.testing.expectEqualStrings("\u{FFFE}", hj.string);
}

test "a \\u escape is exactly four hex digits (spec §16, Z52)" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const ok = try importJson(a, a, "[\"\\u0041\", \"\\u00e9\", \"\\uABCD\", \"\\u0000\"]", .{});
    try std.testing.expectEqualStrings("A", ok.array[0].string);
    try std.testing.expectEqualStrings("\u{E9}", ok.array[1].string);
    try std.testing.expectEqualStrings("\u{ABCD}", ok.array[2].string);
    try std.testing.expectEqualStrings("\x00", ok.array[3].string);
    // A sign, a separator, a prefix, too few digits, a non-hex digit, and
    // the same in the low half of a pair.
    const bad = [_][]const u8{
        "\"\\u-000\"", "\"\\u+000\"",        "\"\\u-0\"",          "\"\\u0_00\"", "\"\\u_000\"",
        "\"\\u0x41\"", "\"\\u004\"",         "\"\\u00G1\"",        "\"\\u{41}\"", "\"\\u 041\"",
        "\"\\u004",    "\"\\uD800\\u-C00\"", "\"\\uD800\\uDC_0\"",
    };
    for (bad) |text| {
        var d: Diagnostic = .{};
        try std.testing.expectError(error.Haus, importJson(a, a, text, .{ .diagnostic = &d }));
        try std.testing.expectEqual(Code.@"invalid-unicode-escape", d.code);
    }
}
