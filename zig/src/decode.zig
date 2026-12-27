//! Decoding with a schema (spec §15): which values each type accepts, the
//! decoded result, the error codes and the places (`$.items[2].price`), and
//! encoding a decoded result back to a value.

const std = @import("std");
const Allocator = std.mem.Allocator;
const v = @import("value.zig");
const Value = v.Value;
const errors = @import("errors.zig");
const Code = errors.Code;
const Diagnostic = errors.Diagnostic;
const Error = errors.Error;
const schema_mod = @import("schema.zig");
const Schema = schema_mod.Schema;
const Type = schema_mod.Type;
const Def = schema_mod.Def;
const canonical = @import("canonical.zig");
const number = @import("number.zig");
const StreamReader = @import("stream.zig").StreamReader;
const rulelang = @import("rulelang.zig");
const official = @import("official.zig");

/// A decoded value: what a type accepts, as this binding keeps it. Every
/// result encodes back to a value the type accepts (`encode`); the only
/// differences to the decoded value are those spec §15 allows (fields an
/// open record ignores, the spelling of a float, `-0` as an integer).
pub const Decoded = union(enum) {
    /// `Int`, `Int8` … `UInt64`: the decimal integer, `-0` as `0`.
    int: []const u8,
    float64: f64,
    float32: f32,
    /// `Decimal`: the normalized literal, scale and exponent kept.
    decimal: []const u8,
    string: []const u8,
    bytes: []const u8,
    array: []const Decoded,
    /// `Map v`: the entries, in the order they were written.
    map: []const Entry,
    /// A record type: the fields it lists that are present. A missing
    /// optional field is missing here too (spec §1).
    record: []const Entry,
    /// A tag the variant lists, with its decoded arguments (a record case
    /// has one argument, the record).
    variant: Tagged,
    /// A tag an open variant doesn't list: the tag and its arguments as
    /// parsed, untrusted (spec §15, "Unknown values").
    unknown: v.Variant,
    /// `Any`: the value as parsed.
    any: Value,
    /// `Secret a`: hidden (`Hidden`); `reveal` gives it out.
    secret: Hidden,
    /// A std/time value: its type and the checked text, as written.
    time: Time,
    /// A value of the host type a codec chose for its type (spec §13.4):
    /// `Codec(T).get` gives it out, `Codec(T).wrap` makes one to encode.
    host: Host,

    pub const Entry = struct { key: []const u8, value: Decoded };

    /// The value of a `Secret`, hidden (spec §15, "Hiding"): printing it
    /// (`{f}`), inspecting it (`{any}`: an opaque pointer) and `std.json`
    /// show `<redacted>` or nothing of it; the writers without a schema
    /// (`toValue`) refuse it. `reveal` is the one call that gives it out.
    pub const Hidden = struct {
        ptr: *const anyopaque,

        pub fn of(value: *const Decoded) Hidden {
            return .{ .ptr = value };
        }

        pub fn reveal(h: Hidden) Decoded {
            return @as(*const Decoded, @ptrCast(@alignCast(h.ptr))).*;
        }

        pub fn format(_: Hidden, w: *std.Io.Writer) std.Io.Writer.Error!void {
            try w.writeAll("<redacted>");
        }

        pub fn jsonStringify(_: Hidden, jws: anytype) !void {
            try jws.write("<redacted>");
        }
    };
    pub const Tagged = struct { tag: []const u8, args: []const Decoded = &.{} };
    pub const Time = struct { kind: schema_mod.TimeKind, text: []const u8 };
    pub const Host = struct {
        codec: *const AnyCodec,
        ptr: *const anyopaque,
        /// What the schema decoded, which the codec made this host value
        /// of (inner codecs' host values in it): null for a host value
        /// made in code (`Codec(T).wrap`).
        schema: ?*const Decoded = null,
    };

    /// What the schema decoded for this value: for a codec's host value,
    /// the value its codec was given; any other value is itself. Profile
    /// rules look at this (spec §13.4), never at what a codec made of it.
    pub fn schemaValue(d: Decoded) Decoded {
        return switch (d) {
            .host => |h| if (h.schema) |s| s.* else d,
            else => d,
        };
    }

    /// `d` with every host value inside replaced by what the schema decoded
    /// (`schemaValue`), at every level: the value a type's rule checks.
    /// Host values made in code are kept.
    pub fn schemaView(d: Decoded, arena: Allocator) Allocator.Error!Decoded {
        return switch (d) {
            .host => |h| if (h.schema) |s| s.schemaView(arena) else d,
            .array => |items| blk: {
                const out = try arena.alloc(Decoded, items.len);
                for (items, out) |x, *o| o.* = try x.schemaView(arena);
                break :blk .{ .array = out };
            },
            .map, .record => |entries| blk: {
                const out = try arena.alloc(Entry, entries.len);
                for (entries, out) |e, *o| o.* = .{ .key = e.key, .value = try e.value.schemaView(arena) };
                break :blk if (d == .map) .{ .map = out } else .{ .record = out };
            },
            .variant => |t| blk: {
                const out = try arena.alloc(Decoded, t.args.len);
                for (t.args, out) |x, *o| o.* = try x.schemaView(arena);
                break :blk .{ .variant = .{ .tag = t.tag, .args = out } };
            },
            .secret => |s| blk: {
                const inner = try arena.create(Decoded);
                inner.* = try s.reveal().schemaView(arena);
                break :blk .{ .secret = .of(inner) };
            },
            else => d,
        };
    }

    /// The field `key` of a record or map, if it is present.
    pub fn get(d: Decoded, key: []const u8) ?Decoded {
        const entries = switch (d) {
            .record, .map => |e| e,
            else => return null,
        };
        for (entries) |e| if (std.mem.eql(u8, e.key, key)) return e.value;
        return null;
    }

    /// The value a `Secret` hides, given out only by this explicit call.
    pub fn reveal(d: Decoded) Decoded {
        return switch (d) {
            .secret => |s| s.reveal(),
            else => d,
        };
    }

    /// Prints the decoded value for people, a `Secret` as `<redacted>`
    /// (spec §15, "Secrets").
    pub fn format(d: Decoded, w: *std.Io.Writer) std.Io.Writer.Error!void {
        switch (d) {
            .secret => try w.writeAll("<redacted>"),
            .int, .decimal => |s| try w.writeAll(s),
            .float64 => |f| try w.print("{d}", .{f}),
            .float32 => |f| try w.print("{d}", .{f}),
            .string => |s| try w.print("\"{f}\"", .{std.zig.fmtString(s)}),
            .bytes => |b| try w.print("x\"{x}\"", .{b}),
            .array => |items| {
                try w.writeByte('[');
                for (items, 0..) |x, i| {
                    if (i > 0) try w.writeAll(", ");
                    try x.format(w);
                }
                try w.writeByte(']');
            },
            .map, .record => |entries| {
                try w.writeByte('{');
                for (entries, 0..) |e, i| {
                    try w.writeAll(if (i > 0) ", " else " ");
                    try w.print("\"{f}\": ", .{std.zig.fmtString(e.key)});
                    try e.value.format(w);
                }
                try w.writeAll(if (entries.len > 0) " }" else "}");
            },
            .variant => |t| {
                try w.writeAll(t.tag);
                if (t.args.len > 0) {
                    try w.writeByte('(');
                    for (t.args, 0..) |x, i| {
                        if (i > 0) try w.writeAll(", ");
                        try x.format(w);
                    }
                    try w.writeByte(')');
                }
            },
            .unknown => |u| try w.print("<unknown {s}>", .{u.tag}),
            .any => try w.writeAll("<any>"),
            .time => |t| try w.print("{s}(\"{s}\")", .{ t.kind.typeName(), t.text }),
            .host => |h| try w.print("<{s}>", .{h.codec.id}),
        }
    }
};

// ── codecs (spec §13.4) ──────────────────────────────────────

/// Why a codec rejected a value: a message for people, kept in the struct.
/// A codec's rejection is `codec-rejected` (§13.4), whose cause is the
/// error the codec failed with.
pub const Reason = struct {
    buf: [160]u8 = undefined,
    len: usize = 0,

    pub fn message(r: *const Reason) []const u8 {
        return r.buf[0..r.len];
    }

    /// Sets the message and returns `err`, the codec's own error, which
    /// the decoder keeps as the rejection's cause (`Diagnostic.cause`):
    /// `return reason.fail(error.UnknownCurrency, "{s} is not taken", .{tag});`.
    pub fn fail(r: *Reason, err: anytype, comptime fmt: []const u8, args: anytype) @TypeOf(err) {
        r.say(fmt, args);
        return err;
    }

    /// Sets the message and returns `error.Rejected`, for
    /// `return reason.reject("{s} is not …", .{x});`.
    pub fn reject(r: *Reason, comptime fmt: []const u8, args: anytype) error{Rejected} {
        r.say(fmt, args);
        return error.Rejected;
    }

    /// Sets the message (cut to the buffer, the cut marked).
    pub fn say(r: *Reason, comptime fmt: []const u8, args: anytype) void {
        const out = std.fmt.bufPrint(&r.buf, fmt, args) catch blk: {
            const cut = "…";
            var w = std.Io.Writer.fixed(r.buf[0 .. r.buf.len - cut.len]);
            w.print(fmt, args) catch {};
            var n = w.end;
            while (n > 0 and (r.buf[n] & 0xC0) == 0x80) n -= 1;
            @memcpy(r.buf[n .. n + cut.len], cut);
            break :blk r.buf[0 .. n + cut.len];
        };
        r.len = out.len;
    }
};

/// What a codec's functions fail with: the codec's own error, kept as the
/// cause of `codec-rejected` (§13.4: `Diagnostic.cause`), with the message
/// of its `Reason` (or, without one, the error's name); or
/// `error.OutOfMemory`. `reason.reject(…)` fails with `error.Rejected`.
pub const CodecError = anyerror;

/// A codec with its host type erased, as `Codecs` keeps it (spec §13.4).
/// Make one with `Codec(T).init`.
pub const AnyCodec = struct {
    /// The id of the type it is for (`@haus-fmt/money@1#Money`,
    /// `std/time#Date`): a named type without arguments (§13.3, "Identity").
    id: []const u8,
    /// `@typeName` of the host type.
    host_type: []const u8,
    /// Takes what the schema decoded (inner codecs already applied) and
    /// gives the host value (a `.host`).
    decode: *const fn (arena: Allocator, d: Decoded, reason: *Reason) CodecError!Decoded,
    /// The other way: from what `decode` gave (or a value of the type's
    /// default host type) to the value the schema encodes.
    encode: *const fn (arena: Allocator, d: Decoded, reason: *Reason) CodecError!Decoded,
};

/// A codec whose host type is `T` (spec §13.4): `decode` maps what the
/// schema decoded to a `T`, or rejects it; `encode` maps a `T` back to the
/// type's decoded value, so that decoding it again gives the same `T`.
/// It never changes what a value means. A codec for a type that holds
/// other codecs' types receives their host values (inner codecs run first).
/// The type's rule has run before it, on what the schema decoded
/// (packages.md §7): a codec chooses the host type and may reject more,
/// never less; it carries no rule.
///
/// Both functions may fail with any error of their own (`!T`), which is
/// the rejection's cause; `reason` holds its message.
///
///     const date = haus.decoding.Codec(Date).init("std/time#Date", decodeDate, encodeDate);
///     var codecs = try haus.decoding.Codecs.init(gpa, &.{date.erased()});
pub fn Codec(comptime T: type) type {
    return struct {
        any: AnyCodec,

        const Self = @This();
        pub const Host = T;

        /// `decodeFn: fn (Allocator, Decoded, *Reason) !T` and
        /// `encodeFn: fn (Allocator, T, *Reason) !Decoded`.
        pub fn init(id: []const u8, comptime decodeFn: anytype, comptime encodeFn: anytype) Self {
            const W = struct {
                fn dec(arena: Allocator, d: Decoded, reason: *Reason) CodecError!Decoded {
                    const p = try arena.create(T);
                    p.* = try decodeFn(arena, d, reason);
                    return .{ .host = .{ .codec = undefined, .ptr = @ptrCast(p) } };
                }
                fn enc(arena: Allocator, d: Decoded, reason: *Reason) CodecError!Decoded {
                    return switch (d) {
                        .host => |h| encodeFn(arena, @as(*const T, @ptrCast(@alignCast(h.ptr))).*, reason),
                        // A value of the default host type: the rule only.
                        else => blk: {
                            _ = try decodeFn(arena, d, reason);
                            break :blk d;
                        },
                    };
                }
            };
            return .{ .any = .{ .id = id, .host_type = @typeName(T), .decode = W.dec, .encode = W.enc } };
        }

        /// The codec as `Codecs` takes it. `self` must outlive the decoded
        /// values (a global constant, typically).
        pub fn erased(self: *const Self) *const AnyCodec {
            return &self.any;
        }

        /// The host value in `d`, if it is one of this codec's.
        pub fn get(self: *const Self, d: Decoded) ?T {
            if (d != .host) return null;
            const c = d.host.codec;
            if (!std.mem.eql(u8, c.id, self.any.id) or !std.mem.eql(u8, c.host_type, self.any.host_type)) return null;
            return @as(*const T, @ptrCast(@alignCast(d.host.ptr))).*;
        }

        /// A host value to encode, where the schema has this codec's type.
        pub fn wrap(self: *const Self, arena: Allocator, x: T) Allocator.Error!Decoded {
            const p = try arena.create(T);
            p.* = x;
            return .{ .host = .{ .codec = &self.any, .ptr = @ptrCast(p) } };
        }
    };
}

/// The codecs of an application, by type id (spec §13.4): one per id.
pub const Codecs = struct {
    map: std.StringHashMapUnmanaged(*const AnyCodec) = .empty,
    /// The next definition with a codec among those that the whole type of
    /// a definition names, itself included, for the schemas of `bind`.
    hops: std.AutoHashMapUnmanaged(*const Def, ?*const Def) = .empty,

    pub const InitError = error{ OutOfMemory, DuplicateCodec };

    /// Two codecs for one id are `error.DuplicateCodec` (a mistake of the
    /// program's configuration, packages.md §7).
    pub fn init(gpa: Allocator, list: []const *const AnyCodec) InitError!Codecs {
        var c: Codecs = .{};
        errdefer c.map.deinit(gpa);
        for (list) |x| {
            const gop = try c.map.getOrPut(gpa, x.id);
            if (gop.found_existing) return error.DuplicateCodec;
            gop.value_ptr.* = x;
        }
        return c;
    }

    /// Rejects a codec for a type that can't have one (packages.md §7,
    /// `codecs.api.no-codec-types`): a generic type (`@acme/lib@1#Pair`,
    /// `prelude#Maybe`) or a `Stream` definition, of the prelude or of
    /// `schemas`. Such a codec would never run. A mistake of the program's
    /// configuration, not of the data: `error.Configuration`, with the
    /// message in `conf` (`Log is a Stream: set the codec for Entry`).
    /// `packages.Build.codecs` makes a set of codecs and checks it.
    pub fn check(c: *const Codecs, gpa: Allocator, schemas: []const *const Schema, conf: ?*errors.Configuration) error{ Configuration, OutOfMemory }!void {
        var ids: std.ArrayList([]const u8) = .empty;
        defer ids.deinit(gpa);
        var it = c.map.keyIterator();
        while (it.next()) |k| try ids.append(gpa, k.*);
        // In the order of the ids, so that the first is always the same.
        std.mem.sort([]const u8, ids.items, {}, struct {
            fn less(_: void, a: []const u8, b: []const u8) bool {
                return std.mem.order(u8, a, b) == .lt;
            }
        }.less);
        for (ids.items) |id| {
            if (std.mem.startsWith(u8, id, "prelude#")) {
                const name = id["prelude#".len..];
                if (std.mem.eql(u8, name, "Maybe") or std.mem.eql(u8, name, "Result") or std.mem.eql(u8, name, "Array") or std.mem.eql(u8, name, "Map") or std.mem.eql(u8, name, "Secret")) {
                    return errors.Configuration.fail(conf, "a codec is set for {s}, a generic type: codecs are for named types without parameters, so it would never run", .{id});
                }
                if (std.mem.eql(u8, name, "Stream")) {
                    return errors.Configuration.fail(conf, "a codec is set for {s}, which is no value of its own: set the codec for the type of its items", .{id});
                }
                continue;
            }
            for (schemas) |s| for (s.defs) |d| {
                if (!std.mem.eql(u8, d.id, id)) continue;
                if (d.params.len > 0) return errors.Configuration.fail(conf, "a codec is set for {s}: {s} is a generic type, and codecs are for named types without parameters, so it would never run", .{ id, d.name.text });
                if (d.stream) {
                    const item = d.expr.strip().kind.name.args[0].strip();
                    const item_name = if (item.kind == .name) item.kind.name.name.text else "its items";
                    return errors.Configuration.fail(conf, "a codec is set for {s}: {s} is a Stream: set the codec for {s}", .{ id, d.name.text, item_name });
                }
            };
        }
    }

    pub fn deinit(c: *Codecs, gpa: Allocator) void {
        c.map.deinit(gpa);
        c.hops.deinit(gpa);
    }

    /// Finds, for each definition of `schemas` whose whole type is another
    /// name, the ones on its way that have a codec, so that decoding a
    /// value doesn't follow the names again. (Without it, decoding follows
    /// them for each value.) `packages.Build.makeCodecs` calls it.
    pub fn bind(c: *Codecs, gpa: Allocator, schemas: []const *const Schema) Allocator.Error!void {
        var chain: std.ArrayList(*const Def) = .empty;
        defer chain.deinit(gpa);
        for (schemas) |s| for (s.defs) |first| {
            if (first.params.len > 0) continue;
            var next: ?*const Def = first;
            while (next) |d| : (next = d.names) {
                if (c.hops.contains(d)) break;
                try chain.append(gpa, d);
            }
            var found: ?*const Def = if (next) |d| c.hops.get(d).? else null;
            while (chain.pop()) |d| {
                if (c.get(d.id) != null) found = d;
                try c.hops.put(gpa, d, found);
            }
        };
    }

    /// The next definition with a codec from `d` on.
    fn hop(c: *const Codecs, d: *const Def) ?*const Def {
        if (c.hops.get(d)) |found| return found;
        var next: ?*const Def = d;
        while (next) |x| : (next = x.names) if (c.get(x.id) != null) return x;
        return null;
    }

    pub fn get(c: *const Codecs, id: []const u8) ?*const AnyCodec {
        return c.map.get(id);
    }
};

/// A warning about the codecs an application set (spec §13.4): at no
/// place, about the id it names.
pub const CodecWarning = struct {
    code: Code,
    id: []const u8,
    message: []const u8,
};

/// The `unused-codec` warnings (spec §13.4, "A codec that matches no
/// type"): one per codec whose id is no type of the prelude or a standard
/// module, nor of `schemas` (pass every schema of a build,
/// `packages.Build.schemas`, or the one schema loaded from text). Such a
/// codec never runs, so the values it was meant to check pass: a typo, or
/// `@haus-fmt/money@2#Money` when the schema imports major 1. Decoding is
/// unchanged. In the order of the ids; allocated with `arena`.
pub fn unusedCodecs(arena: Allocator, codecs: *const Codecs, schemas: []const *const Schema) Allocator.Error![]const CodecWarning {
    var out: std.ArrayList(CodecWarning) = .empty;
    var it = codecs.map.keyIterator();
    next: while (it.next()) |key| {
        const id = key.*;
        if (std.mem.startsWith(u8, id, "prelude#")) {
            const name = id["prelude#".len..];
            if (schema_mod.isPreludeName(name)) continue;
        } else if (std.mem.startsWith(u8, id, "std/")) {
            for (official.std_modules) |m| if (m.hasId(id)) continue :next;
        } else for (schemas) |s| {
            for (s.defs) |d| if (std.mem.eql(u8, d.id, id)) continue :next;
        }
        try out.append(arena, .{
            .code = .@"unused-codec",
            .id = id,
            .message = try std.fmt.allocPrint(arena, "a codec is set for {s}, but no type has this id: it never runs, and the values it was meant to check pass unchecked", .{id}),
        });
    }
    std.mem.sort(CodecWarning, out.items, {}, struct {
        fn less(_: void, a: CodecWarning, b: CodecWarning) bool {
            return std.mem.order(u8, a.id, b.id) == .lt;
        }
    }.less);
    return out.items;
}

/// A codec whose host value is the decoded value itself (tests).
fn keepCodec(id: []const u8) AnyCodec {
    return Codec(Decoded).init(id, struct {
        fn dec(_: Allocator, d: Decoded, _: *Reason) !Decoded {
            return d;
        }
    }.dec, struct {
        fn enc(_: Allocator, x: Decoded, _: *Reason) !Decoded {
            return x;
        }
    }.enc).any;
}

test "a codec for a generic or a Stream type is a mistake of the configuration" {
    var state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    const t = std.testing;
    const s = try schema_mod.load(a, "type Pair a = { x: a, y: a }\ntype Entry = { at: Int }\ntype Log = Stream Entry\ntype Ok = Int", .{ .module = "@acme/lib@1" });
    var conf: errors.Configuration = .{};
    inline for (.{ "@acme/lib@1#Pair", "@acme/lib@1#Log", "prelude#Maybe" }, .{ "generic", "Log is a Stream: set the codec for Entry", "generic" }) |id, says| {
        const c = keepCodec(id);
        var cs = try Codecs.init(t.allocator, &.{&c});
        defer cs.deinit(t.allocator);
        try t.expectError(error.Configuration, cs.check(t.allocator, &.{s}, &conf));
        try t.expect(std.mem.indexOf(u8, conf.message(), says) != null);
    }
    const ok = keepCodec("@acme/lib@1#Ok");
    var cs = try Codecs.init(t.allocator, &.{&ok});
    defer cs.deinit(t.allocator);
    try cs.check(t.allocator, &.{s}, &conf);
}

test "unused-codec: a codec for an id no type has" {
    var state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    const t = std.testing;
    const s = try schema_mod.load(a, "type Money = closed < Money Decimal Currency >\ntype Currency = < >", .{ .module = "@haus-fmt/money@1" });
    const used = [_]AnyCodec{ keepCodec("@haus-fmt/money@1#Money"), keepCodec("prelude#Decimal"), keepCodec("prelude#Bool"), keepCodec("std/time#Date"), keepCodec("std/uuid#Uuid") };
    const unused = [_]AnyCodec{ keepCodec("@haus-fmt/money@2#Money"), keepCodec("@haus-fmt/money@1#Mony"), keepCodec("std/time#Daet"), keepCodec("std/uuid#UUID") };
    var cs = try Codecs.init(t.allocator, &.{ &used[0], &used[1], &used[2], &used[3], &used[4], &unused[0], &unused[1], &unused[2], &unused[3] });
    defer cs.deinit(t.allocator);
    const ws = try unusedCodecs(a, &cs, &.{s});
    try t.expectEqual(4, ws.len);
    try t.expectEqualStrings("@haus-fmt/money@1#Mony", ws[0].id);
    try t.expectEqualStrings("@haus-fmt/money@2#Money", ws[1].id);
    try t.expectEqualStrings("std/time#Daet", ws[2].id);
    try t.expectEqualStrings("std/uuid#UUID", ws[3].id);
    try t.expectEqual(Code.@"unused-codec", ws[0].code);
    try t.expect(std.mem.indexOf(u8, ws[1].message, "@haus-fmt/money@2#Money") != null);
    // Decoding is unchanged.
    _ = try decodeText(t.allocator, a, s.get("Money").?, "Money(1, EUR)", .{ .codecs = &cs });
}

const tree_schema =
    \\type Node = closed < Node Int64 (Array Node) >
    \\  by "a tree of counts"
    \\  where Node(n, _): n in 0..9 otherwise "a count is a digit"
    \\  ok  Node(1, [])
    \\  bad Node(10, [])
;

/// `Node(1, [` `depth` times around `inner`, closed again.
fn nestedNodes(a: Allocator, depth: usize, inner: []const u8) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (0..depth) |_| try out.appendSlice(a, "Node(1, [");
    try out.appendSlice(a, inner);
    for (0..depth) |_| try out.appendSlice(a, "])");
    return out.items;
}

test "nested ruled types with a codec: each value's rule reads it once, without a copy of its parts" {
    const t = std.testing;
    var state = std.heap.ArenaAllocator.init(t.allocator);
    defer state.deinit();
    const a = state.allocator();
    const s = try schema_mod.load(a, tree_schema, .{ .module = "@acme/tree@1" });
    const def = s.get("Node").?;
    const node = keepCodec("@acme/tree@1#Node");
    var cs = try Codecs.init(t.allocator, &.{&node});
    defer cs.deinit(t.allocator);
    // 120 levels (240 of the depth limit's 256), over 2000 leaves.
    var leaves: std.ArrayList(u8) = .empty;
    for (0..2000) |i| try leaves.appendSlice(a, if (i == 0) "Node(2, [])" else ",Node(2, [])");
    const text = try nestedNodes(a, 120, leaves.items);
    var used: [2]usize = undefined;
    for ([_]?*const Codecs{ null, &cs }, &used) |codecs, *u| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const d = try decodeText(t.allocator, arena.allocator(), def, text, .{ .codecs = codecs });
        _ = try encodeText(arena.allocator(), def, d, .{ .codecs = codecs });
        u.* = arena.queryCapacity();
    }
    // The codec's host values cost a few words per node; a copy of each
    // ruled value's parts for its rule cost 120 copies of the leaves.
    try t.expect(used[1] < 2 * used[0]);
}

test "a rule failing deep inside nested ruled types: the same error with and without a codec" {
    const t = std.testing;
    var state = std.heap.ArenaAllocator.init(t.allocator);
    defer state.deinit();
    const a = state.allocator();
    const s = try schema_mod.load(a, tree_schema, .{ .module = "@acme/tree@1" });
    const def = s.get("Node").?;
    const node = keepCodec("@acme/tree@1#Node");
    const int = keepCodec("prelude#Int64");
    var cs = try Codecs.init(t.allocator, &.{ &node, &int });
    defer cs.deinit(t.allocator);
    // The parts' rules before the value's own (spec/rules.md §9.1): the
    // deepest failure is the one reported, not the outer `Node(10, …)`.
    const inner = try nestedNodes(a, 100, "Node(3, []), Node(12, [])");
    const text = try std.fmt.allocPrint(a, "Node(10, [{s}])", .{inner});
    var diags: [2]Diagnostic = .{ .{}, .{} };
    var issues: [2][]const Issue = undefined;
    for ([_]?*const Codecs{ null, &cs }, &diags, &issues) |codecs, *dg, *is| {
        try t.expectError(error.Haus, decodeText(t.allocator, a, def, text, .{ .codecs = codecs, .diagnostic = dg }));
        is.* = try checkWith(t.allocator, a, def, text, .{ .codecs = codecs });
    }
    try t.expectEqual(Code.@"rule-rejected", diags[0].code);
    try t.expectEqualStrings("a count is a digit", diags[0].message());
    try t.expectEqualStrings("@acme/tree@1#Node", diags[0].typeId());
    try t.expect(std.mem.endsWith(u8, diags[0].path(), "[1][0][1][1]"));
    try t.expectEqual(diags[0].code, diags[1].code);
    try t.expectEqualStrings(diags[0].message(), diags[1].message());
    try t.expectEqualStrings(diags[0].path(), diags[1].path());
    try t.expectEqualStrings(diags[0].typeId(), diags[1].typeId());
    // Checking for every error: the same, the outer value's rule unchecked
    // (its parts failed).
    try t.expectEqual(1, issues[0].len);
    try t.expectEqualStrings(diags[0].path(), issues[0][0].path);
    try t.expectEqual(issues[0].len, issues[1].len);
    for (issues[0], issues[1]) |x, y| {
        try t.expectEqual(x.code, y.code);
        try t.expectEqualStrings(x.path, y.path);
        try t.expectEqualStrings(x.message, y.message);
    }
}

/// What a checker points out (spec §14): a hint, or an error, at its place.
pub const Issue = struct {
    kind: enum { hint, err },
    code: Code,
    path: []const u8,
    /// For the error: its message, and its line and column when it is an
    /// error in the text (0 otherwise). Hints have none.
    message: []const u8 = "",
    line: u64 = 0,
    column: u64 = 0,
    /// For `codec-rejected` and `rule-rejected`: the type id
    /// (`Diagnostic.typeId`).
    type_id: []const u8 = "",
};

// ── places ───────────────────────────────────────────────────

/// A place in the decoded value (spec §15): one step per level.
pub const Path = struct {
    parent: ?*const Path,
    step: Step,

    pub const Step = union(enum) {
        root,
        key: []const u8,
        index: usize,
    };

    pub const root: Path = .{ .parent = null, .step = .root };

    pub fn key(p: *const Path, k: []const u8) Path {
        return .{ .parent = p, .step = .{ .key = k } };
    }

    pub fn index(p: *const Path, i: usize) Path {
        return .{ .parent = p, .step = .{ .index = i } };
    }

    /// `$.items[2].price`, `$.m["pt-BR"]` (a key as a canonical string
    /// unless it is an identifier).
    pub fn write(p: *const Path, gpa: Allocator, out: *std.ArrayList(u8)) Allocator.Error!void {
        return p.writeKeys(gpa, out, null);
    }

    /// `write` with each key cut at 40 characters, as an issue of a check
    /// shows it (spec §14, §15).
    pub fn toShown(p: *const Path, gpa: Allocator) Allocator.Error![]u8 {
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(gpa);
        try p.writeKeys(gpa, &out, errors.max_quoted);
        return out.toOwnedSlice(gpa);
    }

    fn writeKeys(p: *const Path, gpa: Allocator, out: *std.ArrayList(u8), max: ?usize) Allocator.Error!void {
        if (p.parent) |q| try q.writeKeys(gpa, out, max);
        switch (p.step) {
            .root => try out.append(gpa, '$'),
            .index => |i| try out.print(gpa, "[{d}]", .{i}),
            .key => |k| {
                if (max != null and k.len > max.? and errors.shownWidth(k, max.?) > max.?) {
                    try out.appendSlice(gpa, "[\"");
                    try out.print(gpa, "{f}", .{errors.cutKey(k)});
                    try out.appendSlice(gpa, "\"]");
                } else if (v.isBareKey(k)) {
                    try out.append(gpa, '.');
                    try out.appendSlice(gpa, k);
                } else {
                    try out.append(gpa, '[');
                    try canonical.appendQuoted(gpa, out, k);
                    try out.append(gpa, ']');
                }
            },
        }
    }

    /// Puts the path into a diagnostic, in `arena` if it is long, its keys
    /// cut at `max` characters or whole.
    pub noinline fn setIn(p: *const Path, d: *Diagnostic, arena: Allocator, max: ?usize) void {
        var buf: [Diagnostic.path_capacity]u8 = undefined;
        var first: std.heap.BufferFirstAllocator = .init(&buf, arena);
        var out: std.ArrayList(u8) = .empty;
        p.writeKeys(first.allocator(), &out, max) catch return;
        if (out.items.len <= buf.len) return d.setPath(out.items);
        d.keepPath(arena.dupe(u8, out.items) catch return d.setPath(out.items));
    }

    pub fn toOwned(p: *const Path, gpa: Allocator) Allocator.Error![]u8 {
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(gpa);
        try p.write(gpa, &out);
        return out.toOwnedSlice(gpa);
    }
};

// ── decoding ─────────────────────────────────────────────────

pub const DecodeOptions = struct {
    diagnostic: ?*Diagnostic = null,
    /// When given, the hints a checker reports (spec §14: `unlisted-field`,
    /// `unlisted-tag`, `deprecated`) are added to it.
    hints: ?*std.ArrayList(Issue) = null,
    /// The path the decoded value is at (for the items of a stream).
    base: ?*const Path = null,
    /// The depth limit (spec §7, §9 item 8): a value nested deeper, such
    /// as one built in code, is `nesting-too-deep` at its path before it
    /// is decoded, since the decoder recurses once per level.
    limits: v.Limits = .{},
    /// The application's codecs (spec §13.4): each runs, after the schema,
    /// wherever its type occurs.
    codecs: ?*const Codecs = null,
    /// Whether the types' rules are checked (spec/rules.md §9): always,
    /// except where only the shape is asked for (a rule's examples when a
    /// schema is loaded, §4.4).
    rules: bool = true,
    /// Used by the encoders without `reveal_secrets` (spec §15, "Encoding
    /// a secret"): a value at a `Secret`'s place is refused there,
    /// `cannot-encode`, without being looked at.
    refuse_secrets: bool = false,
};

/// Whether `val` is nested deeper than `max` levels, as values built in
/// code count them (spec §7: a record payload is one level). It looks at
/// most `max + 1` levels down, so its own recursion is bounded.
fn deeperThan(val: Value, max: u32) bool {
    if (max == 0) return switch (val) {
        .array, .record => true,
        .variant => |x| x.args.len > 0,
        else => false,
    };
    return switch (val) {
        .array => |items| for (items) |x| {
            if (deeperThan(x, max - 1)) break true;
        } else false,
        .record => |fields| for (fields) |f| {
            if (deeperThan(f.value, max - 1)) break true;
        } else false,
        .variant => |x| blk: {
            if (x.args.len == 1 and x.args[0] == .record) {
                for (x.args[0].record) |f| if (deeperThan(f.value, max - 1)) break :blk true;
                break :blk false;
            }
            for (x.args) |a| if (deeperThan(a, max - 1)) break :blk true;
            break :blk false;
        },
        else => false,
    };
}

fn checkDepth(c: anytype, val: Value, limits: v.Limits, path: *const Path) Error!void {
    if (limits.max_depth > v.Limits.supported_depth) {
        return c.fail(.@"unsupported-depth", path, "a depth limit of {d} is above the {d} levels this binding supports", .{ limits.max_depth, v.Limits.supported_depth });
    }
    if (deeperThan(val, limits.max_depth)) {
        return c.fail(.@"nesting-too-deep", path, "the value is nested deeper than {d} levels", .{limits.max_depth});
    }
}

/// The decoder: the first error ends it.
const Ctx = CtxOf(false);
/// A checker reporting every error (spec §14, "Every error"): each error
/// is added to `hints` (with the hints), and a record, an array, a map and
/// a positional payload go on past a part that failed. A separate
/// instance, so that the decoder's code and frames stay as they are.
const AllCtx = CtxOf(true);

fn CtxOf(comptime all_mode: bool) type {
    return struct {
        const Self = @This();

        /// Allocates the decoded result (an arena is the usual choice).
        arena: Allocator,
        diag: ?*Diagnostic,
        hints: ?*std.ArrayList(Issue),
        /// Inside a `Secret`: no hints, and errors are rewritten at the
        /// secret. With `all_mode`, nothing is collected inside one: its
        /// first error is one `invalid-secret` at the secret.
        secret_depth: u32 = 0,
        codecs: ?*const Codecs = null,
        /// With `all_mode`: the count and the cap (must be set).
        all: ?*AllErrors = null,
        /// Whether the types' rules are checked (`DecodeOptions.rules`).
        rules: bool = true,
        /// `DecodeOptions.refuse_secrets`.
        refuse_secrets: bool = false,
        /// The steps taken so far, and those the values and characters met
        /// allow (spec §9 item 8, §15 "The cost of decoding"). No schema
        /// that loads needs more: more is a mistake of this decoder.
        steps: u64 = 0,
        allowed: u64 = 1024,
        /// A check's cap of hints, counted apart from its errors.
        hint_cap: ?*HintCap = null,
        /// Whether the containers of the result are kept: not while a value is
        /// only checked, outside the types whose rules read their parts (nor
        /// with codecs, which take them).
        keep: bool = true,
        /// The places in their types of the fields of the records being
        /// decoded, an outer record's before an inner one's.
        slots: std.ArrayList(u32) = .empty,
        /// Whether an open record had a field its type doesn't list.
        dropped: bool = false,

        fn collecting(c: *const Self) bool {
            return all_mode and c.secret_depth == 0;
        }

        /// With `all_mode`, after `e`, a part of a container that failed:
        /// whether to go on (outside a `Secret`, below the cap).
        noinline fn goOn(c: *Self, e: Error) Error!void {
            if (e != error.Haus or !c.collecting() or c.all.?.stopped) return e;
        }

        /// Adds the error `fail` has just set in the diagnostic, at its full
        /// place (the diagnostic's may be cut short).
        noinline fn collect(c: *Self, path: *const Path) Allocator.Error!void {
            const all = c.all.?;
            const d = c.diag.?;
            try c.hints.?.append(c.arena, .{
                .kind = .err,
                .code = d.code,
                .path = try path.toShown(c.arena),
                .message = try c.arena.dupe(u8, d.message()),
                .type_id = try c.arena.dupe(u8, d.typeId()),
            });
            all.count += 1;
            if (all.max != 0 and all.count >= all.max) all.stopped = true;
        }

        /// A definition whose values have a rule to pass or may have a
        /// codec, a step of its own: the frame of the recursive `decode`
        /// stays as small as without (spec §7).
        noinline fn named(c: *Self, def: *const Def, val: Value, path: *const Path) Error!Decoded {
            const keep = c.keep;
            defer c.keep = keep;
            c.keep = true;
            c.unmeter(val);
            return c.finishDef(def, try @call(.never_inline, Self.decode, .{ c, def.end.body, val, path }), path);
        }

        /// What a value of the named type `def` (without arguments) goes
        /// through once its schema decoded it: the rule of the type its
        /// names stand for, on the value free of codecs, then the codecs of
        /// the names, from the inside out (spec/rules.md §9, §13.4).
        fn finishDef(c: *Self, def: *const Def, d: Decoded, path: *const Path) Error!Decoded {
            if (c.rules) {
                if (def.end.lang_rule != null) try c.checkLangRule(def.end, d, path);
            }
            return if (c.codecs) |cs| c.runCodecs(cs, def, d, path) else d;
        }

        noinline fn runCodecs(c: *Self, cs: *const Codecs, def: *const Def, d0: Decoded, path: *const Path) Error!Decoded {
            var d = d0;
            var chain: std.ArrayList(*const Def) = .empty;
            var next: ?*const Def = def;
            while (next) |from| {
                const x = cs.hop(from) orelse break;
                try chain.append(c.arena, x);
                next = x.names;
            }
            while (chain.pop()) |x| d = try c.applyCodec(cs.get(x.id).?, d, path);
            return d;
        }

        /// The type's rule (spec/rules.md §9): a rejection is
        /// `rule-rejected` at the type's place, with the type's id and the
        /// failure's message (§9.5).
        /// The rule reads the value free of codecs only where it looks
        /// (`langRule`): no copy of the value, so that nested ruled types
        /// cost no more with codecs than without (spec §7, "Work").
        noinline fn checkLangRule(c: *Self, def: *const Def, d: Decoded, path: *const Path) Error!void {
            const verdict = try langRule(c.arena, def, d, &c.steps);
            if (c.steps > c.allowed) return c.fail(.@"step-budget", path, "decoding took more steps than the input allows", .{});
            switch (verdict) {
                .ok => {},
                .rejected => |m| return c.failRejected(.@"rule-rejected", path, def.id, null, "{f}", .{m}),
            }
        }

        /// Runs the codec for the type `id`, if the application has one, on
        /// what the schema decoded (spec §13.4): a rejection is
        /// `codec-rejected` at the type's place.
        fn withCodec(c: *Self, id: []const u8, d: Decoded, path: *const Path) Error!Decoded {
            const cs = c.codecs orelse return d;
            const codec = cs.get(id) orelse return d;
            return c.applyCodec(codec, d, path);
        }

        noinline fn applyCodec(c: *Self, codec: *const AnyCodec, d: Decoded, path: *const Path) Error!Decoded {
            var reason: Reason = .{};
            var out = codec.decode(c.arena, d, &reason) catch |e| switch (e) {
                error.OutOfMemory => return error.OutOfMemory,
                // The codec's own error is the cause (§13.4).
                else => return c.failRejected(.@"codec-rejected", path, codec.id, e, "{s} rejects the value: {s}", .{ codec.id, if (reason.len > 0) reason.message() else @errorName(e) }),
            };
            if (out == .host) {
                out.host.codec = codec;
                // What the schema decoded, for the rules of outer codecs.
                const schema_value = try c.arena.create(Decoded);
                schema_value.* = d;
                out.host.schema = schema_value;
            }
            return out;
        }

        /// Never inlined: its buffer would grow the frames of the recursive
        /// decoder (spec §7, the stack needed at the supported depth).
        noinline fn fail(c: *Self, code: Code, path: *const Path, comptime fmt: []const u8, args: anytype) Error {
            return c.failRejected(code, path, "", null, fmt, args);
        }

        /// `fail`, with the type id and the cause of a rejection
        /// (`codec-rejected`, `rule-rejected`; empty for other errors).
        noinline fn failRejected(c: *Self, code: Code, path: *const Path, type_id: []const u8, cause: ?anyerror, comptime fmt: []const u8, args: anytype) Error {
            if (c.diag) |d| {
                d.set(code, fmt, args);
                d.setTypeId(type_id);
                d.cause = cause;
                d.line = 0;
                d.column = 0;
                d.offset = 0;
                // The path of the error that ends a decode has its keys
                // whole (spec §17), that of a check's issue is cut (§14).
                path.setIn(d, c.arena, if (c.hint_cap != null) errors.max_quoted else null);
            }
            if (c.collecting()) c.collect(path) catch return error.OutOfMemory;
            return error.Haus;
        }

        /// Never inlined: its `Issue` would grow the frames of the recursive
        /// decoder (spec §7, the stack needed at the supported depth).
        noinline fn hint(c: *Self, code: Code, path: *const Path) Error!void {
            if (c.secret_depth > 0) return;
            const list = c.hints orelse return;
            if (c.hint_cap) |cap| {
                if (cap.max != 0 and cap.count >= cap.max) {
                    cap.left_out += 1;
                    return;
                }
                cap.count += 1;
            }
            try list.append(c.arena, .{ .kind = .hint, .code = code, .path = try path.toShown(c.arena) });
        }

        fn kindName(val: Value) []const u8 {
            return switch (val) {
                .number => "a number",
                .string => "a string",
                .bytes => "bytes",
                .array => "an array",
                .record => "a record",
                .variant => "a variant",
            };
        }

        fn mismatch(c: *Self, path: *const Path, comptime expected: []const u8, val: Value) Error {
            return c.fail(.@"type-mismatch", path, "expected " ++ expected ++ ", found {s}", .{kindName(val)});
        }

        /// Counts a value, and the bytes of its own characters.
        inline fn meter(c: *Self, val: Value) void {
            const read = ownBytes(val);
            c.steps += 1 + read;
            c.allowed += 101 + 65 * read;
        }

        /// Takes back the count of a value that `decode` is called for a
        /// second time, with what its named type or its `Secret` stands
        /// around: it is one value, read once.
        inline fn unmeter(c: *Self, val: Value) void {
            const read = ownBytes(val);
            c.steps -= 1 + read;
            c.allowed -= 101 + 65 * read;
        }

        inline fn ownBytes(val: Value) u64 {
            return switch (val) {
                .number, .string => |s| s.len,
                .bytes => |b| 2 * b.len,
                .variant => |x| x.tag.len,
                .array, .record => 0,
            };
        }

        fn decode(c: *Self, t0: *const Type, val: Value, path: *const Path) Error!Decoded {
            c.meter(val);
            var t = t0;
            if (t.kind == .named) {
                const def = t.kind.named;
                if (c.codecs != null or hasRule(def)) return c.named(def, val, path);
                t = def.end.body;
            }
            switch (t.kind) {
                .record => |rec| return c.record(rec, val, path),
                .variant => |vt| return c.variant(vt, val, path),
                .builtin => |b| {
                    if (c.codecs != null and b.type.arity() == 0) return c.scalarWithCodec(b, val, path);
                    return c.builtin(b.type, b.arg, val, path);
                },
                .time => |x| return c.withCodec(schema_mod.timeId(x.kind), try c.timeValue(x, val, path), path),
                .named, .link => unreachable,
            }
        }

        noinline fn scalarWithCodec(c: *Self, b: Type.Applied, val: Value, path: *const Path) Error!Decoded {
            return c.withCodec(schema_mod.builtinId(b.type), try c.builtin(b.type, b.arg, val, path), path);
        }

        fn builtin(c: *Self, b: schema_mod.Builtin, arg: *const Type, val: Value, path: *const Path) Error!Decoded {
            switch (b) {
                .String => return if (val == .string) .{ .string = val.string } else c.mismatch(path, "a string", val),
                .Bytes => return if (val == .bytes) .{ .bytes = val.bytes } else c.mismatch(path, "bytes", val),
                .Any => return .{ .any = val },
                .Int, .Int8, .Int16, .Int32, .Int64, .UInt8, .UInt16, .UInt32, .UInt64 => return c.integer(b, val, path),
                .Float64 => return c.float(f64, val, path),
                .Float32 => return c.float(f32, val, path),
                .Decimal => return if (val == .number) .{ .decimal = val.number } else c.mismatch(path, "a number", val),
                .Bool => return c.variant(&schema_mod.bool_variant, val, path),
                .Array => {
                    if (val != .array) return c.mismatch(path, "an array", val);
                    const out = try c.arena.alloc(Decoded, if (c.keep) val.array.len else 0);
                    var failed = false;
                    for (val.array, 0..) |item, i| {
                        const p = path.index(i);
                        const d = c.decode(arg, item, &p) catch |e| {
                            if (!all_mode) return e;
                            try c.goOn(e);
                            failed = true;
                            continue;
                        };
                        if (c.keep) out[i] = d;
                    }
                    if (failed) return error.Haus;
                    return .{ .array = out };
                },
                .Map => {
                    if (val != .record) return c.mismatch(path, "a record (a Map)", val);
                    const out = try c.arena.alloc(Decoded.Entry, if (c.keep) val.record.len else 0);
                    var failed = false;
                    for (val.record, 0..) |f, i| {
                        const p = path.key(f.key);
                        const d = c.decode(arg, f.value, &p) catch |e| {
                            if (!all_mode) return e;
                            try c.goOn(e);
                            failed = true;
                            continue;
                        };
                        if (c.keep) out[i] = .{ .key = f.key, .value = d };
                    }
                    if (failed) return error.Haus;
                    return .{ .map = out };
                },
                .Secret => {
                    if (c.refuse_secrets) return c.fail(.@"cannot-encode", path, secret_refused, .{});
                    // Inside, the first error ends the check (nothing is
                    // collected): it is one `invalid-secret` at the secret.
                    c.secret_depth += 1;
                    c.unmeter(val);
                    c.steps += 1; // for the `Secret` (spec §15, "The cost of decoding")
                    const inner = c.decode(arg, val, path) catch |err| {
                        c.secret_depth -= 1;
                        return switch (err) {
                            error.Haus => c.fail(.@"invalid-secret", path, "the value of this Secret is not valid for its type (the value is not shown)", .{}),
                            else => err,
                        };
                    };
                    c.secret_depth -= 1;
                    const box = try c.arena.create(Decoded);
                    box.* = inner;
                    return .{ .secret = .of(box) };
                },
                .Stream => return c.fail(.@"type-mismatch", path, "a Stream describes a whole file, not one value", .{}),
                .Maybe, .Result => unreachable, // variants
            }
        }

        fn integer(c: *Self, b: schema_mod.Builtin, val: Value, path: *const Path) Error!Decoded {
            if (val != .number) return c.mismatch(path, "an integer", val);
            const lit = val.number;
            if (std.mem.indexOfAny(u8, lit, ".eE") != null) {
                return c.fail(.@"not-an-integer", path, "expected an integer, found {f} (not a whole number by its spelling)", .{errors.quoted(lit)});
            }
            const text = if (std.mem.eql(u8, lit, "-0")) "0" else lit;
            const range: ?struct { min: i128, max: i128 } = switch (b) {
                .Int => null,
                .Int8 => .{ .min = -(1 << 7), .max = (1 << 7) - 1 },
                .Int16 => .{ .min = -(1 << 15), .max = (1 << 15) - 1 },
                .Int32 => .{ .min = -(1 << 31), .max = (1 << 31) - 1 },
                .Int64 => .{ .min = -(1 << 63), .max = (1 << 63) - 1 },
                .UInt8 => .{ .min = 0, .max = (1 << 8) - 1 },
                .UInt16 => .{ .min = 0, .max = (1 << 16) - 1 },
                .UInt32 => .{ .min = 0, .max = (1 << 32) - 1 },
                .UInt64 => .{ .min = 0, .max = (1 << 64) - 1 },
                else => unreachable,
            };
            if (range) |r| {
                const digits = if (text[0] == '-') text.len - 1 else text.len;
                // Up to 18 digits fit in 64 bits, which are read faster.
                const n: ?i128 = if (digits <= 18) std.fmt.parseInt(i64, text, 10) catch null else if (digits > 30) null else std.fmt.parseInt(i128, text, 10) catch null;
                if (n == null or n.? < r.min or n.? > r.max) {
                    return c.fail(.@"out-of-range", path, "{f} is outside the range of {s} ({d} to {d})", .{ errors.quoted(text), @tagName(b), r.min, r.max });
                }
            }
            return .{ .int = text };
        }

        fn float(c: *Self, comptime F: type, val: Value, path: *const Path) Error!Decoded {
            switch (val) {
                .number => |lit| {
                    const x = std.fmt.parseFloat(F, lit) catch return c.fail(.@"type-mismatch", path, "not a number", .{});
                    if (std.math.isInf(x)) {
                        return c.fail(.@"out-of-range", path, "{f} is too large for {s}", .{ errors.quoted(lit), if (F == f64) "Float64" else "Float32" });
                    }
                    return if (F == f64) .{ .float64 = x } else .{ .float32 = x };
                },
                .variant => |x| {
                    if (x.args.len == 0) {
                        const special: ?F = if (std.mem.eql(u8, x.tag, "NaN")) std.math.nan(F) else if (std.mem.eql(u8, x.tag, "Infinity")) std.math.inf(F) else if (std.mem.eql(u8, x.tag, "NegInfinity")) -std.math.inf(F) else null;
                        if (special) |s| return if (F == f64) .{ .float64 = s } else .{ .float32 = s };
                    }
                    return c.mismatch(path, "a number, NaN, Infinity or NegInfinity", val);
                },
                else => return c.mismatch(path, "a number", val),
            }
        }

        /// A std/time value (spec §15): built in, so another shape is
        /// `type-mismatch` at the value, and a string the type's rule
        /// rejects `invalid-time` at the string.
        noinline fn timeValue(c: *Self, t: *const schema_mod.TimeType, val: Value, path: *const Path) Error!Decoded {
            const name = t.kind.typeName();
            if (val != .variant or !std.mem.eql(u8, val.variant.tag, name) or val.variant.args.len != 1 or val.variant.args[0] != .string) {
                return c.fail(.@"type-mismatch", path, "expected {s}(\"…\"), the tag {s} around one string", .{ name, name });
            }
            const text = val.variant.args[0].string;
            c.meter(val.variant.args[0]);
            const verdict = try timeRule(c.arena, t, text, &c.steps);
            if (c.steps > c.allowed) return c.fail(.@"step-budget", path, "decoding took more steps than the input allows", .{});
            switch (verdict) {
                .ok => {},
                .rejected => |m| {
                    const p = path.index(0);
                    return c.fail(.@"invalid-time", &p, "not a valid {s}: {f}", .{ name, m });
                },
            }
            return .{ .time = .{ .kind = t.kind, .text = text } };
        }

        fn record(c: *Self, rec: *const schema_mod.Record, val: Value, path: *const Path) Error!Decoded {
            if (val != .record) return c.mismatch(path, "a record", val);
            const data = val.record;
            const shape = rec.shape;
            // Each field's place in the type, looked up once. A step per
            // field present, none for those the type lists.
            const absent = std.math.maxInt(u32);
            const base = c.slots.items.len;
            defer c.slots.shrinkRetainingCapacity(base);
            var listed: usize = 0;
            var required: u32 = 0;
            var guess: usize = 0;
            for (data, try c.slots.addManyAsSlice(c.arena, data.len)) |f, *slot| {
                slot.* = shape.find(f.key, guess) orelse absent;
                if (slot.* == absent) continue;
                listed += 1;
                guess = slot.* + 1;
                if (!shape.fields[slot.*].optional) required += 1;
            }
            // Collecting every error, a record checks every field (spec §14):
            // each missing one at the record, the others each at its own place.
            var failed = false;
            if (required < shape.required) {
                try c.missing(shape, c.slots.items[base..], path);
                failed = true;
            }
            var out: std.ArrayList(Decoded.Entry) = .initBuffer(try c.arena.alloc(Decoded.Entry, if (c.keep) listed else 0));
            for (data, base..) |f, at| {
                const slot = c.slots.items[at];
                const p = path.key(f.key);
                if (slot != absent) {
                    if (shape.fields[slot].deprecated != null) try c.hint(.deprecated, &p);
                    const d = c.decode(rec.types[slot], f.value, &p) catch |e| {
                        if (!all_mode) return e;
                        try c.goOn(e);
                        failed = true;
                        continue;
                    };
                    if (c.keep) out.appendAssumeCapacity(.{ .key = f.key, .value = d });
                } else if (shape.closed) {
                    const e = c.fail(.@"unknown-field", &p, "not a field of this closed record", .{});
                    if (!all_mode) return e;
                    try c.goOn(e);
                    failed = true;
                } else {
                    c.dropped = true;
                    try c.hint(.@"unlisted-field", &p);
                }
            }
            if (failed) return error.Haus;
            return .{ .record = out.items };
        }

        /// `missing-field` for the required fields that no slot names: the
        /// first, or each one when every error is reported.
        noinline fn missing(c: *Self, shape: *const schema_mod.RecordShape, slots: []const u32, path: *const Path) Error!void {
            var present = try std.DynamicBitSetUnmanaged.initEmpty(c.arena, shape.fields.len);
            for (slots) |slot| if (slot < shape.fields.len) present.set(slot);
            for (shape.fields, 0..) |f, k| {
                if (f.optional or present.isSet(k)) continue;
                const e = c.fail(.@"missing-field", path, "missing field {f}", .{errors.quoted(f.name.text)});
                if (!all_mode) return e;
                try c.goOn(e);
            }
        }

        noinline fn payload(c: *Self, vt: *const schema_mod.Variant, path: *const Path, tag: []const u8, takes: []const u8) Error {
            if (vt.holds_secret) return c.fail(.@"wrong-payload", path, "the tag takes {s} (the value is not shown)", .{takes});
            return c.fail(.@"wrong-payload", path, "{f} takes {s}", .{ errors.quoted(tag), takes });
        }

        fn variant(c: *Self, vt: *const schema_mod.Variant, val: Value, path: *const Path) Error!Decoded {
            if (val != .variant) return c.mismatch(path, "a variant", val);
            const x = val.variant;
            const k = vt.shape.find(x.tag) orelse {
                if (vt.shape.closed) {
                    // It may be the secret, whose `Some` was forgotten.
                    if (vt.holds_secret) return c.fail(.@"unknown-tag", path, "not a tag of this closed variant (the value is not shown)", .{});
                    return c.fail(.@"unknown-tag", path, "{f} is not a tag of this closed variant", .{errors.quoted(x.tag)});
                }
                // `< >` lists no tags: any tag is meant, so there is nothing to hint.
                if (vt.shape.cases.len > 0) try c.hint(.@"unlisted-tag", path);
                return .{ .unknown = x };
            };
            const case = &vt.shape.cases[k];
            const types = vt.payloads[k].args;
            if (case.deprecated != null) try c.hint(.deprecated, path);
            switch (case.form) {
                .none => {
                    if (x.args.len != 0) return c.payload(vt, path, x.tag, "no payload");
                    return .{ .variant = .{ .tag = x.tag } };
                },
                .record => {
                    if (x.args.len != 1 or x.args[0] != .record) return c.payload(vt, path, x.tag, "one record");
                    const args = try c.arena.alloc(Decoded, 1);
                    args[0] = try c.record(types[0].structure().kind.record, x.args[0], path);
                    // The payload is a decoded value of its own: a codec of
                    // its type reaches it (never `codec-unreachable`, §13.4).
                    if (types[0].kind == .named) args[0] = try c.finishDef(types[0].kind.named, args[0], path);
                    return .{ .variant = .{ .tag = x.tag, .args = args } };
                },
                .positional => {
                    if (x.args.len != types.len) {
                        var buf: [32]u8 = undefined;
                        return c.payload(vt, path, x.tag, std.fmt.bufPrint(&buf, "{d} argument{s}", .{ types.len, if (types.len == 1) "" else "s" }) catch unreachable);
                    }
                    const args = try c.arena.alloc(Decoded, if (c.keep) x.args.len else 0);
                    var failed = false;
                    for (x.args, types, 0..) |a, t, i| {
                        const p = path.index(i);
                        const d = c.decode(t, a, &p) catch |e| {
                            if (!all_mode) return e;
                            try c.goOn(e);
                            failed = true;
                            continue;
                        };
                        if (c.keep) args[i] = d;
                    }
                    if (failed) return error.Haus;
                    return .{ .variant = .{ .tag = x.tag, .args = args } };
                },
            }
        }
    };
}

/// Whether values of `def` have a rule to pass (spec/rules.md §9).
pub fn hasRule(def: *const Def) bool {
    return def.end.lang_rule != null;
}

/// The verdict of the rule of the type `def` (spec/rules.md §9.1) on a
/// value its shape decoded, free of codecs: its tag clause, then the clause
/// of its case. A rule reads only the tag and the arguments its conditions
/// name, so each of these is taken free of codecs where it is read
/// (`ruleValue`): the same verdict as on `d0.schemaView(…)`, without
/// copying the value, whose parts may be checked by their own rules already
/// (spec §7.1). The steps it takes are added to `steps`.
pub fn langRule(gpa: Allocator, def: *const Def, d0: Decoded, steps: *u64) Allocator.Error!rulelang.Verdict {
    const d = ruleValue(d0);
    const rule = def.lang_rule.?;
    return switch (d) {
        .variant => |t| {
            if (rule.tag) |*x| steps.* += x.operations + x.steps * t.tag.len;
            const verdict = try rulelang.eval.checkTag(rule, gpa, t.tag, t.args.len > 0);
            if (verdict != .ok) return verdict;
            const k = def.body.kind.variant.shape.find(t.tag) orelse return .ok;
            return caseVerdict(gpa, rule, rule.cases[k] orelse return .ok, t.args, steps);
        },
        .unknown => |u| {
            if (rule.tag) |*x| steps.* += x.operations + x.steps * u.tag.len;
            return rulelang.eval.checkTag(rule, gpa, u.tag, u.args.len > 0);
        },
        else => .ok,
    };
}

/// The verdict of std/time's rule for the type `t` (spec/std/time.schema.haus)
/// on the string `text`: the rule of `T(text)`.
pub fn timeRule(gpa: Allocator, t: *const schema_mod.TimeType, text: []const u8, steps: *u64) Allocator.Error!rulelang.Verdict {
    const rule = t.rule();
    return caseVerdict(gpa, rule, rule.cases[0].?, &.{.{ .string = text }}, steps);
}

/// The clause of a case on its arguments: those it reads, reached through
/// its nested binders once each (rules.md §7.4).
noinline fn caseVerdict(gpa: Allocator, rule: *const rulelang.TypeRule, case: *const rulelang.eval.CaseRule, args: []const Decoded, steps: *u64) Allocator.Error!rulelang.Verdict {
    // Worked out when the schema was loaded: no operation (§7.4).
    if (case.fixed) |v0| return v0;
    var lists: rulelang.eval.Room([]const Decoded) = undefined;
    const reached = try lists.take(gpa, case.nested.len + 1);
    defer lists.free(gpa);
    reached[0] = args;
    for (case.nested, reached[1..]) |n, *o| o.* = ruleValue(reached[n.from][n.arg]).variant.args;
    steps.* += case.operations;
    var room: rulelang.eval.Room(rulelang.RVal) = undefined;
    const values = try room.take(gpa, case.binders.len);
    defer room.free(gpa);
    for (case.binders, values) |slot, *o| {
        const x = ruleValue(reached[slot.from][slot.arg]);
        o.* = switch (slot.kind) {
            .text => blk: {
                steps.* += slot.steps * x.string.len;
                break :blk .{ .text = x.string };
            },
            .bytes => .{ .size = x.bytes.len },
            .collection => .{ .size = if (x == .array) x.array.len else x.map.len },
            // Int8 … Int64, UInt8 … UInt32: within 64 bits, by their shape.
            .int => .{ .int = std.fmt.parseInt(i64, x.int, 10) catch unreachable },
            .n_int, .n_uint64, .n_decimal => blk: {
                const literal = if (x == .int) x.int else x.decimal;
                steps.* += slot.steps * literal.len;
                break :blk .{ .dec = literal };
            },
            .n_f32 => .{ .float = x.float32 },
            .n_f64 => .{ .float = x.float64 },
            .cond, .fraction => unreachable,
        };
    }
    return rulelang.eval.checkCase(case, rule.file, gpa, values);
}

/// One level of `d.schemaView(…)`: what the schema decoded, through every
/// codec stacked on it (an alias of a type with a codec, both with codecs).
fn ruleValue(d: Decoded) Decoded {
    var x = d;
    while (x == .host) x = (x.host.schema orelse break).*;
    return x;
}

/// Decodes `val` with the definition `def` of its schema (spec §15).
/// `def` must have no parameters. The result is allocated with `arena`.
pub fn decode(arena: Allocator, def: *const Def, val: Value, options: DecodeOptions) Error!Decoded {
    var c: Ctx = .{ .arena = arena, .diag = options.diagnostic, .hints = options.hints, .codecs = options.codecs, .rules = options.rules, .refuse_secrets = options.refuse_secrets };
    const base = options.base orelse &Path.root;
    try checkDepth(&c, val, options.limits, base);
    return c.decode(whole(def), val, base);
}

/// `decode` of a value already known to be within the depth limit, which
/// is at most the supported depth.
fn decodeWithin(arena: Allocator, def: *const Def, val: Value, options: DecodeOptions) Error!Decoded {
    std.debug.assert(options.limits.max_depth <= v.Limits.supported_depth);
    var c: Ctx = .{ .arena = arena, .diag = options.diagnostic, .hints = options.hints, .codecs = options.codecs, .refuse_secrets = options.refuse_secrets };
    const base = options.base orelse &Path.root;
    return c.decode(whole(def), val, base);
}

/// The type of a value decoded with `def`: its name, whose rule and codec
/// apply as where it is used (spec/rules.md §9, §13.4).
fn whole(def: *const Def) *const Type {
    return if (def.stream) def.body else &def.node;
}

/// Decodes `val` with a type of a loaded schema.
pub fn decodeType(arena: Allocator, t: *const Type, val: Value, options: DecodeOptions) Error!Decoded {
    var c: Ctx = .{ .arena = arena, .diag = options.diagnostic, .hints = options.hints, .codecs = options.codecs, .refuse_secrets = options.refuse_secrets };
    const base = options.base orelse &Path.root;
    try checkDepth(&c, val, options.limits, base);
    return c.decode(t, val, base);
}

// ── encoding ─────────────────────────────────────────────────

/// Writes a float in the one spelling of spec §15: the fewest digits that
/// read back to the same float of its type, laid out as JavaScript's
/// `Number.prototype.toString` without `+` in the exponent.
pub fn formatFloat(comptime F: type, x: F, buf: []u8) []const u8 {
    std.debug.assert(!std.math.isNan(x) and !std.math.isInf(x));
    var tmp: [64]u8 = undefined;
    const sci = std.fmt.bufPrint(&tmp, "{e}", .{x}) catch unreachable;
    var i: usize = 0;
    var w = std.Io.Writer.fixed(buf);
    if (sci[0] == '-') {
        w.writeByte('-') catch unreachable;
        i = 1;
    }
    const e_at = std.mem.indexOfScalar(u8, sci, 'e').?;
    var digits_buf: [40]u8 = undefined;
    var k: usize = 0;
    for (sci[i..e_at]) |ch| {
        if (ch != '.') {
            digits_buf[k] = ch;
            k += 1;
        }
    }
    // Trailing zeros are not digits of the shortest form.
    while (k > 1 and digits_buf[k - 1] == '0') k -= 1;
    const digits = digits_buf[0..k];
    const exp = std.fmt.parseInt(i32, sci[e_at + 1 ..], 10) catch unreachable;
    const n: i32 = exp + 1;
    const ki: i32 = @intCast(k);
    if (ki <= n and n <= 21) {
        w.writeAll(digits) catch unreachable;
        for (0..@intCast(n - ki)) |_| w.writeByte('0') catch unreachable;
    } else if (0 < n and n <= 21) {
        const nn: usize = @intCast(n);
        w.writeAll(digits[0..nn]) catch unreachable;
        w.writeByte('.') catch unreachable;
        w.writeAll(digits[nn..]) catch unreachable;
    } else if (-6 < n and n <= 0) {
        w.writeAll("0.") catch unreachable;
        for (0..@intCast(-n)) |_| w.writeByte('0') catch unreachable;
        w.writeAll(digits) catch unreachable;
    } else {
        w.writeByte(digits[0]) catch unreachable;
        if (k > 1) {
            w.writeByte('.') catch unreachable;
            w.writeAll(digits[1..]) catch unreachable;
        }
        w.print("e{d}", .{n - 1}) catch unreachable;
    }
    return w.buffered();
}

fn floatValue(arena: Allocator, comptime F: type, x: F) Allocator.Error!Value {
    if (std.math.isNan(x)) return Value.tag("NaN");
    if (std.math.isInf(x)) return Value.tag(if (x > 0) "Infinity" else "NegInfinity");
    var buf: [64]u8 = undefined;
    return .{ .number = try arena.dupe(u8, formatFloat(F, x, &buf)) };
}

/// The value a decoded result is, written without its schema (spec §15).
/// A host value of a codec is encoded by its codec first; one it rejects
/// is `error.Haus`. A `Secret` is refused (`cannot-encode` at the secret,
/// spec §15 "Hiding"): `encode` writes it with its schema, and
/// `toValueRevealed` is the explicit call that gives it out too.
pub fn toValue(arena: Allocator, d: Decoded, diag: ?*Diagnostic) Error!Value {
    return plainValue(arena, d, diag, .refuse);
}

/// `toValue` with every `Secret`'s value written in full: an explicit
/// call, like `Decoded.reveal`.
pub fn toValueRevealed(arena: Allocator, d: Decoded, diag: ?*Diagnostic) Error!Value {
    return plainValue(arena, d, diag, .write);
}

/// How the walks below treat a `Secret`: refuse it (a writer without the
/// schema, `toValue`), refuse it as an encoder does without
/// `reveal_secrets` (spec §15, "Encoding a secret"), write it (encoding
/// with `reveal_secrets`), or the walk is inside one (an error is
/// `invalid-secret` at the secret, without the codec's reason).
const SecretMode = enum(u8) { refuse, refuse_encode, write, inside };

/// What a codec gives back for a host value (spec §13.4), its own inner
/// host values left in; a rejection is `cannot-encode` at `path`, or,
/// inside a `Secret`, `invalid-secret` at the secret, without the reason.
noinline fn encodeHost(arena: Allocator, h: Decoded.Host, diag: ?*Diagnostic, path: *const Path, mode: SecretMode) Error!Decoded {
    var reason: Reason = .{};
    return h.codec.encode(arena, .{ .host = h }, &reason) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            var c: Ctx = .{ .arena = arena, .diag = diag, .hints = null };
            if (mode == .inside) return c.fail(.@"invalid-secret", path, "the value of this Secret can't be written for its type (the value is not shown)", .{});
            return c.fail(.@"cannot-encode", path, "{s} can't encode the value: {s}", .{ h.codec.id, if (reason.len > 0) reason.message() else @errorName(e) });
        },
    };
}

noinline fn refuseSecret(arena: Allocator, diag: ?*Diagnostic, path: *const Path, mode: SecretMode) Error {
    var c: Ctx = .{ .arena = arena, .diag = diag, .hints = null };
    if (mode == .refuse_encode) return c.fail(.@"cannot-encode", path, secret_refused, .{});
    return c.fail(.@"cannot-encode", path, "a Secret is written only by an encoder told to reveal it, or by toValueRevealed (the value is not shown)", .{});
}

/// The message of a secret an encoder refuses (spec §15, "Encoding a
/// secret").
const secret_refused = "a Secret is not written unless the encoder is told to reveal secrets (reveal_secrets); the value is not shown";

/// A walk over a decoded result that makes the value it is written as. The
/// result is the program's: its parts can be shared, or contain themselves,
/// so an encoder bounds the parts (each is written as a character at least)
/// and how deep they are, which bounds the recursion.
const Values = struct {
    arena: Allocator,
    diag: ?*Diagnostic,
    /// The parts that may still come, for an encoder with the limits.
    left: u64 = std.math.maxInt(u64),
    limits: ?v.Limits = null,
    /// Where the walk started, for an error about the whole value.
    root: *const Path = &Path.root,

    inline fn enter(w: *Values, depth: u32) Error!void {
        const limits = w.limits orelse return;
        if (w.left == 0 or depth > partsDeep(limits)) return w.over(depth);
        w.left -= 1;
    }

    /// The most levels of parts of a value within the depth limit: a level
    /// of the value has two at most, a variant and its record, and between
    /// them stand hosts and secrets.
    fn partsDeep(limits: v.Limits) u32 {
        return 2 * limits.max_depth + 1 + limits.max_depth + 128;
    }

    noinline fn over(w: *Values, depth: u32) Error {
        var c: Ctx = .{ .arena = w.arena, .diag = w.diag, .hints = null };
        const limits = w.limits.?;
        if (depth > partsDeep(limits)) return c.fail(.@"nesting-too-deep", w.root, "nesting deeper than {d} levels", .{limits.max_depth});
        return c.fail(.@"text-too-long", w.root, "the value is written as more than {d} characters", .{limits.max_text_length});
    }
};

/// The value `d` is written as, without limits.
fn plainValue(arena: Allocator, d: Decoded, diag: ?*Diagnostic, mode: SecretMode) Error!Value {
    var w: Values = .{ .arena = arena, .diag = diag };
    return valueAt(&w, d, &Path.root, mode, 0);
}

fn valueAt(w: *Values, d: Decoded, path: *const Path, mode: SecretMode, depth: u32) Error!Value {
    const arena = w.arena;
    const diag = w.diag;
    try w.enter(depth);
    return switch (d) {
        .int, .decimal => |s| .{ .number = s },
        .float64 => |x| floatValue(arena, f64, x),
        .float32 => |x| floatValue(arena, f32, x),
        .string => |s| .{ .string = s },
        .bytes => |b| .{ .bytes = b },
        // Inside a `Secret` every place is the secret's (§15).
        .array => |items| blk: {
            const out = try arena.alloc(Value, items.len);
            for (items, 0..) |x, i| {
                const p = path.index(i);
                out[i] = try valueAt(w, x, if (mode == .inside) path else &p, mode, depth + 1);
            }
            break :blk .{ .array = out };
        },
        .map, .record => |entries| blk: {
            const out = try arena.alloc(v.Field, entries.len);
            for (entries, 0..) |e, i| {
                const p = path.key(e.key);
                out[i] = .{ .key = e.key, .value = try valueAt(w, e.value, if (mode == .inside) path else &p, mode, depth + 1) };
            }
            break :blk .{ .record = out };
        },
        .variant => |t| blk: {
            const out = try arena.alloc(Value, t.args.len);
            for (t.args, 0..) |x, i| {
                // A record payload is at the variant's place (§15).
                const p = path.index(i);
                out[i] = try valueAt(w, x, if ((t.args.len == 1 and x == .record) or mode == .inside) path else &p, mode, depth + 1);
            }
            break :blk .{ .variant = .{ .tag = t.tag, .args = out } };
        },
        .unknown => |u| .{ .variant = u },
        .any => |x| x,
        .secret => |s| switch (mode) {
            .refuse, .refuse_encode => refuseSecret(arena, diag, path, mode),
            .write => revealed(w, s, path, depth),
            .inside => valueAt(w, s.reveal(), path, .inside, depth + 1),
        },
        .time => |t| blk: {
            const args = try arena.alloc(Value, 1);
            args[0] = .{ .string = t.text };
            break :blk .{ .variant = .{ .tag = t.kind.typeName(), .args = args } };
        },
        .host => |h| valueAt(w, try encodeHost(arena, h, diag, path, mode), path, mode, depth + 1),
    };
}

/// Refuses the first secret of `d`, a value of the type `t` where that is
/// known: what is held in a `Secret`, and whatever stands where the type has
/// one (spec §15, "Encoding a secret"). It is at the outermost `Secret`: a
/// path into it could show a key of it. `w` bounds the walk as it bounds the
/// one that writes: the result may contain itself, behind what was wrong.
fn refuseSecrets(w: *Values, t: ?*const Type, d: Decoded, path: *const Path, depth: u32) Error!void {
    if (d == .secret or (t != null and t.?.isSecret())) return refuseSecret(w.arena, w.diag, path, .refuse_encode);
    try w.enter(depth);
    switch (d) {
        .array => |items| for (items, 0..) |x, i| {
            try refuseSecrets(w, partType(t, .item), x, &path.index(i), depth + 1);
        },
        .map, .record => |entries| for (entries) |e| {
            try refuseSecrets(w, partType(t, .{ .key = e.key }), e.value, &path.key(e.key), depth + 1);
        },
        .variant => |x| for (x.args, 0..) |y, i| {
            const at = path.index(i);
            // A record payload is at the variant's place (§15).
            const same = x.args.len == 1 and y == .record;
            try refuseSecrets(w, partType(t, .{ .argument = .{ .tag = x.tag, .index = i } }), y, if (same) path else &at, depth + 1);
        },
        .host => |h| {
            const x = encodeHost(w.arena, h, null, path, .inside) catch |e| return if (e == error.OutOfMemory) e;
            try refuseSecrets(w, t, x, path, depth + 1);
        },
        else => {},
    }
}

fn partType(t: ?*const Type, part: Type.Part) ?*const Type {
    return if (t) |x| x.ofPart(part) else null;
}

/// The value `d`, of the type `t`, is written as: within the limits, and
/// without a secret unless `options` reveals them.
fn valueToWrite(arena: Allocator, t: *const Type, d: Decoded, options: EncodeOptions, path: *const Path, index: ?usize) Error!Value {
    return writable(arena, d, options, path, index) catch |e| {
        // What is wrong may be in a secret that isn't held in one. A value
        // that is too large may have no end, and its error shows nothing of it.
        if (options.diagnostic) |dg| if (e == error.Haus and !options.reveal_secrets) switch (dg.code) {
            .@"text-too-long", .@"nesting-too-deep" => {},
            else => {
                var w: Values = .{ .arena = arena, .diag = dg, .left = options.limits.max_text_length, .limits = options.limits, .root = path };
                try refuseSecrets(&w, t, d, path, 0);
            },
        };
        return e;
    };
}

fn writable(arena: Allocator, d: Decoded, options: EncodeOptions, path: *const Path, index: ?usize) Error!Value {
    var w: Values = .{ .arena = arena, .diag = options.diagnostic, .left = options.limits.max_text_length, .limits = options.limits, .root = path };
    const val = try valueAt(&w, d, path, if (options.reveal_secrets) .write else .refuse_encode, 0);
    // The limits of values built in code (§9 item 8): checked as written.
    const write: canonical.WriteOptions = .{ .limits = options.limits, .diagnostic = options.diagnostic };
    if (index) |i| try canonical.checkWritableAt(arena, val, write, i) else try canonical.checkWritable(arena, val, write);
    return val;
}

/// The value a `Secret` holds. One built in code that is no haus value (a
/// tag that isn't one) is `invalid-secret` here: the writer's own check
/// would show it.
noinline fn revealed(w: *Values, s: Decoded.Hidden, path: *const Path, depth: u32) Error!Value {
    const arena = w.arena;
    const diag = w.diag;
    const val = try valueAt(w, s.reveal(), path, .inside, depth + 1);
    const max = std.math.maxInt(u32);
    const limits: v.Limits = .{ .max_number_length = max, .max_exponent = max, .max_text_length = max };
    canonical.checkWritable(arena, val, .{ .limits = limits }) catch |e| switch (e) {
        error.OutOfMemory => return e,
        error.Haus => {
            var c: Ctx = .{ .arena = arena, .diag = diag, .hints = null };
            return c.fail(.@"invalid-secret", path, "the value of this Secret can't be written for its type (the value is not shown)", .{});
        },
    };
    return val;
}

/// `d` with every host value encoded by its codec (spec §13.4): what the
/// type's default host types would have decoded.
pub fn lower(arena: Allocator, d: Decoded, diag: ?*Diagnostic) Error!Decoded {
    return lowerAt(arena, d, diag, &Path.root, .write);
}

fn lowerAt(arena: Allocator, d: Decoded, diag: ?*Diagnostic, path: *const Path, mode: SecretMode) Error!Decoded {
    return switch (d) {
        // Inside a `Secret` every place is the secret's (§15).
        .array => |items| blk: {
            const out = try arena.alloc(Decoded, items.len);
            for (items, 0..) |x, i| {
                const p = path.index(i);
                out[i] = try lowerAt(arena, x, diag, if (mode == .inside) path else &p, mode);
            }
            break :blk .{ .array = out };
        },
        .map, .record => |entries| blk: {
            const out = try arena.alloc(Decoded.Entry, entries.len);
            for (entries, 0..) |e, i| {
                const p = path.key(e.key);
                out[i] = .{ .key = e.key, .value = try lowerAt(arena, e.value, diag, if (mode == .inside) path else &p, mode) };
            }
            break :blk if (d == .map) .{ .map = out } else .{ .record = out };
        },
        .variant => |t| blk: {
            const out = try arena.alloc(Decoded, t.args.len);
            for (t.args, 0..) |x, i| {
                const p = path.index(i);
                out[i] = try lowerAt(arena, x, diag, if ((t.args.len == 1 and x == .record) or mode == .inside) path else &p, mode);
            }
            break :blk .{ .variant = .{ .tag = t.tag, .args = out } };
        },
        .secret => |s| blk: {
            const box = try arena.create(Decoded);
            box.* = try lowerAt(arena, s.reveal(), diag, path, .inside);
            break :blk .{ .secret = .of(box) };
        },
        .host => |h| lowerAt(arena, try encodeHost(arena, h, diag, path, mode), diag, path, mode),
        else => d,
    };
}

pub const EncodeOptions = struct {
    diagnostic: ?*Diagnostic = null,
    limits: v.Limits = .{},
    /// The codecs to check the encoded value with (spec §13.4): pass the
    /// ones it was decoded with, so their rules run when encoding too.
    /// Host values are encoded by their own codec in any case.
    codecs: ?*const Codecs = null,
    /// Whether every `Secret` is written in full (spec §15, "Encoding a
    /// secret", `revealSecrets`). Off by default: a secret is refused,
    /// `cannot-encode` at the secret, in an error that doesn't show it, so
    /// a secret leaves the program only by its choice. With it, the value
    /// built is ordinary data, and its canonical form and hash include the
    /// secret.
    reveal_secrets: bool = false,
};

/// Encodes a decoded result with the definition `def` (spec §15): the
/// value it is written as, checked to be one the type accepts and within
/// the limits (§9 item 8). A result the type doesn't accept (one built in
/// code) is `cannot-encode` at its place, but for a field that a closed
/// record doesn't list, `unknown-field` as in decoding; inside a `Secret`,
/// `invalid-secret`. A `Secret` is refused (`cannot-encode` at the
/// secret) unless `options.reveal_secrets` is set.
pub fn encode(arena: Allocator, def: *const Def, d: Decoded, options: EncodeOptions) Error!Value {
    try @import("root.zig").checkLimits(options.limits, options.diagnostic);
    const val = try valueToWrite(arena, whole(def), d, options, &Path.root, null);
    var inner: Diagnostic = .{};
    // A value at a `Secret`'s place that isn't held in one (built in code)
    // is refused there too.
    return accepted(arena, whole(def), val, options, &inner, &Path.root) catch |e| refused(e, options.diagnostic, &inner);
}

/// What `encode` writes, as decoding it gives it: every part as its type has
/// it, and no host values. For a writer that goes by the type (schema-based JSON).
pub fn encodeDecoded(arena: Allocator, def: *const Def, d: Decoded, options: EncodeOptions) Error!Decoded {
    const val = try valueToWrite(arena, whole(def), d, options, &Path.root, null);
    var inner: Diagnostic = .{};
    var c: Ctx = .{ .arena = arena, .diag = &inner, .hints = null, .refuse_secrets = !options.reveal_secrets };
    return c.decode(whole(def), val, &Path.root) catch |e| refused(e, options.diagnostic, &inner);
}

/// The error of encoding a value that decoding refuses with `inner`.
fn refused(e: Error, diagnostic: ?*Diagnostic, inner: *Diagnostic) Error {
    if (e != error.Haus) return e;
    if (diagnostic) |dg| {
        if (inner.code == .@"invalid-secret") {
            dg.set(.@"invalid-secret", "the value of this Secret can't be written for its type (the value is not shown)", .{});
        } else {
            dg.set(encodeCode(inner.code), "the value can't be written with this type: {s}", .{inner.message()});
        }
        if (inner.long_path) |p| dg.keepPath(p) else dg.setPath(inner.path());
    }
    return e;
}

/// `val`, a value to write, as the type `t` accepts it: without the fields
/// that an open record doesn't list (spec §15, "Encoding"), which only a value
/// built in code has. `valueToWrite` has checked the depth limit as `decode`
/// does: it needn't walk the value for it again.
fn accepted(arena: Allocator, t: *const Type, val: Value, options: EncodeOptions, diagnostic: ?*Diagnostic, path: *const Path) Error!Value {
    var c: Ctx = .{ .arena = arena, .diag = diagnostic, .hints = null, .codecs = options.codecs, .refuse_secrets = !options.reveal_secrets, .keep = options.codecs != null };
    _ = try c.decode(t, val, path);
    if (!c.dropped) return val;
    var listed: Ctx = .{ .arena = arena, .diag = diagnostic, .hints = null };
    return valueToWrite(arena, t, try listed.decode(t, val, path), .{ .diagnostic = diagnostic, .limits = options.limits, .reveal_secrets = true }, path, null);
}

/// The code of encoding a value that decoding refuses with `code`, outside a
/// `Secret` (spec §15, "Encoding").
pub fn encodeCode(code: Code) Code {
    return if (code == .@"unknown-field") code else .@"cannot-encode";
}

/// Whether decoding a value of `def` can run a type's rule: `def` or
/// a type it names, directly or through other types, has one.
pub fn reachesRule(arena: Allocator, def: *const Def) Allocator.Error!bool {
    var seen: std.AutoHashMapUnmanaged(*const anyopaque, void) = .empty;
    var work: std.ArrayList(*const Type) = .empty;
    try work.append(arena, def.body);
    if (hasRule(def)) return true;
    while (work.pop()) |t| {
        if ((try seen.fetchPut(arena, t, {})) != null) continue;
        switch (t.kind) {
            .named => |d| {
                if (hasRule(d)) return true;
                try work.append(arena, d.end.body);
            },
            .record => |r| try work.appendSlice(arena, r.types),
            .variant => |x| for (x.payloads) |p| {
                if ((try seen.fetchPut(arena, p, {})) == null) try work.appendSlice(arena, p.args);
            },
            .builtin => |b| if (b.type.arity() > 0) try work.append(arena, b.arg),
            .time, .link => {},
        }
    }
    return false;
}

/// Runs the codecs of `options` on a result decoded without them, such as
/// `json.fromJson`'s: the result `decode` would have given with them.
pub fn applyCodecs(arena: Allocator, def: *const Def, d: Decoded, options: DecodeOptions) Error!Decoded {
    return decode(arena, def, try plainValue(arena, d, options.diagnostic, .write), options);
}

// ── texts and streams ────────────────────────────────────────

pub const TextOptions = struct {
    diagnostic: ?*Diagnostic = null,
    hints: ?*std.ArrayList(Issue) = null,
    limits: v.Limits = .{},
    codecs: ?*const Codecs = null,
    /// For a `Stream` type: a comma after the last item too, else
    /// `stream-truncated` (spec §6).
    strict: bool = false,
};

/// The item type of a `Stream a` definition, or null for another type.
pub fn streamItem(def: *const Def) ?*const Type {
    if (!def.stream) return null;
    return def.body.kind.builtin.arg;
}

/// Reads a stream with a `Stream a` type (spec §15, "Streams"): each
/// top-level value is decoded as an `a` as it arrives, and an error's place
/// starts with the item's index (`$[3].price`). Items are read one at a
/// time: an item's error comes before a syntax error in a later item, also
/// in the same chunk.
pub const TypedStreamReader = struct {
    reader: StreamReader,
    item: *const Type,
    index: usize = 0,
    diag: ?*Diagnostic,
    hints: ?*std.ArrayList(Issue),
    limits: v.Limits,
    codecs: ?*const Codecs,

    /// `def` must be a `Stream a` (`streamItem(def) != null`).
    pub fn init(gpa: Allocator, def: *const Def, options: TextOptions) Error!TypedStreamReader {
        const item = streamItem(def) orelse unreachable;
        return .{
            // Item by item: an item's error comes before a syntax error in
            // a later item (spec §15, "Streams").
            .reader = try StreamReader.init(gpa, .{ .limits = options.limits, .strict = options.strict, .diagnostic = options.diagnostic }),
            .item = item,
            .diag = options.diagnostic,
            .hints = options.hints,
            .limits = options.limits,
            .codecs = options.codecs,
        };
    }

    pub fn deinit(r: *TypedStreamReader) void {
        r.reader.deinit();
    }

    /// Decodes values the reader gave. At one that fails, those before it
    /// are returned and the error comes from the next call.
    fn items(r: *TypedStreamReader, arena: Allocator, vals: []const Value) Error![]const Decoded {
        const out = try arena.alloc(Decoded, vals.len);
        for (vals, 0..) |val, i| {
            const p = Path.root.index(r.index);
            out[i] = decodeType(arena, r.item, val, .{ .diagnostic = r.diag, .hints = r.hints, .base = &p, .limits = r.limits, .codecs = r.codecs }) catch |e| {
                if (e != error.Haus) return e;
                try r.reader.failLater(i > 0);
                return if (i > 0) out[0..i] else e;
            };
            r.index += 1;
        }
        return out;
    }

    /// The next chunk of bytes; returns the items it completed. An error
    /// after some of them comes from the next call.
    pub fn push(r: *TypedStreamReader, arena: Allocator, chunk: []const u8) Error![]const Decoded {
        return r.read(arena, try r.reader.push(arena, chunk));
    }

    /// `items`; a reader that memory runs out for has lost values, and
    /// can't go on.
    fn read(r: *TypedStreamReader, arena: Allocator, vals: []const Value) Error![]const Decoded {
        return r.items(arena, vals) catch |e| {
            if (e == error.OutOfMemory) r.reader.stop();
            return e;
        };
    }

    /// The end of the stream; returns the last item, if any.
    pub fn end(r: *TypedStreamReader, arena: Allocator) Error!?Decoded {
        const last = try r.reader.end(arena) orelse return null;
        const out = try r.read(arena, &.{last});
        return out[0];
    }
};

/// Decodes a text with a definition: for a `Stream a`, every top-level
/// value (the result is an array of the items); for any other type, the
/// one value of a single document (`not-one-value` at `$` otherwise).
pub fn decodeText(gpa: Allocator, arena: Allocator, def: *const Def, text: []const u8, options: TextOptions) Error!Decoded {
    if (def.stream) {
        var r = try TypedStreamReader.init(gpa, def, options);
        defer r.deinit();
        var out: std.ArrayList(Decoded) = .empty;
        try out.appendSlice(arena, try r.push(arena, text));
        if (try r.end(arena)) |last| try out.append(arena, last);
        return .{ .array = out.items };
    }
    const root = @import("root.zig");
    const values = try root.parseInto(arena, gpa, text, .{ .limits = options.limits, .diagnostic = options.diagnostic });
    if (values.len != 1) {
        if (options.diagnostic) |d| {
            d.set(.@"not-one-value", "expected one value, found {s}", .{if (values.len == 0) "none" else "more than one"});
            d.line = 0;
            d.column = 0;
            d.setPath("$");
        }
        return error.Haus;
    }
    // The parser has checked the depth limit (at most the supported depth,
    // or it would have failed), counting levels as `decode` does.
    return decodeWithin(arena, def, values[0], .{ .diagnostic = options.diagnostic, .hints = options.hints, .limits = options.limits, .codecs = options.codecs });
}

/// Encodes what `decodeText` gave: an array of the items' values for a
/// stream, the value otherwise.
pub fn encodeText(arena: Allocator, def: *const Def, d: Decoded, options: EncodeOptions) Error!Value {
    try @import("root.zig").checkLimits(options.limits, options.diagnostic);
    const item = streamItem(def) orelse return encode(arena, def, d, options);
    const out = try arena.alloc(Value, d.array.len);
    for (d.array, 0..) |x, i| {
        const p = Path.root.index(i);
        const val = try valueToWrite(arena, item, x, options, &p, i);
        out[i] = accepted(arena, item, val, options, options.diagnostic, &p) catch |e| switch (e) {
            error.Haus => {
                if (options.diagnostic) |dg| if (dg.code != .@"invalid-secret") {
                    dg.code = encodeCode(dg.code);
                };
                return e;
            },
            else => return e,
        };
    }
    return .{ .array = out };
}

/// Checks a text against a definition as a tool does (spec §14): the
/// hints and every error (spec §14, "Every error"), in the order of their
/// places in the text (a record's `missing-field` before its fields).
pub fn check(gpa: Allocator, arena: Allocator, def: *const Def, text: []const u8) Error![]const Issue {
    return checkWith(gpa, arena, def, text, .{});
}

pub const CheckOptions = struct {
    limits: v.Limits = .{},
    /// Codecs the check runs too (`codec-rejected`). The types' rules are
    /// checked with or without them (`rule-rejected`, packages.md §6).
    codecs: ?*const Codecs = null,
    /// Stop at the first error (`haus check --first`): the hints found
    /// before it, and that error.
    first: bool = false,
    /// Reporting every error, the check stops after this many errors (spec
    /// §14, "Every error": bounded work on hostile input) and says so
    /// (`CheckReport.stopped`). One cap for the whole check, a stream's
    /// every item together; hints don't count. 0: no cap. The spec asks a
    /// tool that stops for at least 100.
    max_errors: u32 = default_max_errors,
    /// The check reports at most this many hints (spec §14,
    /// `schema.check.hints-cap`), counted apart from the errors: hints
    /// never use up the cap of errors, nor errors that of hints. Past it,
    /// the hints are counted, not kept (`CheckReport.hints_left_out`). One
    /// cap for the whole check. 0: no cap. The spec asks for at least 100.
    max_hints: u32 = default_max_hints,

    pub const default_max_errors = 200;
    pub const default_max_hints = 200;
};

/// What a check found.
pub const CheckReport = struct {
    /// The hints and errors, in the order of their places in the text. An
    /// error in the text (syntax or a limit) has no path, and its line and
    /// column.
    issues: []const Issue,
    /// The check stopped at `CheckOptions.max_errors` errors: the rest of
    /// the text was not checked, and may have more.
    stopped: bool = false,
    /// The hints found past `CheckOptions.max_hints` and not reported
    /// (`4900 more hints not shown`).
    hints_left_out: u64 = 0,
};

/// The state of a check reporting every error.
const AllErrors = struct {
    /// The cap (0: none), for the whole check.
    max: u32,
    /// The errors found so far.
    count: u32 = 0,
    stopped: bool = false,
    /// The cap of hints, counted apart.
    hints: HintCap = .{ .max = 0 },
};

/// A check's cap of hints (0: none), its count, and the hints past it.
const HintCap = struct {
    max: u32,
    count: u32 = 0,
    left_out: u64 = 0,
};

/// `check` with limits, codecs, the first-error mode and the cap.
pub fn checkWith(gpa: Allocator, arena: Allocator, def: *const Def, text: []const u8, options: CheckOptions) Error![]const Issue {
    return (try checkReport(gpa, arena, def, text, options)).issues;
}

/// `checkWith`, and whether the check stopped at the cap.
///
/// A document is parsed first: a syntax or limit error is its only issue
/// (spec §14, "Every error"). A stream is checked item by item: the errors
/// of the items before a syntax or limit error, then that error, which
/// ends the check. Every value is checked:
/// each failing place once; nothing below a value that failed at its own
/// level (another kind, an unknown tag of a closed variant, a wrong
/// payload, a value its type or a codec rejects); a record checks every
/// field, an array, a map, a stream and a positional payload every
/// element; inside a `Secret`, the first error is one `invalid-secret` at
/// the secret, and no hints.
pub fn checkReport(gpa: Allocator, arena: Allocator, def: *const Def, text: []const u8, options: CheckOptions) Error!CheckReport {
    var issues: std.ArrayList(Issue) = .empty;
    var all: AllErrors = .{ .max = options.max_errors, .hints = .{ .max = options.max_hints } };
    if (def.stream) {
        try checkStream(gpa, arena, def, text, options, &all, &issues);
        return .{ .issues = issues.items, .stopped = all.stopped, .hints_left_out = all.hints.left_out };
    }
    // A document: parsed whole first; a syntax or limit error is its one error.
    var d: Diagnostic = .{};
    const root = @import("root.zig");
    const parsed = root.parseAll(arena, text, .{ .limits = options.limits, .diagnostic = &d }) catch |e| switch (e) {
        error.Haus => {
            try appendDiag(arena, &issues, &d);
            return .{ .issues = issues.items };
        },
        else => return e,
    };
    if (parsed.value.len != 1) {
        d.set(.@"not-one-value", "expected one value, found {s}", .{if (parsed.value.len == 0) "none" else "more than one"});
        d.setPath("$");
        try appendDiag(arena, &issues, &d);
        return .{ .issues = issues.items };
    }
    _ = try checkValue(arena, def, parsed.value[0], &Path.root, options, &all, &issues, &d);
    return .{ .issues = issues.items, .stopped = all.stopped, .hints_left_out = all.hints.left_out };
}

/// A `Stream` checked item by item, as a stream decoder reads it (spec
/// §14, "Every error"): each item is parsed, then checked, before the next
/// is read. A syntax or limit error ends the check, after the errors of the
/// items before it; stopping at the first error, an item's error before it
/// is the one.
/// Never inlined: its diagnostics stay off the document check's frame
/// (spec §7, the stack needed at the supported depth).
noinline fn checkStream(gpa: Allocator, arena: Allocator, def: *const Def, text: []const u8, options: CheckOptions, all: *AllErrors, issues: *std.ArrayList(Issue)) Error!void {
    var pd: Diagnostic = .{};
    var d: Diagnostic = .{};
    var r = try StreamReader.init(gpa, .{ .limits = options.limits, .diagnostic = &pd });
    defer r.deinit();
    var index: usize = 0;
    // The reader gives the items before an error, and the error after them.
    const items = r.push(arena, text) catch |e| switch (e) {
        error.Haus => return appendDiag(arena, issues, &pd),
        else => return e,
    };
    for (items) |val| {
        const p = Path.root.index(index);
        index += 1;
        if (try checkValue(arena, def, val, &p, options, all, issues, &d)) return;
    }
    const last = r.end(arena) catch |e| switch (e) {
        error.Haus => return appendDiag(arena, issues, &pd),
        else => return e,
    };
    if (last) |val| {
        const p = Path.root.index(index);
        _ = try checkValue(arena, def, val, &p, options, all, issues, &d);
    }
}

/// Checks one value (a document's, or a stream's item at `path`), adding
/// its hints and errors to `issues`. True when the check ends there: the
/// first error in the first-error mode, or the cap. `d` is the caller's
/// diagnostic, so that no frame of the check holds one of its own.
fn checkValue(arena: Allocator, def: *const Def, val: Value, path: *const Path, options: CheckOptions, all: *AllErrors, issues: *std.ArrayList(Issue), d: *Diagnostic) Error!bool {
    const before = all.count;
    const result = if (options.first) blk: {
        var c: Ctx = .{ .arena = arena, .diag = d, .hints = issues, .codecs = options.codecs, .hint_cap = &all.hints };
        break :blk checkOne(&c, def, val, path, options.limits);
    } else blk: {
        var c: AllCtx = .{ .arena = arena, .diag = d, .hints = issues, .codecs = options.codecs, .all = all, .hint_cap = &all.hints };
        break :blk checkOne(&c, def, val, path, options.limits);
    };
    result catch |e| switch (e) {
        error.Haus => {
            // Collected where it was found, unless it is the first-error
            // mode (or an error that didn't come through `fail`).
            if (options.first or all.count == before) {
                try appendDiag(arena, issues, d);
                all.count += 1;
                if (all.max != 0 and all.count >= all.max) all.stopped = true;
            }
            return options.first or all.stopped;
        },
        else => return e,
    };
    return all.stopped;
}

fn appendDiag(arena: Allocator, issues: *std.ArrayList(Issue), d: *const Diagnostic) Allocator.Error!void {
    try issues.append(arena, .{ .kind = .err, .code = d.code, .path = try arena.dupe(u8, d.path()), .message = try arena.dupe(u8, d.message()), .line = d.line, .column = d.column });
}

/// One value of a checked text, as `decodeText` decodes it.
fn checkOne(c: anytype, def: *const Def, val: Value, path: *const Path, limits: v.Limits) Error!void {
    if (streamItem(def)) |item| {
        try checkDepth(c, val, limits, path);
        _ = try c.decode(item, val, path);
        return;
    }
    // The parser has checked the depth limit, as for `decodeText`.
    _ = try c.decode(&def.node, val, path);
}

/// The issues of a check as `Error code path; Hint code path; `.
fn issuesText(arena: Allocator, issues: []const Issue) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (issues) |i| try out.print(arena, "{s} {s} {s}; ", .{ if (i.kind == .hint) "Hint" else "Error", i.code.name(), i.path });
    return out.items;
}

fn checkText(arena: Allocator, schema_text: []const u8, name: []const u8, text: []const u8, options: CheckOptions) !struct { []const u8, bool } {
    const s = try schema_mod.load(arena, schema_text, .{});
    const r = try checkReport(std.testing.allocator, arena, s.get(name).?, text, options);
    return .{ try issuesText(arena, r.issues), r.stopped };
}

test "every error, and the first-error mode" {
    var state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    const t = std.testing;
    const sch = "type Root = { a: Int, b: < P Int String | Q >, c: Secret { x: Int, y: Int }, d: Secret (Secret Int) }";
    const bad = "{ a: \"x\", b: P(\"1\", 2), c: { x: \"1\", y: \"2\" }, d: \"z\", e: 1 }";
    // Each positional argument; one `invalid-secret` per secret, however
    // many errors are inside, nested secrets too.
    try t.expectEqualStrings("Error type-mismatch $.a; Error type-mismatch $.b[0]; Error type-mismatch $.b[1]; Error invalid-secret $.c; Error invalid-secret $.d; Hint unlisted-field $.e; ", (try checkText(a, sch, "Root", bad, .{}))[0]);
    // The first error, and the hints found before it.
    try t.expectEqualStrings("Error type-mismatch $.a; ", (try checkText(a, sch, "Root", bad, .{ .first = true }))[0]);
    try t.expectEqualStrings("Hint unlisted-field $.z; Error type-mismatch $.a; ", (try checkText(a, "type R = { a: Int, b: Int }", "R", "{ z: 1, a: \"x\", b: \"y\", w: 2 }", .{ .first = true }))[0]);
    try t.expectEqualStrings("Hint unlisted-field $.z; Error type-mismatch $.a; Error type-mismatch $.b; Hint unlisted-field $.w; ", (try checkText(a, "type R = { a: Int, b: Int }", "R", "{ z: 1, a: \"x\", b: \"y\", w: 2 }", .{}))[0]);
    // Each missing field is reported, at the record.
    try t.expectEqualStrings("Error missing-field $; Error missing-field $; ", (try checkText(a, "type R = { a: Int, b: Int }", "R", "{}", .{}))[0]);
    // A codec-free value its type rejects: nothing below it is looked at.
    try t.expectEqualStrings("Error invalid-time $.t[0]; Error out-of-range $.n; ", (try checkText(a, "import std/time (Date)\ntype R = { t: Date, n: UInt8 }", "R", "{ t: Date(\"2023-02-30\"), n: 256 }", .{}))[0]);
}

test "every error of a stream, item by item" {
    var state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    const t = std.testing;
    const sch = "type Log = Stream { n: Int }";
    try t.expectEqualStrings("Error type-mismatch $[0].n; Hint unlisted-field $[1].z; Error missing-field $[2]; ", (try checkText(a, sch, "Log", "{ n: \"a\" },\n{ n: 1, z: 2 },\n{},\n", .{}))[0]);
    try t.expectEqualStrings("Error type-mismatch $[0].n; ", (try checkText(a, sch, "Log", "{ n: \"a\" },\n{},\n", .{ .first = true }))[0]);
    // A syntax error ends the check, after the errors of the items before it.
    const text = "{ n: \"a\", z: 1 },\n{ n: },\n{ n: \"b\" },\n";
    try t.expectEqualStrings("Error type-mismatch $[0].n; Hint unlisted-field $[0].z; Error expected-value ; ", (try checkText(a, sch, "Log", text, .{}))[0]);
    try t.expectEqualStrings("Error type-mismatch $[0].n; ", (try checkText(a, sch, "Log", text, .{ .first = true }))[0]);
    // With no error before it, the syntax error is the first one; it has
    // a line and a column, and no path.
    const s = try schema_mod.load(a, sch, .{});
    const r = try checkReport(t.allocator, a, s.get("Log").?, "{ n: 1 },\n{ n: },\n", .{ .first = true });
    try t.expectEqual(1, r.issues.len);
    try t.expectEqual(Code.@"expected-value", r.issues[0].code);
    try t.expectEqualStrings("", r.issues[0].path);
    try t.expectEqual(@as(u32, 2), r.issues[0].line);
    // A typed stream decoder reads the same way.
    var d: Diagnostic = .{};
    try t.expectError(error.Haus, decodeText(t.allocator, a, s.get("Log").?, text, .{ .diagnostic = &d }));
    try t.expectEqual(Code.@"type-mismatch", d.code);
    try t.expectEqualStrings("$[0].n", d.path());
    // Invalid UTF-8 is an error of the item it is in (spec §14,
    // `schema.check.all-errors-stream-utf8`): after the errors before it.
    const bad = "1,\n\"ok\",\n\"\xff\"";
    try t.expectEqualStrings("Error type-mismatch $[0]; Error invalid-utf8 ; ", (try checkText(a, "type Root = Stream String", "Root", bad, .{}))[0]);
    try t.expectEqualStrings("Error type-mismatch $[0]; ", (try checkText(a, "type Root = Stream String", "Root", bad, .{ .first = true }))[0]);
    // A document's invalid UTF-8 is its one error.
    try t.expectEqualStrings("Error invalid-utf8 ; ", (try checkText(a, "type Root = Array String", "Root", "[1, \"\xff\"]", .{}))[0]);
}

test "hints have a cap of their own, and the check says how many it left out" {
    var state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    const t = std.testing;
    const s = try schema_mod.load(a, "type R = Array { id: Int }", .{});
    var text: std.ArrayList(u8) = .empty;
    try text.append(a, '[');
    for (0..250) |_| try text.appendSlice(a, "{ id: \"x\", a: 1 }, ");
    try text.append(a, ']');
    // 250 errors and 250 hints: each cap counts its own.
    const r = try checkReport(t.allocator, a, s.get("R").?, text.items, .{ .max_errors = 0 });
    var hints: usize = 0;
    var errs: usize = 0;
    for (r.issues) |i| {
        if (i.kind == .hint) hints += 1 else errs += 1;
    }
    try t.expectEqual(CheckOptions.default_max_hints, hints);
    try t.expectEqual(250, errs);
    try t.expectEqual(50, r.hints_left_out);
    const none = try checkReport(t.allocator, a, s.get("R").?, text.items, .{ .max_errors = 0, .max_hints = 0 });
    try t.expectEqual(500, none.issues.len);
    try t.expectEqual(0, none.hints_left_out);
}

test "every error stops at the cap, and says so" {
    var state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    const t = std.testing;
    var text: std.ArrayList(u8) = .empty;
    try text.append(a, '[');
    for (0..300) |_| try text.appendSlice(a, "\"x\", ");
    try text.append(a, ']');
    const all = try checkText(a, "type R = Array Int", "R", text.items, .{});
    try t.expect(all[1]);
    try t.expectEqual(CheckOptions.default_max_errors, std.mem.count(u8, all[0], ";"));
    const no_cap = try checkText(a, "type R = Array Int", "R", text.items, .{ .max_errors = 0 });
    try t.expect(!no_cap[1]);
    try t.expectEqual(300, std.mem.count(u8, no_cap[0], ";"));
    // Below the cap, it hasn't stopped.
    const few = try checkText(a, "type R = Array Int", "R", "[\"x\", 1, \"y\"]", .{});
    try t.expect(!few[1]);
    // One cap for the whole check, a stream's items together; hints don't count.
    var items: std.ArrayList(u8) = .empty;
    for (0..150) |_| try items.appendSlice(a, "{ h: 1, n: \"x\", m: \"y\" },\n");
    const stream = try checkText(a, "type S = Stream { n: Int, m: Int }", "S", items.items, .{});
    try t.expect(stream[1]);
    try t.expectEqual(CheckOptions.default_max_errors, std.mem.count(u8, stream[0], "Error "));
    try t.expectEqual(100, std.mem.count(u8, stream[0], "Hint "));
}

test "a secret is hidden: printing, inspecting, std.json and writers without the schema" {
    var state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    const t = std.testing;
    const s = try schema_mod.load(a, "type T = { key: Secret String, n: Int }", .{});
    const d = try decodeText(t.allocator, a, s.get("T").?, "{ key: \"hunter2\", n: 1 }", .{});
    const key = d.get("key").?;
    try t.expectEqualStrings("{ \"key\": <redacted>, \"n\": 1 }", try std.fmt.allocPrint(a, "{f}", .{d}));
    try t.expect(std.mem.indexOf(u8, try std.fmt.allocPrint(a, "{any}", .{d}), "hunter2") == null);
    try t.expectEqualStrings("\"<redacted>\"", try std.json.Stringify.valueAlloc(a, key.secret, .{}));
    // A writer without the schema refuses it, without the value.
    var diag: Diagnostic = .{};
    try t.expectError(error.Haus, toValue(a, d, &diag));
    try t.expectEqual(Code.@"cannot-encode", diag.code);
    try t.expectEqualStrings("$.key", diag.path());
    try t.expect(std.mem.indexOf(u8, diag.message(), "hunter2") == null);
    // The explicit calls give it out.
    try t.expectEqualStrings("hunter2", key.reveal().string);
    try t.expectEqualStrings("hunter2", (try toValueRevealed(a, key, null)).string);
    // Encoding refuses it by default (spec §15, "Encoding a secret"): at
    // the secret, without the value; also a plain value built in code at a
    // secret's place.
    try t.expectError(error.Haus, encode(a, s.get("T").?, d, .{ .diagnostic = &diag }));
    try t.expectEqual(Code.@"cannot-encode", diag.code);
    try t.expectEqualStrings("$.key", diag.path());
    try t.expect(std.mem.indexOf(u8, diag.message(), "hunter2") == null);
    const plain: Decoded = .{ .record = &.{ .{ .key = "key", .value = .{ .string = "hunter2" } }, .{ .key = "n", .value = .{ .int = "1" } } } };
    try t.expectError(error.Haus, encode(a, s.get("T").?, plain, .{ .diagnostic = &diag }));
    try t.expectEqual(Code.@"cannot-encode", diag.code);
    try t.expectEqualStrings("$.key", diag.path());
    try t.expect(std.mem.indexOf(u8, diag.message(), "hunter2") == null);
    // With `reveal_secrets` it is written in full.
    const written = try encode(a, s.get("T").?, d, .{ .reveal_secrets = true });
    try t.expectEqualStrings("{key:\"hunter2\",n:1}", try canonical.canonical(a, written, .{}));
    // Content that is no haus value is `invalid-secret`, and not shown.
    const as = try schema_mod.load(a, "type T = { key: Secret Any }", .{});
    for ([_]Decoded{ .{ .any = .{ .variant = .{ .tag = "hunter2" } } }, .{ .any = .{ .number = "hunter2" } }, .{ .any = .{ .string = "hunter2\xff" } } }) |x| {
        const bad: Decoded = .{ .record = &.{.{ .key = "key", .value = .{ .secret = .of(&x) } }} };
        try t.expectError(error.Haus, encode(a, as.get("T").?, bad, .{ .diagnostic = &diag, .reveal_secrets = true }));
        try t.expectEqual(Code.@"invalid-secret", diag.code);
        try t.expectEqualStrings("$.key", diag.path());
        try t.expect(std.mem.indexOf(u8, diag.message(), "hunter2") == null);
    }
    // A stream's items too.
    const ls = try schema_mod.load(a, "type L = Stream (Secret String)", .{});
    const items = try decodeText(t.allocator, a, ls.get("L").?, "\"a\",\n\"b\"", .{});
    try t.expectError(error.Haus, encodeText(a, ls.get("L").?, items, .{ .diagnostic = &diag }));
    try t.expectEqualStrings("$[0]", diag.path());
    _ = try encodeText(a, ls.get("L").?, items, .{ .reveal_secrets = true });
}

test "a plain value where the type has a Secret is refused" {
    const t = std.testing;
    var arena_state = std.heap.ArenaAllocator.init(t.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const s = try schema_mod.load(a,
        \\type Field = { n: Int, k: Secret String }
        \\type List = Array (Secret String)
        \\type Keys = Map (Secret String)
        \\type Perhaps = Maybe (Secret String)
        \\type Args = < Pair Int (Secret String) | Login { k: Secret String } >
        \\type Box a = { value: a }
        \\type Generic = Box (Secret String)
        \\type Tree = { k?: Secret String, kids: Array Tree }
        \\type Name = Secret String
        \\type Named = { k: Name }
        \\type Twice = Secret Name
        \\type Inner = { i: Secret (Map (Secret String)) }
        \\type Raw = { k: Secret Any }
        \\type Items = Stream Name
    , .{});
    const plain: Decoded = .{ .string = "hunter2" };
    const hidden: Decoded = .{ .secret = .of(&plain) };
    const k: Decoded = .{ .record = &.{.{ .key = "k", .value = plain }} };
    const kids: Decoded = .{ .array = &.{ .{ .record = &.{.{ .key = "kids", .value = .{ .array = &.{} } }} }, .{ .record = &.{ .{ .key = "k", .value = plain }, .{ .key = "kids", .value = .{ .array = &.{} } } } } } };
    const cases = [_]struct { []const u8, Decoded, []const u8 }{
        .{ "Field", .{ .record = &.{ .{ .key = "n", .value = .{ .int = "1" } }, .{ .key = "k", .value = plain } } }, "$.k" },
        .{ "List", .{ .array = &.{plain} }, "$[0]" },
        .{ "Keys", .{ .map = &.{.{ .key = "a", .value = plain }} }, "$.a" },
        .{ "Perhaps", .{ .variant = .{ .tag = "Some", .args = &.{plain} } }, "$[0]" },
        .{ "Args", .{ .variant = .{ .tag = "Pair", .args = &.{ .{ .int = "1" }, plain } } }, "$[1]" },
        .{ "Args", .{ .variant = .{ .tag = "Login", .args = &.{k} } }, "$.k" },
        .{ "Generic", .{ .record = &.{.{ .key = "value", .value = plain }} }, "$.value" },
        .{ "Tree", .{ .record = &.{.{ .key = "kids", .value = kids }} }, "$.kids[1].k" },
        .{ "Named", k, "$.k" },
        .{ "Twice", plain, "$" },
        .{ "Twice", hidden, "$" },
        .{ "Inner", .{ .record = &.{.{ .key = "i", .value = .{ .map = &.{.{ .key = "hunter2", .value = plain }} } }} }, "$.i" },
        .{ "Inner", .{ .record = &.{.{ .key = "i", .value = .{ .map = &.{.{ .key = "hunter2", .value = hidden }} } }} }, "$.i" },
        // Values that couldn't be written either: not said, as it would show them.
        .{ "Named", .{ .record = &.{.{ .key = "k", .value = .{ .int = "hunter2" } }} }, "$.k" },
        .{ "Raw", .{ .record = &.{.{ .key = "k", .value = .{ .any = .{ .variant = .{ .tag = "hunter2" } } } }} }, "$.k" },
        .{ "Inner", .{ .record = &.{.{ .key = "i", .value = .{ .map = &.{ .{ .key = "hunter2", .value = plain }, .{ .key = "hunter2", .value = plain } } } }} }, "$.i" },
        // Hidden where the type has no `Secret`.
        .{ "Field", .{ .record = &.{ .{ .key = "n", .value = hidden }, .{ .key = "k", .value = plain } } }, "$.n" },
    };
    const json = @import("json.zig");
    for (cases) |c| {
        const def = s.get(c[0]).?;
        var diag: Diagnostic = .{};
        for (0..3) |how| {
            diag = .{};
            switch (how) {
                0 => try t.expectError(error.Haus, encode(a, def, c[1], .{ .diagnostic = &diag })),
                1 => try t.expectError(error.Haus, encodeText(a, def, c[1], .{ .diagnostic = &diag })),
                else => try t.expectError(error.Haus, json.toJson(a, def, c[1], .{ .diagnostic = &diag })),
            }
            try t.expectEqual(Code.@"cannot-encode", diag.code);
            try t.expectEqualStrings(c[2], diag.path());
            const shown = try std.fmt.allocPrint(a, "{f}", .{&diag});
            try t.expect(std.mem.indexOf(u8, shown, "hunter2") == null);
        }
    }
    var diag: Diagnostic = .{};
    try t.expectError(error.Haus, encodeText(a, s.get("Items").?, .{ .array = &.{plain} }, .{ .diagnostic = &diag }));
    try t.expectEqualStrings("$[0]", diag.path());
}

test "a result with shared parts, or one that contains itself, is encoded within the limits" {
    const t = std.testing;
    var arena_state = std.heap.ArenaAllocator.init(t.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const s = try schema_mod.load(a, "type T = { k: Any }\ntype L = Stream Any", .{});
    // Written out, 2^59 numbers.
    var parts: [60]Decoded = undefined;
    var pairs: [60][2]Decoded = undefined;
    parts[0] = .{ .int = "1" };
    for (1..60) |i| {
        pairs[i] = .{ parts[i - 1], parts[i - 1] };
        parts[i] = .{ .array = &pairs[i] };
    }
    var itself = [_]Decoded{ .{ .int = "1" }, undefined };
    itself[1] = .{ .array = &itself };
    var secret: Decoded = undefined;
    secret = .{ .secret = .of(&secret) };
    const limits: v.Limits = .{ .max_text_length = 10_000 };
    var diag: Diagnostic = .{};
    for ([_]struct { Decoded, Code }{
        .{ parts[59], .@"text-too-long" },
        .{ itself[1], .@"nesting-too-deep" },
        .{ secret, .@"nesting-too-deep" },
    }) |c| for ([_]bool{ false, true }) |reveal| {
        if (c[0] == .secret and !reveal) continue; // refused before it is looked into
        const options: EncodeOptions = .{ .diagnostic = &diag, .limits = limits, .reveal_secrets = reveal };
        const whole_value: Decoded = .{ .record = &.{.{ .key = "k", .value = c[0] }} };
        try t.expectError(error.Haus, encode(a, s.get("T").?, whole_value, options));
        try t.expectEqual(c[1], diag.code);
        try t.expectEqualStrings("$", diag.path());
        try t.expectError(error.Haus, encodeText(a, s.get("L").?, .{ .array = &.{ .{ .int = "1" }, c[0] } }, options));
        try t.expectEqual(c[1], diag.code);
        try t.expectEqualStrings("$[1]", diag.path());
    };
}

test "float spelling" {
    var buf: [64]u8 = undefined;
    const t = std.testing;
    try t.expectEqualStrings("0.1", formatFloat(f64, 0.1, &buf));
    try t.expectEqualStrings("100", formatFloat(f64, 100, &buf));
    try t.expectEqualStrings("1.5e-7", formatFloat(f64, 1.5e-7, &buf));
    try t.expectEqualStrings("0.000001", formatFloat(f64, 0.000001, &buf));
    try t.expectEqualStrings("1e21", formatFloat(f64, 1e21, &buf));
    try t.expectEqualStrings("100000000000000000000", formatFloat(f64, 1e20, &buf));
    try t.expectEqualStrings("-0", formatFloat(f64, -0.0, &buf));
    try t.expectEqualStrings("5e-324", formatFloat(f64, 5e-324, &buf));
    try t.expectEqualStrings("2097152.2", formatFloat(f32, 2097152.25, &buf));
    try t.expectEqualStrings("0.1", formatFloat(f32, 0.1, &buf));
    try t.expectEqualStrings("3.4028235e38", formatFloat(f32, 3.4028235e38, &buf));
}

test "a field that a closed record doesn't list is not written, as it is not read" {
    const t = std.testing;
    var arena_state = std.heap.ArenaAllocator.init(t.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const s = try schema_mod.load(a,
        \\type Base = { id: Int }
        \\type C = closed { ...Base, inner?: closed { a: Int }, k?: Secret (closed { a: Int }) }
        \\type V = < K closed { a: Int } | O { a: Int } >
        \\type O = { id: Int }
        \\type Log = Stream C
    , .{});
    const root = @import("root.zig");
    for ([_]struct { []const u8, []const u8, ?Code, []const u8 }{
        .{ "C", "{ id: 1, extra: 2 }", .@"unknown-field", "$.extra" },
        .{ "C", "{ id: 1, inner: { a: 1, extra: 2 } }", .@"unknown-field", "$.inner.extra" },
        .{ "V", "K { a: 1, extra: 2 }", .@"unknown-field", "$.extra" },
        .{ "C", "{ id: 1, k: { a: 1, hunter2: 2 } }", .@"invalid-secret", "$.k" },
        .{ "V", "O { a: 1, extra: 2 }", null, "" },
        .{ "O", "{ id: 1, extra: 2 }", null, "" },
    }) |c| {
        const def = s.get(c[0]).?;
        const value: Decoded = .{ .any = (try root.parseInto(a, t.allocator, c[1], .{}))[0] };
        var diag: Diagnostic = .{};
        if (c[2]) |code| {
            try t.expectError(error.Haus, encode(a, def, value, .{ .diagnostic = &diag, .reveal_secrets = true }));
            try t.expectEqual(code, diag.code);
            try t.expectEqualStrings(c[3], diag.path());
            try t.expect(std.mem.indexOf(u8, diag.message(), "hunter2") == null);
            try t.expectError(error.Haus, @import("json.zig").toJson(t.allocator, def, value, .{ .diagnostic = &diag, .reveal_secrets = true }));
            try t.expectEqual(code, diag.code);
            try t.expectEqualStrings(c[3], diag.path());
        } else {
            // An open record leaves it out.
            const written = try @import("canonical.zig").canonical(a, try encode(a, def, value, .{ .diagnostic = &diag }), .{});
            try t.expectEqualStrings(if (c[0][0] == 'V') "O{a:1}" else "{id:1}", written);
            const j = try @import("json.zig").toJson(a, def, value, .{ .diagnostic = &diag });
            try t.expect(std.mem.indexOf(u8, j, "extra") == null);
        }
    }
    const open: Decoded = .{ .any = (try root.parseInto(a, t.allocator, "{ id: 1, extra: 2 }", .{}))[0] };
    const items = try encodeText(a, (try schema_mod.load(a, "type O = { id: Int }\ntype L = Stream O", .{})).get("L").?, .{ .array = &.{open} }, .{});
    try t.expectEqual(1, items.array[0].record.len);
    const extra: Decoded = .{ .any = (try root.parseInto(a, t.allocator, "{ id: 1, extra: 2 }", .{}))[0] };
    var diag: Diagnostic = .{};
    try t.expectError(error.Haus, encodeText(a, s.get("Log").?, .{ .array = &.{extra} }, .{ .diagnostic = &diag }));
    try t.expectEqual(Code.@"unknown-field", diag.code);
    try t.expectEqualStrings("$[0].extra", diag.path());
}

test "the search for a secret in what can't be written ends" {
    var d: Diagnostic = .{};
    var state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer state.deinit();
    const limits: v.Limits = .{ .max_text_length = 100_000 };
    // An array that holds itself.
    var itself: [1]Decoded = undefined;
    itself[0] = .{ .array = &itself };
    var w: Values = .{ .arena = state.allocator(), .diag = &d, .left = limits.max_text_length, .limits = limits };
    try std.testing.expectError(error.Haus, refuseSecrets(&w, null, itself[0], &Path.root, 0));
    try std.testing.expectEqual(Code.@"nesting-too-deep", d.code);
    // 60 levels, each with the one below it twice.
    var levels: [60][2]Decoded = undefined;
    var x: Decoded = .{ .int = "1" };
    for (&levels) |*pair| {
        pair.* = .{ x, x };
        x = .{ .array = pair };
    }
    w = .{ .arena = state.allocator(), .diag = &d, .left = limits.max_text_length, .limits = limits };
    try std.testing.expectError(error.Haus, refuseSecrets(&w, null, x, &Path.root, 0));
    try std.testing.expectEqual(Code.@"text-too-long", d.code);
}

test "a value in secrets and named types is counted once" {
    const gpa = std.testing.allocator;
    const s = try schema_mod.load(gpa,
        \\type S = Secret (Secret (Secret (Secret T)))
        \\type T = closed < T String >
        \\  by "x"
        \\  where T(s): s is lower*
        \\  ok T("a")
        \\  bad T("1")
        \\
    , .{});
    defer s.deinit();
    var state = std.heap.ArenaAllocator.init(gpa);
    defer state.deinit();
    const text: [100]u8 = @splat('a');
    var c: Ctx = .{ .arena = state.allocator(), .diag = null, .hints = null };
    _ = try c.decode(&s.get("S").?.node, .{ .variant = .{ .tag = "T", .args = &.{.{ .string = &text }} } }, &Path.root);
    // Two values and 101 characters; 4 more steps for the secrets, and the rule's.
    try std.testing.expectEqual(1024 + 2 * 101 + 65 * 101, c.allowed);
    try std.testing.expect(c.steps >= 2 + 4 + 101 and c.steps <= c.allowed - 1024);
}
