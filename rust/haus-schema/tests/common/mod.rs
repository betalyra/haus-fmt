//! One schema file's rules through the batch interface
//! ([`haus_schema::rulelang::batch`]), with the names the rules_* tests
//! use (they come from the rule language's Rust spike): a file compiles to
//! [`Rules`] or fails with an [`Error`] of a [`Code`], and
//! [`Rules::check`] checks the value `TYPE(s)` with a type's rule.

#![allow(dead_code)]

use haus::ErrorCode;
use haus_schema::rulelang::batch::{self, BatchRules};
use std::fmt;

/// The codes of a rules file that doesn't load.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Code {
    /// `schema-syntax`
    Syntax,
    /// `rule-invalid`
    Invalid,
    /// `rule-too-large`
    TooLarge,
    /// `schema-too-large`
    SchemaTooLarge,
}

#[derive(Debug, Clone)]
pub struct Error {
    pub code: Code,
    pub message: String,
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{:?}: {}", self.code, self.message)
    }
}

/// A value a rule rejects, with the message.
#[derive(Debug, Clone)]
pub struct Rejected {
    pub message: String,
}

#[derive(Debug)]
pub struct Rules(BatchRules);

impl Rules {
    pub fn compile(src: &str) -> Result<Rules, Error> {
        batch::load(src).map(Rules).map_err(|(code, message)| {
            let code = match code {
                ErrorCode::RuleInvalid => Code::Invalid,
                ErrorCode::RuleTooLarge => Code::TooLarge,
                ErrorCode::SchemaTooLarge => Code::SchemaTooLarge,
                _ => Code::Syntax,
            };
            Error { code, message }
        })
    }

    /// The value `TYPE(s)`, checked by the rule of `ty` only.
    pub fn check(&self, ty: &str, s: &str) -> Result<(), Rejected> {
        reject(self.0.check(ty, s))
    }

    /// The value without payload whose tag is `tag`, checked by the tag clause of `ty` only.
    pub fn check_tag(&self, ty: &str, tag: &str) -> Result<(), Rejected> {
        reject(self.0.check_tag(ty, tag))
    }
}

fn reject(r: Option<Result<(), String>>) -> Result<(), Rejected> {
    match r {
        None => Err(Rejected { message: "not a type of these rules".into() }),
        Some(r) => r.map_err(|message| Rejected { message }),
    }
}
