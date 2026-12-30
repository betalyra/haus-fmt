//! The stream reader (spec §6, §7): reads a stream from chunks of bytes,
//! giving each value once the comma after it has arrived, with the text
//! limit of §7.2 for each value and the strict mode of §6. Whatever the
//! chunks, it gives the same values and the same first error.
//!
//! A light scanner follows the text as it arrives, only to find where the
//! items end: at the top-level commas, and early where it can't go on. It
//! knows strings, block strings, byte strings and comments, and the open
//! brackets. Each item is then parsed once by the parser, so the reader is
//! linear in the input and reports the parser's errors at their places.
//! The reader belongs to one stream and one thread (spec §9 item 12).

const std = @import("std");
const Allocator = std.mem.Allocator;
const v = @import("value.zig");
const Value = v.Value;
const Limits = v.Limits;
const errors = @import("errors.zig");
const Diagnostic = errors.Diagnostic;
const Error = errors.Error;
const Parser = @import("parser.zig").Parser;

pub const StreamOptions = struct {
    limits: Limits = .{},
    /// Require a comma after the last value (spec §6): `stream-truncated`
    /// otherwise.
    strict: bool = false,
    diagnostic: ?*Diagnostic = null,
};

const State = enum {
    normal,
    slash, // a '/' outside strings and comments
    line_comment,
    block_comment,
    block_comment_star,
    block_comment_slash,
    quote1, // one '"' at the start of a string
    quote2, // two: an empty string or the start of a block string
    string,
    string_escape,
    block_start, // after an opening `"""`, on its line
    block_start_cr, // the same, after a carriage return
    block,
    block_escape,
    bytes,
};

/// What a character does to the item it stands in.
const Event = enum {
    none,
    /// It is the comma after the item.
    comma,
    /// The scan can't go on: the item ends with it, and has an error.
    ends,
};

pub const StreamReader = struct {
    gpa: Allocator,
    options: StreamOptions,
    buf: std.ArrayList(u8) = .empty,
    /// Where the current part (after the last top-level comma) starts.
    seg_start: usize = 0,
    /// How far the bytes are checked as UTF-8 and scanned.
    scanned: usize = 0,
    /// The line and column of `buf[seg_start]`.
    line: u64 = 1,
    column: u64 = 1,
    /// No top-level comma yet: the part is at the start of the stream.
    first: bool = true,
    /// Characters (code points) of the current part, a byte order mark at
    /// the start not counted.
    chars: u64 = 0,
    /// Characters seen since the start of the stream (for the byte order mark).
    seen: u64 = 0,
    state: State = .normal,
    /// The closing brackets of the brackets open.
    open: std.ArrayList(u8) = .empty,
    comment_depth: usize = 0,
    quotes: u2 = 0,
    /// The previous character outside strings and comments was an `x` that
    /// starts a word (so `"` opens a byte string).
    x_word: bool = false,
    ident: bool = false,
    failed: bool = false,
    /// It failed because memory ran out.
    no_memory: bool = false,
    /// An error held back until the values before it are read, with its
    /// diagnostic (on the heap: a reader stays small, as the frames of its
    /// callers do, spec §7.3).
    deferred: ?*Diagnostic = null,

    pub fn init(gpa: Allocator, options: StreamOptions) Error!StreamReader {
        try @import("root.zig").checkLimits(options.limits, options.diagnostic);
        return .{ .gpa = gpa, .options = options };
    }

    pub fn deinit(r: *StreamReader) void {
        r.buf.deinit(r.gpa);
        r.open.deinit(r.gpa);
        if (r.deferred) |saved| {
            if (saved.long_path) |p| r.gpa.free(p);
            r.gpa.destroy(saved);
        }
    }

    fn fail(r: *StreamReader, code: errors.Code, at: usize, comptime fmt: []const u8, args: anytype) Error {
        r.failed = true;
        if (r.options.diagnostic) |d| {
            d.set(code, fmt, args);
            if (code == .@"invalid-utf8") {
                d.line = 0;
                d.column = 0;
                d.offset = 0;
            } else {
                const p = r.parserFor(r.gpa, r.buf.items.len);
                const pos = p.position(at - r.seg_start);
                d.line = pos.line;
                d.column = pos.column;
                d.offset = at;
            }
        }
        return error.Haus;
    }

    fn parserFor(r: *StreamReader, arena: Allocator, until: usize) Parser {
        var p = Parser.init(arena, r.gpa, r.buf.items[r.seg_start..until], r.options.limits, r.options.diagnostic);
        p.base_line = r.line;
        p.base_column = r.column;
        return p;
    }

    /// Reads the next chunk; returns the values it completed, allocated
    /// with `arena`. An error after some values comes from the next call
    /// (`push` or `end`), its diagnostic as it was found.
    pub fn push(r: *StreamReader, arena: Allocator, chunk: []const u8) Error![]const Value {
        if (r.failed) return r.failedAgain();
        return r.pushAll(arena, chunk) catch |e| {
            // Part of the chunk may be read already: the reader can't go on.
            if (e == error.OutOfMemory) r.stop();
            return e;
        };
    }

    fn pushAll(r: *StreamReader, arena: Allocator, chunk: []const u8) Error![]const Value {
        var out: std.ArrayList(Value) = .empty;
        r.pushInto(arena, chunk, &out) catch |e| {
            if (e == error.Haus and out.items.len > 0) {
                // The values before the error first; the error next time.
                try r.failLater(true);
                return out.toOwnedSlice(arena);
            }
            out.deinit(arena);
            return e;
        };
        return out.toOwnedSlice(arena);
    }

    /// Ends the reader with the error in the diagnostic, which the next
    /// call gives again when `held` (values come first).
    pub fn failLater(r: *StreamReader, held: bool) Allocator.Error!void {
        r.failed = true;
        const d = r.options.diagnostic orelse return;
        if (!held) return;
        const saved = r.deferred orelse try r.gpa.create(Diagnostic);
        saved.* = d.*;
        r.deferred = saved;
        // It outlives the memory of this call: until the reader is freed.
        if (d.long_path) |p| saved.long_path = try r.gpa.dupe(u8, p);
    }

    /// Ends the reader for lack of memory: every call from now on says so.
    pub fn stop(r: *StreamReader) void {
        r.failed = true;
        r.no_memory = true;
    }

    /// The error of a reader that failed: a held-back one with its diagnostic.
    fn failedAgain(r: *StreamReader) Error {
        if (r.no_memory) return error.OutOfMemory;
        if (r.deferred) |saved| if (r.options.diagnostic) |d| {
            d.* = saved.*;
        };
        return error.Haus;
    }

    fn pushInto(r: *StreamReader, arena: Allocator, chunk: []const u8, out: *std.ArrayList(Value)) Error!void {
        // Drop the parts already read.
        if (r.seg_start > 0) {
            const rest = r.buf.items.len - r.seg_start;
            std.mem.copyForwards(u8, r.buf.items[0..rest], r.buf.items[r.seg_start..]);
            r.buf.shrinkRetainingCapacity(rest);
            r.scanned -= r.seg_start;
            r.seg_start = 0;
        }
        try r.buf.appendSlice(r.gpa, chunk);
        while (r.scanned < r.buf.items.len) {
            const at = r.scanned;
            // Whatever follows such a carriage return, a line feed aside,
            // the item ended there: also a byte that isn't UTF-8.
            if (r.state == .block_start_cr and r.buf.items[at] != '\n') return r.itemEnds(arena, at);
            const len = std.unicode.utf8ByteSequenceLength(r.buf.items[at]) catch return r.fail(.@"invalid-utf8", at, "invalid UTF-8", .{});
            if (at + len > r.buf.items.len) {
                // An incomplete sequence: wait for the rest, unless it is already wrong.
                if (!prefixValid(r.buf.items[at..])) return r.fail(.@"invalid-utf8", at, "invalid UTF-8", .{});
                break;
            }
            const cp = std.unicode.utf8Decode(r.buf.items[at .. at + len]) catch return r.fail(.@"invalid-utf8", at, "invalid UTF-8", .{});
            r.scanned += len;
            if (r.seen == 0 and r.first and cp == 0xFEFF) {
                r.seen += 1;
                continue;
            }
            r.seen += 1;
            // A stream of a later version (spec §6, §10): nothing after its
            // `#haus` is looked at.
            if (cp == 's' and r.first and r.seen <= 6 and r.startsLaterVersion()) return r.itemEnds(arena, r.scanned);
            switch (try r.scan(cp)) {
                .none => {},
                .comma => {
                    // The part before it holds one value.
                    if (try r.part(arena, at, true)) |val| try out.append(arena, val);
                    r.advance(at + 1);
                    continue;
                },
                .ends => return r.itemEnds(arena, at + len),
            }
            r.chars += 1;
            // A carriage return after the quotes that open a block string counts
            // once its line feed is there: without one, the item ends before it.
            if (r.chars > r.options.limits.max_text_length and r.state != .block_start_cr) {
                // At the start of the value's text: after the previous
                // top-level comma, or the start of the stream after a byte
                // order mark (spec §8).
                var start = r.seg_start;
                if (r.first and std.mem.startsWith(u8, r.buf.items[start..], "\u{FEFF}")) start += 3;
                return r.fail(.@"text-too-long", start, "a value of the stream longer than {d} characters", .{r.options.limits.max_text_length});
            }
        }
    }

    /// Whether the stream so far is `#haus`, after a byte order mark or not.
    fn startsLaterVersion(r: *const StreamReader) bool {
        const text = r.buf.items[0..r.scanned];
        return std.mem.eql(u8, text, "#haus") or std.mem.eql(u8, text, "\u{FEFF}#haus");
    }

    /// The error of an item that ends early, before `end_at`.
    fn itemEnds(r: *StreamReader, arena: Allocator, end_at: usize) Error {
        _ = try r.part(arena, end_at, false);
        // The parser finds an error in every such item.
        return r.fail(.@"unexpected-closer", end_at - 1, "the item ends here", .{});
    }

    /// Ends the stream: returns the last value, if there is one after the
    /// last comma.
    pub fn end(r: *StreamReader, arena: Allocator) Error!?Value {
        if (r.failed) return r.failedAgain();
        if (r.scanned < r.buf.items.len) return r.fail(.@"invalid-utf8", r.scanned, "invalid UTF-8: the stream ends inside a character", .{});
        const last = try r.part(arena, r.buf.items.len, false);
        if (last != null and r.options.strict) {
            return r.fail(.@"stream-truncated", r.buf.items.len, "the stream ends without a comma after its last value: it may be cut off", .{});
        }
        r.failed = true; // nothing more to read
        return last;
    }

    /// Parses the current part, up to `end`.
    fn part(r: *StreamReader, arena: Allocator, end_at: usize, comma_after: bool) Error!?Value {
        return r.parsePart(arena, end_at, comma_after) catch |e| {
            if (e == error.OutOfMemory) r.stop() else r.failed = true;
            return e;
        };
    }

    fn parsePart(r: *StreamReader, arena: Allocator, end_at: usize, comma_after: bool) Error!?Value {
        var p = r.parserFor(arena, end_at);
        defer p.deinit();
        // The value outlives the buffer.
        p.text = try arena.dupe(u8, p.text);
        return p.parseSegment(r.first, comma_after);
    }

    /// Starts the next part at `next` (after a comma).
    fn advance(r: *StreamReader, next: usize) void {
        for (r.buf.items[r.seg_start..next]) |c| {
            if (c == '\n') {
                r.line += 1;
                r.column = 1;
            } else if ((c & 0xC0) != 0x80) {
                r.column += 1;
            }
        }
        r.seg_start = next;
        r.first = false;
        r.chars = 0;
    }

    /// Follows one character.
    fn scan(r: *StreamReader, cp: u21) Allocator.Error!Event {
        switch (r.state) {
            .normal => return r.normal(cp),
            .slash => {
                if (cp == '/') {
                    r.state = .line_comment;
                } else if (cp == '*') {
                    r.state = .block_comment;
                    r.comment_depth = 1;
                } else {
                    r.state = .normal;
                    return r.normal(cp);
                }
            },
            .line_comment => if (cp == '\n') {
                r.state = .normal;
            },
            .block_comment => {
                if (cp == '*') r.state = .block_comment_star else if (cp == '/') r.state = .block_comment_slash;
            },
            .block_comment_star => {
                if (cp == '/') {
                    r.comment_depth -= 1;
                    r.state = if (r.comment_depth == 0) .normal else .block_comment;
                } else if (cp != '*') {
                    r.state = if (cp == '/') .block_comment_slash else .block_comment;
                }
            },
            .block_comment_slash => {
                if (cp == '*') {
                    r.comment_depth += 1;
                    r.state = .block_comment;
                } else if (cp != '/') {
                    r.state = .block_comment;
                }
            },
            .quote1 => {
                if (cp == '"') {
                    r.state = .quote2;
                } else {
                    r.state = .string;
                    return r.scan(cp);
                }
            },
            .quote2 => {
                if (cp == '"') {
                    r.state = .block_start;
                } else {
                    // The empty string "".
                    r.state = .normal;
                    return r.normal(cp);
                }
            },
            .string => switch (cp) {
                '\\' => r.state = .string_escape,
                '"' => r.state = .normal,
                '\n' => return .ends,
                else => {},
            },
            .string_escape => {
                if (cp == '\n') return .ends;
                r.state = .string;
            },
            .block_start => switch (cp) {
                ' ', '\t' => {},
                '\r' => r.state = .block_start_cr,
                '\n' => {
                    r.state = .block;
                    r.quotes = 0;
                },
                else => return .ends,
            },
            // Another character ended the item before it (`pushInto`).
            .block_start_cr => {
                r.state = .block;
                r.quotes = 0;
            },
            .block => {
                if (cp == '\\') {
                    r.state = .block_escape;
                    r.quotes = 0;
                } else if (cp == '"') {
                    r.quotes += 1;
                    if (r.quotes == 3) {
                        r.state = .normal;
                        r.quotes = 0;
                    }
                } else r.quotes = 0;
            },
            .block_escape => r.state = .block,
            .bytes => switch (cp) {
                '"' => r.state = .normal,
                '\n' => return .ends,
                else => {},
            },
        }
        return .none;
    }

    fn normal(r: *StreamReader, cp: u21) Allocator.Error!Event {
        const was_x = r.x_word;
        const was_ident = r.ident;
        r.x_word = false;
        r.ident = cp < 0x80 and v.isIdentChar(@intCast(cp));
        if (cp == 'x' and !was_ident) r.x_word = true;
        switch (cp) {
            ',' => return if (r.open.items.len == 0) .comma else .none,
            '{' => try r.open.append(r.gpa, '}'),
            '[' => try r.open.append(r.gpa, ']'),
            '(' => try r.open.append(r.gpa, ')'),
            '}', ']', ')' => if (r.open.pop() != @as(u8, @intCast(cp))) return .ends,
            '/' => r.state = .slash,
            '"' => r.state = if (was_x) .bytes else .quote1,
            else => {},
        }
        return .none;
    }
};

/// Whether the bytes could start a valid UTF-8 sequence (more to come).
fn prefixValid(s: []const u8) bool {
    const len = std.unicode.utf8ByteSequenceLength(s[0]) catch return false;
    var buf: [4]u8 = undefined;
    @memcpy(buf[0..s.len], s);
    // Complete it with the smallest continuation bytes that could follow,
    // then check: overlong forms and surrogates show in the first two bytes.
    var i = s.len;
    while (i < len) : (i += 1) buf[i] = 0x80;
    if (s.len >= 2) {
        _ = std.unicode.utf8Decode(buf[0..len]) catch {
            // 0x80 might be too small for E0/F0 or too large for ED/F4:
            // try the largest continuation byte as well.
            i = s.len;
            while (i < len) : (i += 1) buf[i] = 0xBF;
            _ = std.unicode.utf8Decode(buf[0..len]) catch return false;
            return true;
        };
        return true;
    }
    return true;
}

fn readAll(gpa: Allocator, arena: Allocator, text: []const u8, size: usize, options: StreamOptions) Error![]const Value {
    var r = try StreamReader.init(gpa, options);
    defer r.deinit();
    var out: std.ArrayList(Value) = .empty;
    var at: usize = 0;
    while (at < text.len) {
        const n = @min(size, text.len - at);
        try out.appendSlice(arena, try r.push(arena, text[at .. at + n]));
        at += n;
    }
    if (try r.end(arena)) |last| try out.append(arena, last);
    return out.items;
}

test "chunks don't matter" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const text = "\u{FEFF}{ a: \"x,y\" }, /* , */ [1, 2], \"\"\"\n  a,\"\"\n  \"\"\", x\"00 ff\", Tag(1, 2), \"\", // c, d\n3,";
    for ([_]usize{ 1, 2, 3, 5, 64 }) |size| {
        const vals = try readAll(std.testing.allocator, arena, text, size, .{});
        try std.testing.expectEqual(@as(usize, 7), vals.len);
    }
}

test "errors at the same place as parsing the whole text" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var d: Diagnostic = .{};
    try std.testing.expectError(error.Haus, readAll(std.testing.allocator, arena, "1,\n [1 2]", 1, .{ .diagnostic = &d }));
    try std.testing.expectEqual(errors.Code.@"missing-comma", d.code);
    try std.testing.expectEqual(@as(u32, 2), d.line);
    try std.testing.expectEqual(@as(u32, 5), d.column);
    try std.testing.expectError(error.Haus, readAll(std.testing.allocator, arena, "1, 2", 2, .{ .strict = true, .diagnostic = &d }));
    try std.testing.expectEqual(errors.Code.@"stream-truncated", d.code);
}

test "the values before an error, then the error" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const t = std.testing;
    var d: Diagnostic = .{};
    for ([_][]const u8{ "1, 2, [3 4], 5, \xff", "1, 2, \xff 3," }) |text| {
        var r = try StreamReader.init(t.allocator, .{ .diagnostic = &d });
        defer r.deinit();
        try t.expectEqual(2, (try r.push(arena, text)).len);
        d = .{};
        // The error, as it was found, from the next call.
        try t.expectError(error.Haus, r.end(arena));
        if (text[6] == 0xff) {
            try t.expectEqual(errors.Code.@"invalid-utf8", d.code);
        } else {
            try t.expectEqual(errors.Code.@"missing-comma", d.code);
            try t.expectEqual(@as(u32, 1), d.line);
            try t.expectEqual(@as(u32, 10), d.column);
        }
        try t.expectError(error.Haus, r.push(arena, "6,"));
    }
}

test "a reader that memory ran out for reads nothing twice" {
    const t = std.testing;
    var r = try StreamReader.init(t.allocator, .{});
    defer r.deinit();
    try t.expectError(error.OutOfMemory, r.push(t.failing_allocator, "[1], [2],"));
    var arena_state = std.heap.ArenaAllocator.init(t.allocator);
    defer arena_state.deinit();
    try t.expectError(error.OutOfMemory, r.push(arena_state.allocator(), "[3],"));
    try t.expectError(error.OutOfMemory, r.end(arena_state.allocator()));
}

test "a value is given as soon as its comma is read" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const t = std.testing;
    // Whatever the value ends with, and whatever has arrived after its
    // comma: a line break, the start of a character or of a comment.
    for ([_][]const u8{ "1", "-0.5e1", "A", "A(1)", "[1]", "{ a: 1 }", "\"\"", "\"a\"", "\"\"\"\n\"\"\"", "x\"00\"", "x\"\"", "1 // c\n", "1 /* , */" }) |value| {
        for ([_][]const u8{ "", "\n", "\r", "\xE2\x82", "/", " \"" }) |after| {
            const text = try std.mem.concat(arena, u8, &.{ value, ",", after });
            var whole = try StreamReader.init(t.allocator, .{ .strict = true });
            defer whole.deinit();
            try t.expectEqual(1, (try whole.push(arena, text)).len);
            // Byte by byte: with the comma, not a byte earlier or later.
            var bytes = try StreamReader.init(t.allocator, .{});
            defer bytes.deinit();
            for (text, 0..) |*c, i| {
                const got = try bytes.push(arena, c[0..1]);
                try t.expectEqual(@as(usize, if (i == value.len) 1 else 0), got.len);
            }
        }
    }
    // The source fails after `1, 2, 3`: what came before is given already.
    var r = try StreamReader.init(t.allocator, .{ .strict = true });
    defer r.deinit();
    const got = try r.push(arena, "1, 2, 3");
    try t.expectEqual(2, got.len);
    try t.expectEqualStrings("2", got[1].number);
}

test "places past 2^32 lines and columns" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const t = std.testing;
    var d: Diagnostic = .{};
    // As after 4 GiB of the stream.
    var r = try StreamReader.init(t.allocator, .{ .diagnostic = &d });
    defer r.deinit();
    r.line = std.math.maxInt(u32);
    r.column = std.math.maxInt(u32);
    try t.expectEqual(1, (try r.push(arena, "1,")).len);
    try t.expectEqual((1 << 32) + 1, r.column);
    try t.expectEqual(1, (try r.push(arena, " 2\n\n,")).len);
    try t.expectError(error.Haus, r.push(arena, "[1 2],"));
    try t.expectEqual((1 << 32) + 1, d.line);
    try t.expectEqual(5, d.column);
}

test "text-too-long is at the start of the value's text" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var d: Diagnostic = .{};
    const limits: Limits = .{ .max_text_length = 5 };
    const Case = struct { text: []const u8, line: u32, column: u32 };
    for ([_]Case{
        // The character after the comma: here the line break.
        .{ .text = "1,\n 1234567,", .line = 1, .column = 3 },
        .{ .text = "1, [1,,2,3,4]", .line = 1, .column = 3 },
        .{ .text = "\u{FEFF}1234567", .line = 1, .column = 2 },
    }) |c| for ([_]usize{ 1, 3, 64 }) |size| {
        try std.testing.expectError(error.Haus, readAll(std.testing.allocator, arena, c.text, size, .{ .limits = limits, .diagnostic = &d }));
        try std.testing.expectEqual(errors.Code.@"text-too-long", d.code);
        try std.testing.expectEqual(c.line, d.line);
        try std.testing.expectEqual(c.column, d.column);
    };
}
