//! Reading, writing and comparing take time linear in the text however deep
//! it is nested (spec §7, §9.8): the same payload takes about as long inside
//! 200 levels as inside one or three. An operation that copies the rest of
//! the value, or of the text, at each level takes many times as long, and
//! only here: a document of ordinary depth hides it, and nesting without a
//! payload has nothing to copy. Run by `zig build test`, from memory.zig.

const std = @import("std");
const haus = @import("haus");
const Allocator = std.mem.Allocator;
const Value = haus.Value;

/// How many times longer the deep value may take. The levels themselves cost
/// a little; copying the payload in each gives 15 and more.
const most = 8;
/// How many times the two are timed; the best of each counts.
const tries = 8;
/// The least time that counts for the shallow value, in nanoseconds: an
/// operation that shares its parts takes a few microseconds.
const least = 100_000;

const schema_text =
    \\type Nested = < L (Array Nested) | R { a: Nested } | Ones (Array Int) | Lines (Array String) >
    \\type Raw = Any
    \\
;

const ones = "[" ++ @as([200_000]u8, @bitCast(@as([100_000][2]u8, @splat("1,".*)))) ++ "1]";
/// Long lines, so that the indentation of 200 levels is little beside them.
/// Copying their text costs more than reading it, as for ones copying the
/// items does.
const line = "\"" ++ @as([10_000]u8, @splat('x')) ++ "\",";
const lines = "[" ++ @as([100 * line.len]u8, @bitCast(@as([100][line.len]u8, @splat(line.*)))) ++ "\"\"]";

/// A payload inside levels of records, arrays and variants: `open` is
/// repeated once, or `deep` times.
const Nesting = struct {
    name: []const u8,
    open: []const u8,
    close: []const u8,
    deep: usize,
    payload: []const u8,
    type: []const u8,
    json: bool = false,
    /// Whether the indentation of 200 levels is little beside the text.
    pretty: bool,

    fn text(n: Nesting, arena: Allocator, levels: usize) ![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        for (0..levels) |_| try out.appendSlice(arena, n.open);
        try out.appendSlice(arena, n.payload);
        for (0..levels) |_| try out.appendSlice(arena, n.close);
        return out.items;
    }

    /// The text with a comment at every level and in the payload.
    fn commented(n: Nesting, arena: Allocator, levels: usize) ![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        for (0..levels) |_| {
            try out.appendSlice(arena, n.open);
            try out.appendSlice(arena, "// level\n");
        }
        const start = std.mem.indexOfScalar(u8, n.payload, '[').? + 1;
        try out.appendSlice(arena, n.payload[0..start]);
        try out.appendSlice(arena, " // first\n");
        try out.appendSlice(arena, n.payload[start..]);
        for (0..levels) |_| try out.appendSlice(arena, n.close);
        return out.items;
    }
};

const nestings = [_]Nesting{
    .{ .name = "ones in arrays", .open = "[", .close = "]", .deep = 199, .payload = ones, .type = "Raw", .json = true, .pretty = false },
    .{ .name = "lines in arrays", .open = "[", .close = "]", .deep = 199, .payload = lines, .type = "Raw", .json = true, .pretty = true },
    .{ .name = "ones in records", .open = "{\"a\": ", .close = "}", .deep = 199, .payload = ones, .type = "Raw", .json = true, .pretty = false },
    .{ .name = "ones in all kinds", .open = "L([R { a: ", .close = " }])", .deep = 66, .payload = "Ones(" ++ ones ++ ")", .type = "Nested", .pretty = false },
    .{ .name = "lines in all kinds", .open = "L([R { a: ", .close = " }])", .deep = 66, .payload = "Lines(" ++ lines ++ ")", .type = "Nested", .pretty = true },
};

/// What the operations read, at one depth.
const Input = struct {
    def: *const haus.schema.Def,
    text: []const u8,
    commented: []const u8,
    value: Value,
    /// Of the same content: a value compared with itself may be equal at once.
    same: Value,
    decoded: haus.Decoded,
    haus_json: []const u8,
    json: []const u8,

    fn init(arena: Allocator, def: *const haus.schema.Def, n: Nesting, levels: usize) !Input {
        const text = try n.text(arena, levels);
        const value = (try haus.parse(arena, text, .{})).value;
        const decoded = try haus.decoding.decode(arena, def, value, .{});
        return .{
            .def = def,
            .text = text,
            .commented = try n.commented(arena, levels),
            .value = value,
            .same = (try haus.parse(arena, text, .{})).value,
            .decoded = decoded,
            .haus_json = try haus.json.toHausJson(arena, value, .{}),
            .json = try haus.json.toJson(arena, def, decoded, .{}),
        };
    }
};

const Operation = enum {
    parse,
    stream,
    @"format minimised",
    @"format compact",
    @"format pretty",
    @"write minimised",
    @"write compact",
    @"write pretty",
    canonical,
    hash,
    equals,
    compare,
    @"typed parse",
    check,
    decode,
    encode,
    @"write self-describing JSON",
    @"read self-describing JSON",
    @"import JSON",
    @"write JSON",
    @"read JSON",

    fn applies(op: Operation, n: Nesting) bool {
        return switch (op) {
            .@"format pretty", .@"write pretty" => n.pretty,
            .@"import JSON" => n.json,
            else => true,
        };
    }

    fn run(op: Operation, a: Allocator, in: *const Input) !void {
        switch (op) {
            .parse => _ = try haus.parse(a, in.text, .{}),
            .stream => {
                var reader: haus.StreamReader = try .init(a, .{});
                defer reader.deinit();
                var read: usize = 0;
                var chunks = std.mem.window(u8, in.text, 64, 64);
                while (chunks.next()) |chunk| read += (try reader.push(a, chunk)).len;
                read += (try reader.push(a, ",")).len;
                if (read != 1) return error.NotOneValue;
            },
            .@"format minimised" => _ = try haus.format(a, in.commented, .{ .layout = .minimised }),
            .@"format compact" => _ = try haus.format(a, in.commented, .{ .layout = .compact }),
            .@"format pretty" => _ = try haus.format(a, in.commented, .{ .layout = .pretty }),
            .@"write minimised" => _ = try haus.stringify(a, in.value, .{ .layout = .minimised }),
            .@"write compact" => _ = try haus.stringify(a, in.value, .{ .layout = .compact }),
            .@"write pretty" => _ = try haus.stringify(a, in.value, .{ .layout = .pretty }),
            .canonical => _ = try haus.canonical(a, in.value, .{}),
            .hash => std.mem.doNotOptimizeAway(try haus.hash(a, in.value, .{})),
            .equals => if (!try haus.equals(a, in.value, in.same, .{})) return error.NotEqual,
            .compare => if (try haus.compare(a, in.value, in.same, .{}) != .eq) return error.NotEqual,
            .@"typed parse" => _ = try haus.decoding.decodeText(a, a, in.def, in.text, .{}),
            .check => if ((try haus.decoding.check(a, a, in.def, in.text)).len != 0) return error.HasIssues,
            .decode => _ = try haus.decoding.decode(a, in.def, in.value, .{}),
            .encode => _ = try haus.decoding.encode(a, in.def, in.decoded, .{}),
            .@"write self-describing JSON" => _ = try haus.json.toHausJson(a, in.value, .{}),
            .@"read self-describing JSON" => _ = try haus.json.fromHausJson(a, a, in.haus_json, .{}),
            .@"import JSON" => _ = try haus.json.importJson(a, a, in.text, .{}),
            .@"write JSON" => _ = try haus.json.toJson(a, in.def, in.decoded, .{}),
            .@"read JSON" => _ = try haus.json.fromJson(a, a, in.def, in.json, .{}),
        }
    }
};

/// Prints each operation that takes over `most` times as long on the deep
/// value; how many there are.
pub fn run(gpa: Allocator, io: std.Io, out: *std.Io.Writer) !usize {
    const schema = try haus.schema.load(gpa, schema_text, .{});
    defer schema.deinit();
    var inputs: std.heap.ArenaAllocator = .init(gpa);
    defer inputs.deinit();
    // Kept from run to run, so that the system's new pages aren't timed.
    var results: std.heap.ArenaAllocator = .init(gpa);
    defer results.deinit();

    var failures: usize = 0;
    for (nestings) |n| {
        _ = inputs.reset(.retain_capacity);
        const def = schema.get(n.type).?;
        const shallow: Input = try .init(inputs.allocator(), def, n, 1);
        const deep: Input = try .init(inputs.allocator(), def, n, n.deep);
        for (std.enums.values(Operation)) |op| {
            if (!op.applies(n)) continue;
            var few: i96 = std.math.maxInt(i96);
            var many: i96 = std.math.maxInt(i96);
            for (0..tries) |i| {
                few = @min(few, try time(op, &results, io, &shallow));
                many = @min(many, try time(op, &results, io, &deep));
                if (i > 0 and many < most * @max(few, least)) break;
            } else {
                failures += 1;
                try out.print("FAIL {s} of {s}: {d} µs inside 200 levels, {d} µs inside one\n", .{ @tagName(op), n.name, @divTrunc(many, 1000), @divTrunc(few, 1000) });
            }
        }
    }
    return failures;
}

fn time(op: Operation, results: *std.heap.ArenaAllocator, io: std.Io, in: *const Input) !i96 {
    _ = results.reset(.retain_capacity);
    const start = std.Io.Timestamp.now(io, .awake).nanoseconds;
    try op.run(results.allocator(), in);
    return std.Io.Timestamp.now(io, .awake).nanoseconds - start;
}
