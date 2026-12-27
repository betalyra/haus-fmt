//! Tests of the rule language through `schema.load`: every allocation is
//! freed (`std.testing.allocator`), and text nested far deeper than the
//! limits, chains of any length and long chains of functions are read and
//! checked without recursion.

const std = @import("std");
const testing = std.testing;
const schema = @import("../schema.zig");
const errors = @import("../errors.zig");
const Steps = @import("../steps.zig").Steps;
const decoding = @import("../decode.zig");
const json = @import("../json.zig");
const eval = @import("eval.zig");

fn loadError(text: []const u8) !errors.Code {
    var d: errors.Diagnostic = .{};
    if (schema.load(testing.allocator, text, .{ .diagnostic = &d })) |s| {
        s.deinit();
        return error.TestUnexpectedSuccess;
    } else |e| {
        try testing.expectEqual(error.Haus, e);
        return d.code;
    }
}

fn checkString(s: *const schema.Schema, type_name: []const u8, text: []const u8) !eval.Verdict {
    const rule = s.get(type_name).?.lang_rule.?;
    const tag = try eval.checkTag(rule, testing.allocator, type_name, true);
    if (tag != .ok) return tag;
    const k = s.get(type_name).?.body.kind.variant.shape.find(type_name) orelse return .ok;
    const case = rule.cases[k] orelse return .ok;
    var binders = [_]eval.RVal{.{ .text = text }};
    return eval.checkCase(case, rule.file, testing.allocator, &binders);
}

fn expectRejected(v: eval.Verdict, message: []const u8) !void {
    var buf: [128]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    try testing.expect(v == .rejected);
    try v.rejected.format(&w);
    try testing.expectEqualStrings(message, w.buffered());
}

const calendar =
    \\fn leap(y)       = y mod 4 == 0 and (y mod 100 != 0 or y mod 400 == 0)
    \\fn days_in(y, m) = if m == 2 then (if leap(y) then 29 else 28)
    \\                   else if m in { 4, 6, 9, 11 } then 30 else 31
    \\
    \\pattern date = {year: digit*4 in 0..9999} "-" {month: digit*2 in 1..12} "-" {day: digit*2 in 1..31}
    \\  where day in 1..days_in(year, month)        otherwise "the month has no such day"
    \\
    \\type Date = closed < Date String >
    \\  by "RFC 3339, section 5.6"
    \\  where Date(s): s is date
    \\  ok  Date("2024-02-29")
    \\  bad Date("2025-02-29")
    \\
    \\type Currency = < >
    \\  by "ISO 4217, the form of a code"
    \\  where tag is upper*3
    \\  ok  EUR
    \\  bad Eur
    \\
    \\type LatLng = closed < LatLng Float64 Float64 >
    \\  by "WGS 84, degrees, latitude first"
    \\  where LatLng(lat, lng):
    \\    lat in -90..90                            otherwise "the latitude is out of range",
    \\    lng in -180..180                          otherwise "the longitude is out of range"
    \\  ok  LatLng(38.7223, -9.1393)
    \\  bad LatLng(91, 0)
;

test "the overview's rules load and check values" {
    const s = try schema.load(testing.allocator, calendar, .{});
    defer s.deinit();
    try testing.expect(try checkString(s, "Date", "2024-02-29") == .ok);
    try expectRejected(try checkString(s, "Date", "2025-02-29"), "the month has no such day");
    try expectRejected(try checkString(s, "Date", "2025-13-01"), "a capture is out of its range");
    try expectRejected(try checkString(s, "Date", "2025-1-01"), "does not match");
    try expectRejected(try checkString(s, "Date", "2025-02-290"), "longer than 10 characters");
    const currency = s.get("Currency").?.lang_rule.?;
    try testing.expect(try eval.checkTag(currency, testing.allocator, "EUR", false) == .ok);
    try expectRejected(try eval.checkTag(currency, testing.allocator, "Eur", false), "does not match");
    try expectRejected(try eval.checkTag(currency, testing.allocator, "EUR", true), "does not match");
    const lat_lng = s.get("LatLng").?.lang_rule.?;
    const case = lat_lng.cases[0].?;
    var nan = [_]eval.RVal{ .{ .float = std.math.nan(f64) }, .{ .float = 0 } };
    try expectRejected(try eval.checkCase(case, lat_lng.file, testing.allocator, &nan), "the latitude is out of range");
    var ok = [_]eval.RVal{ .{ .float = -90 }, .{ .float = 180 } };
    try testing.expect(try eval.checkCase(case, lat_lng.file, testing.allocator, &ok) == .ok);
}

test "load errors free everything" {
    try testing.expectEqual(errors.Code.@"rule-invalid", try loadError("fn u() = 1\ntype T = closed < T String >\n  by \"t\"\n  where T(s): s is \"a\"\n  ok T(\"a\")\n  bad T(\"b\")\n"));
    try testing.expectEqual(errors.Code.@"rule-invalid", try loadError("type T = closed < T String >\n  by \"t\"\n  where T(s): s is \"a\"* \"a\"*\n  ok T(\"a\")\n  bad T(\"b\")\n"));
    try testing.expectEqual(errors.Code.@"rule-too-large", try loadError("type T = closed < T String >\n  by \"t\"\n  where T(s): s is {d: digit*19 in 0..9}\n  ok T(\"a\")\n  bad T(\"b\")\n"));
    try testing.expectEqual(errors.Code.@"schema-syntax", try loadError("type T = closed < T String >\n  where T(s): s is \"a\"\n  ok T(\"a\")\n  bad T(\"b\")\n"));
    try testing.expectEqual(errors.Code.@"rule-invalid", try loadError("type T = closed < T String >\n  by \"t\"\n  where T(s): s is \"a\"\n  ok T(1)\n  bad T(\"b\")\n"));
}

/// A rule whose one condition is `head`, `open` n times, `middle`, `close`
/// n times, then `tail`.
fn deepRule(gpa: std.mem.Allocator, head: []const u8, open: []const u8, middle: []const u8, close: []const u8, tail: []const u8, n: usize) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, "type T = closed < T String >\n  by \"t\"\n  where T(s): ");
    try out.appendSlice(gpa, head);
    for (0..n) |_| try out.appendSlice(gpa, open);
    try out.appendSlice(gpa, middle);
    for (0..n) |_| try out.appendSlice(gpa, close);
    try out.appendSlice(gpa, tail);
    try out.appendSlice(gpa, " otherwise \"m\"\n  ok T(\"a\")\n  bad T(\"b\")\n");
    return out.toOwnedSlice(gpa);
}

test "text nested 128 levels loads, deeper is refused, without recursion" {
    const gpa = testing.allocator;
    const Case = struct { head: []const u8 = "", open: []const u8, middle: []const u8, close: []const u8 = "", tail: []const u8 = "" };
    const cases = [_]Case{
        .{ .open = "(", .middle = "len(s) == 1", .close = ")" },
        .{ .open = "not ", .middle = "len(s) == 1" },
        .{ .open = "-(", .middle = "len(s)", .close = ")", .tail = " < 0" },
        .{ .head = "s is ", .open = "(", .middle = "\"a\"", .close = ")" },
        .{ .head = "s is ", .open = "(", .middle = "\"a\"", .close = ")?" },
        .{ .head = "s is ", .open = "{c: ", .middle = "\"a\"", .close = "}" },
    };
    for ([_]usize{ 129, 40_000, 100_000 }) |n| {
        for (cases) |c| {
            const text = try deepRule(gpa, c.head, c.open, c.middle, c.close, c.tail, n);
            defer gpa.free(text);
            try testing.expectEqual(errors.Code.@"rule-too-large", try loadError(text));
        }
    }
    // At the limit, 128 levels (len adds one), it loads and evaluates.
    const text = try deepRule(gpa, "", "(", "len(s) == 1", ")", "", 127);
    defer gpa.free(text);
    const s = try schema.load(gpa, text, .{});
    defer s.deinit();
    try testing.expect(try checkString(s, "T", "x") == .ok);
    try expectRejected(try checkString(s, "T", "xy"), "m");
}

test "numbers of at most 1000 characters; texts without controls, of at most 512 characters" {
    const gpa = testing.allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try out.appendSlice(gpa, "type T = closed < T String >\n  by \"t\"\n  where T(s): len(s) < 1");
    try out.appendNTimes(gpa, '0', 1000);
    try out.appendSlice(gpa, "\n  ok T(\"a\")\n");
    try testing.expectEqual(errors.Code.@"number-too-long", try loadError(out.items));
    const rule = "type T = closed < T String >\n  by \"t\"\n  where T(s): len(s) == 1 otherwise \"";
    try testing.expectEqual(errors.Code.@"rule-invalid", try loadError(rule ++ "a\\u{1B}[2J\"\n  ok T(\"a\")\n"));
    try testing.expectEqual(errors.Code.@"rule-invalid", try loadError(rule ++ "a\\u{2029}\"\n  ok T(\"a\")\n"));
    out.clearRetainingCapacity();
    try out.appendSlice(gpa, rule);
    try out.appendNTimes(gpa, 'x', 513);
    try out.appendSlice(gpa, "\"\n  ok T(\"a\")\n  bad T(\"ab\")\n");
    try testing.expectEqual(errors.Code.@"rule-too-large", try loadError(out.items));
    // 512 load.
    out.clearRetainingCapacity();
    try out.appendSlice(gpa, rule);
    try out.appendNTimes(gpa, 'x', 512);
    try out.appendSlice(gpa, "\"\n  ok T(\"a\")\n  bad T(\"ab\")\n");
    const s = try schema.load(gpa, out.items, .{});
    s.deinit();
}

test "the load cost of the official schemas (rules.md §7.3)" {
    const official = @import("../official.zig");
    const gpa = testing.allocator;
    const Want = struct { text: []const u8, module: []const u8, cost: schema.Cost };
    for ([_]Want{
        .{ .text = official.std_time.schema, .module = "std/time", .cost = .{ .entries = 1_584, .pairs = 74_472 } },
        .{ .text = official.std_uuid.schema, .module = "std/uuid", .cost = .{ .entries = 52, .pairs = 3_744 } },
        .{ .text = official.money.schema, .module = "@haus-fmt/money@1", .cost = .{ .entries = 9, .pairs = 18 } },
        .{ .text = official.geo.schema, .module = "@haus-fmt/geo@1", .cost = .{ .entries = 19, .pairs = 0 } },
        .{ .text = official.net.schema, .module = "@haus-fmt/net@1", .cost = .{ .entries = 3_944, .pairs = 1_739_609 } },
        // The standard modules don't count.
        .{ .text = "import std/time (Date)\nimport std/uuid (Uuid)\ntype T = { d: Date, u: Uuid }", .module = "./t", .cost = .{ .entries = 5, .pairs = 0 } },
    }) |w| {
        const s = try schema.load(gpa, w.text, .{ .module = w.module });
        defer s.deinit();
        try testing.expectEqual(w.cost, s.build.cost);
    }
}

test "loading stays within the bound of rules.md §9.6 near the load budget" {
    const gpa = testing.allocator;
    // One `is` of 1024 positions of a set of 14 runs: 15,761,600 of the
    // 2^24, rows of the classes rather than a scan of pairs of sets.
    const big =
        \\chars c = "a" | "c" | "e" | "g" | "i" | "k" | "m" | "o" | "q" | "s" | "u" | "w" | "y" | "0"
        \\type T = closed < T String >
        \\  by "t"
        \\  where T(s): s is c*255 c*255 c*255 c*255 c*4
        \\  ok  T("a")
        \\  bad T("b")
        \\
    ;
    const s = try schema.load(gpa, big, .{});
    defer s.deinit();
    try testing.expectEqual(@as(u64, 15_761_600 + 32 * 18), s.build.cost.total());
    // Many last positions, then thousands of "" (rules.md §9.6, note 1):
    // what follows each node is built top down, once.
    const empties =
        \\type E = closed < E String >
        \\  by "t"
        \\  where E(s): s is alnum*0..250 (""*255)*200 {x: ""}
        \\  ok  E("a")
        \\  bad E("-")
        \\
    ;
    const e = try schema.load(gpa, empties, .{});
    defer e.deinit();
    try testing.expect(try checkString(e, "E", "ab") == .ok);
}

test "a chain of 20,000 operators and one of 5,000 functions" {
    const gpa = testing.allocator;
    {
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(gpa);
        try text.appendSlice(gpa, "type T = closed < T String >\n  by \"t\"\n  where T(s): len(s)");
        for (0..20_000) |_| try text.appendSlice(gpa, " + 1");
        try text.appendSlice(gpa, " > 0\n  ok T(\"a\")\n  bad T(\"b\")\n");
        try testing.expectEqual(errors.Code.@"rule-too-large", try loadError(text.items));
    }
    {
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(gpa);
        try text.appendSlice(gpa, "fn f0(x) = x\n");
        for (1..5000) |i| try text.print(gpa, "fn f{d}(x) = f{d}(x)\n", .{ i, i - 1 });
        try text.appendSlice(gpa, "type T = closed < T String >\n  by \"t\"\n  where T(s): f4999(len(s)) > 0\n  ok T(\"a\")\n  bad T(\"b\")\n");
        const s = try schema.load(gpa, text.items, .{});
        defer s.deinit();
        try testing.expect(try checkString(s, "T", "a") == .ok);
    }
    {
        // Doubling chains in a capture's range: each distinct call is
        // compiled once.
        for ([_]usize{ 60, 6 }) |n| {
            var text: std.ArrayList(u8) = .empty;
            defer text.deinit(gpa);
            try text.appendSlice(gpa, "fn g0(x) = x\n");
            for (1..n) |i| try text.print(gpa, "fn g{d}(x) = g{d}(x) + g{d}(x) - g{d}(x)\n", .{ i, i - 1, i - 1, i - 1 });
            try text.print(gpa, "type T = closed < T String >\n  by \"t\"\n  where T(s): s is {{d: digit in 0..g{d}(9)}}\n  ok T(\"a\")\n  bad T(\"b\")\n", .{n - 1});
            const s = try schema.load(gpa, text.items, .{});
            defer s.deinit();
            try testing.expect(try checkString(s, "T", "9") == .ok);
        }
    }
}

test "the kinds of a function are fixed at its first call: the chain of clean-rooms [36] fails at once" {
    // Each f_i calls f_(i-1) with its nine arguments, of three kinds,
    // reordered two ways. Checked once per combination of argument kinds,
    // that was exponential; with the kinds fixed at a function's first
    // call (§6.4), the second call of f1 passes other kinds: rule-invalid.
    const gpa = testing.allocator;
    const params = "a1, a2, a3, a4, a5, a6, a7, a8, a9";
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);
    try text.print(gpa, "fn f1({s}) = 1 > 0\n", .{params});
    for (2..41) |i| try text.print(gpa, "fn f{d}({s}) = f{d}(a2, a1, a3, a4, a5, a6, a7, a8, a9) and f{d}(a2, a3, a4, a5, a6, a7, a8, a9, a1)\n", .{ i, params, i - 1, i - 1 });
    try text.appendSlice(gpa, "type T = closed < T String Float64 >\n  by \"t\"\n  where T(s, x): f40(s, len(s), x, s, len(s), x, s, len(s), x)\n  ok T(\"a\", 1.0)\n  bad T(\"\", 1.0)\n");
    const start = std.Io.Clock.awake.now(testing.io);
    try testing.expectEqual(errors.Code.@"rule-invalid", try loadError(text.items));
    const took = start.durationTo(std.Io.Clock.awake.now(testing.io)).toMilliseconds();
    try testing.expect(took < 500);
}

test "rules on the decode paths: text, check-only, JSON, encoding, Secret" {
    const gpa = testing.allocator;
    const text =
        \\type Pos = closed < Pos Int32 >
        \\  by "test"
        \\  where Pos(n): n > 0 otherwise "pos"
        \\  ok  Pos(1)
        \\  bad Pos(0)
        \\type Rec = { a: Pos, list: Array Pos, s?: Secret Pos }
    ;
    const s = try schema.load(gpa, text, .{});
    defer s.deinit();
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const rec = s.get("Rec").?;
    var d: errors.Diagnostic = .{};
    _ = try decoding.decodeText(gpa, arena, rec, "{ a: Pos(1), list: [Pos(2)] }", .{ .diagnostic = &d });
    try testing.expectError(error.Haus, decoding.decodeText(gpa, arena, rec, "{ a: Pos(1), list: [Pos(2), Pos(0)] }", .{ .diagnostic = &d }));
    try testing.expectEqual(errors.Code.@"rule-rejected", d.code);
    try testing.expectEqualStrings("$.list[1]", d.path());
    try testing.expectEqualStrings("./schema#Pos", d.typeId());
    try testing.expectEqualStrings("pos", d.message());
    // Inside a Secret: invalid-secret, nothing of the value.
    try testing.expectError(error.Haus, decoding.decodeText(gpa, arena, rec, "{ a: Pos(1), list: [], s: Pos(0) }", .{ .diagnostic = &d }));
    try testing.expectEqual(errors.Code.@"invalid-secret", d.code);
    // Check-only, every error: the same errors.
    const issues = try decoding.check(gpa, arena, rec, "{ a: Pos(0), list: [Pos(0)] }");
    try testing.expectEqual(@as(usize, 2), issues.len);
    try testing.expectEqual(errors.Code.@"rule-rejected", issues[0].code);
    try testing.expectEqualStrings("$.a", issues[0].path);
    try testing.expectEqualStrings("$.list[0]", issues[1].path);
    // Schema-based JSON.
    try testing.expectError(error.Haus, json.fromJson(arena, gpa, rec, "{\"a\":{\"_tag\":\"Pos\",\"value\":0},\"list\":[]}", .{ .diagnostic = &d }));
    try testing.expectEqual(errors.Code.@"rule-rejected", d.code);
    try testing.expectEqualStrings("$.a", d.path());
    // Encoding: cannot-encode at the type's place.
    const pos = s.get("Pos").?;
    const zero: decoding.Decoded = .{ .variant = .{ .tag = "Pos", .args = &.{.{ .int = "0" }} } };
    try testing.expectError(error.Haus, decoding.encode(arena, pos, zero, .{ .diagnostic = &d }));
    try testing.expectEqual(errors.Code.@"cannot-encode", d.code);
}

/// The code of the error that loading `text` ends with, given `each` steps
/// for each byte and each unit of the load cost (steps.zig).
fn meteredLoad(text: []const u8, each: u64) !?errors.Code {
    var d: errors.Diagnostic = .{};
    const b = try schema.Build.create(testing.allocator);
    defer b.destroy();
    b.steps.each = each;
    const s = try b.read(text, .{ .diagnostic = &d });
    b.load(&.{s}) catch |e| return if (e == error.Haus) d.code else e;
    return null;
}

/// A text, made a piece at a time.
const Pieces = struct {
    text: std.ArrayList(u8) = .empty,

    fn add(p: *Pieces, comptime fmt: []const u8, args: anytype) !void {
        try p.text.print(testing.allocator, fmt, args);
    }

    fn repeat(p: *Pieces, n: usize, piece: []const u8) !void {
        for (0..n) |_| try p.text.appendSlice(testing.allocator, piece);
    }

    /// The text so far, and none left.
    fn take(p: *Pieces) ![]const u8 {
        return p.text.toOwnedSlice(testing.allocator);
    }

    fn rule(p: *Pieces, conditions: []const u8) !void {
        try p.add("type T = closed < T String > by \"t\" where T(s): {s} ok T(\"x\") bad T(\"y\")\n", .{conditions});
    }
};

test "integers of any size: a text longer than the default limit, under a raised one" {
    const text = try testing.allocator.alloc(u8, 16_777_217);
    defer testing.allocator.free(text);
    @memset(text, 'a');
    const times = " * 9223372036854775807)";
    const product = "(((((len(s) div 16777217)" ++ times ++ times ++ times ++ times;
    inline for (.{
        .{ product ++ " > 0", true },
        .{ "-" ++ product ++ " < -9223372036854775807", true },
        .{ product ++ " mod 9223372036854775807 == 0", true },
        .{ "(" ++ product ++ " + 5) mod 9223372036854775807 == 5", true },
        .{ "(-" ++ product ++ " - 5) mod 9223372036854775807 == 9223372036854775802", true },
        .{ product ++ " div 9223372036854775807 > 9223372036854775807", true },
        .{ product ++ " in { 1, 0 }", false },
        .{ "(len(s) * 536870911) mod 2 == 1", true },
        .{ "(if len(s) > 16777216 then " ++ product ++ " else 0) > 9223372036854775807", true },
        .{ "not (len(s) > 5 and " ++ product ++ " in 0..9223372036854775807)", true },
        .{ "s != \"b\" and len(s) > 16777216 or " ++ product ++ " == 0", true },
    }) |c| {
        const s = try schema.load(testing.allocator, "type T = closed < T String >\n  by \"t\"\n  where T(s): " ++ c[0] ++ "\n  ok T(\"a\")\n  bad T(\"b\")\n", .{});
        defer s.deinit();
        errdefer std.debug.print("{s}\n", .{c[0]});
        try testing.expectEqual(c[1], try checkString(s, "T", text) == .ok);
    }
    // Nothing leaks when an allocation fails on the way.
    const s = try schema.load(testing.allocator, "type T = closed < T String >\n  by \"t\"\n  where T(s): -" ++ product ++ " mod 7 == 2\n  ok T(\"a\")\n  bad T(\"b\")\n", .{});
    defer s.deinit();
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn check(gpa: std.mem.Allocator, sc: *const schema.Schema, long: []const u8) !void {
            const rule = sc.get("T").?.lang_rule.?;
            var binders = [_]eval.RVal{.{ .text = long }};
            _ = try eval.checkCase(rule.cases[0].?, rule.file, gpa, &binders);
        }
    }.check, .{ s, @as([]const u8, text) });
}

test "every part of loading is metered (spec §14)" {
    var p: Pieces = .{};
    var texts: [9][]const u8 = undefined;
    for (0..20_000) |i| try p.add("type T{d} = {{ a: Int }}\n", .{i});
    texts[0] = try p.take();
    try p.add("type E = {{}}\ntype T = {{ ", .{});
    try p.repeat(70_000, "...E, ");
    try p.add("}}", .{});
    texts[1] = try p.take();
    // Members copied, and instances.
    for ([_][]const u8{ "R", "R a" }, 2..) |head, k| {
        try p.add("type {s} = {{ ", .{head});
        for (0..500) |i| try p.add("f{d}: {s}, ", .{ i, if (k == 2) "Int" else "a" });
        try p.add("}}\n", .{});
        for (0..200) |i| if (k == 2) try p.add("type T{d} = {{ ...R }}\n", .{i}) else try p.add("type A{d} = {{}}\ntype B{d} = R A{d}\n", .{ i, i, i });
        texts[k] = try p.take();
    }
    try p.add("type T = Int\nchars c = ", .{});
    try p.repeat(70_000, "\"a\" | ");
    try p.add("\"a\"", .{});
    texts[4] = try p.take();
    try p.add("type T = Int\npattern p = (\"\"*500 \"a\")*200", .{});
    texts[5] = try p.take();
    try p.add("type T = Int\npattern p = (", .{});
    for (0..400) |i| try p.add("\"{u}\" | ", .{@as(u21, @intCast('一' + i))});
    try p.add("\"a\")*", .{});
    texts[6] = try p.take();
    // Arguments that nothing needs: a long expression, and many calls.
    try p.add("fn f(a) = 1 < 2\nfn g(a) = a + 1\ntype T = closed < T String > by \"t\" where T(s): f(", .{});
    try p.repeat(10_000, "1 + ");
    for (0..5_000) |i| try p.add("g({d}) + ", .{i});
    try p.add("1) ok T(\"x\") bad T(\"y\")", .{});
    texts[7] = try p.take();
    try p.rule("s == \"x\"");
    try p.repeat(70_000, "  ok T(\"x\")\n");
    texts[8] = try p.take();
    for (texts, 0..) |text, i| {
        defer testing.allocator.free(text);
        errdefer std.debug.print("text {d}\n", .{i});
        try testing.expectEqual(errors.Code.@"step-budget", try meteredLoad(text, 0));
        try testing.expectEqual(null, try meteredLoad(text, Steps.for_each));
    }
}

test "the shapes with the most steps for their text and cost take less than half of what they may" {
    var p: Pieces = .{};
    try p.repeat(1, "chars c = \"a\"\n");
    for (0..10_000) |i| try p.add("pattern p{d} = c\n", .{i});
    try p.repeat(1, "pattern p = (\"a\" | \"b\")*1000 \"a\"\n");
    for (0..5_000) |i| try p.add("type T{d} = Secret (Secret (Secret (Secret Int)))\n", .{i});
    const text = try p.take();
    defer testing.allocator.free(text);
    try testing.expectEqual(null, try meteredLoad(text, Steps.for_each / 2));
}

test "what has no effect costs its text at most, and no more for each type that uses it" {
    var p: Pieces = .{};
    for ([_][2][]const u8{ .{ "{}", "{ " }, .{ "< >", "< " } }, [_][]const u8{ "...E, ", "| ...E " }, [_][]const u8{ "}", ">" }) |open, spread, end| {
        try p.add("type E = {s}\ntype T a = {s}", .{ open[0], open[1] });
        try p.repeat(60_000, spread);
        try p.add("{s}\n", .{end});
        // Ten thousand instances that go through 60,000 spreads each would take minutes.
        for (0..10_000) |i| try p.add("type A{d} = {{}}\ntype B{d} = T A{d}\n", .{ i, i, i });
        const text = try p.take();
        defer testing.allocator.free(text);
        try testing.expectEqual(null, try meteredLoad(text, Steps.for_each));
    }
    const big = "pattern big = (\"a\"*255)*4\n";
    for ([_]struct { []const u8, ?errors.Code }{
        .{ "s is {c: \"x\"} big*0 (big \"y\")*0", null },
        // Over the budget: refused before it is built.
        .{ "s is \"x\" (\"a\"*0..99999999999)*0", .@"schema-too-large" },
        .{ "s is \"x\" (\"a\"*0..99999999999999999999999)*0", .@"schema-too-large" },
        .{ "s is \"x\" (\"\"*99999999999999999999)*0", .@"schema-too-large" },
    }) |x| {
        try p.add("{s}", .{big});
        try p.rule(x[0]);
        const text = try p.take();
        defer testing.allocator.free(text);
        try testing.expectEqual(x[1], try meteredLoad(text, Steps.for_each));
    }
}

fn expectMessage(p: *Pieces, code: errors.Code, message: []const u8) !void {
    const text = try p.take();
    defer testing.allocator.free(text);
    var d: errors.Diagnostic = .{};
    try testing.expectError(error.Haus, schema.load(testing.allocator, text, .{ .diagnostic = &d }));
    try testing.expectEqualStrings(message, d.message());
    try testing.expectEqual(code, d.code);
}

test "the messages say what costs too much, and what cost the most before it" {
    var p: Pieces = .{};
    try p.add("type T = closed < T String > by \"t\" where T(s): len(s)", .{});
    try p.repeat(95, " + 1");
    try p.add(" > 0 ok T(\"x\") bad T(\"\")", .{});
    try expectMessage(&p, .@"rule-too-large", "the clause of T takes 97 operations for one value, at most 96 (rules.md §7.4)");

    try p.add("type T = < > by \"t\" where tag is", .{});
    for (0..32) |i| try p.add(" {{c{d}: \"A\"}}", .{i});
    try p.add(" ok T bad U", .{});
    try expectMessage(&p, .@"rule-too-large", "the tag clause of T takes 33 operations for one value, at most 32 (rules.md §7.4)");

    try p.add("type T = < > by \"t\" where tag is upper* \"A\" upper*31 ok T bad U", .{});
    try expectMessage(&p, .@"rule-too-large", "the tag clause of T takes 66 steps for each character of the tag, at most 64 (rules.md §7.5)");

    const wide = "chars c = \"a\" | \"b\"\n";
    try p.add(wide, .{});
    try p.rule("s is c* \"a\" c*31");
    try expectMessage(&p, .@"rule-too-large", "the clause of T takes 66 steps for each character of an argument, at most 64 (rules.md §7.5)");

    try p.add(wide ++ "type In = closed < In String > by \"t\" where In(s): s is c* \"a\" c*20 ok In(\"\") bad In(\"\")\n", .{});
    try p.add("type T = closed < Of In > by \"t\" where Of(In(s)): s is c* \"a\" c*20 ok Of(In(\"\")) bad Of(In(\"\"))\n", .{});
    try expectMessage(&p, .@"rule-too-large", "the clause of Of and those of the types inside take 88 steps for each character of an argument, at most 64 (rules.md §7.5)");

    try p.add("pattern big = \"a\"*255 \"b\"*255 \"c\"*255 \"d\"*255 \"e\"*4\n", .{});
    try p.rule("s is big, s is big, s is big, s is big, s is big, s is big, s is big");
    try expectMessage(&p, .@"schema-too-large", "the schema costs too much to load: 17,303,360 with T, at most 16,777,216 (spec §14). The dearest so far: big (2,162,880)");

    try p.add("type R0 = {{ f0: Int }}\n", .{});
    for (1..1022) |i| try p.add("type R{d} = {{ ...R{d}, f{d}: Int }}\n", .{ i, i - 1, i });
    try expectMessage(&p, .@"schema-too-large", "the schema costs too much to load: 16,793,504 with R1021, at most 16,777,216 (spec §14). The dearest so far: R1020 (32,736), R1019 (32,704), R1018 (32,672)");

    try p.add("type B = {{ ", .{});
    for (0..1000) |i| try p.add("b{d}: Int, ", .{i});
    try p.add("}}\ntype G a = {{ ...B, x: a }}\n", .{});
    for (0..600) |i| try p.add("type A{d} = {{}}\ntype U{d} = G A{d}\n", .{ i, i, i });
    try expectMessage(&p, .@"schema-too-large", "the schema costs too much to load: 16,779,456 with G, at most 16,777,216 (spec §14). The dearest so far: B (64,032), U0 (64), U1 (64)");

    try p.rule("s is (\"a\"*255)*12");
    try expectMessage(&p, .@"schema-too-large", "the schema costs too much to load: 18,923,584 with T, at most 16,777,216 (spec §14)");
}
