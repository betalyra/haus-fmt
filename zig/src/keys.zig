//! Telling a record's keys apart by their hashes. Keys can be made to
//! collide, so the hashes only ever say that keys are different: where they
//! don't, something else decides, in linear time whatever the keys are.

const std = @import("std");

/// So few keys are compared with each other instead.
pub const pairwise = 8;

/// A table of hashes with open addressing: a power of two of slots, at most
/// half of them used, 0 for an empty one.
pub const Hashes = struct {
    slots: []u64,
    /// The used slots that may still be passed on the way to an empty one.
    steps: usize,

    /// The slots for `n` keys.
    pub fn sizeFor(n: usize) error{OutOfMemory}!usize {
        return std.math.ceilPowerOfTwo(usize, 2 * n) catch error.OutOfMemory;
    }

    pub fn init(slots: []u64) Hashes {
        @memset(slots, 0);
        return .{ .slots = slots, .steps = 2 * slots.len };
    }

    /// Adds a key. False if its hash is in the table already, or the hashes
    /// crowd so much that the steps ran out: the key may be a duplicate.
    pub fn add(h: *Hashes, key: []const u8) bool {
        const hash = std.hash.Wyhash.hash(0, key) | 1;
        // The top bits, which `| 1` leaves as they are.
        var i: usize = @intCast(std.math.shr(u64, hash, 64 - @ctz(h.slots.len)));
        while (h.slots[i] != 0) : (i = (i + 1) & (h.slots.len - 1)) {
            if (h.slots[i] == hash or h.steps == 0) return false;
            h.steps -= 1;
        }
        h.slots[i] = hash;
        return true;
    }
};

test "hashes: different keys, a duplicate, and keys that crowd" {
    var slots: [64]u64 = undefined;
    var h: Hashes = .init(slots[0..try Hashes.sizeFor(26)]);
    for (0..26) |i| try std.testing.expect(h.add(&.{@intCast('a' + i)}));
    try std.testing.expect(!h.add("k"));
    h.steps = 0;
    var added: usize = 0;
    while (h.add(&.{@intCast('A' + added)})) added += 1;
    try std.testing.expect(added < 26);
}
