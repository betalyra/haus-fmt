//! Error codes (spec §17) and the diagnostic every failing call fills in.

const std = @import("std");

/// The codes of the catalogue (spec/errors.md), all 121 of them. The tag
/// name is the code: `@tagName(code)`.
pub const Code = enum {
    // Syntax
    @"invalid-utf8",
    @"version-directive",
    @"expected-value",
    @"missing-comma",
    @"payload-newline",
    @"unexpected-closer",
    @"unclosed-bracket",
    @"null-literal",
    @"boolean-literal",
    @"bare-identifier",
    @"expected-key",
    @"uppercase-key",
    @"block-string-key",
    @"missing-colon",
    @"duplicate-key",
    @"empty-payload",
    @"invalid-number",
    @"unterminated-string",
    @"string-line-break",
    @"control-character",
    @"bidi-control",
    @"invalid-escape",
    @"invalid-unicode-escape",
    @"block-string-opening",
    @"block-string-closing",
    @"block-string-indent",
    @"unterminated-block-string",
    @"unterminated-bytes",
    @"bytes-not-hex",
    @"bytes-odd-digits",
    @"lone-carriage-return",
    @"unterminated-comment",
    @"stray-slash",
    // Limits
    @"nesting-too-deep",
    @"number-too-long",
    @"exponent-too-large",
    @"string-too-long",
    @"key-too-long",
    @"tag-too-long",
    @"value-too-long",
    @"unsupported-depth",
    // Streams
    @"not-one-value",
    @"stream-truncated",
    // Values built in code
    @"invalid-tag",
    @"too-many-nodes",
    /// Never reported here: values are plain data, which every writer
    /// checks again (spec §11, "Plain-data values"); a value that contains
    /// itself is `too-many-nodes`.
    @"value-changed",
    // Schema files (§14)
    @"schema-syntax",
    @"unknown-type",
    @"wrong-arity",
    @"duplicate-type",
    @"redefine-prelude",
    @"unknown-parameter",
    @"invalid-parameter",
    @"underscore-type",
    @"duplicate-field",
    @"duplicate-tag",
    @"closed-empty-variant",
    @"invalid-spread",
    @"spread-cycle",
    @"row-parameter",
    @"misplaced-stream",
    @"unguarded-recursion",
    @"growing-recursion",
    @"type-too-deep",
    @"attribute-arguments",
    @"attribute-twice",
    @"attribute-space",
    @"attribute-on-spread",
    // Rules (spec/rules.md §8.3)
    @"rule-invalid",
    @"rule-too-large",
    @"rule-example",
    // Imports (§13.3)
    @"unknown-module",
    @"unknown-import",
    @"duplicate-import",
    @"import-unavailable",
    @"import-not-found",
    @"import-outside-root",
    @"import-version",
    @"import-cycle",
    @"duplicate-package",
    @"undeclared-package",
    @"package-manifest",
    @"package-version",
    @"package-path",
    @"package-name",
    @"package-crate",
    @"package-install-script",
    @"package-files",
    @"package-wrapper",
    @"codec-unreachable",
    @"file-too-large",
    @"too-many-files",
    // Decoding and encoding (§15)
    @"type-mismatch",
    @"not-an-integer",
    @"out-of-range",
    @"missing-field",
    @"unknown-field",
    @"unknown-tag",
    @"wrong-payload",
    @"invalid-time",
    @"invalid-secret",
    @"rule-rejected",
    @"codec-rejected",
    @"cannot-encode",
    @"cyclic-value",
    @"step-budget",
    // JSON (§16)
    @"json-syntax",
    @"unpaired-surrogate",
    @"haus-json-form",
    @"haus-json-version",
    @"haus-json-number",
    @"haus-json-bytes",
    @"invalid-base64",
    @"missing-member",
    @"unexpected-member",
    @"no-json-form",
    // Hints and warnings (§14)
    @"unknown-attribute",
    deprecated,
    @"unlisted-field",
    @"unlisted-tag",
    /// A warning about the application's codecs (§13.4): `decoding.unusedCodecs`.
    @"unused-codec",

    pub fn name(code: Code) []const u8 {
        return @tagName(code);
    }
};

/// Every fallible call returns one of these. `Haus` means a mistake with a
/// code: the diagnostic passed to the call says which, and where.
pub const Error = error{ Haus, OutOfMemory };

/// What went wrong: the code of spec §17, the 1-based line and column of
/// spec §8 (0 and 0 where there is no position: invalid UTF-8 in a whole
/// text, a value built in code), and a message for people. The message is
/// kept in the struct, so filling it in never allocates.
pub const Diagnostic = struct {
    code: Code = .@"expected-value",
    line: u64 = 0,
    column: u64 = 0,
    /// Byte offset of the error in the text (0 where there is no position).
    offset: usize = 0,
    message_buf: [512]u8 = undefined,
    message_len: usize = 0,
    /// The place in a value (spec §15), for an error of a decoder or a
    /// JSON reader: `$.items[2].price`. Empty for an error in text.
    path_buf: [path_capacity]u8 = undefined,
    path_len: usize = 0,
    /// In `codec-rejected` and `rule-rejected`, the id of the type whose
    /// codec or rule rejected the value (`typeId`). Empty otherwise. The
    /// codec's own reason, its cause, is the message; a rule's message is
    /// the failing condition's (spec/rules.md §9.3).
    type_buf: [type_capacity]u8 = undefined,
    type_len: usize = 0,
    /// In `codec-rejected`: the error the application's codec failed with
    /// (spec §13.4, "cause"), `error.Rejected` for `reason.reject`. Null
    /// for every other error.
    cause: ?anyerror = null,

    pub const path_capacity = 4096;
    pub const type_capacity = 256;

    pub fn path(d: *const Diagnostic) []const u8 {
        return d.path_buf[0..d.path_len];
    }

    pub fn setPath(d: *Diagnostic, p: []const u8) void {
        const n = cutAt(p, path_capacity);
        @memcpy(d.path_buf[0..n], p[0..n]);
        d.path_len = n;
    }

    /// The id of the type whose codec or rule rejected the value
    /// (`@haus-fmt/money@1#Currency`), or empty.
    pub fn typeId(d: *const Diagnostic) []const u8 {
        return d.type_buf[0..d.type_len];
    }

    /// Sets the type id of a rejection (cut to its buffer).
    pub fn setTypeId(d: *Diagnostic, type_id: []const u8) void {
        d.type_len = cutAt(type_id, type_capacity);
        @memcpy(d.type_buf[0..d.type_len], type_id[0..d.type_len]);
    }

    pub fn message(d: *const Diagnostic) []const u8 {
        return d.message_buf[0..d.message_len];
    }

    /// Sets the code and message (formatted, cut to the buffer). The
    /// position is set separately.
    pub fn set(d: *Diagnostic, code: Code, comptime fmt: []const u8, args: anytype) void {
        d.code = code;
        d.path_len = 0;
        d.type_len = 0;
        d.cause = null;
        d.message_len = printCut(&d.message_buf, fmt, args).len;
    }

    /// Writes the error as `code line:column message`.
    pub fn format(d: *const Diagnostic, w: *std.Io.Writer) std.Io.Writer.Error!void {
        try w.print("{s} {d}:{d} {s}", .{ @tagName(d.code), d.line, d.column, d.message() });
    }

    /// Writes the error's JSON form (spec §17, `errors.json.object`):
    /// `code`, `message`, `line` and `column` for an error in text, `path`
    /// for an error in a value, `type` for `codec-rejected` and
    /// `rule-rejected`, and `docs`. Members that don't apply are left out;
    /// a codec's cause is no member (its message is the error's).
    pub fn writeJson(d: *const Diagnostic, w: *std.Io.Writer) std.Io.Writer.Error!void {
        try w.writeAll("{\"code\":");
        try jsonString(w, @tagName(d.code));
        try w.writeAll(",\"message\":");
        try jsonString(w, d.message());
        if (d.line > 0) try w.print(",\"line\":{d},\"column\":{d}", .{ d.line, d.column });
        if (d.path_len > 0) {
            try w.writeAll(",\"path\":");
            try jsonString(w, d.path());
        }
        if (d.type_len > 0) {
            try w.writeAll(",\"type\":");
            try jsonString(w, d.typeId());
        }
        try w.print(",\"docs\":\"https://haus-fmt.org/docs/errors#{s}\"}}", .{@tagName(d.code)});
    }
};

/// Prints a message into `buf`; one that doesn't fit is cut (`cutAt`) and
/// ends with `…`.
pub fn printCut(buf: []u8, comptime fmt: []const u8, args: anytype) []const u8 {
    var w = std.Io.Writer.fixed(buf);
    if (w.print(fmt, args)) |_| return w.buffered() else |_| {}
    // The buffer is full of the message's start.
    const mark = "…";
    const n = cutAt(buf, buf.len - mark.len);
    @memcpy(buf[n..][0..mark.len], mark);
    return buf[0 .. n + mark.len];
}

/// How many bytes of `text` to keep, at most `max`: never a part of a
/// character, nor of an escape of quoted text (`\u{202E}`, spec §9 item 2).
pub fn cutAt(text: []const u8, max: usize) usize {
    if (text.len <= max) return text.len;
    var n = max;
    while (n > 0 and (text[n] & 0xC0) == 0x80) n -= 1;
    const longest = "\\u{202E}".len;
    for (n -| (longest - 1)..n) |i| {
        if (!std.mem.startsWith(u8, text[i..], "\\u{")) continue;
        const close = std.mem.indexOfScalar(u8, text[i..@min(i + longest, text.len)], '}') orelse return i;
        if (i + close >= n) return i;
    }
    return n;
}

/// A JSON string: `"` and `\` escaped, control characters as `\u00XX`.
fn jsonString(w: *std.Io.Writer, s: []const u8) std.Io.Writer.Error!void {
    try w.writeByte('"');
    for (s) |c| switch (c) {
        '"' => try w.writeAll("\\\""),
        '\\' => try w.writeAll("\\\\"),
        0...0x1F, 0x7F => try w.print("\\u{x:0>4}", .{c}),
        else => try w.writeByte(c),
    };
    try w.writeByte('"');
}

/// A mistake of the program's configuration, not of the data (packages.md
/// §7: two codecs for one id, a codec for a type that can't have one): no
/// code of §17, a message for people. Calls that can find one fail with
/// `error.Configuration` and fill this in.
pub const Configuration = struct {
    message_buf: [256]u8 = undefined,
    message_len: usize = 0,

    pub fn message(c: *const Configuration) []const u8 {
        return c.message_buf[0..c.message_len];
    }

    /// Sets the message (if `c` is given) and returns `error.Configuration`.
    pub fn fail(c: ?*Configuration, comptime fmt: []const u8, args: anytype) error{Configuration} {
        if (c) |out| {
            out.message_len = printCut(&out.message_buf, fmt, args).len;
        }
        return error.Configuration;
    }
};

test "the JSON form of an error" {
    var d: Diagnostic = .{};
    d.set(.@"rule-rejected", "a \"b\"\n", .{});
    d.setTypeId("@haus-fmt/money@1#Currency");
    d.setPath("$.total[1]");
    var buf: [512]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    try d.writeJson(&w);
    try std.testing.expectEqualStrings(
        \\{"code":"rule-rejected","message":"a \"b\"\u000a","path":"$.total[1]","type":"@haus-fmt/money@1#Currency","docs":"https://haus-fmt.org/docs/errors#rule-rejected"}
    , w.buffered());
}

test "the codes of the catalogue" {
    try std.testing.expectEqual(121, std.enums.values(Code).len);
}

/// Writes `cp` for a message, as spec §9 item 2 asks of quoted text: control
/// and bidi characters (and U+2028, U+2029) escaped, everything else as itself.
pub fn quoteChar(buf: []u8, cp: u21) []const u8 {
    if (cp < 0x20 or (cp >= 0x7F and cp <= 0x9F) or (cp >= 0x202A and cp <= 0x202E) or
        (cp >= 0x2066 and cp <= 0x2069) or cp == 0x2028 or cp == 0x2029 or cp == 0xFEFF)
    {
        return std.fmt.bufPrint(buf, "U+{X:0>4}", .{cp}) catch unreachable;
    }
    const n = std.unicode.utf8Encode(cp, buf[1..5]) catch unreachable;
    buf[0] = '\'';
    buf[n + 1] = '\'';
    return buf[0 .. n + 2];
}

/// A token quoted from the input for a message (`{f}`): escaped like
/// `quoteChar` and at most 40 characters as shown, a cut marked with `…`
/// within those 40 (spec §9 item 2). Bytes that aren't UTF-8 (a tag or key
/// built in code, spec §11) are shown as U+FFFD, one per byte.
pub fn quoted(text: []const u8) Quoted {
    return .{ .text = text, .max = max_quoted };
}

/// The most characters of quoted text, as shown (spec §9 item 2).
pub const max_quoted = 40;

/// The most bytes `quoted` writes: its characters, of at most four bytes
/// each, and the quotes.
pub const quote_size = max_quoted * 4 + 2;

/// `quoted` as text in `buf`.
pub fn quoteText(buf: *[quote_size]u8, text: []const u8) []const u8 {
    var w = std.Io.Writer.fixed(buf);
    quoted(text).format(&w) catch unreachable;
    return w.buffered();
}

/// Writes a path for a message (spec §9 item 2, §13.3 "The root"): escaped
/// as `quoted` escapes, and never cut, since only text quoted from the
/// input is cut. `buf` has `pathQuoteSize(text.len)` bytes for all of it.
pub fn quotePath(buf: []u8, text: []const u8) []const u8 {
    var w = std.Io.Writer.fixed(buf);
    (Quoted{ .text = text, .max = null }).format(&w) catch unreachable;
    return w.buffered();
}

/// The bytes `quotePath` may write for a text of `len` bytes: each byte as
/// at most six (`\u{7F}`), and the quotes.
pub fn pathQuoteSize(len: usize) usize {
    return len * 6 + 2;
}

/// One code point of `text` at `i.*`, U+FFFD for a byte that isn't UTF-8.
fn nextPoint(text: []const u8, i: *usize) u21 {
    const at = i.*;
    const n = std.unicode.utf8ByteSequenceLength(text[at]) catch {
        i.* = at + 1;
        return 0xFFFD;
    };
    if (at + n > text.len) {
        i.* = at + 1;
        return 0xFFFD;
    }
    const c = std.unicode.utf8Decode(text[at .. at + n]) catch {
        i.* = at + 1;
        return 0xFFFD;
    };
    i.* = at + n;
    return c;
}

/// `cp` as shown in a message: escaped when it is a control or bidi
/// character, U+2028 or U+2029, else itself.
fn shownPoint(tmp: *[12]u8, cp: u21) []const u8 {
    if (cp < 0x20 or (cp >= 0x7F and cp <= 0x9F) or (cp >= 0x202A and cp <= 0x202E) or
        (cp >= 0x2066 and cp <= 0x2069) or cp == 0x2028 or cp == 0x2029)
        return std.fmt.bufPrint(tmp, "\\u{{{X}}}", .{cp}) catch unreachable;
    const n = std.unicode.utf8Encode(cp, tmp) catch unreachable;
    return tmp[0..n];
}

/// The characters `text` takes as shown, escapes included, counting at
/// most up to `stop`.
fn shownWidth(text: []const u8, stop: usize) usize {
    var shown: usize = 0;
    var i: usize = 0;
    while (i < text.len and shown <= stop) {
        var tmp: [12]u8 = undefined;
        const piece = shownPoint(&tmp, nextPoint(text, &i));
        shown += std.unicode.utf8CountCodepoints(piece) catch piece.len;
    }
    return shown;
}

/// Text in quotes, escaped, of at most `max` characters as shown.
pub const Quoted = struct {
    text: []const u8,
    max: ?usize,

    pub fn format(q: Quoted, w: *std.Io.Writer) std.Io.Writer.Error!void {
        try w.writeByte('\'');
        // A text that fits whole is shown whole; a longer one is cut with
        // room for the cut mark within the most.
        const limit: ?usize = if (q.max) |m| (if (shownWidth(q.text, m) <= m) null else m - 1) else null;
        var shown: usize = 0;
        var i: usize = 0;
        while (i < q.text.len) {
            var tmp: [12]u8 = undefined;
            const piece = shownPoint(&tmp, nextPoint(q.text, &i));
            shown += std.unicode.utf8CountCodepoints(piece) catch piece.len;
            if (limit) |l| if (shown > l) {
                try w.writeAll("…");
                break;
            };
            try w.writeAll(piece);
        }
        try w.writeByte('\'');
    }
};

test "quoteText cuts at 40 characters" {
    var buf: [quote_size]u8 = undefined;
    const long = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
    const q = quoteText(&buf, long);
    // 39 'a', the cut mark, and the quotes.
    try std.testing.expectEqual(@as(usize, 39 + "…".len + 2), q.len);
    try std.testing.expectEqualStrings("'a\\u{1B}b'", quoteText(&buf, "a\x1bb"));
    try std.testing.expectEqualStrings("'A\u{FFFD}\u{FFFD}é'", quoteText(&buf, "A\xff\xc3é"));
    // Exactly 40 characters fit: not cut.
    try std.testing.expectEqual(@as(usize, 40 + 2), quoteText(&buf, long[0..40]).len);
    // An escape that would cross the cut is left out whole, never split
    // (spec §9 item 2, `security.errors.escape-not-cut`): 36 characters,
    // then `\u{1B}` (6 characters) would end past the 39th.
    try std.testing.expectEqualStrings("'" ++ long[0..36] ++ "…'", quoteText(&buf, long[0..36] ++ "\x1b" ++ long[0..10]));
    // One that ends at the 39th is shown whole, then the cut mark.
    try std.testing.expectEqualStrings("'" ++ long[0..33] ++ "\\u{1B}…'", quoteText(&buf, long[0..33] ++ "\x1b" ++ long[0..10]));
    // A path is escaped, never cut.
    var big: [pathQuoteSize(long.len + 1)]u8 = undefined;
    const p = quotePath(&big, long ++ "\x1b");
    try std.testing.expectEqualStrings("'" ++ long ++ "\\u{1B}'", p);
}

test "quoted text of any characters fits whole, up to 40 of them" {
    var buf: [quote_size]u8 = undefined;
    const wide = comptime blk: {
        var t: []const u8 = "";
        for (0..25) |_| t = t ++ "\u{1F600}";
        break :blk t;
    };
    try std.testing.expectEqualStrings("'" ++ wide ++ "'", quoteText(&buf, wide));
    const cut = quoteText(&buf, wide ++ wide);
    try std.testing.expectEqual(39 * 4 + "'…'".len, cut.len);
    try std.testing.expect(std.unicode.utf8ValidateSlice(cut));
    // In messages of the parser too, whose buffers were smaller.
    var d: Diagnostic = .{};
    const root = @import("root.zig");
    try std.testing.expectError(error.Haus, root.parse(std.testing.allocator, "{ \"" ++ wide ++ "\": 1, \"" ++ wide ++ "\": 2 }", .{ .diagnostic = &d }));
    try std.testing.expectEqualStrings("duplicate key '" ++ wide ++ "'", d.message());
}

test "a message is cut between characters and escapes" {
    var d: Diagnostic = .{};
    const fill: [600]u8 = @splat('a');
    // 509 bytes are kept, then the mark: every place a character of three
    // bytes and an escape of eight can have around the cut.
    for (495..512) |n| for ([_][]const u8{ "\u{20AC}", "\\u{202E}" }) |piece| {
        d.set(.@"rule-rejected", "{s}{s}{s}", .{ fill[0..n], piece, &fill });
        const whole = n + piece.len <= 509;
        const want = if (whole) 509 else @min(n, 509);
        try std.testing.expectEqual(want + "…".len, d.message().len);
        try std.testing.expect(std.unicode.utf8ValidateSlice(d.message()));
        try std.testing.expectEqual(whole, std.mem.indexOf(u8, d.message(), piece) != null);
    };
    // A path and a type id too.
    d.setPath(@as([Diagnostic.path_capacity - 1]u8, @splat('a')) ++ "\u{20AC}");
    try std.testing.expectEqual(Diagnostic.path_capacity - 1, d.path().len);
    d.setTypeId(@as([Diagnostic.type_capacity - 1]u8, @splat('a')) ++ "\u{20AC}");
    try std.testing.expectEqual(Diagnostic.type_capacity - 1, d.typeId().len);
}
