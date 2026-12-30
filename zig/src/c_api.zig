//! The C ABI (include/haus.h): values (parse, read, build, write, compare),
//! schemas (load, build with packages, decode, encode, check, JSON, typed
//! streams) and errors with their code and position.
//!
//! Ownership: every handle the library creates is freed by its own
//! function (`haus_doc_free`, `haus_schema_free`, `haus_stream_free`,
//! `haus_issues_free`), and every text buffer by `haus_free`. A
//! `haus_value` is borrowed from the `haus_doc` that holds it, a
//! `haus_type` from its `haus_schema`. Nothing is kept between calls but
//! the last long path of each thread (`haus_last_path`): handles are
//! independent, and every function may be called from several threads at
//! once, except that one doc being built into, or one stream, is used by
//! one thread at a time.

const std = @import("std");
const haus = @import("haus");
const Value = haus.Value;
const Diagnostic = haus.Diagnostic;
const Decoded = haus.Decoded;
const Def = haus.schema.Def;
const Type = haus.schema.Type;

const allocator = if (@import("c_options").malloc) std.heap.c_allocator else std.heap.smp_allocator;

pub const HAUS_OK: c_int = 0;
/// A mistake with a code of spec §17: see the `haus_error`.
pub const HAUS_ERROR: c_int = 1;
pub const HAUS_OUT_OF_MEMORY: c_int = 2;
/// A misuse of the API: a null pointer, a negative indent or width, an
/// unknown layout, a type that doesn't fit the call (no code of §17 applies).
pub const HAUS_INVALID_ARGUMENT: c_int = 3;
/// A mistake in a schema file (spec §13.3, §14), with its code and position.
pub const HAUS_SCHEMA_ERROR: c_int = 4;
/// The program's function stopped a writer (`haus_write`).
pub const HAUS_STOPPED: c_int = 5;

pub const HAUS_NUMBER: c_int = 1;
pub const HAUS_STRING: c_int = 2;
pub const HAUS_BYTES: c_int = 3;
pub const HAUS_ARRAY: c_int = 4;
pub const HAUS_RECORD: c_int = 5;
pub const HAUS_VARIANT: c_int = 6;
/// A decoded `Secret` (spec §15): no writer takes it; its value is given
/// out by `haus_secret_reveal` only.
pub const HAUS_SECRET: c_int = 7;

pub const HAUS_PRETTY: c_int = 0;
pub const HAUS_COMPACT: c_int = 1;
pub const HAUS_MINIMISED: c_int = 2;
/// Or'ed into the layout of `haus_format` and `haus_stringify_doc`: the
/// file is a stream (spec §11, "Streams"), so a single item has a comma
/// after it too. Not taken by `haus_stringify`, which writes one value.
pub const HAUS_STREAM: c_int = 0x100;
/// The flag of the encoders (`haus_encode`, `haus_type_to_json`,
/// `haus_to_json`, `haus_from_json`) that writes every `Secret` in full
/// (spec §15, "Encoding a secret", `revealSecrets`). Without it a secret is
/// refused: `cannot-encode` at the secret, its value not shown.
pub const HAUS_REVEAL_SECRETS: c_int = 1;

pub const haus_error = extern struct {
    /// The code of spec §17, NUL-terminated; empty for statuses other than
    /// HAUS_ERROR and HAUS_SCHEMA_ERROR.
    code: [32]u8,
    /// 1-based (spec §8); 0 where there is no position.
    line: u64,
    column: u64,
    message: [2304]u8,
    /// The place in a value (spec §15, §16.3: `$.items[2].price`) for an
    /// error of a decoder, an encoder or a JSON reader; empty for an error
    /// in text. One that doesn't fit is cut, and `haus_last_path` has it
    /// whole.
    path: [256]u8,
    /// In `rule-rejected`: the id of the type whose rule rejected the
    /// value (its message is the rule's); empty otherwise.
    type_id: [256]u8,
    /// Room for later versions: 0.
    reserved: [8]u64,
};

/// The limits of spec §7, as a program sets them.
pub const haus_limits = extern struct {
    max_text_length: u64,
    max_depth: u32,
    max_number_length: u32,
    max_exponent: u32,
    /// Room for later versions: 0.
    reserved: [11]u32 = @splat(0),

    fn of(l: haus.Limits) haus_limits {
        return .{ .max_text_length = l.max_text_length, .max_depth = l.max_depth, .max_number_length = l.max_number_length, .max_exponent = l.max_exponent };
    }
};

/// The limits a program gives, NULL for the default ones; null when a
/// reserved member isn't 0.
fn limitsOf(limits: ?*const haus_limits) ?haus.Limits {
    const l = limits orelse return .{};
    for (l.reserved) |x| if (x != 0) return null;
    return .{ .max_text_length = l.max_text_length, .max_depth = l.max_depth, .max_number_length = l.max_number_length, .max_exponent = l.max_exponent };
}

pub const haus_package_value = extern struct {
    manifest: ?[*]const u8,
    manifest_len: usize,
    schema: ?[*]const u8,
    schema_len: usize,
};

pub const haus_field = extern struct {
    key: ?[*]const u8,
    key_len: usize,
    value: ?*const haus_value,
};

pub const haus_package_file = extern struct {
    name: ?[*:0]const u8,
    bytes: ?[*]const u8,
    len: usize,
};

pub const haus_package_tree = extern struct {
    shown: ?[*:0]const u8,
    files: ?[*]const haus_package_file,
    files_len: usize,
};

pub const haus_build_options = extern struct {
    packages: ?[*]const ?[*:0]const u8 = null,
    packages_len: usize = 0,
    folders: ?[*]const ?[*:0]const u8 = null,
    folders_len: usize = 0,
    trees: ?[*]const haus_package_tree = null,
    trees_len: usize = 0,
    root: ?[*:0]const u8 = null,
    /// Packages given as values (packages.md §3): a manifest's text and a
    /// schema's text each, from anywhere. Copied.
    values: ?[*]const haus_package_value = null,
    values_len: usize = 0,
    /// Room for later versions: NULL.
    reserved: [8]?*const anyopaque = @splat(null),
};

pub const haus_issue = extern struct {
    is_error: c_int,
    code: [*:0]const u8,
    path: [*]const u8,
    path_len: usize,
    message: [*]const u8,
    message_len: usize,
    line: u64,
    column: u64,
    /// In `rule-rejected`: the type id (`type_len` 0 otherwise).
    type_id: [*]const u8,
    type_len: usize,
    /// Room for later versions: 0.
    reserved: [8]u64 = @splat(0),
};

// Handles: opaque to C.
pub const haus_value = opaque {};
pub const haus_doc = opaque {};
pub const haus_schema = opaque {};
pub const haus_type = opaque {};
pub const haus_stream = opaque {};
pub const haus_issues = opaque {};

/// Values and the memory they live in.
const Doc = struct {
    arena: std.heap.ArenaAllocator,
    /// The top-level values: of a parsed file, or a stream's items.
    values: []const Value = &.{},
    /// The depth and size of the containers built into this doc, and of
    /// the parts they were built from (spec §7: each container records
    /// them when it is built).
    measurer: haus.values.Measurer = .{ .gpa = allocator },

    fn create() ?*Doc {
        const d = allocator.create(Doc) catch return null;
        d.* = .{ .arena = .init(allocator) };
        return d;
    }

    fn destroy(d: *Doc) void {
        d.measurer.deinit();
        d.arena.deinit();
        allocator.destroy(d);
    }

    /// A container built: within the depth and text limits (spec §7.2,
    /// §11), else `nesting-too-deep` or `text-too-long`.
    fn checkBuilt(d: *Doc, v: Value, err: ?*haus_error) c_int {
        const m = d.measurer.measure(v) catch return HAUS_OUT_OF_MEMORY;
        const limits = d.measurer.limits;
        if (m.depth > limits.max_depth) return failWith(err, .@"nesting-too-deep", "nesting deeper than {d} levels", .{limits.max_depth});
        if (m.length +| 2 > limits.max_text_length) return failWith(err, .@"text-too-long", "the value is written as more than {d} characters", .{limits.max_text_length});
        return HAUS_OK;
    }

    fn builder(d: *Doc, diag: *Diagnostic) haus.values.Builder {
        return .{ .arena = d.a(), .limits = d.measurer.limits, .diagnostic = diag };
    }

    fn a(d: *Doc) std.mem.Allocator {
        return d.arena.allocator();
    }

    /// A new value in the doc.
    fn put(d: *Doc, v: Value) ?*const haus_value {
        const p = d.a().create(Value) catch return null;
        p.* = v;
        return @ptrCast(p);
    }
};

fn docOf(h: ?*haus_doc) ?*Doc {
    return @ptrCast(@alignCast(h));
}

fn valueOf(h: ?*const haus_value) ?*const Value {
    return @ptrCast(@alignCast(h));
}

fn defOf(h: ?*const haus_type) ?*const Def {
    return @ptrCast(@alignCast(h));
}

// ── errors ───────────────────────────────────────────────────

fn clear(err: ?*haus_error) void {
    if (err) |e| {
        @memset(&e.code, 0);
        e.line = 0;
        e.column = 0;
        e.message[0] = 0;
        e.path[0] = 0;
        e.type_id[0] = 0;
        e.reserved = @splat(0);
    }
}

/// `src`, cut to fit, and zeros up to the end: what the caller's memory held
/// before doesn't stay in an error, and a reader may look at whole words.
fn copyZ(dst: []u8, src: []const u8) void {
    var n = @min(src.len, dst.len - 1);
    // Don't cut a UTF-8 sequence.
    while (n > 0 and n < src.len and (src[n] & 0xC0) == 0x80) n -= 1;
    @memcpy(dst[0..n], src[0..n]);
    @memset(dst[n..], 0);
}

/// The last path of the thread that was longer than `haus_error.path`.
threadlocal var last_path: ?[]u8 = null;

fn keepPath(path: []const u8, room: usize) void {
    if (last_path) |p| allocator.free(p);
    last_path = if (path.len > room) allocator.dupe(u8, path) catch null else null;
}

/// The whole path of the last error this thread was given, when it doesn't
/// fit `haus_error.path`: HAUS_OK, and `*out` to free with haus_free. Else
/// HAUS_INVALID_ARGUMENT: the path in the error is whole. It can be taken
/// once. With `out` and `out_len` NULL it is freed.
pub export fn haus_last_path(out: ?*?[*]u8, out_len: ?*usize) c_int {
    if (out == null and out_len == null) {
        keepPath("", 0);
        return HAUS_OK;
    }
    if (out == null or out_len == null) return HAUS_INVALID_ARGUMENT;
    const p = last_path orelse return HAUS_INVALID_ARGUMENT;
    last_path = null;
    return give(p, out, out_len);
}

fn report(err: ?*haus_error, e: haus.Error, d: *const Diagnostic) c_int {
    switch (e) {
        error.OutOfMemory => return HAUS_OUT_OF_MEMORY,
        error.Haus => {
            if (err) |out| {
                copyZ(&out.code, d.code.name());
                out.line = d.line;
                out.column = d.column;
                const message = haus.errors.printCut(out.message[0 .. out.message.len - 1], "{s}", .{d.message()});
                @memset(out.message[message.len..], 0);
                copyZ(&out.path, d.path());
                keepPath(d.path(), out.path.len - 1);
                copyZ(&out.type_id, d.typeId());
            }
            return HAUS_ERROR;
        },
    }
}

/// The error of a writer or the formatter: an indent above 16 is a mistake
/// of the program.
fn reportText(err: ?*haus_error, e: haus.write.TextError, d: *const Diagnostic) c_int {
    return switch (e) {
        error.Configuration => HAUS_INVALID_ARGUMENT,
        else => |x| report(err, x, d),
    };
}

/// A mistake in a schema file or a build: HAUS_SCHEMA_ERROR.
fn reportSchema(err: ?*haus_error, e: haus.Error, d: *const Diagnostic) c_int {
    const status = report(err, e, d);
    return if (status == HAUS_ERROR) HAUS_SCHEMA_ERROR else status;
}

/// The JSON form of an error (spec §17): `code`, `message`, `line` and
/// `column`, `path`, `type` where they apply, and
/// `docs`. HAUS_INVALID_ARGUMENT for an error without a code (another
/// status than HAUS_ERROR and HAUS_SCHEMA_ERROR). Free `*out` with
/// haus_free.
pub export fn haus_error_json(e: ?*const haus_error, out: ?*?[*]u8, out_len: ?*usize) c_int {
    const x = e orelse return HAUS_INVALID_ARGUMENT;
    if (out == null or out_len == null) return HAUS_INVALID_ARGUMENT;
    const code = std.meta.stringToEnum(haus.Code, std.mem.sliceTo(&x.code, 0)) orelse return HAUS_INVALID_ARGUMENT;
    var d: Diagnostic = .{};
    d.set(code, "{s}", .{std.mem.sliceTo(&x.message, 0)});
    d.line = x.line;
    d.column = x.column;
    d.setPath(std.mem.sliceTo(&x.path, 0));
    d.setTypeId(std.mem.sliceTo(&x.type_id, 0));
    var w: std.Io.Writer.Allocating = .init(allocator);
    defer w.deinit();
    d.writeJson(&w.writer) catch return HAUS_OUT_OF_MEMORY;
    const bytes = w.toOwnedSlice() catch return HAUS_OUT_OF_MEMORY;
    return give(bytes, out, out_len);
}

fn failWith(err: ?*haus_error, code: haus.Code, comptime fmt: []const u8, args: anytype) c_int {
    var d: Diagnostic = .{};
    d.set(code, fmt, args);
    return report(err, error.Haus, &d);
}

fn input(text: ?[*]const u8, len: usize) ?[]const u8 {
    if (len == 0) return "";
    const t = text orelse return null;
    return t[0..len];
}

fn give(bytes: []u8, out: ?*?[*]u8, out_len: ?*usize) c_int {
    out.?.* = bytes.ptr;
    out_len.?.* = bytes.len;
    return HAUS_OK;
}

/// The options of a layout argument: a layout, with `HAUS_STREAM` or'ed in
/// where the call writes a file (`files`).
fn layoutOf(layout: c_int, indent: c_int, width: c_int, files: bool) ?haus.FormatOptions {
    if (indent < 0 or width < 0) return null;
    const stream = files and layout & HAUS_STREAM != 0;
    const l: haus.Layout = switch (if (stream) layout & ~HAUS_STREAM else layout) {
        HAUS_PRETTY => .pretty,
        HAUS_COMPACT => .compact,
        HAUS_MINIMISED => .minimised,
        else => return null,
    };
    return .{ .layout = l, .indent = @intCast(indent), .width = @intCast(width), .stream = stream };
}

// ── text in, text out ────────────────────────────────────────

/// The canonical form (spec §12) of each value of a file, each followed by
/// a line feed.
pub export fn haus_canonical(text: ?[*]const u8, len: usize, out: ?*?[*]u8, out_len: ?*usize, err: ?*haus_error) c_int {
    clear(err);
    const t = input(text, len) orelse return HAUS_INVALID_ARGUMENT;
    if (out == null or out_len == null) return HAUS_INVALID_ARGUMENT;
    var d: Diagnostic = .{};
    const parsed = haus.parseAll(allocator, t, .{ .diagnostic = &d }) catch |e| return report(err, e, &d);
    defer parsed.deinit();
    var buf: std.ArrayList(u8) = .empty;
    for (parsed.value) |v| {
        haus.canonical_form.appendCanonical(allocator, &buf, v, .{ .diagnostic = &d }) catch |e| {
            buf.deinit(allocator);
            return report(err, e, &d);
        };
        buf.append(allocator, '\n') catch {
            buf.deinit(allocator);
            return HAUS_OUT_OF_MEMORY;
        };
    }
    const owned = buf.toOwnedSlice(allocator) catch return HAUS_OUT_OF_MEMORY;
    return give(owned, out, out_len);
}

/// `hashAll` (spec §12) of a file's values: 64 lowercase hex digits and a
/// NUL into `out`.
pub export fn haus_hash_all(text: ?[*]const u8, len: usize, out: ?*[65]u8, err: ?*haus_error) c_int {
    clear(err);
    const t = input(text, len) orelse return HAUS_INVALID_ARGUMENT;
    const o = out orelse return HAUS_INVALID_ARGUMENT;
    var d: Diagnostic = .{};
    const parsed = haus.parseAll(allocator, t, .{ .diagnostic = &d }) catch |e| return report(err, e, &d);
    defer parsed.deinit();
    const h = haus.hashAll(allocator, parsed.value, .{ .diagnostic = &d }) catch |e| return report(err, e, &d);
    @memcpy(o[0..64], &h);
    o[64] = 0;
    return HAUS_OK;
}

/// Formats a file in a layout of spec §11, keeping comments in pretty.
/// `indent` and `width` are pretty's options (2 and 80 by default, taken
/// literally: 0 is 0); a negative one is HAUS_INVALID_ARGUMENT. `layout`
/// may have HAUS_STREAM or'ed in: the file is a stream.
pub export fn haus_format(text: ?[*]const u8, len: usize, layout: c_int, indent: c_int, width: c_int, out: ?*?[*]u8, out_len: ?*usize, err: ?*haus_error) c_int {
    clear(err);
    const t = input(text, len) orelse return HAUS_INVALID_ARGUMENT;
    if (out == null or out_len == null) return HAUS_INVALID_ARGUMENT;
    var options = layoutOf(layout, indent, width, true) orelse return HAUS_INVALID_ARGUMENT;
    var d: Diagnostic = .{};
    options.write = .{ .diagnostic = &d };
    const formatted = haus.format(allocator, t, options) catch |e| return reportText(err, e, &d);
    return give(formatted, out, out_len);
}

/// Releases a buffer the library returned.
pub export fn haus_free(ptr: ?[*]u8, len: usize) void {
    if (ptr) |p| allocator.free(p[0..len]);
}

/// The version of the specification implemented, NUL-terminated.
pub export fn haus_spec_version() [*:0]const u8 {
    return haus.spec_version;
}

// ── docs: parsing ────────────────────────────────────────────

fn parseInto(doc: *Doc, text: []const u8, d: *Diagnostic, limits: haus.Limits) haus.Error![]Value {
    try haus.checkLimits(limits, d);
    try haus.checkText(text, limits, d);
    var p = try haus.parser.Parser.keep(doc.a(), allocator, text, limits, d);
    defer p.deinit();
    return p.parseFile();
}

/// A new, empty doc, to build values in. NULL when out of memory.
pub export fn haus_doc_new() ?*haus_doc {
    return @ptrCast(Doc.create());
}

/// The default limits (spec §7), to change some of.
pub export fn haus_limits_default(out: ?*haus_limits) void {
    if (out) |o| o.* = .of(.{});
}

/// A new, empty doc whose builders apply `limits` (spec §7.2, "Values built
/// in code"); NULL for the default ones. A depth above the 256 levels this
/// binding supports is `unsupported-depth`.
pub export fn haus_doc_new_limits(limits: ?*const haus_limits, out: ?*?*haus_doc, err: ?*haus_error) c_int {
    clear(err);
    const o = out orelse return HAUS_INVALID_ARGUMENT;
    const l = limitsOf(limits) orelse return HAUS_INVALID_ARGUMENT;
    var d: Diagnostic = .{};
    haus.checkLimits(l, &d) catch |e| return report(err, e, &d);
    const doc = Doc.create() orelse return HAUS_OUT_OF_MEMORY;
    doc.measurer.limits = l;
    o.* = @ptrCast(doc);
    return HAUS_OK;
}

/// Frees a doc and every value in it.
pub export fn haus_doc_free(doc: ?*haus_doc) void {
    if (docOf(doc)) |d| d.destroy();
}

/// The number of top-level values: a parsed file's, or a stream's items.
pub export fn haus_doc_count(doc: ?*const haus_doc) usize {
    const d: *const Doc = @ptrCast(@alignCast(doc orelse return 0));
    return d.values.len;
}

/// The i-th top-level value, or NULL past the end.
pub export fn haus_doc_value(doc: ?*const haus_doc, i: usize) ?*const haus_value {
    const d: *const Doc = @ptrCast(@alignCast(doc orelse return null));
    if (i >= d.values.len) return null;
    return @ptrCast(&d.values[i]);
}

/// Parses one value (spec §6: a single document; none or several is
/// `not-one-value`). On success `*out_doc` holds it and `*out` is it.
pub export fn haus_parse(text: ?[*]const u8, len: usize, out_doc: ?*?*haus_doc, out: ?*?*const haus_value, err: ?*haus_error) c_int {
    clear(err);
    const t = input(text, len) orelse return HAUS_INVALID_ARGUMENT;
    if (out_doc == null or out == null) return HAUS_INVALID_ARGUMENT;
    const doc = Doc.create() orelse return HAUS_OUT_OF_MEMORY;
    var d: Diagnostic = .{};
    const values = parseInto(doc, t, &d, .{}) catch |e| {
        defer doc.destroy(); // a long path is in its memory
        return report(err, e, &d);
    };
    if (values.len != 1) {
        doc.destroy();
        d.set(.@"not-one-value", "expected one value, found {s}", .{if (values.len == 0) "none" else "more than one"});
        const p = haus.parser.Parser.init(allocator, allocator, t, .{}, null);
        const at = p.position(t.len);
        d.line = at.line;
        d.column = at.column;
        return report(err, error.Haus, &d);
    }
    doc.values = values;
    out_doc.?.* = @ptrCast(doc);
    out.?.* = @ptrCast(&values[0]);
    return HAUS_OK;
}

/// Parses a file: zero or more values (spec §1, §6), read with
/// haus_doc_count and haus_doc_value.
pub export fn haus_parse_all(text: ?[*]const u8, len: usize, out_doc: ?*?*haus_doc, err: ?*haus_error) c_int {
    return haus_parse_all_limits(text, len, null, out_doc, err);
}

/// haus_parse_all with the program's limits (NULL: the default ones). The
/// doc's builders apply them too.
pub export fn haus_parse_all_limits(text: ?[*]const u8, len: usize, limits: ?*const haus_limits, out_doc: ?*?*haus_doc, err: ?*haus_error) c_int {
    clear(err);
    const t = input(text, len) orelse return HAUS_INVALID_ARGUMENT;
    if (out_doc == null) return HAUS_INVALID_ARGUMENT;
    const l = limitsOf(limits) orelse return HAUS_INVALID_ARGUMENT;
    const doc = Doc.create() orelse return HAUS_OUT_OF_MEMORY;
    doc.measurer.limits = l;
    var d: Diagnostic = .{};
    doc.values = parseInto(doc, t, &d, l) catch |e| {
        defer doc.destroy(); // a long path is in its memory
        return report(err, e, &d);
    };
    out_doc.?.* = @ptrCast(doc);
    return HAUS_OK;
}

// ── reading values ───────────────────────────────────────────

/// HAUS_NUMBER … HAUS_VARIANT, HAUS_SECRET; 0 for NULL.
pub export fn haus_kind(value: ?*const haus_value) c_int {
    const v = valueOf(value) orelse return 0;
    if (isSecret(v)) return HAUS_SECRET;
    return switch (v.*) {
        .number => HAUS_NUMBER,
        .string => HAUS_STRING,
        .bytes => HAUS_BYTES,
        .array => HAUS_ARRAY,
        .record => HAUS_RECORD,
        .variant => HAUS_VARIANT,
    };
}

fn slice(s: []const u8, len: ?*usize) [*]const u8 {
    if (len) |l| l.* = s.len;
    return s.ptr;
}

/// A number's normalized literal (spec §2: `255` for `0xFF`), not
/// NUL-terminated; NULL for another kind.
pub export fn haus_number(value: ?*const haus_value, len: ?*usize) ?[*]const u8 {
    const v = valueOf(value) orelse return null;
    return if (v.* == .number) slice(v.number, len) else null;
}

/// A string's UTF-8 bytes (it may hold NUL); NULL for another kind.
pub export fn haus_string(value: ?*const haus_value, len: ?*usize) ?[*]const u8 {
    const v = valueOf(value) orelse return null;
    return if (v.* == .string) slice(v.string, len) else null;
}

/// A byte string's bytes; NULL for another kind.
pub export fn haus_bytes(value: ?*const haus_value, len: ?*usize) ?[*]const u8 {
    const v = valueOf(value) orelse return null;
    return if (v.* == .bytes) slice(v.bytes, len) else null;
}

/// The number of items of an array, fields of a record or arguments of a
/// variant; 0 for other kinds.
pub export fn haus_len(value: ?*const haus_value) usize {
    const v = valueOf(value) orelse return 0;
    if (isSecret(v)) return 0;
    return switch (v.*) {
        .array => |items| items.len,
        .record => |fields| fields.len,
        .variant => |x| x.args.len,
        else => 0,
    };
}

/// The i-th item of an array; NULL past the end or for another kind.
pub export fn haus_array_get(value: ?*const haus_value, i: usize) ?*const haus_value {
    const v = valueOf(value) orelse return null;
    if (v.* != .array or i >= v.array.len) return null;
    return @ptrCast(&v.array[i]);
}

/// The key of a record's i-th field, in the order written; NULL past the end.
pub export fn haus_record_key(value: ?*const haus_value, i: usize, len: ?*usize) ?[*]const u8 {
    const v = valueOf(value) orelse return null;
    if (v.* != .record or i >= v.record.len) return null;
    return slice(v.record[i].key, len);
}

/// The value of a record's i-th field; NULL past the end.
pub export fn haus_record_value(value: ?*const haus_value, i: usize) ?*const haus_value {
    const v = valueOf(value) orelse return null;
    if (v.* != .record or i >= v.record.len) return null;
    return @ptrCast(&v.record[i].value);
}

/// The value of the field `key`; NULL when there is none.
pub export fn haus_record_get(value: ?*const haus_value, key: ?[*]const u8, key_len: usize) ?*const haus_value {
    const v = valueOf(value) orelse return null;
    const k = input(key, key_len) orelse return null;
    if (v.* != .record) return null;
    for (v.record) |*f| if (std.mem.eql(u8, f.key, k)) return @ptrCast(&f.value);
    return null;
}

/// A variant's tag; NULL for another kind.
pub export fn haus_variant_tag(value: ?*const haus_value, len: ?*usize) ?[*]const u8 {
    const v = valueOf(value) orelse return null;
    return if (v.* == .variant and !isSecret(v)) slice(v.variant.tag, len) else null;
}

/// A variant's i-th argument (`Tag { … }` has one, the record); NULL past
/// the end.
pub export fn haus_variant_arg(value: ?*const haus_value, i: usize) ?*const haus_value {
    const v = valueOf(value) orelse return null;
    if (v.* != .variant or i >= v.variant.args.len or isSecret(v)) return null;
    return @ptrCast(&v.variant.args[i]);
}

/// The value a decoded `Secret` hides (spec §15): the one explicit call
/// that gives it out. NULL for another kind.
pub export fn haus_secret_reveal(value: ?*const haus_value) ?*const haus_value {
    const v = valueOf(value) orelse return null;
    if (!isSecret(v)) return null;
    return @ptrCast(&v.variant.args[0]);
}

/// A number as an int64_t: `not-an-integer` for one spelled with a
/// fraction or exponent, `out-of-range` beyond int64_t; HAUS_INVALID_ARGUMENT
/// for another kind.
pub export fn haus_number_int64(value: ?*const haus_value, out: ?*i64, err: ?*haus_error) c_int {
    clear(err);
    const v = valueOf(value) orelse return HAUS_INVALID_ARGUMENT;
    const o = out orelse return HAUS_INVALID_ARGUMENT;
    if (v.* != .number) return HAUS_INVALID_ARGUMENT;
    const lit = v.number;
    if (std.mem.indexOfAny(u8, lit, ".eE") != null) return failWith(err, .@"not-an-integer", "{s} is not an integer by its spelling", .{lit[0..@min(lit.len, 40)]});
    o.* = std.fmt.parseInt(i64, lit, 10) catch return failWith(err, .@"out-of-range", "{s} is outside the range of int64_t", .{lit[0..@min(lit.len, 40)]});
    return HAUS_OK;
}

/// A number as the nearest double: `out-of-range` beyond its range;
/// HAUS_INVALID_ARGUMENT for another kind.
pub export fn haus_number_double(value: ?*const haus_value, out: ?*f64, err: ?*haus_error) c_int {
    clear(err);
    const v = valueOf(value) orelse return HAUS_INVALID_ARGUMENT;
    const o = out orelse return HAUS_INVALID_ARGUMENT;
    if (v.* != .number) return HAUS_INVALID_ARGUMENT;
    const x = std.fmt.parseFloat(f64, v.number) catch return HAUS_INVALID_ARGUMENT;
    if (std.math.isInf(x)) return failWith(err, .@"out-of-range", "{s} is too large for a double", .{v.number[0..@min(v.number.len, 40)]});
    o.* = x;
    return HAUS_OK;
}

// ── building values ──────────────────────────────────────────

/// A number from a literal in any spelling (`0xFF`, `1E+05`, `1_000`),
/// normalized as the parser does (spec §2); one that isn't a literal is
/// `invalid-number`. The default number limits are checked on the
/// normalized literal (spec §7 "Values built in code", §11):
/// `number-too-long`, `exponent-too-large`.
pub export fn haus_new_number(doc: ?*haus_doc, literal: ?[*]const u8, len: usize, out: ?*?*const haus_value, err: ?*haus_error) c_int {
    clear(err);
    const d = docOf(doc) orelse return HAUS_INVALID_ARGUMENT;
    const lit = input(literal, len) orelse return HAUS_INVALID_ARGUMENT;
    const o = out orelse return HAUS_INVALID_ARGUMENT;
    var diag: Diagnostic = .{};
    const n = d.builder(&diag).number(lit) catch |e| return report(err, e, &diag);
    o.* = d.put(n.value) orelse return HAUS_OUT_OF_MEMORY;
    return HAUS_OK;
}

/// Runs a constructor of `haus.values`: HAUS_OK, or its error.
fn checked(r: haus.Error!haus.values.Built, d: *Diagnostic, err: ?*haus_error) c_int {
    _ = r catch |e| return report(err, e, d);
    return HAUS_OK;
}

/// A string, copied; one that isn't UTF-8 is `cannot-encode` (spec §11),
/// one longer than the text limit `text-too-long` (spec §7.2).
pub export fn haus_new_string(doc: ?*haus_doc, s: ?[*]const u8, len: usize, out: ?*?*const haus_value, err: ?*haus_error) c_int {
    clear(err);
    const d = docOf(doc) orelse return HAUS_INVALID_ARGUMENT;
    const text = input(s, len) orelse return HAUS_INVALID_ARGUMENT;
    const o = out orelse return HAUS_INVALID_ARGUMENT;
    var diag: Diagnostic = .{};
    const status = checked(d.builder(&diag).string(text), &diag, err);
    if (status != HAUS_OK) return status;
    const copy = d.a().dupe(u8, text) catch return HAUS_OUT_OF_MEMORY;
    o.* = d.put(.{ .string = copy }) orelse return HAUS_OUT_OF_MEMORY;
    return HAUS_OK;
}

/// A byte string, copied; `text-too-long` past the text limit (two hex
/// digits a byte, spec §7.2).
pub export fn haus_new_bytes(doc: ?*haus_doc, bytes: ?[*]const u8, len: usize, out: ?*?*const haus_value, err: ?*haus_error) c_int {
    clear(err);
    const d = docOf(doc) orelse return HAUS_INVALID_ARGUMENT;
    const b = input(bytes, len) orelse return HAUS_INVALID_ARGUMENT;
    const o = out orelse return HAUS_INVALID_ARGUMENT;
    var diag: Diagnostic = .{};
    const status = checked(d.builder(&diag).bytes(b), &diag, err);
    if (status != HAUS_OK) return status;
    const copy = d.a().dupe(u8, b) catch return HAUS_OUT_OF_MEMORY;
    o.* = d.put(.{ .bytes = copy }) orelse return HAUS_OUT_OF_MEMORY;
    return HAUS_OK;
}

/// The values of a list given to a builder: HAUS_INVALID_ARGUMENT for a
/// NULL list or item.
fn listValues(d: *Doc, list: ?[*]const ?*const haus_value, n: usize, status: *c_int) ?[]Value {
    if (n == 0) return &.{};
    const l = list orelse {
        status.* = HAUS_INVALID_ARGUMENT;
        return null;
    };
    const out = d.a().alloc(Value, n) catch {
        status.* = HAUS_OUT_OF_MEMORY;
        return null;
    };
    for (l[0..n], out) |x, *slot| slot.* = (valueOf(x) orelse {
        status.* = HAUS_INVALID_ARGUMENT;
        return null;
    }).*;
    return out;
}

/// An array of `n` values. The values are shared, not copied: they must be
/// of this doc, or of one that outlives it. Nested deeper than the depth
/// limit (`nesting-too-deep`) or written as more characters than the text
/// limit (`text-too-long`), it is refused (spec §7.2, §11).
pub export fn haus_new_array(doc: ?*haus_doc, list: ?[*]const ?*const haus_value, n: usize, out: ?*?*const haus_value, err: ?*haus_error) c_int {
    clear(err);
    const d = docOf(doc) orelse return HAUS_INVALID_ARGUMENT;
    const o = out orelse return HAUS_INVALID_ARGUMENT;
    var status: c_int = HAUS_OK;
    const xs = listValues(d, list, n, &status) orelse return status;
    const v: Value = .{ .array = xs };
    status = d.checkBuilt(v, err);
    if (status != HAUS_OK) return status;
    o.* = d.put(v) orelse return HAUS_OUT_OF_MEMORY;
    return HAUS_OK;
}

/// A record of `n` fields, in this order; keys are copied (UTF-8, or
/// `cannot-encode`), values shared; a key twice is `duplicate-key`. The
/// depth and text limits as for an array.
pub export fn haus_new_record(doc: ?*haus_doc, fields: ?[*]const haus_field, n: usize, out: ?*?*const haus_value, err: ?*haus_error) c_int {
    clear(err);
    const d = docOf(doc) orelse return HAUS_INVALID_ARGUMENT;
    const o = out orelse return HAUS_INVALID_ARGUMENT;
    if (n > 0 and fields == null) return HAUS_INVALID_ARGUMENT;
    const out_fields = d.a().alloc(haus.Field, n) catch return HAUS_OUT_OF_MEMORY;
    const keys = allocator.alloc([]const u8, n) catch return HAUS_OUT_OF_MEMORY;
    defer allocator.free(keys);
    for (0..n) |i| {
        const f = fields.?[i];
        const key = input(f.key, f.key_len) orelse return HAUS_INVALID_ARGUMENT;
        const val = valueOf(f.value) orelse return HAUS_INVALID_ARGUMENT;
        if (!std.unicode.utf8ValidateSlice(key)) return failWith(err, .@"cannot-encode", "the key of field {d} is not UTF-8", .{i});
        keys[i] = key;
        out_fields[i] = .{ .key = d.a().dupe(u8, key) catch return HAUS_OUT_OF_MEMORY, .value = val.* };
    }
    // Keys twice, found by sorting (spec §7, "Work": no hash table).
    if (haus.values.repeatedKey(allocator, keys) catch return HAUS_OUT_OF_MEMORY) |i| {
        return failWith(err, .@"duplicate-key", "the key {f} is there twice", .{haus.errors.quoted(keys[i])});
    }
    const v: Value = .{ .record = out_fields };
    const status = d.checkBuilt(v, err);
    if (status != HAUS_OK) return status;
    o.* = d.put(v) orelse return HAUS_OUT_OF_MEMORY;
    return HAUS_OK;
}

/// A variant: `tag` (`[A-Z][A-Za-z0-9_]*`, or `invalid-tag`) and `n`
/// arguments, shared. `Tag { … }` is a variant with one record argument, one
/// level with its record. The depth and text limits as for an array.
pub export fn haus_new_variant(doc: ?*haus_doc, tag: ?[*]const u8, tag_len: usize, args: ?[*]const ?*const haus_value, n: usize, out: ?*?*const haus_value, err: ?*haus_error) c_int {
    clear(err);
    const d = docOf(doc) orelse return HAUS_INVALID_ARGUMENT;
    const t = input(tag, tag_len) orelse return HAUS_INVALID_ARGUMENT;
    const o = out orelse return HAUS_INVALID_ARGUMENT;
    if (!haus.value.isTag(t)) {
        return failWith(err, .@"invalid-tag", "{f} is not a tag: [A-Z][A-Za-z0-9_]*", .{haus.errors.quoted(t)});
    }
    var status: c_int = HAUS_OK;
    const xs = listValues(d, args, n, &status) orelse return status;
    const copy = d.a().dupe(u8, t) catch return HAUS_OUT_OF_MEMORY;
    const v: Value = .{ .variant = .{ .tag = copy, .args = xs } };
    status = d.checkBuilt(v, err);
    if (status != HAUS_OK) return status;
    o.* = d.put(v) orelse return HAUS_OUT_OF_MEMORY;
    return HAUS_OK;
}

// ── writing and comparing values ─────────────────────────────

/// How `refuseSecrets` names the values it is given in a secret's place.
const Operands = union(enum) {
    /// One value: its place is `$…`.
    one,
    /// A file's or stream's values: the i-th is `$[i]…` (spec §11).
    items,
    /// The two operands of `equals` or `compare`: `$…`, and the message
    /// says which.
    pair,
    /// One value given to an encoder that isn't told to reveal secrets, and
    /// its type: what stands where that has a `Secret` is one too.
    encoder: *const Type,
};

/// Every writer, the canonical form, the hash, equality and order refuse a
/// decoded `Secret` (spec §15, "Hiding"): `cannot-encode` at the secret,
/// without the value. HAUS_OK when `vs` hold none. The walk keeps its own
/// stack (a value may be as deep as it likes here), looks at each shared
/// part once (builders share their arguments), and the place it gives is
/// that of the first way it reached the secret.
fn refuseSecrets(vs: []const Value, operands: Operands, err: ?*haus_error) c_int {
    const Step = union(enum) { root: usize, key: []const u8, index: usize, same };
    const Node = struct { value: *const Value, type: ?*const Type = null, parent: usize, step: Step };
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var nodes: std.ArrayList(Node) = .empty;
    var stack: std.ArrayList(usize) = .empty;
    var seen: std.AutoHashMapUnmanaged(*const Value, void) = .empty;
    for (vs, 0..) |*x, i| {
        nodes.append(a, .{ .value = x, .type = if (operands == .encoder) operands.encoder else null, .parent = 0, .step = .{ .root = i } }) catch return HAUS_OUT_OF_MEMORY;
        stack.append(a, i) catch return HAUS_OUT_OF_MEMORY;
    }
    std.mem.reverse(usize, stack.items);
    while (stack.pop()) |n| {
        const x = nodes.items[n].value;
        const gop = seen.getOrPut(a, x) catch return HAUS_OUT_OF_MEMORY;
        if (gop.found_existing) continue;
        const t = nodes.items[n].type;
        if (isSecret(x) or (t != null and t.?.isSecret())) {
            // The place, from the secret up to its root, written top down.
            var steps: std.ArrayList(Step) = .empty;
            var at = n;
            while (true) {
                const s = nodes.items[at].step;
                steps.append(a, s) catch return HAUS_OUT_OF_MEMORY;
                if (s == .root) break;
                at = nodes.items[at].parent;
            }
            std.mem.reverse(Step, steps.items);
            var path: std.ArrayList(u8) = .empty;
            var which: []const u8 = "";
            for (steps.items) |s| switch (s) {
                .root => |i| {
                    path.append(a, '$') catch return HAUS_OUT_OF_MEMORY;
                    switch (operands) {
                        .one, .encoder => {},
                        .items => path.print(a, "[{d}]", .{i}) catch return HAUS_OUT_OF_MEMORY,
                        .pair => which = if (i == 0) " (in the first value)" else " (in the second value)",
                    }
                },
                .index => |i| path.print(a, "[{d}]", .{i}) catch return HAUS_OUT_OF_MEMORY,
                .same => {},
                .key => |k| if (haus.value.isBareKey(k)) {
                    path.print(a, ".{s}", .{k}) catch return HAUS_OUT_OF_MEMORY;
                } else {
                    path.append(a, '[') catch return HAUS_OUT_OF_MEMORY;
                    haus.canonical_form.appendQuoted(a, &path, k) catch return HAUS_OUT_OF_MEMORY;
                    path.append(a, ']') catch return HAUS_OUT_OF_MEMORY;
                },
            };
            var d: Diagnostic = .{};
            if (operands == .encoder) {
                d.set(.@"cannot-encode", "a Secret is not written unless the encoder is told to reveal secrets (HAUS_REVEAL_SECRETS); the value is not shown", .{});
            } else d.set(.@"cannot-encode", "a Secret is not written or compared without its schema{s} (haus_encode writes it, haus_secret_reveal gives its value)", .{which});
            d.setPath(path.items);
            return report(err, error.Haus, &d);
        }
        // Pushed in reverse, so that the first part is looked at first.
        const first = nodes.items.len;
        switch (x.*) {
            .array => |items| for (items, 0..) |*y, i| nodes.append(a, .{ .value = y, .type = partType(t, .item), .parent = n, .step = .{ .index = i } }) catch return HAUS_OUT_OF_MEMORY,
            .record => |fields| for (fields) |*f| nodes.append(a, .{ .value = &f.value, .type = partType(t, .{ .key = f.key }), .parent = n, .step = .{ .key = f.key } }) catch return HAUS_OUT_OF_MEMORY,
            .variant => |w| for (w.args, 0..) |*y, i| {
                // A record payload is at the variant's place (spec §15).
                const step: Step = if (w.args.len == 1 and y.* == .record) .same else .{ .index = i };
                nodes.append(a, .{ .value = y, .type = partType(t, .{ .argument = .{ .tag = w.tag, .index = i } }), .parent = n, .step = step }) catch return HAUS_OUT_OF_MEMORY;
            },
            else => {},
        }
        var k = nodes.items.len;
        while (k > first) {
            k -= 1;
            stack.append(a, k) catch return HAUS_OUT_OF_MEMORY;
        }
    }
    return HAUS_OK;
}

fn partType(t: ?*const Type, part: Type.Part) ?*const Type {
    return if (t) |x| x.ofPart(part) else null;
}

/// `refuseSecrets`' status when it isn't HAUS_OK.
fn noSecrets(vs: []const Value, operands: Operands, err: ?*haus_error) ?c_int {
    const status = refuseSecrets(vs, operands, err);
    return if (status == HAUS_OK) null else status;
}

/// How a value of a doc is written. It met the limits it was built or
/// parsed with, so no writer refuses it but the pretty layout, for the
/// length of its text (spec §7.2, "Reading back").
fn writeOptions(d: *Diagnostic, pretty: bool) haus.canonical_form.WriteOptions {
    const max = std.math.maxInt(u32);
    const defaults: haus.Limits = .{};
    return .{ .diagnostic = d, .limits = .{
        .max_depth = haus.Limits.supported_depth,
        .max_number_length = max,
        .max_exponent = max,
        .max_text_length = if (pretty) defaults.max_text_length else std.math.maxInt(u64),
    } };
}

/// One value in a layout (spec §11), without a line break after it.
pub export fn haus_stringify(value: ?*const haus_value, layout: c_int, indent: c_int, width: c_int, out: ?*?[*]u8, out_len: ?*usize, err: ?*haus_error) c_int {
    clear(err);
    const v = valueOf(value) orelse return HAUS_INVALID_ARGUMENT;
    if (out == null or out_len == null) return HAUS_INVALID_ARGUMENT;
    var options = layoutOf(layout, indent, width, false) orelse return HAUS_INVALID_ARGUMENT;
    if (noSecrets(v[0..1], .one, err)) |status| return status;
    var d: Diagnostic = .{};
    options.write = writeOptions(&d, options.layout == .pretty);
    const text = haus.stringify(allocator, v.*, options) catch |e| return reportText(err, e, &d);
    return give(text, out, out_len);
}

/// The top-level values of a doc as a file (spec §6, §11); with HAUS_STREAM
/// or'ed into `layout`, as a stream: a comma after every value, a single
/// one too.
pub export fn haus_stringify_doc(doc: ?*const haus_doc, layout: c_int, indent: c_int, width: c_int, out: ?*?[*]u8, out_len: ?*usize, err: ?*haus_error) c_int {
    clear(err);
    const dc: *const Doc = @ptrCast(@alignCast(doc orelse return HAUS_INVALID_ARGUMENT));
    if (out == null or out_len == null) return HAUS_INVALID_ARGUMENT;
    var options = layoutOf(layout, indent, width, true) orelse return HAUS_INVALID_ARGUMENT;
    if (noSecrets(dc.values, .items, err)) |status| return status;
    var d: Diagnostic = .{};
    options.write = writeOptions(&d, options.layout == .pretty);
    const text = haus.stringifyAll(allocator, dc.values, options) catch |e| return reportText(err, e, &d);
    return give(text, out, out_len);
}

/// A value's canonical form (spec §12), without a line break.
pub export fn haus_value_canonical(value: ?*const haus_value, out: ?*?[*]u8, out_len: ?*usize, err: ?*haus_error) c_int {
    clear(err);
    const v = valueOf(value) orelse return HAUS_INVALID_ARGUMENT;
    if (out == null or out_len == null) return HAUS_INVALID_ARGUMENT;
    if (noSecrets(v[0..1], .one, err)) |status| return status;
    var d: Diagnostic = .{};
    const text = haus.canonical(allocator, v.*, writeOptions(&d, false)) catch |e| return report(err, e, &d);
    return give(text, out, out_len);
}

/// A value's hash (spec §12): 64 lowercase hex digits and a NUL.
pub export fn haus_value_hash(value: ?*const haus_value, out: ?*[65]u8, err: ?*haus_error) c_int {
    clear(err);
    const v = valueOf(value) orelse return HAUS_INVALID_ARGUMENT;
    const o = out orelse return HAUS_INVALID_ARGUMENT;
    if (noSecrets(v[0..1], .one, err)) |status| return status;
    var d: Diagnostic = .{};
    const h = haus.hash(allocator, v.*, writeOptions(&d, false)) catch |e| return report(err, e, &d);
    @memcpy(o[0..64], &h);
    o[64] = 0;
    return HAUS_OK;
}

/// Whether two values are equal (spec §2): `*out` is 1 or 0.
pub export fn haus_value_equals(a: ?*const haus_value, b: ?*const haus_value, out: ?*c_int, err: ?*haus_error) c_int {
    clear(err);
    const x = valueOf(a) orelse return HAUS_INVALID_ARGUMENT;
    const y = valueOf(b) orelse return HAUS_INVALID_ARGUMENT;
    const o = out orelse return HAUS_INVALID_ARGUMENT;
    if (noSecrets(&.{ x.*, y.* }, .pair, err)) |status| return status;
    var d: Diagnostic = .{};
    o.* = @intFromBool(haus.equals(allocator, x.*, y.*, writeOptions(&d, false)) catch |e| return report(err, e, &d));
    return HAUS_OK;
}

/// The order of two values (spec §12, by their canonical bytes): `*out`
/// is -1, 0 or 1.
pub export fn haus_value_compare(a: ?*const haus_value, b: ?*const haus_value, out: ?*c_int, err: ?*haus_error) c_int {
    clear(err);
    const x = valueOf(a) orelse return HAUS_INVALID_ARGUMENT;
    const y = valueOf(b) orelse return HAUS_INVALID_ARGUMENT;
    const o = out orelse return HAUS_INVALID_ARGUMENT;
    if (noSecrets(&.{ x.*, y.* }, .pair, err)) |status| return status;
    var d: Diagnostic = .{};
    o.* = switch (haus.compare(allocator, x.*, y.*, writeOptions(&d, false)) catch |e| return report(err, e, &d)) {
        .lt => -1,
        .eq => 0,
        .gt => 1,
    };
    return HAUS_OK;
}

// ── writing in pieces (spec §7.1) ────────────────────────────

/// Takes the next piece of a text; 0 to go on, another value to stop
/// (HAUS_STOPPED).
pub const haus_write = *const fn (context: ?*anyopaque, bytes: [*]const u8, len: usize) callconv(.c) c_int;

/// A writer whose text goes to the program's function.
const Sink = struct {
    writer: std.Io.Writer,
    buffer: [4096]u8 = undefined,
    write: haus_write,
    context: ?*anyopaque,

    fn give(s: *const Sink, bytes: []const u8) std.Io.Writer.Error!void {
        if (bytes.len > 0 and s.write(s.context, bytes.ptr, bytes.len) != 0) return error.WriteFailed;
    }

    fn drain(w: *std.Io.Writer, data: []const []const u8, splat: usize) std.Io.Writer.Error!usize {
        const s: *Sink = @alignCast(@fieldParentPtr("writer", w));
        const held = w.buffered();
        w.end = 0;
        try s.give(held);
        var n: usize = 0;
        for (data[0 .. data.len - 1]) |bytes| {
            try s.give(bytes);
            n += bytes.len;
        }
        const last = data[data.len - 1];
        for (0..splat) |_| try s.give(last);
        return n + splat * last.len;
    }
};

/// Runs a writer of the library into the program's function. What was
/// written before a mistake was found is given too.
fn intoSink(write: ?haus_write, context: ?*anyopaque, err: ?*haus_error, comptime f: anytype, args: anytype) c_int {
    var sink: Sink = .{ .writer = undefined, .write = write orelse return HAUS_INVALID_ARGUMENT, .context = context };
    sink.writer = .{ .vtable = &.{ .drain = Sink.drain }, .buffer = &sink.buffer };
    var d: Diagnostic = .{};
    const r: haus.write.FormatError!void = @call(.auto, f, .{ &sink.writer, &d } ++ args);
    r catch |e| switch (e) {
        error.WriteFailed => return HAUS_STOPPED,
        error.Configuration => return HAUS_INVALID_ARGUMENT,
        error.Haus, error.OutOfMemory => |x| {
            sink.writer.flush() catch {};
            return report(err, x, &d);
        },
    };
    sink.writer.flush() catch return HAUS_STOPPED;
    return HAUS_OK;
}

/// haus_canonical in pieces.
pub export fn haus_canonical_to(text: ?[*]const u8, len: usize, write: ?haus_write, context: ?*anyopaque, err: ?*haus_error) c_int {
    clear(err);
    const t = input(text, len) orelse return HAUS_INVALID_ARGUMENT;
    return intoSink(write, context, err, struct {
        fn f(w: *std.Io.Writer, d: *Diagnostic, s: []const u8) haus.write.FormatError!void {
            const parsed = try haus.parseAll(allocator, s, .{ .diagnostic = d });
            defer parsed.deinit();
            for (parsed.value) |v| {
                try haus.canonical_form.canonicalTo(allocator, w, v, .{ .diagnostic = d });
                try w.writeByte('\n');
            }
        }
    }.f, .{t});
}

/// haus_format in pieces.
pub export fn haus_format_to(text: ?[*]const u8, len: usize, layout: c_int, indent: c_int, width: c_int, write: ?haus_write, context: ?*anyopaque, err: ?*haus_error) c_int {
    clear(err);
    const t = input(text, len) orelse return HAUS_INVALID_ARGUMENT;
    const options = layoutOf(layout, indent, width, true) orelse return HAUS_INVALID_ARGUMENT;
    return intoSink(write, context, err, struct {
        fn f(w: *std.Io.Writer, d: *Diagnostic, s: []const u8, o: haus.FormatOptions) haus.write.FormatError!void {
            var with = o;
            with.write.diagnostic = d;
            try haus.formatTo(allocator, w, s, with);
        }
    }.f, .{ t, options });
}

/// haus_stringify in pieces.
pub export fn haus_stringify_to(value: ?*const haus_value, layout: c_int, indent: c_int, width: c_int, write: ?haus_write, context: ?*anyopaque, err: ?*haus_error) c_int {
    clear(err);
    const v = valueOf(value) orelse return HAUS_INVALID_ARGUMENT;
    const options = layoutOf(layout, indent, width, false) orelse return HAUS_INVALID_ARGUMENT;
    if (noSecrets(v[0..1], .one, err)) |status| return status;
    return intoSink(write, context, err, struct {
        fn f(w: *std.Io.Writer, d: *Diagnostic, x: Value, o: haus.FormatOptions) haus.write.FormatError!void {
            var with = o;
            with.write = writeOptions(d, o.layout == .pretty);
            try haus.stringifyTo(allocator, w, x, with);
        }
    }.f, .{ v.*, options });
}

/// haus_stringify_doc in pieces.
pub export fn haus_stringify_doc_to(doc: ?*const haus_doc, layout: c_int, indent: c_int, width: c_int, write: ?haus_write, context: ?*anyopaque, err: ?*haus_error) c_int {
    clear(err);
    const dc: *const Doc = @ptrCast(@alignCast(doc orelse return HAUS_INVALID_ARGUMENT));
    const options = layoutOf(layout, indent, width, true) orelse return HAUS_INVALID_ARGUMENT;
    if (noSecrets(dc.values, .items, err)) |status| return status;
    return intoSink(write, context, err, struct {
        fn f(w: *std.Io.Writer, d: *Diagnostic, xs: []const Value, o: haus.FormatOptions) haus.write.FormatError!void {
            var with = o;
            with.write = writeOptions(d, o.layout == .pretty);
            try haus.stringifyAllTo(allocator, w, xs, with);
        }
    }.f, .{ dc.values, options });
}

/// haus_value_canonical in pieces.
pub export fn haus_value_canonical_to(value: ?*const haus_value, write: ?haus_write, context: ?*anyopaque, err: ?*haus_error) c_int {
    clear(err);
    const v = valueOf(value) orelse return HAUS_INVALID_ARGUMENT;
    if (noSecrets(v[0..1], .one, err)) |status| return status;
    return intoSink(write, context, err, struct {
        fn f(w: *std.Io.Writer, d: *Diagnostic, x: Value) haus.write.FormatError!void {
            try haus.canonical_form.canonicalTo(allocator, w, x, writeOptions(d, false));
        }
    }.f, .{v.*});
}

// ── JSON without a schema (spec §16.1, §16.2) ────────────────

fn newDocWith(out_doc: ?*?*haus_doc, out: ?*?*const haus_value, comptime f: anytype, args: anytype, err: ?*haus_error) c_int {
    if (out_doc == null or out == null) return HAUS_INVALID_ARGUMENT;
    const doc = Doc.create() orelse return HAUS_OUT_OF_MEMORY;
    var d: Diagnostic = .{};
    const v = @call(.auto, f, .{ doc, &d } ++ args) catch |e| {
        defer doc.destroy(); // a long path is in its memory
        return report(err, e, &d);
    };
    const p = doc.put(v) orelse {
        doc.destroy();
        return HAUS_OUT_OF_MEMORY;
    };
    out_doc.?.* = @ptrCast(doc);
    out.?.* = p;
    return HAUS_OK;
}

fn importJson(doc: *Doc, d: *Diagnostic, text: []const u8) haus.Error!Value {
    return haus.json.importJson(doc.a(), allocator, text, .{ .diagnostic = d });
}

fn fromHausJson(doc: *Doc, d: *Diagnostic, text: []const u8) haus.Error!Value {
    return haus.json.fromHausJson(doc.a(), allocator, text, .{ .diagnostic = d });
}

/// Imports plain JSON as a haus value (spec §16.1).
pub export fn haus_import_json(json: ?[*]const u8, len: usize, out_doc: ?*?*haus_doc, out: ?*?*const haus_value, err: ?*haus_error) c_int {
    clear(err);
    const j = input(json, len) orelse return HAUS_INVALID_ARGUMENT;
    return newDocWith(out_doc, out, importJson, .{j}, err);
}

/// Reads self-describing JSON (spec §16.2).
pub export fn haus_from_haus_json(json: ?[*]const u8, len: usize, out_doc: ?*?*haus_doc, out: ?*?*const haus_value, err: ?*haus_error) c_int {
    clear(err);
    const j = input(json, len) orelse return HAUS_INVALID_ARGUMENT;
    return newDocWith(out_doc, out, fromHausJson, .{j}, err);
}

/// Writes a value as self-describing JSON (spec §16.2).
pub export fn haus_to_haus_json(value: ?*const haus_value, out: ?*?[*]u8, out_len: ?*usize, err: ?*haus_error) c_int {
    clear(err);
    const v = valueOf(value) orelse return HAUS_INVALID_ARGUMENT;
    if (out == null or out_len == null) return HAUS_INVALID_ARGUMENT;
    if (noSecrets(v[0..1], .one, err)) |status| return status;
    var d: Diagnostic = .{};
    const text = haus.json.toHausJson(allocator, v.*, writeOptions(&d, false)) catch |e| return report(err, e, &d);
    return give(text, out, out_len);
}

// ── schemas ──────────────────────────────────────────────────

const SchemaHandle = struct {
    schema: *haus.schema.Schema,
    build: ?*haus.packages.Build = null,
    arena: std.heap.ArenaAllocator,

    fn destroy(h: *SchemaHandle) void {
        if (h.build) |b| b.deinit() else h.schema.deinit();
        h.arena.deinit();
        allocator.destroy(h);
    }
};

fn schemaOf(h: ?*const haus_schema) ?*const SchemaHandle {
    return @ptrCast(@alignCast(h));
}

/// Loads a schema file from text (spec §14). It can import the standard
/// modules only, std/time and std/uuid (`import-unavailable` otherwise: use
/// haus_schema_build for packages and files). Its types' ids start with
/// `./schema#` (spec §13.3, a schema given as text).
pub export fn haus_schema_load(text: ?[*]const u8, len: usize, out: ?*?*haus_schema, err: ?*haus_error) c_int {
    clear(err);
    const t = input(text, len) orelse return HAUS_INVALID_ARGUMENT;
    const o = out orelse return HAUS_INVALID_ARGUMENT;
    const h = allocator.create(SchemaHandle) catch return HAUS_OUT_OF_MEMORY;
    var d: Diagnostic = .{};
    const s = haus.schema.load(allocator, t, .{ .diagnostic = &d }) catch |e| {
        allocator.destroy(h);
        return reportSchema(err, e, &d);
    };
    h.* = .{ .schema = s, .arena = .init(allocator) };
    o.* = @ptrCast(h);
    return HAUS_OK;
}

fn span(p: ?[*:0]const u8) ?[]const u8 {
    return if (p) |x| std.mem.span(x) else null;
}

/// What is wrong with a program's options.
const OptionError = error{ OutOfMemory, InvalidArgument };

/// The `n` items at `list`, which is NULL only for none.
fn itemsOf(comptime T: type, list: ?[*]const T, n: usize) OptionError![]const T {
    if (n == 0) return &.{};
    return (list orelse return error.InvalidArgument)[0..n];
}

fn copyOf(arena: std.mem.Allocator, bytes: ?[*]const u8, len: usize) OptionError![]const u8 {
    return arena.dupe(u8, input(bytes, len) orelse return error.InvalidArgument);
}

fn copyOfZ(arena: std.mem.Allocator, text: ?[*:0]const u8) OptionError![]const u8 {
    return arena.dupe(u8, span(text) orelse return error.InvalidArgument);
}

fn paths(arena: std.mem.Allocator, list: ?[*]const ?[*:0]const u8, n: usize) OptionError![]const []const u8 {
    const all = try itemsOf(?[*:0]const u8, list, n);
    const out = try arena.alloc([]const u8, all.len);
    for (all, out) |p, *slot| slot.* = try copyOfZ(arena, p);
    return out;
}

/// The options of a build, copied into `arena`: the build keeps the trees
/// and the values.
fn buildOptions(arena: std.mem.Allocator, o: haus_build_options) OptionError!haus.packages.Options {
    for (o.reserved) |x| if (x != null) return error.InvalidArgument;
    const trees = try itemsOf(haus_package_tree, o.trees, o.trees_len);
    const tree_list = try arena.alloc(haus.packages.Tree, trees.len);
    for (trees, tree_list) |t, *slot| {
        const all = try itemsOf(haus_package_file, t.files, t.files_len);
        const list = try arena.alloc(haus.packages.Tree.File, all.len);
        for (all, list) |f, *x| x.* = .{ .name = try copyOfZ(arena, f.name), .bytes = try copyOf(arena, f.bytes, f.len) };
        slot.* = .{ .shown = if (t.shown == null) "tree" else try copyOfZ(arena, t.shown), .source = .{ .files = list } };
    }
    const values = try itemsOf(haus_package_value, o.values, o.values_len);
    const value_list = try arena.alloc(*const haus.Package, values.len);
    for (values, value_list) |v, *slot| {
        const p = try arena.create(haus.Package);
        p.* = .make(try copyOf(arena, v.manifest, v.manifest_len), try copyOf(arena, v.schema, v.schema_len));
        slot.* = p;
    }
    return .{
        .packages = try paths(arena, o.packages, o.packages_len),
        .folders = try paths(arena, o.folders, o.folders_len),
        .trees = tree_list,
        .values = value_list,
        .root = if (o.root == null) null else try copyOfZ(arena, o.root),
    };
}

/// Builds the schema of the schema file at `entry` (a path) with what it
/// imports (spec §13.3): packages given by directory, by folder, or as
/// trees of files in memory, the build's root. `options`
/// may be NULL. A mistake is HAUS_SCHEMA_ERROR, with paths relative to the
/// root in its message.
pub export fn haus_schema_build(entry: ?[*:0]const u8, options: ?*const haus_build_options, out: ?*?*haus_schema, err: ?*haus_error) c_int {
    clear(err);
    const e = span(entry) orelse return HAUS_INVALID_ARGUMENT;
    const o = out orelse return HAUS_INVALID_ARGUMENT;
    const h = allocator.create(SchemaHandle) catch return HAUS_OUT_OF_MEMORY;
    h.* = .{ .schema = undefined, .arena = .init(allocator) };
    var built = false;
    defer if (!built) {
        h.arena.deinit();
        allocator.destroy(h);
    };
    var opts = buildOptions(h.arena.allocator(), if (options) |p| p.* else .{}) catch |x| return switch (x) {
        error.OutOfMemory => HAUS_OUT_OF_MEMORY,
        error.InvalidArgument => HAUS_INVALID_ARGUMENT,
    };
    // A single-threaded Io of the call's own: files are read only here.
    var threaded: std.Io.Threaded = .init_single_threaded;
    defer threaded.deinit();
    var d: Diagnostic = .{};
    opts.diagnostic = &d;
    const b = haus.packages.build(allocator, threaded.io(), e, opts) catch |x| return reportSchema(err, x, &d);
    // The diagnostic is this call's.
    b.options.diagnostic = null;
    built = true;
    h.build = b;
    h.schema = b.root;
    o.* = @ptrCast(h);
    return HAUS_OK;
}

/// Frees a schema; its types go with it.
pub export fn haus_schema_free(schema: ?*haus_schema) void {
    const h: *SchemaHandle = @ptrCast(@alignCast(schema orelse return));
    h.destroy();
}

/// The number of warnings about the schema file (spec §14:
/// `unknown-attribute`, `deprecated`, `no-json-form`).
pub export fn haus_schema_warning_count(schema: ?*const haus_schema) usize {
    const h = schemaOf(schema) orelse return 0;
    return h.schema.warnings.len;
}

/// How many more warnings the file has than the 200 kept of a schema.
pub export fn haus_schema_warnings_left_out(schema: ?*const haus_schema) u64 {
    const h = schemaOf(schema) orelse return 0;
    return h.schema.warnings_left_out;
}

/// The i-th warning: its code, line and column in `out` (no message, no path).
pub export fn haus_schema_warning(schema: ?*const haus_schema, i: usize, out: ?*haus_error) c_int {
    clear(out);
    const h = schemaOf(schema) orelse return HAUS_INVALID_ARGUMENT;
    const o = out orelse return HAUS_INVALID_ARGUMENT;
    if (i >= h.schema.warnings.len) return HAUS_INVALID_ARGUMENT;
    const w = h.schema.warnings[i];
    copyZ(&o.code, w.code.name());
    o.line = w.line;
    o.column = w.column;
    return HAUS_OK;
}

/// A type the schema file defines (not a prelude or imported one) and that
/// takes no parameters; NULL otherwise. Borrowed from the schema.
pub export fn haus_schema_type(schema: ?*const haus_schema, name: ?[*:0]const u8) ?*const haus_type {
    const h = schemaOf(schema) orelse return null;
    const def = h.schema.get(span(name) orelse return null) orelse return null;
    if (def.params.len > 0) return null;
    return @ptrCast(def);
}

/// A type's id (spec §13.3, "Identity"), not NUL-terminated.
pub export fn haus_type_id(t: ?*const haus_type, len: ?*usize) ?[*]const u8 {
    const def = defOf(t) orelse return null;
    return slice(def.id, len);
}

/// Whether a type is a `Stream a` (spec §14): 1 or 0.
pub export fn haus_type_is_stream(t: ?*const haus_type) c_int {
    const def = defOf(t) orelse return 0;
    return @intFromBool(def.stream);
}

/// The value a decoded result is, in a new doc.
/// The tag that marks a decoded `Secret` (spec §15, "Secrets"): not a tag,
/// told apart by its address. Every writer refuses it (`refuseSecrets`,
/// `cannot-encode`); `haus_secret_reveal` gives out the value.
const secret_tag: []const u8 = "<redacted>";

fn isSecret(v: *const Value) bool {
    return v.* == .variant and v.variant.tag.ptr == secret_tag.ptr;
}

/// A decoded result as values, each `Secret` as a secret handle.
fn cValue(arena: std.mem.Allocator, d: Decoded) haus.Error!Value {
    return switch (d) {
        .secret => |s| .{ .variant = .{ .tag = secret_tag, .args = try arena.dupe(Value, &.{try cValue(arena, s.reveal())}) } },
        .array => |xs| blk: {
            const out = try arena.alloc(Value, xs.len);
            for (xs, out) |x, *slot| slot.* = try cValue(arena, x);
            break :blk .{ .array = out };
        },
        .map, .record => |entries| blk: {
            const out = try arena.alloc(haus.Field, entries.len);
            for (entries, out) |e, *slot| slot.* = .{ .key = e.key, .value = try cValue(arena, e.value) };
            break :blk .{ .record = out };
        },
        .variant => |t| blk: {
            const out = try arena.alloc(Value, t.args.len);
            for (t.args, out) |x, *slot| slot.* = try cValue(arena, x);
            break :blk .{ .variant = .{ .tag = t.tag, .args = out } };
        },
        // A codec's host value: what its codec encodes it to, any secret
        // in it as a secret handle.
        .host => cValue(arena, try haus.decoding.lower(arena, d, null)),
        else => haus.decoding.toValue(arena, d, null),
    };
}

fn decodedDoc(doc: *Doc, decoded: Decoded, out_doc: ?*?*haus_doc, out: ?*?*const haus_value, err: ?*haus_error) c_int {
    var d: Diagnostic = .{};
    const v = cValue(doc.a(), decoded) catch |e| {
        defer doc.destroy(); // a long path is in its memory
        return report(err, e, &d);
    };
    const p = doc.put(v) orelse {
        doc.destroy();
        return HAUS_OUT_OF_MEMORY;
    };
    out_doc.?.* = @ptrCast(doc);
    out.?.* = p;
    return HAUS_OK;
}

/// Decodes a value with a type (spec §15): the result is the value the
/// type accepts, as its decoding has it (fields an open record doesn't
/// list left out, floats in the one spelling of §15, `-0` as `0` for an
/// integer, a `Secret` as a HAUS_SECRET value). The result may share parts with
/// `value`: free its doc after this one. A `Stream` type is
/// HAUS_INVALID_ARGUMENT (use haus_decode_text or a typed stream).
pub export fn haus_decode(t: ?*const haus_type, value: ?*const haus_value, out_doc: ?*?*haus_doc, out: ?*?*const haus_value, err: ?*haus_error) c_int {
    clear(err);
    const def = defOf(t) orelse return HAUS_INVALID_ARGUMENT;
    const v = valueOf(value) orelse return HAUS_INVALID_ARGUMENT;
    if (out_doc == null or out == null or def.stream) return HAUS_INVALID_ARGUMENT;
    const doc = Doc.create() orelse return HAUS_OUT_OF_MEMORY;
    var d: Diagnostic = .{};
    const decoded = haus.decoding.decode(doc.a(), def, v.*, .{ .diagnostic = &d }) catch |e| {
        defer doc.destroy(); // a long path is in its memory
        return report(err, e, &d);
    };
    return decodedDoc(doc, decoded, out_doc, out, err);
}

/// Decodes a haus text with a type: one value (`not-one-value` at `$`
/// otherwise), or every value of a `Stream` type, as an array of the items
/// (errors at `$[i]`).
pub export fn haus_decode_text(t: ?*const haus_type, text: ?[*]const u8, len: usize, out_doc: ?*?*haus_doc, out: ?*?*const haus_value, err: ?*haus_error) c_int {
    clear(err);
    const def = defOf(t) orelse return HAUS_INVALID_ARGUMENT;
    const s = input(text, len) orelse return HAUS_INVALID_ARGUMENT;
    if (out_doc == null or out == null) return HAUS_INVALID_ARGUMENT;
    const doc = Doc.create() orelse return HAUS_OUT_OF_MEMORY;
    var d: Diagnostic = .{};
    const decoded = haus.decoding.decodeText(allocator, doc.a(), def, s, .{ .diagnostic = &d }) catch |e| {
        defer doc.destroy(); // a long path is in its memory
        return report(err, e, &d);
    };
    return decodedDoc(doc, decoded, out_doc, out, err);
}

/// The encoders' flags (`HAUS_REVEAL_SECRETS`), or null for a bit this
/// binding doesn't define.
fn revealFlag(flags: c_int) ?bool {
    if (flags & ~HAUS_REVEAL_SECRETS != 0) return null;
    return flags & HAUS_REVEAL_SECRETS != 0;
}

/// `v` with each secret handle (a decoded `Secret`, HAUS_SECRET) replaced
/// by the value it holds, for an encoder: the type says again where the
/// secrets are, and the encoder refuses or writes them.
fn unwrapSecrets(arena: std.mem.Allocator, v: *const Value) std.mem.Allocator.Error!Value {
    if (isSecret(v)) return unwrapSecrets(arena, &v.variant.args[0]);
    return switch (v.*) {
        .array => |xs| blk: {
            const out = try arena.alloc(Value, xs.len);
            for (xs, out) |*x, *slot| slot.* = try unwrapSecrets(arena, x);
            break :blk .{ .array = out };
        },
        .record => |fs| blk: {
            const out = try arena.alloc(haus.Field, fs.len);
            for (fs, out) |*f, *slot| slot.* = .{ .key = f.key, .value = try unwrapSecrets(arena, &f.value) };
            break :blk .{ .record = out };
        },
        .variant => |x| blk: {
            const out = try arena.alloc(Value, x.args.len);
            for (x.args, out) |*a, *slot| slot.* = try unwrapSecrets(arena, a);
            break :blk .{ .variant = .{ .tag = x.tag, .args = out } };
        },
        else => v.*,
    };
}

/// The error of decoding a value that is to be encoded: `cannot-encode` at
/// its place, but for one of a `Secret`, of the depth, or a field that a
/// closed record doesn't list. What a HAUS_SECRET
/// value (`secret`) held isn't shown, wherever the program put it.
fn reportEncode(err: ?*haus_error, e: haus.Error, d: *Diagnostic, secret: bool) c_int {
    if (e == error.Haus and d.code != .@"invalid-secret" and d.code != .@"nesting-too-deep") {
        const code = haus.decoding.encodeCode(d.code);
        var inner: Diagnostic = .{};
        if (secret) {
            inner.set(code, "the value can't be written with this type ({s}; it holds a Secret, so no more is shown)", .{d.code.name()});
        } else inner.set(code, "the value can't be written with this type: {s}", .{d.message()});
        inner.keepPath(d.path());
        return report(err, e, &inner);
    }
    return report(err, e, d);
}

/// Encodes a value built in code with a type (spec §15): the value the
/// type accepts, checked against it and against the limits; one the type
/// doesn't accept is `cannot-encode` at its place (`unknown-field` at a field
/// that a closed record doesn't list, `invalid-secret` inside a `Secret`). It is written as decoding has it (haus_decode). A value at
/// a `Secret`'s place is refused (`cannot-encode` at the secret, spec §15
/// "Encoding a secret") unless `flags` has HAUS_REVEAL_SECRETS.
pub export fn haus_encode(t: ?*const haus_type, value: ?*const haus_value, flags: c_int, out_doc: ?*?*haus_doc, out: ?*?*const haus_value, err: ?*haus_error) c_int {
    return haus_encode_limits(t, value, flags, null, out_doc, out, err);
}

/// haus_encode with the program's limits (NULL: the default ones). The
/// doc's builders apply them too.
pub export fn haus_encode_limits(t: ?*const haus_type, value: ?*const haus_value, flags: c_int, limits: ?*const haus_limits, out_doc: ?*?*haus_doc, out: ?*?*const haus_value, err: ?*haus_error) c_int {
    clear(err);
    const def = defOf(t) orelse return HAUS_INVALID_ARGUMENT;
    const v0 = valueOf(value) orelse return HAUS_INVALID_ARGUMENT;
    const reveal = revealFlag(flags) orelse return HAUS_INVALID_ARGUMENT;
    const l = limitsOf(limits) orelse return HAUS_INVALID_ARGUMENT;
    if (out_doc == null or out == null or def.stream) return HAUS_INVALID_ARGUMENT;
    if (!reveal) if (noSecrets(v0[0..1], .{ .encoder = &def.node }, err)) |status| return status;
    var d: Diagnostic = .{};
    haus.checkLimits(l, &d) catch |e| return report(err, e, &d);
    const doc = Doc.create() orelse return HAUS_OUT_OF_MEMORY;
    doc.measurer.limits = l;
    const v = unwrapSecrets(doc.a(), v0) catch {
        doc.destroy();
        return HAUS_OUT_OF_MEMORY;
    };
    // A value the type accepts decodes; what it decodes to is written.
    const decoded = haus.decoding.decode(doc.a(), def, v, .{ .diagnostic = &d, .limits = l }) catch |e| {
        defer doc.destroy(); // a long path is in its memory
        return reportEncode(err, e, &d, reveal and refuseSecrets(v0[0..1], .one, null) != HAUS_OK);
    };
    const encoded = haus.decoding.encode(doc.a(), def, decoded, .{ .diagnostic = &d, .reveal_secrets = reveal, .limits = l }) catch |e| {
        defer doc.destroy(); // a long path is in its memory
        return report(err, e, &d);
    };
    const p = doc.put(encoded) orelse {
        doc.destroy();
        return HAUS_OUT_OF_MEMORY;
    };
    out_doc.?.* = @ptrCast(doc);
    out.?.* = p;
    return HAUS_OK;
}

comptime {
    // HAUS_CHECK_MAX_ERRORS in include/haus.h.
    std.debug.assert(haus.decoding.CheckOptions.default_max_errors == 200);
    // HAUS_CHECK_MAX_HINTS.
    std.debug.assert(haus.decoding.CheckOptions.default_max_hints == 200);
}

const Issues = struct {
    arena: std.heap.ArenaAllocator,
    list: []const haus.decoding.Issue,
    stopped: bool,
    hints_left_out: u64 = 0,
};

/// Checks a text against a type as a tool does (spec §14): the hints
/// (`unlisted-field`, `unlisted-tag`, `deprecated`) and every error
/// (spec §14, "Every error"), in `*out`, in the order of their places in
/// the text. At most `HAUS_CHECK_MAX_ERRORS` errors in the whole check
/// (`haus_issues_stopped`). HAUS_OK when the check ran, whatever it found.
pub export fn haus_check_text(t: ?*const haus_type, text: ?[*]const u8, len: usize, out: ?*?*haus_issues, err: ?*haus_error) c_int {
    return checkText(t, text, len, out, err, false);
}

/// `haus_check_text` that stops at the first error: the hints found
/// before it, and that error.
pub export fn haus_check_text_first(t: ?*const haus_type, text: ?[*]const u8, len: usize, out: ?*?*haus_issues, err: ?*haus_error) c_int {
    return checkText(t, text, len, out, err, true);
}

fn checkText(t: ?*const haus_type, text: ?[*]const u8, len: usize, out: ?*?*haus_issues, err: ?*haus_error, first: bool) c_int {
    clear(err);
    const def = defOf(t) orelse return HAUS_INVALID_ARGUMENT;
    const s = input(text, len) orelse return HAUS_INVALID_ARGUMENT;
    const o = out orelse return HAUS_INVALID_ARGUMENT;
    const h = allocator.create(Issues) catch return HAUS_OUT_OF_MEMORY;
    h.* = .{ .arena = .init(allocator), .list = &.{}, .stopped = false };
    const found = haus.decoding.checkReport(allocator, h.arena.allocator(), def, s, .{ .first = first }) catch {
        h.arena.deinit();
        allocator.destroy(h);
        return HAUS_OUT_OF_MEMORY;
    };
    h.list = found.issues;
    h.stopped = found.stopped;
    h.hints_left_out = found.hints_left_out;
    o.* = @ptrCast(h);
    return HAUS_OK;
}

pub export fn haus_issues_count(issues: ?*const haus_issues) usize {
    const h: *const Issues = @ptrCast(@alignCast(issues orelse return 0));
    return h.list.len;
}

/// 1 when the check stopped at `HAUS_CHECK_MAX_ERRORS` errors: the rest of the text was not checked. 0 otherwise.
pub export fn haus_issues_stopped(issues: ?*const haus_issues) c_int {
    const h: *const Issues = @ptrCast(@alignCast(issues orelse return 0));
    return @intFromBool(h.stopped);
}

/// The hints found past `HAUS_CHECK_MAX_HINTS` and not reported (spec §14,
/// `schema.check.hints-cap`); 0 for NULL.
pub export fn haus_issues_hints_left_out(issues: ?*const haus_issues) u64 {
    const h: *const Issues = @ptrCast(@alignCast(issues orelse return 0));
    return h.hints_left_out;
}

/// The i-th issue; its strings are borrowed from `issues`.
pub export fn haus_issues_get(issues: ?*const haus_issues, i: usize, out: ?*haus_issue) c_int {
    const h: *const Issues = @ptrCast(@alignCast(issues orelse return HAUS_INVALID_ARGUMENT));
    const o = out orelse return HAUS_INVALID_ARGUMENT;
    if (i >= h.list.len) return HAUS_INVALID_ARGUMENT;
    const x = h.list[i];
    o.* = .{
        .is_error = @intFromBool(x.kind == .err),
        .code = @tagName(x.code),
        .path = x.path.ptr,
        .path_len = x.path.len,
        .message = x.message.ptr,
        .message_len = x.message.len,
        .line = x.line,
        .column = x.column,
        .type_id = x.type_id.ptr,
        .type_len = x.type_id.len,
    };
    return HAUS_OK;
}

pub export fn haus_issues_free(issues: ?*haus_issues) void {
    const h: *Issues = @ptrCast(@alignCast(issues orelse return));
    h.arena.deinit();
    allocator.destroy(h);
}

/// Decodes a value with a type and writes its schema-based JSON (spec
/// §16.3). A `Secret` is refused (`cannot-encode` at the secret) unless
/// `flags` has HAUS_REVEAL_SECRETS.
pub export fn haus_type_to_json(t: ?*const haus_type, value: ?*const haus_value, flags: c_int, out: ?*?[*]u8, out_len: ?*usize, err: ?*haus_error) c_int {
    clear(err);
    const def = defOf(t) orelse return HAUS_INVALID_ARGUMENT;
    const v = valueOf(value) orelse return HAUS_INVALID_ARGUMENT;
    const reveal = revealFlag(flags) orelse return HAUS_INVALID_ARGUMENT;
    if (out == null or out_len == null or def.stream) return HAUS_INVALID_ARGUMENT;
    if (!reveal) if (noSecrets(v[0..1], .{ .encoder = &def.node }, err)) |status| return status;
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    var d: Diagnostic = .{};
    const plain = unwrapSecrets(arena_state.allocator(), v) catch return HAUS_OUT_OF_MEMORY;
    const decoded = haus.decoding.decode(arena_state.allocator(), def, plain, .{ .diagnostic = &d }) catch |e| {
        if (reveal and refuseSecrets(v[0..1], .one, null) != HAUS_OK) return reportEncode(err, e, &d, true);
        return report(err, e, &d);
    };
    const json = haus.json.toJson(allocator, def, decoded, .{ .diagnostic = &d, .reveal_secrets = reveal }) catch |e| return report(err, e, &d);
    return give(json, out, out_len);
}

/// Reads schema-based JSON (spec §16.3) with a type: the value it encodes
/// to, in a new doc.
pub export fn haus_type_from_json(t: ?*const haus_type, json: ?[*]const u8, len: usize, out_doc: ?*?*haus_doc, out: ?*?*const haus_value, err: ?*haus_error) c_int {
    clear(err);
    const def = defOf(t) orelse return HAUS_INVALID_ARGUMENT;
    const j = input(json, len) orelse return HAUS_INVALID_ARGUMENT;
    if (out_doc == null or out == null or def.stream) return HAUS_INVALID_ARGUMENT;
    const doc = Doc.create() orelse return HAUS_OUT_OF_MEMORY;
    var d: Diagnostic = .{};
    const decoded = haus.json.fromJson(doc.a(), allocator, def, j, .{ .diagnostic = &d }) catch |e| {
        defer doc.destroy(); // a long path is in its memory
        return report(err, e, &d);
    };
    return decodedDoc(doc, decoded, out_doc, out, err);
}

// ── streams ──────────────────────────────────────────────────

const Stream = struct {
    reader: union(enum) {
        plain: haus.StreamReader,
        typed: haus.decoding.TypedStreamReader,
    },
    diag: Diagnostic = .{},
    done: bool = false,

    fn destroy(s: *Stream) void {
        switch (s.reader) {
            inline else => |*r| r.deinit(),
        }
        allocator.destroy(s);
    }
};

/// A stream reader (spec §6, §7): bytes in, values out once their comma
/// arrives. `strict` (1) requires a comma after the last value
/// (`stream-truncated` otherwise). `limits` NULL: the default ones.
pub export fn haus_stream_new(strict: c_int, limits: ?*const haus_limits, out: ?*?*haus_stream, err: ?*haus_error) c_int {
    clear(err);
    const o = out orelse return HAUS_INVALID_ARGUMENT;
    const l = limitsOf(limits) orelse return HAUS_INVALID_ARGUMENT;
    const s = allocator.create(Stream) catch return HAUS_OUT_OF_MEMORY;
    s.* = .{ .reader = .{ .plain = undefined } };
    s.reader.plain = haus.StreamReader.init(allocator, .{ .limits = l, .strict = strict != 0, .diagnostic = &s.diag }) catch |e| {
        defer allocator.destroy(s);
        return report(err, e, &s.diag);
    };
    o.* = @ptrCast(s);
    return HAUS_OK;
}

/// A typed stream reader for a `Stream a` type (spec §15, "Streams"): each
/// value is decoded as an `a` as it arrives (errors at `$[i]`). Another
/// type is HAUS_INVALID_ARGUMENT. `strict` and `limits` as for
/// haus_stream_new.
pub export fn haus_typed_stream_new(t: ?*const haus_type, strict: c_int, limits: ?*const haus_limits, out: ?*?*haus_stream, err: ?*haus_error) c_int {
    clear(err);
    const def = defOf(t) orelse return HAUS_INVALID_ARGUMENT;
    const o = out orelse return HAUS_INVALID_ARGUMENT;
    const l = limitsOf(limits) orelse return HAUS_INVALID_ARGUMENT;
    if (!def.stream) return HAUS_INVALID_ARGUMENT;
    const s = allocator.create(Stream) catch return HAUS_OUT_OF_MEMORY;
    s.* = .{ .reader = .{ .typed = undefined } };
    s.reader.typed = haus.decoding.TypedStreamReader.init(allocator, def, .{ .limits = l, .strict = strict != 0, .diagnostic = &s.diag }) catch |e| {
        defer allocator.destroy(s);
        return report(err, e, &s.diag);
    };
    o.* = @ptrCast(s);
    return HAUS_OK;
}

fn streamOf(h: ?*haus_stream) ?*Stream {
    return @ptrCast(@alignCast(h));
}

fn streamValues(doc: *Doc, decoded: []const Decoded) haus.Error![]Value {
    const out = try doc.a().alloc(Value, decoded.len);
    for (decoded, out) |x, *slot| slot.* = try cValue(doc.a(), x);
    return out;
}

fn streamStep(s: *Stream, chunk: ?[]const u8, out_doc: ?*?*haus_doc, err: ?*haus_error) c_int {
    if (s.done) return HAUS_INVALID_ARGUMENT;
    const doc = Doc.create() orelse return HAUS_OUT_OF_MEMORY;
    const a = doc.a();
    const values: haus.Error![]const Value = switch (s.reader) {
        .plain => |*r| if (chunk) |c| r.push(a, c) else if (r.end(a)) |last| (if (last) |l| a.dupe(Value, &.{l}) else &.{}) else |e| e,
        .typed => |*r| blk: {
            if (chunk) |c| {
                const items_ = r.push(a, c) catch |e| break :blk e;
                break :blk streamValues(doc, items_);
            }
            const last = r.end(a) catch |e| break :blk e;
            break :blk if (last) |l| streamValues(doc, &.{l}) else &.{};
        },
    };
    doc.values = values catch |e| {
        s.done = true;
        const status = report(err, e, &s.diag);
        doc.destroy(); // a long path is in its memory
        return status;
    };
    if (chunk == null) s.done = true;
    out_doc.?.* = @ptrCast(doc);
    return HAUS_OK;
}

/// Reads the next chunk of bytes: `*out_doc` is a new doc whose top-level
/// values are the values (or items) the chunk completed, maybe none. After
/// an error, or after haus_stream_end, the stream takes nothing more
/// (HAUS_INVALID_ARGUMENT).
pub export fn haus_stream_push(stream: ?*haus_stream, chunk: ?[*]const u8, len: usize, out_doc: ?*?*haus_doc, err: ?*haus_error) c_int {
    clear(err);
    const s = streamOf(stream) orelse return HAUS_INVALID_ARGUMENT;
    const c = input(chunk, len) orelse return HAUS_INVALID_ARGUMENT;
    if (out_doc == null) return HAUS_INVALID_ARGUMENT;
    return streamStep(s, c, out_doc, err);
}

/// The end of the stream: `*out_doc` holds the last value, if any.
pub export fn haus_stream_end(stream: ?*haus_stream, out_doc: ?*?*haus_doc, err: ?*haus_error) c_int {
    clear(err);
    const s = streamOf(stream) orelse return HAUS_INVALID_ARGUMENT;
    if (out_doc == null) return HAUS_INVALID_ARGUMENT;
    return streamStep(s, null, out_doc, err);
}

pub export fn haus_stream_free(stream: ?*haus_stream) void {
    if (streamOf(stream)) |s| s.destroy();
}

// ── one-call schema functions (a schema file's text and a type name) ──

/// A schema file and one of its types, for the calls below.
const Typed = struct {
    schema: *haus.schema.Schema,
    def: *const Def,

    fn deinit(t: Typed) void {
        t.schema.deinit();
    }
};

fn loadType(schema: ?[*]const u8, schema_len: usize, type_name: ?[*:0]const u8, err: ?*haus_error, status: *c_int) ?Typed {
    const s = input(schema, schema_len) orelse {
        status.* = HAUS_INVALID_ARGUMENT;
        return null;
    };
    const name = span(type_name) orelse {
        status.* = HAUS_INVALID_ARGUMENT;
        return null;
    };
    var d: Diagnostic = .{};
    const loaded = haus.schema.load(allocator, s, .{ .diagnostic = &d }) catch |e| {
        status.* = reportSchema(err, e, &d);
        return null;
    };
    const def = loaded.get(name) orelse {
        loaded.deinit();
        status.* = HAUS_INVALID_ARGUMENT;
        return null;
    };
    if (def.params.len > 0) {
        loaded.deinit();
        status.* = HAUS_INVALID_ARGUMENT;
        return null;
    }
    return .{ .schema = loaded, .def = def };
}

/// Checks a haus text against the type `type_name` of a schema file (spec
/// §14, §15): every value for a `Stream` type, exactly one otherwise. A
/// mistake in the schema file is HAUS_SCHEMA_ERROR; one in the text or the
/// value is HAUS_ERROR, with the value's place in `path`.
pub export fn haus_check(schema: ?[*]const u8, schema_len: usize, type_name: ?[*:0]const u8, text: ?[*]const u8, len: usize, err: ?*haus_error) c_int {
    clear(err);
    const t = input(text, len) orelse return HAUS_INVALID_ARGUMENT;
    var status: c_int = HAUS_OK;
    const typed = loadType(schema, schema_len, type_name, err, &status) orelse return status;
    defer typed.deinit();
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    var d: Diagnostic = .{};
    _ = haus.decoding.decodeText(allocator, arena_state.allocator(), typed.def, t, .{ .diagnostic = &d }) catch |e| return report(err, e, &d);
    return HAUS_OK;
}

/// Decodes a haus text with a type of a schema file and writes it as
/// schema-based JSON (spec §16.3). A `Secret` is refused unless `flags`
/// has HAUS_REVEAL_SECRETS.
pub export fn haus_to_json(schema: ?[*]const u8, schema_len: usize, type_name: ?[*:0]const u8, text: ?[*]const u8, len: usize, flags: c_int, out: ?*?[*]u8, out_len: ?*usize, err: ?*haus_error) c_int {
    clear(err);
    const t = input(text, len) orelse return HAUS_INVALID_ARGUMENT;
    const reveal = revealFlag(flags) orelse return HAUS_INVALID_ARGUMENT;
    if (out == null or out_len == null) return HAUS_INVALID_ARGUMENT;
    var status: c_int = HAUS_OK;
    const typed = loadType(schema, schema_len, type_name, err, &status) orelse return status;
    defer typed.deinit();
    if (typed.def.stream) return HAUS_INVALID_ARGUMENT;
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    var d: Diagnostic = .{};
    const decoded = haus.decoding.decodeText(allocator, arena_state.allocator(), typed.def, t, .{ .diagnostic = &d }) catch |e| return report(err, e, &d);
    const json = haus.json.toJson(allocator, typed.def, decoded, .{ .diagnostic = &d, .reveal_secrets = reveal }) catch |e| return report(err, e, &d);
    return give(json, out, out_len);
}

/// Reads schema-based JSON (spec §16.3) with a type of a schema file and
/// writes the value it encodes to in canonical form (spec §12). A `Secret`
/// is refused unless `flags` has HAUS_REVEAL_SECRETS.
pub export fn haus_from_json(schema: ?[*]const u8, schema_len: usize, type_name: ?[*:0]const u8, json: ?[*]const u8, len: usize, flags: c_int, out: ?*?[*]u8, out_len: ?*usize, err: ?*haus_error) c_int {
    clear(err);
    const j = input(json, len) orelse return HAUS_INVALID_ARGUMENT;
    const reveal = revealFlag(flags) orelse return HAUS_INVALID_ARGUMENT;
    if (out == null or out_len == null) return HAUS_INVALID_ARGUMENT;
    var status: c_int = HAUS_OK;
    const typed = loadType(schema, schema_len, type_name, err, &status) orelse return status;
    defer typed.deinit();
    if (typed.def.stream) return HAUS_INVALID_ARGUMENT;
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var d: Diagnostic = .{};
    const decoded = haus.json.fromJson(arena, allocator, typed.def, j, .{ .diagnostic = &d }) catch |e| return report(err, e, &d);
    const val = haus.decoding.encode(arena, typed.def, decoded, .{ .diagnostic = &d, .reveal_secrets = reveal }) catch |e| return report(err, e, &d);
    const c = haus.canonical(allocator, val, .{ .diagnostic = &d }) catch |e| return report(err, e, &d);
    return give(c, out, out_len);
}

// ── tests, through the C ABI (more in test/c_api_test.c) ─────

fn callCanonical(text: []const u8, err: *haus_error) !?[]u8 {
    var out: ?[*]u8 = null;
    var out_len: usize = 0;
    const status = haus_canonical(text.ptr, text.len, &out, &out_len, err);
    if (status != HAUS_OK) return null;
    return out.?[0..out_len];
}

test "canonical through the C ABI" {
    var err: haus_error = undefined;
    const got = (try callCanonical("Order { total: 19.90, id: 0xFF },\n\"a\\u{0}b\",", &err)).?;
    defer haus_free(got.ptr, got.len);
    try std.testing.expectEqualStrings("Order{id:255,total:19.90}\n\"a\\u{0}b\"\n", got);
}

test "a number built in code meets the default number limits (Z51)" {
    const doc = haus_doc_new();
    defer haus_doc_free(doc);
    var err: haus_error = undefined;
    var n: ?*const haus_value = null;
    const Case = struct { lit: []const u8, code: ?[]const u8 };
    const cases = [_]Case{
        .{ .lit = "1e6144", .code = null },
        .{ .lit = "-1e-6144", .code = null },
        .{ .lit = "1E+0_006_144", .code = null },
        .{ .lit = "1e6145", .code = "exponent-too-large" },
        .{ .lit = "1e-6145", .code = "exponent-too-large" },
        .{ .lit = "1e4294967296", .code = "exponent-too-large" },
        .{ .lit = "1e99999999999999999999999999999999", .code = "exponent-too-large" },
        .{ .lit = "1e", .code = "invalid-number" },
        .{ .lit = "01", .code = "invalid-number" },
    };
    for (cases) |c| {
        const status = haus_new_number(doc, c.lit.ptr, c.lit.len, &n, &err);
        if (c.code) |code| {
            try std.testing.expectEqual(HAUS_ERROR, status);
            try std.testing.expectEqualStrings(code, std.mem.sliceTo(&err.code, 0));
        } else try std.testing.expectEqual(HAUS_OK, status);
    }
}

test "errors through the C ABI" {
    var err: haus_error = undefined;
    try std.testing.expect(try callCanonical("[1,\n 2 3]", &err) == null);
    try std.testing.expectEqualStrings("missing-comma", std.mem.sliceTo(&err.code, 0));
    try std.testing.expectEqual(@as(u32, 2), err.line);
    try std.testing.expectEqual(@as(u32, 4), err.column);
    try std.testing.expect(std.mem.sliceTo(&err.message, 0).len > 0);
    // Invalid UTF-8 has no position.
    try std.testing.expect(try callCanonical("\"\xff\"", &err) == null);
    try std.testing.expectEqualStrings("invalid-utf8", std.mem.sliceTo(&err.code, 0));
    try std.testing.expectEqual(@as(u32, 0), err.line);
}

test "an error past what haus_error holds" {
    var d: Diagnostic = .{};
    var err: haus_error = undefined;
    clear(&err);
    // 2300 bytes are kept, never a part of a character or an escape.
    const fill: [2295]u8 = @splat('a');
    d.set(.@"rule-rejected", "{s}\\u{{202E}} and more", .{&fill});
    d.line = 1 << 32;
    d.column = 1 << 40;
    const long_key: [300]u8 = @splat('k');
    d.setPath("$." ++ long_key);
    try std.testing.expectEqual(HAUS_ERROR, report(&err, error.Haus, &d));
    try std.testing.expectEqual(1 << 32, err.line);
    try std.testing.expectEqual(1 << 40, err.column);
    // The path is cut, and there whole for this thread, once.
    var out: ?[*]u8 = null;
    var out_len: usize = 0;
    try std.testing.expectEqual(HAUS_OK, haus_last_path(&out, &out_len));
    try std.testing.expectEqualStrings("$." ++ long_key, out.?[0..out_len]);
    haus_free(out, out_len);
    try std.testing.expectEqual(HAUS_INVALID_ARGUMENT, haus_last_path(&out, &out_len));
    // An encoder's error has its path whole too, however long.
    const longer = "$." ++ @as([2 * Diagnostic.path_capacity]u8, @splat('k'));
    var long: Diagnostic = .{};
    long.set(.@"type-mismatch", "expected a string", .{});
    long.keepPath(longer);
    var other: haus_error = undefined;
    try std.testing.expectEqual(HAUS_ERROR, reportEncode(&other, error.Haus, &long, false));
    try std.testing.expectEqual(HAUS_OK, haus_last_path(&out, &out_len));
    try std.testing.expectEqualStrings(longer, out.?[0..out_len]);
    haus_free(out, out_len);
    try std.testing.expectEqualStrings(fill ++ "…", std.mem.sliceTo(&err.message, 0));
    // One that fits is whole.
    d.set(.@"rule-rejected", "{s}\u{20AC}{s}", .{ &fill, "abcd" });
    _ = report(&err, error.Haus, &d);
    try std.testing.expectEqualStrings(fill ++ "\u{20AC}abcd", std.mem.sliceTo(&err.message, 0));
}

test "a long number through the C ABI is refused before it is converted" {
    const doc = haus_doc_new();
    defer haus_doc_free(doc);
    var err: haus_error = undefined;
    var n: ?*const haus_value = null;
    const text = try std.testing.allocator.alloc(u8, 1 << 20);
    defer std.testing.allocator.free(text);
    @memset(text, 'f');
    @memcpy(text[0..2], "0x");
    try std.testing.expectEqual(HAUS_ERROR, haus_new_number(doc, text.ptr, text.len, &n, &err));
    try std.testing.expectEqualStrings("number-too-long", std.mem.sliceTo(&err.code, 0));
    // Nothing of it was put into the doc.
    try std.testing.expectEqual(0, docOf(doc).?.arena.queryCapacity());
}

test "hash through the C ABI" {
    var err: haus_error = undefined;
    var out: [65]u8 = undefined;
    try std.testing.expectEqual(HAUS_OK, haus_hash_all("", 0, &out, &err));
    try std.testing.expectEqualStrings("e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", std.mem.sliceTo(&out, 0));
    const a = "1, \"a\", Order { id: 0xFF },";
    const b = "1,\"a\",Order{id:255}";
    var out_b: [65]u8 = undefined;
    try std.testing.expectEqual(HAUS_OK, haus_hash_all(a, a.len, &out, &err));
    try std.testing.expectEqual(HAUS_OK, haus_hash_all(b, b.len, &out_b, &err));
    try std.testing.expectEqualStrings(&out, &out_b);
}

test "format through the C ABI" {
    var err: haus_error = undefined;
    var out: ?[*]u8 = null;
    var out_len: usize = 0;
    const text = "{ a: Point(1, 2) } // c";
    try std.testing.expectEqual(HAUS_OK, haus_format(text, text.len, HAUS_PRETTY, 4, 0, &out, &out_len, &err));
    defer haus_free(out, out_len);
    try std.testing.expectEqualStrings("{\n    a: Point(\n        1,\n        2,\n    ),\n} // c\n", out.?[0..out_len]);
    try std.testing.expectEqual(HAUS_INVALID_ARGUMENT, haus_format(text, text.len, HAUS_PRETTY, -1, 80, &out, &out_len, &err));
    try std.testing.expectEqual(HAUS_INVALID_ARGUMENT, haus_format(text, text.len, 7, 2, 80, &out, &out_len, &err));
    var min: ?[*]u8 = null;
    try std.testing.expectEqual(HAUS_OK, haus_format(text, text.len, HAUS_MINIMISED, 0, 0, &min, &out_len, &err));
    defer haus_free(min, out_len);
    try std.testing.expectEqualStrings("{a:Point(1,2)}\n", min.?[0..out_len]);
}

test "a secret is refused at its place" {
    var err: haus_error = undefined;
    clear(&err);
    const hidden = [_]Value{.{ .string = "1234" }};
    const secret: Value = .{ .variant = .{ .tag = secret_tag, .args = &hidden } };
    const fields = [_]haus.Field{ .{ .key = "a", .value = .{ .number = "1" } }, .{ .key = "x-y", .value = secret } };
    const rec: Value = .{ .record = &fields };
    const payload: Value = .{ .variant = .{ .tag = "P", .args = &.{rec} } };
    const positional: Value = .{ .variant = .{ .tag = "Q", .args = &.{ .{ .number = "1" }, payload } } };
    try std.testing.expectEqual(HAUS_ERROR, refuseSecrets(&.{ .{ .number = "0" }, positional }, .items, &err));
    try std.testing.expectEqualStrings("cannot-encode", std.mem.sliceTo(&err.code, 0));
    // A record payload is at its variant's place (spec §15).
    try std.testing.expectEqualStrings("$[1][1][\"x-y\"]", std.mem.sliceTo(&err.path, 0));
    try std.testing.expect(std.mem.indexOf(u8, std.mem.sliceTo(&err.message, 0), "1234") == null);
    try std.testing.expectEqual(HAUS_ERROR, refuseSecrets(&.{ rec, secret }, .pair, &err));
    try std.testing.expectEqualStrings("$[\"x-y\"]", std.mem.sliceTo(&err.path, 0));
    try std.testing.expect(std.mem.indexOf(u8, std.mem.sliceTo(&err.message, 0), "first value") != null);
    try std.testing.expectEqual(HAUS_ERROR, refuseSecrets(&.{secret}, .one, &err));
    try std.testing.expectEqualStrings("$", std.mem.sliceTo(&err.path, 0));
    try std.testing.expectEqual(HAUS_OK, refuseSecrets(&.{rec.record[0].value}, .one, &err));
}

test "schemas through the C ABI" {
    var err: haus_error = undefined;
    const schema = "type Order = { id: Int, lines: Array Line }\ntype Line = { qty: UInt8 }\ntype Log = Stream Line";
    const ok = "{ id: 1, lines: [{ qty: 2 }] }";
    try std.testing.expectEqual(HAUS_OK, haus_check(schema, schema.len, "Order", ok, ok.len, &err));
    const bad = "{ id: 1, lines: [{ qty: 300 }] }";
    try std.testing.expectEqual(HAUS_ERROR, haus_check(schema, schema.len, "Order", bad, bad.len, &err));
    try std.testing.expectEqualStrings("out-of-range", std.mem.sliceTo(&err.code, 0));
    try std.testing.expectEqualStrings("$.lines[0].qty", std.mem.sliceTo(&err.path, 0));
    const log = "{ qty: 1 },\n{ qty: \"x\" },";
    try std.testing.expectEqual(HAUS_ERROR, haus_check(schema, schema.len, "Log", log, log.len, &err));
    try std.testing.expectEqualStrings("$[1].qty", std.mem.sliceTo(&err.path, 0));
    const broken = "type A = B";
    try std.testing.expectEqual(HAUS_SCHEMA_ERROR, haus_check(broken, broken.len, "A", ok, ok.len, &err));
    try std.testing.expectEqualStrings("unknown-type", std.mem.sliceTo(&err.code, 0));
    try std.testing.expectEqual(HAUS_INVALID_ARGUMENT, haus_check(schema, schema.len, "Nope", ok, ok.len, &err));

    var out: ?[*]u8 = null;
    var out_len: usize = 0;
    try std.testing.expectEqual(HAUS_OK, haus_to_json(schema, schema.len, "Order", ok, ok.len, 0, &out, &out_len, &err));
    try std.testing.expectEqualStrings("{\"id\":\"1\",\"lines\":[{\"qty\":2}]}", out.?[0..out_len]);
    var back: ?[*]u8 = null;
    var back_len: usize = 0;
    try std.testing.expectEqual(HAUS_OK, haus_from_json(schema, schema.len, "Order", out.?, out_len, 0, &back, &back_len, &err));
    haus_free(out, out_len);
    defer haus_free(back, back_len);
    try std.testing.expectEqualStrings("{id:1,lines:[{qty:2}]}", back.?[0..back_len]);
    // An unknown flag.
    try std.testing.expectEqual(HAUS_INVALID_ARGUMENT, haus_to_json(schema, schema.len, "Order", ok, ok.len, 2, &out, &out_len, &err));
}

test "the encoders refuse a secret unless told to reveal it" {
    var err: haus_error = undefined;
    const schema = "type User = { name: String, pin: Secret String }";
    const text = "{ name: \"ada\", pin: \"1234\" }";
    var out: ?[*]u8 = null;
    var out_len: usize = 0;
    try std.testing.expectEqual(HAUS_ERROR, haus_to_json(schema, schema.len, "User", text, text.len, 0, &out, &out_len, &err));
    try std.testing.expectEqualStrings("cannot-encode", std.mem.sliceTo(&err.code, 0));
    try std.testing.expectEqualStrings("$.pin", std.mem.sliceTo(&err.path, 0));
    try std.testing.expect(std.mem.indexOf(u8, std.mem.sliceTo(&err.message, 0), "1234") == null);
    try std.testing.expectEqual(HAUS_OK, haus_to_json(schema, schema.len, "User", text, text.len, HAUS_REVEAL_SECRETS, &out, &out_len, &err));
    const json = out.?[0..out_len];
    defer haus_free(out, out_len);
    try std.testing.expectEqualStrings("{\"name\":\"ada\",\"pin\":\"1234\"}", json);
    var back: ?[*]u8 = null;
    var back_len: usize = 0;
    try std.testing.expectEqual(HAUS_ERROR, haus_from_json(schema, schema.len, "User", json.ptr, json.len, 0, &back, &back_len, &err));
    try std.testing.expectEqualStrings("$.pin", std.mem.sliceTo(&err.path, 0));
    try std.testing.expectEqual(HAUS_OK, haus_from_json(schema, schema.len, "User", json.ptr, json.len, HAUS_REVEAL_SECRETS, &back, &back_len, &err));
    defer haus_free(back, back_len);
    try std.testing.expectEqualStrings("{name:\"ada\",pin:\"1234\"}", back.?[0..back_len]);
}

test "rules through the C ABI: load errors, rule-rejected in text, checks and JSON" {
    var err: haus_error = undefined;
    const schema =
        \\type LatLng = closed < LatLng Float64 Float64 >
        \\  by "WGS 84"
        \\  where LatLng(lat, _): lat in -90..90 otherwise "the latitude is out of range"
        \\  ok  LatLng(0, 0)
        \\  bad LatLng(91, 0)
        \\type At = { at: LatLng }
    ;
    const ok = "{ at: LatLng(38.7, -9.1) }";
    try std.testing.expectEqual(HAUS_OK, haus_check(schema, schema.len, "At", ok, ok.len, &err));
    const bad = "{ at: LatLng(91, 0) }";
    try std.testing.expectEqual(HAUS_ERROR, haus_check(schema, schema.len, "At", bad, bad.len, &err));
    try std.testing.expectEqualStrings("rule-rejected", std.mem.sliceTo(&err.code, 0));
    try std.testing.expectEqualStrings("$.at", std.mem.sliceTo(&err.path, 0));
    try std.testing.expectEqualStrings("./schema#LatLng", std.mem.sliceTo(&err.type_id, 0));
    try std.testing.expectEqualStrings("the latitude is out of range", std.mem.sliceTo(&err.message, 0));
    const json = "{\"at\":{\"_tag\":\"LatLng\",\"values\":[91,0]}}";
    var out: ?[*]u8 = null;
    var out_len: usize = 0;
    try std.testing.expectEqual(HAUS_ERROR, haus_from_json(schema, schema.len, "At", json, json.len, 0, &out, &out_len, &err));
    try std.testing.expectEqualStrings("rule-rejected", std.mem.sliceTo(&err.code, 0));
    try std.testing.expectEqualStrings("$.at", std.mem.sliceTo(&err.path, 0));
    const broken = "type T = closed < T String >\n  by \"t\"\n  where T(s): s is \"a\"* \"a\"*\n  ok T(\"a\")\n  bad T(\"b\")";
    try std.testing.expectEqual(HAUS_SCHEMA_ERROR, haus_check(broken, broken.len, "T", ok, ok.len, &err));
    try std.testing.expectEqualStrings("rule-invalid", std.mem.sliceTo(&err.code, 0));
    const large = "type T = closed < T String >\n  by \"t\"\n  where T(s): s is {d: digit*19 in 0..9}\n  ok T(\"a\")\n  bad T(\"b\")";
    try std.testing.expectEqual(HAUS_SCHEMA_ERROR, haus_check(large, large.len, "T", ok, ok.len, &err));
    try std.testing.expectEqualStrings("rule-too-large", std.mem.sliceTo(&err.code, 0));
}

test "a value read through handles" {
    var err: haus_error = undefined;
    var doc: ?*haus_doc = null;
    var v: ?*const haus_value = null;
    const text = "Order { id: 0xFF, tags: [\"a\"] }";
    try std.testing.expectEqual(HAUS_OK, haus_parse(text, text.len, &doc, &v, &err));
    defer haus_doc_free(doc);
    try std.testing.expectEqual(HAUS_VARIANT, haus_kind(v));
    const rec = haus_variant_arg(v, 0);
    var len: usize = 0;
    const id = haus_number(haus_record_get(rec, "id", 2), &len).?;
    try std.testing.expectEqualStrings("255", id[0..len]);
    try std.testing.expect(haus_record_get(rec, "nope", 4) == null);
}

test "encoding a field that a closed record doesn't list, through the C ABI" {
    var err: haus_error = undefined;
    const text = "type C = closed { id: Int }";
    var schema: ?*haus_schema = null;
    try std.testing.expectEqual(HAUS_OK, haus_schema_load(text, text.len, &schema, &err));
    defer haus_schema_free(schema);
    const data = "{ id: 1, extra: 2 }";
    var doc: ?*haus_doc = null;
    var value: ?*const haus_value = null;
    try std.testing.expectEqual(HAUS_OK, haus_parse(data, data.len, &doc, &value, &err));
    defer haus_doc_free(doc);
    var out_doc: ?*haus_doc = null;
    var out: ?*const haus_value = null;
    try std.testing.expectEqual(HAUS_ERROR, haus_encode(haus_schema_type(schema, "C"), value, 0, &out_doc, &out, &err));
    try std.testing.expectEqualStrings("unknown-field", std.mem.sliceTo(&err.code, 0));
    try std.testing.expectEqualStrings("$.extra", std.mem.sliceTo(&err.path, 0));
}

test "CVE-2026-120506 / 111186 / OSV-2021-955: C ABI deep array, string+number, and max-indent formatting" {
    const gpa = std.testing.allocator;
    var src: std.ArrayList(u8) = .empty;
    defer src.deinit(gpa);
    for (0..256) |_| try src.append(gpa, '[');
    try src.append(gpa, '"');
    for (0..4096) |_| try src.append(gpa, 'a');
    try src.appendSlice(gpa, "\",");
    for (0..1000) |_| try src.append(gpa, '9');
    for (0..256) |_| try src.append(gpa, ']');

    var err: haus_error = undefined;
    var min_out: ?[*]u8 = null;
    var min_len: usize = 0;
    try std.testing.expectEqual(HAUS_OK, haus_format(src.items.ptr, src.items.len, HAUS_MINIMISED, 0, 0, &min_out, &min_len, &err));
    defer haus_free(min_out, min_len);
    try std.testing.expectEqual(src.items.len + 1, min_len); // trailing '\n'

    var pretty_out: ?[*]u8 = null;
    var pretty_len: usize = 0;
    try std.testing.expectEqual(HAUS_OK, haus_format(src.items.ptr, src.items.len, HAUS_PRETTY, 16, 80, &pretty_out, &pretty_len, &err));
    defer haus_free(pretty_out, pretty_len);
    try std.testing.expect(pretty_len > src.items.len);

    const canon = (try callCanonical(src.items, &err)).?;
    defer haus_free(canon.ptr, canon.len);
    try std.testing.expectEqual(src.items.len + 1, canon.len);
}

test "CVE-2026-89425: 1 MiB duplicate key error is bounded through the C ABI" {
    const gpa = std.testing.allocator;
    var src: std.ArrayList(u8) = .empty;
    defer src.deinit(gpa);
    try src.appendSlice(gpa, "{ ");
    for (0..1_000_000) |_| try src.append(gpa, 'a');
    try src.appendSlice(gpa, ": 1, ");
    for (0..1_000_000) |_| try src.append(gpa, 'a');
    try src.appendSlice(gpa, ": 2 }");
    var err: haus_error = undefined;
    var doc: ?*haus_doc = null;
    var v: ?*const haus_value = null;
    try std.testing.expectEqual(HAUS_ERROR, haus_parse(src.items.ptr, src.items.len, &doc, &v, &err));
    try std.testing.expectEqualStrings("duplicate-key", std.mem.sliceTo(&err.code, 0));
    try std.testing.expect(std.mem.sliceTo(&err.message, 0).len < 512);
}
