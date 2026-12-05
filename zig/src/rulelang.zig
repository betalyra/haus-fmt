//! The rule language (spec/rules.md): rules on types, written in schema
//! files beside the types' definitions, checked when a schema is loaded and
//! on every value of a type with a rule.
//!
//! - `syntax`: the definitions and rules as written (§3);
//! - `check`: loading them, step by step and in the order of errors of §8;
//! - `glushkov`: patterns as position automata, their ambiguity check and
//!   matcher, a deterministic automaton built at load (§5.5, §9.2, §9.6);
//! - `eval`: a loaded rule and checking a value with it (§9).

pub const syntax = @import("rulelang/syntax.zig");
pub const check = @import("rulelang/check.zig");
pub const glushkov = @import("rulelang/glushkov.zig");
pub const eval = @import("rulelang/eval.zig");

pub const Item = check.Item;
pub const TypeRule = eval.TypeRule;
pub const FileRules = eval.FileRules;
pub const Verdict = eval.Verdict;
pub const Message = eval.Message;
pub const RVal = eval.RVal;

test {
    _ = syntax;
    _ = check;
    _ = glushkov;
    _ = eval;
    _ = @import("rulelang/tests.zig");
}
