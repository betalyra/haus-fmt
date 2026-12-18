//! Tests of the rule language through `schema.load`: every allocation is
//! freed (`std.testing.allocator`), and text nested far deeper than the
//! limits, chains of any length and long chains of functions are read and
//! checked without recursion (rules.md §7.7).

const std = @import("std");
const testing = std.testing;
const schema = @import("../schema.zig");
const errors = @import("../errors.zig");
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
    const case = rule.caseFor(type_name) orelse return .ok;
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
    const case = lat_lng.caseFor("LatLng").?;
    var nan = [_]eval.RVal{ .{ .num = .{ .float = std.math.nan(f64) } }, .{ .num = .{ .float = 0 } } };
    try expectRejected(try eval.checkCase(case, lat_lng.file, testing.allocator, &nan), "the latitude is out of range");
    var ok = [_]eval.RVal{ .{ .num = .{ .float = -90 } }, .{ .num = .{ .float = 180 } } };
    try testing.expect(try eval.checkCase(case, lat_lng.file, testing.allocator, &ok) == .ok);
}

test "load errors free everything" {
    try testing.expectEqual(errors.Code.@"rule-invalid", try loadError("fn u() = 1\ntype T = closed < T String >\n  by \"t\"\n  where T(s): s is \"a\"\n  ok T(\"a\")\n  bad T(\"b\")\n"));
    try testing.expectEqual(errors.Code.@"rule-invalid", try loadError("type T = closed < T String >\n  by \"t\"\n  where T(s): s is \"a\"* \"a\"*\n  ok T(\"a\")\n  bad T(\"b\")\n"));
    try testing.expectEqual(errors.Code.@"rule-too-large", try loadError("type T = closed < T String >\n  by \"t\"\n  where T(s): s is \"a\"*256\n  ok T(\"a\")\n  bad T(\"b\")\n"));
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

test "text nested to the cap of 2000 levels and far beyond: no recursion" {
    const gpa = testing.allocator;
    const Case = struct { head: []const u8 = "", open: []const u8, middle: []const u8, close: []const u8 = "", tail: []const u8 = "" };
    const cases = [_]Case{
        .{ .open = "(", .middle = "len(s) == 1", .close = ")" },
        .{ .open = "not ", .middle = "len(s) == 1" },
        .{ .open = "-(", .middle = "len(s)", .close = ")", .tail = " < 0" },
        .{ .head = "s is ", .open = "(", .middle = "\"a\"", .close = ")" },
        .{ .head = "s is ", .open = "(", .middle = "\"a\"", .close = ")?" },
    };
    for ([_]usize{ 2000, 40_000, 100_000 }) |n| {
        for (cases) |c| {
            const text = try deepRule(gpa, c.head, c.open, c.middle, c.close, c.tail, n);
            defer gpa.free(text);
            try testing.expectEqual(errors.Code.@"rule-too-large", try loadError(text));
        }
    }
    // 2000 levels are read (and are over 128); 2001 are not read on.
    const at_cap = [_]Case{
        .{ .open = "(", .middle = "s == \"a\"", .close = ")" },
        .{ .open = "not ", .middle = "s == \"a\"" },
        cases[3],
    };
    for (at_cap) |c| {
        for ([_]usize{ 2000, 2001 }) |n| {
            const text = try deepRule(gpa, c.head, c.open, c.middle, c.close, c.tail, n);
            defer gpa.free(text);
            var d: errors.Diagnostic = .{};
            try testing.expectError(error.Haus, schema.load(gpa, text, .{ .diagnostic = &d }));
            try testing.expectEqual(errors.Code.@"rule-too-large", d.code);
            try testing.expectEqual(n > 2000, std.mem.indexOf(u8, d.message(), "stops reading") != null);
        }
    }
    // Nested captures: reading stops past 2000 levels (§7.7), so 40,000 of
    // them cost no more than 2001.
    for ([_]usize{ 2001, 40_000 }) |n| {
        const text = try deepRule(gpa, "s is ", "{c: ", "\"a\"", "}", "", n);
        defer gpa.free(text);
        var d: errors.Diagnostic = .{};
        try testing.expectError(error.Haus, schema.load(gpa, text, .{ .diagnostic = &d }));
        try testing.expectEqual(errors.Code.@"rule-too-large", d.code);
        try testing.expect(std.mem.indexOf(u8, d.message(), "stops reading") != null);
    }
    // A call `f(` counts one level as written, as `len(` does (§7.7): 2000
    // calls are read, 2001 are not read on, and 100,000 cost no more.
    for ([_]usize{ 2000, 2001, 100_000 }) |n| {
        const rule = try deepRule(gpa, "len(s) == ", "f(", "1", ")", "", n);
        defer gpa.free(rule);
        const with_fn = try std.mem.concat(gpa, u8, &.{ "fn f(x) = x\n", rule });
        defer gpa.free(with_fn);
        var d: errors.Diagnostic = .{};
        try testing.expectError(error.Haus, schema.load(gpa, with_fn, .{ .diagnostic = &d }));
        try testing.expectEqual(errors.Code.@"rule-too-large", d.code);
        try testing.expectEqual(n > 2000, std.mem.indexOf(u8, d.message(), "stops reading") != null);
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

test "the load cost of the official schemas (rules.md §7.8)" {
    const official = @import("../official.zig");
    const gpa = testing.allocator;
    const Want = struct { text: []const u8, module: []const u8, cost: u64 };
    for ([_]Want{
        .{ .text = official.std_time.schema, .module = "std/time", .cost = 75_543 },
        .{ .text = official.std_uuid.schema, .module = "std/uuid", .cost = 3_790 },
        .{ .text = official.money.schema, .module = "@haus-fmt/money@1", .cost = 22 },
        .{ .text = official.geo.schema, .module = "@haus-fmt/geo@1", .cost = 0 },
        .{ .text = official.net.schema, .module = "@haus-fmt/net@1", .cost = 1_743_425 },
    }) |w| {
        const s = try schema.load(gpa, w.text, .{ .module = w.module });
        defer s.deinit();
        try testing.expectEqual(w.cost, s.load_cost);
    }
    // A schema that imports both standard modules counts each once.
    var budget: schema.LoadBudget = .{};
    const s = try schema.load(gpa, "import std/time (Date)\nimport std/uuid (Uuid)\ntype T = { d: Date, u: Uuid }", .{ .budget = &budget });
    defer s.deinit();
    try testing.expectEqual(@as(u64, 75_543 + 3_790), budget.used);
}

test "loading stays within the bound of rules.md §9.6 near the load budget" {
    const gpa = testing.allocator;
    // One `is` of 1024 positions of a set of 14 runs: 15,729,670 of the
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
    try testing.expectEqual(@as(u64, 15_729_670), s.load_cost);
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
        try testing.expectEqual(errors.Code.@"rule-too-large", try loadError(text.items));
    }
    {
        // Doubling chains in a capture's range: its ends count as
        // condition nodes (§7.4), with saturating counts, so a long chain
        // is too large before anything is evaluated, and a short one loads.
        for ([_]usize{ 60, 6 }) |n| {
            var text: std.ArrayList(u8) = .empty;
            defer text.deinit(gpa);
            try text.appendSlice(gpa, "fn g0(x) = x\n");
            for (1..n) |i| try text.print(gpa, "fn g{d}(x) = g{d}(x) + g{d}(x) - g{d}(x)\n", .{ i, i - 1, i - 1, i - 1 });
            try text.print(gpa, "type T = closed < T String >\n  by \"t\"\n  where T(s): s is {{d: digit in 0..g{d}(9)}}\n  ok T(\"a\")\n  bad T(\"b\")\n", .{n - 1});
            if (n == 60) {
                try testing.expectEqual(errors.Code.@"rule-too-large", try loadError(text.items));
                continue;
            }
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
