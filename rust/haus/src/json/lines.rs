//! JSON Lines read as they arrive (spec §16 "Streams"): line by line, as a
//! stream reader reads its items (§6). A line has at most the text limit's
//! characters, its line end not counted, and no more than that is held.

use super::{FromJson, line_json, typed_line};
use crate::error::Position;
use crate::json::read::Form;
use crate::{Encode, Error, ErrorCode, Limits, SyntaxError, Value};
use std::io::{BufRead, ErrorKind};

/// The values of schema-based JSON Lines read from `input`, as `T`, one line
/// at a time, as [`from_str_all`](super::from_str_all) reads them. A line may
/// hold at most 16 Mi characters (spec §16). The iterator ends after the first error.
pub fn decode<T: FromJson + Encode, R: BufRead>(input: R) -> impl Iterator<Item = Result<T, Error>> {
    decode_with(input, Limits::default())
}

/// [`decode`], with `limits`: the text limit is that of each line.
pub fn decode_with<T: FromJson + Encode, R: BufRead>(
    input: R,
    limits: Limits,
) -> impl Iterator<Item = Result<T, Error>> {
    Lines::new(input, limits, |i, line, limits| typed_line(i, line, limits))
}

/// The values of self-describing JSON Lines read from `input`, one line at
/// a time, as [`from_haus_json_lines`](super::from_haus_json_lines) reads
/// them, within `limits`. The iterator ends after the first error.
pub fn haus_values<R: BufRead>(input: R, limits: Limits) -> impl Iterator<Item = Result<Value, Error>> {
    Lines::new(input, limits, |i, line, limits| {
        line_json(i, line, limits, Form::SelfDescribing, |json| Ok(super::from_self_describing(json, limits)?))
    })
}

/// The lines of `input`, each read by `read` with its index.
struct Lines<R, F> {
    input: R,
    limits: Limits,
    read: F,
    index: usize,
    done: bool,
}

impl<R: BufRead, T, F: Fn(usize, &str, &Limits) -> Result<T, Error>> Lines<R, F> {
    fn new(input: R, limits: Limits, read: F) -> Self {
        Lines { input, limits, read, index: 0, done: false }
    }

    /// The next line without its line feed, or None at the end of the input.
    fn line(&mut self) -> Result<Option<String>, Error> {
        let mut line = Line::default();
        loop {
            let piece = match self.input.fill_buf() {
                Err(e) if e.kind() == ErrorKind::Interrupted => continue,
                piece => piece?,
            };
            let (part, ended) = match piece.iter().position(|&b| b == b'\n') {
                Some(at) => (&piece[..at], true),
                None => (piece, piece.is_empty()),
            };
            let end = piece.is_empty();
            let used = part.len() + usize::from(ended && !end);
            let valid = line.add(part, ended);
            self.input.consume(used);
            let at = Position { offset: 0, line: self.index + 1, column: 1 };
            // The characters before an invalid byte are counted first (spec §7.2).
            if line.longer(self.index == 0, valid, self.limits.max_text_length) {
                let reason =
                    format!("JSON Lines: line {} is longer than {} characters", at.line, self.limits.max_text_length);
                let start = if line.has_mark(self.index == 0) { Position { offset: 3, column: 2, ..at } } else { at };
                return Err(SyntaxError::new(ErrorCode::TextTooLong, reason, start).into());
            }
            if !valid {
                return Err(SyntaxError::new(ErrorCode::InvalidUtf8, "invalid UTF-8", at.after(&line.text)).into());
            }
            match (ended, end && line.is_empty(self.index)) {
                (true, true) => return Ok(None),
                (true, false) => return Ok(Some(line.text)),
                _ => {}
            }
        }
    }
}

/// A line as it is read: its text, checked for UTF-8 piece by piece, and its characters.
#[derive(Default)]
struct Line {
    text: String,
    characters: usize,
    /// The start of a character whose other bytes haven't arrived: at most 3 bytes.
    incomplete: Vec<u8>,
}

impl Line {
    /// Adds the bytes of `part` up to the first that isn't UTF-8: whether
    /// there is none. A character cut off at the end waits, unless the line `ended`.
    fn add(&mut self, part: &[u8], ended: bool) -> bool {
        let joined;
        let bytes = match self.incomplete.is_empty() {
            true => part,
            false => {
                joined = [std::mem::take(&mut self.incomplete).as_slice(), part].concat();
                &joined
            }
        };
        let (text, rest, waits) = match std::str::from_utf8(bytes) {
            Ok(text) => (text, &[][..], true),
            Err(e) => {
                let (text, rest) = bytes.split_at(e.valid_up_to());
                (std::str::from_utf8(text).unwrap_or_default(), rest, e.error_len().is_none() && !ended)
            }
        };
        self.text.push_str(text);
        self.characters += text.chars().count();
        if waits {
            self.incomplete = rest.to_owned();
        }
        waits
    }

    /// Whether it starts with a byte order mark that is ignored: on the first line.
    fn has_mark(&self, first: bool) -> bool {
        first && self.text.starts_with('\u{FEFF}')
    }

    /// Whether it has more than `max` characters, its line end not counted: a
    /// carriage return at the end may be part of that, but not before a byte
    /// that isn't UTF-8 (the line isn't `valid`).
    fn longer(&self, first: bool, valid: bool, max: usize) -> bool {
        let not_counted = usize::from(self.has_mark(first)) + usize::from(valid && self.text.ends_with('\r'));
        self.characters - not_counted.min(self.characters) > max
    }

    /// Whether nothing was read of line `index`: a byte order mark alone is no line.
    fn is_empty(&self, index: usize) -> bool {
        self.text.is_empty() || (index == 0 && self.text == "\u{FEFF}")
    }
}

impl<R: BufRead, T, F: Fn(usize, &str, &Limits) -> Result<T, Error>> Iterator for Lines<R, F> {
    type Item = Result<T, Error>;

    fn next(&mut self) -> Option<Self::Item> {
        if self.done {
            return None;
        }
        // The limits are checked whatever the input holds, nothing too (spec §7.3).
        let supported = match self.limits.unsupported() {
            Some(reason) if self.index == 0 => Err(SyntaxError::at("", 0, ErrorCode::UnsupportedDepth, reason).into()),
            _ => Ok(()),
        };
        let result = match supported.and_then(|()| self.line()) {
            Ok(None) => {
                self.done = true;
                return None;
            }
            Ok(Some(line)) => (self.read)(self.index, &line, &self.limits),
            Err(e) => Err(e),
        };
        self.index += 1;
        self.done = result.is_err();
        Some(result)
    }
}
