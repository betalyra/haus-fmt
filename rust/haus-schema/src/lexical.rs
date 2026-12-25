//! What schema files have in common with data files (spec §14): whitespace
//! and comments, strings, and the haus values written in them. Each is found
//! in the text by its ends and read by the data parser, so that a mistake in
//! one has the code it has in data (`lone-carriage-return`,
//! `control-character`, `bidi-control`, `invalid-escape`,
//! `unterminated-string`, …).
//!
//! The readers of a schema file ([`syntax`](crate::syntax) and that of the
//! rule language, [`rulelang::syntax`](crate::rulelang::syntax)) take every
//! blank and every string from here, where they stand: nothing is read that
//! wasn't checked, and nothing is checked as something else than it is read
//! as (`"""a"` is two strings in a pattern, spec/rules.md §3.2, and the
//! start of a block string in an example).
//!
//! What ends a token is ASCII, and in UTF-8 an ASCII byte is never part of
//! another character: so the ends are looked for in bytes, and the text is
//! sliced only at them.

use crate::syntax::Fail;
use haus::Value;

/// The values of `text[start..end]`, or the data parser's first mistake there.
fn read(text: &str, start: usize, end: usize) -> Result<Vec<Value>, Fail> {
    haus::parse(&text[start..end]).map_err(|e| (start + e.offset, e.code, e.reason))
}

/// After the whitespace and comments at `start`.
pub(crate) fn blanks(text: &str, start: usize) -> Result<usize, Fail> {
    let b = text.as_bytes();
    let mut i = start;
    // Spaces, tabs and line feeds alone have no mistake.
    let mut plain = true;
    while let Some(&c) = b.get(i) {
        let after = match c {
            b' ' | b'\t' | b'\n' => {
                i += 1;
                continue;
            }
            b'\r' => i + 1,
            b'/' if b[i..].starts_with(b"//") => b[i..].iter().position(|&c| c == b'\n').map_or(b.len(), |n| i + n),
            // Unterminated: the data parser says so.
            b'/' if b[i..].starts_with(b"/*") => after_comment(b, i).unwrap_or(b.len()),
            _ => break,
        };
        (i, plain) = (after, false);
    }
    if !plain {
        read(text, start, i)?;
    }
    Ok(i)
}

/// The basic string at `start` (at its `"`): its value, and where the text after it starts.
pub(crate) fn string(text: &str, start: usize) -> Result<(String, usize), Fail> {
    // Unterminated: the data parser says so.
    let end = after_string(text.as_bytes(), start + 1).unwrap_or(text.len());
    match read(text, start, end)?.as_slice() {
        [Value::String(s)] => Ok((s.as_str().to_owned(), end)),
        _ => Err((start, haus::ErrorCode::SchemaSyntax, "expected a string".to_owned())),
    }
}

/// After the `"` that ends the string whose text starts at `i`; None if it is unterminated.
fn after_string(b: &[u8], mut i: usize) -> Option<usize> {
    loop {
        match b.get(i)? {
            b'\\' => i += 2,
            b'"' => return Some(i + 1),
            b'\n' => return None,
            _ => i += 1,
        }
    }
}

/// After the `"""` that ends the block string whose text starts at `i`; None if it is unterminated.
fn after_block_string(b: &[u8], mut i: usize) -> Option<usize> {
    loop {
        match b.get(i)? {
            b'\\' => i += 2,
            b'"' if b[i..].starts_with(b"\"\"\"") => return Some(i + 3),
            _ => i += 1,
        }
    }
}

/// After the `*/` that ends the (nested) block comment starting at `i`; None if it is unterminated.
fn after_comment(b: &[u8], mut i: usize) -> Option<usize> {
    let mut depth = 0usize;
    loop {
        let rest = b.get(i..)?;
        if rest.starts_with(b"/*") {
            depth += 1;
            i += 2;
        } else if rest.starts_with(b"*/") {
            depth -= 1;
            i += 2;
            if depth == 0 {
                return Some(i);
            }
        } else if rest.is_empty() {
            return None;
        } else {
            i += 1;
        }
    }
}

/// The bracket that closes the one at `i`, in haus values: strings, block
/// strings and comments are skipped. None if there is none.
pub(crate) fn closing(b: &[u8], i: usize) -> Option<usize> {
    let mut depth = 0usize;
    let mut k = i;
    while let Some(&c) = b.get(k) {
        k = match c {
            b'(' | b'[' | b'{' => {
                depth += 1;
                k + 1
            }
            b')' | b']' | b'}' => {
                depth = depth.checked_sub(1)?;
                if depth == 0 {
                    return Some(k);
                }
                k + 1
            }
            b'"' if b[k..].starts_with(b"\"\"\"") => after_block_string(b, k + 3)?,
            b'"' => after_string(b, k + 1)?,
            b'/' if b[k..].starts_with(b"//") => k + b[k..].iter().position(|&c| c == b'\n')?,
            b'/' if b[k..].starts_with(b"/*") => after_comment(b, k)?,
            _ => k + 1,
        };
    }
    None
}

/// Where the haus value starting at `i` ends (spec/grammar.ebnf `value`): a
/// string, bytes, a number, an array, a record, or a tag with its payload
/// (only spaces and tabs between them). None if no value starts there. The
/// data parser reads the text up to there, and says what is wrong with it.
pub(crate) fn value_end(b: &[u8], i: usize) -> Option<usize> {
    let word_end = |i: usize| i + b[i..].iter().take_while(|c| c.is_ascii_alphanumeric() || **c == b'_').count();
    match *b.get(i)? {
        b'"' if b[i..].starts_with(b"\"\"\"") => after_block_string(b, i + 3).or(Some(b.len())),
        b'"' => after_string(b, i + 1).or(Some(b.len())),
        b'x' if b.get(i + 1) == Some(&b'"') => after_string(b, i + 2).or(Some(b.len())),
        b'[' | b'{' => Some(closing(b, i).map_or(b.len(), |end| end + 1)),
        b'-' | b'0'..=b'9' => {
            let hex = b[i..].starts_with(b"0x") || b[i..].starts_with(b"-0x");
            let mut end = i + 1;
            while let Some(&c) = b.get(end) {
                let sign = matches!(c, b'+' | b'-') && !hex && matches!(b[end - 1], b'e' | b'E');
                if !(c.is_ascii_alphanumeric() || c == b'_' || c == b'.' || sign) {
                    break;
                }
                end += 1;
            }
            Some(end)
        }
        c if c.is_ascii_uppercase() => {
            let end = word_end(i);
            let after = end + b[end..].iter().take_while(|c| matches!(c, b' ' | b'\t')).count();
            match b.get(after) {
                Some(b'(' | b'{') => Some(closing(b, after).map_or(b.len(), |close| close + 1)),
                _ => Some(end),
            }
        }
        _ => None,
    }
}
