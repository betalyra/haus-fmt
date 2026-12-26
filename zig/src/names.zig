//! The names of a schema's files: types, parameters, field keys, tags, and
//! those of the rule language. Each is read once where it is written; after
//! that it is a pointer, so that copying a member or comparing two names
//! costs the same whatever their length (spec §14, "The work of loading").

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Name = struct {
    text: []const u8,
    /// Its place among all names, shorter ones first, then by their bytes
    /// (`order`); names sort by it without being read again.
    rank: u32 = 0,
    /// What a pass over the schema notes about the name: `value` holds
    /// when `mark` is the pass's own number (`Names.nextMark`).
    mark: u32 = 0,
    value: u32 = 0,

    /// Notes `value` under `mark`; false if the name had a value under it.
    pub fn note(n: *Name, mark: u32, value: u32) bool {
        if (n.mark == mark) return false;
        n.mark = mark;
        n.value = value;
        return true;
    }

    pub fn noted(n: *const Name, mark: u32) ?u32 {
        return if (n.mark == mark) n.value else null;
    }
};

/// The order of names: by length, then by their bytes.
pub fn order(a: []const u8, b: []const u8) std.math.Order {
    if (a.len != b.len) return std.math.order(a.len, b.len);
    return std.mem.order(u8, a, b);
}

/// Every name once, found through a radix trie: an edge is labelled with a
/// part of a name, and the children of a node start with different bytes.
/// Finding a name takes time linear in its length, whatever the others are.
pub const Names = struct {
    arena: Allocator,
    nodes: std.ArrayList(Node) = .empty,
    list: std.ArrayList(*Name) = .empty,
    mark: u32 = 0,
    /// The last name read for each value of a hash's top bits: a schema
    /// repeats its names, which are then found without the trie.
    recent: []?*Name,

    const recent_bits = 8;

    const Node = struct {
        label: []const u8 = "",
        /// The label's first byte, kept here for the walk along the siblings.
        first: u8 = 0,
        child: u32 = 0,
        sibling: u32 = 0,
        name: ?*Name = null,
    };

    pub fn init(arena: Allocator) Allocator.Error!Names {
        const recent = try arena.alloc(?*Name, 1 << recent_bits);
        @memset(recent, null);
        var n: Names = .{ .arena = arena, .recent = recent };
        try n.nodes.append(arena, .{});
        return n;
    }

    /// The name `text`, which is kept, not copied.
    pub fn intern(n: *Names, text: []const u8) Allocator.Error!*Name {
        const recent = &n.recent[@intCast(std.hash.Wyhash.hash(0, text) >> (64 - recent_bits))];
        if (recent.*) |name| if (std.mem.eql(u8, name.text, text)) return name;
        const name = try n.inTrie(text);
        recent.* = name;
        return name;
    }

    fn inTrie(n: *Names, text: []const u8) Allocator.Error!*Name {
        var at: u32 = 0;
        var rest = text;
        while (rest.len > 0) {
            var c = n.nodes.items[at].child;
            while (c != 0 and n.nodes.items[c].first != rest[0]) c = n.nodes.items[c].sibling;
            if (c == 0) {
                c = try n.add(.{ .label = rest, .first = rest[0], .sibling = n.nodes.items[at].child });
                n.nodes.items[at].child = c;
                at = c;
                break;
            }
            const label = n.nodes.items[c].label;
            const same = std.mem.findDiff(u8, label, rest) orelse label.len;
            if (same < label.len) {
                // The edge is cut where the two part: its end moves down.
                const old = n.nodes.items[c];
                const low = try n.add(.{ .label = label[same..], .first = label[same], .child = old.child, .name = old.name });
                n.nodes.items[c] = .{ .label = label[0..same], .first = label[0], .child = low, .sibling = old.sibling };
            }
            at = c;
            rest = rest[same..];
        }
        if (n.nodes.items[at].name) |found| return found;
        const name = try n.arena.create(Name);
        name.* = .{ .text = text };
        n.nodes.items[at].name = name;
        try n.list.append(n.arena, name);
        return name;
    }

    /// The name `text`, if it was read.
    pub fn find(n: *const Names, text: []const u8) ?*Name {
        var at: u32 = 0;
        var rest = text;
        while (rest.len > 0) {
            at = n.nodes.items[at].child;
            while (at != 0 and n.nodes.items[at].first != rest[0]) at = n.nodes.items[at].sibling;
            if (at == 0 or !std.mem.startsWith(u8, rest, n.nodes.items[at].label)) return null;
            rest = rest[n.nodes.items[at].label.len..];
        }
        return n.nodes.items[at].name;
    }

    fn add(n: *Names, node: Node) Allocator.Error!u32 {
        if (n.nodes.items.len == std.math.maxInt(u32)) return error.OutOfMemory;
        try n.nodes.append(n.arena, node);
        return @intCast(n.nodes.items.len - 1);
    }

    /// Ranks every name read so far.
    pub fn rankAll(n: *Names) Allocator.Error!void {
        const sorted = try n.arena.dupe(*Name, n.list.items);
        std.mem.sort(*Name, sorted, {}, struct {
            fn less(_: void, a: *Name, b: *Name) bool {
                return order(a.text, b.text) == .lt;
            }
        }.less);
        for (sorted, 1..) |name, i| name.rank = @intCast(i);
    }

    pub fn nextMark(n: *Names) u32 {
        n.mark += 1;
        return n.mark;
    }
};

test "a name is one, and shorter names come first" {
    var state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer state.deinit();
    var n = try Names.init(state.allocator());
    const list = [_][]const u8{ "abcd", "abxy", "ab", "", "b", "abcdef", "abc" };
    var first: [list.len]*Name = undefined;
    for (list, &first) |t, *x| x.* = try n.intern(t);
    for (list, first) |t, x| {
        try std.testing.expectEqual(x, try n.intern(t));
        try std.testing.expectEqualStrings(t, x.text);
    }
    try n.rankAll();
    try std.testing.expect(first[4].rank < first[2].rank and first[2].rank < first[6].rank and first[0].rank < first[1].rank);
}
