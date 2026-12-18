//! Position automata of patterns (rules.md §5.5): Glushkov's construction
//! with the tags of captures and of named patterns with conditions crossed
//! on its edges, the exact ambiguity check, and the one-pass matcher of
//! §9.2 and §9.6.
//!
//! States are the start (0) and the positions (1…n). An edge is a source, a
//! target and the sequence of tag events crossed between them; a state may
//! be final with a sequence of its own. A pattern is ambiguous when some
//! text has two readings (§5.5): two tag sequences for one edge or one
//! node's empty text, a star or option around a reading of the empty text
//! with tags, or two paths through different states that read one text, as
//! the masked pair search finds.
//!
//! Loading follows §9.6: the expansion is a tree (`XNode`); bottom up, each
//! node's empty reading and first positions (rows of bits, with one tag
//! sequence per position where the pattern has tags); top down, what may
//! follow each node's end, so that each edge is built once; the rows of the
//! positions whose sets meet, from the classes the alphabet is cut into;
//! and the pair search with its masks. All of it is `O(N + P² + P × R)`
//! operations on rows of `P + 1` bits, within the load cost of §7.8.
//!
//! A rule's automata are matched through their states cached as one
//! deterministic automaton (`Dfa`), built when the rule is loaded and
//! bounded; past its bounds, the automaton is simulated (§9.6).

const std = @import("std");
const Allocator = std.mem.Allocator;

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

    pub fn intersects(a: CharSet, b: CharSet) bool {
        var i: usize = 0;
        var j: usize = 0;
        while (i < a.ranges.len and j < b.ranges.len) {
            const x = a.ranges[i];
            const y = b.ranges[j];
            if (x.hi < y.lo) {
                i += 1;
            } else if (y.hi < x.lo) {
                j += 1;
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

    /// The ASCII members as a bit mask.
    pub fn asciiMask(s: CharSet) u128 {
        var m: u128 = 0;
        for (s.ranges) |r| {
            if (r.lo > 127) break;
            var c: u21 = r.lo;
            while (c <= @min(r.hi, 127)) : (c += 1) m |= @as(u128, 1) << @intCast(c);
        }
        return m;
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

/// A tag of a pattern's expansion: a capture, or the marker around a use of
/// a named pattern with conditions. Tags are numbered in post-order (inner
/// before outer, left before right), the order of §9.2's checks.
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

/// Tag events: `2·tag` opens a tag, `2·tag + 1` closes it.
pub const Event = u16;

// ── building ─────────────────────────────────────────────────

/// A node of a pattern's expansion (rules.md §5.5) as the builder holds
/// it: its children come before it, and its subtree is a run of nodes that
/// ends with it.
pub const XNode = union(enum) {
    /// A position: one character of the set.
    atom: CharSet,
    /// The empty text.
    empty,
    seq: []const u32,
    alt: []const u32,
    opt: u32,
    star: u32,
    /// The tag `tags[tag]` around its child.
    tag: struct { child: u32, tag: u16 },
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
/// (`finish`) as rules.md §9.6 bounds it: a few row operations per node for
/// the edges, the rows of the positions whose sets meet, and the masked
/// pair search, `O(N + P² + P × R)` operations on rows of `P + 1` bits.
pub const Builder = struct {
    gpa: Allocator,
    /// Holds the nodes' lists.
    scratch: std.heap.ArenaAllocator,
    nodes: std.ArrayList(XNode) = .empty,
    /// The first node of each node's subtree.
    lo: std.ArrayList(u32) = .empty,
    seqs: std.ArrayList([]const Event) = .empty,
    seq_index: std.StringHashMapUnmanaged(u32) = .empty,
    tags: std.ArrayList(Tag) = .empty,

    pub fn init(gpa: Allocator) Allocator.Error!Builder {
        var b: Builder = .{ .gpa = gpa, .scratch = .init(gpa) };
        _ = try b.intern(&.{});
        return b;
    }

    pub fn deinit(b: *Builder) void {
        b.nodes.deinit(b.gpa);
        b.lo.deinit(b.gpa);
        b.seqs.deinit(b.gpa);
        b.seq_index.deinit(b.gpa);
        b.tags.deinit(b.gpa);
        b.scratch.deinit();
    }

    fn arena(b: *Builder) Allocator {
        return b.scratch.allocator();
    }

    /// The empty sequence is 0.
    pub fn intern(b: *Builder, events: []const Event) Allocator.Error!u32 {
        const key = std.mem.sliceAsBytes(events);
        if (b.seq_index.get(key)) |id| return id;
        const copy = try b.arena().dupe(Event, events);
        const id: u32 = @intCast(b.seqs.items.len);
        try b.seqs.append(b.gpa, copy);
        try b.seq_index.put(b.gpa, std.mem.sliceAsBytes(copy), id);
        return id;
    }

    fn concat(b: *Builder, x: u32, y: u32) Allocator.Error!u32 {
        if (x == 0) return y;
        if (y == 0) return x;
        const a = b.seqs.items[x];
        const c = b.seqs.items[y];
        const buf = try b.gpa.alloc(Event, a.len + c.len);
        defer b.gpa.free(buf);
        @memcpy(buf[0..a.len], a);
        @memcpy(buf[a.len..], c);
        return b.intern(buf);
    }

    fn around(b: *Builder, open: Event, x: u32, close_ev: Event) Allocator.Error!u32 {
        const a = b.seqs.items[x];
        const buf = try b.gpa.alloc(Event, a.len + 2);
        defer b.gpa.free(buf);
        buf[0] = open;
        @memcpy(buf[1 .. a.len + 1], a);
        buf[a.len + 1] = close_ev;
        return b.intern(buf);
    }

    fn add(b: *Builder, node: XNode, lo: u32) Allocator.Error!u32 {
        const i: u32 = @intCast(b.nodes.items.len);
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
    fn addNode(b: *Builder, node: XNode) Allocator.Error!u32 {
        const lo = switch (node) {
            .atom, .empty => std.math.maxInt(u32),
            .seq, .alt => |ps| b.loOf(ps),
            .opt, .star => |c| b.lo.items[c],
            .tag => |t| b.lo.items[t.child],
        };
        return b.add(node, lo);
    }

    /// The empty text.
    pub fn empty(b: *Builder) Allocator.Error!u32 {
        return b.addNode(.empty);
    }

    /// One position reading a character of `set`.
    pub fn atom(b: *Builder, set: CharSet) Allocator.Error!u32 {
        return b.addNode(.{ .atom = set });
    }

    /// The parts one after the other.
    pub fn seqOf(b: *Builder, parts: []const u32) Allocator.Error!u32 {
        if (parts.len == 0) return b.empty();
        if (parts.len == 1) return parts[0];
        return b.addNode(.{ .seq = try b.arena().dupe(u32, parts) });
    }

    /// One of the parts (at least one).
    pub fn altOf(b: *Builder, parts: []const u32) Allocator.Error!u32 {
        if (parts.len == 1) return parts[0];
        return b.addNode(.{ .alt = try b.arena().dupe(u32, parts) });
    }

    pub fn seq(b: *Builder, x: u32, y: u32) Allocator.Error!u32 {
        return b.seqOf(&.{ x, y });
    }

    pub fn alt(b: *Builder, x: u32, y: u32) Allocator.Error!u32 {
        return b.altOf(&.{ x, y });
    }

    pub fn opt(b: *Builder, x: u32) Allocator.Error!u32 {
        return b.addNode(.{ .opt = x });
    }

    pub fn star(b: *Builder, x: u32) Allocator.Error!u32 {
        return b.addNode(.{ .star = x });
    }

    /// A new tag around x.
    pub fn tag(b: *Builder, x: u32, t: Tag) Allocator.Error!u32 {
        const id: u16 = @intCast(b.tags.items.len);
        try b.tags.append(b.gpa, t);
        return b.addNode(.{ .tag = .{ .child = x, .tag = id } });
    }

    /// `node` with its children moved by `shift` and its tag by `tag_base`.
    fn shifted(b: *Builder, node: XNode, shift: u32, tag_base: u32) Allocator.Error!XNode {
        const S = struct {
            fn all(a: Allocator, ps: []const u32, by: u32) Allocator.Error![]const u32 {
                const out = try a.alloc(u32, ps.len);
                for (ps, out) |p, *o| o.* = p + by;
                return out;
            }
        };
        return switch (node) {
            .atom, .empty => node,
            .seq => |ps| .{ .seq = try S.all(b.arena(), ps, shift) },
            .alt => |ps| .{ .alt = try S.all(b.arena(), ps, shift) },
            .opt => |c| .{ .opt = c + shift },
            .star => |c| .{ .star = c + shift },
            .tag => |t| .{ .tag = .{ .child = t.child + shift, .tag = @intCast(t.tag + tag_base) } },
        };
    }

    pub fn tagCount(b: *const Builder) u32 {
        return @intCast(b.tags.items.len);
    }

    /// A copy of the subtree of x with fresh positions (a repetition's
    /// copy: x has no tags, rules.md §5.4).
    pub fn clone(b: *Builder, x: u32) Allocator.Error!u32 {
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
    pub fn instantiate(b: *Builder, t: *const Template) Allocator.Error!struct { u32, u32 } {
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

    /// The automaton whose expansion is `root`, into `out`; null when the
    /// pattern is ambiguous.
    ///
    /// The method of rules.md §9.6: bottom up, each node's empty reading (at
    /// most one: a second is an ambiguity) and the row of its first
    /// positions, each with its one tag sequence; then top down, each
    /// node's row of the positions that may follow its end (`after`), with
    /// the flag of the end of the text, so that each edge is built once;
    /// the rows of the positions whose sets meet (`meetsRows`); and the
    /// masked pair search (`pairSearch`). A tag sequence is kept only where
    /// the pattern has tags (a pattern without them has none to keep).
    pub fn finish(b: *Builder, out: Allocator, root: u32) Allocator.Error!?Automaton {
        std.debug.assert(root + 1 == b.nodes.items.len and b.lo.items[root] == 0);
        var work_state = std.heap.ArenaAllocator.init(b.gpa);
        defer work_state.deinit();
        const w = work_state.allocator();
        const nodes = b.nodes.items;
        const count = nodes.len;
        // The positions: the atoms, numbered from 1 in the order of the
        // nodes; state 0 is the start.
        const pos = try w.alloc(u32, count);
        var sets: std.ArrayList(CharSet) = .empty;
        try sets.append(w, .{ .ranges = &.{} });
        for (nodes, pos) |node, *p| {
            p.* = 0;
            if (node == .atom) {
                try sets.append(w, node.atom);
                p.* = @intCast(sets.items.len - 1);
            }
        }
        const n: u32 = @intCast(sets.items.len);
        var d: Down = .{ .b = b, .w = w, .n = n, .words = (n + 63) / 64 };
        d.zero = try d.row();
        // How many positions come before each node: a subtree's are a run.
        const before = try w.alloc(u32, count + 1);
        before[0] = 0;
        for (nodes, 0..) |node, i| before[i + 1] = before[i] + @intFromBool(node == .atom);

        // ── bottom up: empty readings and first positions ──
        const emp = try w.alloc(u32, count);
        const first = try w.alloc([]const u64, count);
        const fseq = try w.alloc(?[]const u32, count);
        for (nodes, 0..) |node, i| {
            fseq[i] = null;
            switch (node) {
                .atom => {
                    const r = try d.row();
                    setBit(r, pos[i]);
                    first[i] = r;
                    emp[i] = none;
                },
                .empty => {
                    first[i] = d.zero;
                    emp[i] = 0;
                },
                .seq => |parts| {
                    const r = try d.row();
                    var seqs: ?[]u32 = null;
                    var prefix: u32 = 0;
                    var nullable = true;
                    for (parts) |q| {
                        orInto(r, first[q]);
                        if (fseq[q] != null or prefix != 0) {
                            const arr = seqs orelse try d.seqArray(null);
                            seqs = arr;
                            var it: Bits = .{ .row = first[q] };
                            while (it.next()) |p| arr[p] = try b.concat(prefix, if (fseq[q]) |f| f[p] else 0);
                        }
                        if (emp[q] == none) {
                            nullable = false;
                            break;
                        }
                        prefix = try b.concat(prefix, emp[q]);
                    }
                    first[i] = r;
                    fseq[i] = seqs;
                    emp[i] = if (nullable) prefix else none;
                },
                .alt => |parts| {
                    const r = try d.row();
                    var seqs: ?[]u32 = null;
                    var e: u32 = none;
                    for (parts) |q| {
                        orInto(r, first[q]);
                        if (fseq[q]) |f| {
                            const arr = seqs orelse try d.seqArray(null);
                            seqs = arr;
                            var it: Bits = .{ .row = first[q] };
                            while (it.next()) |p| arr[p] = f[p];
                        }
                        // Two readings of the empty text with different tags.
                        if (emp[q] != none) {
                            if (e == none) {
                                e = emp[q];
                            } else if (e != emp[q]) d.ambiguous = true;
                        }
                    }
                    first[i] = r;
                    fseq[i] = seqs;
                    emp[i] = e;
                },
                // An empty reading with tags, optional or repeated: two (or
                // infinitely many) readings.
                .opt, .star => |c| {
                    if (emp[c] != none and emp[c] != 0) d.ambiguous = true;
                    first[i] = first[c];
                    fseq[i] = fseq[c];
                    emp[i] = 0;
                },
                .tag => |t| {
                    const open = try b.intern(&.{@as(Event, 2 * t.tag)});
                    const arr = try d.seqArray(null);
                    var it: Bits = .{ .row = first[t.child] };
                    while (it.next()) |p| arr[p] = try b.concat(open, if (fseq[t.child]) |f| f[p] else 0);
                    first[i] = first[t.child];
                    fseq[i] = arr;
                    emp[i] = if (emp[t.child] != none) try b.around(2 * t.tag, emp[t.child], 2 * t.tag + 1) else none;
                },
            }
        }
        if (d.ambiguous) return null;

        // ── top down: what follows each node's end ──
        const targets = try w.alloc(*const After, n);
        const Task = union(enum) {
            visit: struct { node: u32, after: *const After },
            /// The parts of a sequence from `i` down, `after` following part i.
            rest: struct { node: u32, i: u32, after: *const After },
        };
        var stack: std.ArrayList(Task) = .empty;
        const end_only = try w.create(After);
        end_only.* = .{ .row = d.zero, .seqs = null, .end = 0 };
        try stack.append(w, .{ .visit = .{ .node = root, .after = end_only } });
        while (stack.pop()) |task| switch (task) {
            .visit => |v| switch (nodes[v.node]) {
                .atom => targets[pos[v.node]] = v.after,
                .empty => {},
                .alt => |parts| for (parts) |q| try stack.append(w, .{ .visit = .{ .node = q, .after = v.after } }),
                .opt => |c| try stack.append(w, .{ .visit = .{ .node = c, .after = v.after } }),
                .star => |c| try stack.append(w, .{ .visit = .{ .node = c, .after = try d.join(first[c], fseq[c], v.after) } }),
                .tag => |t| {
                    const close_seq = try b.intern(&.{@as(Event, 2 * t.tag + 1)});
                    try stack.append(w, .{ .visit = .{ .node = t.child, .after = try d.prefixed(close_seq, v.after) } });
                },
                .seq => |parts| try stack.append(w, .{ .rest = .{ .node = v.node, .i = @intCast(parts.len - 1), .after = v.after } }),
            },
            .rest => |r| {
                const q = nodes[r.node].seq[r.i];
                if (r.i > 0) {
                    // What follows the part before: q's first positions,
                    // and when q reads the empty text, what follows q.
                    const next: *const After = if (emp[q] == none) blk: {
                        const a = try w.create(After);
                        a.* = .{ .row = first[q], .seqs = fseq[q], .end = none };
                        break :blk a;
                    } else try d.join(first[q], fseq[q], try d.prefixed(emp[q], r.after));
                    try stack.append(w, .{ .rest = .{ .node = r.node, .i = r.i - 1, .after = next } });
                }
                if (before[q + 1] > before[b.lo.items[q]]) try stack.append(w, .{ .visit = .{ .node = q, .after = r.after } });
            },
        };
        if (d.ambiguous) return null;

        // ── the automaton ──
        // Out-edges by source: the start's are the first positions of the
        // whole pattern, a position's those that may follow it.
        const rows = try w.alloc([]const u64, n);
        rows[0] = first[root];
        var s: u32 = 1;
        while (s < n) : (s += 1) rows[s] = targets[s].row;
        const counts = try out.alloc(u32, n + 1);
        counts[0] = 0;
        for (rows, 0..) |row_s, k| counts[k + 1] = counts[k] + popCount(row_s);
        const edges = try out.alloc(Out, counts[n]);
        const final = try out.alloc(u32, n);
        for (rows, 0..) |row_s, k| {
            const seqs_of: ?[]const u32 = if (k == 0) fseq[root] else targets[k].seqs;
            var at = counts[k];
            var it: Bits = .{ .row = row_s };
            while (it.next()) |p| {
                edges[at] = .{ .to = p, .seq = if (seqs_of) |f| f[p] else 0 };
                at += 1;
            }
            const end = if (k == 0) emp[root] else targets[k].end;
            final[k] = if (end == none) 0 else end + 1;
        }
        const set_list = try out.dupe(CharSet, sets.items);
        const ascii = try out.alloc(u128, n);
        for (set_list, ascii) |cs, *m| m.* = cs.asciiMask();
        const seqs = try out.alloc([]const Event, b.seqs.items.len);
        for (b.seqs.items, seqs) |sq, *o| o.* = try out.dupe(Event, sq);
        const tags = try out.alloc(Tag, b.tags.items.len);
        for (b.tags.items, tags) |tg, *o| o.* = switch (tg) {
            .capture => tg,
            .marker => |mk| .{ .marker = .{ .pattern = mk.pattern, .captures = try out.dupe(u32, mk.captures) } },
        };
        const meets = try meetsRows(w, set_list, d.words);
        if (try pairSearch(w, n, d.words, rows, final, meets)) return null;
        return .{ .n = n, .sets = set_list, .ascii = ascii, .out_off = counts, .out = edges, .final = final, .seqs = seqs, .tags = tags };
    }
};

/// No empty reading, no end of the text (a sequence id otherwise).
const none = std.math.maxInt(u32);

/// What may follow a node's end (rules.md §9.6, `after`): a row of
/// positions, each with the tag sequence crossed on the way (`seqs`, by
/// position; null: none has tags), and the tag sequence to the end of the
/// text when it may end there (`none` otherwise).
const After = struct {
    row: []const u64,
    seqs: ?[]const u32,
    end: u32,
};

/// The rows and sequences of `Builder.finish`, in its work arena.
const Down = struct {
    b: *Builder,
    w: Allocator,
    n: u32,
    words: usize,
    zero: []const u64 = &.{},
    ambiguous: bool = false,

    fn row(d: *Down) Allocator.Error![]u64 {
        const r = try d.w.alloc(u64, d.words);
        @memset(r, 0);
        return r;
    }

    /// A sequence per state: a copy of `from`, or all empty.
    fn seqArray(d: *Down, from: ?[]const u32) Allocator.Error![]u32 {
        const a = try d.w.alloc(u32, d.n);
        if (from) |f| @memcpy(a, f) else @memset(a, 0);
        return a;
    }

    /// `a` with the tag sequence `e` crossed before each of its targets and
    /// its end.
    fn prefixed(d: *Down, e: u32, a: *const After) Allocator.Error!*const After {
        if (e == 0) return a;
        const arr = try d.seqArray(null);
        var it: Bits = .{ .row = a.row };
        while (it.next()) |p| arr[p] = try d.b.concat(e, if (a.seqs) |s| s[p] else 0);
        const out = try d.w.create(After);
        out.* = .{ .row = a.row, .seqs = arr, .end = if (a.end == none) none else try d.b.concat(e, a.end) };
        return out;
    }

    /// The first positions `frow` (their sequences `fs`) or what `a` has. A
    /// position in both with two tag sequences is two readings.
    fn join(d: *Down, frow: []const u64, fs: ?[]const u32, a: *const After) Allocator.Error!*const After {
        if (popCount(frow) == 0) return a;
        const r = try d.row();
        @memcpy(r, a.row);
        orInto(r, frow);
        var seqs: ?[]const u32 = null;
        if (fs != null or a.seqs != null) {
            const arr = try d.seqArray(a.seqs);
            var it: Bits = .{ .row = frow };
            while (it.next()) |p| {
                const sq = if (fs) |f| f[p] else 0;
                if (testBit(a.row, p) and arr[p] != sq) d.ambiguous = true;
                arr[p] = sq;
            }
            seqs = arr;
        }
        const out = try d.w.create(After);
        out.* = .{ .row = r, .seqs = seqs, .end = a.end };
        return out;
    }
};

/// The set bits of a row, in order.
const Bits = struct {
    row: []const u64,
    word: usize = 0,
    bits: u64 = 0,
    started: bool = false,

    fn next(it: *Bits) ?u32 {
        if (!it.started) {
            it.started = true;
            if (it.row.len == 0) return null;
            it.bits = it.row[0];
        }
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

fn orInto(dst: []u64, src: []const u64) void {
    for (dst, src) |*x, y| x.* |= y;
}

fn testBit(row: []const u64, i: u32) bool {
    return row[i / 64] & (@as(u64, 1) << @intCast(i % 64)) != 0;
}

fn popCount(row: []const u64) u32 {
    var c: u32 = 0;
    for (row) |x| c += @popCount(x);
    return c;
}

/// For each position `x`, the row of the positions whose sets meet its own
/// (rules.md §9.6, `meets(x)`): the alphabet cut at the boundaries of the
/// sets' runs into classes, each with the row of the positions whose set
/// holds it, and `meets(x)` the or of the rows of the classes in `x`'s
/// set. Rows of `words` words per state (the start's is empty).
fn meetsRows(w: Allocator, sets: []const CharSet, words: usize) Allocator.Error![]u64 {
    const n = sets.len;
    var bounds: std.ArrayList(u32) = .empty;
    for (sets[1..]) |s| for (s.ranges) |r| try bounds.appendSlice(w, &.{ r.lo, @as(u32, r.hi) + 1 });
    std.mem.sort(u32, bounds.items, {}, std.sort.asc(u32));
    var k: usize = 0;
    for (bounds.items) |x| {
        if (k > 0 and bounds.items[k - 1] == x) continue;
        bounds.items[k] = x;
        k += 1;
    }
    const cuts = bounds.items[0..k];
    // Class c is the code points from cuts[c] up to cuts[c + 1].
    const classes = try w.alloc(u64, cuts.len * words);
    @memset(classes, 0);
    const S = struct {
        fn index(cs: []const u32, cp: u32) usize {
            var lo: usize = 0;
            var hi: usize = cs.len;
            while (lo < hi) {
                const mid = lo + (hi - lo) / 2;
                if (cs[mid] < cp) lo = mid + 1 else hi = mid;
            }
            return lo;
        }
    };
    for (sets[1..], 1..) |s, x| for (s.ranges) |r| {
        var c = S.index(cuts, r.lo);
        while (c < cuts.len and cuts[c] <= r.hi) : (c += 1) setBit(classes[c * words ..][0..words], @intCast(x));
    };
    const meets = try w.alloc(u64, n * words);
    @memset(meets, 0);
    for (sets[1..], 1..) |s, x| for (s.ranges) |r| {
        var c = S.index(cuts, r.lo);
        while (c < cuts.len and cuts[c] <= r.hi) : (c += 1) orInto(meets[x * words ..][0..words], classes[c * words ..][0..words]);
    };
    return meets;
}

/// The masked pair search of rules.md §9.6, note 3: whether two paths
/// through different states read one text and both can end there. `rows`
/// are the targets of each state, `final` whether each state is final
/// (non-zero), `meets` the rows of `meetsRows`. Each `(x, q)` row is taken
/// once (`taken[q]`), each pair found once (`seen`): at most
/// `2(P + 1)²` row operations. Kept on its own: its correctness is being
/// proven in the Lean model, and only this function would change.
fn pairSearch(w: Allocator, n: u32, words: usize, rows: []const []const u64, final: []const u32, meets: []const u64) Allocator.Error!bool {
    const taken = try w.alloc(u64, @as(usize, n) * words);
    @memset(taken, 0);
    const seen = try w.alloc(u64, @as(usize, n) * words);
    @memset(seen, 0);
    const Pair = struct { p: u32, q: u32 };
    var work: std.ArrayList(Pair) = .empty;
    try work.append(w, .{ .p = 0, .q = 0 });
    while (work.pop()) |pr| {
        const tp = rows[pr.p];
        const tq = rows[pr.q];
        // Two paths in different states with a target in common meet.
        if (pr.p != pr.q) {
            for (tp, tq) |x, y| if (x & y != 0) return true;
        }
        const taken_q = taken[@as(usize, pr.q) * words ..][0..words];
        for (0..words) |wi| {
            var xs = tp[wi] & ~taken_q[wi];
            taken_q[wi] |= xs;
            while (xs != 0) {
                const x: u32 = @intCast(wi * 64 + @ctz(xs));
                xs &= xs - 1;
                const seen_x = seen[@as(usize, x) * words ..][0..words];
                const meets_x = meets[@as(usize, x) * words ..][0..words];
                for (0..words) |wj| {
                    var ys = tq[wj] & meets_x[wj] & ~seen_x[wj];
                    seen_x[wj] |= ys;
                    while (ys != 0) {
                        const y: u32 = @intCast(wj * 64 + @ctz(ys));
                        ys &= ys - 1;
                        setBit(seen[@as(usize, y) * words ..][0..words], x);
                        if (x != y and final[x] != 0 and final[y] != 0) return true;
                        try work.append(w, .{ .p = x, .q = y });
                    }
                }
            }
        }
    }
    return false;
}

// ── the deterministic automaton ──────────────────────────────

/// The automaton's states cached as one deterministic automaton (rules.md
/// §9.6), built when the rule is loaded: each state is the set of positions
/// that the text read so far leads to. Matching costs a table lookup per
/// character; the captures come from the one reading, followed back from
/// the end, where a state has several positions.
pub const Dfa = struct {
    /// The class of each ASCII character: code points that every position
    /// reads alike share a class. Class 0 is read by no position.
    ascii: [128]u16,
    /// The classes from U+0080 on: `wide_class[i]` from `wide_lo[i]` up to
    /// the next start.
    wide_lo: []const u21,
    wide_class: []const u16,
    classes: u32,
    /// `steps[row + class]`, where a state's row is its number shifted left
    /// by `shift` (rows of a power of two, at least `classes`): a step gives
    /// the next state's row, so that a character costs an addition and a
    /// load.
    steps: []const Step,
    shift: u5,
    /// Per state: its final position + 1, or 0 when none is final (an
    /// unambiguous pattern has at most one).
    final: []const u32,
    /// For tagged automata: each state's positions, `words` 64-bit words
    /// each, its one position + 1 (0 when it has several), and each
    /// position's incoming edges.
    members: []const u64,
    single: []const u32,
    words: u32,
    in_off: []const u32,
    in: []const In,

    /// The row of the state of no position: the text can't be accepted.
    pub const dead = 0;
    /// A step's `seq` when its target has several positions: which edge led
    /// there is known only from the rest of the text.
    pub const several = std.math.maxInt(u32);

    /// A transition: the next state's row and, when that state has one
    /// position, the tag sequence of the edge into it.
    pub const Step = struct { next: u32, seq: u32 };
    pub const In = struct { from: u32, seq: u32 };

    /// The row of the state of the start alone (state 1).
    fn start(d: *const Dfa) u32 {
        return @as(u32, 1) << d.shift;
    }

    fn finalOf(d: *const Dfa, row: u32) u32 {
        return d.final[row >> d.shift];
    }

    /// The most states and table entries built, and the most work spent
    /// building them beyond the quadratic part (in 64-bit words); past
    /// them, the automaton is simulated instead (§9.6).
    const max_states = 4096;
    const max_entries = 1 << 18;
    const base_work = 1 << 16;

    fn class(d: *const Dfa, cp: u21) u32 {
        if (cp < 128) return d.ascii[cp];
        // The last start at or below cp.
        var lo: usize = 0;
        var hi: usize = d.wide_lo.len;
        while (hi - lo > 1) {
            const mid = (lo + hi) / 2;
            if (d.wide_lo[mid] <= cp) lo = mid else hi = mid;
        }
        return d.wide_class[lo];
    }

    /// The edge into the position `p` from a position of the state of
    /// `row` (unambiguous: there is one).
    fn inEdge(d: *const Dfa, p: u32, row: u32) In {
        const ins = d.in[d.in_off[p]..d.in_off[p + 1]];
        if (ins.len == 1) return ins[0];
        for (ins) |e| if (d.has(row, e.from)) return e;
        unreachable;
    }

    /// Whether the state of `row` has the position `pos`.
    fn has(d: *const Dfa, row: u32, pos: u32) bool {
        return d.members[@as(usize, row >> d.shift) * d.words + pos / 64] & (@as(u64, 1) << @intCast(pos % 64)) != 0;
    }
};

/// Decodes the code point at `text[i]` (valid UTF-8; anything else reads as
/// U+FFFD) and its length.
fn decodeAt(text: []const u8, i: usize) struct { u21, usize } {
    const c = text[i];
    if (c < 0x80) return .{ c, 1 };
    const len = std.unicode.utf8ByteSequenceLength(c) catch return .{ 0xFFFD, 1 };
    if (i + len > text.len) return .{ 0xFFFD, 1 };
    return .{ std.unicode.utf8Decode(text[i .. i + len]) catch 0xFFFD, len };
}

/// Sets of positions as rows of 64-bit words, interned by their bits.
const RowSet = struct {
    words: u32,
    rows: std.ArrayList(u64) = .empty,
    index: std.HashMapUnmanaged(u32, void, Context, std.hash_map.default_max_load_percentage) = .empty,

    const Context = struct {
        set: *const RowSet,
        pub fn hash(c: Context, id: u32) u64 {
            return std.hash.Wyhash.hash(0, std.mem.sliceAsBytes(c.set.row(id)));
        }
        pub fn eql(c: Context, x: u32, y: u32) bool {
            return std.mem.eql(u64, c.set.row(x), c.set.row(y));
        }
    };

    const Adapted = struct {
        set: *const RowSet,
        pub fn hash(_: Adapted, key: []const u64) u64 {
            return std.hash.Wyhash.hash(0, std.mem.sliceAsBytes(key));
        }
        pub fn eql(c: Adapted, key: []const u64, id: u32) bool {
            return std.mem.eql(u64, key, c.set.row(id));
        }
    };

    fn deinit(s: *RowSet, gpa: Allocator) void {
        s.rows.deinit(gpa);
        s.index.deinit(gpa);
    }

    fn row(s: *const RowSet, id: u32) []const u64 {
        return s.rows.items[@as(usize, id) * s.words ..][0..s.words];
    }

    fn count(s: *const RowSet) u32 {
        return @intCast(s.rows.items.len / s.words);
    }

    /// The id of `key`, added when new.
    fn intern(s: *RowSet, gpa: Allocator, key: []const u64) Allocator.Error!u32 {
        const gop = try s.index.getOrPutContextAdapted(gpa, key, Adapted{ .set = s }, Context{ .set = s });
        if (gop.found_existing) return gop.key_ptr.*;
        const id = s.count();
        try s.rows.appendSlice(gpa, key);
        gop.key_ptr.* = id;
        return id;
    }
};

fn setBit(row: []u64, i: u32) void {
    row[i / 64] |= @as(u64, 1) << @intCast(i % 64);
}

/// The one set bit of a row, or null when it has none or several.
fn single(row: []const u64) ?u32 {
    var found: ?u32 = null;
    for (row, 0..) |w, i| {
        if (w == 0) continue;
        if (found != null or w & (w - 1) != 0) return null;
        found = @intCast(i * 64 + @ctz(w));
    }
    return found;
}

// ── the automaton ────────────────────────────────────────────

pub const Out = struct { to: u32, seq: u32 };

pub const Automaton = struct {
    /// States: the start (0) and the positions.
    n: u32,
    sets: []const CharSet,
    ascii: []const u128,
    out_off: []const u32,
    out: []const Out,
    /// Per state: its final sequence + 1, or 0 when it is not final.
    final: []const u32,
    seqs: []const []const Event,
    tags: []const Tag,
    /// Its states cached (`determinize`), or null: then it is simulated.
    dfa: ?Dfa = null,

    fn outOf(a: *const Automaton, s: u32) []const Out {
        return a.out[a.out_off[s]..a.out_off[s + 1]];
    }

    pub fn reads(a: *const Automaton, s: u32, cp: u21) bool {
        if (cp < 128) return (a.ascii[s] >> @intCast(cp)) & 1 != 0;
        return a.sets[s].contains(cp);
    }

    /// Whether the pattern accepts only tags (rules.md §4.3): never the
    /// empty text, a first character A–Z, then A–Z, a–z, 0–9 and `_`.
    pub fn acceptsOnlyTags(a: *const Automaton) bool {
        if (a.final[0] != 0) return false;
        var s: u32 = 1;
        while (s < a.n) : (s += 1) if (!a.sets[s].subsetOf(builtin.tag_chars)) return false;
        for (a.outOf(0)) |e| if (!a.sets[e.to].subsetOf(builtin.upper)) return false;
        return true;
    }

    /// Where each tag took part in a match: byte offsets, or unset. Tag
    /// events index them as words: `2·tag` the start, `2·tag + 1` the end.
    pub const Span = extern struct {
        start: u32,
        end: u32,

        pub const unset = std.math.maxInt(u32);
        /// A tag that took no part.
        pub const none: Span = .{ .start = unset, .end = unset };

        pub fn took(s: Span) bool {
            return s.start != unset and s.end != unset;
        }
    };

    /// Builds the deterministic automaton of `a` into `out` (rules.md §9.6),
    /// or returns null when it would pass the limits of `Dfa`: then `a` is
    /// simulated. Takes time about quadratic in the positions at most.
    pub fn determinize(a: *const Automaton, out: Allocator, gpa: Allocator) Allocator.Error!?Dfa {
        const n = a.n;
        const words = (n + 63) / 64;
        const tagged = a.tags.len > 0;

        // The classes: the code points between two boundaries of the sets,
        // merged when every position reads them alike.
        var bounds: std.ArrayList(u32) = .empty;
        defer bounds.deinit(gpa);
        try bounds.appendSlice(gpa, &.{ 0, 128, 0x110000 });
        for (a.sets[1..]) |s| for (s.ranges) |r| try bounds.appendSlice(gpa, &.{ r.lo, @as(u32, r.hi) + 1 });
        std.mem.sort(u32, bounds.items, {}, std.sort.asc(u32));
        var k: usize = 0;
        for (bounds.items) |x| {
            if (k > 0 and bounds.items[k - 1] == x) continue;
            bounds.items[k] = x;
            k += 1;
        }
        const pieces = k - 1;
        const sigs = try gpa.alloc(u64, pieces * words);
        defer gpa.free(sigs);
        @memset(sigs, 0);
        var p: u32 = 1;
        while (p < n) : (p += 1) {
            for (a.sets[p].ranges) |r| {
                var i = std.sort.lowerBound(u32, bounds.items[0..pieces], @as(u32, r.lo), struct {
                    fn order(lo: u32, x: u32) std.math.Order {
                        return std.math.order(lo, x);
                    }
                }.order);
                while (i < pieces and bounds.items[i] <= r.hi) : (i += 1) setBit(sigs[i * words ..][0..words], p);
            }
        }
        var classes: RowSet = .{ .words = words };
        defer classes.deinit(gpa);
        const zero = try gpa.alloc(u64, words);
        defer gpa.free(zero);
        @memset(zero, 0);
        _ = try classes.intern(gpa, zero);
        const piece_class = try gpa.alloc(u16, pieces);
        defer gpa.free(piece_class);
        for (piece_class, 0..) |*c, i| {
            const id = try classes.intern(gpa, sigs[i * words ..][0..words]);
            if (id > std.math.maxInt(u16)) return null;
            c.* = @intCast(id);
        }
        const nc = classes.count();
        var dfa: Dfa = undefined;
        dfa.classes = nc;
        dfa.shift = @intCast(std.math.log2_int_ceil(u32, nc));
        const width = @as(u32, 1) << dfa.shift;
        dfa.words = words;
        var wide_lo: std.ArrayList(u21) = .empty;
        var wide_class: std.ArrayList(u16) = .empty;
        for (piece_class, 0..) |c, i| {
            const lo = bounds.items[i];
            if (lo < 128) {
                for (lo..@min(bounds.items[i + 1], 128)) |cp| dfa.ascii[cp] = c;
            } else if (wide_class.items.len == 0 or wide_class.items[wide_class.items.len - 1] != c) {
                try wide_lo.append(out, @intCast(lo));
                try wide_class.append(out, c);
            }
        }
        dfa.wide_lo = wide_lo.items;
        dfa.wide_class = wide_class.items;

        // targets[q]: the targets of q's edges.
        const targets = try gpa.alloc(u64, @as(usize, n) * words);
        defer gpa.free(targets);
        @memset(targets, 0);
        var q: u32 = 0;
        while (q < n) : (q += 1) {
            for (a.outOf(q)) |e| setBit(targets[@as(usize, q) * words ..][0..words], e.to);
        }

        // The states, from the start: the dead state is 0, the start 1.
        var states: RowSet = .{ .words = words };
        defer states.deinit(gpa);
        _ = try states.intern(gpa, zero);
        const first = try gpa.alloc(u64, words);
        defer gpa.free(first);
        @memset(first, 0);
        setBit(first, 0);
        _ = try states.intern(gpa, first);
        var steps: std.ArrayList(Dfa.Step) = .empty;
        defer steps.deinit(gpa);
        var finals: std.ArrayList(u32) = .empty;
        defer finals.deinit(gpa);
        var singles: std.ArrayList(u32) = .empty;
        defer singles.deinit(gpa);
        const reach = try gpa.alloc(u64, words);
        defer gpa.free(reach);
        const next = try gpa.alloc(u64, words);
        defer gpa.free(next);
        const budget: u64 = Dfa.base_work + 4 * @as(u64, n) * n;
        var work: u64 = 0;
        var s: u32 = 0;
        while (s < states.count()) : (s += 1) {
            if (states.count() > Dfa.max_states or (@as(u64, s) + 1) * width > Dfa.max_entries) return null;
            // What the state's positions lead to, and its final position.
            @memset(reach, 0);
            var final: u32 = 0;
            var members: u32 = 0;
            var last: u32 = 0;
            for (states.row(s), 0..) |w0, wi| {
                var w = w0;
                while (w != 0) : (w &= w - 1) {
                    const m: u32 = @intCast(wi * 64 + @ctz(w));
                    for (reach, targets[@as(usize, m) * words ..][0..words]) |*r, t| r.* |= t;
                    if (a.final[m] != 0) final = m + 1;
                    members += 1;
                    last = m;
                }
            }
            work += (@as(u64, members) + nc) * words;
            if (work > budget) return null;
            try finals.append(gpa, final);
            try singles.append(gpa, if (members == 1) last + 1 else 0);
            for (0..width) |c| {
                // The padding of a row is never read.
                if (c >= nc) {
                    try steps.append(gpa, .{ .next = Dfa.dead, .seq = 0 });
                    continue;
                }
                for (next, reach, classes.row(@intCast(c))) |*x, r, m| x.* = r & m;
                const id = try states.intern(gpa, next);
                var seq: u32 = 0;
                if (id != Dfa.dead) {
                    if (single(next)) |to| {
                        seq = a.edgeInto(states.row(s), to);
                        work += members;
                    } else seq = Dfa.several;
                }
                try steps.append(gpa, .{ .next = id << dfa.shift, .seq = seq });
            }
            // Each state found and not yet expanded is expanded later, its
            // work of at least (1 + nc) × words (it has a position: only the
            // dead state has none) checked against the budget, and adds
            // `width` entries. When that already passes a limit, the end is
            // null: stop now, not after expanding states that are thrown
            // away (a schema may load many uses that end here, §7.8).
            const pending: u64 = states.count() - s - 1;
            if (pending > 0 and (work + pending * (1 + nc) * words > budget or @as(u64, states.count()) * width > Dfa.max_entries)) return null;
        }
        dfa.steps = try out.dupe(Dfa.Step, steps.items);
        dfa.final = try out.dupe(u32, finals.items);
        dfa.members = &.{};
        dfa.single = &.{};
        dfa.in_off = &.{};
        dfa.in = &.{};
        if (tagged) {
            dfa.members = try out.dupe(u64, states.rows.items);
            dfa.single = try out.dupe(u32, singles.items);
            // Incoming edges by target.
            const in_off = try out.alloc(u32, n + 1);
            @memset(in_off, 0);
            for (a.out) |e| in_off[e.to + 1] += 1;
            for (1..n + 1) |i| in_off[i] += in_off[i - 1];
            const in = try out.alloc(Dfa.In, a.out.len);
            const fill = try gpa.dupe(u32, in_off[0..n]);
            defer gpa.free(fill);
            q = 0;
            while (q < n) : (q += 1) {
                for (a.outOf(q)) |e| {
                    in[fill[e.to]] = .{ .from = q, .seq = e.seq };
                    fill[e.to] += 1;
                }
            }
            dfa.in_off = in_off;
            dfa.in = in;
        }
        return dfa;
    }

    /// The tag sequence of the edge into `to` from a position of `from` (a
    /// row of positions). In an unambiguous automaton there is one such
    /// position for a target that some text leads to.
    fn edgeInto(a: *const Automaton, from: []const u64, to: u32) u32 {
        for (from, 0..) |w0, wi| {
            var w = w0;
            while (w != 0) : (w &= w - 1) {
                const m: u32 = @intCast(wi * 64 + @ctz(w));
                for (a.outOf(m)) |e| if (e.to == to) return e.seq;
            }
        }
        unreachable;
    }

    /// Matches `text` (valid UTF-8) in one pass (rules.md §9.2, §9.6), and
    /// gives the spans of the tags in the one reading in `spans`: one per
    /// tag, each `Span.none` when called. Returns whether the pattern
    /// accepts the text.
    ///
    /// While each state has one position, the edge of each step is known
    /// and its tags are crossed at once. Where a state has several, the
    /// states read are kept until the next state of one position (or the
    /// end), and the reading is followed back from there. Allocates with
    /// `gpa` only for such a stretch longer than the stack's buffer.
    pub fn match(a: *const Automaton, gpa: Allocator, text: []const u8, spans: []Span) Allocator.Error!bool {
        std.debug.assert(spans.len == a.tags.len);
        const d = if (a.dfa) |*d| d else return a.simulate(gpa, text, spans);
        if (a.tags.len == 0) {
            var row = d.start();
            var i: usize = 0;
            while (i < text.len) {
                const cp, const len = decodeAt(text, i);
                i += len;
                row = d.steps[row + d.class(cp)].next;
                if (row == Dfa.dead) return false;
            }
            return d.finalOf(row) != 0;
        }
        // trace[k]: the row of the state at the byte `from + k` of a
        // stretch, `none` inside a character.
        var stack: [256]u32 = undefined;
        var trace: []u32 = &.{};
        var heap: ?[]u32 = null;
        defer if (heap) |h| gpa.free(h);
        var from: ?usize = null;
        // In locals: the tags' stores can't change them.
        const steps = d.steps;
        const seqs = a.seqs;
        var row = d.start();
        var i: usize = 0;
        while (i < text.len) {
            const at = i;
            const cp, const len = decodeAt(text, i);
            i += len;
            const step = steps[row + d.class(cp)];
            if (step.next == Dfa.dead) return false;
            if (step.seq == Dfa.several) {
                const start = from orelse blk: {
                    // A stretch is never longer than the first.
                    if (trace.len == 0) {
                        const count = text.len - at + 1;
                        trace = if (count <= stack.len) stack[0..count] else try gpa.alloc(u32, count);
                        if (count > stack.len) heap = trace;
                    }
                    trace[0] = row;
                    from = at;
                    break :blk at;
                };
                if (len > 1) @memset(trace[at + 1 - start .. i - start], none);
                trace[i - start] = step.next;
            } else {
                if (step.seq != 0) apply(seqs[step.seq], spans, @intCast(at));
                if (from) |start| {
                    const p = d.single[step.next >> d.shift] - 1;
                    a.followBack(spans, trace, start, at, d.inEdge(p, row).from);
                    from = null;
                }
            }
            row = step.next;
        }
        const last = d.finalOf(row);
        if (last == 0) return false;
        apply(a.seqs[a.final[last - 1] - 1], spans, @intCast(text.len));
        if (from) |start| a.followBack(spans, trace, start, text.len, last - 1);
        return true;
    }

    /// Follows the one reading back from the position `p` at the byte `end`
    /// to the byte `from` where a stretch of states of several positions
    /// began, crossing each edge's tags: each position's edge is the one
    /// from a position of the state before it (unambiguous: there is one).
    fn followBack(a: *const Automaton, spans: []Span, trace: []const u32, from: usize, end0: usize, p0: u32) void {
        const d = &a.dfa.?;
        var p = p0;
        var end = end0;
        while (end > from) {
            var at = end - 1;
            while (trace[at - from] == none) at -= 1;
            const edge = d.inEdge(p, trace[at - from]);
            apply(a.seqs[edge.seq], spans, @intCast(at));
            p = edge.from;
            end = at;
        }
    }

    /// The match without cached states: a simulation of the automaton with
    /// at most one path per state, capture offsets copied with the paths.
    fn simulate(a: *const Automaton, gpa: Allocator, text: []const u8, spans: []Span) Allocator.Error!bool {
        const width = 2 * a.tags.len;
        const n = a.n;
        var cur_slots = try gpa.alloc(u32, n * width);
        defer gpa.free(cur_slots);
        var next_slots = try gpa.alloc(u32, n * width);
        defer gpa.free(next_slots);
        var cur = try gpa.alloc(u32, n);
        defer gpa.free(cur);
        var next = try gpa.alloc(u32, n);
        defer gpa.free(next);
        const seen = try gpa.alloc(bool, n);
        defer gpa.free(seen);
        @memset(seen, false);
        var cur_len: usize = 1;
        cur[0] = 0;
        @memset(cur_slots[0..width], Span.unset);
        var i: usize = 0;
        while (i < text.len and cur_len > 0) {
            const at = i;
            const cp, const len = decodeAt(text, i);
            i += len;
            var next_len: usize = 0;
            for (cur[0..cur_len]) |st| {
                for (a.outOf(st)) |e| {
                    if (seen[e.to] or !a.reads(e.to, cp)) continue;
                    seen[e.to] = true;
                    next[next_len] = e.to;
                    next_len += 1;
                    const dst = next_slots[e.to * width ..][0..width];
                    @memcpy(dst, cur_slots[st * width ..][0..width]);
                    applySlots(a.seqs[e.seq], dst, @intCast(at));
                }
            }
            for (next[0..next_len]) |st| seen[st] = false;
            std.mem.swap([]u32, &cur, &next);
            std.mem.swap([]u32, &cur_slots, &next_slots);
            cur_len = next_len;
        }
        if (i < text.len) return false;
        for (cur[0..cur_len]) |st| {
            if (a.final[st] == 0) continue;
            const slots = cur_slots[st * width ..][0..width];
            applySlots(a.seqs[a.final[st] - 1], slots, @intCast(text.len));
            for (spans, 0..) |*sp, t| sp.* = .{ .start = slots[2 * t], .end = slots[2 * t + 1] };
            return true;
        }
        return false;
    }

    fn applySlots(events: []const Event, slots: []u32, at: u32) void {
        for (events) |e| slots[e] = at;
    }

    /// Crosses tag events at the byte `at` (each tag is crossed at most once
    /// in a reading: captures stand in no repetition, §5.4).
    fn apply(events: []const Event, spans: []Span, at: u32) void {
        const words: [*]u32 = @ptrCast(spans.ptr);
        for (events) |e| words[e] = at;
    }
};

// ── tests ────────────────────────────────────────────────────

const testing = std.testing;

test "readings: ambiguous and not" {
    const gpa = testing.allocator;
    var out_state = std.heap.ArenaAllocator.init(gpa);
    defer out_state.deinit();
    const out = out_state.allocator();
    const a_set: CharSet = .{ .ranges = &.{.{ .lo = 'a', .hi = 'a' }} };
    // "a"* "a"*: ambiguous.
    {
        var b = try Builder.init(gpa);
        defer b.deinit();
        const x = try b.star(try b.atom(a_set));
        const y = try b.star(try b.atom(a_set));
        try testing.expect((try b.finish(out, try b.seq(x, y))) == null);
    }
    // digit* digit: unambiguous.
    {
        var b = try Builder.init(gpa);
        defer b.deinit();
        const x = try b.star(try b.atom(builtin.digit));
        const y = try b.atom(builtin.digit);
        var a = (try b.finish(out, try b.seq(x, y))).?;
        for (0..2) |_| {
            try testing.expect(try a.match(gpa, "123", &.{}));
            try testing.expect(!try a.match(gpa, "", &.{}));
            try testing.expect(!try a.match(gpa, "12a", &.{}));
            a.dfa = try a.determinize(out, gpa);
            try testing.expect(a.dfa != null);
        }
    }
}

test "captures: the cached states give the simulation's spans" {
    const gpa = testing.allocator;
    var out_state = std.heap.ArenaAllocator.init(gpa);
    defer out_state.deinit();
    const out = out_state.allocator();
    const a_set: CharSet = .{ .ranges = &.{.{ .lo = 'a', .hi = 'a' }} };
    const b_set: CharSet = .{ .ranges = &.{.{ .lo = 'b', .hi = 'b' }} };
    const wide: CharSet = .{ .ranges = &.{ .{ .lo = 'a', .hi = 'b' }, .{ .lo = 0xE9, .hi = 0xE9 } } };
    const dash: CharSet = .{ .ranges = &.{.{ .lo = '-', .hi = '-' }} };
    // {x: "a"*} ("a" | {y: "b"}) "-" {z: wide*}: several positions live
    // while the a's are read, and tags on the edges out of them.
    var b = try Builder.init(gpa);
    defer b.deinit();
    const x = try b.tag(try b.star(try b.atom(a_set)), .{ .capture = .{ .range = null, .top = 0 } });
    const y = try b.tag(try b.atom(b_set), .{ .capture = .{ .range = null, .top = 1 } });
    const z = try b.tag(try b.star(try b.atom(wide)), .{ .capture = .{ .range = null, .top = 2 } });
    const root = try b.seq(try b.seq(try b.seq(x, try b.alt(try b.atom(a_set), y)), try b.atom(dash)), z);
    var sim = (try b.finish(out, root)).?;
    var cached = sim;
    cached.dfa = (try sim.determinize(out, gpa)).?;
    for ([_][]const u8{ "a-", "aaa-", "b-", "aab-", "aab-é", "ab-ab", "aaaba", "", "bb", "aé", "a-c", "a-éa", "aaa-ébé" }) |text| {
        var s1: [3]Automaton.Span = @splat(.none);
        var s2: [3]Automaton.Span = @splat(.none);
        const m1 = try sim.match(gpa, text, &s1);
        const m2 = try cached.match(gpa, text, &s2);
        try testing.expectEqual(m1, m2);
        if (m1) try testing.expectEqualSlices(Automaton.Span, &s1, &s2);
    }
}
