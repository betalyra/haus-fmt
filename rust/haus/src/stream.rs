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
//! Memory is bounded by the text limit ([`Limits::max_text_length`]), not by
//! the stream: each chunk is checked for UTF-8 as it arrives (spec §4), so
//! what is kept is text, whose characters the limit counts, at most 4 bytes
//! each. The stream is read item by item (spec §6): a value is given as soon
//! as the comma after it has been read, and an error as soon as its item
//! ends, in the order of the stream, however the input is cut.

use crate::error::Position;
use crate::parser::{parse_item, parse_rest, parse_single};
use crate::scan::is_ident;
use crate::ser::apart;
use crate::{Decode, Encode, Encoder, Error, ErrorCode, Limits, SyntaxError, Value};
use std::collections::VecDeque;
use std::io::{self, Read, Write};

/// How to read a stream.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct Options {
    /// The parser's limits. The text limit is that of each value: its
    /// characters from the comma before it to the one after it (spec §7.2).
    pub limits: Limits,
    /// Require a comma after every value, the last one too: a stream that
    /// ends without one is reported as cut off. Recommended for network streams.
    pub require_terminator: bool,
}

/// What the scan is inside of (spec §6). It takes tokens as the parser
/// does, as far as finding the end of an item needs; the parser finds what
/// is wrong with the item.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Mode {
    /// The stream starts with the first bytes of [`DIRECTIVE`], so many.
    Directive(u8),
    /// Outside of strings and comments, after the last two bytes: `x"` starts
    /// a byte string unless the `x` ends a longer word.
    Normal([u8; 2]),
    /// After one quote, or two: a string, an empty one, or a block string opens.
    Quote,
    Quotes,
    String {
        escaped: bool,
    },
    Bytes,
    /// After an opening `"""`, up to the end of its line; after a carriage return there.
    Opening,
    OpeningReturn,
    /// In a block string, after `quotes` quotes that aren't escaped.
    Block {
        escaped: bool,
        quotes: u8,
    },
    /// After a `/`: a comment starts, or it is passed over.
    Slash,
    LineComment,
    /// In a block comment, `depth` deep, after the byte `last` that a `/*` or `*/` may start with.
    Comment {
        depth: usize,
        last: u8,
    },
}

/// What a stream of a later version starts with (spec §6, §10), which may
/// have no commas: its item ends here, whatever follows.
const DIRECTIVE: &[u8] = b"#haus";

/// The characters outside of strings and comments that the scan stops at.
fn ends_plain(c: u8) -> bool {
    matches!(c, b'"' | b'/' | b',' | b'{' | b'}' | b'[' | b']' | b'(' | b')')
}

/// At the start of an item, or after a string or a comment: no word goes on here.
const START: Mode = Mode::Normal([0, 0]);

/// Reads a stream from chunks of bytes. An error ends the stream: every call
/// after it gives the same error.
#[derive(Debug)]
pub struct Reader {
    options: Options,
    /// Text received and not yet parsed. The current item starts at `start`;
    /// the text before it belongs to values already returned, and is dropped
    /// once per chunk rather than after each value, which would make a chunk
    /// with many values take quadratic time.
    buf: String,
    /// The start of a character whose other bytes haven't arrived: at most 3 bytes.
    incomplete: Vec<u8>,
    start: usize,
    /// How far `buf` has been scanned.
    scanned: usize,
    /// Characters scanned in the current item.
    chars: usize,
    mode: Mode,
    /// The closing brackets of those open in the current item.
    open: Vec<u8>,
    /// Where the current item starts in the whole input.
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
            mode: Mode::Directive(0),
            open: Vec::new(),
            origin: Position::START,
            started: false,
            failed: None,
        }
    }

    /// Add a chunk; returns the values it completed. Values it completed
    /// before an error in it (invalid UTF-8, a syntax error, a limit) are
    /// returned first: the error is then known already ([`Reader::error`]),
    /// and comes from the next call, to `push` or `finish`. Fails at once if
    /// `options.limits.max_depth` is more than [`crate::MAX_SUPPORTED_DEPTH`].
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
        let scanned = self.scan(&mut out);
        // Errors come in the order of the stream, however it is cut: that of
        // an item before the bad byte first.
        self.failed = scanned.err().or_else(|| (!valid).then(|| self.invalid_utf8()));
        match &self.failed {
            Some(e) if out.is_empty() => Err(e.clone()),
            _ => Ok(out),
        }
    }

    /// The error the stream ended with, if it has: also when the values
    /// before it were just returned.
    pub fn error(&self) -> Option<&SyntaxError> {
        self.failed.as_ref()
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
        if self.mode == Mode::OpeningReturn {
            return Err(self.ends_early(self.buf.len() - 1));
        }
        let text = std::mem::take(&mut self.buf);
        let rest = parse_rest(&text, &self.options.limits, self.at_file_start()).map_err(|e| e.from(self.origin))?;
        if !rest.is_empty() && self.options.require_terminator {
            let end = self.origin.after(&text);
            let reason = "stream ended without ',' after the last value (truncated?)";
            return Err(SyntaxError::new(ErrorCode::StreamTruncated, reason, end).with_expected("','"));
        }
        Ok(rest)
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

    /// `invalid-utf8`, after the text received: an invalid byte is no
    /// character, so it ends the item only where a carriage return waited
    /// for a line feed.
    fn invalid_utf8(&self) -> SyntaxError {
        if self.mode == Mode::OpeningReturn {
            return self.ends_early(self.buf.len() - 1);
        }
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

    /// `text-too-long`, at the first character counted (spec §7.2).
    #[cold]
    fn too_long(&self) -> SyntaxError {
        let reason = format!("value longer than {} characters", self.options.limits.max_text_length);
        SyntaxError::new(ErrorCode::TextTooLong, reason, self.origin)
    }

    /// Scans the text received, up to the end of an item that has an error:
    /// the values of the items before it go into `out`.
    fn scan(&mut self, out: &mut Vec<Value>) -> Result<(), SyntaxError> {
        let max = self.options.limits.max_text_length;
        let mut i = self.scanned;
        while let Some(&c) = self.buf.as_bytes().get(i) {
            let mut end = i + 1;
            self.mode = match (self.mode, c) {
                (Mode::Directive(n), c) => match DIRECTIVE[usize::from(n)..] {
                    [s] if s == c => return Err(self.ends_early(i)),
                    [next, ..] if next == c => Mode::Directive(n + 1),
                    _ => {
                        let last = usize::from(n).checked_sub(1).map_or(0, |last| DIRECTIVE[last]);
                        self.mode = Mode::Normal([0, last]);
                        continue;
                    }
                },
                // A line break, or another end, inside a token the item can't go on after.
                (Mode::String { .. } | Mode::Bytes, b'\n') => return Err(self.ends_early(i)),
                (Mode::OpeningReturn, c) if c != b'\n' => return Err(self.ends_early(i - 1)),
                (Mode::OpeningReturn, _) => Mode::Block { escaped: false, quotes: 0 },
                (Mode::Opening, b' ' | b'\t') => Mode::Opening,
                (Mode::Opening, b'\n') => Mode::Block { escaped: false, quotes: 0 },
                (Mode::Opening, b'\r') => Mode::OpeningReturn,
                (Mode::Opening, _) => return Err(self.ends_early(i)),
                // The second quote and the third; anything else goes on from where they were.
                (Mode::Quote, b'"') => Mode::Quotes,
                (Mode::Quote, _) => {
                    self.mode = Mode::String { escaped: false };
                    continue;
                }
                (Mode::Quotes, b'"') => Mode::Opening,
                (Mode::Quotes, _) => {
                    self.mode = START;
                    continue;
                }
                (Mode::String { escaped: true }, _) => Mode::String { escaped: false },
                (Mode::String { .. }, b'\\') => Mode::String { escaped: true },
                (Mode::String { .. } | Mode::Bytes, b'"') => START,
                (mode @ (Mode::String { .. } | Mode::Bytes), _) => {
                    end = self.up_to(i, |c| matches!(c, b'"' | b'\\' | b'\n'));
                    mode
                }
                (Mode::Block { escaped: true, .. }, _) => Mode::Block { escaped: false, quotes: 0 },
                (Mode::Block { .. }, b'\\') => Mode::Block { escaped: true, quotes: 0 },
                (Mode::Block { quotes: 2, .. }, b'"') => START,
                (Mode::Block { quotes, .. }, b'"') => Mode::Block { escaped: false, quotes: quotes + 1 },
                (Mode::Block { .. }, _) => {
                    end = self.up_to(i, |c| matches!(c, b'"' | b'\\'));
                    Mode::Block { escaped: false, quotes: 0 }
                }
                (Mode::LineComment, b'\n') => START,
                (Mode::LineComment, _) => {
                    end = self.up_to(i, |c| c == b'\n');
                    Mode::LineComment
                }
                (Mode::Comment { depth, last: b'/' }, b'*') => Mode::Comment { depth: depth + 1, last: 0 },
                (Mode::Comment { depth: 1, last: b'*' }, b'/') => START,
                (Mode::Comment { depth, last: b'*' }, b'/') => Mode::Comment { depth: depth - 1, last: 0 },
                (Mode::Comment { depth, .. }, last @ (b'/' | b'*')) => Mode::Comment { depth, last },
                (Mode::Comment { depth, .. }, _) => {
                    end = self.up_to(i, |c| matches!(c, b'/' | b'*'));
                    Mode::Comment { depth, last: 0 }
                }
                (Mode::Slash, b'/') => Mode::LineComment,
                (Mode::Slash, b'*') => Mode::Comment { depth: 1, last: 0 },
                (Mode::Slash, _) => {
                    self.mode = START;
                    continue;
                }
                (Mode::Normal([before, b'x']), b'"') if !is_ident(before) => Mode::Bytes,
                (Mode::Normal(_), b'"') => Mode::Quote,
                (Mode::Normal(_), b'/') => Mode::Slash,
                (Mode::Normal(_), b',') if self.open.is_empty() => {
                    out.push(self.cut(i)?);
                    i += 1;
                    continue;
                }
                (Mode::Normal([_, last]), c) => {
                    match c {
                        b'{' => self.open.push(b'}'),
                        b'[' => self.open.push(b']'),
                        b'(' => self.open.push(b')'),
                        b'}' | b']' | b')' if self.open.pop() != Some(c) => return Err(self.ends_early(i)),
                        b'}' | b']' | b')' | b',' => {}
                        _ => end = self.up_to(i, ends_plain),
                    }
                    match self.buf.as_bytes()[i..end] {
                        [.., before, last] => Mode::Normal([before, last]),
                        _ => Mode::Normal([last, c]),
                    }
                }
            };
            self.chars += self.buf.as_bytes()[i..end].iter().filter(|&&b| b & 0xC0 != 0x80).count();
            // A carriage return that may end the item isn't before its end.
            if self.chars > max && self.mode != Mode::OpeningReturn {
                return Err(self.too_long());
            }
            i = end;
        }
        self.buf.drain(..self.start);
        self.scanned = i - self.start;
        self.start = 0;
        Ok(())
    }

    /// Where the first byte after `i` that `stops` holds of is, or the text received ends.
    fn up_to(&self, i: usize, stops: impl Fn(u8) -> bool) -> usize {
        let rest = &self.buf.as_bytes()[i + 1..];
        rest.iter().position(|&c| stops(c)).map_or(self.buf.len(), |n| i + 1 + n)
    }

    /// Parse the item before the comma at `comma`; the next one starts after it.
    /// The comma is parsed too, so that a missing value is reported as the
    /// whole-file parser does: `1,,2` is "expected a value, found ','".
    fn cut(&mut self, comma: usize) -> Result<Value, SyntaxError> {
        let origin = self.origin;
        let text = self.text(comma + 1);
        let value = parse_item(text, &self.options.limits, self.at_file_start()).map_err(|e| e.from(origin))?;
        self.origin = origin.after(text);
        self.start = comma + 1;
        self.chars = 0;
        self.mode = START;
        Ok(value)
    }

    /// Whether the current item starts the file (after a byte order mark).
    fn at_file_start(&self) -> bool {
        matches!(self.origin, Position::START | Position::AFTER_BOM)
    }

    /// The current item's text, up to `end`.
    fn text(&self, end: usize) -> &str {
        &self.buf[self.start..end]
    }

    /// The error of an item that ends early, at the character at `at` (spec
    /// §6): the text limit first, then what the parser finds up to there.
    #[cold]
    fn ends_early(&self, at: usize) -> SyntaxError {
        if crate::scan::longer(self.text(at), self.options.limits.max_text_length) {
            return self.too_long();
        }
        let width = self.buf[at..].chars().next().map_or(0, char::len_utf8);
        let text = self.text(at + width);
        match parse_single(text, &self.options.limits, self.at_file_start()) {
            Err(e) => e.from(self.origin),
            Ok(_) => {
                // The parser finds a mistake at every such character.
                let reason = format!("unexpected '{}'", crate::scan::shown(&self.buf[at..at + width]));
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

/// [`encode`], each value encoded with `e` (see [`crate::to_string_with`])
/// and written to `output` in pieces, never held whole as text:
/// the limits of the reader it is for, and whether secrets are written.
pub fn encode_with<T: Encode, W: Write>(
    mut output: W,
    values: impl IntoIterator<Item = T>,
    e: Encoder,
) -> Result<(), Error> {
    for (i, v) in values.into_iter().enumerate() {
        match v.as_value() {
            Some(v) => crate::ser::write_to(v, &mut output)?,
            None => {
                let v = apart(|| v.encode_with(e.restarted())).map_err(|e| e.item(i))?;
                crate::ser::write_to(&v, &mut output)?;
            }
        }
        output.write_all(b",\n")?;
    }
    Ok(output.flush()?)
}
