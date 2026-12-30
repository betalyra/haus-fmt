//! haus for Zig: a clean-room binding of the haus data format
//! (spec/README.md §1–§12, §17), written from the specification and the
//! conformance suite only.
//!
//! Every function that allocates takes an allocator. Failing calls return
//! `error.Haus` and fill in the `Diagnostic` passed in their options with the
//! error code of spec §17, its line and column (spec §8) and a message.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const value = @import("value.zig");
pub const errors = @import("errors.zig");
pub const number = @import("number.zig");
pub const parser = @import("parser.zig");
pub const canonical_form = @import("canonical.zig");
pub const stream = @import("stream.zig");
pub const write = @import("write.zig");
pub const format_source = @import("format.zig");
pub const schema = @import("schema.zig");
/// What a schema costs to load, for tests.
pub const report = @import("report.zig");
pub const decoding = @import("decode.zig");
pub const json = @import("json.zig");
pub const packages = @import("packages.zig");
pub const files = @import("files.zig");
/// The constructors of values built in code (spec §7, §11).
pub const values = @import("values.zig");
/// Codecs this binding ships: std/time as Zig values (spec §13.4).
pub const codecs = @import("codecs.zig");
/// Distinct lossless default host types for Decimal, std/time, and Uuid (spec §13.4, R8).
pub const host = @import("host.zig");
/// The official packages' files and the standard modules' schemas, built
/// in (packages.md §3, spec §13.2).
pub const official = @import("official.zig");
/// The rule language (spec/rules.md): rules on types in schema files.
pub const rulelang = @import("rulelang.zig");

pub const Value = value.Value;
pub const Field = value.Field;
pub const Variant = value.Variant;
pub const Limits = value.Limits;
pub const Code = errors.Code;
pub const Diagnostic = errors.Diagnostic;
pub const Error = errors.Error;
pub const WriteOptions = canonical_form.WriteOptions;
pub const StreamReader = stream.StreamReader;
pub const Layout = write.Layout;
pub const FormatOptions = write.FormatOptions;
pub const Decoded = decoding.Decoded;
pub const Decimal = host.Decimal;
pub const Date = host.Date;
pub const Time = host.Time;
pub const DateTime = host.DateTime;
pub const Instant = host.Instant;
pub const ZonedDateTime = host.ZonedDateTime;
pub const Duration = host.Duration;
pub const YearMonth = host.YearMonth;
pub const TimeZone = host.TimeZone;
pub const Uuid = host.Uuid;
pub const Codec = decoding.Codec;
pub const AnyCodec = decoding.AnyCodec;
pub const Codecs = decoding.Codecs;
pub const Package = packages.Package;
pub const Configuration = errors.Configuration;

pub const canonical = canonical_form.canonical;
pub const hash = canonical_form.hash;
pub const hashAll = canonical_form.hashAll;
pub const equals = canonical_form.equals;
pub const compare = canonical_form.compare;
pub const stringify = write.stringify;
pub const stringifyAll = write.stringifyAll;
pub const format = format_source.format;
/// The writers into a `std.Io.Writer`, in pieces.
pub const canonicalTo = canonical_form.canonicalTo;
pub const stringifyTo = write.stringifyTo;
pub const stringifyAllTo = write.stringifyAllTo;
pub const formatTo = format_source.formatTo;

/// The version of the specification this binding implements.
pub const spec_version = "draft of 1.0";

pub const ParseOptions = struct {
    limits: Limits = .{},
    diagnostic: ?*errors.Diagnostic = null,
};

/// The result of a parse: the values and the arena that holds them.
pub fn Parsed(comptime T: type) type {
    return struct {
        arena: *std.heap.ArenaAllocator,
        value: T,

        pub fn deinit(self: @This()) void {
            const gpa = self.arena.child_allocator;
            self.arena.deinit();
            gpa.destroy(self.arena);
        }
    };
}

/// Rejects a depth limit above what this binding supports (spec §7).
pub fn checkLimits(limits: Limits, diag: ?*Diagnostic) Error!void {
    if (limits.max_depth > Limits.supported_depth) {
        return canonical_form.failValue(diag, .@"unsupported-depth", "a depth limit of {d} is above the {d} levels this binding supports", .{ limits.max_depth, Limits.supported_depth });
    }
}

fn invalidUtf8(diag: ?*Diagnostic) Error {
    // The position is left out (0, 0): spec §17 lets a decoder say where,
    // and the reference model doesn't.
    return canonical_form.failValue(diag, .@"invalid-utf8", "invalid UTF-8", .{});
}

/// A text given whole, before it is parsed (spec §4, §7.2): at most the
/// text limit in characters, a byte order mark at the start not counted
/// (`text-too-long`, at its first character), and valid UTF-8; a bad byte
/// comes first unless more characters than the limit stand before it.
pub fn checkText(text: []const u8, limits: Limits, diag: ?*Diagnostic) Error!void {
    const max = limits.max_text_length;
    const bom = std.mem.startsWith(u8, text, "\u{FEFF}");
    const body = if (bom) text[3..] else text;
    const valid = value.validUtf8(body);
    // No more characters than bytes: only a long text is counted.
    if (body.len > max) {
        var count: u64 = 0;
        if (valid) {
            count = value.countCodePoints(body);
        } else {
            var i: usize = 0;
            while (i < body.len and count <= max) : (count += 1) {
                const n = std.unicode.utf8ByteSequenceLength(body[i]) catch break;
                if (i + n > body.len or !std.unicode.utf8ValidateSlice(body[i .. i + n])) break;
                i += n;
            }
        }
        if (count > max) {
            canonical_form.failValue(diag, .@"text-too-long", "a text longer than {d} characters", .{max}) catch {};
            if (diag) |d| {
                d.line = 1;
                d.column = if (bom) 2 else 1;
                d.offset = if (bom) 3 else 0;
            }
            return error.Haus;
        }
    }
    if (!valid) return invalidUtf8(diag);
}

/// Parses a file: zero or more values separated by commas (spec §1, §6).
pub fn parseAll(gpa: Allocator, text: []const u8, options: ParseOptions) Error!Parsed([]const Value) {
    try checkLimits(options.limits, options.diagnostic);
    try checkText(text, options.limits, options.diagnostic);
    const arena = try gpa.create(std.heap.ArenaAllocator);
    errdefer gpa.destroy(arena);
    arena.* = .init(gpa);
    errdefer arena.deinit();
    return .{ .arena = arena, .value = try parseChecked(arena.allocator(), gpa, text, options) };
}

/// `parseAll` into the caller's arena; `gpa` is for scratch space.
pub fn parseInto(arena: Allocator, gpa: Allocator, text: []const u8, options: ParseOptions) Error![]const Value {
    try checkLimits(options.limits, options.diagnostic);
    try checkText(text, options.limits, options.diagnostic);
    return parseChecked(arena, gpa, text, options);
}

fn parseChecked(arena: Allocator, gpa: Allocator, text: []const u8, options: ParseOptions) Error![]const Value {
    var p = try parser.Parser.keep(arena, gpa, text, options.limits, options.diagnostic);
    defer p.deinit();
    return p.parseFile();
}

/// Parses a single document: exactly one value, a comma after it allowed;
/// none or several is `not-one-value` (spec §6).
pub fn parse(gpa: Allocator, text: []const u8, options: ParseOptions) Error!Parsed(Value) {
    const all = try parseAll(gpa, text, options);
    if (all.value.len != 1) {
        defer all.deinit();
        if (options.diagnostic) |d| {
            d.set(.@"not-one-value", "expected one value, found {s}", .{if (all.value.len == 0) "none" else "more than one"});
            var p = parser.Parser.init(gpa, gpa, text, options.limits, null);
            const at = p.position(text.len);
            d.line = at.line;
            d.column = at.column;
            d.offset = text.len;
        }
        return error.Haus;
    }
    return .{ .arena = all.arena, .value = all.value[0] };
}

/// A parsed file with what the formatter needs: where each value, key and
/// comment is in `text`.
pub const Document = struct {
    arena: *std.heap.ArenaAllocator,
    text: []const u8,
    values: []const Value,
    syntax: parser.Syntax,

    pub fn deinit(self: *Document) void {
        const gpa = self.arena.child_allocator;
        self.syntax.deinit(gpa);
        self.arena.deinit();
        gpa.destroy(self.arena);
    }
};

/// Parses a file keeping the positions of its values, keys and comments.
pub fn parseDocument(gpa: Allocator, text: []const u8, options: ParseOptions) Error!Document {
    try checkLimits(options.limits, options.diagnostic);
    try checkText(text, options.limits, options.diagnostic);
    const arena = try gpa.create(std.heap.ArenaAllocator);
    errdefer gpa.destroy(arena);
    arena.* = .init(gpa);
    errdefer arena.deinit();
    var syntax: parser.Syntax = .{};
    errdefer syntax.deinit(gpa);
    var p = try parser.Parser.keep(arena.allocator(), gpa, text, options.limits, options.diagnostic);
    defer p.deinit();
    p.syntax = &syntax;
    const vals = try p.parseFile();
    return .{ .arena = arena, .text = text, .values = vals, .syntax = syntax };
}

test {
    std.testing.refAllDecls(@This());
    _ = value;
    _ = errors;
    _ = number;
    _ = parser;
    _ = canonical_form;
    _ = @import("keys.zig");
    _ = stream;
    _ = write;
    _ = format_source;
    _ = schema;
    _ = decoding;
    _ = json;
    _ = packages;
    _ = files;
    _ = codecs;
    _ = host;
    _ = official;
    _ = values;
    _ = rulelang;
}

/// Every path that recurses per level, at the supported depth (spec §7,
/// `limits.depth.small-stack-tested`). Returns the first that fails.
fn atSupportedDepth() !void {
    var arena_state = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const depth = Limits.supported_depth;
    const limits: Limits = .{ .max_depth = depth };
    // `A([` is two levels: 127 of them around `A([])` make `depth` levels.
    var text: std.ArrayList(u8) = .empty;
    for (0..depth / 2 - 1) |_| try text.appendSlice(arena, "A([");
    try text.appendSlice(arena, "A([])");
    for (0..depth / 2 - 1) |_| try text.appendSlice(arena, "])");
    const val = (try parse(arena, text.items, .{ .limits = limits })).value;
    for ([_]Layout{ .pretty, .compact, .minimised }) |layout| {
        _ = try format(arena, text.items, .{ .layout = layout, .write = .{ .limits = limits } });
        _ = try stringify(arena, val, .{ .layout = layout, .write = .{ .limits = limits } });
    }
    _ = try canonical(arena, val, .{ .limits = limits });
    _ = try hash(arena, val, .{ .limits = limits });
    // Self-describing JSON nests up to 4·depth+2 levels (§16.2).
    const hj = try json.toHausJson(arena, val, .{ .limits = limits });
    _ = try json.fromHausJson(arena, arena, hj, .{ .limits = limits });
    var plain: std.ArrayList(u8) = .empty;
    try plain.appendNTimes(arena, '[', depth);
    try plain.appendNTimes(arena, ']', depth);
    _ = try json.importJson(arena, arena, plain.items, .{ .limits = limits });
    const s = try schema.load(arena, "type T = < A (Array T) | B Int >", .{});
    const def = s.get("T").?;
    const decoded = try decoding.decode(arena, def, val, .{ .limits = limits });
    _ = try decoding.encode(arena, def, decoded, .{ .limits = limits });
    _ = try decoding.decodeText(arena, arena, def, text.items, .{ .limits = limits });
    // A checker, reporting every error or the first.
    for ([_]bool{ false, true }) |first| {
        const r = try decoding.checkReport(arena, arena, def, text.items, .{ .limits = limits, .first = first });
        try std.testing.expectEqual(0, r.issues.len);
    }
    const sj = try json.toJson(arena, def, decoded, .{});
    _ = try json.fromJson(arena, arena, def, sj, .{ .limits = limits });
}

test "the supported depth on a thread with a 512 KiB stack" {
    // A Debug build's frames are larger: it needs about 2 MiB there.
    if (@import("builtin").mode == .debug) return error.SkipZigTest;
    try onStack(512, atSupportedDepth);
}

/// A value of the supported depth in each way a level can be written: text
/// repeated around `core`, which is one level itself. `json` is how many
/// levels one takes in self-describing JSON (§16.2), `type` its type in
/// `typedShapesAtSupportedDepth`.
const Shape = struct { open: []const u8, core: []const u8, close: []const u8, json: usize, type: []const u8 };
const shapes = [_]Shape{
    .{ .open = "[", .core = "[]", .close = "]", .json = 1, .type = "Arrays" },
    .{ .open = "{ a: ", .core = "{}", .close = " }", .json = 2, .type = "Records" },
    .{ .open = "P(", .core = "P(1)", .close = ")", .json = 2, .type = "Tree" },
    // The deepest JSON there is: `json.supported_depth` levels.
    .{ .open = "R { a: ", .core = "R { a: 1 }", .close = " }", .json = 4, .type = "Tree" },
};

fn shapeText(arena: Allocator, shape: Shape) Allocator.Error![]const u8 {
    var text: std.ArrayList(u8) = .empty;
    for (0..Limits.supported_depth - 1) |_| try text.appendSlice(arena, shape.open);
    try text.appendSlice(arena, shape.core);
    for (0..Limits.supported_depth - 1) |_| try text.appendSlice(arena, shape.close);
    return text.items;
}

/// The paths without a schema, on every shape (spec §7).
fn shapesAtSupportedDepth() !void {
    var arena_state = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for (shapes) |shape| {
        const text = try shapeText(arena, shape);
        const val = (try parse(arena, text, .{})).value;
        for ([_]Layout{ .pretty, .compact, .minimised }) |layout| {
            _ = try format(arena, text, .{ .layout = layout });
            _ = try stringify(arena, val, .{ .layout = layout });
        }
        const hj = try json.toHausJson(arena, val, .{});
        var level: usize = 0;
        var deepest: usize = 0;
        for (hj) |c| switch (c) {
            '{', '[' => {
                level += 1;
                deepest = @max(deepest, level);
            },
            '}', ']' => level -= 1,
            else => {},
        };
        // The envelope is a level, and so is the `_num` of a `1`.
        const inner: usize = if (std.mem.indexOfScalar(u8, shape.core, '1') != null) 1 else 0;
        try std.testing.expectEqual(1 + shape.json * Limits.supported_depth + inner, deepest);
        const back = try json.fromHausJson(arena, arena, hj, .{});
        try std.testing.expect(try equals(arena, val, back, .{}));
    }
}

test "every shape at the supported depth, JSON of 4·d + 2 levels, on a 512 KiB stack" {
    if (@import("builtin").mode == .debug) return error.SkipZigTest;
    try onStack(512, shapesAtSupportedDepth);
}

/// Decoding, checking, encoding and schema-based JSON on every shape.
fn typedShapesAtSupportedDepth() !void {
    var arena_state = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const s = try schema.load(arena,
        \\type Arrays = Array Arrays
        \\type Records = { a?: Records }
        \\type Tree = < R { a: Tree } | P Tree | One >
    , .{});
    for (shapes) |shape| {
        const text = try std.mem.replaceOwned(u8, arena, try shapeText(arena, shape), "1", "One");
        const def = s.get(shape.type).?;
        const decoded = try decoding.decodeText(arena, arena, def, text, .{});
        const val = try decoding.encode(arena, def, decoded, .{});
        try std.testing.expectEqual(0, (try decoding.checkReport(arena, arena, def, text, .{})).issues.len);
        const j = try json.toJson(arena, def, decoded, .{});
        const back = try json.fromJson(arena, arena, def, j, .{});
        try std.testing.expect(try equals(arena, val, try decoding.encode(arena, def, back, .{}), .{}));
    }
}

test "every shape at the supported depth with a schema, on a 512 KiB stack" {
    if (@import("builtin").mode == .debug) return error.SkipZigTest;
    try onStack(512, typedShapesAtSupportedDepth);
}

/// Runs `f` on a thread with a stack of `kib` KiB.
fn onStack(kib: usize, comptime f: fn () anyerror!void) !void {
    const Run = struct {
        result: anyerror!void = {},
        fn run(r: *@This()) void {
            r.result = f();
        }
    };
    var r: Run = .{};
    const t = try std.Thread.spawn(.{ .stack_size = kib * 1024 }, Run.run, .{&r});
    t.join();
    try r.result;
}

/// Decoding with codecs (§13.4) at the supported depth: every named type
/// is a step of its own, and the codecs run as the decoder returns.
fn withCodecsAtSupportedDepth() !void {
    var arena_state = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const depth = Limits.supported_depth;
    var text: std.ArrayList(u8) = .empty;
    for (0..depth / 2 - 1) |_| try text.appendSlice(arena, "A([");
    try text.appendSlice(arena, "A([])");
    for (0..depth / 2 - 1) |_| try text.appendSlice(arena, "])");
    // A rule and a codec on every level.
    const s = try schema.load(arena,
        \\type T = < A (Array T) | B Int >
        \\  by "every level"
        \\  where A(_): len("a") == 1 otherwise "never"
        \\  where B(n): n >= 0 otherwise "a B is not negative"
        \\  ok  A([])
        \\  bad B(-1)
    , .{});
    const def = s.get("T").?;
    const codec = Codec(Decoded).init("./schema#T", struct {
        fn dec(_: Allocator, d: Decoded, _: *decoding.Reason) !Decoded {
            return d;
        }
    }.dec, struct {
        fn enc(_: Allocator, x: Decoded, _: *decoding.Reason) !Decoded {
            return x;
        }
    }.enc);
    var cs = try Codecs.init(arena, &.{codec.erased()});
    const decoded = try decoding.decodeText(arena, arena, def, text.items, .{ .codecs = &cs });
    _ = try decoding.encode(arena, def, decoded, .{ .codecs = &cs });
    try std.testing.expectEqual(0, (try decoding.checkReport(arena, arena, def, text.items, .{ .codecs = &cs })).issues.len);
}

test "the supported depth with rules and codecs, on a thread with a 512 KiB stack" {
    if (@import("builtin").mode == .debug) return error.SkipZigTest;
    try onStack(512, withCodecsAtSupportedDepth);
}

test "a depth limit above the supported one is refused where it is set" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const s = try schema.load(a, "type T = Any\ntype S = Stream Any", .{});
    const t = s.get("T").?;
    const one: Value = .{ .number = "1" };
    const any: Decoded = .{ .any = one };
    for ([_]u32{ Limits.supported_depth + 1, 1 << 30, std.math.maxInt(u32) }) |depth| {
        var d: Diagnostic = .{};
        const l: Limits = .{ .max_depth = depth };
        const w: FormatOptions = .{ .write = .{ .limits = l, .diagnostic = &d } };
        inline for (.{
            .{ parseAll, .{ a, "1", ParseOptions{ .limits = l, .diagnostic = &d } } },
            .{ parseDocument, .{ a, "1", ParseOptions{ .limits = l, .diagnostic = &d } } },
            .{ StreamReader.init, .{ a, stream.StreamOptions{ .limits = l, .diagnostic = &d } } },
            .{ format, .{ a, "1", w } },
            .{ stringify, .{ a, one, w } },
            .{ stringifyAll, .{ a, @as([]const Value, &.{one}), w } },
            .{ json.importJson, .{ a, a, "1", json.ReadOptions{ .limits = l, .diagnostic = &d } } },
            .{ json.fromHausJson, .{ a, a, "{\"_haus\":1,\"_value\":\"\"}", json.ReadOptions{ .limits = l, .diagnostic = &d } } },
            .{ json.fromHausJsonLines, .{ a, a, "", json.ReadOptions{ .limits = l, .diagnostic = &d } } },
            .{ json.fromJson, .{ a, a, t, "\"\"", json.ReadOptions{ .limits = l, .diagnostic = &d } } },
            .{ json.toHausJson, .{ a, one, w.write } },
            .{ json.parse, .{ a, a, "1", @max(depth, json.supported_depth + 1), json.ReadOptions{ .diagnostic = &d } } },
            .{ decoding.decode, .{ a, t, one, decoding.DecodeOptions{ .limits = l, .diagnostic = &d } } },
            .{ decoding.decodeText, .{ a, a, t, "1", decoding.TextOptions{ .limits = l, .diagnostic = &d } } },
            .{ decoding.encode, .{ a, t, any, decoding.EncodeOptions{ .limits = l, .diagnostic = &d } } },
            .{ decoding.encodeText, .{ a, s.get("S").?, Decoded{ .array = &.{any} }, decoding.EncodeOptions{ .limits = l, .diagnostic = &d } } },
        }) |call| {
            d = .{};
            try std.testing.expectError(error.Haus, @call(.auto, call[0], call[1]));
            try std.testing.expectEqual(Code.@"unsupported-depth", d.code);
            try std.testing.expect(std.mem.indexOf(u8, d.message(), "levels this binding supports") != null);
        }
        // These recurse over nothing: any depth.
        _ = try canonical(a, one, w.write);
        _ = try hash(a, one, w.write);
    }
}

test "a value built in code deeper than the limit is not decoded" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // 100,000 levels: the decoder would overflow its stack.
    var val: Value = .{ .array = &.{} };
    for (0..100_000) |_| {
        const items = try arena.alloc(Value, 1);
        items[0] = val;
        val = .{ .array = items };
    }
    const s = try schema.load(arena, "type T = Array T", .{});
    var d: Diagnostic = .{};
    try std.testing.expectError(error.Haus, decoding.decode(arena, s.get("T").?, val, .{ .diagnostic = &d }));
    try std.testing.expectEqual(Code.@"nesting-too-deep", d.code);
    try std.testing.expectEqualStrings("$", d.path());
    _ = try canonical(arena, val, .{});
}

test "parse and canonical" {
    const gpa = std.testing.allocator;
    const parsed = try parseAll(gpa, "Order { total: 19.90, id: 0xFF, \"x-y\": 1e+5, p: Point(1, 2) },", .{});
    defer parsed.deinit();
    const c = try canonical(gpa, parsed.value[0], .{});
    defer gpa.free(c);
    try std.testing.expectEqualStrings("Order{id:255,p:Point(1,2),total:19.90,\"x-y\":1e5}", c);
}

test "errors carry code and position" {
    const gpa = std.testing.allocator;
    var d: Diagnostic = .{};
    try std.testing.expectError(error.Haus, parseAll(gpa, "{ \"\u{1F600}\": 1, \"\u{1F600}\": 2 }", .{ .diagnostic = &d }));
    try std.testing.expectEqual(Code.@"duplicate-key", d.code);
    try std.testing.expectEqual(@as(u32, 1), d.line);
    try std.testing.expectEqual(@as(u32, 11), d.column);
}
