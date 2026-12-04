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

    const none = std.math.maxInt(u32);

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
