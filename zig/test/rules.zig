//! The official rules' test vectors (../extensions/*/rules/*.vectors.haus,
//! spec/packages.md §6, test-suite/README.md "Rule vectors") against this
//! binding's built-in rules (`haus.rules`), on by default: each `Accept`
//! decodes and encodes back to its `output` (or its `value`), and each
//! `Reject` is valid for the schema (the package taken shape-only) and
//! `rule-rejected`, naming the package's rule and a type of its package.
//! `looser` runs a `Reject` again with a codec for each type named that
//! accepts every value; `reshaped` runs an `Accept` again with a codec for
//! each type named whose host value is a wrapper of its own. Every vector
//! is also run through the check-only mode (`decoding.checkWith`). And the
//! official packages built in (`haus.official`) are byte for byte the
//! files of ../extensions. Run by `zig build test`.

const std = @import("std");
const haus = @import("haus");
const build_options = @import("build_options");
const Value = haus.Value;
const Decoded = haus.Decoded;
const Allocator = std.mem.Allocator;

fn field(val: Value, key: []const u8) ?[]const u8 {
    for (val.variant.args[0].record) |f| if (std.mem.eql(u8, f.key, key)) return f.value.string;
    return null;
}

fn listField(vec: Value, key: []const u8) ?[]const Value {
    for (vec.variant.args[0].record) |f| if (std.mem.eql(u8, f.key, key)) return f.value.array;
    return null;
}

/// A looser codec than any rule's: every value its type's schema
/// accepts, kept as a host value of its own (its canonical text).
const accept_all = haus.Codec([]const u8).init("(set per type)", struct {
    fn dec(arena: Allocator, d: Decoded, _: *haus.decoding.Reason) ![]const u8 {
        const v = try haus.decoding.toValue(arena, d, null);
        return haus.canonical(arena, v, .{});
    }
}.dec, struct {
    fn enc(arena: Allocator, text: []const u8, _: *haus.decoding.Reason) !Decoded {
        const v = (try haus.parse(arena, text, .{})).value;
        return .{ .any = v };
    }
}.enc);

/// A codec whose host value is another form than the default one: the
/// decoded value in a wrapper of the runner's, encoded back as it was.
const Wrapped = struct { inner: Decoded };
const reshape = haus.Codec(Wrapped).init("(set per type)", struct {
    fn dec(_: Allocator, d: Decoded, _: *haus.decoding.Reason) !Wrapped {
        return .{ .inner = d };
    }
}.dec, struct {
    fn enc(_: Allocator, w: Wrapped, _: *haus.decoding.Reason) !Decoded {
        return w.inner;
    }
}.enc);

/// Codecs of `template`'s functions, one for each type named in `names`.
fn codecsFor(arena: Allocator, module: []const u8, names: []const Value, template: *const haus.AnyCodec) !haus.Codecs {
    var list: std.ArrayList(*const haus.AnyCodec) = .empty;
    for (names) |n| {
        const c = try arena.create(haus.AnyCodec);
        c.* = template.*;
        c.id = try std.fmt.allocPrint(arena, "{s}#{s}", .{ module, n.string });
        try list.append(arena, c);
    }
    return haus.Codecs.init(arena, list.items);
}

const Rejection = struct { path: []const u8, type_id: []const u8 };

/// Whether decoding `text` (with `codecs`) is `rule-rejected` by the rule
/// `rule`, for a type of the package `module`; the place and type id.
fn rejected(arena: Allocator, def: *const haus.schema.Def, text: []const u8, codecs: ?*const haus.Codecs, d: *haus.Diagnostic, rule: []const u8, module: []const u8) !?Rejection {
    _ = haus.decoding.decodeText(arena, arena, def, text, .{ .codecs = codecs, .diagnostic = d }) catch {
        const type_id = d.typeId();
        const ok = d.code == .@"rule-rejected" and std.mem.eql(u8, d.ruleName(), rule) and
            type_id.len > module.len and std.mem.startsWith(u8, type_id, module) and type_id[module.len] == '#';
        if (!ok) return null;
        return .{ .path = try arena.dupe(u8, d.path()), .type_id = try arena.dupe(u8, type_id) };
    };
    return null;
}

/// The check-only mode: the issues' errors, which must be what decoding gave.
fn checkOnly(gpa: Allocator, arena: Allocator, def: *const haus.schema.Def, text: []const u8, codecs: ?*const haus.Codecs) ![]const haus.decoding.Issue {
    var errs: std.ArrayList(haus.decoding.Issue) = .empty;
    for (try haus.decoding.checkWith(gpa, arena, def, text, .{ .codecs = codecs })) |i| if (i.kind == .err) try errs.append(arena, i);
    return errs.items;
}

fn agrees(issues: []const haus.decoding.Issue, want: Rejection) bool {
    return issues.len == 1 and issues[0].code == .@"rule-rejected" and std.mem.eql(u8, issues[0].path, want.path) and std.mem.eql(u8, issues[0].type_id, want.type_id);
}

const Package = struct { file: *const haus.official.File, rule: []const u8 };

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.gpa;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var buf: [4096]u8 = undefined;
    var stdout_writer: std.Io.File.Writer = .initStreaming(.stdout(), io, &buf);
    const out = &stdout_writer.interface;
    var failures: usize = 0;
    const cwd = std.Io.Dir.cwd();

    const packages = [_]Package{
        .{ .file = &haus.official.money, .rule = "iso" },
        .{ .file = &haus.official.geo, .rule = "wgs84" },
        .{ .file = &haus.official.uuid, .rule = "rfc9562" },
    };
    for (packages) |p| {
        const dir = try std.fs.path.join(arena, &.{ build_options.extensions_dir, p.file.dir });
        // The built-in package is the files of ../extensions, byte for byte.
        const manifest = try cwd.readFileAlloc(io, try std.fs.path.join(arena, &.{ dir, "package.haus" }), arena, .unlimited);
        const schema_text = try cwd.readFileAlloc(io, try std.fs.path.join(arena, &.{ dir, "schema.haus" }), arena, .unlimited);
        if (!std.mem.eql(u8, manifest, p.file.manifest) or !std.mem.eql(u8, schema_text, p.file.schema)) {
            failures += 1;
            try out.print("FAIL {s}: the built-in files differ from extensions/{s}\n", .{ p.file.name, p.file.dir });
        }
        const m = (try haus.parse(arena, manifest, .{})).value;
        var version: []const u8 = "";
        for (m.record) |f| if (std.mem.eql(u8, f.key, "version")) {
            version = f.value.string;
        };
        const module = try std.fmt.allocPrint(arena, "{s}@{s}", .{ p.file.name, version[0..std.mem.indexOfScalar(u8, version, '.').?] });
        // The package's types with its rules (built in, by type id) …
        const s = try haus.schema.load(arena, p.file.schema, .{ .module = module });
        // … and shape-only, for the shape of a rejected value.
        const shape = try haus.schema.load(arena, p.file.schema, .{ .module = module });
        for (shape.defs) |d| d.rule = null;

        const vectors_path = try std.fmt.allocPrint(arena, "{s}/rules/{s}.vectors.haus", .{ dir, p.rule });
        const vectors = (try haus.parseAll(arena, try cwd.readFileAlloc(io, vectors_path, arena, .unlimited), .{})).value;
        var passed: usize = 0;
        for (vectors, 0..) |vec, i| {
            const kind = vec.variant.tag;
            const type_name = field(vec, "type").?;
            const def = s.get(type_name).?;
            const text = field(vec, "value").?;
            var d: haus.Diagnostic = .{};
            var why: []const u8 = "";
            const ok = blk: {
                if (std.mem.eql(u8, kind, "Accept")) {
                    const want = field(vec, "output") orelse text;
                    var runs: std.ArrayList(?haus.Codecs) = .empty;
                    try runs.append(arena, null);
                    if (listField(vec, "reshaped")) |names| try runs.append(arena, try codecsFor(arena, module, names, reshape.erased()));
                    for (runs.items) |*cs| {
                        const codecs: ?*const haus.Codecs = if (cs.*) |*c| c else null;
                        const decoded = haus.decoding.decodeText(arena, arena, def, text, .{ .codecs = codecs, .diagnostic = &d }) catch {
                            why = "rejected";
                            break :blk false;
                        };
                        const val = haus.decoding.encode(arena, def, decoded, .{ .codecs = codecs, .diagnostic = &d }) catch {
                            why = "not encoded";
                            break :blk false;
                        };
                        const written = try haus.stringify(arena, val, .{ .layout = .compact });
                        if (!std.mem.eql(u8, std.mem.trimEnd(u8, written, "\n"), want)) {
                            why = try std.fmt.allocPrint(arena, "written {s}", .{written});
                            break :blk false;
                        }
                        if ((try checkOnly(gpa, arena, def, text, codecs)).len != 0) {
                            why = "the check-only mode rejects it";
                            break :blk false;
                        }
                    }
                    break :blk true;
                }
                // Valid for the shape, rejected by the rule.
                _ = haus.decoding.decodeText(arena, arena, shape.get(type_name).?, text, .{ .diagnostic = &d }) catch {
                    why = "not valid for the shape";
                    break :blk false;
                };
                const first = try rejected(arena, def, text, null, &d, p.rule, module) orelse {
                    why = "not rule-rejected";
                    break :blk false;
                };
                if (!agrees(try checkOnly(gpa, arena, def, text, null), first)) {
                    why = "the check-only mode disagrees";
                    break :blk false;
                }
                // `looser: ["T", …]`: again with, for each T, a codec that
                // accepts every value of T's schema: the same error.
                const looser = listField(vec, "looser") orelse break :blk true;
                var with_looser = try codecsFor(arena, module, looser, accept_all.erased());
                const again = try rejected(arena, def, text, &with_looser, &d, p.rule, module) orelse {
                    why = "not rule-rejected with looser codecs";
                    break :blk false;
                };
                if (!std.mem.eql(u8, again.path, first.path) or !std.mem.eql(u8, again.type_id, first.type_id)) {
                    why = "another error with looser codecs";
                    break :blk false;
                }
                if (!agrees(try checkOnly(gpa, arena, def, text, &with_looser), first)) {
                    why = "the check-only mode disagrees with looser codecs";
                    break :blk false;
                }
                break :blk true;
            };
            if (ok) passed += 1 else {
                failures += 1;
                try out.print("FAIL {s} #{d}: {s} {s}: {s} ({s}: {s})\n", .{ vectors_path, i, kind, text, why, d.code.name(), d.message() });
            }
        }
        try out.print("{s}/rules/{s}.vectors.haus: {d} passed, {d} failed\n", .{ p.file.dir, p.rule, passed, vectors.len - passed });
    }
    try out.flush();
    if (failures > 0) std.process.exit(1);
}
