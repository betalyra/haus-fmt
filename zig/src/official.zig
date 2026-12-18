//! The texts this binding has built in: the official packages
//! (packages.md §3), `@haus-fmt/money`, `@haus-fmt/geo` and `@haus-fmt/net`,
//! part of every compile, their rules in their schemas (packages.md §6);
//! and the standard modules (spec §13.2), `std/time` and `std/uuid`. A
//! schema imports them by name; nothing gives them to a build, and a package
//! given with an official package's name must be byte for byte the same
//! (`packages.official.not-replaced`).
//!
//! The texts are the files of ../extensions and ../spec/std at the
//! version this binding ships, byte for byte (`src/official/`, checked by
//! `zig build test`).

const std = @import("std");

pub const File = struct {
    /// The package's name (`@haus-fmt/money`).
    name: []const u8,
    /// The directory under ../extensions it comes from.
    dir: []const u8,
    manifest: []const u8,
    schema: []const u8,
};

pub const money: File = .{
    .name = "@haus-fmt/money",
    .dir = "money",
    .manifest = @embedFile("official/money/package.haus"),
    .schema = @embedFile("official/money/schema.haus"),
};

pub const geo: File = .{
    .name = "@haus-fmt/geo",
    .dir = "geo",
    .manifest = @embedFile("official/geo/package.haus"),
    .schema = @embedFile("official/geo/schema.haus"),
};

pub const net: File = .{
    .name = "@haus-fmt/net",
    .dir = "net",
    .manifest = @embedFile("official/net/package.haus"),
    .schema = @embedFile("official/net/schema.haus"),
};

pub const all = [_]*const File{ &money, &geo, &net };

/// The scope reserved for the official packages (packages.md §3,
/// `packages.official.scope-reserved`): a package given with another name
/// in it breaks the rules of a manifest's name.
pub const scope = "@haus-fmt/";

/// The official packages' names, for messages.
pub const names = "@haus-fmt/money, @haus-fmt/geo, @haus-fmt/net";

/// The official package named `name`, if it is one.
pub fn byName(name: []const u8) ?*const File {
    for (all) |p| if (std.mem.eql(u8, p.name, name)) return p;
    return null;
}

/// A standard module (spec §13.2): its schema, with its types' rules in
/// the rule language, byte for byte the file of ../spec/std (checked by
/// `zig build test`). A schema imports it as `std/<name>`.
pub const StdModule = struct {
    /// The module's name after `std/` (`time`).
    name: []const u8,
    schema: []const u8,
    /// The types it defines, in the order of its schema (tested).
    types: []const []const u8,

    /// Whether `id` is the id of one of its types (`std/time#Date`).
    pub fn hasId(m: *const StdModule, id: []const u8) bool {
        const hash = std.mem.indexOfScalar(u8, id, '#') orelse return false;
        if (!std.mem.startsWith(u8, id, "std/") or !std.mem.eql(u8, id[4..hash], m.name)) return false;
        for (m.types) |t| if (std.mem.eql(u8, t, id[hash + 1 ..])) return true;
        return false;
    }
};

pub const std_time: StdModule = .{
    .name = "time",
    .schema = @embedFile("official/std/time.schema.haus"),
    .types = &.{ "Date", "Time", "DateTime", "Instant", "ZonedDateTime", "Duration", "YearMonth", "TimeZone" },
};
pub const std_uuid: StdModule = .{
    .name = "uuid",
    .schema = @embedFile("official/std/uuid.schema.haus"),
    .types = &.{"Uuid"},
};

pub const std_modules = [_]*const StdModule{ &std_time, &std_uuid };

/// The standard module `std/<name>`, if it is one.
pub fn stdModule(name: []const u8) ?*const StdModule {
    for (std_modules) |m| if (std.mem.eql(u8, m.name, name)) return m;
    return null;
}
