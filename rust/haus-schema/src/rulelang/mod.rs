//! The rule language (spec/rules.md): a type's rule, written after its
//! definition in any schema file, and the character sets, named patterns
//! and functions it uses.
//!
//! - [`syntax`]: the trees, and the reader the schema file's parser calls
//!   where a part of the rule language stands. A schema file's
//!   [`crate::syntax::File`] holds them.
//! - `compile`: the load checks of §8, in their order, giving each type with
//!   a rule its compiled form in a [`haus::rules::Program`], which
//!   [`crate::Schema`] checks every value of the type with (§9) and which
//!   haus-fmt-build gives generated code, and its [`Certificate`]: what the
//!   rule costs at most (§7.4, §7.5).
//! - [`batch`]: one schema file's rules alone, as the batch format of the
//!   differential runners reads them (Appendix A).

pub mod batch;
mod compile;
mod expr;
mod pattern;
pub mod syntax;

pub use compile::{Argument, Certificate, Compiled, Use};
pub(crate) use compile::{Item, Loader, Steps, TypeItem, path};

use crate::cost::OverBudget;
use haus::ErrorCode as Code;

/// An error of a file's rules, at a place of the file.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct RuleError {
    pub code: Code,
    pub pos: usize,
    pub message: String,
}

type R<T> = Result<T, RuleError>;
type Over = OverBudget;

impl OverBudget {
    fn at(self, pos: usize) -> RuleError {
        RuleError { code: Code::SchemaTooLarge, pos, message: self.reason() }
    }
}

fn invalid<T>(pos: usize, m: impl Into<String>) -> R<T> {
    Err(RuleError { code: Code::RuleInvalid, pos, message: m.into() })
}

fn too_large<T>(pos: usize, m: impl Into<String>) -> R<T> {
    Err(RuleError { code: Code::RuleTooLarge, pos, message: m.into() })
}
