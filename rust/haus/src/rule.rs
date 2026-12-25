//! A type's rule in the rule language (spec/rules.md), as generated code
//! checks it: haus-fmt-build generates one [`Ruled`] for each type with a
//! rule, checking it with its schema file's compiled
//! [`crate::rules::Program`].
//!
//! Generated code checks a rule on the value the schema decoded, before
//! any codec of the type runs and whichever codecs the application set,
//! for the type or for any type inside it, so that no codec can make a
//! value pass it, nor fail it. A value it rejects is `rule-rejected` when
//! decoding, with the type's id ([`crate::DecodeError::rejection`]) and the
//! rule's message, and `cannot-encode` when encoding, at the place of the
//! type (inside a `Secret`, `invalid-secret`). haus-fmt-schema's check-only
//! mode (`Schema::check_text`) checks the same value.

use crate::{List, Tag, Text, Value};

/// The rule of one type: a check of the value the schema decoded.
pub trait Ruled {
    /// The id of the type it checks: `@haus-fmt/money@1#Currency`.
    const ID: &'static str;
    /// Ok if the rule accepts `value`, the value the schema decoded (spec
    /// §15: the value an encoder writes back); otherwise its message. The
    /// steps it takes are added to `steps` ([`crate::rules::Program::check`]).
    fn check(value: &Value, steps: &mut u64) -> Result<(), String>;
}

/// `tag("text")`, for its rule to check: of any length, which the rule bounds.
pub(crate) fn tagged(tag: &str, text: &str) -> Value {
    let text = Value::String(Text::from_checked(text.to_owned()));
    Value::Variant { tag: Tag::from_valid(tag.to_owned()), args: List::from_checked(vec![text]) }
}
