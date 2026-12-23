//! Distinct lossless default host types for haus scalars whose values are
//! exact text (spec §13.4, R8): `Decimal`, the eight `std/time` types
//! (`Date`, `Time`, `DateTime`, `Instant`, `ZonedDateTime`, `Duration`,
//! `YearMonth`, `TimeZone`), and `Uuid`.
//!
//! Each type is a distinct single-field struct holding the exact haus text,
//! so values cannot be mixed with plain slices or across types, and exact
//! text equality (`eql`) agrees with haus equality (spec §2: `"19.90"` ≠
//! `"19.9"`, `"Z"` ≠ `"+00:00"`, `".250"` ≠ `".25"`). Each `make`
//! constructor validates with zero heap allocation and accepts exact haus
//! spellings only, with no normalizing.
//!
//! For opt-in calendar/timestamp/duration codecs (`std.Io.Timestamp`,
//! `std.Io.Duration`, etc.), see `codecs.time`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Limits = @import("value.zig").Limits;
const schema_mod = @import("schema.zig");
const TimeKind = schema_mod.TimeKind;
const decoding = @import("decode.zig");
const Decoded = decoding.Decoded;
const Codec = decoding.Codec;
const Reason = decoding.Reason;
const CodecError = decoding.CodecError;

pub const Error = error{Invalid};

fn TextHost(comptime validate: fn ([]const u8) bool, comptime time_kind: ?TimeKind) type {
    return struct {
        text: []const u8,

        const Self = @This();

        /// Validates that `text` is an exact haus spelling of this type
        /// (no normalizing).
        pub fn make(text: []const u8) Error!Self {
            if (!validate(text)) return error.Invalid;
            return .{ .text = text };
        }

        /// Haus equality (spec §2): exact text equality.
        pub fn eql(a: Self, b: Self) bool {
            return std.mem.eql(u8, a.text, b.text);
        }

        pub fn format(self: Self, w: *std.Io.Writer) std.Io.Writer.Error!void {
            try w.writeAll(self.text);
        }

        /// Converts to the corresponding `Decoded` value for `std/time`
        /// types (or `.decimal` for `Decimal`).
        pub fn asDecoded(self: Self) Decoded {
            if (time_kind) |k| return .{ .time = .{ .kind = k, .text = self.text } };
            return .{ .decimal = self.text };
        }
    };
}

/// Lossless `prelude#Decimal`: exact normalized haus decimal literal
/// (scale, notation, and `-0` preserved; no normalizing on `make`).
pub const Decimal = TextHost(isExactDecimal, null);

/// Lossless `std/time#Date`: RFC 3339 full-date, years 0000–9999.
pub const Date = TextHost(isDate, .Date);

/// Lossless `std/time#Time`: RFC 3339 partial-time, exact fraction spelling.
pub const Time = TextHost(isTime, .Time);

/// Lossless `std/time#DateTime`: RFC 3339 date-time without offset.
pub const DateTime = TextHost(isDateTime, .DateTime);

/// Lossless `std/time#Instant`: RFC 3339 date-time with offset (`Z` and
/// `+00:00` stay distinct; trailing fraction zeros preserved).
pub const Instant = TextHost(isInstant, .Instant);

/// Lossless `std/time#ZonedDateTime`: RFC 9557 instant with one syntactic `[zone]`.
pub const ZonedDateTime = TextHost(isZonedDateTime, .ZonedDateTime);

/// Lossless `std/time#Duration`: ISO 8601 duration in its haus spelling.
pub const Duration = TextHost(isDuration, .Duration);

/// Lossless `std/time#YearMonth`: RFC 3339 `YYYY-MM`, years 0000–9999.
pub const YearMonth = TextHost(isYearMonth, .YearMonth);

/// Lossless `std/time#TimeZone`: syntactic IANA zone name or `±hh:mm` offset.
pub const TimeZone = TextHost(isTimeZone, .TimeZone);

/// Lossless `std/uuid#Uuid`: RFC 9562 lowercase 8-4-4-4-12 text form.
pub const Uuid = struct {
    text: []const u8,

    /// Validates that `text` is an exact lowercase RFC 9562 UUID spelling
    /// (no normalizing).
    pub fn make(text: []const u8) Error!Uuid {
        if (!isUuid(text)) return error.Invalid;
        return .{ .text = text };
    }

    /// Haus equality (spec §2): exact text equality.
    pub fn eql(a: Uuid, b: Uuid) bool {
        return std.mem.eql(u8, a.text, b.text);
    }

    pub fn format(self: Uuid, w: *std.Io.Writer) std.Io.Writer.Error!void {
        try w.writeAll(self.text);
    }

    /// Converts to the corresponding `Decoded` variant `Uuid(text)`.
    pub fn asDecoded(self: Uuid, arena: Allocator) Allocator.Error!Decoded {
        const args = try arena.dupe(Decoded, &.{.{ .string = self.text }});
        return .{ .variant = .{ .tag = "Uuid", .args = args } };
    }
};

// ── lossless codecs for typed decoding ───────────────────────

fn timeCodec(comptime T: type, comptime kind: TimeKind, comptime id: []const u8) Codec(T) {
    return Codec(T).init(id, struct {
        fn dec(_: Allocator, d: Decoded, reason: *Reason) CodecError!T {
            if (d != .time or d.time.kind != kind) return reason.reject("expected {s}", .{kind.typeName()});
            return T.make(d.time.text) catch return reason.reject("not a valid {s}", .{kind.typeName()});
        }
    }.dec, struct {
        fn enc(_: Allocator, x: T, reason: *Reason) CodecError!Decoded {
            const valid = T.make(x.text) catch return reason.reject("not a valid {s}", .{kind.typeName()});
            return valid.asDecoded();
        }
    }.enc);
}

pub const codecs = struct {
    pub const decimal = Codec(Decimal).init("prelude#Decimal", struct {
        fn dec(_: Allocator, d: Decoded, reason: *Reason) CodecError!Decimal {
            if (d != .decimal) return reason.reject("expected Decimal", .{});
            return Decimal.make(d.decimal) catch return reason.reject("not a normalized Decimal", .{});
        }
    }.dec, struct {
        fn enc(_: Allocator, x: Decimal, reason: *Reason) CodecError!Decoded {
            const valid = Decimal.make(x.text) catch return reason.reject("not a normalized Decimal", .{});
            return valid.asDecoded();
        }
    }.enc);

    pub const date = timeCodec(Date, .Date, "std/time#Date");
    pub const time = timeCodec(Time, .Time, "std/time#Time");
    pub const date_time = timeCodec(DateTime, .DateTime, "std/time#DateTime");
    pub const instant = timeCodec(Instant, .Instant, "std/time#Instant");
    pub const zoned_date_time = timeCodec(ZonedDateTime, .ZonedDateTime, "std/time#ZonedDateTime");
    pub const duration = timeCodec(Duration, .Duration, "std/time#Duration");
    pub const year_month = timeCodec(YearMonth, .YearMonth, "std/time#YearMonth");
    pub const time_zone = timeCodec(TimeZone, .TimeZone, "std/time#TimeZone");

    pub const uuid = Codec(Uuid).init("std/uuid#Uuid", struct {
        fn dec(_: Allocator, d: Decoded, reason: *Reason) CodecError!Uuid {
            if (d != .variant or !std.mem.eql(u8, d.variant.tag, "Uuid") or d.variant.args.len != 1 or d.variant.args[0] != .string) {
                return reason.reject("expected Uuid(String)", .{});
            }
            return Uuid.make(d.variant.args[0].string) catch return reason.reject("not a valid Uuid", .{});
        }
    }.dec, struct {
        fn enc(arena: Allocator, x: Uuid, reason: *Reason) CodecError!Decoded {
            const valid = Uuid.make(x.text) catch return reason.reject("not a valid Uuid", .{});
            return valid.asDecoded(arena);
        }
    }.enc);
};

// ── exact spelling validators (zero allocation) ──────────────

const default_limits: Limits = .{};

/// Exact normalized haus Decimal literal within default limits (spec §2, §3, §7):
/// no underscores, no 0x/0b, no uppercase E, no '+' in exponent, no leading
/// zeros in integer or exponent, no '-0' exponent.
pub fn isExactDecimal(s: []const u8) bool {
    if (s.len == 0 or s.len > default_limits.max_number_length) return false;
    var i: usize = 0;
    if (s[i] == '-') i += 1;
    if (i >= s.len) return false;
    if (s[i] == '0') {
        i += 1;
    } else if (s[i] >= '1' and s[i] <= '9') {
        i += 1;
        while (i < s.len and isDigit(s[i])) : (i += 1) {}
    } else return false;
    if (i < s.len and s[i] == '.') {
        i += 1;
        if (i >= s.len or !isDigit(s[i])) return false;
        while (i < s.len and isDigit(s[i])) : (i += 1) {}
    }
    if (i < s.len and s[i] == 'e') {
        i += 1;
        if (i >= s.len) return false;
        const neg = s[i] == '-';
        if (neg) {
            i += 1;
            if (i >= s.len) return false;
        }
        if (s[i] == '0') {
            if (neg) return false;
            i += 1;
        } else if (s[i] >= '1' and s[i] <= '9') {
            var exp: u64 = 0;
            while (i < s.len and isDigit(s[i])) : (i += 1) {
                exp = exp *| 10 +| (s[i] - '0');
            }
            if (exp > default_limits.max_exponent) return false;
        } else return false;
    }
    return i == s.len;
}

fn isDigit(c: u8) bool {
    return c >= '0' and c <= '9';
}

fn isLowerHex(c: u8) bool {
    return isDigit(c) or (c >= 'a' and c <= 'f');
}

fn parseFixed(s: []const u8) ?u32 {
    var n: u32 = 0;
    for (s) |c| {
        if (!isDigit(c)) return null;
        n = n * 10 + (c - '0');
    }
    return n;
}

fn isLeap(y: u32) bool {
    return (y % 4 == 0) and (y % 100 != 0 or y % 400 == 0);
}

fn daysInMonth(y: u32, m: u32) u32 {
    return switch (m) {
        2 => if (isLeap(y)) 29 else 28,
        4, 6, 9, 11 => 30,
        else => 31,
    };
}

fn parseDateAt(s: []const u8, pos: usize) ?usize {
    if (pos + 10 > s.len or s[pos + 4] != '-' or s[pos + 7] != '-') return null;
    const year = parseFixed(s[pos .. pos + 4]) orelse return null;
    const month = parseFixed(s[pos + 5 .. pos + 7]) orelse return null;
    const day = parseFixed(s[pos + 8 .. pos + 10]) orelse return null;
    if (month < 1 or month > 12) return null;
    if (day < 1 or day > daysInMonth(year, month)) return null;
    return pos + 10;
}

fn parseClockAt(s: []const u8, pos: usize) ?usize {
    if (pos + 8 > s.len or s[pos + 2] != ':' or s[pos + 5] != ':') return null;
    const hour = parseFixed(s[pos .. pos + 2]) orelse return null;
    const minute = parseFixed(s[pos + 3 .. pos + 5]) orelse return null;
    const second = parseFixed(s[pos + 6 .. pos + 8]) orelse return null;
    if (hour > 23 or minute > 59 or second > 59) return null;
    var i = pos + 8;
    if (i < s.len and s[i] == '.') {
        i += 1;
        const start = i;
        while (i < s.len and isDigit(s[i])) : (i += 1) {}
        const n = i - start;
        if (n < 1 or n > 9) return null;
    }
    return i;
}

fn parseNumOffsetAt(s: []const u8, pos: usize) ?usize {
    if (pos + 6 > s.len or (s[pos] != '+' and s[pos] != '-') or s[pos + 3] != ':') return null;
    const hh = parseFixed(s[pos + 1 .. pos + 3]) orelse return null;
    const mm = parseFixed(s[pos + 4 .. pos + 6]) orelse return null;
    if (hh > 23 or mm > 59) return null;
    if (s[pos] == '-' and hh == 0 and mm == 0) return null;
    return pos + 6;
}

fn parseOffsetAt(s: []const u8, pos: usize) ?usize {
    if (pos < s.len and s[pos] == 'Z') return pos + 1;
    return parseNumOffsetAt(s, pos);
}

fn isZoneChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '.' or c == '_' or c == '+' or c == '-';
}

fn isZoneName(s: []const u8) bool {
    if (s.len == 0 or s.len > 255) return false;
    if (s.len == 1 and (s[0] == 'Z' or s[0] == 'z')) return false;
    if (!std.ascii.isAlphabetic(s[0])) return false;
    var seg_start: usize = 0;
    var first = true;
    var i: usize = 0;
    while (i <= s.len) : (i += 1) {
        if (i == s.len or s[i] == '/') {
            const seg = s[seg_start..i];
            if (seg.len == 0) return false;
            if (!first and (std.mem.eql(u8, seg, ".") or std.mem.eql(u8, seg, ".."))) return false;
            first = false;
            seg_start = i + 1;
        } else if (!isZoneChar(s[i])) {
            return false;
        }
    }
    return true;
}

fn isZone(s: []const u8) bool {
    if (isZoneName(s)) return true;
    return parseNumOffsetAt(s, 0) == s.len;
}

pub fn isDate(s: []const u8) bool {
    return parseDateAt(s, 0) == s.len;
}

pub fn isTime(s: []const u8) bool {
    return parseClockAt(s, 0) == s.len;
}

pub fn isDateTime(s: []const u8) bool {
    const after_date = parseDateAt(s, 0) orelse return false;
    if (after_date >= s.len or s[after_date] != 'T') return false;
    return parseClockAt(s, after_date + 1) == s.len;
}

pub fn isInstant(s: []const u8) bool {
    const after_date = parseDateAt(s, 0) orelse return false;
    if (after_date >= s.len or s[after_date] != 'T') return false;
    const after_clock = parseClockAt(s, after_date + 1) orelse return false;
    return parseOffsetAt(s, after_clock) == s.len;
}

pub fn isZonedDateTime(s: []const u8) bool {
    const after_date = parseDateAt(s, 0) orelse return false;
    if (after_date >= s.len or s[after_date] != 'T') return false;
    const after_clock = parseClockAt(s, after_date + 1) orelse return false;
    const after_off = parseOffsetAt(s, after_clock) orelse return false;
    if (after_off + 2 >= s.len or s[after_off] != '[' or s[s.len - 1] != ']') return false;
    return isZone(s[after_off + 1 .. s.len - 1]);
}

pub fn isYearMonth(s: []const u8) bool {
    if (s.len != 7 or s[4] != '-') return false;
    _ = parseFixed(s[0..4]) orelse return false;
    const month = parseFixed(s[5..7]) orelse return false;
    return month >= 1 and month <= 12;
}

pub fn isTimeZone(s: []const u8) bool {
    return isZone(s);
}

const max_dur_u32: u64 = 4294967295;
const max_dur_secs: u64 = 9007199254740991;

fn parseCount(s: []const u8, pos: usize, max_val: u64) ?struct { val: u64, end: usize } {
    if (pos >= s.len or s[pos] < '1' or s[pos] > '9') return null;
    var i = pos;
    var val: u64 = 0;
    while (i < s.len and isDigit(s[i])) : (i += 1) {
        if (i - pos >= 16) return null;
        val = val * 10 + (s[i] - '0');
    }
    if (val > max_val) return null;
    return .{ .val = val, .end = i };
}

pub fn isDuration(s: []const u8) bool {
    // Zero duration: PT0(.0{1..9})?S
    if (std.mem.startsWith(u8, s, "PT0") and s.len >= 4 and s[s.len - 1] == 'S') {
        const mid = s[3 .. s.len - 1];
        if (mid.len == 0) return true;
        if (mid[0] == '.' and mid.len >= 2 and mid.len <= 10) {
            var all_zero = true;
            for (mid[1..]) |c| {
                if (c != '0') {
                    all_zero = false;
                    break;
                }
            }
            if (all_zero) return true;
        }
    }

    var i: usize = 0;
    if (i < s.len and s[i] == '-') i += 1;
    if (i >= s.len or s[i] != 'P') return false;
    i += 1;

    var has_any = false;
    var days: u64 = 0;
    var hours: u64 = 0;
    var minutes: u64 = 0;
    var seconds: u64 = 0;

    // Date components: Y, M, W, D in order.
    const date_units = [_]struct { tag: u8, max: u64 }{
        .{ .tag = 'Y', .max = max_dur_u32 },
        .{ .tag = 'M', .max = max_dur_u32 },
        .{ .tag = 'W', .max = max_dur_u32 },
        .{ .tag = 'D', .max = max_dur_secs / 86400 },
    };
    var date_idx: usize = 0;
    while (i < s.len and s[i] != 'T') {
        const c = parseCount(s, i, max_dur_secs) orelse return false;
        if (c.end >= s.len) return false;
        const unit = s[c.end];
        var matched = false;
        while (date_idx < date_units.len) : (date_idx += 1) {
            if (date_units[date_idx].tag == unit) {
                if (c.val > date_units[date_idx].max) return false;
                if (unit == 'D') days = c.val;
                date_idx += 1;
                matched = true;
                break;
            }
        }
        if (!matched) return false;
        has_any = true;
        i = c.end + 1;
    }

    if (i < s.len and s[i] == 'T') {
        i += 1;
        var has_time = false;
        var time_stage: u8 = 0; // 0: before H, 1: after H, 2: after M, 3: after S
        while (i < s.len) {
            if (s[i] == '0') {
                // Subsecond form: 0.fS with f 1..9 digits not all zero.
                if (time_stage >= 3) return false;
                if (i + 3 >= s.len or s[i + 1] != '.') return false;
                i += 2;
                const fstart = i;
                var non_zero = false;
                while (i < s.len and isDigit(s[i])) : (i += 1) {
                    if (s[i] != '0') non_zero = true;
                }
                const flen = i - fstart;
                if (flen < 1 or flen > 9 or !non_zero) return false;
                if (i >= s.len or s[i] != 'S') return false;
                i += 1;
                time_stage = 3;
                has_time = true;
                has_any = true;
                continue;
            }
            const c = parseCount(s, i, max_dur_secs) orelse return false;
            var end = c.end;
            if (end >= s.len) return false;
            if (s[end] == '.') {
                // Fraction only allowed on S.
                if (time_stage >= 3) return false;
                end += 1;
                const fstart = end;
                while (end < s.len and isDigit(s[end])) : (end += 1) {}
                const flen = end - fstart;
                if (flen < 1 or flen > 9 or end >= s.len or s[end] != 'S') return false;
                seconds = c.val;
                i = end + 1;
                time_stage = 3;
                has_time = true;
                has_any = true;
                continue;
            }
            switch (s[end]) {
                'H' => {
                    if (time_stage > 0 or c.val > max_dur_secs / 3600) return false;
                    hours = c.val;
                    time_stage = 1;
                },
                'M' => {
                    if (time_stage > 1 or c.val > max_dur_secs / 60) return false;
                    minutes = c.val;
                    time_stage = 2;
                },
                'S' => {
                    if (time_stage > 2) return false;
                    seconds = c.val;
                    time_stage = 3;
                },
                else => return false,
            }
            i = end + 1;
            has_time = true;
            has_any = true;
        }
        if (!has_time) return false;
    }

    if (!has_any or i != s.len) return false;
    const total: u128 = @as(u128, days) * 86400 + @as(u128, hours) * 3600 + @as(u128, minutes) * 60 + @as(u128, seconds);
    return total <= max_dur_secs;
}

pub fn isUuid(s: []const u8) bool {
    if (s.len != 36) return false;
    for (s, 0..) |c, idx| {
        if (idx == 8 or idx == 13 or idx == 18 or idx == 23) {
            if (c != '-') return false;
        } else {
            if (!isLowerHex(c)) return false;
        }
    }
    return true;
}

// ── tests ────────────────────────────────────────────────────

const testing = std.testing;
const canonical = @import("canonical.zig");

test "Decimal.make accepts exact normalized haus spellings only" {
    const ok_cases = [_][]const u8{
        "0", "-0", "19.90", "19.9", "1e5", "1e-5", "1e0", "-123.456e-78", "1e6144",
    };
    for (ok_cases) |s| {
        const d = try Decimal.make(s);
        try testing.expectEqualStrings(s, d.text);
    }
    const bad_cases = [_][]const u8{
        "",     " 1",    "1 ",    "+1",   ".5",   "01",       "-01",    "1.",
        "1E5",  "1E+05", "1e+5",  "1e05", "1e-0", "1e+0",     "1_000",  "1.0_0",
        "0xFF", "0xff",  "0b101", "-0x1", "NaN",  "Infinity", "1e6145",
    };
    for (bad_cases) |s| {
        try testing.expectError(error.Invalid, Decimal.make(s));
    }
    try testing.expect(!Decimal.eql(try Decimal.make("19.90"), try Decimal.make("19.9")));
    try testing.expect(!Decimal.eql(try Decimal.make("0"), try Decimal.make("-0")));
}

test "std/time and Uuid distinct structs accept exact spellings only" {
    _ = try Date.make("0000-02-29");
    try testing.expectError(error.Invalid, Date.make("2026-02-29"));
    try testing.expectError(error.Invalid, Date.make("1900-02-29"));
    try testing.expectError(error.Invalid, Date.make("20261109"));

    try testing.expect(!Time.eql(try Time.make("14:30:00.250"), try Time.make("14:30:00.25")));
    try testing.expectError(error.Invalid, Time.make("24:00:00"));
    try testing.expectError(error.Invalid, Time.make("23:59:60"));
    try testing.expectError(error.Invalid, Time.make("14:30"));

    _ = try DateTime.make("2026-11-09T14:30:00");
    try testing.expectError(error.Invalid, DateTime.make("2026-11-09t14:30:00"));
    try testing.expectError(error.Invalid, DateTime.make("2026-11-09T14:30:00Z"));

    try testing.expect(!Instant.eql(try Instant.make("2026-11-09T14:30:00Z"), try Instant.make("2026-11-09T14:30:00+00:00")));
    try testing.expectError(error.Invalid, Instant.make("2026-11-09T14:30:00-00:00"));
    try testing.expectError(error.Invalid, Instant.make("2026-11-09T14:30:00+24:00"));

    _ = try ZonedDateTime.make("2027-03-29T10:00:00+01:00[Foo/Bar]");
    _ = try ZonedDateTime.make("2026-11-09T14:30:00Z[+01:00]");
    try testing.expectError(error.Invalid, ZonedDateTime.make("2024-01-01T00:00:00Z[Z]"));
    try testing.expectError(error.Invalid, ZonedDateTime.make("2027-03-29T10:00:00+01:00[Europe/../etc]"));

    try testing.expect(!Duration.eql(try Duration.make("PT0S"), try Duration.make("PT0.000S")));
    _ = try Duration.make("P1Y2M3W4DT5H6M7.5S");
    _ = try Duration.make("-PT0.001S");
    _ = try Duration.make("PT9007199254740991.999999999S");
    try testing.expectError(error.Invalid, Duration.make("P"));
    try testing.expectError(error.Invalid, Duration.make("PT"));
    try testing.expectError(error.Invalid, Duration.make("P01D"));
    try testing.expectError(error.Invalid, Duration.make("P1DT0S"));
    try testing.expectError(error.Invalid, Duration.make("-PT0S"));
    try testing.expectError(error.Invalid, Duration.make("-PT0.0S"));
    try testing.expectError(error.Invalid, Duration.make("P104249991375D"));

    _ = try YearMonth.make("0000-01");
    try testing.expectError(error.Invalid, YearMonth.make("2026-13"));
    try testing.expectError(error.Invalid, YearMonth.make("2026-11-01"));

    _ = try TimeZone.make("Foo/Bar");
    _ = try TimeZone.make("+01:00");
    try testing.expectError(error.Invalid, TimeZone.make("Z"));
    try testing.expectError(error.Invalid, TimeZone.make("-00:00"));
    try testing.expectError(error.Invalid, TimeZone.make("Europe//Lisbon"));

    _ = try Uuid.make("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57");
    _ = try Uuid.make("00000000-0000-0000-0000-000000000000");
    _ = try Uuid.make("ffffffff-ffff-ffff-ffff-ffffffffffff");
    try testing.expectError(error.Invalid, Uuid.make("0190C7A8-5B6E-7D3F-9A41-6C2E8F1B0D57"));
    try testing.expectError(error.Invalid, Uuid.make("{0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57}"));
    try testing.expectError(error.Invalid, Uuid.make("0190c7a85b6e7d3f9a416c2e8f1b0d57"));
    try testing.expectError(error.Invalid, Uuid.make(""));
}

test "lossless host codecs round-trip exact spellings" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const s = try schema_mod.load(testing.allocator,
        \\import std/time (Date, Time, Instant, Duration)
        \\import std/uuid (Uuid)
        \\type T = { amt: Decimal, d: Date, t: Time, i: Instant, du: Duration, id: Uuid }
    , .{ .module = "local" });
    defer s.deinit();
    var cs = try decoding.Codecs.init(testing.allocator, &.{
        codecs.decimal.erased(),
        codecs.date.erased(),
        codecs.time.erased(),
        codecs.instant.erased(),
        codecs.duration.erased(),
        codecs.uuid.erased(),
    });
    defer cs.deinit(testing.allocator);
    const input =
        \\{ amt: 19.90, d: Date("0000-02-29"), t: Time("14:30:00.250"),
        \\  i: Instant("2026-11-09T14:30:00.250+00:00"), du: Duration("PT0.000S"),
        \\  id: Uuid("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57") }
    ;
    const def = s.get("T").?;
    const d = try decoding.decodeText(a, a, def, input, .{ .codecs = &cs });
    try testing.expectEqualStrings("19.90", codecs.decimal.get(d.get("amt").?).?.text);
    try testing.expectEqualStrings("0000-02-29", codecs.date.get(d.get("d").?).?.text);
    try testing.expectEqualStrings("14:30:00.250", codecs.time.get(d.get("t").?).?.text);
    try testing.expectEqualStrings("2026-11-09T14:30:00.250+00:00", codecs.instant.get(d.get("i").?).?.text);
    try testing.expectEqualStrings("PT0.000S", codecs.duration.get(d.get("du").?).?.text);
    try testing.expectEqualStrings("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57", codecs.uuid.get(d.get("id").?).?.text);
    const encoded = try decoding.encode(a, def, d, .{ .codecs = &cs });
    const canon = try canonical.canonical(a, encoded, .{});
    try testing.expectEqualStrings(
        \\{amt:19.90,d:Date("0000-02-29"),du:Duration("PT0.000S"),i:Instant("2026-11-09T14:30:00.250+00:00"),id:Uuid("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57"),t:Time("14:30:00.250")}
    , canon);
}
