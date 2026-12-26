//! A meter of the work of loading a schema (spec §14, "A meter for
//! loading"): the steps are counted as they are taken, a turn of a loop
//! each, or an operation on a row of a pattern's states (spec/rules.md
//! §9.6). No schema takes more than its text and its load cost allow,
//! unless loading does work that nothing counts: a mistake, found before
//! it takes all the time or memory there is.

pub const Steps = struct {
    left: u64 = extra,
    /// The steps for each byte of the files and each unit of the cost.
    each: u64 = for_each,

    /// Over twice the most measured, 5.2, of patterns of one position,
    /// whose rows have a table of the 128 ASCII characters each.
    pub const for_each = 16;
    /// The steps a load may take beyond those.
    pub const extra = 1 << 16;

    pub const Error = error{TooManySteps};

    /// For `n` more bytes, or units of the cost.
    pub fn allow(s: *Steps, n: u64) void {
        s.left +|= s.each *| n;
    }

    /// Counts `n` steps, before they are taken.
    pub fn take(s: *Steps, n: usize) Error!void {
        s.left = @import("std").math.sub(u64, s.left, n) catch return error.TooManySteps;
    }
};
