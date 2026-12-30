//! Schema files (spec §14, grammar.ebnf "Schema files"), the prelude and the
//! standard modules std/time and std/uuid (spec §13): the types of a loaded
//! schema, the reader of a schema file, and loading one. compile.zig checks
//! what is read and makes the compiled schema of it.
//!
//! A schema file has the comments, whitespace and quoted strings of data
//! files, so its lexical mistakes have the data codes; it is read with the
//! data parser's lexer (parser.zig) and, for an attribute's arguments, its
//! value parser.

const std = @import("std");
const Allocator = std.mem.Allocator;
const v = @import("value.zig");
const Value = v.Value;
const errors = @import("errors.zig");
const Code = errors.Code;
const Diagnostic = errors.Diagnostic;
const Error = errors.Error;
const Parser = @import("parser.zig").Parser;
const rulelang = @import("rulelang.zig");
const official = @import("official.zig");
const compile = @import("compile.zig");
const Steps = @import("steps.zig").Steps;
const names_mod = @import("names.zig");
pub const Name = names_mod.Name;
const Names = names_mod.Names;

/// Type expressions nest at most this deep (spec §14): each parenthesized
/// type, record and variant is a level.
pub const max_type_depth = 128;

/// `Secret`s directly around each other, through names too, nest at most
/// this deep (spec §14).
pub const max_secrets = 4;

/// The prelude's types (spec §13, prelude.schema.haus).
pub const Builtin = enum(u8) {
    String,
    Bytes,
    Int,
    Int8,
    Int16,
    Int32,
    Int64,
    UInt8,
    UInt16,
    UInt32,
    UInt64,
    Float32,
    Float64,
    Decimal,
    Any,
    Bool,
    Array,
    Map,
    Secret,
    Stream,
    Maybe,
    Result,

    pub fn arity(b: Builtin) usize {
        return switch (b) {
            .Array, .Map, .Secret, .Stream, .Maybe => 1,
            .Result => 2,
            else => 0,
        };
    }
};

/// The types of std/time (spec §13.2, spec/std/time.schema.haus). They are
/// built in (spec §15): a value is the type's own tag around one string,
/// any other value is `type-mismatch`, and a string the type's rule
/// rejects is `invalid-time` at the string.
pub const TimeKind = enum {
    Date,
    Time,
    DateTime,
    Instant,
    ZonedDateTime,
    Duration,
    YearMonth,
    TimeZone,

    pub fn fromName(name: []const u8) ?TimeKind {
        return std.meta.stringToEnum(TimeKind, name);
    }

    pub fn typeName(k: TimeKind) []const u8 {
        return @tagName(k);
    }
};

/// A std/time type a schema imports: its kind, and its definition in the
/// module's schema (`official.std_time`), which has its rule.
pub const TimeType = struct {
    kind: TimeKind,
    def: *const Def,

    pub fn rule(t: *const TimeType) *const rulelang.TypeRule {
        return t.def.lang_rule.?;
    }
};

/// `@org/name`, in lowercase (spec §13.3).
pub fn isPackageName(name: []const u8) bool {
    return Reader.validPackageName(name);
}

/// A name of an import's path (grammar.ebnf, `path_name`):
/// `[A-Za-z0-9_-]` then `[A-Za-z0-9_.-]*`, no `.` at the end, so no
/// `.` or `..` name and no empty one.
pub fn isPathName(name: []const u8) bool {
    if (name.len == 0) return false;
    const c = name[0];
    if (!(std.ascii.isAlphanumeric(c) or c == '_' or c == '-')) return false;
    for (name) |x| if (!(std.ascii.isAlphanumeric(x) or x == '_' or x == '-' or x == '.')) return false;
    return name[name.len - 1] != '.';
}

/// Whether `name` is a prelude type (spec §14: schemas can't redefine one).
pub fn isPreludeName(name: []const u8) bool {
    return std.meta.stringToEnum(Builtin, name) != null;
}

// ── the compiled schema (spec §14) ───────────────────────────

/// A type of the compiled schema: a node of a graph. A definition has one
/// node, which every use of its name refers to; a generic definition has
/// one for each instance.
pub const Type = struct {
    kind: Kind,
    /// Its number among the nodes of the schema; 0 for the prelude's.
    index: u32 = 0,

    pub const Kind = union(enum) {
        builtin: Applied,
        time: *const TimeType,
        record: *const Record,
        variant: *const Variant,
        /// A definition without parameters.
        named: *const Def,
        /// Another type under this node's number, while a schema is
        /// compiled only: an instance of `type Id a = a`.
        link: *const Type,
    };

    pub const Applied = struct {
        type: Builtin,
        /// The argument of `Array`, `Map`, `Secret` and `Stream`.
        arg: *const Type = &any_type,
    };

    /// The type its names stand for: a definition whose whole type is
    /// another name, however many are chained, is that type (codecs and
    /// rules aside).
    pub fn structure(t: *const Type) *const Type {
        return if (t.kind == .named) t.kind.named.end.body else t;
    }

    /// Whether it is a `Secret`, through names.
    pub fn isSecret(t: *const Type) bool {
        const s = t.structure();
        return s.kind == .builtin and s.kind.builtin.type == .Secret;
    }

    /// Which part of a value: an array's item, the entry `key` of a record
    /// or map, or the `index`-th argument of the variant `tag`.
    pub const Part = union(enum) {
        item,
        key: []const u8,
        argument: struct { tag: []const u8, index: usize },
    };

    /// The type of a part of a value of this type; null where it has none.
    pub fn ofPart(t: *const Type, part: Part) ?*const Type {
        switch (t.structure().kind) {
            .builtin => |b| if (b.type == .Array and part == .item or b.type == .Map and part == .key) return b.arg,
            .record => |r| if (part == .key) if (r.shape.find(part.key, 0)) |i| return r.types[i],
            .variant => |x| if (part == .argument) if (x.shape.find(part.argument.tag)) |i| {
                const args = x.payloads[i].args;
                if (part.argument.index < args.len) return args[part.argument.index];
            },
            else => {},
        }
        return null;
    }
};

/// The prelude's types without parameters, by `Builtin`.
pub const scalars: [@backingInt(Builtin.Bool) + 1]Type = blk: {
    var out: [@backingInt(Builtin.Bool) + 1]Type = undefined;
    for (&out, 0..) |*t, i| t.* = .{ .kind = .{ .builtin = .{ .type = @fromBackingInt(@as(u8, i)) } } };
    break :blk out;
};
const any_type: Type = .{ .kind = .{ .builtin = .{ .type = .Any, .arg = undefined } } };

pub const Deprecation = struct {
    message: ?[]const u8 = null,
};

/// A field of a record type.
pub const Field = struct {
    name: *const Name,
    /// Where it is written; for a field copied by a spread, the spread.
    at: u32,
    optional: bool,
    copied: bool,
    deprecated: ?*const Deprecation,

    pub fn key(f: *const Field) []const u8 {
        return f.name.text;
    }
};

/// What the instances of a record type have in common: its fields, those
/// copied by its spreads included.
pub const RecordShape = struct {
    closed: bool,
    fields: []const Field = &.{},
    /// The fields' numbers, sorted by name (`names.order`).
    by_name: []const u32 = &.{},
    required: u32 = 0,
    /// Whether it has a field `_tag` or `_args` (spec §16.3).
    json_names: bool = false,

    /// The number of the field `name`. `guess` is looked at first: data
    /// usually has its fields in the order of the type.
    pub fn find(s: *const RecordShape, name: []const u8, guess: usize) ?u32 {
        if (guess < s.fields.len and std.mem.eql(u8, s.fields[guess].name.text, name)) return @intCast(guess);
        return search(s, name);
    }

    fn textAt(s: *const RecordShape, i: u32) []const u8 {
        return s.fields[i].name.text;
    }
};

pub const Record = struct {
    shape: *const RecordShape,
    /// The type of each field.
    types: []const *const Type,
};

/// How a case takes its payload (spec §15, "Variants").
pub const Form = enum { none, record, positional };

pub const Case = struct {
    name: *const Name,
    at: u32,
    form: Form,
    copied: bool,
    deprecated: ?*const Deprecation,
    /// Its payload as written.
    args: []const *const Expr = &.{},

    pub fn tag(c: *const Case) []const u8 {
        return c.name.text;
    }
};

pub const VariantShape = struct {
    closed: bool,
    cases: []const Case = &.{},
    by_name: []const u32 = &.{},
    prelude: enum { none, Bool, Maybe, Result } = .none,
    /// Closed, and no tag takes a payload: a string in JSON (spec §16.3).
    is_enum: bool = false,

    pub fn find(s: *const VariantShape, name: []const u8) ?u32 {
        return search(s, name);
    }

    fn textAt(s: *const VariantShape, i: u32) []const u8 {
        return s.cases[i].name.text;
    }
};

/// The arguments of a case, shared by the variants that copy it.
pub const Payload = struct {
    args: []const *const Type = &.{},
    index: u32 = 0,
};

pub const Variant = struct {
    shape: *const VariantShape,
    /// The payload of each case.
    payloads: []const *const Payload,
    /// For a `Maybe`: `None` is `null` in JSON (spec §16.3).
    uses_null: bool = false,
    /// A `Secret` stands in it at some depth: what is found in its place
    /// isn't shown (spec §15, "Secrets").
    holds_secret: bool = false,
};

/// A member by its name: a binary search, which compares a name with at
/// most log₂ n others, of its own length only.
fn search(shape: anytype, name: []const u8) ?u32 {
    var lo: usize = 0;
    var hi: usize = shape.by_name.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        const i = shape.by_name[mid];
        switch (names_mod.order(name, shape.textAt(i))) {
            .eq => return i,
            .lt => hi = mid,
            .gt => lo = mid + 1,
        }
    }
    return null;
}

fn preludeShape(comptime which: @FieldType(VariantShape, "prelude"), comptime cases: []const struct { []const u8, Form }) VariantShape {
    const S = struct {
        const name_list = blk: {
            var out: [cases.len]Name = undefined;
            for (cases, &out) |c, *n| n.* = .{ .text = c[0] };
            break :blk out;
        };
        const list = blk: {
            var out: [cases.len]Case = undefined;
            for (cases, &out, 0..) |c, *o, i| o.* = .{ .name = &name_list[i], .at = 0, .form = c[1], .copied = false, .deprecated = null };
            break :blk out;
        };
        const sorted = blk: {
            var out: [cases.len]u32 = undefined;
            for (&out, 0..) |*o, i| o.* = i;
            if (names_mod.order(cases[1][0], cases[0][0]) == .lt) std.mem.reverse(u32, &out);
            break :blk out;
        };
    };
    return .{ .closed = true, .cases = &S.list, .by_name = &S.sorted, .prelude = which };
}

pub const bool_shape: VariantShape = preludeShape(.Bool, &.{ .{ "False", .none }, .{ "True", .none } });
pub const maybe_shape: VariantShape = preludeShape(.Maybe, &.{ .{ "None", .none }, .{ "Some", .positional } });
pub const result_shape: VariantShape = preludeShape(.Result, &.{ .{ "Err", .positional }, .{ "Ok", .positional } });
pub const no_payload: Payload = .{};
pub const bool_variant: Variant = .{ .shape = &bool_shape, .payloads = &.{ &no_payload, &no_payload } };

// ── a schema as it is written ────────────────────────────────

/// What a type name refers to.
pub const Ref = union(enum) {
    unresolved,
    builtin: Builtin,
    def: *Def,
    time: *const TimeType,
};

/// A type expression: what a definition's body, a field's type or a case's
/// argument is written as.
pub const Expr = struct {
    /// Byte offset in the schema file.
    at: u32,
    kind: Kind,

    pub const Kind = union(enum) {
        /// A type name, applied to its arguments (`Array Int`, `Pair a`).
        name: NameExpr,
        /// A parameter of the definition: its index once resolved.
        param: Param,
        paren: *Expr,
        record: *RecordExpr,
        variant: *VariantExpr,
    };

    /// The expression without the parentheses around it.
    pub fn strip(e: *const Expr) *const Expr {
        var x = e;
        while (x.kind == .paren) x = x.kind.paren;
        return x;
    }
};

pub const NameExpr = struct {
    name: *Name,
    args: []const *Expr,
    ref: Ref = .unresolved,
};

pub const Param = struct {
    name: *Name,
    at: u32 = 0,
    index: u32 = 0,
};

pub const Member = union(enum) {
    field: FieldDecl,
    spread: Spread,
};

pub const FieldDecl = struct {
    name: *Name,
    at: u32,
    optional: bool,
    type: *Expr,
    deprecated: ?Deprecation,
};

pub const Spread = struct {
    name: *Name,
    at: u32,
    ref: Ref = .unresolved,
};

/// Where a record or variant is written.
pub const Place = struct {
    /// Its number, for instances whose argument it is; the parameters that
    /// occur in it.
    id: u32 = 0,
    params: []const u32 = &.{},
    /// Its place in the order in which spreads are copied.
    order: u32 = 0,
    spreads: bool = false,
};

pub const RecordExpr = struct {
    closed: bool,
    members: []Member,
    /// How many of them bring a member or more: these stand first, and the
    /// spreads of types without members after them.
    filled: usize = 0,
    place: Place = .{},
    shape: RecordShape,
};

pub const Alt = union(enum) {
    case: CaseDecl,
    spread: Spread,
};

pub const CaseDecl = struct {
    name: *Name,
    at: u32,
    args: []const *Expr,
    deprecated: ?Deprecation,
};

pub const VariantExpr = struct {
    closed: bool,
    alts: []Alt,
    /// As for a record.
    filled: usize = 0,
    place: Place = .{},
    shape: VariantShape,
};

pub const Def = struct {
    name: *Name,
    at: u32,
    params: []const Param,
    /// Its type as written.
    expr: *Expr,
    /// The type nodes and members of the definition, those its spreads
    /// copy included (spec §14, "The load cost").
    entries: u64,
    /// The entries of its instances paid for.
    instances: u64 = 0,
    deprecated: ?Deprecation,
    /// The schema whose file defines it.
    schema: *Schema = undefined,
    /// The body is `Stream a` (spec §14: only the whole type of a definition).
    stream: bool = false,
    /// The type's id (spec §13.3, "Identity"): `@haus-fmt/money@1#Money`
    /// for a package's type, and the schema's `module` and the name
    /// otherwise (`./schema#Order`). Codecs (§13.4) are selected by it.
    id: []const u8 = "",
    uuid: bool = false,
    /// Its type's number, for the instances it is an argument of.
    number: u32 = 0,
    /// Where its outermost names lead.
    head: compile.Head = .{},
    /// For a definition without parameters: the node its name refers to,
    /// and its type, compiled.
    node: Type = undefined,
    body: *const Type = undefined,
    /// The next definition, when its whole type is a name: a codec set for
    /// that one applies too (§13.4). `end` is the last of them, or the
    /// definition itself.
    names: ?*const Def = null,
    /// In the batch runner: it names a type the file doesn't define,
    /// itself or through others (test-suite/rules/formats.md, Appendix A).
    unknown: bool = false,
    end: *const Def = undefined,
    /// The rule written after the type's definition (spec/rules.md), as
    /// read, and once the schema is loaded, checked and compiled: checked
    /// on every value of the type decoded, encoded or checked (§9).
    lang_syntax: ?*const rulelang.syntax.Rule = null,
    lang_rule: ?*const rulelang.TypeRule = null,
    /// What the rule costs (spec/rules.md §7).
    rule_cost: ?*const rulelang.check.RuleCost = null,

    /// Whether this definition belongs to a standard module (`std/…`).
    pub fn isStd(d: *const Def) bool {
        return std.mem.startsWith(u8, d.id, "std/");
    }

    /// Whether this definition is `std/uuid`'s `Uuid` (`std/uuid#Uuid`).
    pub fn isStdUuid(d: *const Def) bool {
        return d.uuid;
    }
};

pub const Warning = struct {
    code: Code,
    line: u64,
    column: u64,
    offset: u32,
};

/// The warnings about one file: the first `max` in source order are kept,
/// the rest only counted (spec §14).
pub const Warnings = struct {
    list: std.ArrayList(Item) = .empty,
    count: u64 = 0,

    pub const max = 200;
    const Item = struct { offset: u32, code: Code };

    fn less(_: void, a: Item, b: Item) bool {
        return a.offset < b.offset;
    }

    pub fn add(w: *Warnings, gpa: Allocator, code: Code, offset: u32) Allocator.Error!void {
        w.count += 1;
        try w.list.append(gpa, .{ .offset = offset, .code = code });
        if (w.list.items.len == 2 * max) w.cut();
    }

    fn cut(w: *Warnings) void {
        std.mem.sort(Item, w.list.items, {}, less);
        w.list.shrinkRetainingCapacity(@min(w.list.items.len, max));
    }

    /// The first `room` warnings, with their places, found in one pass
    /// over the text.
    fn finish(w: *Warnings, arena: Allocator, p: *const Parser, room: usize) Allocator.Error![]const Warning {
        w.cut();
        const kept = w.list.items[0..@min(w.list.items.len, room)];
        const out = try arena.alloc(Warning, kept.len);
        var at: Parser.Place = .{};
        for (kept, out) |item, *o| {
            p.advance(&at, item.offset);
            o.* = .{ .code = item.code, .line = at.line, .column = at.column, .offset = item.offset };
        }
        return out;
    }
};

/// A schema file, read and checked. Its types are found with `get`. It
/// doesn't change once loaded, and may be used from several threads at once
/// (spec §9 item 12).
pub const Schema = struct {
    build: *Build,
    /// Whether `deinit` frees everything: a schema loaded by `load`. The
    /// schemas of a build (`packages.build`) are freed with it.
    owner: bool = false,
    text: []const u8,
    defs: []const *Def,
    /// Every name in scope: the file's definitions, its imports, the prelude.
    scope: std.AutoHashMapUnmanaged(*const Name, Ref) = .empty,
    /// The first 200 warnings of the schema, all its files together, are
    /// kept; `warnings_left_out` is how many more this file has.
    warnings: []const Warning = &.{},
    warnings_left_out: u64 = 0,
    /// The names the file imports.
    imported: std.AutoHashMapUnmanaged(*const Name, void) = .empty,
    /// What its types' ids start with (`LoadOptions.module`).
    module: []const u8 = "./schema",
    /// The rule language's definitions of the file that its rules use when
    /// checking values (spec/rules.md), if it has rules.
    lang: ?*const rulelang.FileRules = null,
    /// With `LoadOptions.rule_runner`: the error of core §14 the file has
    /// (an unknown type), which the runner's batch format reports when
    /// decoding instead of when loading (test-suite/rules/formats.md, Appendix A).
    deferred: ?Code = null,
    /// What the named patterns cost, each as a use of its own.
    pattern_uses: std.ArrayList(struct { name: *const Name, cost: rulelang.check.UseCost }) = .empty,
    rule_runner: bool = false,
    /// What was read of the file, until the schema is loaded.
    reader: *Reader,

    pub fn deinit(s: *Schema) void {
        std.debug.assert(s.owner);
        s.build.destroy();
    }

    /// A definition of the file by name: not a prelude type, and not an
    /// imported one (a file can't re-export what it imports, §13.3).
    pub fn get(s: *const Schema, name: []const u8) ?*Def {
        const n = s.build.names.find(name) orelse return null;
        if (s.imported.contains(n)) return null;
        return switch (s.scope.get(n) orelse return null) {
            .def => |d| d,
            else => null,
        };
    }

    /// What a name in the file refers to, an imported or prelude type
    /// included.
    pub fn lookup(s: *const Schema, name: []const u8) ?Ref {
        return s.scope.get(s.build.names.find(name) orelse return null);
    }

    pub fn fail(s: *Schema, code: Code, at: usize, comptime fmt: []const u8, args: anytype) Error {
        return s.reader.p.fail(code, at, fmt, args);
    }
};

/// The files of one schema, loaded together: they share their memory, their
/// names, the instances of their generic types and one load cost.
///
/// `read` each file, set the `target` of its imports, and `load` them all.
pub const Build = struct {
    gpa: Allocator,
    arena_state: std.heap.ArenaAllocator,
    names: Names,
    cost: Cost = .{},
    dearest: Dearest = .{},
    steps: Steps = .{},
    compiler: ?compile.Compiler = null,
    /// The standard modules imported (`official.std_modules`, in that order).
    std_loaded: [official.std_modules.len]?*Schema = @splat(null),
    /// The files read, for freeing what reading them needed.
    readers: std.ArrayList(*Reader) = .empty,
    /// The file being loaded, for a message about its package.
    current: ?*Schema = null,

    pub fn create(gpa: Allocator) Allocator.Error!*Build {
        const b = try gpa.create(Build);
        errdefer gpa.destroy(b);
        b.* = .{ .gpa = gpa, .arena_state = .init(gpa), .names = undefined };
        errdefer b.arena_state.deinit();
        b.names = try .init(b.arena());
        b.compiler = try .init(gpa, &b.names);
        return b;
    }

    pub fn arena(b: *Build) Allocator {
        return b.arena_state.allocator();
    }

    pub fn destroy(b: *Build) void {
        b.freeReaders();
        if (b.compiler) |*c| c.deinit();
        b.arena_state.deinit();
        b.gpa.destroy(b);
    }

    /// What reading and compiling needed.
    fn freeReaders(b: *Build) void {
        for (b.readers.items) |r| {
            r.p.deinit();
            r.warnings.list.deinit(b.gpa);
        }
        b.readers.deinit(b.gpa);
        b.readers = .empty;
    }

    /// Reads a file: its syntax, with nothing checked that goes beyond it.
    pub fn read(b: *Build, text: []const u8, options: LoadOptions) Error!*Schema {
        // So places in a schema, and the numbers of its parts, fit 32 bits.
        if (text.len > max_text) return noPlace(options.diagnostic, .@"file-too-large", "a schema of more than 1 MiB");
        if (!std.unicode.utf8ValidateSlice(text)) return noPlace(options.diagnostic, .@"invalid-utf8", "invalid UTF-8");
        const a = b.arena();
        const s = try a.create(Schema);
        const r = try a.create(Reader);
        const copy = try a.dupe(u8, text);
        r.* = .{ .p = .init(a, b.gpa, copy, .{}, options.diagnostic), .arena = a, .gpa = b.gpa, .names = &b.names };
        s.* = .{ .build = b, .text = copy, .defs = &.{}, .module = try a.dupe(u8, options.module), .rule_runner = options.rule_runner, .reader = r };
        b.readers.append(b.gpa, r) catch |e| {
            r.p.deinit();
            return e;
        };
        try r.file();
        // The last syntax errors: names of the rule language (spec/rules.md §3.1).
        try rulelang.check.checkNames(&b.names, &r.p, r.items.items);
        s.defs = r.defs.items;
        for (r.imports.items) |imp| if (imp.module == .std and !options.rule_runner) try b.readStd(imp.module.std);
        return s;
    }

    /// The module `std/<name>`, whose text this binding ships: it loads.
    fn readStd(b: *Build, name: []const u8) Error!void {
        for (official.std_modules, &b.std_loaded) |m, *slot| {
            if (!std.mem.eql(u8, m.name, name) or slot.* != null) continue;
            var id_buf: [16]u8 = undefined;
            const id = std.fmt.bufPrint(&id_buf, "std/{s}", .{m.name}) catch unreachable;
            slot.* = b.read(m.schema, .{ .module = id }) catch |e| return shipped(e);
        }
    }

    /// Checks and compiles the files read, each after those it imports.
    pub fn load(b: *Build, files: []const *Schema) Error!void {
        try b.names.rankAll();
        for (b.readers.items) |r| b.steps.allow(r.p.text.len);
        // The standard modules, which cost nothing (spec §14).
        for (b.std_loaded) |m| if (m) |s| b.loadFile(s) catch |e| return shipped(e);
        b.cost = .{};
        b.dearest = .{};
        for (files) |s| {
            b.current = s;
            try b.loadFile(s);
        }
        // What needs every file: a rule's steps on what nested binders
        // reach (spec/rules.md §8.1), the types without a value.
        for (files) |s| {
            b.current = s;
            try rulelang.check.nestedSteps(b, s);
        }
        try b.compiler.?.uninhabited(b);
        try b.compiler.?.secrets(b);
        var room: usize = Warnings.max;
        for (files) |s| {
            const w = &s.reader.warnings;
            s.warnings = try w.finish(b.arena(), &s.reader.p, room);
            s.warnings_left_out = w.count - s.warnings.len;
            room -= s.warnings.len;
        }
        b.freeReaders();
        b.compiler.?.deinit();
        b.compiler = null;
    }

    fn loadFile(b: *Build, s: *Schema) Error!void {
        try compile.file(b, s);
        const r = s.reader;
        const has_rules = for (r.items.items) |item| {
            switch (item) {
                .type => |d| if (d.lang_syntax != null) break true,
                else => break true,
            }
        } else s.rule_runner;
        if (has_rules) s.lang = try rulelang.check.load(b, s, r.items.items);
    }

    /// Counts `entries` and the pairs of positions of a pattern in the load
    /// cost, before the work they stand for; false when it is now above
    /// the budget.
    pub fn charge(b: *Build, entries: u64, pairs: u64) bool {
        const before = b.cost.total();
        b.cost.entries +|= entries;
        b.cost.pairs +|= pairs;
        b.steps.allow(b.cost.total() - before);
        return b.cost.total() <= Cost.max;
    }

    /// What is counted from here on is for the definition `def`.
    pub fn enter(b: *Build, def: Dearest.Part) void {
        b.dearest.enter(def, b.cost.total());
    }

    /// `schema-too-large`, at `at` in the file `s`: what was counted last
    /// is above the budget.
    pub fn tooLarge(b: *const Build, s: *Schema, at: usize) Error {
        return s.fail(.@"schema-too-large", at, "the schema costs too much to load: {f} with {f}, at most {f} (spec §14){f}", .{
            thousands(b.cost.total()), errors.cutKey(b.dearest.current.?.name.text), thousands(Cost.max), b.dearest,
        });
    }

    /// Counts `n` steps of loading what is at `at` in the file `s`, before
    /// they are taken (steps.zig).
    pub fn step(b: *Build, s: *Schema, at: usize, n: usize) Error!void {
        b.steps.take(n) catch return tooManySteps(s, at);
    }
};

pub fn tooManySteps(s: *Schema, at: usize) Error {
    return s.fail(.@"step-budget", at, "loading takes more steps than any schema needs (spec §14): a mistake in this binding, please report it", .{});
}

fn noPlace(diagnostic: ?*Diagnostic, code: Code, comptime text: []const u8) Error {
    if (diagnostic) |d| {
        d.set(code, text, .{});
        d.line = 0;
        d.column = 0;
        d.offset = 0;
    }
    return error.Haus;
}

fn shipped(e: Error) Allocator.Error {
    return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.Haus => unreachable,
    };
}

/// The load cost of a schema (spec §14, "The load cost"), all its files
/// together.
pub const Cost = struct {
    entries: u64 = 0,
    /// `P × (P + R)` of every use of a pattern.
    pairs: u64 = 0,

    pub const max: u64 = 1 << 24;
    pub const weight = 32;

    pub fn total(c: Cost) u64 {
        return c.entries *| weight +| c.pairs;
    }
};

/// The definitions that cost the most before the current one, for the
/// message when it is too much.
pub const Dearest = struct {
    /// The dearest first: one more than are named, as the current one can be
    /// among them.
    parts: [named + 1]?Part = @splat(null),
    /// The definition being paid for, with what it had cost before.
    current: ?Part = null,
    /// The load cost when it was entered.
    since: u64 = 0,

    /// How many definitions the message names.
    const named = 3;

    /// A definition, and what it has cost: a type with its instances and its
    /// rule, a named pattern or a character set.
    pub const Part = struct {
        def: *const anyopaque,
        name: *const Name,
        cost: u64 = 0,
    };

    fn enter(d: *Dearest, def: Part, total: u64) void {
        if (d.current) |c| {
            var part = c;
            part.cost +|= total - d.since;
            d.keep(part);
        }
        d.current = def;
        d.since = total;
    }

    /// Puts a definition among the dearest, if it is one, after those that
    /// cost as much.
    fn keep(d: *Dearest, part: Part) void {
        var i: usize = 0;
        while (i < named) : (i += 1) if ((d.parts[i] orelse break).def == part.def) break;
        if (d.parts[i]) |last| if (last.def != part.def and last.cost >= part.cost) return;
        while (i > 0 and d.parts[i - 1].?.cost < part.cost) : (i -= 1) d.parts[i] = d.parts[i - 1];
        d.parts[i] = part;
    }

    pub fn format(d: Dearest, w: *std.Io.Writer) std.Io.Writer.Error!void {
        const current = d.current.?;
        var n: usize = 0;
        for (d.parts) |p| {
            const part = p orelse break;
            if (part.def == current.def) continue;
            if (n == named) break;
            try w.print("{s}{f} ({f})", .{ if (n == 0) ". The dearest so far: " else ", ", errors.cutKey(part.name.text), thousands(part.cost) });
            n += 1;
        }
    }
};

/// A number with `,` between its thousands (`{f}`).
fn thousands(n: u64) Thousands {
    return .{ .n = n };
}

const Thousands = struct {
    n: u64,

    pub fn format(t: Thousands, w: *std.Io.Writer) std.Io.Writer.Error!void {
        var buf: [20]u8 = undefined;
        const digits = std.fmt.bufPrint(&buf, "{d}", .{t.n}) catch unreachable;
        for (digits, 0..) |c, i| {
            if (i > 0 and (digits.len - i) % 3 == 0) try w.writeByte(',');
            try w.writeByte(c);
        }
    }
};

pub const Module = union(enum) {
    std: []const u8,
    package: struct { name: []const u8, major: ?[]const u8, text: []const u8 },
    file: []const u8,

    /// As it is written.
    pub fn written(m: Module) []const u8 {
        return switch (m) {
            .std, .file => |t| t,
            .package => |p| p.text,
        };
    }
};

pub const LoadOptions = struct {
    diagnostic: ?*Diagnostic = null,
    /// What the ids of the file's types start with (spec §13.3,
    /// "Identity"): `@org/name@N` for a package's `schema.haus` (set by
    /// `packages.build`), and for a file outside a package `./` and its
    /// path from the build's root without `.schema.haus`, the same in every
    /// binding (§13.3, `packages.identity.file-prefix`): `./order` for
    /// `order.schema.haus` at the root, `./billing/order` for
    /// `billing/order.schema.haus`. A schema loaded from text, with no file
    /// name, is `./schema` (`packages.identity.text-schema`). A file's id
    /// must not have the form of a package's, a standard module's or the
    /// prelude's (§13.3): give `@org/name@N` only for a package's own
    /// `schema.haus`.
    module: []const u8 = "./schema",
    /// The batch runner of test-suite/rules/formats.md, Appendix A (a testing interface):
    /// imports are read for their syntax only and their names stand for
    /// any value, a type defined twice is `rule-invalid`, and `closed < >`
    /// is no error of its own.
    rule_runner: bool = false,
};

/// The id of a type of the module `module` (spec §13.3, "Identity").
pub fn typeId(arena: Allocator, module: []const u8, name: []const u8) Allocator.Error![]const u8 {
    return std.fmt.allocPrint(arena, "{s}#{s}", .{ module, name });
}

/// The ids of the prelude's built-in types, which take no arguments
/// (`prelude#Decimal`).
pub fn builtinId(b: Builtin) []const u8 {
    return switch (b) {
        inline else => |x| "prelude#" ++ @tagName(x),
    };
}

/// The ids of std/time's types (`std/time#Instant`).
pub fn timeId(k: TimeKind) []const u8 {
    return switch (k) {
        inline else => |x| "std/time#" ++ @tagName(x),
    };
}

pub const Import = struct {
    module: Module,
    at: u32,
    module_at: u32,
    names: []const struct { name: *Name, at: u32 },
    /// The file or package it names, found by `packages.build`.
    target: ?*const Schema = null,
};

// ── reading ──────────────────────────────────────────────────

pub const Reader = struct {
    p: Parser,
    arena: Allocator,
    gpa: Allocator,
    names: *Names,
    level: u32 = 0,
    defs: std.ArrayList(*Def) = .empty,
    imports: std.ArrayList(Import) = .empty,
    warnings: Warnings = .{},
    /// The type nodes and the members read so far, spreads not counted.
    entries: u64 = 0,
    /// The definitions of the rule language and the types, in source order.
    items: std.ArrayList(rulelang.Item) = .empty,

    fn lang(r: *Reader) rulelang.syntax.Reader {
        return .{ .p = &r.p, .arena = r.arena, .gpa = r.gpa, .names = r.names };
    }

    fn fail(r: *Reader, code: Code, at: usize, comptime fmt: []const u8, args: anytype) Error {
        return r.p.fail(code, at, fmt, args);
    }

    /// The word (identifier characters) at `at`.
    fn wordAt(r: *const Reader, at: usize) []const u8 {
        var i = at;
        while (i < r.p.end and v.isIdentChar(r.p.text[i])) i += 1;
        return r.p.text[at..i];
    }

    /// What is at `at`, for a message: a word, a character or the end.
    fn found(r: *const Reader, at: usize, buf: *[errors.quote_size]u8) []const u8 {
        const w = r.wordAt(at);
        if (w.len > 0) return errors.quoteText(buf, w);
        return r.p.found(at, buf);
    }

    fn syntax(r: *Reader, comptime what: []const u8) Error {
        var buf: [errors.quote_size]u8 = undefined;
        return r.fail(.@"schema-syntax", r.p.pos, "expected " ++ what ++ ", found {s}", .{r.found(r.p.pos, &buf)});
    }

    fn ws(r: *Reader) Error!void {
        try r.p.skipWs();
    }

    fn eof(r: *const Reader) bool {
        return r.p.pos >= r.p.end;
    }

    fn peek(r: *const Reader) u8 {
        return r.p.text[r.p.pos];
    }

    fn here(r: *const Reader) u32 {
        return @intCast(r.p.pos);
    }

    fn newExpr(r: *Reader, offset: u32, kind: Expr.Kind) Error!*Expr {
        const e = try r.arena.create(Expr);
        e.* = .{ .at = offset, .kind = kind };
        if (kind != .paren) r.entries += 1;
        return e;
    }

    // ── file ─────────────────────────────────────────────────

    fn file(r: *Reader) Error!void {
        try r.p.fileStart();
        try r.ws();
        while (!r.eof()) {
            const w = r.wordAt(r.p.pos);
            if (r.peek() == '@') {
                const attrs = try r.attributes();
                if (!std.mem.eql(u8, r.wordAt(r.p.pos), "type")) {
                    return r.syntax("a type definition after the attribute (attributes go before a type, a field or a tag)");
                }
                try r.typedef(attrs);
            } else if (std.mem.eql(u8, w, "type")) {
                try r.typedef(null);
            } else if (std.mem.eql(u8, w, "import")) {
                if (r.items.items.len > 0) return r.fail(.@"schema-syntax", r.p.pos, "an import after a definition: imports come first in a file", .{});
                try r.import();
            } else if (std.mem.eql(u8, w, "fn")) {
                var lr = r.lang();
                const d = try r.arena.create(rulelang.syntax.FnDef);
                d.* = try lr.fnDef();
                try r.items.append(r.arena, .{ .func = d });
            } else if (std.mem.eql(u8, w, "pattern")) {
                var lr = r.lang();
                const d = try r.arena.create(rulelang.syntax.PatternDef);
                d.* = try lr.patternDef();
                try r.items.append(r.arena, .{ .pattern = d });
            } else if (std.mem.eql(u8, w, "chars")) {
                var lr = r.lang();
                const d = try r.arena.create(rulelang.syntax.CharsDef);
                d.* = try lr.charsDef();
                try r.items.append(r.arena, .{ .chars = d });
            } else return r.syntax("'type', 'import', 'fn', 'pattern' or 'chars'");
            try r.ws();
        }
    }

    // ── attributes ───────────────────────────────────────────

    const Attrs = struct {
        deprecated: ?Deprecation = null,
        first: u32,
    };

    /// `@name` or `@name(values)`, any number of them, each followed by
    /// whitespace. Returns null when there is none.
    fn attributes(r: *Reader) Error!?Attrs {
        if (r.eof() or r.peek() != '@') return null;
        var attrs: Attrs = .{ .first = r.here() };
        while (!r.eof() and r.peek() == '@') {
            const start = r.p.pos;
            r.p.pos += 1;
            if (r.eof() or !v.isKeyStart(r.peek())) return r.syntax("an attribute name after '@'");
            const name = r.wordAt(r.p.pos);
            r.p.pos += name.len;
            var args: ?[]const Value = null;
            if (!r.eof() and r.peek() == '(') {
                // `@foo()`: empty parentheses are no arguments (spec §14).
                const open = r.p.pos;
                r.p.pos += 1;
                try r.ws();
                if (!r.eof() and r.peek() == ')') {
                    return r.fail(.@"attribute-arguments", open, "empty parentheses after @{s}: write it without them", .{name});
                }
                r.p.pos = open;
                r.p.depth = 0;
                args = try r.p.arguments();
            } else {
                const save = r.p.pos;
                try r.ws();
                if (!r.eof() and r.peek() == '(') {
                    return r.fail(.@"attribute-space", r.p.pos, "a space between @{s} and its '(': write the parenthesis right after the name", .{name});
                }
                r.p.pos = save;
            }
            if (std.mem.eql(u8, name, "deprecated")) {
                if (attrs.deprecated != null) return r.fail(.@"attribute-twice", start, "@deprecated twice", .{});
                var dep: Deprecation = .{};
                if (args) |a| {
                    if (a.len != 1 or a[0] != .string) {
                        return r.fail(.@"attribute-arguments", start, "@deprecated takes nothing or one string", .{});
                    }
                    // Shown whole in messages, as a rule's texts are.
                    if (rulelang.syntax.textProblem(a[0].string)) |problem| {
                        return r.fail(.@"attribute-arguments", start, "the text of @deprecated has {s}", .{problem});
                    }
                    dep.message = a[0].string;
                }
                attrs.deprecated = dep;
            } else {
                // An attribute this version doesn't define: accepted, with a warning (spec §14).
                try r.warnings.add(r.gpa, .@"unknown-attribute", @intCast(start));
            }
            try r.ws();
        }
        return attrs;
    }

    // ── imports ──────────────────────────────────────────────

    fn isSegmentChar(c: u8) bool {
        return (c >= 'a' and c <= 'z') or (c >= '0' and c <= '9') or c == '-' or c == '.' or c == '_';
    }

    fn validSegment(s: []const u8) bool {
        if (s.len == 0) return false;
        const c = s[0];
        if (!((c >= 'a' and c <= 'z') or (c >= '0' and c <= '9'))) return false;
        for (s) |x| if (!isSegmentChar(x)) return false;
        return s[s.len - 1] != '.';
    }

    /// `@org/name`, in lowercase (spec §13.3).
    pub fn validPackageName(name: []const u8) bool {
        if (name.len < 4 or name.len > 214 or name[0] != '@') return false;
        const slash = std.mem.indexOfScalar(u8, name, '/') orelse return false;
        return validSegment(name[1..slash]) and validSegment(name[slash + 1 ..]);
    }

    /// A file path of an import (grammar.ebnf, `path`): `./` or one or
    /// more `../`, then names `[A-Za-z0-9_-][A-Za-z0-9_.-]*` separated by
    /// `/`. So no `.` or `..` name after the start, no empty name and no
    /// `/` at the end.
    pub fn validPath(path: []const u8) bool {
        var rest = path;
        if (std.mem.startsWith(u8, rest, "./")) {
            rest = rest[2..];
        } else {
            while (std.mem.startsWith(u8, rest, "../")) rest = rest[3..];
            if (rest.len == path.len) return false;
        }
        var names = std.mem.splitScalar(u8, rest, '/');
        while (names.next()) |name| if (!isPathName(name)) return false;
        return true;
    }

    pub fn validMajor(s: []const u8) bool {
        if (s.len == 0) return false;
        if (s[0] == '0') return s.len == 1;
        for (s) |c| if (c < '0' or c > '9') return false;
        return true;
    }

    fn import(r: *Reader) Error!void {
        const start = r.here();
        r.p.pos += "import".len;
        try r.ws();
        const module_at = r.here();
        var buf: [errors.quote_size]u8 = undefined;
        const module: Module = blk: {
            if (r.p.startsWith(r.p.pos, "std/")) {
                const name = if (r.p.pos + 4 < r.p.end and v.isKeyStart(r.p.text[r.p.pos + 4])) r.wordAt(r.p.pos + 4) else "";
                if (name.len == 0) return r.fail(.@"schema-syntax", module_at, "expected a module like std/time, @org/name or ./file, found 'std'", .{});
                r.p.pos += 4 + name.len;
                break :blk .{ .std = name };
            }
            if (!r.eof() and r.peek() == '@') {
                var i = r.p.pos + 1;
                // The package and its version: everything up to whitespace or '('.
                while (i < r.p.end and r.p.text[i] != ' ' and r.p.text[i] != '\t' and r.p.text[i] != '\n' and r.p.text[i] != '\r' and r.p.text[i] != '(') i += 1;
                const token = r.p.text[r.p.pos..i];
                r.p.pos = i;
                const name, const major: ?[]const u8 = if (std.mem.indexOfScalarPos(u8, token, 1, '@')) |k| .{ token[0..k], token[k + 1 ..] } else .{ token, null };
                if (!validPackageName(name)) {
                    return r.fail(.@"unknown-module", module_at, "unknown module {s}: a package is @org/name, in lowercase letters, digits, -, . and _", .{errors.quoteText(&buf, token)});
                }
                if (major) |m| if (!validMajor(m)) {
                    return r.fail(.@"import-version", module_at, "{s}: expected a major version after '@', like @acme/x@1", .{errors.quoteText(&buf, token)});
                };
                break :blk .{ .package = .{ .name = name, .major = major, .text = token } };
            }
            if (!r.eof() and r.peek() == '.') {
                var i = r.p.pos;
                while (i < r.p.end and (v.isIdentChar(r.p.text[i]) or r.p.text[i] == '.' or r.p.text[i] == '/' or r.p.text[i] == '-')) i += 1;
                const path = r.p.text[r.p.pos..i];
                r.p.pos = i;
                // `.` alone is no module, a syntax error as `Lib/x` is;
                // `..`, `.x` and `.../a` are unknown modules (grammar.ebnf).
                if (std.mem.eql(u8, path, ".")) {
                    return r.fail(.@"schema-syntax", module_at, "'.' is not a module: import std/…, a package @org/name or a file ./name", .{});
                }
                if (!std.mem.startsWith(u8, path, "./") and !std.mem.startsWith(u8, path, "../")) {
                    return r.fail(.@"unknown-module", module_at, "unknown module {s}: import std/…, a package @org/name or a file ./name", .{errors.quoteText(&buf, path)});
                }
                if (!validPath(path)) {
                    return r.fail(.@"schema-syntax", module_at, "{s} is not a path: '..' only at its start, then names that start with a letter, digit, _ or -, and no '/' at its end", .{errors.quoteText(&buf, path)});
                }
                break :blk .{ .file = path };
            }
            return r.syntax("a module like std/time, @org/name or ./file");
        };
        try r.ws();
        if (r.eof() or r.peek() != '(') return r.syntax("'(' and the types to import");
        r.p.pos += 1;
        try r.ws();
        var names: std.ArrayList(@typeInfo(@FieldType(Import, "names")).pointer.child) = .empty;
        while (true) {
            if (r.eof()) return r.syntax("a type name or ')'");
            if (r.peek() == ')') break;
            if (!v.isTagStart(r.peek())) return r.syntax("a type name");
            const n = r.wordAt(r.p.pos);
            try names.append(r.arena, .{ .name = try r.names.intern(n), .at = r.here() });
            r.p.pos += n.len;
            try r.ws();
            if (r.eof()) return r.syntax("',' or ')'");
            if (r.peek() == ',') {
                r.p.pos += 1;
                try r.ws();
                continue;
            }
            if (r.peek() == ')') break;
            return r.syntax("',' or ')'");
        }
        r.p.pos += 1;
        try r.imports.append(r.arena, .{ .module = module, .at = start, .module_at = module_at, .names = names.items });
    }

    // ── definitions ──────────────────────────────────────────

    fn typedef(r: *Reader, attrs: ?Attrs) Error!void {
        r.p.pos += "type".len;
        try r.ws();
        if (r.eof() or !v.isTagStart(r.peek())) return r.syntax("a type name");
        const name_at = r.here();
        const name = r.wordAt(r.p.pos);
        r.p.pos += name.len;
        var params: std.ArrayList(Param) = .empty;
        while (true) {
            const save = r.p.pos;
            try r.ws();
            if (r.eof() or !v.isKeyStart(r.peek())) {
                r.p.pos = save;
                break;
            }
            const w = r.wordAt(r.p.pos);
            if (isKeyword(w)) {
                r.p.pos = save;
                break;
            }
            try params.append(r.arena, .{ .name = try r.names.intern(w), .at = r.here() });
            r.p.pos += w.len;
        }
        try r.ws();
        if (r.eof() or r.peek() != '=') return r.syntax("'='");
        r.p.pos += 1;
        try r.ws();
        if (r.eof()) return r.syntax("a type");
        r.level = 0;
        const before = r.entries;
        const body = try r.typeExpr();
        const def = try r.arena.create(Def);
        def.* = .{
            .name = try r.names.intern(name),
            .at = name_at,
            .params = params.items,
            .expr = body,
            .entries = r.entries - before,
            .deprecated = if (attrs) |a| a.deprecated else null,
        };
        // A rule after the type (spec/rules.md §3.3).
        const save = r.p.pos;
        try r.ws();
        if (std.mem.eql(u8, r.wordAt(r.p.pos), "by")) {
            var lr = r.lang();
            const rule = try r.arena.create(rulelang.syntax.Rule);
            rule.* = try lr.rule();
            def.lang_syntax = rule;
        } else r.p.pos = save;
        try r.defs.append(r.arena, def);
        try r.items.append(r.arena, .{ .type = def });
    }

    /// What can't be a type parameter: `type`, `import`, `closed`, `open`
    /// (kept for a later version), and the words of the rule language and its built-in character sets.
    fn isKeyword(w: []const u8) bool {
        return std.mem.eql(u8, w, "type") or std.mem.eql(u8, w, "import") or std.mem.eql(u8, w, "closed") or std.mem.eql(u8, w, "open") or rulelang.syntax.isReserved(w);
    }

    /// Whether an atom starts at the position (for the arguments of an
    /// application or a case).
    fn atomStarts(r: *const Reader) bool {
        if (r.eof()) return false;
        const c = r.peek();
        if (c == '(' or c == '{' or c == '<' or v.isTagStart(c)) return true;
        if (v.isKeyStart(c)) {
            const w = r.wordAt(r.p.pos);
            return !std.mem.eql(u8, w, "type") and !std.mem.eql(u8, w, "import") and !rulelang.syntax.isReserved(w);
        }
        return false;
    }

    /// `type`: a name applied to atoms, or an atom.
    fn typeExpr(r: *Reader) Error!*Expr {
        if (!r.eof() and v.isTagStart(r.peek())) {
            const start = r.here();
            const name = r.wordAt(r.p.pos);
            r.p.pos += name.len;
            var args: std.ArrayList(*Expr) = .empty;
            try r.atoms(&args);
            return r.newExpr(start, .{ .name = .{ .name = try r.names.intern(name), .args = args.items } });
        }
        return r.atom();
    }

    /// `(ws atom)*`: the atoms that follow, stopping (and leaving the
    /// whitespace) before anything else.
    fn atoms(r: *Reader, list: *std.ArrayList(*Expr)) Error!void {
        while (true) {
            const save = r.p.pos;
            try r.ws();
            if (!r.atomStarts()) {
                r.p.pos = save;
                return;
            }
            try list.append(r.arena, try r.atom());
        }
    }

    fn enter(r: *Reader) Error!void {
        r.level += 1;
        if (r.level > max_type_depth) return r.fail(.@"type-too-deep", r.p.pos, "type expressions nested deeper than {d} levels", .{max_type_depth});
    }

    fn atom(r: *Reader) Error!*Expr {
        if (r.eof()) return r.syntax("a type");
        const start = r.here();
        const c = r.peek();
        switch (c) {
            '(' => {
                try r.enter();
                r.p.pos += 1;
                try r.ws();
                if (r.eof()) return r.syntax("a type");
                const inner = try r.typeExpr();
                try r.ws();
                if (r.eof() or r.peek() != ')') return r.syntax("')'");
                r.p.pos += 1;
                r.level -= 1;
                return r.newExpr(start, .{ .paren = inner });
            },
            '{' => return r.record(false, start),
            '<' => return r.variant(false, start),
            else => {},
        }
        if (v.isTagStart(c)) {
            const name = r.wordAt(r.p.pos);
            r.p.pos += name.len;
            return r.newExpr(start, .{ .name = .{ .name = try r.names.intern(name), .args = &.{} } });
        }
        if (v.isKeyStart(c)) {
            const w = r.wordAt(r.p.pos);
            if (std.mem.eql(u8, w, "closed")) {
                r.p.pos += w.len;
                try r.ws();
                if (!r.eof() and r.peek() == '{') return r.record(true, start);
                if (!r.eof() and r.peek() == '<') return r.variant(true, start);
                return r.syntax("'{{' or '<' after closed");
            }
            if (std.mem.eql(u8, w, "_")) {
                return r.fail(.@"underscore-type", start, "'_' is not a type: write < > for a variant with any tags, Any for any value, or a type parameter", .{});
            }
            if (isKeyword(w)) return r.syntax("a type");
            r.p.pos += w.len;
            return r.newExpr(start, .{ .param = .{ .name = try r.names.intern(w) } });
        }
        return r.syntax("a type");
    }

    fn spread(r: *Reader, attrs: ?Attrs) Error!Spread {
        if (attrs) |a| return r.fail(.@"attribute-on-spread", a.first, "an attribute on a spread: the fields and tags it copies keep their own attributes", .{});
        r.p.pos += 3;
        if (!r.eof() and v.isTagStart(r.peek())) {
            const name = r.wordAt(r.p.pos);
            const name_at = r.here();
            r.p.pos += name.len;
            return .{ .name = try r.names.intern(name), .at = name_at };
        }
        if (!r.eof() and v.isKeyStart(r.peek())) {
            return r.fail(.@"row-parameter", r.here(), "row parameters (...r) aren't supported; spread a named type instead: ...UserEvent", .{});
        }
        return r.syntax("a type name after '...'");
    }

    fn record(r: *Reader, closed: bool, start: u32) Error!*Expr {
        try r.enter();
        r.p.pos += 1;
        try r.ws();
        var members: std.ArrayList(Member) = .empty;
        while (true) {
            if (r.eof()) return r.syntax("a field name, ...Name or '}}'");
            if (r.peek() == '}') break;
            const attrs = try r.attributes();
            if (r.p.startsWith(r.p.pos, "...")) {
                try members.append(r.arena, .{ .spread = try r.spread(attrs) });
            } else {
                if (r.eof()) return r.syntax("a field name, ...Name or '}}'");
                const key_at = r.here();
                const key: []const u8 = if (r.peek() == '"')
                    try r.p.basicString()
                else if (v.isKeyStart(r.peek())) blk: {
                    const w = r.wordAt(r.p.pos);
                    r.p.pos += w.len;
                    break :blk w;
                } else return r.syntax("a field name, ...Name or '}}'");
                try r.ws();
                var optional = false;
                if (!r.eof() and r.peek() == '?') {
                    optional = true;
                    r.p.pos += 1;
                    try r.ws();
                }
                if (r.eof() or r.peek() != ':') return r.syntax("':' after the field name");
                r.p.pos += 1;
                try r.ws();
                if (r.eof()) return r.syntax("a type");
                const t = try r.typeExpr();
                try members.append(r.arena, .{ .field = .{
                    .name = try r.names.intern(key),
                    .at = key_at,
                    .optional = optional,
                    .type = t,
                    .deprecated = if (attrs) |a| a.deprecated else null,
                } });
                r.entries += 1;
            }
            try r.ws();
            if (r.eof()) return r.syntax("',' or '}}'");
            if (r.peek() == ',') {
                r.p.pos += 1;
                try r.ws();
                continue;
            }
            if (r.peek() == '}') break;
            return r.syntax("',' or '}}'");
        }
        r.p.pos += 1;
        r.level -= 1;
        const rec = try r.arena.create(RecordExpr);
        rec.* = .{ .closed = closed, .members = members.items, .shape = .{ .closed = closed } };
        return r.newExpr(start, .{ .record = rec });
    }

    fn variant(r: *Reader, closed: bool, start: u32) Error!*Expr {
        try r.enter();
        r.p.pos += 1;
        try r.ws();
        if (!r.eof() and r.peek() == '|') {
            r.p.pos += 1;
            try r.ws();
            if (!r.eof() and r.peek() == '>') return r.syntax("a tag or ...Name after '|'");
        }
        var alts: std.ArrayList(Alt) = .empty;
        if (r.eof() or r.peek() != '>') {
            while (true) {
                const attrs = try r.attributes();
                if (r.p.startsWith(r.p.pos, "...")) {
                    try alts.append(r.arena, .{ .spread = try r.spread(attrs) });
                } else {
                    if (r.eof() or !v.isTagStart(r.peek())) return r.syntax("a tag, ...Name or '>'");
                    const tag_at = r.here();
                    const tag = r.wordAt(r.p.pos);
                    r.p.pos += tag.len;
                    var args: std.ArrayList(*Expr) = .empty;
                    try r.atoms(&args);
                    try alts.append(r.arena, .{ .case = .{
                        .name = try r.names.intern(tag),
                        .at = tag_at,
                        .args = args.items,
                        .deprecated = if (attrs) |a| a.deprecated else null,
                    } });
                    r.entries += 1;
                }
                try r.ws();
                if (r.eof()) return r.syntax("'|' or '>'");
                if (r.peek() == '|') {
                    r.p.pos += 1;
                    try r.ws();
                    continue;
                }
                if (r.peek() == '>') break;
                return r.syntax("'|' or '>'");
            }
        }
        r.p.pos += 1;
        r.level -= 1;
        const vt = try r.arena.create(VariantExpr);
        vt.* = .{ .closed = closed, .alts = alts.items, .shape = .{ .closed = closed } };
        return r.newExpr(start, .{ .variant = vt });
    }
};

/// The bytes of the largest schema text, given in code or in a file (spec
/// §13.3): a longer one is `file-too-large`.
pub const max_text = 1024 * 1024;

/// Reads and checks a schema of one file, which can import the standard
/// modules only (`packages.build` finds files and packages). Fails with
/// the error code of spec §17 and its position (spec §8) in the diagnostic.
pub fn load(gpa: Allocator, text: []const u8, options: LoadOptions) Error!*Schema {
    const b = try Build.create(gpa);
    errdefer b.destroy();
    const s = try b.read(text, options);
    try b.load(&.{s});
    s.owner = true;
    return s;
}

test "the standard modules: std/time's types built in, std/uuid's a definition with its rule" {
    const gpa = std.testing.allocator;
    const s = try load(gpa, "import std/time (Date, Duration)\nimport std/uuid (Uuid)\ntype T = { on: Date, id: Uuid }", .{});
    defer s.deinit();
    try std.testing.expectEqual(TimeKind.Duration, s.lookup("Duration").?.time.kind);
    const uuid = s.lookup("Uuid").?.def;
    try std.testing.expectEqualStrings("std/uuid#Uuid", uuid.id);
    try std.testing.expect(uuid.lang_rule != null);
    var d: Diagnostic = .{};
    try std.testing.expectError(error.Haus, load(gpa, "import std/uuid (Guid)", .{ .diagnostic = &d }));
    try std.testing.expectEqual(Code.@"unknown-import", d.code);
    try std.testing.expectError(error.Haus, load(gpa, "import std/time (Month)", .{ .diagnostic = &d }));
    try std.testing.expectEqual(Code.@"unknown-import", d.code);
    try std.testing.expectError(error.Haus, load(gpa, "import std/geo (LatLng)", .{ .diagnostic = &d }));
    try std.testing.expectEqual(Code.@"unknown-module", d.code);
    try std.testing.expect(std.mem.indexOf(u8, d.message(), "std/time and std/uuid") != null);
    try std.testing.expectError(error.Haus, load(gpa, "import std/uuid (Uuid)\ntype V = < ...Uuid | Other >", .{ .diagnostic = &d }));
    try std.testing.expectEqual(Code.@"invalid-spread", d.code);
    try std.testing.expectError(error.Haus, load(gpa, "import std/uuid (Uuid)\ntype U = Uuid\ntype V = < ...U | Other >", .{ .diagnostic = &d }));
    try std.testing.expectEqual(Code.@"invalid-spread", d.code);
}

test "a schema text of 1 MiB loads, and a longer one is refused before it is read" {
    const gpa = std.testing.allocator;
    const text = try gpa.alloc(u8, max_text + 1);
    defer gpa.free(text);
    @memset(text, 'x');
    const def = "type A = Int //";
    @memcpy(text[0..def.len], def);
    const s = try load(gpa, text[0..max_text], .{});
    s.deinit();
    var d: Diagnostic = .{};
    try std.testing.expectError(error.Haus, load(gpa, text, .{ .diagnostic = &d }));
    try std.testing.expectEqual(Code.@"file-too-large", d.code);
    // Only its first byte is there: nothing of it is read.
    const start: [*]const u8 = "x";
    try std.testing.expectError(error.Haus, load(gpa, start[0 .. 1 << 31], .{ .diagnostic = &d }));
    try std.testing.expectEqual(Code.@"file-too-large", d.code);
}

test "prelude names" {
    try std.testing.expect(isPreludeName("Any"));
    try std.testing.expect(isPreludeName("Maybe"));
    try std.testing.expect(!isPreludeName("Date"));
}

test "load a schema" {
    const gpa = std.testing.allocator;
    const s = try load(gpa, "type A = { x: Int, y?: Maybe (Array String) }\ntype L a = < Nil | Cons a (L a) >", .{});
    defer s.deinit();
    try std.testing.expect(s.get("A") != null);
    var d: Diagnostic = .{};
    try std.testing.expectError(error.Haus, load(gpa, "type A = B\ntype B = A", .{ .diagnostic = &d }));
    try std.testing.expectEqual(Code.@"unguarded-recursion", d.code);
    try std.testing.expectError(error.Haus, load(gpa, "type L a = < X (L (Array a)) | E >", .{ .diagnostic = &d }));
    try std.testing.expectEqual(Code.@"growing-recursion", d.code);
}

test "a parameter in a record argument, and again after it" {
    const gpa = std.testing.allocator;
    const s = try load(gpa,
        \\type L a = { v: a }
        \\type P a b = { x: L { y: a, w: L { q: b, r: a } }, z: a, k: L b }
        \\type Root = P Int String
    , .{});
    defer s.deinit();
}

test "growing recursion: an argument is expanding for each parameter it is given for" {
    const gpa = std.testing.allocator;
    var d: Diagnostic = .{};
    // Through the outer application only, and through a record.
    for ([_][]const u8{
        "type F a = { x: a }\ntype G a = { g?: G (F a) }",
        "type F a = { x: a }\ntype G a = { h?: H (F a) }\ntype H b = { g?: G b }",
        "type G a = { g?: G { y: a } }",
        "type G a b = { g?: G b (Array a) }",
    }) |text| {
        try std.testing.expectError(error.Haus, load(gpa, text, .{ .diagnostic = &d }));
        try std.testing.expectEqual(Code.@"growing-recursion", d.code);
    }
    for ([_][]const u8{
        "type F a = { x: a }\ntype G a = { g?: G a, f: F (F (F a)), l: F { y: a } }",
        "type G a b = { g?: G b a }",
        "type G a = { h?: H (Array a) }\ntype H b = { b: b }",
    }) |text| {
        const s = try load(gpa, text, .{ .diagnostic = &d });
        s.deinit();
    }
}

test "schema version directive" {
    const gpa = std.testing.allocator;
    var d: Diagnostic = .{};
    try std.testing.expectError(error.Haus, load(gpa, "#haus 2\ntype A = Int", .{ .diagnostic = &d }));
    try std.testing.expectEqual(Code.@"version-directive", d.code);
    try std.testing.expectEqual(@as(u32, 1), d.line);
    try std.testing.expectEqual(@as(u32, 1), d.column);

    d = .{};
    try std.testing.expectError(error.Haus, load(gpa, "\xEF\xBB\xBF#haus 2\ntype A = Int", .{ .diagnostic = &d }));
    try std.testing.expectEqual(Code.@"version-directive", d.code);
    try std.testing.expectEqual(@as(u32, 1), d.line);
    try std.testing.expectEqual(@as(u32, 2), d.column);

    for ([_][]const u8{ "#haus2\ntype A = Int", "#hausfoo\ntype A = Int" }) |text| {
        d = .{};
        try std.testing.expectError(error.Haus, load(gpa, text, .{ .diagnostic = &d }));
        try std.testing.expectEqual(Code.@"version-directive", d.code);
    }

    for ([_][]const u8{
        "#not-haus\ntype A = Int",
        "\xEF\xBB\xBF#not-haus\ntype A = Int",
        " #haus 2\ntype A = Int",
        "// c\n#haus 2\ntype A = Int",
    }) |text| {
        d = .{};
        try std.testing.expectError(error.Haus, load(gpa, text, .{ .diagnostic = &d }));
        try std.testing.expectEqual(Code.@"schema-syntax", d.code);
    }

    d = .{};
    try std.testing.expectError(error.Haus, load(gpa, "@deprecated(#haus 2)\ntype A = Int", .{ .diagnostic = &d }));
    try std.testing.expectEqual(Code.@"expected-value", d.code);
}
