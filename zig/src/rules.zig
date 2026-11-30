//! Packages' rules (spec/packages.md §6, §7): a rule decides which of the
//! values its type's schema accepts are values of the type. It belongs to a
//! type id (`@haus-fmt/money@1#Currency`), is checked on every value of the
//! type that is decoded, encoded or checked, before any codec of the type
//! and whatever codecs the application set, and is handed the value the
//! schema decoded, free of codecs (`Decoded.schemaView`).
//!
//! This binding has the rules of the official packages built in
//! (`official`), each one in its manifest's `rules`: `iso` of
//! `@haus-fmt/money` (on `Currency`; a `Money` is covered through its
//! currency), `wgs84` of `@haus-fmt/geo` (on `LatLng` and `BBox`) and
//! `rfc9562` of `@haus-fmt/uuid` (on `Uuid`). A program supplies a rule of
//! another package with `Rule` (`packages.Options.rules`, or a `Package`
//! bundle's `rules`).

const std = @import("std");
const decoding = @import("decode.zig");
const Decoded = decoding.Decoded;
const Reason = decoding.Reason;

/// The implementation of a package's rule for one type.
///
///     const ulid: haus.Rule = .{ .type_id = "@acme/ids@1#Id", .name = "ulid", .check = checkUlid };
///     fn checkUlid(d: haus.Decoded, reason: *haus.decoding.Reason) error{Rejected}!void {
///         if (d.variant.args[0].string.len != 26) return reason.reject("an id has 26 characters", .{});
///     }
pub const Rule = struct {
    /// The id of the type it is the rule of (spec §13.3, "Identity").
    type_id: []const u8,
    /// The rule's name, as the package's manifest gives it (`iso`).
    name: []const u8,
    /// Accepts the value, or rejects it with one reason (`reason.reject`),
    /// which becomes the message of `rule-rejected`. `d` is the value the
    /// type's schema decoded, with no codec's host value in it (no `.host`),
    /// in the default representation of `Decoded`. `reason.context` is
    /// this rule's `context`.
    check: *const fn (d: Decoded, reason: *Reason) error{Rejected}!void,
    /// Data of the implementation's own, handed to `check` as
    /// `reason.context` (the C ABI's rules keep their callback here).
    context: ?*const anyopaque = null,
};

// ── @haus-fmt/money: iso ─────────────────────────────────────

/// The rule `iso` of `@haus-fmt/money` (extensions/money/rules/iso.md):
/// a `Currency` is a tag of three letters A–Z with no payload. A `Money` has
/// no rule of its own: its currency is a `Currency`, checked as one.
pub const money = struct {
    pub const currency_id = "@haus-fmt/money@1#Currency";
    pub const money_id = "@haus-fmt/money@1#Money";

    pub fn acceptsCurrency(d: Decoded, reason: *Reason) error{Rejected}!void {
        const tag, const args = switch (d) {
            .unknown => |u| .{ u.tag, u.args.len },
            .variant => |t| .{ t.tag, t.args.len },
            else => return reason.reject("not a currency: a tag of three letters A–Z", .{}),
        };
        if (args != 0) return reason.reject("{s} has a payload: a currency is a bare tag", .{tag});
        if (tag.len != 3) return reason.reject("{s} is not a currency: three letters A–Z (ISO 4217)", .{tag});
        for (tag) |c| if (c < 'A' or c > 'Z') return reason.reject("{s} is not a currency: three letters A–Z (ISO 4217)", .{tag});
    }

    pub const iso: Rule = .{ .type_id = currency_id, .name = "iso", .check = acceptsCurrency };
};

// ── @haus-fmt/geo: wgs84 ─────────────────────────────────────

/// The rule `wgs84` of `@haus-fmt/geo` (extensions/geo/rules/wgs84.md):
/// latitudes in −90…90 and longitudes in −180…180 (no NaN or infinity),
/// and a box's south-west corner not north of its north-east one.
pub const geo = struct {
    pub const lat_lng_id = "@haus-fmt/geo@1#LatLng";
    pub const bbox_id = "@haus-fmt/geo@1#BBox";

    pub const Point = struct { lat: f64, lng: f64 };

    /// The latitude and longitude of a decoded `LatLng`, as the schema
    /// decoded it (`Decoded.schemaValue`), also under a codec's host value.
    pub fn point(d0: Decoded) ?Point {
        const d = d0.schemaValue();
        if (d != .variant or d.variant.args.len != 2) return null;
        const lat = d.variant.args[0].schemaValue();
        const lng = d.variant.args[1].schemaValue();
        if (lat != .float64 or lng != .float64) return null;
        return .{ .lat = lat.float64, .lng = lng.float64 };
    }

    pub fn acceptsLatLng(d: Decoded, reason: *Reason) error{Rejected}!void {
        const p = point(d) orelse return reason.reject("not a LatLng", .{});
        if (!(p.lat >= -90 and p.lat <= 90)) return reason.reject("the latitude {d} is outside −90…90", .{p.lat});
        if (!(p.lng >= -180 and p.lng <= 180)) return reason.reject("the longitude {d} is outside −180…180", .{p.lng});
    }

    pub fn acceptsBBox(d0: Decoded, reason: *Reason) error{Rejected}!void {
        const d = d0.schemaValue();
        if (d != .variant or d.variant.args.len != 2) return reason.reject("not a BBox", .{});
        const sw = d.variant.args[0];
        const ne = d.variant.args[1];
        // Each corner is a LatLng, checked as one where it was decoded; a
        // BBox handed over another way is checked whole.
        try acceptsLatLng(sw, reason);
        try acceptsLatLng(ne, reason);
        const a = point(sw).?;
        const b = point(ne).?;
        if (a.lat > b.lat) return reason.reject("the south-west corner ({d}) is north of the north-east one ({d})", .{ a.lat, b.lat });
    }

    pub const wgs84_lat_lng: Rule = .{ .type_id = lat_lng_id, .name = "wgs84", .check = acceptsLatLng };
    pub const wgs84_bbox: Rule = .{ .type_id = bbox_id, .name = "wgs84", .check = acceptsBBox };
};

// ── @haus-fmt/uuid: rfc9562 ──────────────────────────────────

/// The rule `rfc9562` of `@haus-fmt/uuid` (extensions/uuid/rules/rfc9562.md):
/// the string of a `Uuid` is the text form of RFC 9562 in lowercase, 36
/// characters with hyphens at positions 9, 14, 19 and 24 (from 1) and
/// `0`–`9`, `a`–`f` everywhere else. No version or variant check.
pub const uuid = struct {
    pub const uuid_id = "@haus-fmt/uuid@1#Uuid";

    /// Whether `s` is a UUID's text form as the rule accepts it.
    pub fn valid(s: []const u8) bool {
        // 36 characters: a character that isn't ASCII is no hex digit, so
        // counting bytes gives the same answer.
        if (s.len != 36) return false;
        for (s, 0..) |c, i| switch (i) {
            8, 13, 18, 23 => if (c != '-') return false,
            else => if (!((c >= '0' and c <= '9') or (c >= 'a' and c <= 'f'))) return false,
        };
        return true;
    }

    pub fn acceptsUuid(d: Decoded, reason: *Reason) error{Rejected}!void {
        if (d != .variant or d.variant.args.len != 1 or d.variant.args[0] != .string) return reason.reject("not a Uuid", .{});
        const s = d.variant.args[0].string;
        if (!valid(s)) return reason.reject("not a UUID in the lowercase text form of RFC 9562 (8-4-4-4-12 hexadecimal digits a–f, 0–9)", .{});
    }

    pub const rfc9562: Rule = .{ .type_id = uuid_id, .name = "rfc9562", .check = acceptsUuid };
};

/// Every rule of the official packages, by type id.
pub const official = [_]*const Rule{ &money.iso, &geo.wgs84_lat_lng, &geo.wgs84_bbox, &uuid.rfc9562 };

/// The built-in rule of the type `type_id`, if an official package gives
/// it one.
pub fn builtIn(type_id: []const u8) ?*const Rule {
    for (official) |r| if (std.mem.eql(u8, r.type_id, type_id)) return r;
    return null;
}

test "the text form of a UUID" {
    try std.testing.expect(uuid.valid("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57"));
    try std.testing.expect(!uuid.valid("0190C7A8-5B6E-7D3F-9A41-6C2E8F1B0D57"));
    try std.testing.expect(!uuid.valid("0190c7a85b6e7d3f9a416c2e8f1b0d57"));
    try std.testing.expect(!uuid.valid("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d5\u{0667}"));
    try std.testing.expect(builtIn("@haus-fmt/money@1#Money") == null);
    try std.testing.expectEqualStrings("iso", builtIn("@haus-fmt/money@1#Currency").?.name);
}
