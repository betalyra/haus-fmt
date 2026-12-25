//! Streams (spec §6): a file of values, each followed by a comma, read as
//! the values arrive.
//!
//! ```
//! # fn main() -> Result<(), haus::Error> {
//! let input = "Heartbeat,\nUserCreated { id: 1 },\n".as_bytes();
//! for value in haus::stream::values(input) {
//!     println!("{:?}", value?);
//! }
//! # Ok(())
//! # }
//! ```
//!
//! [`Reader`] does no I/O: push chunks of bytes, split anywhere, and get
//! every value that is complete. [`values`], [`decode`] and [`encode`] use it
//! with `std::io`; an async adapter is the same loop around `.await`.
//!
//! Memory is bounded by the largest single value, not by the stream: each
//! chunk is checked for UTF-8 as it arrives (spec §4), so what is kept is
//! text, whose characters the value limit counts.

use crate::error::Position;
use crate::parser::{parse_item, parse_rest, parse_single};
use crate::{Decode, Encode, Encoder, Error, ErrorCode, Limits, SyntaxError, Value, to_string_with};
use std::collections::VecDeque;
use std::io::{self, Read, Write};

/// How to read a stream.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Options {
    pub limits: Limits,
    /// The most characters in one top-level value (spec §7: 64 Mi).
    pub max_value_length: usize,
    /// Require a comma after every value, the last one too: a stream that
    /// ends without one is reported as cut off. Recommended for network streams.
    pub require_terminator: bool,
}

impl Default for Options {
    fn default() -> Self {
        Options { limits: Limits::default(), max_value_length: 64 * 1024 * 1024, require_terminator: false }
    }
}

/// What the scanner is inside of. It only tracks what it needs to find the
/// commas between values; the parser checks everything else.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Mode {
    Normal,
    String,
    Block,
    LineComment,
    Comment { depth: usize },
}

/// Reads a stream from chunks of bytes. An error ends the stream: every call
/// after it gives the same error.
#[derive(Debug)]
pub struct Reader {
    options: Options,
    /// Text received and not yet parsed. The current value starts at `start`;
    /// the text before it belongs to values already returned, and is dropped
    /// once per chunk rather than after each value, which would make a chunk
    /// with many values take quadratic time.
    buf: String,
    /// The start of a character whose other bytes haven't arrived: at most 3 bytes.
    incomplete: Vec<u8>,
    start: usize,
    /// How far `buf` has been scanned.
    scanned: usize,
    /// Characters scanned in the current value.
    chars: usize,
    mode: Mode,
    depth: usize,
    /// Where the current value starts in the whole input.
    origin: Position,
    started: bool,
    /// The error the stream ended with.
    failed: Option<SyntaxError>,
}

impl Default for Reader {
    fn default() -> Self {
        Reader::new(Options::default())
    }
}

impl Reader {
    pub fn new(options: Options) -> Reader {
        Reader {
            options,
            buf: String::new(),
            incomplete: Vec::new(),
            start: 0,
            scanned: 0,
            chars: 0,
            mode: Mode::Normal,
            depth: 0,
            origin: Position::START,
            started: false,
            failed: None,
        }
    }

    /// Add a chunk; returns the values it completed. Values it completed
    /// before an error in it (invalid UTF-8, a syntax error, a limit) are
    /// returned first, and the error comes from the next call, to `push` or
    /// `finish`. Fails at once if `options.limits.max_depth` is more than
    /// [`crate::MAX_SUPPORTED_DEPTH`].
    pub fn push(&mut self, chunk: &[u8]) -> Result<Vec<Value>, SyntaxError> {
        self.supported()?;
        if let Some(e) = &self.failed {
            return Err(e.clone());
        }
        let valid = self.receive(chunk);
        if !self.started && !self.buf.is_empty() {
            self.started = true;
            if self.buf.starts_with('\u{FEFF}') {
                self.buf.drain(..'\u{FEFF}'.len_utf8());
                self.origin = Position::AFTER_BOM;
            }
        }
        let mut out = Vec::new();
        let scanned = self.scan(false, &mut out);
        // Errors come in the order of the stream, however it is cut: that of
        // an item before the bad byte first.
        self.failed = scanned.err().or_else(|| (!valid).then(|| self.invalid_utf8()));
        match &self.failed {
            Some(e) if out.is_empty() => Err(e.clone()),
            _ => Ok(out),
        }
    }

    /// The input is complete: returns the last value, if it had no comma after it.
    pub fn finish(mut self) -> Result<Vec<Value>, SyntaxError> {
        self.supported()?;
        if let Some(e) = self.failed {
            return Err(e);
        }
        if !self.incomplete.is_empty() {
            return Err(self.invalid_utf8());
        }
        let mut out = Vec::new();
        self.scan(true, &mut out)?;
        // The scan checks a value's length before each character, so the last
        // value, with no comma after it, is checked here, after its last character (§7).
        self.check_length()?;
        let text = self.text(self.buf.len());
        let rest = parse_rest(text, &self.options.limits, self.at_file_start()).map_err(|e| e.from(self.origin))?;
        if !rest.is_empty() && self.options.require_terminator {
            let end = self.origin.after(text);
            let reason = "stream ended without ',' after the last value (truncated?)";
            return Err(SyntaxError::new(ErrorCode::StreamTruncated, reason, end).with_expected("','"));
        }
        out.extend(rest);
        Ok(out)
    }

    /// Adds the text of `chunk` to `buf`, up to its first byte that isn't
    /// UTF-8; whether it has none. The start of a character at its end waits
    /// for the next chunk.
    fn receive(&mut self, chunk: &[u8]) -> bool {
        let joined;
        let bytes = match self.incomplete.is_empty() {
            true => chunk,
            false => {
                joined = [std::mem::take(&mut self.incomplete).as_slice(), chunk].concat();
                &joined
            }
        };
        match std::str::from_utf8(bytes) {
            Ok(text) => {
                self.buf.push_str(text);
                true
            }
            Err(e) => {
                let (text, rest) = bytes.split_at(e.valid_up_to());
                self.buf.push_str(std::str::from_utf8(text).unwrap_or_default());
                let incomplete = e.error_len().is_none();
                if incomplete {
                    self.incomplete = rest.to_owned();
                }
                incomplete
            }
        }
    }

    /// `invalid-utf8`, after the text received.
    fn invalid_utf8(&self) -> SyntaxError {
        let at = self.origin.after(self.text(self.buf.len()));
        SyntaxError::new(ErrorCode::InvalidUtf8, "invalid UTF-8", at)
    }

    /// Whether this binding supports the limits (spec §7).
    fn supported(&self) -> Result<(), SyntaxError> {
        match self.options.limits.unsupported() {
            Some(reason) => Err(SyntaxError::at("", 0, ErrorCode::UnsupportedDepth, reason)),
            None => Ok(()),
        }
    }

    /// The current value has no more characters than the limit (spec §7).
    fn check_length(&self) -> Result<(), SyntaxError> {
        if self.chars <= self.options.max_value_length {
            return Ok(());
        }
        let reason = format!("value longer than {} characters", self.options.max_value_length);
        Err(SyntaxError::new(ErrorCode::ValueTooLong, reason, self.origin))
    }

    /// Finds the commas between values and parses what is before them, into `out`.
    fn scan(&mut self, last: bool, out: &mut Vec<Value>) -> Result<(), SyntaxError> {
        // Is the byte `n` places ahead there (or will it never come)?
        let has = |buf: &str, i: usize, n: usize| last || i + n < buf.len();
        let mut i = self.scanned;
        while i < self.buf.len() {
            self.check_length()?;
            let c = self.buf.as_bytes()[i];
            // `step` bytes are part of the value; 0: wait for more input.
            let step = match self.mode {
                Mode::Normal => match c {
                    b'/' if !has(&self.buf, i, 1) => 0,
                    // At the end of the input (`last`), there may be no next byte.
                    b'/' => match self.buf.as_bytes().get(i + 1) {
                        Some(b'/') => {
                            self.mode = Mode::LineComment;
                            2
                        }
                        Some(b'*') => {
                            self.mode = Mode::Comment { depth: 1 };
                            2
                        }
                        _ => 1,
                    },
                    b'"' if !has(&self.buf, i, 2) => 0,
                    b'"' if self.buf.as_bytes()[i..].starts_with(b"\"\"\"") => {
                        self.mode = Mode::Block;
                        3
                    }
                    b'"' => {
                        self.mode = Mode::String;
                        1
                    }
                    b'{' | b'[' | b'(' => {
                        self.depth += 1;
                        1
                    }
                    b'}' | b']' | b')' if self.depth == 0 => return Err(self.unbalanced(i)),
                    b'}' | b']' | b')' => {
                        self.depth -= 1;
                        1
                    }
                    b',' if self.depth == 0 => {
                        out.push(self.cut(i)?);
                        i += 1;
                        continue;
                    }
                    _ => 1,
                },
                Mode::LineComment => {
                    if c == b'\n' {
                        self.mode = Mode::Normal;
                    }
                    1
                }
                Mode::Comment { depth } => match c {
                    b'/' | b'*' if !has(&self.buf, i, 1) => 0,
                    _ if self.buf.as_bytes()[i..].starts_with(b"/*") => {
                        self.mode = Mode::Comment { depth: depth + 1 };
                        2
                    }
                    _ if self.buf.as_bytes()[i..].starts_with(b"*/") => {
                        self.mode = if depth == 1 { Mode::Normal } else { Mode::Comment { depth: depth - 1 } };
                        2
                    }
                    _ => 1,
                },
                Mode::String => match c {
                    b'\\' if !has(&self.buf, i, 1) => 0,
                    b'\\' => 2,
                    // A line break can't be in a string: the parser reports it at the next cut.
                    b'"' | b'\n' => {
                        self.mode = Mode::Normal;
                        1
                    }
                    _ => 1,
                },
                Mode::Block => match c {
                    b'\\' if !has(&self.buf, i, 1) => 0,
                    b'\\' => 2,
                    b'"' if !has(&self.buf, i, 2) => 0,
                    b'"' if self.buf.as_bytes()[i..].starts_with(b"\"\"\"") => {
                        self.mode = Mode::Normal;
                        3
                    }
                    _ => 1,
                },
            };
            if step == 0 {
                break;
            }
            let end = (i + step).min(self.buf.len());
            self.chars += self.buf.as_bytes()[i..end].iter().filter(|&&b| b & 0xC0 != 0x80).count();
            i = end;
        }
        self.buf.drain(..self.start);
        self.scanned = i - self.start;
        self.start = 0;
        Ok(())
    }

    /// Parse the value before the comma at `comma`; the next one starts after it.
    /// The comma is parsed too, so that a missing value is reported as the
    /// whole-file parser does: `1,,2` is "expected a value, found ','".
    fn cut(&mut self, comma: usize) -> Result<Value, SyntaxError> {
        let origin = self.origin;
        let text = self.text(comma + 1);
        let value = parse_item(text, &self.options.limits, self.at_file_start()).map_err(|e| e.from(origin))?;
        self.origin = origin.after(text);
        self.start = comma + 1;
        self.chars = 0;
        Ok(value)
    }

    /// Whether the current value starts the file (after a byte order mark).
    fn at_file_start(&self) -> bool {
        matches!(self.origin, Position::START | Position::AFTER_BOM)
    }

    /// The current value's text, up to `end`.
    fn text(&self, end: usize) -> &str {
        &self.buf[self.start..end]
    }

    /// A closing bracket without an opening one: let the parser say what's wrong.
    fn unbalanced(&self, at: usize) -> SyntaxError {
        let text = self.text(at + 1);
        match parse_single(text, &self.options.limits, self.at_file_start()) {
            Err(e) => e.from(self.origin),
            Ok(_) => {
                let reason = format!("unexpected '{}'", self.buf.as_bytes()[at] as char);
                SyntaxError::at(text, at - self.start, ErrorCode::UnexpectedCloser, reason).from(self.origin)
            }
        }
    }
}

/// The values of a stream read from `input`, one by one.
pub fn values<R: Read>(input: R) -> Values<R> {
    values_with(input, Options::default())
}

/// [`values`], with options.
pub fn values_with<R: Read>(input: R, options: Options) -> Values<R> {
    Values { input, reader: Some(Reader::new(options)), ready: VecDeque::new(), chunk: vec![0; 64 * 1024] }
}

/// An iterator over the values of a stream. It ends after the first error.
pub struct Values<R> {
    input: R,
    /// None once the input is finished, or after an error.
    reader: Option<Reader>,
    ready: VecDeque<Value>,
    chunk: Vec<u8>,
}

impl<R: Read> Values<R> {
    /// Read until there are values, or the input ends.
    fn fill(&mut self) -> Result<(), Error> {
        while self.ready.is_empty() {
            let Some(reader) = self.reader.as_mut() else { return Ok(()) };
            // An error after the values just returned: known without reading on.
            if let Some(e) = reader.failed.take() {
                return Err(e.into());
            }
            let n = match self.input.read(&mut self.chunk) {
                Err(e) if e.kind() == io::ErrorKind::Interrupted => continue,
                result => result?,
            };
            let values = match n {
                0 => self.reader.take().map_or(Ok(vec![]), Reader::finish)?,
                n => reader.push(&self.chunk[..n])?,
            };
            self.ready.extend(values);
        }
        Ok(())
    }
}

impl<R: Read> Iterator for Values<R> {
    type Item = Result<Value, Error>;

    fn next(&mut self) -> Option<Self::Item> {
        if let Err(e) = self.fill() {
            self.reader = None;
            return Some(Err(e));
        }
        self.ready.pop_front().map(Ok)
    }
}

/// The values of a stream read from `input`, decoded as `T` one by one.
/// Errors say which value: `[3].total: …`.
pub fn decode<T: Decode, R: Read>(input: R) -> impl Iterator<Item = Result<T, Error>> {
    values(input).enumerate().map(|(i, value)| Ok(T::decode(&value?).map_err(|e| e.index(i))?))
}

/// Write `values` as a stream: one per line, each followed by a comma. A
/// value that can't be written (see [`crate::to_string`]) stops the stream
/// before it, with an error that says which: `[3].total: …`.
pub fn encode<T: Encode, W: Write>(output: W, values: impl IntoIterator<Item = T>) -> Result<(), Error> {
    encode_with(output, values, Encoder::default())
}

/// [`encode`], each value encoded with `e` (see [`crate::to_string_with`]):
/// the limits of the reader it is for, and whether secrets are written.
pub fn encode_with<T: Encode, W: Write>(
    mut output: W,
    values: impl IntoIterator<Item = T>,
    e: Encoder,
) -> Result<(), Error> {
    for (i, v) in values.into_iter().enumerate() {
        let line = to_string_with(&v, e).map_err(|e| e.item(i))?;
        writeln!(output, "{line},")?;
    }
    Ok(output.flush()?)
}
