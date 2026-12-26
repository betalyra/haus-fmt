//! Number literals (spec §3, grammar `number`): scanning, limits and the
//! normalized literal of spec §2.

const std = @import("std");
const Limits = @import("value.zig").Limits;
const Code = @import("errors.zig").Code;

pub const Base = enum { decimal, hex, binary };

/// A literal as written, scanned: where it ends, and what the limits need.
pub const Scanned = struct {
    end: usize,
    base: Base,
    /// Hex or binary digits, `_` not counted.
    digits: usize,
    /// The absolute value of the exponent, saturated at maxInt(u64): an
    /// exponent of any length compares correctly against a limit (a u32).
    exponent: u64,
};

pub const ScanResult = union(enum) {
    ok: Scanned,
    err: Code,
};

fn isDigit(c: u8) bool {
    return c >= '0' and c <= '9';
}
fn isHex(c: u8) bool {
    return isDigit(c) or (c >= 'a' and c <= 'f') or (c >= 'A' and c <= 'F');
}
fn isBin(c: u8) bool {
    return c == '0' or c == '1';
}
/// What may not follow a number (grammar: `[A-Za-z0-9_.]`).
fn isNumberTail(c: u8) bool {
    return isHex(c) or (c >= 'g' and c <= 'z') or (c >= 'G' and c <= 'Z') or c == '_' or c == '.';
}

/// Digits of one class with `_` only between two of them, from `i`;
/// returns the end, or null if there is no digit at `i` or a `_` isn't
/// followed by a digit.
fn digitRun(text: []const u8, start: usize, comptime class: fn (u8) bool, count: *usize) ?usize {
    var i = start;
    if (i >= text.len or !class(text[i])) return null;
    while (i < text.len) {
        if (class(text[i])) {
            count.* += 1;
            i += 1;
        } else if (text[i] == '_') {
            if (i + 1 < text.len and class(text[i + 1])) {
                i += 1;
            } else return null;
        } else break;
    }
    return i;
}

/// Scans the literal starting at `start` (a `-` or a digit) and checks it
/// against the limits: `invalid-number`, `number-too-long` or
/// `exponent-too-large`.
pub fn scan(text: []const u8, start: usize, limits: Limits) ScanResult {
    const s = scanLiteral(text, start) orelse return .{ .err = .@"invalid-number" };
    if (checkLimits(s, start, limits)) |code| return .{ .err = code };
    return .{ .ok = s };
}

/// The end of the literal starting at `start` if it is a plain decimal, as
/// most are: no `_`, no other base, no exponent, so it is normalized already;
/// null for any other text.
pub fn plainDecimal(text: []const u8, start: usize) ?usize {
    var i = start;
    if (i < text.len and text[i] == '-') i += 1;
    const whole = i;
    while (i < text.len and isDigit(text[i])) i += 1;
    if (i == whole or (text[whole] == '0' and i > whole + 1)) return null;
    if (i < text.len and text[i] == '.') {
        i += 1;
        const from = i;
        while (i < text.len and isDigit(text[i])) i += 1;
        if (i == from) return null;
    }
    return if (i < text.len and isNumberTail(text[i])) null else i;
}

/// Whether `text` as a whole is a number literal (grammar `number`), in
/// any spelling and of any length: no limit is checked.
pub fn isLiteral(text: []const u8) bool {
    const s = scanLiteral(text, 0) orelse return false;
    return s.end == text.len;
}

/// The limit a literal scanned from `start` breaks, if any:
/// `number-too-long` or `exponent-too-large` (spec §7).
pub fn checkLimits(s: Scanned, start: usize, limits: Limits) ?Code {
    if (s.end - start > limits.max_number_length) return .@"number-too-long";
    if (s.base == .hex and s.digits > limits.maxHexDigits()) return .@"number-too-long";
    if (s.exponent > limits.max_exponent) return .@"exponent-too-large";
    return null;
}

/// The literal starting at `start`, scanned without limits; null if it
/// isn't one (`invalid-number`).
fn scanLiteral(text: []const u8, start: usize) ?Scanned {
    const invalid: ?Scanned = null;
    var i = start;
    if (i < text.len and text[i] == '-') i += 1;
    if (i >= text.len) return invalid;
    var digits: usize = 0;
    var base: Base = .decimal;
    var exponent: u64 = 0;
    if (text[i] == '0' and i + 1 < text.len and text[i + 1] == 'x') {
        base = .hex;
        i = digitRun(text, i + 2, isHex, &digits) orelse return invalid;
    } else if (text[i] == '0' and i + 1 < text.len and text[i + 1] == 'b') {
        base = .binary;
        i = digitRun(text, i + 2, isBin, &digits) orelse return invalid;
    } else {
        var ignored: usize = 0;
        if (text[i] == '0') {
            i += 1;
        } else if (text[i] >= '1' and text[i] <= '9') {
            i = digitRun(text, i, isDigit, &ignored) orelse return invalid;
        } else return invalid;
        if (i < text.len and text[i] == '.') {
            i = digitRun(text, i + 1, isDigit, &ignored) orelse return invalid;
        }
        if (i < text.len and (text[i] == 'e' or text[i] == 'E')) {
            i += 1;
            if (i < text.len and (text[i] == '+' or text[i] == '-')) i += 1;
            const from = i;
            i = digitRun(text, i, isDigit, &ignored) orelse return invalid;
            // Saturating: once past any u32 limit, it stays past it.
            for (text[from..i]) |c| {
                if (c == '_') continue;
                exponent = exponent *| 10 +| (c - '0');
            }
        }
    }
    if (i < text.len and isNumberTail(text[i])) return invalid;
    return .{ .end = i, .base = base, .digits = digits, .exponent = exponent };
}

/// The limit the normalized literal of `literal`, a valid one, breaks
/// whatever its digits are (spec §7), found from its length alone: null
/// means that `appendNormalized` has little to do, and `checkLimits` on
/// what it gives decides.
pub fn normalizedLimit(literal: []const u8, limits: Limits) ?Code {
    const max: u64 = limits.max_number_length;
    var s = literal;
    if (s[0] == '-') s = s[1..];
    if (s.len >= 2 and (s[1] == 'x' or s[1] == 'b')) {
        // The digits without leading zeros: the first is at least 1, so n
        // of them make a number of at least (n − 1)·bits·log10(2) digits.
        const n = countDigits(std.mem.trimStart(u8, s[2..], "0_"));
        const bits = (n -| 1) * @as(u64, if (s[1] == 'x') 4 else 1);
        // 0.301 < log10(2).
        return if (bits / 1000 * 301 >= max) .@"number-too-long" else null;
    }
    const e = std.mem.indexOfAny(u8, s, "eE") orelse return if (countDigits(s) > max) .@"number-too-long" else null;
    const exponent = std.mem.trimStart(u8, s[e + 1 ..], "+-0_");
    return if (countDigits(s[0..e]) + countDigits(exponent) > max) .@"number-too-long" else null;
}

/// The characters of `s` that aren't separators.
fn countDigits(s: []const u8) u64 {
    return s.len - std.mem.countScalar(u8, s, '_');
}

/// Appends the normalized literal (spec §2) of a valid literal: separators
/// removed, the exponent as `e` and its value (no `+`, no leading zeros, no
/// `-` on zero), hex and binary as decimal integers with their sign.
pub fn appendNormalized(gpa: std.mem.Allocator, out: *std.ArrayList(u8), literal: []const u8) !void {
    var s = literal;
    if (s.len > 0 and s[0] == '-') {
        try out.append(gpa, '-');
        s = s[1..];
    }
    if (s.len >= 2 and s[0] == '0' and (s[1] == 'x' or s[1] == 'b')) {
        return appendDecimal(gpa, out, s[2..], if (s[1] == 'x') 16 else 2);
    }
    var i: usize = 0;
    while (i < s.len and s[i] != 'e' and s[i] != 'E') : (i += 1) {
        if (s[i] != '_') try out.append(gpa, s[i]);
    }
    if (i == s.len) return;
    try out.append(gpa, 'e');
    i += 1;
    var negative = false;
    if (s[i] == '+' or s[i] == '-') {
        negative = s[i] == '-';
        i += 1;
    }
    // Skip leading zeros (and separators among them).
    while (i < s.len and (s[i] == '0' or s[i] == '_')) i += 1;
    if (i == s.len) return out.append(gpa, '0');
    if (negative) try out.append(gpa, '-');
    for (s[i..]) |c| if (c != '_') try out.append(gpa, c);
}

/// Appends the decimal form of the digits (`_` allowed) in `base`.
fn appendDecimal(gpa: std.mem.Allocator, out: *std.ArrayList(u8), digits: []const u8, base: u32) !void {
    // Little-endian limbs of 10^19. The digits are taken in chunks of 60
    // bits (15 hex digits, 60 binary ones), the short chunk first, and each
    // chunk is one pass over the limbs: limbs · 2^60 + chunk. A limb times
    // 2^60 stays below 2^124, and its quotient by 10^19 is a multiplication
    // by a reciprocal, no division instruction. So the passes
    // are few and cheap (spec §7, "Work": the literal is within the limits
    // already): 829 hex digits are 56 passes over at most 53 limbs.
    const bits: u6 = if (base == 16) 4 else 1;
    const chunk: usize = 60 / @as(usize, bits);
    var count: usize = 0;
    for (digits) |c| count += @intFromBool(c != '_');
    if (count == 0) return out.append(gpa, '0');
    var limbs: std.ArrayList(u64) = .empty;
    defer limbs.deinit(gpa);
    // 10^19 > 2^63: a limb holds at least 63 bits of the value.
    try limbs.ensureTotalCapacity(gpa, count * bits / 63 + 1);
    var value: u64 = 0;
    var taken: usize = 0;
    var wanted = (count - 1) % chunk + 1;
    for (digits) |c| {
        if (c == '_') continue;
        value = value << bits | (std.fmt.charToDigit(c, 16) catch unreachable);
        taken += 1;
        if (taken < wanted) continue;
        var carry = value;
        for (limbs.items) |*limb| {
            // limb · 2^60 doesn't depend on the carry: its quotient is
            // computed apart, and the carry (at most 2^60) adds 1 at most.
            // So the chain from limb to limb is an addition, not a division.
            const qr = divRemLimb(@as(u128, limb.*) << 60);
            if (qr.rem >= limb_base - carry) {
                limb.* = qr.rem - (limb_base - carry);
                carry = qr.quot + 1;
            } else {
                limb.* = qr.rem + carry;
                carry = qr.quot;
            }
        }
        if (carry > 0) try limbs.append(gpa, carry);
        value = 0;
        taken = 0;
        wanted = chunk;
    }
    if (limbs.items.len == 0) return out.append(gpa, '0');
    const top = limbs.items[limbs.items.len - 1];
    var buf: [19]u8 = undefined;
    try out.appendSlice(gpa, std.fmt.bufPrint(&buf, "{d}", .{top}) catch unreachable);
    try out.ensureUnusedCapacity(gpa, (limbs.items.len - 1) * 19);
    var k = limbs.items.len - 1;
    while (k > 0) {
        k -= 1;
        // Nineteen digits, leading zeros kept.
        var limb = limbs.items[k];
        const part = out.addManyAsSliceAssumeCapacity(19);
        var j: usize = 19;
        while (j > 0) {
            j -= 1;
            part[j] = '0' + @as(u8, @intCast(limb % 10));
            limb /= 10;
        }
    }
}

/// 10^19, the largest power of ten in 64 bits. Its top bit is set, as the
/// division below needs.
const limb_base: u64 = 10_000_000_000_000_000_000;
/// floor((2^128 - 1) / limb_base) - 2^64, the reciprocal of Möller and
/// Granlund ("Improved division by invariant integers", 2011, algorithm 4).
const limb_reciprocal: u64 = @intCast(std.math.maxInt(u128) / @as(u128, limb_base) - (1 << 64));

/// `x / limb_base` and `x % limb_base` for `x < limb_base * 2^64`, with one
/// multiplication and no division instruction (Möller and Granlund,
/// algorithm 4).
fn divRemLimb(x: u128) struct { quot: u64, rem: u64 } {
    const hi: u64 = @intCast(x >> 64);
    const lo: u64 = @truncate(x);
    const q = @as(u128, limb_reciprocal) * hi +% x;
    var quot: u64 = @as(u64, @intCast(q >> 64)) +% 1;
    var rem: u64 = lo -% quot *% limb_base;
    if (rem > @as(u64, @truncate(q))) {
        quot -%= 1;
        rem +%= limb_base;
    }
    if (rem >= limb_base) {
        quot += 1;
        rem -= limb_base;
    }
    return .{ .quot = quot, .rem = rem };
}

/// Whether `s` is a normalized literal (spec §2): what parsing gives, and
/// what writers accept as a number built in code.
pub fn isNormalized(s: []const u8) bool {
    var i: usize = 0;
    if (i < s.len and s[i] == '-') i += 1;
    if (i >= s.len) return false;
    if (s[i] == '0') {
        i += 1;
    } else if (s[i] >= '1' and s[i] <= '9') {
        while (i < s.len and isDigit(s[i])) i += 1;
    } else return false;
    if (i < s.len and s[i] == '.') {
        i += 1;
        const from = i;
        while (i < s.len and isDigit(s[i])) i += 1;
        if (i == from) return false;
    }
    if (i < s.len and s[i] == 'e') {
        i += 1;
        if (i < s.len and s[i] == '-') {
            i += 1;
            if (i >= s.len or s[i] < '1' or s[i] > '9') return false;
        } else if (i < s.len and s[i] == '0') {
            return i + 1 == s.len;
        }
        if (i >= s.len or s[i] < '1' or s[i] > '9') return false;
        while (i < s.len and isDigit(s[i])) i += 1;
    }
    return i == s.len;
}

/// For a normalized literal: the length of its integer part's digits when
/// it is an integer (no fraction, no exponent), else null.
pub fn integerDigits(s: []const u8) ?usize {
    const body = if (s.len > 0 and s[0] == '-') s[1..] else s;
    for (body) |c| if (!isDigit(c)) return null;
    return body.len;
}

fn testNormalize(literal: []const u8, expected: []const u8) !void {
    const gpa = std.testing.allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try appendNormalized(gpa, &out, literal);
    try std.testing.expectEqualStrings(expected, out.items);
    try std.testing.expect(isNormalized(out.items));
}

test "normalized literals" {
    try testNormalize("1_000", "1000");
    try testNormalize("0xFF", "255");
    try testNormalize("-0x0", "-0");
    try testNormalize("0b1010_1010", "170");
    try testNormalize("1E+05", "1e5");
    try testNormalize("1e-0", "1e0");
    try testNormalize("-0e-0", "-0e0");
    try testNormalize("1_000.000_1e1_0", "1000.0001e10");
    try testNormalize("19.90", "19.90");
    try testNormalize("0x1_0000_0000_0000_0000", "18446744073709551616");
    try testNormalize("0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF", "340282366920938463463374607431768211455");
    try testNormalize("0b" ++ "1111111111111111111111111111111111111111111111111111111111111111", "18446744073709551615");
    try testNormalize("0x0000000000000001", "1");
    try std.testing.expect(!isNormalized("1e+5"));
    try std.testing.expect(!isNormalized("01"));
    try std.testing.expect(!isNormalized("1e05"));
    try std.testing.expect(!isNormalized("1e-0"));
}

test "plainDecimal agrees with scan" {
    for ([_][]const u8{ "0", "-0", "12,", "-1.50]", "1.0 ", "00", "01", "-", "1.", "1.x", "1_0", "0x1", "0b1", "1e5", "1.5E1", "1.5.", "1a", "+1", "" }) |text| {
        const end = plainDecimal(text, 0) orelse continue;
        try std.testing.expectEqual(end, scan(text, 0, .{}).ok.end);
        try std.testing.expect(isNormalized(text[0..end]));
    }
    for ([_][]const u8{ "00", "01", "-", "1.", "1.x", "1_0", "0x1", "1e5", "1a", "" }) |text| try std.testing.expectEqual(null, plainDecimal(text, 0));
}

test "scan" {
    const l = Limits{};
    try std.testing.expectEqual(Code.@"invalid-number", scan("007", 0, l).err);
    try std.testing.expectEqual(Code.@"invalid-number", scan("1.", 0, l).err);
    try std.testing.expectEqual(Code.@"invalid-number", scan("0X1", 0, l).err);
    try std.testing.expectEqual(Code.@"invalid-number", scan("1_", 0, l).err);
    try std.testing.expectEqual(Code.@"invalid-number", scan("-", 0, l).err);
    try std.testing.expectEqual(Code.@"exponent-too-large", scan("1e6145", 0, l).err);
    try std.testing.expectEqual(@as(usize, 6), scan("1e6144,", 0, l).ok.end);
    try std.testing.expectEqual(@as(usize, 1), scan("1-2", 0, l).ok.end);
}

test "exponents of any length" {
    const l = Limits{};
    // The boundary, both signs.
    try std.testing.expectEqual(@as(u64, 6144), scan("1e6144", 0, l).ok.exponent);
    try std.testing.expectEqual(@as(u64, 6144), scan("1e-6144", 0, l).ok.exponent);
    try std.testing.expectEqual(@as(u64, 6144), scan("1e0_006_144", 0, l).ok.exponent);
    // Just beyond, both signs.
    try std.testing.expectEqual(Code.@"exponent-too-large", scan("1e6145", 0, l).err);
    try std.testing.expectEqual(Code.@"exponent-too-large", scan("1e-6145", 0, l).err);
    // Beyond u32 and u64: saturated, still compared, never an overflow.
    try std.testing.expectEqual(Code.@"exponent-too-large", scan("1e4294967296", 0, l).err);
    try std.testing.expectEqual(Code.@"exponent-too-large", scan("1e-99999999999999999999999999", 0, l).err);
    const huge = Limits{ .max_number_length = std.math.maxInt(u32), .max_exponent = std.math.maxInt(u32) };
    try std.testing.expectEqual(@as(u64, 4294967295), scan("1e4294967295", 0, huge).ok.exponent);
    try std.testing.expectEqual(Code.@"exponent-too-large", scan("1e4294967296", 0, huge).err);
    try std.testing.expectEqual(@as(u64, std.math.maxInt(u64)), scanLiteral("1e99999999999999999999999999", 0).?.exponent);
    // Syntax alone, no limit.
    try std.testing.expect(isLiteral("1e99999999999999999999999999"));
    try std.testing.expect(isLiteral("-0x1_F"));
    try std.testing.expect(!isLiteral("1e"));
    try std.testing.expect(!isLiteral("1 "));
    try std.testing.expect(!isLiteral(""));
}

test "hex literals at the digit limit" {
    // Expected values from Python's int(x, 16), not from this code.
    const fs: [829]u8 = @splat('F');
    const zeros: [828]u8 = @splat('0');
    const cases = [_][2][]const u8{
        .{ "0x" ++ fs, "164234964807013028240249441062194481953144051752131477468311245646927324254404654772745904991605240992921002852135344761002405681372336240870169765953973393094296632765013362813020432606625105383474587438786740548166732265307106883232362781112099779703125409164605006026534576320722199331277510996380688506951414287508848272078297365385569618566122144141954400755826896743108898288587874761216724554699771858107112562234232948645902318315401631619183911286592604964139905911776715064657973419327991091490555226633581310625704030770858688577686208120337410217424770322420297186704445945167884103430816997616560035488653171055424185809713956922054293830378903440588851880145740571301935777430587586878950249156453176414254731831060300029768390406158020882745188672430615119994225045597252611017846707424211105293945013943871139451848545539069888856779961794922368444726560389164764991761007570217245649524005137037477216664129769956010017114026614917086286635032197456350937956758343625740535554113535" },
        .{ "0x1" ++ zeros, "10264685300438314265015590066387155122071503234508217341769452852932957765900290923296619061975327562057562678258459047562650355085771015054385610372123337068393539547813335175813777037914069086467161714924171284260420766581694180202022673819506236231445338072787812876658411020045137458204844437273793031684463392969303017004893585336598101160382634008872150047239181046444306143036742172576045284668735741131694535139639559290368894894712601976198994455412037810258744119486044691541123338707999443218159701664598831914106501923178668036105388007521088138589048145151268574169027871572992756464426062351035002218040823190964011613107122307628393364398681465036803242509108785706370986089411724179934390572278323525890920739441268751860524400384876305171574292026913444999639065349828288188615419214013194080871563371491946215740534096191868053548747612182648027795410024322797811985062973138577853095250321064842326041508110622250626069626663432317892914689512341021933622297396476608783472132096" },
        .{ "0x69f6C09DA1AcCA28B8cB22AFb6e890f3bDbBCA1fDA1dCfBA2b9de41D3aE2Ce84bdF4F74Aaa9CBeDE4aafb4d5F8E9dfAc4EE644eC37CA7038846aEce9aA4c205DD2c6CadBf3f00D87fA05aeC5d016bCf6750D9ACC24cB85A58A7AcdDAcC208B27dBD530D3A2Ef8dbd4FF7bb85ed7e8fCC1AefDE70eBf6034A33CFC94DB5EEA1Cf00d0ff810BEbB8AAcc57a3C744cdAfd0Faa0B170b5AA4Df1d47b218EB371671EdAE01DDB7c551d4eDFbBce5375477DeEbFAc6314BdD6CeaA32C0608Eb7c3C3B2bE82820Ae6fB45DDB1a5f42adcF2B153c06E967B79F37FCED4F10cEBF5E36e0bdA71DEB26333d39a8FbEbd62ADA4EFdbec59AdD1EcC5EBbB3519975CFAf934bCaBB667894bbfECcA91dDcBbB7ac926E82AFbEac4c848a7c8c3459fEADef96Be7082daDDf1EC5d8391ca582e0B5A13F937aC247AEE849f2AADCEDf04D0fbC5E49c49F918c9b15afa9A9bDb1aE657AD2357cB61fcc97742c442c1729B52D4bbB53a0efC4211bdAe2e1A3adA1Ed98E0b4fC2AbCFd0fd24F8dbc8481ccfdf02cFF27FD05EFabDAA8e8a473b858A36bdaEAd1a99C7970E33D9FbC0b1d1c41A4e9E", "67980365396232502683803674243416942339179550075389972296211036350331617775307298839779484649059770939160930648917474905447333023698907610844126561788690919284833216429415878955579579704236264795105252622153506169246312720197984987754784992280387066990758900581011022893098089727216970598429741167475116164684661517265321931002094245761797782222353805529754531520176023375390704238899926752606700921478357358466171112262578154603875202920977083734199620649412938256283555428492478147729078960167174891257983523824507568331307981388014756520339186540021280524798637293676410045088413636672397195926474745466789644034236724414076429721821234821233190219664701826530170545959989371169160004659639540809542866597550652054185299582004686357961698181790872733397222323041393032568192837400659496914340191350072246021903009904078562339515534844142171146240220435418466518534589663920510106764582184540343716758149357104303470498233652146231416371685759287362802063703689779033626329109290042529706254421662" },
        .{ "-0xfe14_de6d_3174_ee1b_c354_46ac_4520_13ea_16d1_8e84_0f07_4b76_1a38_7228_6bc2_869d_321f_3c79_ff50_28b9_b87d_f8b4_c591_fb4c_680b_f9b9_9c01_9071_19f5_7774_0972_1697_264f_12aa_bf02_5be1_c4bb_1e97_01a8_b9e3_2a14_40ca_9804_6d26_5f63_33b3_604a_1266_67c5_489d_a5f9_6093_929a_395d_c7b6_833d_a514_46a6_5702_7104_1546_3e33_c87f_9bfc_6988_aced_a4cd_4494_5764_f451_3ac1_63fe_dd01_f3fc_1db8_14c7_cdd1_3640_b4f6_f8d2_13eb_3c7c_8686_6ff8_9f57_0426_30e3_ae24_d684_0d93_4163_1b50_655b_4a8a_9bce_26af_c5c9_c29c_841c_121a_4c91_d98b_55d1_1584_1f5d_f71f_13e3_b143_5d90_5b6e_e78e_29af_31b6_f67e_4817_1478_effa_c0eb_f056_57a1_2b13_9e4c_8383_2b8f_4ecb_7284_99a3_a4b6_25ae_22bd_ef46_867c_8445_8d10_d1c5_c0b2_0b36_5ec0_f945_0215_1511_9345_f878_f3b8_0bca_01ab_8133_7aaf_4e3e_90b5_f1db_9ae3_a5d5_b79e_7fa7_4d92_c534_e9b0_472d_b1d0_056a_7e8f_182f_456d_01d5_4e31_c393_ad1c_3e21_21d1_510d_23f0_2605_8021_4ab8_0094_cd41_2fd5_f031_2532_ea5a_8bf7_8fa4_1d09_c6b4_5c92_b8a8_6203_56ee_1310_b0b4_1449_a41c_22dd_b5fc_55cb_fd1e_1f49_6d5c_bdc9_c030_bbd4_1f2b_c5b1_f98a_469b_c2ed", "-10187761065537403176351455053779399538808051350220629355655982563896027868943753047677653671164589605089368270488473329695553835540344070652090507337292648109448296235901148660442891935317122991850953547957841250099881390120169596597960380894731788613021016990033661722295550333300881122135559514193008819885442668174033527198598298670829232793818133820561641971987129310845333729647613566156233730928016301475266576577188854636165015952444197594882358960235676505028091293736115323988955394311438613023927599271330952133242755703791520736840215747112129171169242356493877910789574558580590859353097114709738813599704315166771013643753685599114466474600926058343492746498847549056456102248045767380162866655137370066995286599073404420810227991854661796928878116039788896286068933286838464082102744644022413847323294613428865737855050226076531450251844862199647001684315988023348709349919229610334708729319636932134256828571801897940242516483790557445670422143376919317321205635955248968918456058605" },
    };
    for (cases) |c| try testNormalize(c[0], c[1]);
}

test "hex and binary literals of every length agree with std.math.big" {
    // Every length up to the limit crosses each 60-bit chunk boundary of
    // appendDecimal; std.math.big converts on its own.
    const gpa = std.testing.allocator;
    var prng: std.Random.DefaultPrng = .init(829);
    const random = prng.random();
    var big: std.math.big.int.Managed = try .init(gpa);
    defer big.deinit();
    var literal: std.ArrayList(u8) = .empty;
    defer literal.deinit(gpa);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    for ([_]u8{ 16, 2 }) |base| {
        const max: usize = if (base == 16) 829 else 1000;
        for (1..max + 1) |len| {
            literal.clearRetainingCapacity();
            try literal.appendSlice(gpa, if (base == 16) "0x" else "0b");
            for (0..len) |k| {
                // All-ones at even lengths: the largest value, every carry.
                const d = if (len % 2 == 0) base - 1 else random.uintLessThan(u8, base);
                try literal.append(gpa, if (k == 0 and d == 0) '1' else "0123456789abcdef"[d]);
            }
            try big.setString(base, literal.items[2..]);
            const expected = try big.toString(gpa, 10, .lower);
            defer gpa.free(expected);
            out.clearRetainingCapacity();
            try appendNormalized(gpa, &out, literal.items);
            try std.testing.expectEqualStrings(expected, out.items);
        }
    }
}

test "divRemLimb agrees with division" {
    var prng: std.Random.DefaultPrng = .init(19);
    const random = prng.random();
    const top = @as(u128, limb_base) << 64;
    const edges = [_]u128{ 0, 1, limb_base - 1, limb_base, limb_base + 1, top - 1, top - limb_base, top - limb_base - 1 };
    for (edges) |x| try expectDivRem(x);
    for (0..100_000) |_| {
        const quot = random.int(u64);
        // Remainders near 0 and near limb_base too, where the corrections are.
        const rem = switch (random.uintLessThan(u8, 3)) {
            0 => random.uintLessThan(u64, 4),
            1 => limb_base - 1 - random.uintLessThan(u64, 4),
            else => random.uintLessThan(u64, limb_base),
        };
        try expectDivRem(@as(u128, quot) * limb_base + rem);
    }
}

fn expectDivRem(x: u128) !void {
    const qr = divRemLimb(x);
    try std.testing.expectEqual(x / limb_base, qr.quot);
    try std.testing.expectEqual(x % limb_base, qr.rem);
}
