//! The three layouts of spec §11: pretty, compact and minimised. Values are
//! first turned into a layout tree (`Node`), either from values alone
//! (`stringify`, `stringifyAll`: normalized spellings, no comments) or from
//! a document's source (`format.zig`: spellings as written, comments in
//! pretty); the tree is then written in a layout.

const std = @import("std");
const Allocator = std.mem.Allocator;
const v = @import("value.zig");
const Value = v.Value;
const errors = @import("errors.zig");
const Error = errors.Error;
const canon = @import("canonical.zig");
const WriteOptions = canon.WriteOptions;
const checkLimits = @import("root.zig").checkLimits;

pub const Layout = enum { pretty, compact, minimised };

pub const FormatOptions = struct {
    layout: Layout = .pretty,
    /// Spaces per level (pretty only), at most 16. 0 indents nothing (spec
    /// §11).
    indent: u32 = 2,
    /// The line width a positional payload or scalar array must fit in to stay
    /// on one line (pretty only), counted in code points. 0 fits nothing.
    width: u32 = 80,
    /// Keep the comments of a formatted document (pretty). False drops
    /// them, which the user has to ask for (spec §11, "Comments and layouts").
    comments: bool = true,
    /// The file is a stream (spec §11, "Streams"): every top-level item is
    /// followed by a comma, a single one too, in every layout. A file of no
    /// items is written as without it. Used by `format` and `stringifyAll`;
    /// `stringify` writes one value, never a file, and ignores it.
    stream: bool = false,
    /// Limits and the diagnostic, for values built in code.
    write: WriteOptions = .{},
};

// ── the layout tree ──────────────────────────────────────────

/// A comment (its text, CR LF as LF) or a blank line, above an entry or at
/// the end of a container.
pub const Item = union(enum) {
    comment: []const u8,
    blank,
};

pub const Entry = struct {
    /// A record field's key (the key itself, not its spelling).
    key: ?[]const u8 = null,
    value: *const Node,
    leading: []const Item = &.{},
    /// Comments after the entry's comma, on its line.
    trailing: []const []const u8 = &.{},
};

pub const Container = struct {
    entries: []const Entry = &.{},
    /// Comments at the end, before the closing bracket.
    dangling: []const Item = &.{},

    /// Whether a comment is attached here (blank lines don't count: a
    /// payload written on one line drops them).
    pub fn hasComments(c: Container) bool {
        if (anyComment(c.dangling)) return true;
        for (c.entries) |e| if (anyComment(e.leading) or e.trailing.len > 0) return true;
        return false;
    }

    fn anyComment(items: []const Item) bool {
        for (items) |item| if (item == .comment) return true;
        return false;
    }
};

pub const Kind = union(enum) {
    /// A number or byte string, as it is written.
    atom: []const u8,
    /// `spelling`: the source text of a `"…"` string, kept where the layout
    /// writes the string in the same form.
    string: struct { value: []const u8, spelling: ?[]const u8 = null },
    array: Container,
    record: Container,
    tag: []const u8,
    /// `Tag { … }` (also for `Tag({ … })`).
    record_payload: struct { tag: []const u8, body: Container },
    /// `Tag(a, b)`.
    positional: struct { tag: []const u8, args: Container },
};

pub const Node = struct {
    kind: Kind,
    /// The width in code points of the value written on one line, when it
    /// can be (no comment, block string, non-empty record, or non-scalar
    /// array); null otherwise (spec §11).
    flat: ?usize,
    /// The width in code points of the value as a scalar (allowed as an
    /// element of an inline scalar array), with no comments; null otherwise
    /// (spec §11).
    scalar: ?usize,
};

fn cps(s: []const u8) usize {
    return v.countCodePoints(s);
}

/// Whether a raw string spelling needs rewriting for U+2028/U+2029 (raw in
/// the source, escaped in every layout).
fn spellingWidth(s: []const u8) usize {
    var n = cps(s);
    var i: usize = 0;
    while (i + 2 < s.len) : (i += 1) {
        if (s[i] == 0xE2 and s[i + 1] == 0x80 and (s[i + 2] == 0xA8 or s[i + 2] == 0xA9)) n += "\\u{2028}".len - 1;
    }
    return n;
}

pub fn makeNode(arena: Allocator, kind: Kind) Allocator.Error!*Node {
    const n = try arena.create(Node);
    const s = scalarWidth(kind);
    n.* = .{ .kind = kind, .scalar = s, .flat = s orelse flatWidth(kind) };
    return n;
}

fn scalarWidth(kind: Kind) ?usize {
    return switch (kind) {
        .atom => |a| cps(a),
        .string => |s| if (std.mem.indexOfScalar(u8, s.value, '\n') != null) null else if (s.spelling) |sp| spellingWidth(sp) else canon.quotedLength(s.value),
        .array, .record, .record_payload => null,
        .tag => |t| t.len,
        .positional => |p| blk: {
            if (p.args.hasComments()) break :blk null;
            var w: usize = p.tag.len + 2 + 2 * (p.args.entries.len - 1);
            for (p.args.entries) |e| w += e.value.scalar orelse break :blk null;
            break :blk w;
        },
    };
}

/// Only called when `scalarWidth(kind)` is null.
fn flatWidth(kind: Kind) ?usize {
    return switch (kind) {
        .atom, .string, .tag => null,
        .record => |c| if (c.entries.len == 0 and c.dangling.len == 0) 2 else null,
        .array => |c| blk: {
            if (c.hasComments()) break :blk null;
            if (c.entries.len == 0) break :blk 2;
            var w: usize = 2 + 2 * (c.entries.len - 1);
            for (c.entries) |e| w += e.value.scalar orelse break :blk null;
            break :blk w;
        },
        .record_payload => |r| if (r.body.entries.len == 0 and r.body.dangling.len == 0) r.tag.len + 3 else null,
        .positional => |p| blk: {
            if (p.args.hasComments()) break :blk null;
            var w: usize = p.tag.len + 2 + 2 * (p.args.entries.len - 1);
            for (p.args.entries) |e| w += e.value.flat orelse break :blk null;
            break :blk w;
        },
    };
}

// ── from values ──────────────────────────────────────────────

const FromValues = struct {
    arena: Allocator,
    gpa: Allocator,
    checker: canon.Checker,

    fn node(b: *FromValues, val: Value, depth: u32) Error!*Node {
        _ = try b.checker.visit(val, depth);
        const inner = canon.Checker.childDepth(val, depth);
        const kind: Kind = switch (val) {
            .number => |n| .{ .atom = n },
            .string => |s| .{ .string = .{ .value = s } },
            .bytes => |bytes| blk: {
                var out: std.ArrayList(u8) = .empty;
                try out.appendSlice(b.arena, "x\"");
                try canon.appendHex(b.arena, &out, bytes);
                try out.append(b.arena, '"');
                break :blk .{ .atom = out.items };
            },
            .array => |items| .{ .array = .{ .entries = try b.entries(items, inner) } },
            .record => |fields| .{ .record = try b.record(fields, inner) },
            .variant => |x| blk: {
                if (x.args.len == 0) break :blk .{ .tag = x.tag };
                if (x.args.len == 1 and x.args[0] == .record) {
                    break :blk .{ .record_payload = .{ .tag = x.tag, .body = try b.record(x.args[0].record, inner) } };
                }
                break :blk .{ .positional = .{ .tag = x.tag, .args = .{ .entries = try b.entries(x.args, inner) } } };
            },
        };
        return makeNode(b.arena, kind);
    }

    fn entries(b: *FromValues, items: []const Value, depth: u32) Error![]const Entry {
        const out = try b.arena.alloc(Entry, items.len);
        for (items, 0..) |item, i| out[i] = .{ .value = try b.node(item, depth) };
        return out;
    }

    fn record(b: *FromValues, fields: []const v.Field, depth: u32) Error!Container {
        // The keys themselves are checked with their record, in `visit`.
        try canon.checkUniqueKeys(b.gpa, fields, b.checker.options.diagnostic);
        const out = try b.arena.alloc(Entry, fields.len);
        for (fields, 0..) |f, i| out[i] = .{ .key = f.key, .value = try b.node(f.value, depth) };
        return .{ .entries = out };
    }
};

// ── compact and minimised, straight from values ──────────────

/// The compact and minimised layouts of a value, written as it is walked:
/// they need no layout tree (no widths, no comments). The checks are those
/// of `FromValues`, in its order (the value, then a record's keys, then
/// what is inside), so a value with a mistake fails the same way.
const Flat = struct {
    gpa: Allocator,
    out: *std.ArrayList(u8),
    checker: canon.Checker,
    minimised: bool,
    sink: ?*std.Io.Writer = null,

    /// Punctuation: a byte or two, appended without a call to copy them.
    inline fn lit(f: *Flat, comptime s: []const u8) Allocator.Error!void {
        try f.out.ensureUnusedCapacity(f.gpa, s.len);
        inline for (s) |c| f.out.appendAssumeCapacity(c);
    }

    /// Punctuation of the layout: `minimised` or `compact`.
    inline fn punct(f: *Flat, comptime minimised: []const u8, comptime compact: []const u8) Allocator.Error!void {
        if (f.minimised) try f.lit(minimised) else try f.lit(compact);
    }

    fn value(f: *Flat, val: Value, depth: u32) canon.SinkError!void {
        try canon.passOn(f.out, f.sink);
        const plain = try f.checker.visit(val, depth);
        const inner = canon.Checker.childDepth(val, depth);
        switch (val) {
            .number => |n| try canon.appendShort(f.gpa, f.out, n),
            .string => |s| try if (plain) canon.appendPlain(f.gpa, f.out, s) else canon.appendQuoted(f.gpa, f.out, s),
            .bytes => |bytes| {
                try f.lit("x\"");
                try canon.appendHex(f.gpa, f.out, bytes);
                try f.lit("\"");
            },
            .array => |items| {
                try f.lit("[");
                try f.values(items, inner);
                try f.lit("]");
            },
            .record => |fields| try f.record(fields, inner, plain),
            .variant => |x| {
                if (x.args.len == 0) return canon.appendShort(f.gpa, f.out, x.tag);
                if (x.args.len == 1 and x.args[0] == .record) {
                    try canon.appendShort(f.gpa, f.out, x.tag);
                    try f.punct("", " ");
                    return f.record(x.args[0].record, inner, plain);
                }
                try canon.appendShort(f.gpa, f.out, x.tag);
                try f.lit("(");
                try f.values(x.args, inner);
                try f.lit(")");
            },
        }
    }

    fn values(f: *Flat, items: []const Value, depth: u32) canon.SinkError!void {
        for (items, 0..) |item, i| {
            if (i > 0) try f.punct(",", ", ");
            try f.value(item, depth);
        }
    }

    /// `bare`: whether all keys are.
    fn record(f: *Flat, fields: []const v.Field, depth: u32, bare: bool) canon.SinkError!void {
        try canon.checkUniqueKeys(f.gpa, fields, f.checker.options.diagnostic);
        if (fields.len == 0) return f.lit("{}");
        try f.punct("{", "{ ");
        for (fields, 0..) |field, i| {
            if (i > 0) try f.punct(",", ", ");
            if (bare) try canon.appendShort(f.gpa, f.out, field.key) else try canon.appendKey(f.gpa, f.out, field.key);
            try f.punct(":", ": ");
            try f.value(field.value, depth);
        }
        try f.punct("}", " }");
    }
};

// ── writing ──────────────────────────────────────────────────

pub const Writer = struct {
    gpa: Allocator,
    out: *std.ArrayList(u8),
    indent: u32,
    width: u32,
    /// The text limit of what is written (spec §11, "Sizes"), the whole
    /// result's or, for a stream, each item's; null for none.
    max: ?u64 = null,
    diagnostic: ?*errors.Diagnostic = null,
    sink: ?*std.Io.Writer = null,
    /// The characters since the limit's start, up to `out.items[counted..]`.
    chars: u64 = 0,
    counted: usize = 0,
    /// The item of a stream, for the limit's place.
    item: ?usize = null,
    /// Set by a value that takes more than one line.
    broken: bool = false,

    const E = canon.SinkError;

    fn put(w: *Writer, s: []const u8) Allocator.Error!void {
        try w.out.appendSlice(w.gpa, s);
    }
    fn byte(w: *Writer, c: u8) Allocator.Error!void {
        try w.out.append(w.gpa, c);
    }
    fn pad(w: *Writer, level: usize) Allocator.Error!void {
        try w.out.appendNTimes(w.gpa, ' ', level * w.indent);
    }

    /// Between two lines, or two parts of one: whether the text is within
    /// its limit, before more is written; what is, goes to the sink.
    fn check(w: *Writer) E!void {
        if (w.max) |max| {
            const more = w.out.items[w.counted..];
            // Counted when it may matter, or when it leaves.
            if (w.chars + more.len > max or (w.sink != null and w.out.items.len >= 4096)) {
                w.chars += cps(more);
                w.counted = w.out.items.len;
                if (w.chars > max) return w.tooLong(max);
            }
        }
        const before = w.out.items.len;
        try canon.passOn(w.out, w.sink);
        if (w.out.items.len != before) w.counted = 0;
    }

    fn tooLong(w: *Writer, max: u64) E {
        // What the limit allows goes to the sink still.
        if (w.sink) |sink| {
            var cut = w.out.items.len;
            var over = w.chars - max;
            while (over > 0) {
                cut -= 1;
                if (w.out.items[cut] & 0xC0 != 0x80) over -= 1;
            }
            try sink.writeAll(w.out.items[0..cut]);
        }
        if (w.diagnostic) |d| {
            canon.failValue(d, .@"text-too-long", "the text written is longer than {d} characters", .{max}) catch {};
            var buf: [32]u8 = undefined;
            d.setPath(if (w.item) |i| std.fmt.bufPrint(&buf, "$[{d}]", .{i}) catch unreachable else "$");
        }
        return error.Haus;
    }

    /// The item before ends here: the limit of the next starts.
    fn nextItem(w: *Writer, i: usize) E!void {
        try w.check();
        w.item = i;
        w.chars = 0;
        w.counted = w.out.items.len;
    }

    /// The last check, and the rest to the sink.
    pub fn finish(w: *Writer) E!void {
        if (w.max) |max| {
            w.chars += cps(w.out.items[w.counted..]);
            if (w.chars > max) return w.tooLong(max);
        }
        if (w.sink) |sink| {
            try sink.writeAll(w.out.items);
            w.out.clearRetainingCapacity();
            w.counted = 0;
        }
    }

    /// A string's `"…"` form: its spelling (raw U+2028 and U+2029 escaped),
    /// or written from its value.
    fn quoted(w: *Writer, value: []const u8, spelling: ?[]const u8) Allocator.Error!void {
        const sp = spelling orelse return canon.appendQuoted(w.gpa, w.out, value);
        var i: usize = 0;
        while (i < sp.len) {
            if (i + 2 < sp.len and sp[i] == 0xE2 and sp[i + 1] == 0x80 and (sp[i + 2] == 0xA8 or sp[i + 2] == 0xA9)) {
                try w.put(if (sp[i + 2] == 0xA8) "\\u{2028}" else "\\u{2029}");
                i += 3;
            } else {
                try w.byte(sp[i]);
                i += 1;
            }
        }
    }

    fn key(w: *Writer, k: []const u8) Allocator.Error!void {
        try canon.appendKey(w.gpa, w.out, k);
    }

    // ── compact and minimised ──

    pub fn flat(w: *Writer, n: *const Node, minimised: bool) E!void {
        try w.check();
        const comma = if (minimised) "," else ", ";
        switch (n.kind) {
            .atom => |a| try w.put(a),
            .string => |s| try w.quoted(s.value, s.spelling),
            .array => |c| {
                try w.byte('[');
                for (c.entries, 0..) |e, i| {
                    if (i > 0) try w.put(comma);
                    try w.flat(e.value, minimised);
                }
                try w.byte(']');
            },
            .record => |c| try w.flatRecord(c, minimised),
            .tag => |t| try w.put(t),
            .record_payload => |r| {
                try w.put(r.tag);
                if (!minimised) try w.byte(' ');
                try w.flatRecord(r.body, minimised);
            },
            .positional => |p| {
                try w.put(p.tag);
                try w.byte('(');
                for (p.args.entries, 0..) |e, i| {
                    if (i > 0) try w.put(comma);
                    try w.flat(e.value, minimised);
                }
                try w.byte(')');
            },
        }
    }

    fn flatRecord(w: *Writer, c: Container, minimised: bool) E!void {
        if (c.entries.len == 0) return w.put("{}");
        try w.put(if (minimised) "{" else "{ ");
        for (c.entries, 0..) |e, i| {
            if (i > 0) try w.put(if (minimised) "," else ", ");
            try w.key(e.key.?);
            try w.put(if (minimised) ":" else ": ");
            try w.flat(e.value, minimised);
        }
        try w.put(if (minimised) "}" else " }");
    }

    // ── pretty ──

    fn comment(w: *Writer, text: []const u8) E!void {
        try w.put(text);
    }

    fn items(w: *Writer, list: []const Item, level: usize) E!void {
        for (list) |item| switch (item) {
            .blank => try w.byte('\n'),
            .comment => |c| {
                try w.pad(level);
                try w.comment(c);
                try w.byte('\n');
            },
        };
    }

    /// An entry on its own line(s) at `level`. For an item of a stream
    /// (`stream_item`), the comma ends it. `broken` tells whether its value
    /// took more than one line.
    pub fn entry(w: *Writer, e: Entry, level: usize, comma: bool, stream_item: ?usize) E!void {
        try w.check();
        try w.items(e.leading, level);
        try w.pad(level);
        var col = level * w.indent;
        if (e.key) |k| {
            const before = w.out.items.len;
            try w.key(k);
            col += cps(w.out.items[before..]) + 2;
            try w.put(": ");
        }
        w.broken = false;
        try w.pretty(e.value, level, col, comma);
        if (stream_item) |i| {
            // The comma belongs to no item (spec §7.2).
            try w.nextItem(i + 1);
            try w.byte(',');
            w.counted += 1;
        } else if (comma) try w.byte(',');
        for (e.trailing) |t| {
            try w.byte(' ');
            try w.comment(t);
        }
        try w.byte('\n');
    }

    fn block(w: *Writer, c: Container, level: usize, open: u8, close: u8) E!void {
        if (c.entries.len == 0 and c.dangling.len == 0) {
            try w.byte(open);
            return w.byte(close);
        }
        try w.byte(open);
        try w.byte('\n');
        for (c.entries) |e| try w.entry(e, level + 1, true, null);
        try w.items(c.dangling, level + 1);
        try w.pad(level);
        try w.byte(close);
        w.broken = true;
    }

    /// A value at `level` (its entry's), starting at column `col`, with a
    /// comma after it if `comma`.
    pub fn pretty(w: *Writer, n: *const Node, level: usize, col: usize, comma: bool) E!void {
        switch (n.kind) {
            .atom => |a| try w.put(a),
            .string => |s| {
                if (std.mem.indexOfScalar(u8, s.value, '\n') != null) return w.blockString(s.value, level + 1);
                try w.quoted(s.value, s.spelling);
            },
            .array => |c| {
                if (c.entries.len == 0 and c.dangling.len == 0) return w.put("[]");
                if (n.flat) |f| {
                    if (col + f + @intFromBool(comma) <= w.width) return w.flat(n, false);
                }
                try w.block(c, level, '[', ']');
            },
            .record => |c| try w.block(c, level, '{', '}'),
            .tag => |t| try w.put(t),
            .record_payload => |r| {
                try w.put(r.tag);
                try w.byte(' ');
                try w.block(r.body, level, '{', '}');
            },
            .positional => |p| {
                if (n.flat) |f| {
                    if (col + f + @intFromBool(comma) <= w.width) return w.flat(n, false);
                }
                try w.put(p.tag);
                try w.block(p.args, level, '(', ')');
            },
        }
    }

    /// A block string (spec §4, §11), its lines at `level`.
    fn blockString(w: *Writer, value: []const u8, level: usize) E!void {
        w.broken = true;
        try w.put("\"\"\"\n");
        var lines = std.mem.splitScalar(u8, value, '\n');
        while (lines.next()) |line| {
            try w.check();
            if (line.len > 0) {
                try w.pad(level);
                try w.blockLine(line);
            }
            try w.byte('\n');
        }
        try w.pad(level);
        try w.put("\"\"\"");
    }

    fn blockLine(w: *Writer, line: []const u8) E!void {
        var i: usize = 0;
        while (i < line.len) {
            const d = v.decode(line, i);
            const last = i + d.len == line.len;
            switch (d.cp) {
                '\\' => try w.put("\\\\"),
                '\r' => try w.put("\\r"),
                '"' => {
                    // A quote followed by two more is escaped.
                    if (i + 2 < line.len and line[i + 1] == '"' and line[i + 2] == '"') try w.put("\\\"") else try w.byte('"');
                },
                ' ' => try w.put(if (last) "\\u{20}" else " "),
                '\t' => try w.put(if (last) "\\t" else "\t"),
                else => if (canon.mustEscape(d.cp)) try canon.appendUnicodeEscape(w.gpa, w.out, d.cp) else try w.put(line[i .. i + d.len]),
            }
            i += d.len;
        }
    }

    /// A whole file (spec §6, §11): its items, and the comments at its end.
    /// With `stream`, a comma after every item, a single one too.
    pub fn file(w: *Writer, top: Container, layout: Layout, stream: bool) E!void {
        const many = top.entries.len > 1 or stream;
        if (stream) w.item = 0;
        switch (layout) {
            .compact, .minimised => for (top.entries, 0..) |e, i| {
                try w.flat(e.value, layout == .minimised);
                if (stream) {
                    try w.nextItem(i + 1);
                    try w.byte(',');
                    w.counted += 1;
                } else if (many) try w.byte(',');
                try w.byte('\n');
            },
            .pretty => {
                w.broken = false;
                for (top.entries, 0..) |e, i| {
                    if (w.broken and !(e.leading.len > 0 and e.leading[0] == .blank)) try w.byte('\n');
                    try w.entry(e, 0, many, if (stream) i else null);
                }
                try w.items(top.dangling, 0);
            },
        }
    }
};

/// The indent is at most 16 (spec §11): a larger one is a mistake of the
/// program (`error.Configuration`), found by whatever takes the options.
pub const max_indent = 16;

pub const FormatError = canon.SinkError || error{Configuration};

fn checkOptions(options: FormatOptions) FormatError!void {
    if (options.indent > max_indent) return error.Configuration;
    try checkLimits(options.write.limits, options.write.diagnostic);
}

/// The error of a writer that gives the whole text.
pub const TextError = Error || error{Configuration};

pub fn unsunk(e: FormatError) TextError {
    return switch (e) {
        error.Configuration => error.Configuration,
        else => |x| canon.unsunk(x),
    };
}

/// One value in a layout (spec §11), without a line break after it. In
/// pretty, a text longer than the text limit of `options.write.limits` is
/// refused (`text-too-long`), as no reader with that limit reads it back.
pub fn stringify(gpa: Allocator, val: Value, options: FormatOptions) TextError![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    writeOne(gpa, &out, null, val, options) catch |e| return unsunk(e);
    return out.toOwnedSlice(gpa);
}

/// `stringify` into `sink`, in pieces (spec §7.1). It stops at the limit,
/// having written at most what it allows.
pub fn stringifyTo(gpa: Allocator, sink: *std.Io.Writer, val: Value, options: FormatOptions) FormatError!void {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try writeOne(gpa, &out, sink, val, options);
}

fn writeOne(gpa: Allocator, out: *std.ArrayList(u8), sink: ?*std.Io.Writer, val: Value, options: FormatOptions) FormatError!void {
    try checkOptions(options);
    if (options.layout != .pretty) {
        var f = Flat{ .gpa = gpa, .out = out, .sink = sink, .checker = .init(options.write, true, null), .minimised = options.layout == .minimised };
        try f.value(val, 0);
        if (sink) |w| try w.writeAll(out.items);
        return;
    }
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    var b = FromValues{ .arena = arena_state.allocator(), .gpa = gpa, .checker = .pretty(options.write, null) };
    const n = try b.node(val, 0);
    var w = Writer{ .gpa = gpa, .out = out, .sink = sink, .indent = options.indent, .width = options.width, .max = options.write.limits.max_text_length, .diagnostic = options.write.diagnostic };
    try w.pretty(n, 0, 0, false);
    try w.finish();
}

/// Values as a file (spec §6, §11): one value alone, more each followed by
/// a comma (with `options.stream`, a single one too); a line break at the
/// end unless there are none. The text limit is the whole text's in pretty,
/// and with `options.stream` each item's.
pub fn stringifyAll(gpa: Allocator, values: []const Value, options: FormatOptions) TextError![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    writeMany(gpa, &out, null, values, options) catch |e| return unsunk(e);
    return out.toOwnedSlice(gpa);
}

/// `stringifyAll` into `sink`, in pieces.
pub fn stringifyAllTo(gpa: Allocator, sink: *std.Io.Writer, values: []const Value, options: FormatOptions) FormatError!void {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try writeMany(gpa, &out, sink, values, options);
}

fn writeMany(gpa: Allocator, out: *std.ArrayList(u8), sink: ?*std.Io.Writer, values: []const Value, options: FormatOptions) FormatError!void {
    try checkOptions(options);
    if (options.layout != .pretty) {
        // As `Writer.file`: each value on its line, a comma after each when
        // there are several or the file is a stream.
        for (values, 0..) |val, i| {
            // The limits apply to each value on its own (spec §7.2).
            var f = Flat{ .gpa = gpa, .out = out, .sink = sink, .checker = .init(options.write, true, i), .minimised = options.layout == .minimised };
            try f.value(val, 0);
            if (values.len > 1 or options.stream) try out.append(gpa, ',');
            try out.append(gpa, '\n');
        }
        if (sink) |w| try w.writeAll(out.items);
        return;
    }
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const entries = try arena.alloc(Entry, values.len);
    for (values, 0..) |val, i| {
        // The limits apply to each value on its own (spec §7.2).
        var b = FromValues{ .arena = arena, .gpa = gpa, .checker = .pretty(options.write, i) };
        entries[i] = .{ .value = try b.node(val, 0) };
    }
    var w = Writer{ .gpa = gpa, .out = out, .sink = sink, .indent = options.indent, .width = options.width, .max = options.write.limits.max_text_length, .diagnostic = options.write.diagnostic };
    try w.file(.{ .entries = entries }, options.layout, options.stream);
    try w.finish();
}

test "the stream option: a comma after a single value too" {
    const gpa = std.testing.allocator;
    const one = [_]Value{Value.tag("A")};
    for ([_]Layout{ .pretty, .compact, .minimised }) |layout| {
        const plain = try stringifyAll(gpa, &one, .{ .layout = layout });
        defer gpa.free(plain);
        try std.testing.expectEqualStrings("A\n", plain);
        const s = try stringifyAll(gpa, &one, .{ .layout = layout, .stream = true });
        defer gpa.free(s);
        try std.testing.expectEqualStrings("A,\n", s);
        const none = try stringifyAll(gpa, &.{}, .{ .layout = layout, .stream = true });
        defer gpa.free(none);
        try std.testing.expectEqualStrings("", none);
    }
}

test "writers check every limit" {
    const gpa = std.testing.allocator;
    const Code = errors.Code;
    var d: errors.Diagnostic = .{};
    // 8 characters for a text limit of 1 (spec §11, "Plain-data values").
    const small: v.Limits = .{ .max_text_length = 1, .max_number_length = 4, .max_exponent = 10, .max_depth = 1 };
    const opts: FormatOptions = .{ .layout = .compact, .write = .{ .limits = small, .diagnostic = &d } };
    const Case = struct { val: Value, code: Code };
    const fields = [_]v.Field{.{ .key = "abcdef", .value = .{ .number = "1" } }};
    const nested = [_]Value{.{ .array = &.{} }};
    const cases = [_]Case{
        .{ .val = .{ .number = "1e11" }, .code = .@"exponent-too-large" },
        .{ .val = .{ .number = "12345" }, .code = .@"number-too-long" },
        .{ .val = .{ .number = "1.234" }, .code = .@"number-too-long" },
        .{ .val = .{ .string = "abcdefg" }, .code = .@"text-too-long" },
        .{ .val = .{ .bytes = "abc" }, .code = .@"text-too-long" },
        .{ .val = Value.tag("Abcdefghi"), .code = .@"text-too-long" },
        .{ .val = .{ .record = &fields }, .code = .@"text-too-long" },
        .{ .val = .{ .array = &nested }, .code = .@"nesting-too-deep" },
    };
    for (cases) |c| {
        try std.testing.expectError(error.Haus, stringify(gpa, c.val, opts));
        try std.testing.expectEqual(c.code, d.code);
    }
    // The text limit, for each value of a file on its own: at `$[i]`.
    const five = [_]Value{ .{ .number = "1" }, .{ .number = "2" }, .{ .number = "3" }, .{ .number = "4" }, .{ .number = "5" } };
    const many = Value{ .variant = .{ .tag = "T", .args = &five } };
    try std.testing.expectError(error.Haus, stringifyAll(gpa, &.{ .{ .number = "1" }, many }, .{ .write = .{ .limits = .{ .max_text_length = 5 }, .diagnostic = &d } }));
    try std.testing.expectEqual(Code.@"text-too-long", d.code);
    try std.testing.expectEqualStrings("$[1]", d.path());
    try std.testing.expectError(error.Configuration, stringify(gpa, many, .{ .indent = 17 }));
}

test "a sink gets the same text in pieces, and at most the limit" {
    const gpa = std.testing.allocator;
    var state = std.heap.ArenaAllocator.init(gpa);
    defer state.deinit();
    const a = state.allocator();
    const inner = try a.alloc(Value, 300);
    for (inner, 0..) |*x, i| x.* = if (i % 3 == 0) .{ .string = "é\nb" } else .{ .array = inner[0 .. i % 3 - 1] };
    const items = [_]Value{ .{ .array = inner }, .{ .array = inner }, .{ .number = "1" } };
    for ([_]Layout{ .pretty, .compact, .minimised }) |layout| for ([_]bool{ false, true }) |stream| {
        const want = try stringifyAll(a, &items, .{ .layout = layout, .stream = stream });
        var got: std.Io.Writer.Allocating = .init(a);
        try stringifyAllTo(gpa, &got.writer, &items, .{ .layout = layout, .stream = stream });
        try std.testing.expectEqualStrings(want, got.written());
        if (layout != .pretty) continue;
        const max = 5000;
        var cut: std.Io.Writer.Allocating = .init(a);
        try std.testing.expectError(error.Haus, stringifyAllTo(gpa, &cut.writer, &items, .{ .stream = stream, .write = .{ .limits = .{ .max_text_length = max } } }));
        try std.testing.expect(std.mem.startsWith(u8, want, cut.written()));
        try std.testing.expect(v.countCodePoints(cut.written()) <= max);
    };
}

test "stringify" {
    const gpa = std.testing.allocator;
    const fields = [_]v.Field{
        .{ .key = "name", .value = .{ .string = "a\nb" } },
        .{ .key = "x-y", .value = .{ .variant = .{ .tag = "Point", .args = &.{ .{ .number = "1" }, .{ .number = "2" } } } } },
    };
    const val = Value{ .variant = .{ .tag = "P", .args = &.{.{ .record = &fields }} } };
    const pretty = try stringify(gpa, val, .{});
    defer gpa.free(pretty);
    try std.testing.expectEqualStrings("P {\n  name: \"\"\"\n    a\n    b\n    \"\"\",\n  \"x-y\": Point(1, 2),\n}", pretty);
    const compact = try stringify(gpa, val, .{ .layout = .compact });
    defer gpa.free(compact);
    try std.testing.expectEqualStrings("P { name: \"a\\nb\", \"x-y\": Point(1, 2) }", compact);
    const min = try stringify(gpa, val, .{ .layout = .minimised });
    defer gpa.free(min);
    try std.testing.expectEqualStrings("P{name:\"a\\nb\",\"x-y\":Point(1,2)}", min);
}
