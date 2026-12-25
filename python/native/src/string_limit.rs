//! The limits of the pure code on the Rust parser: the one place where the
//! two differ.
//!
//! The pure code has the limit `max_string_length`, for each string, key, tag
//! and byte string, and none for a whole text. The Rust parser has one for a
//! whole text, `max_text_length`, and none for a string. So the Rust parser
//! reads a text of any length here ([`limits`]), and a text with a longer
//! string than the pure code allows is left to it ([`fits`]): it reports the
//! error. Once the pure code has the text limit (spec §7.2), this module
//! goes, and its limit is passed on as it is.

use haus::Value;

/// The limits of the Rust parser for those of a `haus.Limits`: the same, but
/// a depth of at most the Rust parser's maximum, 256 (deeper text falls back
/// to the pure code, which reads up to 512 levels), and no limit of the text.
pub fn limits(max_depth: usize, max_number_length: usize, max_exponent: u64) -> haus::Limits {
    haus::Limits {
        max_depth: max_depth.min(haus::MAX_SUPPORTED_DEPTH),
        max_number_length,
        // u64::MAX is no limit in Rust: one less is the largest that is one.
        max_exponent: max_exponent.min(u64::MAX - 1),
        max_text_length: usize::MAX,
    }
}

/// The values of `text`, if it is valid haus and [`fits`].
pub fn parse(text: &str, limits: &haus::Limits, max_string_length: usize) -> Option<Vec<Value>> {
    haus::parse_with(text, limits).ok().filter(|values| fits(text, values, max_string_length))
}

/// Whether no string, key, tag or byte string of `text`, which has the
/// values `values`, is longer than `max` characters. False too for some that
/// aren't, where a string has text like a long byte string in it: the pure
/// code then reads the text.
fn fits(text: &str, values: &[Value], max: usize) -> bool {
    // None is longer than the text.
    text.len() <= max || (byte_strings_fit(text, max) && strings_fit(values, max))
}

/// [`fits`] for a text that isn't parsed yet: true for one that isn't haus.
pub fn text_fits(text: &str, limits: &haus::Limits, max: usize) -> bool {
    text.len() <= max || haus::parse_with(text, limits).map_or(true, |values| fits(text, &values, max))
}

/// A byte string's length is that between its quotes, with the blanks there.
fn byte_strings_fit(text: &str, max: usize) -> bool {
    text.match_indices("x\"").all(|(at, open)| {
        let digits = text[at + open.len()..].bytes().take_while(|b| b.is_ascii_hexdigit() || matches!(b, b' ' | b'\t'));
        digits.count() <= max
    })
}

fn strings_fit(values: &[Value], max: usize) -> bool {
    let short = |s: &str| s.len() <= max || s.chars().count() <= max;
    let mut pending: Vec<&Value> = values.iter().collect();
    while let Some(v) = pending.pop() {
        let fits = match v {
            Value::String(s) => short(s.as_str()),
            Value::Number(_) | Value::Bytes(_) => true,
            Value::Array(items) => {
                pending.extend(items.iter());
                true
            }
            Value::Record(entries) => {
                pending.extend(entries.iter().map(|(_, v)| v));
                entries.iter().all(|(k, _)| short(k))
            }
            Value::Variant { tag, args } => {
                pending.extend(args.iter());
                short(tag.as_str())
            }
        };
        if !fits {
            return false;
        }
    }
    true
}
