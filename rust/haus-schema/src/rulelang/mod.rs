//! The rule language (spec/rules.md): a type's rule, written after its
//! definition in any schema file, and the character sets, named patterns
//! and functions it uses.
//!
//! - [`syntax`]: the trees, and the reader the schema file's parser calls
//!   where a part of the rule language stands. A schema file's
//!   [`crate::syntax::File`] holds them.
//! - [`compile()`]: the load checks of §8, in their order, giving each type
//!   with a rule its compiled form in a [`haus::rules::Program`], which
//!   [`crate::Schema`] checks every value of the type with (§9) and which
//!   haus-fmt-build gives generated code.
//! - [`batch`]: one schema file's rules alone, nothing resolved, as the
//!   batch format of the differential runners reads them (Appendix A).

pub mod batch;
mod compile;
mod pattern;
pub mod syntax;

pub use compile::{
    Arg, Compiled, Item, MAX_LOAD_COST, RuleError, STD_TIME_COST, Shapes, SingleCase, TypeItem, compile, compile_in,
};
