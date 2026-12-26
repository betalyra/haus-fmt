//! Position automata of patterns (rules.md §5.5): Glushkov's construction,
//! the exact ambiguity check with the pattern's width, and the one-pass
//! matcher of §9.2 and §9.6.
//!
//! States are the start (0) and the positions (1…P), in the order in which
//! they are written. Everything is kept as rows of `P + 1` bits: the
//! positions that may follow each state, and those that read each class of
//! characters. A pattern is ambiguous when some text has two readings: a
//! part that reads the empty text in two ways, or two paths through
//! different states that read one text, which the masked pair search finds.
//! Loading is `O(N + P² + P × R)` operations on rows, within the load cost.
//!
//! The tags of an edge (captures opened and closed) follow from its two
//! states and the tree of the pattern, so nothing is kept for them: a
//! match notes where its path goes from one zone of the pattern to the
//! next, and the text of a capture is read off those places.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Steps = @import("../steps.zig").Steps;

/// What building an automaton fails with.
pub const Error = Allocator.Error || Steps.Error;

// ── character sets ───────────────────────────────────────────

pub const Range = struct { lo: u21, hi: u21 };

/// A set of code points: sorted, disjoint, non-adjacent ranges.
pub const CharSet = struct {
    ranges: []const Range,

    pub fn contains(s: CharSet, cp: u21) bool {
        var lo: usize = 0;
        var hi: usize = s.ranges.len;
        while (lo < hi) {
            const mid = (lo + hi) / 2;
            const r = s.ranges[mid];
            if (cp < r.lo) {
                hi = mid;
            } else if (cp > r.hi) {
                lo = mid + 1;
            } else return true;
        }
        return false;
    }

    pub fn subsetOf(a: CharSet, b: CharSet) bool {
        for (a.ranges) |r| {
            // Each range must lie within one range of b (b's are disjoint
            // and not adjacent).
            var inside = false;
            for (b.ranges) |q| {
                if (q.lo <= r.lo and r.hi <= q.hi) {
                    inside = true;
                    break;
                }
            }
            if (!inside) return false;
        }
        return true;
    }
};

/// Normalizes ranges (sorts and merges them) into `arena`.
pub fn normalize(arena: Allocator, ranges: []Range) Allocator.Error!CharSet {
    std.mem.sort(Range, ranges, {}, struct {
        fn less(_: void, a: Range, b: Range) bool {
            return a.lo < b.lo;
        }
    }.less);
    var out: std.ArrayList(Range) = .empty;
    for (ranges) |r| {
        if (out.items.len > 0) {
            const last = &out.items[out.items.len - 1];
            if (@as(u32, r.lo) <= @as(u32, last.hi) + 1) {
                last.hi = @max(last.hi, r.hi);
                continue;
            }
        }
        try out.append(arena, r);
    }
    return .{ .ranges = try out.toOwnedSlice(arena) };
}

pub const builtin = struct {
    pub const digit: CharSet = .{ .ranges = &.{.{ .lo = '0', .hi = '9' }} };
    pub const upper: CharSet = .{ .ranges = &.{.{ .lo = 'A', .hi = 'Z' }} };
    pub const lower: CharSet = .{ .ranges = &.{.{ .lo = 'a', .hi = 'z' }} };
    pub const alpha: CharSet = .{ .ranges = &.{ .{ .lo = 'A', .hi = 'Z' }, .{ .lo = 'a', .hi = 'z' } } };
    pub const alnum: CharSet = .{ .ranges = &.{ .{ .lo = '0', .hi = '9' }, .{ .lo = 'A', .hi = 'Z' }, .{ .lo = 'a', .hi = 'z' } } };
    /// The characters of a tag, and those it starts with (rules.md §4.3).
    pub const tag_chars: CharSet = .{ .ranges = &.{ .{ .lo = '0', .hi = '9' }, .{ .lo = 'A', .hi = 'Z' }, .{ .lo = '_', .hi = '_' }, .{ .lo = 'a', .hi = 'z' } } };

    pub fn byName(name: []const u8) ?CharSet {
        inline for (.{ "digit", "upper", "lower", "alpha", "alnum" }) |n| {
            if (std.mem.eql(u8, name, n)) return @field(builtin, n);
        }
        return null;
    }
};

// ── tags ─────────────────────────────────────────────────────

/// A tag of a pattern's expansion: a capture, or a use of a named pattern
/// with conditions. Tags are numbered in post-order (inner before outer,
/// left before right), the order of §9.2's checks.
pub const Tag = union(enum) {
    capture: struct {
        /// An integer capture's range (rules.md §5.4).
        range: ?[2]i64,
        /// Written in the pattern itself (not inside a named pattern): its
        /// index among the pattern's captures.
        top: ?u32,
    },
    marker: struct {
        /// The named pattern (its index among the file's named patterns).
        pattern: u32,
        /// The tags of the named pattern's own captures, by their index.
        captures: []const u32,
    },
};

// ── building ─────────────────────────────────────────────────

/// A node of a pattern's expansion (rules.md §5.5) as the builder holds
/// it: its children come before it, and its subtree is a run of nodes that
/// ends with it.
pub const XNode = union(enum) {
    /// A position: one character of the set.
    atom: CharSet,
    /// A position: this character.
    char: u21,
    /// The empty text.
    empty,
    seq: []const u32,
    alt: []const u32,
    opt: u32,
    star: u32,
    /// The tag `tags[tag]` around its child.
    tag: struct { child: u32, tag: u32 },

    fn isPosition(n: XNode) bool {
        return n == .atom or n == .char;
    }

    fn children(n: *const XNode) []const u32 {
        return switch (n.*) {
            .atom, .char, .empty => &.{},
            .seq, .alt => |ps| ps,
            .opt, .star => |*c| c[0..1],
            .tag => |*t| (&t.child)[0..1],
        };
    }
};

/// A named pattern's expansion, built once where it is defined and copied
/// at each use with fresh positions and tags.
pub const Template = struct {
    /// Its nodes, numbered from 0; the last is its root.
    nodes: []const XNode,
    tags: []const Tag,
    /// The tags of its own captures, by their index.
    capture_tags: []const u32,
};

/// Builds a pattern's expansion as a tree (`XNode`s), then its automaton
/// (`finish`).
pub const Builder = struct {
    gpa: Allocator,
    /// Counts the steps.
    steps: *Steps,
    /// Holds the nodes' lists.
    scratch: std.heap.ArenaAllocator,
    nodes: std.ArrayList(XNode) = .empty,
    /// The first node of each node's subtree.
    lo: std.ArrayList(u32) = .empty,
    tags: std.ArrayList(Tag) = .empty,

    pub fn init(gpa: Allocator, steps: *Steps) Builder {
        return .{ .gpa = gpa, .steps = steps, .scratch = .init(gpa) };
    }

    pub fn deinit(b: *Builder) void {
        b.nodes.deinit(b.gpa);
        b.lo.deinit(b.gpa);
        b.tags.deinit(b.gpa);
        b.scratch.deinit();
    }

    fn arena(b: *Builder) Allocator {
        return b.scratch.allocator();
    }

    fn add(b: *Builder, node: XNode, lo: u32) Error!u32 {
        const i: u32 = @intCast(b.nodes.items.len);
        try b.steps.take(2); // itself, and as a part of another
        try b.nodes.append(b.gpa, node);
        try b.lo.append(b.gpa, @min(lo, i));
        return i;
    }

    fn loOf(b: *const Builder, parts: []const u32) u32 {
        var lo: u32 = std.math.maxInt(u32);
        for (parts) |p| lo = @min(lo, b.lo.items[p]);
        return lo;
    }

    /// Adds `node`, whose children are in the builder, with its subtree.
    fn addNode(b: *Builder, node: XNode) Error!u32 {
        const lo = switch (node) {
            .atom, .char, .empty => std.math.maxInt(u32),
            .seq, .alt => |ps| b.loOf(ps),
            .opt, .star => |c| b.lo.items[c],
            .tag => |t| b.lo.items[t.child],
        };
        return b.add(node, lo);
    }

    /// The empty text.
    pub fn empty(b: *Builder) Error!u32 {
        return b.addNode(.empty);
    }

    /// One position reading `c`.
    pub fn char(b: *Builder, c: u21) Error!u32 {
        return b.addNode(.{ .char = c });
    }

    /// One position reading a character of `set`.
    pub fn atom(b: *Builder, set: CharSet) Error!u32 {
        return b.addNode(.{ .atom = set });
    }

    /// The empty text in place of `x`, the last part made, which is taken
    /// away with all inside it: no copies of it (it has no tags,
    /// rules.md §5.4).
    pub fn none(b: *Builder, x: u32) Error!u32 {
        b.nodes.shrinkRetainingCapacity(b.lo.items[x]);
        b.lo.shrinkRetainingCapacity(b.lo.items[x]);
        return b.empty();
    }

    /// The parts one after the other.
    pub fn seqOf(b: *Builder, parts: []const u32) Error!u32 {
        if (parts.len == 0) return b.empty();
        if (parts.len == 1) return parts[0];
        return b.addNode(.{ .seq = try b.arena().dupe(u32, parts) });
    }

    /// One of the parts (at least one).
    pub fn altOf(b: *Builder, parts: []const u32) Error!u32 {
        if (parts.len == 1) return parts[0];
        return b.addNode(.{ .alt = try b.arena().dupe(u32, parts) });
    }

    pub fn seq(b: *Builder, x: u32, y: u32) Error!u32 {
        return b.seqOf(&.{ x, y });
    }

    pub fn alt(b: *Builder, x: u32, y: u32) Error!u32 {
        return b.altOf(&.{ x, y });
    }

    pub fn opt(b: *Builder, x: u32) Error!u32 {
        return b.addNode(.{ .opt = x });
    }

    pub fn star(b: *Builder, x: u32) Error!u32 {
        return b.addNode(.{ .star = x });
    }

    /// A new tag around x.
    pub fn tag(b: *Builder, x: u32, t: Tag) Error!u32 {
        const id: u32 = @intCast(b.tags.items.len);
        try b.tags.append(b.gpa, t);
        return b.addNode(.{ .tag = .{ .child = x, .tag = id } });
    }

    /// `node` with its children moved by `shift` and its tag by `tag_base`.
    fn shifted(b: *Builder, node: XNode, shift: u32, tag_base: u32) Error!XNode {
        const S = struct {
            fn all(a: Allocator, ps: []const u32, by: u32) Allocator.Error![]const u32 {
                const out = try a.alloc(u32, ps.len);
                for (ps, out) |p, *o| o.* = p + by;
                return out;
            }
        };
        return switch (node) {
            .atom, .char, .empty => node,
            .seq => |ps| .{ .seq = try S.all(b.arena(), ps, shift) },
            .alt => |ps| .{ .alt = try S.all(b.arena(), ps, shift) },
            .opt => |c| .{ .opt = c + shift },
            .star => |c| .{ .star = c + shift },
            .tag => |t| .{ .tag = .{ .child = t.child + shift, .tag = t.tag + tag_base } },
        };
    }

    pub fn tagCount(b: *const Builder) u32 {
        return @intCast(b.tags.items.len);
    }

    /// A copy of the subtree of x with fresh positions (a repetition's
    /// copy: x has no tags, rules.md §5.4).
    pub fn clone(b: *Builder, x: u32) Error!u32 {
        const from = b.lo.items[x];
        const base: u32 = @intCast(b.nodes.items.len);
        const shift = base - from;
        var i = from;
        while (i <= x) : (i += 1) {
            const node = b.nodes.items[i];
            _ = try b.addNode(try b.shifted(node, shift, 0));
        }
        return base + (x - from);
    }

    /// A copy of a named pattern's template, with fresh positions and tags.
    /// Returns the fragment and the tag of the template's first tag.
    pub fn instantiate(b: *Builder, t: *const Template) Error!struct { u32, u32 } {
        const base: u32 = @intCast(b.nodes.items.len);
        const tag_base: u32 = @intCast(b.tags.items.len);
        for (t.tags) |tg| {
            try b.tags.append(b.gpa, switch (tg) {
                .capture => |c| .{ .capture = .{ .range = c.range, .top = null } },
                .marker => |mk| blk: {
                    const caps = try b.arena().alloc(u32, mk.captures.len);
                    for (mk.captures, caps) |c, *o| o.* = c + tag_base;
                    break :blk .{ .marker = .{ .pattern = mk.pattern, .captures = caps } };
                },
            });
        }
        for (t.nodes) |node| _ = try b.addNode(try b.shifted(node, base, tag_base));
        return .{ base + @as(u32, @intCast(t.nodes.len)) - 1, tag_base };
    }

    /// The template of a named pattern whose body is `root` (built from an
    /// empty builder, its last node), into `out`.
    pub fn template(b: *Builder, out: Allocator, root: u32, capture_tags: []const u32) Allocator.Error!Template {
        std.debug.assert(root + 1 == b.nodes.items.len and b.lo.items[root] == 0);
        const nodes = try out.alloc(XNode, b.nodes.items.len);
        for (b.nodes.items, nodes) |node, *o| o.* = switch (node) {
            .seq => |ps| .{ .seq = try out.dupe(u32, ps) },
            .alt => |ps| .{ .alt = try out.dupe(u32, ps) },
            else => node,
        };
        const tags = try out.alloc(Tag, b.tags.items.len);
        for (b.tags.items, tags) |tg, *o| o.* = switch (tg) {
            .capture => tg,
            .marker => |mk| .{ .marker = .{ .pattern = mk.pattern, .captures = try out.dupe(u32, mk.captures) } },
        };
        return .{ .nodes = nodes, .tags = tags, .capture_tags = try out.dupe(u32, capture_tags) };
    }

    /// What `finish` finds.
    pub const Finished = struct {
        automaton: Automaton,
        /// The pattern's width (rules.md §7.5).
        width: u32,
        /// It accepts only tags (§4.3).
        only_tags: bool,
    };

    /// The automaton whose expansion is `root`, into `out`; null when the
    /// pattern is ambiguous. `needed`: the tags whose text a match is asked
    /// for (null: none).
    ///
    /// The method of rules.md §9.6: bottom up, which nodes read the empty
    /// text and the row of each node's first positions; top down, the row
    /// of the positions that may follow each node's end, so that each edge
    /// is made once; the rows of the positions whose sets meet; and the
    /// masked pair search. A part that is in no repetition can read the
    /// empty text with tags in one way only, so two such ways are found
    /// where they part, at an alternative or an option.
    pub fn finish(b: *Builder, out: Allocator, root: u32, needed: ?[]const bool) Error!?Finished {
        std.debug.assert(root + 1 == b.nodes.items.len and b.lo.items[root] == 0);
        var work_state = std.heap.ArenaAllocator.init(b.gpa);
        defer work_state.deinit();
        const w = work_state.allocator();
        const nodes = b.nodes.items;
        // How many positions come before each node: a subtree's are a run.
        const before = try w.alloc(u32, nodes.len + 1);
        before[0] = 0;
        for (nodes, 0..) |node, i| before[i + 1] = before[i] + @intFromBool(node.isPosition());
        const n = before[nodes.len] + 1;
        const words = (n + 63) / 64;
        const zero = try w.alloc(u64, words);
        @memset(zero, 0);

        // Bottom up and top down, each node by itself and as a part.
        try b.steps.take(4 * nodes.len);
        // ── bottom up ──
        // Reading the empty text: not, without tags, or with.
        const Empty = enum(u8) { none, plain, tagged };
        const empties = try w.alloc(Empty, nodes.len);
        const first = try w.alloc([]const u64, nodes.len);
        for (nodes, empties, first, 0..) |node, *e, *f, i| {
            f.* = zero;
            switch (node) {
                .atom, .char => {
                    const r = try w.dupe(u64, zero);
                    setBit(r, before[i + 1]);
                    f.* = r;
                    e.* = .none;
                },
                .empty => e.* = .plain,
                .seq => |parts| {
                    e.* = .plain;
                    var own = false;
                    for (parts) |q| {
                        if (e.* != .none) f.* = try either(w, f.*, first[q], zero, &own);
                        e.* = if (e.* == .none or empties[q] == .none) .none else @fromBackingInt(@max(@backingInt(e.*), @backingInt(empties[q])));
                    }
                },
                .alt => |parts| {
                    e.* = .none;
                    var own = false;
                    for (parts) |q| {
                        f.* = try either(w, f.*, first[q], zero, &own);
                        if (empties[q] == .none) continue;
                        if (e.* != .none and (e.* == .tagged or empties[q] == .tagged)) return null;
                        e.* = empties[q];
                    }
                },
                .opt, .star => |c| {
                    if (empties[c] == .tagged) return null;
                    f.* = first[c];
                    e.* = .plain;
                },
                .tag => |t| {
                    f.* = first[t.child];
                    e.* = if (empties[t.child] == .none) .none else .tagged;
                },
            }
        }

        // ── top down: what follows each node's end ──
        const After = struct { row: []const u64, end: bool };
        const rows = try w.alloc(After, n);
        rows[0] = .{ .row = first[root], .end = empties[root] != .none };
        const Task = struct {
            node: u32,
            after: After,
            /// For a sequence, its part to go on with, from the last.
            part: ?u32 = null,
        };
        var stack: std.ArrayList(Task) = .empty;
        try stack.append(w, .{ .node = root, .after = .{ .row = zero, .end = true } });
        while (stack.pop()) |task| {
            // A node without positions makes no edge.
            if (before[task.node + 1] == before[b.lo.items[task.node]]) continue;
            switch (nodes[task.node]) {
                .atom, .char => rows[before[task.node + 1]] = task.after,
                .empty => {},
                .alt => |parts| for (parts) |q| try stack.append(w, .{ .node = q, .after = task.after }),
                .opt => |c| try stack.append(w, .{ .node = c, .after = task.after }),
                .tag => |t| try stack.append(w, .{ .node = t.child, .after = task.after }),
                .star => |c| {
                    var own = false;
                    const row = try either(w, first[c], task.after.row, zero, &own);
                    try stack.append(w, .{ .node = c, .after = .{ .row = row, .end = task.after.end } });
                },
                .seq => |parts| {
                    const i = task.part orelse @as(u32, @intCast(parts.len - 1));
                    const q = parts[i];
                    if (i > 0) {
                        var own = false;
                        const next: After = if (empties[q] == .none)
                            .{ .row = first[q], .end = false }
                        else
                            .{ .row = try either(w, first[q], task.after.row, zero, &own), .end = task.after.end };
                        try stack.append(w, .{ .node = task.node, .part = i - 1, .after = next });
                    }
                    try stack.append(w, .{ .node = q, .after = task.after });
                },
            }
        }

        // ── the rows, each kept once ──
        const row_of = try out.alloc(u32, n);
        const final = try out.alloc(bool, n);
        var index: std.AutoHashMapUnmanaged([*]const u64, u32) = .empty;
        var kept: std.ArrayList(u64) = .empty;
        for (rows, row_of, final) |r, *o, *end| {
            const gop = try index.getOrPut(w, r.row.ptr);
            if (!gop.found_existing) {
                gop.value_ptr.* = @intCast(index.count() - 1);
                try kept.appendSlice(w, r.row);
            }
            o.* = gop.value_ptr.*;
            end.* = r.end;
        }
        const targets = try out.dupe(u64, kept.items);
        const extents = try out.alloc(Extent, targets.len / words);
        for (extents, 0..) |*x, r| x.* = .of(targets[r * words ..][0..words]);
        const classes = try Classes.of(w, out, b.steps, nodes, n, words);
        const seen = try pairSearch(w, b.steps, n, words, targets, extents, row_of, final, classes.meets) orelse return null;
        var a: Automaton = .{
            .words = words,
            .row_of = row_of,
            .targets = targets,
            .extents = extents,
            .final = final,
            .cuts = classes.cuts,
            .classes = classes.rows,
            .ascii_class = undefined,
            .ascii = undefined,
        };
        for (&a.ascii_class, 0..) |*c, x| c.* = @intCast(a.classOf(@intCast(x)));
        try b.steps.take(128 * extents.len);
        try a.fillAscii(out);
        if (needed) |list| try b.zones(w, out, &a, list, before, empties);
        return .{ .automaton = a, .width = try width(w, b.steps, n, words, seen), .only_tags = onlyTags(nodes, before, targets, row_of, final, words, try w.dupe(u64, zero)) };
    }

    /// Where a match changes zones, for the needed tags (`Automaton.zone`):
    /// a zone ends where such a tag starts or ends, and where a part around
    /// one does that may read the empty text with it.
    fn zones(b: *Builder, w: Allocator, out: Allocator, a: *Automaton, needed: []const bool, before: []const u32, empties: anytype) Error!void {
        var count: usize = 0;
        for (needed) |x| count += @intFromBool(x);
        if (count == 0) return;
        const nodes = b.nodes.items;
        try b.steps.take(2 * nodes.len);
        const parent = try w.alloc(u32, nodes.len);
        for (nodes, 0..) |*node, i| for (node.children()) |c| {
            parent[c] = @intCast(i);
        };
        const cuts = try w.alloc(bool, a.row_of.len + 1);
        @memset(cuts, false);
        // The start is a zone of its own.
        cuts[1] = true;
        const spots = try out.alloc(?Automaton.Spot, b.tags.items.len);
        @memset(spots, null);
        for (nodes, 0..) |node, i| {
            if (node != .tag or !needed[node.tag.tag]) continue;
            const lo = before[b.lo.items[i]] + 1;
            const hi = before[i + 1] + 1;
            cuts[lo] = true;
            cuts[hi] = true;
            var around: std.ArrayList(Automaton.Around) = .empty;
            // Up to the first part that doesn't read the empty text.
            var x: u32 = @intCast(i);
            const whole = while (empties[x] != .none) {
                if (x + 1 == nodes.len) break true;
                try b.steps.take(1);
                x = parent[x];
                const xlo = before[b.lo.items[x]] + 1;
                const xhi = before[x + 1] + 1;
                const last: Automaton.Around = if (around.items.len > 0) around.items[around.items.len - 1] else .{ .lo = lo, .hi = hi, .takes = false };
                if (xlo == last.lo and xhi == last.hi) continue;
                cuts[xlo] = true;
                cuts[xhi] = true;
                try around.append(out, .{ .lo = xlo, .hi = xhi, .takes = nodes[x] == .seq });
            } else false;
            spots[node.tag.tag] = .{ .lo = lo, .hi = hi, .around = around.items, .whole = whole };
        }
        const zone = try out.alloc(u32, a.row_of.len);
        var z: u32 = 0;
        for (zone, cuts[0..zone.len]) |*o, cut| {
            z += @intFromBool(cut);
            o.* = z;
        }
        a.zone = zone;
        a.zone_count = z + 1;
        a.spots = spots;
    }
};

/// The or of two rows: one of them when the other is `zero`; else a row of
/// its own, which `own` says `x` is already.
fn either(w: Allocator, x: []const u64, y: []const u64, zero: []const u64, own: *bool) Allocator.Error![]const u64 {
    if (y.ptr == zero.ptr) return x;
    if (x.ptr == zero.ptr) return y;
    const r = if (own.*) @constCast(x) else try w.dupe(u64, x);
    own.* = true;
    for (r, y) |*a, b| a.* |= b;
    return r;
}

/// The set bits of a row, in order.
const Bits = struct {
    row: []const u64,
    word: usize = 0,
    bits: u64,

    fn of(row: []const u64) Bits {
        return .{ .row = row, .bits = row[0] };
    }

    fn next(it: *Bits) ?u32 {
        while (it.bits == 0) {
            it.word += 1;
            if (it.word >= it.row.len) return null;
            it.bits = it.row[it.word];
        }
        const bit: u32 = @ctz(it.bits);
        it.bits &= it.bits - 1;
        return @as(u32, @intCast(it.word * 64)) + bit;
    }
};

/// The words of a row from the first with a bit up to the last. The targets
/// of a position are mostly near it, so this is a small part of a long row.
const Extent = struct {
    from: u32,
    to: u32,

    fn of(row: []const u64) Extent {
        const from = std.mem.indexOfNone(u64, row, &.{0}) orelse return .{ .from = 0, .to = 0 };
        return .{ .from = @intCast(from), .to = @intCast(std.mem.lastIndexOfNone(u64, row, &.{0}).? + 1) };
    }
};

fn setBit(row: []u64, i: u32) void {
    row[i / 64] |= @as(u64, 1) << @intCast(i % 64);
}

/// The alphabet cut at the boundaries of the positions' sets into classes,
/// each with the row of the positions that read it, and for each position
/// the row of those whose sets meet its own (rules.md §9.6).
const Classes = struct {
    /// Class c is the code points from `cuts[c]` up to `cuts[c + 1]`.
    cuts: []const u32,
    rows: []const u64,
    meets: []const u64,

    fn of(w: Allocator, out: Allocator, steps: *Steps, nodes: []const XNode, n: u32, words: usize) Error!Classes {
        const sets = try w.alloc([]const Range, n);
        sets[0] = &.{};
        var p: u32 = 0;
        for (nodes) |*node| switch (node.*) {
            .atom => |set| {
                p += 1;
                sets[p] = set.ranges;
            },
            .char => |c| {
                p += 1;
                const one = try w.alloc(Range, 1);
                one[0] = .{ .lo = c, .hi = c };
                sets[p] = one;
            },
            else => {},
        };
        var bounds: std.ArrayList(u32) = .empty;
        try bounds.append(w, 0);
        for (sets) |s| try steps.take(1 + s.len);
        for (sets) |s| for (s) |r| try bounds.appendSlice(w, &.{ r.lo, @as(u32, r.hi) + 1 });
        std.mem.sort(u32, bounds.items, {}, std.sort.asc(u32));
        var k: usize = 0;
        for (bounds.items) |x| {
            if (k > 0 and bounds.items[k - 1] == x) continue;
            bounds.items[k] = x;
            k += 1;
        }
        const cuts = try out.dupe(u32, bounds.items[0..k]);
        const rows = try out.alloc(u64, cuts.len * words);
        @memset(rows, 0);
        for (sets, 0..) |s, x| for (s) |r| {
            var c = classIn(cuts, r.lo);
            // Its classes are gone through again below.
            try steps.take(2 * (classIn(cuts, r.hi) - c + 1));
            while (c < cuts.len and cuts[c] <= r.hi) : (c += 1) setBit(rows[c * words ..][0..words], @intCast(x));
        };
        const meets = try w.alloc(u64, n * words);
        @memset(meets, 0);
        for (sets, 0..) |s, x| for (s) |r| {
            var c = classIn(cuts, r.lo);
            while (c < cuts.len and cuts[c] <= r.hi) : (c += 1) {
                for (meets[x * words ..][0..words], rows[c * words ..][0..words]) |*m, y| m.* |= y;
            }
        };
        return .{ .cuts = cuts, .rows = rows, .meets = meets };
    }
};

/// The last class that starts at or before `cp` (the first starts at 0).
fn classIn(cuts: []const u32, cp: u32) usize {
    var lo: usize = 0;
    var hi: usize = cuts.len;
    while (hi - lo > 1) {
        const mid = lo + (hi - lo) / 2;
        if (cuts[mid] <= cp) lo = mid else hi = mid;
    }
    return lo;
}

/// The masked pair search of rules.md §9.6, note 3: null when two paths
/// through different states read one text and both can end there; else, for
/// each position, the row of those that some text reaches together with it.
/// Each `(x, q)` row is taken once (`taken[q]`), each pair found once
/// (`seen`): at most `2(P + 1)²` row operations, each on the words that a
/// row of targets has bits in only. The steps, a pair or an `x` taken each,
/// are counted a few thousand at a time.
fn pairSearch(w: Allocator, steps: *Steps, n: u32, words: usize, targets: []const u64, extents: []const Extent, row_of: []const u32, final: []const bool, meets: []const u64) Error!?[]const u64 {
    const taken = try w.alloc(u64, @as(usize, n) * words);
    @memset(taken, 0);
    const seen = try w.alloc(u64, @as(usize, n) * words);
    @memset(seen, 0);
    const Pair = struct { p: u32, q: u32 };
    var work: std.ArrayList(Pair) = .empty;
    try work.append(w, .{ .p = 0, .q = 0 });
    var taking: usize = 0;
    while (work.pop()) |pr| {
        taking += 1;
        if (taking >= 4096) {
            try steps.take(taking);
            taking = 0;
        }
        const sp = extents[row_of[pr.p]];
        const sq = extents[row_of[pr.q]];
        if (sp.from >= sp.to or sq.from >= sq.to) continue;
        const tp = targets[row_of[pr.p] * words ..][sp.from..sp.to];
        const tq = targets[row_of[pr.q] * words ..][sq.from..sq.to];
        // Two paths in different states with a target in common meet.
        const from = @max(sp.from, sq.from);
        const to = @min(sp.to, sq.to);
        if (pr.p != pr.q and from < to) {
            for (tp[from - sp.from .. to - sp.from], tq[from - sq.from .. to - sq.from]) |x, y| if (x & y != 0) return null;
        }
        const taken_q = taken[@as(usize, pr.q) * words ..][sp.from..sp.to];
        for (tp, taken_q, sp.from..) |ts, *done, wi| {
            var xs = ts & ~done.*;
            done.* |= xs;
            taking += @popCount(xs);
            while (xs != 0) {
                const x: u32 = @intCast(wi * 64 + @ctz(xs));
                xs &= xs - 1;
                const seen_x = seen[@as(usize, x) * words ..][sq.from..sq.to];
                const meets_x = meets[@as(usize, x) * words ..][sq.from..sq.to];
                for (tq, seen_x, meets_x, sq.from..) |ty, *had, my, wj| {
                    var ys = ty & my & ~had.*;
                    had.* |= ys;
                    while (ys != 0) {
                        const y: u32 = @intCast(wj * 64 + @ctz(ys));
                        ys &= ys - 1;
                        setBit(seen[@as(usize, y) * words ..][0..words], x);
                        if (x != y and final[x] and final[y]) return null;
                        try work.append(w, .{ .p = x, .q = y });
                    }
                }
            }
        }
    }
    try steps.take(taking);
    return seen;
}

/// The width (rules.md §7.5): the degeneracy of the graph of the positions
/// that are live together, plus 1. The positions wait in lists by how many
/// neighbours they have left.
fn width(w: Allocator, steps: *Steps, n: u32, words: usize, seen: []const u64) Error!u32 {
    const left = try w.alloc(u32, n);
    const prev = try w.alloc(u32, n);
    const next = try w.alloc(u32, n);
    const head = try w.alloc(u32, n);
    @memset(head, 0);
    const gone = try w.alloc(bool, n);
    @memset(gone, false);
    const List = struct {
        fn push(h: []u32, nx: []u32, pv: []u32, d: u32, x: u32) void {
            nx[x] = h[d];
            pv[x] = 0;
            if (h[d] != 0) pv[h[d]] = x;
            h[d] = x;
        }
        fn remove(h: []u32, nx: []u32, pv: []u32, d: u32, x: u32) void {
            if (pv[x] != 0) nx[pv[x]] = nx[x] else h[d] = nx[x];
            if (nx[x] != 0) pv[nx[x]] = pv[x];
        }
    };
    for (1..n) |x| {
        var c: u32 = 0;
        for (seen[x * words ..][0..words]) |bits| c += @popCount(bits);
        // A position is among its own (one path, taken twice).
        const own = seen[x * words + x / 64] >> @intCast(x % 64) & 1;
        left[x] = c - @as(u32, @intCast(own));
        try steps.take(1 + left[x]);
        List.push(head, next, prev, left[x], @intCast(x));
    }
    var most: u32 = 0;
    var least: u32 = 0;
    for (1..n) |_| {
        while (head[least] == 0) least += 1;
        const x = head[least];
        List.remove(head, next, prev, least, x);
        gone[x] = true;
        most = @max(most, least);
        var it: Bits = .of(seen[x * words ..][0..words]);
        while (it.next()) |y| {
            if (gone[y]) continue;
            List.remove(head, next, prev, left[y], y);
            left[y] -= 1;
            List.push(head, next, prev, left[y], y);
        }
        least -|= 1;
    }
    return most + 1;
}

/// Whether every text accepted is a tag (rules.md §4.3): each position can
/// be reached, and a final one from it.
fn onlyTags(nodes: []const XNode, before: []const u32, targets: []const u64, row_of: []const u32, final: []const bool, words: usize, later: []u64) bool {
    if (final[0]) return false;
    for (row_of[1..]) |r| for (later, targets[r * words ..][0..words]) |*x, y| {
        x.* |= y;
    };
    const start = targets[row_of[0] * words ..][0..words];
    for (nodes, 0..) |*node, i| {
        const one = [1]Range{.{ .lo = if (node.* == .char) node.char else 0, .hi = if (node.* == .char) node.char else 0 }};
        const set: CharSet = switch (node.*) {
            .atom => |s| s,
            .char => .{ .ranges = &one },
            else => continue,
        };
        const p = before[i + 1];
        const bit = @as(u64, 1) << @intCast(p % 64);
        if (start[p / 64] & bit != 0 and !set.subsetOf(builtin.upper)) return false;
        if (later[p / 64] & bit != 0 and !set.subsetOf(builtin.tag_chars)) return false;
    }
    return true;
}

// ── matching ─────────────────────────────────────────────────

pub const Automaton = struct {
    /// The words of a row.
    words: usize,
    /// The row of each state's targets in `targets`.
    row_of: []const u32,
    targets: []const u64,
    /// The words of each row of targets that have bits.
    extents: []const Extent,
    final: []const bool,
    /// Class c is the code points from `cuts[c]` up to `cuts[c + 1]`;
    /// `classes` has the row of the positions that read each.
    cuts: []const u32,
    classes: []const u64,
    ascii_class: [128]u8,
    /// For each row and ASCII character, the one target: 0 for none,
    /// `several` for more.
    ascii: []const u16,
    /// The zone of each position; empty when no tag's text is needed.
    zone: []const u32 = &.{},
    zone_count: u32 = 0,
    /// The needed tags, by number.
    spots: []const ?Spot = &.{},

    const several = std.math.maxInt(u16);

    /// Where a tag stands: the positions from `lo` up to `hi`.
    pub const Spot = struct {
        lo: u32,
        hi: u32,
        /// When it may read the empty text: the parts around it, inside
        /// out, as far as they do too.
        around: []const Around,
        /// Whether those reach the whole pattern.
        whole: bool,
    };

    /// A part around a tag. When it is the innermost that read a character,
    /// the tag took part if it is a sequence (`takes`); in an alternative,
    /// another branch was read.
    pub const Around = struct { lo: u32, hi: u32, takes: bool };

    /// The text a tag read, by bytes, and its characters.
    pub const Span = struct { start: usize, end: usize, chars: usize };

    /// The most positions live at once in a pattern that a rule may use
    /// (rules.md §7.5: twice the width is at most 64 steps).
    pub const max_live = 32;

    fn classOf(a: *const Automaton, cp: u32) usize {
        return classIn(a.cuts, cp);
    }

    fn fillAscii(a: *Automaton, out: Allocator) Allocator.Error!void {
        const rows = a.targets.len / a.words;
        const table = try out.alloc(u16, rows * 128);
        for (0..rows) |r| {
            const part = a.extents[r];
            const row = a.targets[r * a.words ..][part.from..part.to];
            var last: u32 = std.math.maxInt(u32);
            var to: u16 = 0;
            for (a.ascii_class, table[r * 128 ..][0..128]) |c, *t| {
                if (c != last) {
                    last = c;
                    to = 0;
                    for (row, a.classes[c * a.words ..][part.from..part.to], part.from..) |x, y, i| {
                        const z = x & y;
                        if (z == 0) continue;
                        to = if (to != 0 or z & (z - 1) != 0) several else @intCast(i * 64 + @ctz(z));
                    }
                }
                t.* = to;
            }
        }
        a.ascii = table;
    }

    /// Where a path entered a zone: the position, and the place in the
    /// text. Paths share what they have in common.
    const Step = struct { before: u32, position: u32, at: usize, chars: usize };

    /// The path of a match, for `span`.
    pub const Trail = struct {
        steps: std.ArrayList(Step) = .empty,
        /// The zones entered, in order (`Trail.finish`).
        visits: []Step = &.{},
        /// `visits` is memory of its own, not a part of `steps`.
        owned: bool = false,
        end: usize = 0,
        chars: usize = 0,

        /// Follows the accepted path back.
        fn finish(t: *Trail, gpa: Allocator, last: u32, end: usize, chars: usize) Allocator.Error!void {
            t.end = end;
            t.chars = chars;
            var n: usize = 0;
            var s = last;
            while (s != 0) : (s = t.steps.items[s].before) n += 1;
            // Every step is on the path, in order: there was no other.
            if (n + 1 == t.steps.items.len) {
                t.visits = t.steps.items[1..];
                return;
            }
            t.owned = true;
            t.visits = try gpa.alloc(Step, n);
            s = last;
            while (s != 0) : (s = t.steps.items[s].before) {
                n -= 1;
                t.visits[n] = t.steps.items[s];
            }
        }

        /// Drops the steps that are on none of the paths `live`. A step comes
        /// after the one before it, so two passes do.
        fn compact(t: *Trail, gpa: Allocator, live: []Path) Allocator.Error!void {
            const steps = t.steps.items;
            const to = try gpa.alloc(u32, steps.len);
            defer gpa.free(to);
            @memset(to, 0);
            for (live) |path| to[path.step] = 1;
            var i = steps.len;
            while (i > 1) {
                i -= 1;
                if (to[i] != 0) to[steps[i].before] = 1;
            }
            var kept: u32 = 1;
            to[0] = 0;
            for (steps[1..], to[1..]) |step, *o| if (o.* != 0) {
                o.* = kept;
                steps[kept] = step;
                steps[kept].before = to[step.before];
                kept += 1;
            };
            t.steps.shrinkRetainingCapacity(kept);
            for (live) |*path| path.step = to[path.step];
        }

        /// The place where visit `i` starts, or the end of the text.
        fn placeOf(t: *const Trail, i: usize) struct { at: usize, chars: usize } {
            if (i == t.visits.len) return .{ .at = t.end, .chars = t.chars };
            return .{ .at = t.visits[i].at, .chars = t.visits[i].chars };
        }

        pub fn deinit(t: *Trail, gpa: Allocator) void {
            if (t.owned) gpa.free(t.visits);
            t.steps.deinit(gpa);
        }
    };

    /// Whether the pattern accepts `text` (valid UTF-8), read once, with at
    /// most one path for each live position. The trail is kept in `gpa`'s
    /// memory when tags are needed.
    pub fn match(a: *const Automaton, gpa: Allocator, text: []const u8, trail: *Trail) Allocator.Error!bool {
        const tracks = a.zone.len > 0;
        if (tracks) {
            // One path enters each zone once.
            try trail.steps.ensureTotalCapacityPrecise(gpa, @min(a.zone_count, text.len + 1));
            trail.steps.appendAssumeCapacity(.{ .before = 0, .position = 0, .at = 0, .chars = 0 });
        }
        // While one position is live and each character leads to one.
        var path: Path = .{ .state = 0, .step = 0 };
        for (text, 0..) |c, i| {
            const to = if (c < 128) a.ascii[@as(usize, a.row_of[path.state]) * 128 + c] else several;
            if (to == several) return a.matchMany(gpa, text, trail, path, i);
            if (to == 0) return false;
            if (tracks and a.zone[to] != a.zone[path.state]) try a.enter(gpa, trail, &path.step, to, i, i);
            path.state = to;
        }
        if (!a.final[path.state]) return false;
        if (tracks) try trail.finish(gpa, path.step, text.len, text.len);
        return true;
    }

    const Path = struct { state: u32, step: u32 };

    /// `match` from byte `from` on, with any number of live positions; the
    /// text before is ASCII, read by one path.
    noinline fn matchMany(a: *const Automaton, gpa: Allocator, text: []const u8, trail: *Trail, first: Path, from: usize) Allocator.Error!bool {
        const tracks = a.zone.len > 0;
        var live: [max_live]Path = undefined;
        var next: [max_live]Path = undefined;
        var count: usize = 1;
        live[0] = first;
        // The steps of paths that ended are dropped now and then: each live
        // path has one for each zone at most, whatever the text's length.
        var most_steps: usize = 1024;
        var i = from;
        var chars = from;
        while (i < text.len) : (chars += 1) {
            const c = text[i];
            const len = std.unicode.utf8ByteSequenceLength(c) catch unreachable;
            const class = if (c < 128) a.ascii_class[c] else a.classOf(std.unicode.utf8Decode(text[i..][0..len]) catch unreachable);
            const reads = a.classes[class * a.words ..][0..a.words];
            var found: usize = 0;
            for (live[0..count]) |path| {
                if (c < 128) {
                    const to = a.ascii[@as(usize, a.row_of[path.state]) * 128 + c];
                    if (to == 0) continue;
                    if (to != several) {
                        var step = path.step;
                        if (tracks and a.zone[to] != a.zone[path.state]) try a.enter(gpa, trail, &step, to, i, chars);
                        next[found] = .{ .state = to, .step = step };
                        found += 1;
                        continue;
                    }
                }
                const r = a.row_of[path.state];
                const part = a.extents[r];
                for (a.targets[r * a.words ..][part.from..part.to], reads[part.from..part.to], part.from..) |x, y, wi| {
                    var bits = x & y;
                    while (bits != 0) : (bits &= bits - 1) {
                        const to: u32 = @intCast(wi * 64 + @ctz(bits));
                        var step = path.step;
                        if (tracks and a.zone[to] != a.zone[path.state]) try a.enter(gpa, trail, &step, to, i, chars);
                        next[found] = .{ .state = to, .step = step };
                        found += 1;
                    }
                }
            }
            if (found == 0) return false;
            @memcpy(live[0..found], next[0..found]);
            count = found;
            i += len;
            if (trail.steps.items.len > most_steps) {
                try trail.compact(gpa, live[0..count]);
                most_steps = @max(most_steps, 2 * trail.steps.items.len);
            }
        }
        for (live[0..count]) |path| if (a.final[path.state]) {
            if (tracks) try trail.finish(gpa, path.step, text.len, chars);
            return true;
        };
        return false;
    }

    fn enter(_: *const Automaton, gpa: Allocator, trail: *Trail, step: *u32, to: u32, at: usize, chars: usize) Allocator.Error!void {
        const id: u32 = @intCast(trail.steps.items.len);
        try trail.steps.append(gpa, .{ .before = step.*, .position = to, .at = at, .chars = chars });
        step.* = id;
    }

    /// What tag `t` read, or null when it took no part.
    pub fn span(a: *const Automaton, trail: *const Trail, t: usize) ?Span {
        const spot = a.spots[t].?;
        const visits = trail.visits;
        // The visits before the tag's positions, and those before their end.
        const from = visitsBelow(visits, spot.lo);
        const to = visitsBelow(visits, spot.hi);
        const start = trail.placeOf(from);
        if (from < to) {
            const end = trail.placeOf(to);
            return .{ .start = start.at, .end = end.at, .chars = end.chars - start.chars };
        }
        if (visits.len == 0) return if (spot.whole) .{ .start = 0, .end = 0, .chars = 0 } else null;
        // It read nothing: the innermost part around it that read a
        // character has one just before or just after the tag.
        var lo: usize = 0;
        var hi: usize = spot.around.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            const x = spot.around[mid];
            const reads = (from > 0 and visits[from - 1].position >= x.lo) or (from < visits.len and visits[from].position < x.hi);
            if (reads) hi = mid else lo = mid + 1;
        }
        if (lo == spot.around.len or !spot.around[lo].takes) return null;
        return .{ .start = start.at, .end = start.at, .chars = 0 };
    }

    fn visitsBelow(visits: []const Step, position: u32) usize {
        var lo: usize = 0;
        var hi: usize = visits.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            if (visits[mid].position < position) lo = mid + 1 else hi = mid;
        }
        return lo;
    }
};

// ── tests ────────────────────────────────────────────────────

const testing = std.testing;

fn build(b: *Builder, out: Allocator, root: u32) !?Builder.Finished {
    const needed = try out.alloc(bool, b.tags.items.len);
    @memset(needed, true);
    return b.finish(out, root, needed);
}

test "readings: ambiguous and not" {
    const gpa = testing.allocator;
    var steps: Steps = .{};
    var out_state = std.heap.ArenaAllocator.init(gpa);
    defer out_state.deinit();
    const out = out_state.allocator();
    // "a"* "a"*: ambiguous.
    {
        var b = Builder.init(gpa, &steps);
        defer b.deinit();
        const x = try b.star(try b.char('a'));
        const y = try b.star(try b.char('a'));
        try testing.expect((try build(&b, out, try b.seqOf(&.{ x, y }))) == null);
    }
    // digit* digit: unambiguous.
    {
        var b = Builder.init(gpa, &steps);
        defer b.deinit();
        const x = try b.star(try b.atom(builtin.digit));
        const y = try b.atom(builtin.digit);
        const f = (try build(&b, out, try b.seqOf(&.{ x, y }))).?;
        try testing.expectEqual(2, f.width);
        var trail: Automaton.Trail = .{};
        try testing.expect(try f.automaton.match(gpa, "123", &trail));
        try testing.expect(!try f.automaton.match(gpa, "", &trail));
        try testing.expect(!try f.automaton.match(gpa, "12a", &trail));
    }
}

test "a long text with many live paths keeps few steps" {
    const gpa = testing.allocator;
    var steps: Steps = .{};
    var out_state = std.heap.ArenaAllocator.init(gpa);
    defer out_state.deinit();
    // c* {x0: "a"} {x1: c} … {x7: c}, with c = "a" | "b"
    var b = Builder.init(gpa, &steps);
    defer b.deinit();
    const c: CharSet = .{ .ranges = &.{.{ .lo = 'a', .hi = 'b' }} };
    var parts: [9]u32 = undefined;
    parts[0] = try b.star(try b.atom(c));
    for (parts[1..], 0..) |*p, i| p.* = try b.tag(if (i == 0) try b.char('a') else try b.atom(c), .{ .capture = .{ .range = null, .top = null } });
    const f = (try build(&b, out_state.allocator(), try b.seqOf(&parts))).?;
    const start: [10_000]u8 = @splat('a');
    const text = start ++ "abbbbbbb";
    var trail: Automaton.Trail = .{};
    defer trail.deinit(gpa);
    try testing.expect(try f.automaton.match(gpa, text, &trail));
    try testing.expect(trail.steps.capacity < 4096);
    for (0..8) |t| {
        const got = f.automaton.span(&trail, t).?;
        try testing.expectEqual(text.len - 8 + t, got.start);
        try testing.expectEqual(1, got.end - got.start);
    }
}

test "the text of a tag, also one that reads nothing" {
    const gpa = testing.allocator;
    var steps: Steps = .{};
    var out_state = std.heap.ArenaAllocator.init(gpa);
    defer out_state.deinit();
    const out = out_state.allocator();
    // ("a" {x: "é"*} "b" | "c") ({y: ""} "d")? {z: ""}
    var b = Builder.init(gpa, &steps);
    defer b.deinit();
    const tag: Tag = .{ .capture = .{ .range = null, .top = null } };
    const a = try b.char('a');
    const x = try b.tag(try b.star(try b.char('é')), tag);
    const ab = try b.seqOf(&.{ a, x, try b.char('b') });
    const alt = try b.altOf(&.{ ab, try b.char('c') });
    const y = try b.tag(try b.empty(), tag);
    const opt = try b.opt(try b.seqOf(&.{ y, try b.char('d') }));
    const z = try b.tag(try b.empty(), tag);
    const f = (try build(&b, out, try b.seqOf(&.{ alt, opt, z }))).?;
    const Case = struct { text: []const u8, spans: [3]?[3]usize };
    for ([_]Case{
        .{ .text = "aééb", .spans = .{ .{ 1, 5, 2 }, null, .{ 6, 6, 0 } } },
        .{ .text = "ab", .spans = .{ .{ 1, 1, 0 }, null, .{ 2, 2, 0 } } },
        .{ .text = "c", .spans = .{ null, null, .{ 1, 1, 0 } } },
        .{ .text = "abd", .spans = .{ .{ 1, 1, 0 }, .{ 2, 2, 0 }, .{ 3, 3, 0 } } },
    }) |c| {
        var trail: Automaton.Trail = .{};
        defer trail.deinit(gpa);
        try testing.expect(try f.automaton.match(gpa, c.text, &trail));
        for (c.spans, 0..) |want, t| {
            const got = f.automaton.span(&trail, t);
            try testing.expectEqual(want == null, got == null);
            if (want) |s| try testing.expectEqual(s, [3]usize{ got.?.start, got.?.end, got.?.chars });
        }
    }
}
