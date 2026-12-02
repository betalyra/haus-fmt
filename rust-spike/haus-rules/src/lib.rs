//! A clean-room spike of the proposed haus rule language (design draft 2), for
//! `std/time` only: string arguments, no number arguments, nested binders, tag
//! patterns or examples run.
//!
//! [`Rules::compile`] parses a rules file and runs every load check;
//! [`Rules::check`] checks a value of a rule type.

pub mod ast;
mod compile;
mod eval;
mod lexer;
mod parser;
pub mod pattern;

pub use compile::Rules;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Code {
    /// `schema-syntax`
    Syntax,
    /// `rule-invalid`
    Invalid,
    /// `rule-too-large`
    TooLarge,
}

impl Code {
    pub fn name(self) -> &'static str {
        match self {
            Code::Syntax => "schema-syntax",
            Code::Invalid => "rule-invalid",
            Code::TooLarge => "rule-too-large",
        }
    }
}

/// An error of the rules file.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Error {
    pub code: Code,
    pub line: ast::Line,
    pub message: String,
}

impl Error {
    pub fn new(code: Code, line: ast::Line, message: &str) -> Error {
        Error { code, line, message: message.to_string() }
    }
}

impl std::fmt::Display for Error {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{} (line {}): {}", self.code.name(), self.line, self.message)
    }
}

/// A value its rule rejects: `rule-rejected` with the type and the message.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Rejected {
    pub type_name: String,
    pub message: String,
}
