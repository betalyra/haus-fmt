//! Package rules (packages.md §6): a package's definition of which values of
//! one of its types are values of the type, beyond the schema's shape. The
//! official rules (`@haus-fmt/money`'s `iso`, …) are in their crates.
//!
//! A rule belongs to its type's id, not to a codec: generated code checks
//! it on the value the schema decoded, before any codec of the type runs and
//! whichever codecs the application set, for the type or for any type inside
//! it, so that no codec can make a value pass it, nor fail it. A value it
//! rejects is `rule-rejected` when decoding, with the type's id and the
//! rule's name ([`crate::DecodeError::rejection`]) and its reason as the
//! message, and `cannot-encode` when encoding, at the place of the type
//! (inside a `Secret`, `invalid-secret`). haus-fmt-schema's check-only mode
//! (`Schema::check_text`) hands it the same value as decoding.
//!
//! ```
//! use haus::{Rule, Value};
//!
//! /// `@acme/codes@1#Code` (`type Code = < >`): three capital letters.
//! pub struct Iso;
//! impl Rule for Iso {
//!     const ID: &'static str = "@acme/codes@1#Code";
//!     const NAME: &'static str = "iso";
//!     fn check(value: &Value) -> Result<(), String> {
//!         match value.as_variant() {
//!             Some((tag, [])) if tag.len() == 3 && tag.bytes().all(|b| b.is_ascii_uppercase()) => Ok(()),
//!             _ => Err("not three capital letters".into()),
//!         }
//!     }
//! }
//! assert!(Iso::check(&haus::parse_one("EUR").unwrap()).is_ok());
//! assert!(Iso::check(&haus::parse_one("Eur").unwrap()).is_err());
//! ```

use crate::Value;

/// The implementation of a package's rule for one type (packages.md §6): a
/// check of the value the schema decoded. A crate that implements a rule
/// names it in its build script (`haus_build::Config::with_rule`), and the
/// generated code checks it wherever the type is decoded or encoded.
pub trait Rule {
    /// The id of the type it is the rule of: `@haus-fmt/money@1#Currency`.
    const ID: &'static str;
    /// The rule's name, as the package's manifest gives it (`rules`): `iso`.
    const NAME: &'static str;
    /// Ok if the rule accepts `value`, the value the schema decoded (spec
    /// §15: the value an encoder writes back); otherwise why not, quoting
    /// what it rejects as error messages do ([`crate::for_message`]). It
    /// must reject any value it doesn't expect, so that a modified copy of
    /// the package's schema can't slip a value past it.
    fn check(value: &Value) -> Result<(), String>;
}

/// What generated code checks a type's decoded values with: a package's
/// rule ([`Rule`], which has a name), or the type's rule in the rule
/// language (spec/rules.md), which has none: haus-fmt-build generates one
/// for each type with such a rule, checking it with its schema file's
/// compiled [`crate::rules::Program`]. A value it rejects is
/// `rule-rejected` when decoding (with the type's id, and the rule's name
/// if it has one) and `cannot-encode` when encoding.
pub trait Ruled {
    /// The id of the type it checks: `@haus-fmt/money@1#Currency`.
    const ID: &'static str;
    /// The package rule's name; None for a rule of the rule language.
    const NAME: Option<&'static str>;
    /// Ok if the rule accepts `value`, the value the schema decoded; otherwise the message.
    fn check(value: &Value) -> Result<(), String>;
}

impl<R: Rule> Ruled for R {
    const ID: &'static str = R::ID;
    const NAME: Option<&'static str> = Some(R::NAME);
    fn check(value: &Value) -> Result<(), String> {
        R::check(value)
    }
}
