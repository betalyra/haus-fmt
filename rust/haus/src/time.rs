//! `std/time` (spec §13.2): its types, each a tag around one string that the
//! type's rule accepts. The rules are the module's, written in the rule
//! language in `spec/std/time.schema.haus` (spec/std/time.md gives the
//! reasons), and checked here by the rule engine ([`crate::rules`]) with
//! their compiled form, generated from that file by haus-fmt-build.
//!
//! The types are built in (spec §15): a value that isn't the type's tag
//! around one string is `type-mismatch`, and a string the rule rejects is
//! `invalid-time`, at the string, not `rule-rejected`.
//!
//! Each type keeps its text: checked, never converted. Codecs map them to
//! `jiff`, `chrono` or `time` types (spec §13.4).

use crate::de::{Decode, Decoder, mismatch, variant};
use crate::rule::tagged;
use crate::ser::{self, Encode};
use crate::time_rules::__haus_rules as rules;
use crate::{DecodeError, ErrorCode, Ruled, Value};
use std::fmt;

macro_rules! types {
    ($($name:ident),* $(,)?) => {
        $(
            #[doc = concat!("`", stringify!($name), "(\"…\")`, checked by its rule in std/time.")]
            #[derive(Debug, Clone, PartialEq, Eq, Hash)]
            pub struct $name(String);

            impl $name {
                pub const ID: &'static str = concat!("std/time#", stringify!($name));

                /// The value, if its rule accepts `text`; otherwise why not.
                pub fn new(text: impl Into<String>) -> Result<Self, String> {
                    let text = text.into();
                    checked::<rules::$name>(stringify!($name), &text, &mut 0).map(|()| $name(text))
                }

                pub fn as_str(&self) -> &str {
                    &self.0
                }
            }

            impl fmt::Display for $name {
                fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
                    f.write_str(&self.0)
                }
            }

            impl Decode for $name {
                fn decode_with_value(v: &Value, d: Decoder) -> Result<crate::de::Seen<Self>, DecodeError> {
                    crate::de::encoded(Self::decode_with(v, d), d)
                }

                fn decode_with(v: &Value, d: Decoder) -> Result<Self, DecodeError> {
                    const NAME: &str = stringify!($name);
                    match variant(v, d, NAME)? {
                        // The string is a payload, a level of its own (spec §7).
                        (NAME, [string @ Value::String(s)], d) => {
                            d.payload()?.read(string)?;
                            let mut steps = 0;
                            let checked = rules::$name::check(v, &mut steps);
                            d.steps(steps)?;
                            checked.map(|()| $name(s.to_string())).map_err(|why| {
                                DecodeError::new(ErrorCode::InvalidTime, rejected(NAME, s, &why)).index(0).tag(NAME)
                            })
                        }
                        (NAME, ..) => Err(DecodeError::new(
                            ErrorCode::TypeMismatch,
                            concat!("write ", stringify!($name), "(\"…\") with one string"),
                        )),
                        _ => Err(mismatch(NAME, v)),
                    }
                }
            }

            impl Encode for $name {
                fn encode_with(&self, e: ser::Encoder) -> Result<Value, crate::EncodeError> {
                    ser::tagged(stringify!($name), e, |e| [e.string(&self.0)])
                }
            }
        )*

        /// The names of the types of std/time.
        pub const TYPES: [&str; [$(stringify!($name)),*].len()] = [$(stringify!($name)),*];

        /// Whether `text` is a valid value of the std/time type `ty`, by the
        /// type's rule, and if not, why.
        pub fn check(ty: &str, text: &str) -> Result<(), String> {
            check_counted(ty, text, &mut 0)
        }

        /// [`check`], the steps the rule takes added to `steps` (spec §15,
        /// "The cost of decoding").
        pub fn check_counted(ty: &str, text: &str, steps: &mut u64) -> Result<(), String> {
            match ty {
                $(stringify!($name) => checked::<rules::$name>(ty, text, steps),)*
                _ => Err(format!("{ty} is not a std/time type")),
            }
        }
    };
}

types!(Date, Time, DateTime, Instant, ZonedDateTime, Duration, YearMonth, TimeZone);

/// `ty("text")` checked by the rule `R`: the message of `invalid-time` if it rejects it.
fn checked<R: Ruled>(ty: &str, text: &str, steps: &mut u64) -> Result<(), String> {
    R::check(&tagged(ty, text), steps).map_err(|why| rejected(ty, text, &why))
}

fn rejected(ty: &str, text: &str, why: &str) -> String {
    format!("\"{}\" is not a valid {ty}: {why}", crate::scan::shown(text))
}
