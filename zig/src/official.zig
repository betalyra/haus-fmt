//! The official packages (packages.md §3): `@haus-fmt/money`,
//! `@haus-fmt/geo` and `@haus-fmt/uuid`, built into every compile, with
//! the implementations of every rule their manifests name (`rules.zig`).
//! A schema imports them by name; nothing gives them to a build, and a
//! package given with one of their names must be byte for byte the same
//! (`packages.official.not-replaced`).
//!
//! Their texts are the files of ../extensions at the version this binding
//! ships, byte for byte (`src/official/*/`, checked against ../extensions
//! by `zig build test`).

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

pub const uuid: File = .{
    .name = "@haus-fmt/uuid",
    .dir = "uuid",
    .manifest = @embedFile("official/uuid/package.haus"),
    .schema = @embedFile("official/uuid/schema.haus"),
};

pub const all = [_]*const File{ &money, &geo, &uuid };

/// The official package named `name`, if it is one.
pub fn byName(name: []const u8) ?*const File {
    for (all) |p| if (std.mem.eql(u8, p.name, name)) return p;
    return null;
}
