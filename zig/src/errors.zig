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
    line: u32 = 0,
    column: u32 = 0,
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
        const n = @min(p.len, path_capacity);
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
        d.type_len = @min(type_id.len, type_capacity);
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
        const out = std.fmt.bufPrint(&d.message_buf, fmt, args) catch blk: {
            // Too long: cut, and mark the cut.
            const cut = "…";
            const keep = d.message_buf.len - cut.len;
            var w = std.Io.Writer.fixed(d.message_buf[0..keep]);
            w.print(fmt, args) catch {};
            var n = w.end;
            // Don't cut a UTF-8 sequence in half.
            while (n > 0 and n < keep and (d.message_buf[n] & 0xC0) == 0x80) n -= 1;
            @memcpy(d.message_buf[n .. n + cut.len], cut);
            break :blk d.message_buf[0 .. n + cut.len];
        };
        d.message_len = out.len;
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
            const s = std.fmt.bufPrint(&out.message_buf, fmt, args) catch blk: {
                var w = std.Io.Writer.fixed(out.message_buf[0 .. out.message_buf.len - 3]);
                w.print(fmt, args) catch {};
                var n = w.end;
                while (n > 0 and (out.message_buf[n] & 0xC0) == 0x80) n -= 1;
                @memcpy(out.message_buf[n .. n + 3], "…");
                break :blk out.message_buf[0 .. n + 3];
            };
            out.message_len = s.len;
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

/// Writes a token quoted from the input for a message: escaped like
/// `quoteChar` and at most 40 characters as shown, a cut marked with `…`
/// within those 40 (spec §9 item 2). Bytes that aren't UTF-8 (a tag or key
/// built in code, spec §11) are shown as U+FFFD, one per byte.
pub fn quoteText(buf: []u8, text: []const u8) []const u8 {
    var w = std.Io.Writer.fixed(buf);
    var shown: usize = 0;
    var i: usize = 0;
    w.writeByte('\'') catch return buf[0..0];
    while (i < text.len) {
        const cp: u21 = blk: {
            const n = std.unicode.utf8ByteSequenceLength(text[i]) catch break :blk 0xFFFD;
            if (i + n > text.len) break :blk 0xFFFD;
            const c = std.unicode.utf8Decode(text[i .. i + n]) catch break :blk 0xFFFD;
            i += n - 1;
            break :blk c;
        };
        i += 1;
        var tmp: [12]u8 = undefined;
        const piece: []const u8 = if (cp < 0x20 or (cp >= 0x7F and cp <= 0x9F) or (cp >= 0x202A and cp <= 0x202E) or
            (cp >= 0x2066 and cp <= 0x2069) or cp == 0x2028 or cp == 0x2029)
            std.fmt.bufPrint(&tmp, "\\u{{{X}}}", .{cp}) catch unreachable
        else blk: {
            const n = std.unicode.utf8Encode(cp, &tmp) catch unreachable;
            break :blk tmp[0..n];
        };
        const width = std.unicode.utf8CountCodepoints(piece) catch piece.len;
        // Leave room for the cut mark within the 40.
        if (shown + width > 39) {
            w.writeAll("…") catch {};
            break;
        }
        w.writeAll(piece) catch break;
        shown += width;
    }
    w.writeByte('\'') catch {};
    return w.buffered();
}

test "quoteText cuts at 40 characters" {
    var buf: [256]u8 = undefined;
    const long = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
    const q = quoteText(&buf, long);
    // 39 'a', the cut mark, and the quotes.
    try std.testing.expectEqual(@as(usize, 39 + "…".len + 2), q.len);
    try std.testing.expectEqualStrings("'a\\u{1B}b'", quoteText(&buf, "a\x1bb"));
    try std.testing.expectEqualStrings("'A\u{FFFD}\u{FFFD}é'", quoteText(&buf, "A\xff\xc3é"));
}
