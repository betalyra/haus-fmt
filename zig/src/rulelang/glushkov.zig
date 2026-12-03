//! Position automata of patterns (rules.md §5.5): Glushkov's construction
//! with the tags of captures and of named patterns with conditions crossed
//! on its edges, the exact ambiguity check, and the one-pass matcher of
//! §9.2 and §9.6.
//!
//! States are the start (0) and the positions (1…n). An edge is a source, a
//! target and the sequence of tag events crossed between them (two ways to
//! one triple are one edge); a state may be final with a sequence of its
//! own. A pattern is ambiguous when some text has two readings (§5.5): two
//! edges or final sequences that differ for one pair of states, an empty
//! reading with two tag sequences, a star around a reading of the empty text
//! with tags, or two paths through different states that read one text, as
//! the product of the automaton with itself finds.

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

pub const PosSeq = struct { pos: u32, seq: u32 };

/// A part of the expansion being built: its first and last positions with
/// the tags crossed before and after them, and its readings of the empty
/// text (at most one sequence: a second makes the pattern ambiguous).
pub const Frag = struct {
    first: []const PosSeq,
    last: []const PosSeq,
    nullable: ?u32,
    pos_lo: u32,
    pos_hi: u32,
    edge_lo: u32,
    edge_hi: u32,
};

pub const Edge = struct { from: u32, to: u32, seq: u32 };

/// A named pattern's expansion, built once where it is defined and copied
/// at each use with fresh positions and tags.
pub const Template = struct {
    /// Position i (from 0) of the template.
    sets: []const CharSet,
    edges: []const Edge,
    first: []const PosSeq,
    last: []const PosSeq,
    nullable: ?u32,
    seqs: []const []const Event,
    tags: []const Tag,
    /// The tags of its own captures, by their index.
    capture_tags: []const u32,
};

pub const Builder = struct {
    gpa: Allocator,
    /// Holds fragments' lists while building.
    scratch: std.heap.ArenaAllocator,
    /// Position p (from 1) has the set `sets.items[p - 1]`.
    sets: std.ArrayList(CharSet) = .empty,
    edges: std.ArrayList(Edge) = .empty,
    edge_index: std.AutoHashMapUnmanaged(u64, u32) = .empty,
    seqs: std.ArrayList([]const Event) = .empty,
    seq_index: std.StringHashMapUnmanaged(u32) = .empty,
    tags: std.ArrayList(Tag) = .empty,
    ambiguous: bool = false,

    pub fn init(gpa: Allocator) Allocator.Error!Builder {
        var b: Builder = .{ .gpa = gpa, .scratch = .init(gpa) };
        _ = try b.intern(&.{});
        return b;
    }

    pub fn deinit(b: *Builder) void {
        b.sets.deinit(b.gpa);
        b.edges.deinit(b.gpa);
        b.edge_index.deinit(b.gpa);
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

    fn addEdge(b: *Builder, from: u32, to: u32, sq: u32) Allocator.Error!void {
        const key = (@as(u64, from) << 32) | to;
        const gop = try b.edge_index.getOrPut(b.gpa, key);
        if (gop.found_existing) {
            if (gop.value_ptr.* != sq) b.ambiguous = true;
            return;
        }
        gop.value_ptr.* = sq;
        try b.edges.append(b.gpa, .{ .from = from, .to = to, .seq = sq });
    }

    fn mark(b: *const Builder) struct { u32, u32 } {
        return .{ @intCast(b.sets.items.len + 1), @intCast(b.edges.items.len) };
    }

    fn closeFrag(b: *const Builder, frag: *Frag, m: struct { u32, u32 }) void {
        frag.pos_lo = m[0];
        frag.edge_lo = m[1];
        frag.pos_hi = @intCast(b.sets.items.len + 1);
        frag.edge_hi = @intCast(b.edges.items.len);
    }

    pub fn empty(b: *const Builder) Frag {
        const m = b.mark();
        return .{ .first = &.{}, .last = &.{}, .nullable = 0, .pos_lo = m[0], .pos_hi = m[0], .edge_lo = m[1], .edge_hi = m[1] };
    }

    /// One position reading a character of `set`.
    pub fn atom(b: *Builder, set: CharSet) Allocator.Error!Frag {
        const m = b.mark();
        try b.sets.append(b.gpa, set);
        const p: u32 = @intCast(b.sets.items.len);
        const one = try b.arena().alloc(PosSeq, 1);
        one[0] = .{ .pos = p, .seq = 0 };
        var f: Frag = .{ .first = one, .last = one, .nullable = null, .pos_lo = 0, .pos_hi = 0, .edge_lo = 0, .edge_hi = 0 };
        b.closeFrag(&f, m);
        return f;
    }

    pub fn seq(b: *Builder, x: Frag, y: Frag) Allocator.Error!Frag {
        const a = b.arena();
        var first: std.ArrayList(PosSeq) = .empty;
        try first.appendSlice(a, x.first);
        if (x.nullable) |nx| for (y.first) |ps| try first.append(a, .{ .pos = ps.pos, .seq = try b.concat(nx, ps.seq) });
        var last: std.ArrayList(PosSeq) = .empty;
        try last.appendSlice(a, y.last);
        if (y.nullable) |ny| for (x.last) |ps| try last.append(a, .{ .pos = ps.pos, .seq = try b.concat(ps.seq, ny) });
        for (x.last) |l| for (y.first) |f| try b.addEdge(l.pos, f.pos, try b.concat(l.seq, f.seq));
        const nullable: ?u32 = if (x.nullable != null and y.nullable != null) try b.concat(x.nullable.?, y.nullable.?) else null;
        return .{ .first = first.items, .last = last.items, .nullable = nullable, .pos_lo = x.pos_lo, .pos_hi = y.pos_hi, .edge_lo = x.edge_lo, .edge_hi = @intCast(b.edges.items.len) };
    }

    pub fn alt(b: *Builder, x: Frag, y: Frag) Allocator.Error!Frag {
        const a = b.arena();
        const first = try std.mem.concat(a, PosSeq, &.{ x.first, y.first });
        const last = try std.mem.concat(a, PosSeq, &.{ x.last, y.last });
        var nullable = x.nullable orelse y.nullable;
        if (x.nullable != null and y.nullable != null and x.nullable.? != y.nullable.?) b.ambiguous = true;
        if (nullable == null) nullable = null;
        return .{ .first = first, .last = last, .nullable = nullable, .pos_lo = x.pos_lo, .pos_hi = y.pos_hi, .edge_lo = x.edge_lo, .edge_hi = @intCast(b.edges.items.len) };
    }

    pub fn opt(b: *Builder, x: Frag) Frag {
        var f = x;
        if (x.nullable) |n| {
            if (n != 0) b.ambiguous = true;
        }
        f.nullable = 0;
        f.edge_hi = @intCast(b.edges.items.len);
        return f;
    }

    pub fn star(b: *Builder, x: Frag) Allocator.Error!Frag {
        // Empty readings of x with tags between two iterations: infinitely
        // many readings.
        if (x.nullable) |n| {
            if (n != 0) b.ambiguous = true;
        }
        for (x.last) |l| for (x.first) |f| try b.addEdge(l.pos, f.pos, try b.concat(l.seq, f.seq));
        var f = x;
        f.nullable = 0;
        f.edge_hi = @intCast(b.edges.items.len);
        return f;
    }

    /// A new tag around x.
    pub fn tag(b: *Builder, x: Frag, t: Tag) Allocator.Error!Frag {
        const id: u16 = @intCast(b.tags.items.len);
        try b.tags.append(b.gpa, t);
        const open: Event = 2 * id;
        const close_ev: Event = 2 * id + 1;
        const a = b.arena();
        const first = try a.alloc(PosSeq, x.first.len);
        for (x.first, first) |ps, *o| o.* = .{ .pos = ps.pos, .seq = try b.concat(try b.intern(&.{open}), ps.seq) };
        const last = try a.alloc(PosSeq, x.last.len);
        for (x.last, last) |ps, *o| o.* = .{ .pos = ps.pos, .seq = try b.concat(ps.seq, try b.intern(&.{close_ev})) };
        var f = x;
        f.first = first;
        f.last = last;
        if (x.nullable) |n| f.nullable = try b.around(open, n, close_ev);
        return f;
    }

    pub fn tagCount(b: *const Builder) u32 {
        return @intCast(b.tags.items.len);
    }

    /// A copy of x with fresh positions (x has no tags: rules.md §5.4).
    pub fn clone(b: *Builder, x: Frag) Allocator.Error!Frag {
        const m = b.mark();
        const offset = m[0] - x.pos_lo;
        // Its own items: room first, so that the copy reads live memory.
        try b.sets.ensureUnusedCapacity(b.gpa, x.pos_hi - x.pos_lo);
        b.sets.appendSliceAssumeCapacity(b.sets.items[x.pos_lo - 1 .. x.pos_hi - 1]);
        var i = x.edge_lo;
        while (i < x.edge_hi) : (i += 1) {
            const e = b.edges.items[i];
            if (e.from < x.pos_lo or e.from >= x.pos_hi or e.to < x.pos_lo or e.to >= x.pos_hi) continue;
            try b.addEdge(e.from + offset, e.to + offset, e.seq);
        }
        const a = b.arena();
        const first = try a.alloc(PosSeq, x.first.len);
        for (x.first, first) |ps, *o| o.* = .{ .pos = ps.pos + offset, .seq = ps.seq };
        const last = try a.alloc(PosSeq, x.last.len);
        for (x.last, last) |ps, *o| o.* = .{ .pos = ps.pos + offset, .seq = ps.seq };
        var f: Frag = .{ .first = first, .last = last, .nullable = x.nullable, .pos_lo = 0, .pos_hi = 0, .edge_lo = 0, .edge_hi = 0 };
        b.closeFrag(&f, m);
        return f;
    }

    /// A copy of a named pattern's template, with fresh positions and tags.
    /// Returns the fragment and the tag of the template's first tag.
    pub fn instantiate(b: *Builder, t: *const Template) Allocator.Error!struct { Frag, u32 } {
        const m = b.mark();
        const pos_base = m[0];
        const tag_base: u32 = @intCast(b.tags.items.len);
        try b.sets.appendSlice(b.gpa, t.sets);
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
        // The template's sequences, with its tags renumbered.
        const seq_map = try b.arena().alloc(u32, t.seqs.len);
        for (t.seqs, seq_map) |events, *o| {
            const buf = try b.gpa.alloc(Event, events.len);
            defer b.gpa.free(buf);
            for (events, buf) |e, *x| x.* = e + @as(Event, @intCast(2 * tag_base));
            o.* = try b.intern(buf);
        }
        for (t.edges) |e| try b.addEdge(e.from + pos_base, e.to + pos_base, seq_map[e.seq]);
        const a = b.arena();
        const first = try a.alloc(PosSeq, t.first.len);
        for (t.first, first) |ps, *o| o.* = .{ .pos = ps.pos + pos_base, .seq = seq_map[ps.seq] };
        const last = try a.alloc(PosSeq, t.last.len);
        for (t.last, last) |ps, *o| o.* = .{ .pos = ps.pos + pos_base, .seq = seq_map[ps.seq] };
        var f: Frag = .{ .first = first, .last = last, .nullable = if (t.nullable) |n| seq_map[n] else null, .pos_lo = 0, .pos_hi = 0, .edge_lo = 0, .edge_hi = 0 };
        b.closeFrag(&f, m);
        return .{ f, tag_base };
    }

    /// The template of a named pattern whose body is `root` (built from an
    /// empty builder), into `out`.
    pub fn template(b: *Builder, out: Allocator, root: Frag, capture_tags: []const u32) Allocator.Error!Template {
        std.debug.assert(root.pos_lo == 1);
        const sets = try out.dupe(CharSet, b.sets.items);
        const edges = try out.alloc(Edge, b.edges.items.len);
        for (b.edges.items, edges) |e, *o| o.* = .{ .from = e.from - 1, .to = e.to - 1, .seq = e.seq };
        const first = try out.alloc(PosSeq, root.first.len);
        for (root.first, first) |ps, *o| o.* = .{ .pos = ps.pos - 1, .seq = ps.seq };
        const last = try out.alloc(PosSeq, root.last.len);
        for (root.last, last) |ps, *o| o.* = .{ .pos = ps.pos - 1, .seq = ps.seq };
        const seqs = try out.alloc([]const Event, b.seqs.items.len);
        for (b.seqs.items, seqs) |s, *o| o.* = try out.dupe(Event, s);
        const tags = try out.alloc(Tag, b.tags.items.len);
        for (b.tags.items, tags) |tg, *o| o.* = switch (tg) {
            .capture => tg,
            .marker => |mk| .{ .marker = .{ .pattern = mk.pattern, .captures = try out.dupe(u32, mk.captures) } },
        };
        return .{ .sets = sets, .edges = edges, .first = first, .last = last, .nullable = root.nullable, .seqs = seqs, .tags = tags, .capture_tags = try out.dupe(u32, capture_tags) };
    }

    /// The automaton whose expansion is `root`, into `out`; null when the
    /// pattern is ambiguous.
    pub fn finish(b: *Builder, out: Allocator, root: Frag) Allocator.Error!?Automaton {
        if (b.ambiguous) return null;
        const n: u32 = @intCast(b.sets.items.len + 1);
        // Out-edges by source: the start's are the first positions.
        const counts = try b.gpa.alloc(u32, n + 1);
        defer b.gpa.free(counts);
        @memset(counts, 0);
        for (root.first) |_| counts[1] += 1;
        for (b.edges.items) |e| counts[e.from + 1] += 1;
        var k: usize = 1;
        while (k <= n) : (k += 1) counts[k] += counts[k - 1];
        const out_off = try out.dupe(u32, counts);
        const edges = try out.alloc(Out, counts[n]);
        const fill = try b.gpa.dupe(u32, counts[0..n]);
        defer b.gpa.free(fill);
        for (root.first) |ps| {
            edges[fill[0]] = .{ .to = ps.pos, .seq = ps.seq };
            fill[0] += 1;
        }
        for (b.edges.items) |e| {
            edges[fill[e.from]] = .{ .to = e.to, .seq = e.seq };
            fill[e.from] += 1;
        }
        const final = try out.alloc(u32, n);
        @memset(final, 0);
        if (root.nullable) |s| final[0] = s + 1;
        for (root.last) |ps| final[ps.pos] = ps.seq + 1;
        const sets = try out.alloc(CharSet, n);
        sets[0] = .{ .ranges = &.{} };
        @memcpy(sets[1..], b.sets.items);
        const ascii = try out.alloc(u128, n);
        for (sets, ascii) |s, *m| m.* = s.asciiMask();
        const seqs = try out.alloc([]const Event, b.seqs.items.len);
        for (b.seqs.items, seqs) |s, *o| o.* = try out.dupe(Event, s);
        const tags = try out.alloc(Tag, b.tags.items.len);
        for (b.tags.items, tags) |tg, *o| o.* = switch (tg) {
            .capture => tg,
            .marker => |mk| .{ .marker = .{ .pattern = mk.pattern, .captures = try out.dupe(u32, mk.captures) } },
        };
        const a: Automaton = .{ .n = n, .sets = sets, .ascii = ascii, .out_off = out_off, .out = edges, .final = final, .seqs = seqs, .tags = tags };
        if (try a.ambiguous(b.gpa)) return null;
        return a;
    }
};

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

    fn outOf(a: *const Automaton, s: u32) []const Out {
        return a.out[a.out_off[s]..a.out_off[s + 1]];
    }

    pub fn reads(a: *const Automaton, s: u32, cp: u21) bool {
        if (cp < 128) return (a.ascii[s] >> @intCast(cp)) & 1 != 0;
        return a.sets[s].contains(cp);
    }

    /// Whether two paths through different states read one text and both
    /// reach a final state (rules.md §5.5), over the pairs of states.
    fn ambiguous(a: *const Automaton, gpa: Allocator) Allocator.Error!bool {
        const n = a.n;
        const words = (n + 63) / 64;
        // compat[p]: the positions whose sets meet p's.
        const compat = try gpa.alloc(u64, @as(usize, n) * words);
        defer gpa.free(compat);
        @memset(compat, 0);
        var p: u32 = 1;
        while (p < n) : (p += 1) {
            var q: u32 = p;
            while (q < n) : (q += 1) {
                if ((a.ascii[p] & a.ascii[q]) != 0 or a.sets[p].intersects(a.sets[q])) {
                    compat[@as(usize, p) * words + q / 64] |= @as(u64, 1) << @intCast(q % 64);
                    compat[@as(usize, q) * words + p / 64] |= @as(u64, 1) << @intCast(p % 64);
                }
            }
        }
        // targets[s]: the targets of s's edges.
        const targets = try gpa.alloc(u64, @as(usize, n) * words);
        defer gpa.free(targets);
        @memset(targets, 0);
        var s: u32 = 0;
        while (s < n) : (s += 1) {
            for (a.outOf(s)) |e| targets[@as(usize, s) * words + e.to / 64] |= @as(u64, 1) << @intCast(e.to % 64);
        }
        // Visited: the same state on both paths (one path so far), and
        // pairs p < q of different states (two paths).
        const same = try gpa.alloc(bool, n);
        defer gpa.free(same);
        @memset(same, false);
        const pairs = try gpa.alloc(u64, (@as(usize, n) * n + 63) / 64);
        defer gpa.free(pairs);
        @memset(pairs, 0);
        const Pair = struct { p: u32, q: u32 };
        var work: std.ArrayList(Pair) = .empty;
        defer work.deinit(gpa);
        same[0] = true;
        try work.append(gpa, .{ .p = 0, .q = 0 });
        while (work.pop()) |pr| {
            if (pr.p != pr.q and a.final[pr.p] != 0 and a.final[pr.q] != 0) return true;
            for (a.outOf(pr.p)) |e| {
                const x = e.to;
                const row_q = targets[@as(usize, pr.q) * words ..][0..words];
                const row_x = compat[@as(usize, x) * words ..][0..words];
                for (row_q, row_x, 0..) |wq, wx, wi| {
                    var bits = wq & wx;
                    while (bits != 0) {
                        const bit: u6 = @intCast(@ctz(bits));
                        bits &= bits - 1;
                        const y: u32 = @intCast(wi * 64 + bit);
                        if (pr.p == pr.q) {
                            if (x == y) {
                                if (!same[x]) {
                                    same[x] = true;
                                    try work.append(gpa, .{ .p = x, .q = x });
                                }
                                continue;
                            }
                            // Each unordered pair is reached both ways from
                            // one state: take it once.
                            if (y < x) continue;
                        } else if (x == y) {
                            // Two different paths meet in one state.
                            return true;
                        }
                        const lo = @min(x, y);
                        const hi = @max(x, y);
                        const key = @as(usize, lo) * n + hi;
                        if (pairs[key / 64] & (@as(u64, 1) << @intCast(key % 64)) != 0) continue;
                        pairs[key / 64] |= @as(u64, 1) << @intCast(key % 64);
                        try work.append(gpa, .{ .p = lo, .q = hi });
                    }
                }
            }
        }
        return false;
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

    /// Where each tag took part in a match: byte offsets, or unset.
    pub const Span = struct {
        start: u32,
        end: u32,

        pub const unset = std.math.maxInt(u32);

        pub fn took(s: Span) bool {
            return s.start != unset and s.end != unset;
        }
    };

    /// Matches `text` (valid UTF-8) in one pass (rules.md §9.2, §9.6): at
    /// most one path per state, capture offsets copied only with paths.
    /// Returns the spans of the tags in the one reading, or null when the
    /// pattern doesn't accept the text. The spans are allocated with `gpa`.
    pub fn match(a: *const Automaton, gpa: Allocator, text: []const u8) Allocator.Error!?[]Span {
        const nt = a.tags.len;
        const width = 2 * nt;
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
            const c = text[i];
            var len: usize = 1;
            var cp: u21 = c;
            if (c >= 0x80) {
                len = std.unicode.utf8ByteSequenceLength(c) catch 1;
                cp = std.unicode.utf8Decode(text[i .. i + len]) catch 0xFFFD;
            }
            var next_len: usize = 0;
            for (cur[0..cur_len]) |st| {
                for (a.outOf(st)) |e| {
                    if (seen[e.to] or !a.reads(e.to, cp)) continue;
                    seen[e.to] = true;
                    next[next_len] = e.to;
                    next_len += 1;
                    const dst = next_slots[e.to * width ..][0..width];
                    @memcpy(dst, cur_slots[st * width ..][0..width]);
                    apply(a.seqs[e.seq], dst, @intCast(i));
                }
            }
            for (next[0..next_len]) |st| seen[st] = false;
            std.mem.swap([]u32, &cur, &next);
            std.mem.swap([]u32, &cur_slots, &next_slots);
            cur_len = next_len;
            i += len;
        }
        if (i < text.len) return null;
        for (cur[0..cur_len]) |st| {
            if (a.final[st] == 0) continue;
            const slots = cur_slots[st * width ..][0..width];
            apply(a.seqs[a.final[st] - 1], slots, @intCast(text.len));
            const spans = try gpa.alloc(Span, nt);
            for (spans, 0..) |*sp, t| sp.* = .{ .start = slots[2 * t], .end = slots[2 * t + 1] };
            return spans;
        }
        return null;
    }

    fn apply(events: []const Event, slots: []u32, at: u32) void {
        for (events) |e| slots[e] = at;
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
        const a = (try b.finish(out, try b.seq(x, y))).?;
        const m = try a.match(gpa, "123");
        defer if (m) |s| gpa.free(s);
        try testing.expect(m != null);
        try testing.expect((try a.match(gpa, "")) == null);
    }
}
