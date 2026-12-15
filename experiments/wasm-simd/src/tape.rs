//! The tape parser: a copy of rust/haus/src/parser.rs that writes a flat
//! tape of u32 words instead of building `haus::Value`s. Every check of the
//! reference is kept, in the same order, with the same error codes; an
//! error is its code and byte offset (no message: the message, when wanted,
//! comes from rust/haus, which reports the same code at the same place).
//!
//! The tape, in document order (pre-order), one node per value:
//!
//! ```text
//! NUM_SRC   [0, start, len]            the normalized literal is input[start..start+len]
//! NUM_ARENA [1, at, len]               the normalized literal is arena[at..at+len]
//! STR_SRC   [2, start, len]            a string without escapes: input[start..start+len]
//! STR_ARENA [3, at, len]               a string with escapes, decoded: arena[at..at+len]
//! BYTES     [4, at, len]               a byte string: arena[at..at+len]
//! ARR       [5 | n << 4, next]         then n values; `next` is the index after the last
//! REC       [6 | n << 4, next]         then n fields: a key (STR_SRC or STR_ARENA) and a value
//! VAR       [7 | n << 4, next, tag start, tag len]   then n arguments (`Tag { … }`: one REC)
//! ```
//!
//! Offsets into the input are bytes; [`to_utf16`] turns them into UTF-16
//! offsets (for slicing the JavaScript string the input came from).

use crate::keys::Keys;
use crate::scan::{Special, ident_end, is_bidi, is_control, is_ident, next_special, plain_decimal, utf16_units};
use haus::{ErrorCode as Code, Limits};
use std::borrow::Cow;
use std::fmt::Write as _;

pub const K_NUM_SRC: u32 = 0;
pub const K_NUM_ARENA: u32 = 1;
pub const K_STR_SRC: u32 = 2;
pub const K_STR_ARENA: u32 = 3;
pub const K_BYTES: u32 = 4;
pub const K_ARR: u32 = 5;
pub const K_REC: u32 = 6;
pub const K_VAR: u32 = 7;

/// A syntax error: its code and byte offset.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Fail {
    pub code: Code,
    pub at: usize,
}

type R<T> = Result<T, Fail>;

/// The output, reused from one parse to the next.
#[derive(Default)]
pub struct Tape {
    pub words: Vec<u32>,
    pub arena: Vec<u8>,
}

impl Tape {
    pub const fn new() -> Tape {
        Tape { words: Vec::new(), arena: Vec::new() }
    }
}

/// What the separator error after a value needs to know about it.
#[derive(Clone, Copy, PartialEq, Eq)]
enum Shape {
    BareTag,
    Other,
}

/// Parse a file (zero or more top-level values) into `out`: how many values.
pub fn parse(src: &str, limits: &Limits, out: &mut Tape) -> R<usize> {
    out.words.clear();
    out.arena.clear();
    let start = if src.starts_with('\u{FEFF}') { 3 } else { 0 };
    let mut p = Parser {
        src,
        b: src.as_bytes(),
        pos: start,
        depth: 0,
        limits,
        max_hex_digits: limits.max_hex_digits(),
        file_start: Some(start),
        keys: Vec::new(),
        out,
    };
    p.sequence()
}

struct Parser<'a, 'o> {
    src: &'a str,
    b: &'a [u8],
    pos: usize,
    depth: usize,
    limits: &'a Limits,
    max_hex_digits: usize,
    file_start: Option<usize>,
    /// The keys of the records being read, innermost last.
    keys: Vec<Cow<'a, str>>,
    out: &'o mut Tape,
}

fn is_lower_start(c: u8) -> bool {
    c.is_ascii_lowercase() || c == b'_'
}
fn is_blank(s: &str) -> bool {
    s.bytes().all(|c| c == b' ' || c == b'\t')
}
fn hex_value(c: u8) -> Option<u8> {
    (c as char).to_digit(16).and_then(|d| u8::try_from(d).ok())
}

impl<'a> Parser<'a, '_> {
    // ── the tape ───────────────────────────────────────────────

    fn emit_text(&mut self, src_kind: u32, arena_kind: u32, text: &Cow<'a, str>) {
        match text {
            Cow::Borrowed(s) => {
                let start = s.as_ptr() as usize - self.src.as_ptr() as usize;
                self.out.words.extend([src_kind, start as u32, s.len() as u32]);
            }
            Cow::Owned(s) => self.emit_arena(arena_kind, s.as_bytes()),
        }
    }

    fn emit_arena(&mut self, kind: u32, bytes: &[u8]) {
        let at = self.out.arena.len();
        self.out.arena.extend_from_slice(bytes);
        self.out.words.extend([kind, at as u32, bytes.len() as u32]);
    }

    fn open(&mut self, words: &[u32]) -> usize {
        let head = self.out.words.len();
        self.out.words.extend_from_slice(words);
        head
    }

    fn close(&mut self, head: usize, kind: u32, n: u32) {
        let next = self.out.words.len() as u32;
        self.out.words[head] = kind | n << 4;
        self.out.words[head + 1] = next;
    }

    // ── values ─────────────────────────────────────────────────

    fn sequence(&mut self) -> R<usize> {
        let mut n = 0;
        self.trivia()?;
        while !self.eof() {
            let shape = self.value()?;
            n += 1;
            self.trivia()?;
            if self.eof() {
                break;
            }
            if self.peek() != Some(b',') {
                return Err(self.separator_error(Some(shape), None));
            }
            self.pos += 1;
            self.trivia()?;
        }
        Ok(n)
    }

    fn value(&mut self) -> R<Shape> {
        match self.peek() {
            Some(b'{') => self.record(),
            Some(b'[') => {
                let head = self.open(&[K_ARR, 0]);
                let n = self.list(b']')?;
                self.close(head, K_ARR, n);
                Ok(Shape::Other)
            }
            Some(b'"') if self.b[self.pos..].starts_with(b"\"\"\"") => {
                let s = self.block_string()?;
                self.emit_arena(K_STR_ARENA, s.as_bytes());
                Ok(Shape::Other)
            }
            Some(b'"') => {
                let s = self.string()?;
                self.emit_text(K_STR_SRC, K_STR_ARENA, &s);
                Ok(Shape::Other)
            }
            Some(b'-' | b'0'..=b'9') => {
                if !self.plain_number() {
                    let n = self.number()?;
                    self.emit_arena(K_NUM_ARENA, n.as_bytes());
                }
                Ok(Shape::Other)
            }
            Some(b'x') if self.at(1) == Some(b'"') => self.bytes(),
            Some(c) if c.is_ascii_uppercase() => self.variant(),
            _ => Err(self.not_a_value()),
        }
    }

    #[cold]
    #[inline(never)]
    fn not_a_value(&mut self) -> Fail {
        match self.peek() {
            Some(c) if is_lower_start(c) => {
                let start = self.pos;
                let word = self.ident();
                let code = match word {
                    "true" | "false" => Code::BooleanLiteral,
                    "null" => Code::NullLiteral,
                    _ => Code::BareIdentifier,
                };
                self.fail_at(start, code)
            }
            Some(b'#') if self.file_start == Some(self.pos) && self.b[self.pos..].starts_with(b"#haus") => {
                self.fail(Code::VersionDirective)
            }
            c => {
                let code = if matches!(c, Some(b'+' | b'.')) { Code::InvalidNumber } else { Code::ExpectedValue };
                self.fail(code)
            }
        }
    }

    fn enter(&mut self) -> R<()> {
        self.depth += 1;
        if self.depth > self.limits.max_depth {
            return Err(self.fail(Code::NestingTooDeep));
        }
        Ok(())
    }

    fn record(&mut self) -> R<Shape> {
        let open = self.pos;
        self.enter()?;
        self.pos += 1; // {
        let head = self.open(&[K_REC, 0]);
        let base = self.keys.len();
        let mut keys = Keys::default();
        let mut n = 0;
        self.trivia()?;
        while self.more(open, b'}')? {
            self.field_key(base, &mut keys)?;
            let shape = self.value()?;
            n += 1;
            self.separator(open, b'}', shape)?;
        }
        self.pos += 1; // }
        self.depth -= 1;
        self.keys.truncate(base);
        self.close(head, K_REC, n);
        Ok(Shape::Other)
    }

    fn field_key(&mut self, base: usize, keys: &mut Keys) -> R<()> {
        let key_pos = self.pos;
        let key = self.key()?;
        if !keys.insert(&self.keys[base..], &key) {
            return Err(self.fail_at(key_pos, Code::DuplicateKey));
        }
        self.emit_text(K_STR_SRC, K_STR_ARENA, &key);
        self.keys.push(key);
        self.trivia()?;
        if self.peek() != Some(b':') {
            return Err(self.fail(Code::MissingColon));
        }
        self.pos += 1;
        self.trivia()?;
        Ok(())
    }

    fn key(&mut self) -> R<Cow<'a, str>> {
        match self.peek() {
            Some(b'"') if self.b[self.pos..].starts_with(b"\"\"\"") => Err(self.fail(Code::BlockStringKey)),
            Some(b'"') => self.string(),
            Some(c) if is_lower_start(c) => self.name(Code::KeyTooLong).map(Cow::Borrowed),
            Some(c) if c.is_ascii_uppercase() => {
                let start = self.pos;
                self.ident();
                Err(self.fail_at(start, Code::UppercaseKey))
            }
            _ => Err(self.fail(Code::ExpectedKey)),
        }
    }

    /// `open value, value, … close`: how many values.
    fn list(&mut self, close: u8) -> R<u32> {
        let start = self.pos;
        self.enter()?;
        self.pos += 1;
        let mut n = 0;
        self.trivia()?;
        while self.more(start, close)? {
            let shape = self.value()?;
            n += 1;
            self.separator(start, close, shape)?;
        }
        self.pos += 1;
        self.depth -= 1;
        Ok(n)
    }

    fn more(&self, start: usize, close: u8) -> R<bool> {
        match self.peek() {
            Some(c) if c == close => Ok(false),
            None => Err(self.unclosed(start)),
            _ => Ok(true),
        }
    }

    fn separator(&mut self, start: usize, close: u8, previous: Shape) -> R<()> {
        self.trivia()?;
        match self.peek() {
            Some(b',') => {
                self.pos += 1;
                self.trivia()
            }
            Some(c) if c == close => Ok(()),
            None => Err(self.unclosed(start)),
            _ => Err(self.separator_error(Some(previous), Some(close))),
        }
    }

    #[cold]
    #[inline(never)]
    fn separator_error(&self, previous: Option<Shape>, _close: Option<u8>) -> Fail {
        match (self.peek(), previous) {
            (Some(b'(' | b'{'), Some(Shape::BareTag)) => self.fail(Code::PayloadNewline),
            (Some(b'}' | b']' | b')'), _) => self.fail(Code::UnexpectedCloser),
            _ => self.fail(Code::MissingComma),
        }
    }

    #[cold]
    fn unclosed(&self, start: usize) -> Fail {
        self.fail_at(start, Code::UnclosedBracket)
    }

    fn variant(&mut self) -> R<Shape> {
        let tag_start = self.pos;
        let tag = self.name(Code::TagTooLong)?;
        let head = self.open(&[K_VAR, 0, tag_start as u32, tag.len() as u32]);
        let n = match self.payload() {
            Some(b'(') => {
                let paren = self.pos;
                let n = self.list(b')')?;
                if n == 0 {
                    return Err(self.fail_at(paren, Code::EmptyPayload));
                }
                n
            }
            Some(_) => {
                self.record()?;
                1
            }
            None => 0,
        };
        self.close(head, K_VAR, n);
        Ok(if n == 0 { Shape::BareTag } else { Shape::Other })
    }

    fn payload(&mut self) -> Option<u8> {
        let after_tag = self.pos;
        while matches!(self.peek(), Some(b' ' | b'\t')) {
            self.pos += 1;
        }
        match self.peek() {
            Some(c @ (b'(' | b'{')) => Some(c),
            _ => {
                self.pos = after_tag;
                None
            }
        }
    }

    // ── numbers ────────────────────────────────────────────────

    fn number(&mut self) -> R<String> {
        let start = self.pos;
        let neg = self.peek() == Some(b'-');
        let body = start + usize::from(neg);
        let (radix, end) = match self.radix_literal(body) {
            Some((radix, end)) => (Some(radix), end),
            None => match self.decimal_literal(start) {
                Some(end) => (None, end),
                None => return Err(self.fail_at(start, Code::InvalidNumber)),
            },
        };
        if matches!(self.b.get(end), Some(&c) if is_ident(c) || c == b'.') {
            return Err(self.fail_at(start, Code::InvalidNumber));
        }
        self.check_number_limits(start, end, radix)?;
        self.pos = end;
        Ok(match radix {
            Some(radix) => {
                let digits: Vec<u8> = self.b[body + 2..end].iter().copied().filter(|&c| c != b'_').collect();
                let n = to_decimal(&digits, radix);
                if neg { format!("-{n}") } else { n }
            }
            None => normalize_exponent(self.src[start..end].replace('_', "").replace('E', "e")),
        })
    }

    /// The common case: a plain decimal, its own normalized text. Written
    /// to the tape here; false for anything else ([`Parser::number`]).
    fn plain_number(&mut self) -> bool {
        let start = self.pos;
        let Some(len) = plain_decimal(&self.b[start..]) else { return false };
        let end = start + len;
        if matches!(self.b.get(end), Some(&c) if is_ident(c) || c == b'.') || len > self.limits.max_number_length {
            return false;
        }
        self.pos = end;
        self.out.words.extend([K_NUM_SRC, start as u32, len as u32]);
        true
    }

    fn radix_literal(&self, i: usize) -> Option<(u32, usize)> {
        let radix = match (self.b.get(i), self.b.get(i + 1)) {
            (Some(b'0'), Some(b'x')) => 16,
            (Some(b'0'), Some(b'b')) => 2,
            _ => return None,
        };
        let end = self.digits(i + 2, |c| (c as char).is_digit(radix))?;
        Some((radix, end))
    }

    fn digits(&self, i: usize, is: impl Fn(u8) -> bool) -> Option<usize> {
        if !matches!(self.b.get(i), Some(&c) if is(c)) {
            return None;
        }
        let mut j = i + 1;
        loop {
            match self.b.get(j) {
                Some(&c) if is(c) => j += 1,
                Some(b'_') if matches!(self.b.get(j + 1), Some(&c) if is(c)) => j += 2,
                _ => return Some(j),
            }
        }
    }

    fn decimal_literal(&self, mut i: usize) -> Option<usize> {
        let digit = |c: u8| c.is_ascii_digit();
        if self.b.get(i) == Some(&b'-') {
            i += 1;
        }
        i = match self.b.get(i) {
            Some(b'0') => i + 1,
            Some(b'1'..=b'9') => self.digits(i, digit)?,
            _ => return None,
        };
        if self.b.get(i) == Some(&b'.')
            && let Some(end) = self.digits(i + 1, digit)
        {
            i = end;
        }
        if matches!(self.b.get(i), Some(b'e' | b'E')) {
            let sign = usize::from(matches!(self.b.get(i + 1), Some(b'+' | b'-')));
            if let Some(end) = self.digits(i + 1 + sign, digit) {
                i = end;
            }
        }
        Some(i)
    }

    fn check_number_limits(&self, start: usize, end: usize, radix: Option<u32>) -> R<()> {
        if end - start > self.limits.max_number_length {
            return Err(self.fail_at(start, Code::NumberTooLong));
        }
        if radix == Some(16) {
            let digits = self.src[start..end].bytes().skip_while(|&c| c != b'x').filter(|c| c.is_ascii_hexdigit());
            if digits.count() > self.max_hex_digits {
                return Err(self.fail_at(start, Code::NumberTooLong));
            }
        }
        if let Some(exp) = decimal_exponent(&self.src[start..end]).filter(|_| radix.is_none()) {
            let digits: String = exp.chars().filter(|&c| c != '_').collect();
            let digits = digits.trim_start_matches('0');
            let max = self.limits.max_exponent;
            let exceeds = max != u64::MAX && (digits.len() > 19 || digits.parse::<u64>().unwrap_or(0) > max);
            if exceeds {
                return Err(self.fail_at(start, Code::ExponentTooLarge));
            }
        }
        Ok(())
    }

    // ── bytes ──────────────────────────────────────────────────

    fn bytes(&mut self) -> R<Shape> {
        let open = self.pos;
        self.pos += 2; // x"
        let at = self.out.arena.len();
        loop {
            let Some(c) = self.peek() else {
                return Err(self.fail_at(open, Code::UnterminatedBytes));
            };
            match c {
                b'"' => break,
                b' ' | b'\t' => {
                    self.pos += 1;
                    continue;
                }
                _ => {}
            }
            let Some(hi) = hex_value(c) else {
                return Err(self.fail(Code::BytesNotHex));
            };
            let Some(lo) = self.at(1).and_then(hex_value) else {
                if self.at(1).is_none() {
                    return Err(self.fail_at(open, Code::UnterminatedBytes));
                }
                return Err(self.fail(Code::BytesOddDigits));
            };
            self.out.arena.push(hi * 16 + lo);
            self.pos += 2;
            if self.pos - open - 2 > self.limits.max_string_length {
                return Err(self.fail_at(open, Code::StringTooLong));
            }
        }
        self.pos += 1; // "
        let len = self.out.arena.len() - at;
        self.out.words.extend([K_BYTES, at as u32, len as u32]);
        Ok(Shape::Other)
    }

    // ── strings ────────────────────────────────────────────────

    fn string(&mut self) -> R<Cow<'a, str>> {
        let open = self.pos;
        self.pos += 1; // "
        let mut chunk = self.pos;
        let mut out = String::new();
        loop {
            self.pos = self.plain(self.pos)?;
            match self.peek() {
                Some(b'"') => break,
                Some(_) => {
                    out.push_str(&self.src[chunk..self.pos]);
                    out.push(self.escape()?);
                    chunk = self.pos;
                }
                None => return Err(self.fail_at(open, Code::UnterminatedString)),
            }
        }
        let text = match chunk == open + 1 {
            true => Cow::Borrowed(&self.src[chunk..self.pos]),
            false => {
                out.push_str(&self.src[chunk..self.pos]);
                Cow::Owned(out)
            }
        };
        self.pos += 1; // "
        self.check_length(text, open, Code::StringTooLong)
    }

    fn plain(&self, mut i: usize) -> R<usize> {
        loop {
            match next_special(self.src, i) {
                None => return Ok(self.b.len()),
                Some((at, Special::Quote | Special::Backslash)) => return Ok(at),
                Some((at, special @ Special::LineSeparator)) => i = at + special.width(),
                Some((at, Special::Control | Special::C1 | Special::Bidi)) => return Err(self.raw_char_error(at)),
            }
        }
    }

    #[cold]
    #[inline(never)]
    fn raw_char_error(&self, i: usize) -> Fail {
        match self.src[i..].chars().next().unwrap_or_default() {
            '\n' => self.fail_at(i, Code::StringLineBreak),
            '\t' => self.fail_at(i, Code::ControlCharacter),
            c if is_bidi(c) => self.fail_at(i, Code::BidiControl),
            _ => self.fail_at(i, Code::ControlCharacter),
        }
    }

    fn escape(&mut self) -> R<char> {
        let start = self.pos;
        let e = self.at(1);
        self.pos += 2;
        Ok(match e {
            Some(b'"') => '"',
            Some(b'\\') => '\\',
            Some(b'n') => '\n',
            Some(b'r') => '\r',
            Some(b't') => '\t',
            Some(b'u') => {
                let bad = Fail { code: Code::InvalidUnicodeEscape, at: start };
                if self.peek() != Some(b'{') {
                    return Err(bad);
                }
                let digits = self.b[self.pos + 1..].iter().take_while(|c| c.is_ascii_hexdigit()).count();
                if !(1..=6).contains(&digits) || self.b.get(self.pos + 1 + digits) != Some(&b'}') {
                    return Err(bad);
                }
                let hex = &self.src[self.pos + 1..self.pos + 1 + digits];
                let Some(c) = char::from_u32(u32::from_str_radix(hex, 16).unwrap_or(u32::MAX)) else {
                    return Err(bad);
                };
                self.pos += digits + 2;
                c
            }
            _ => return Err(self.fail_at(start, Code::InvalidEscape)),
        })
    }

    fn block_string(&mut self) -> R<String> {
        let open = self.pos;
        self.pos += 3;
        while matches!(self.peek(), Some(b' ' | b'\t')) {
            self.pos += 1;
        }
        if self.b[self.pos..].starts_with(b"\r\n") {
            self.pos += 2;
        } else if self.peek() == Some(b'\n') {
            self.pos += 1;
        } else {
            return Err(self.fail_at(self.pos, Code::BlockStringOpening));
        }

        let content = self.pos;
        let mut close = None;
        let mut i = content;
        while i < self.b.len() {
            match self.b[i] {
                b'\\' => i += 1,
                b'"' if self.b[i..].starts_with(b"\"\"\"") => {
                    close = Some(i);
                    break;
                }
                _ => {}
            }
            i += 1;
        }
        let Some(close) = close else {
            return Err(self.fail_at(open, Code::UnterminatedBlockString));
        };

        let mut lines: Vec<(usize, &str)> = Vec::new();
        let mut at = content;
        loop {
            match self.src[at..close].find('\n') {
                None => {
                    lines.push((at, &self.src[at..close]));
                    break;
                }
                Some(n) => {
                    let nl = at + n;
                    let end = if nl > at && self.b[nl - 1] == b'\r' { nl - 1 } else { nl };
                    lines.push((at, &self.src[at..end]));
                    at = nl + 1;
                }
            }
        }
        let (_, indent) = lines.pop().unwrap_or_default();
        if !is_blank(indent) {
            return Err(self.fail_at(close, Code::BlockStringClosing));
        }

        let mut out = Vec::with_capacity(lines.len());
        for (at, text) in lines {
            if let Some(rest) = text.strip_prefix(indent) {
                out.push(self.block_line(rest, at + indent.len())?);
            } else if is_blank(text) {
                out.push(String::new());
            } else {
                return Err(self.fail_at(at, Code::BlockStringIndent));
            }
        }
        self.pos = close + 3;
        self.check_length(out.join("\n"), open, Code::StringTooLong)
    }

    fn block_line(&mut self, text: &str, at: usize) -> R<String> {
        let mut out = String::new();
        let saved = self.pos;
        let (mut i, mut chunk) = (0, 0);
        while i < text.len() {
            let c = text.as_bytes()[i];
            if c == b'\\' {
                out.push_str(&text[chunk..i]);
                self.pos = at + i;
                out.push(self.escape()?);
                i = self.pos - at;
                chunk = i;
            } else if (c < 0x20 || c == 0x7F) && c != b'\t' {
                return Err(self.fail_at(at + i, Code::ControlCharacter));
            } else if c >= 0x80 {
                let ch = text[i..].chars().next().unwrap_or_default();
                if is_bidi(ch) {
                    return Err(self.fail_at(at + i, Code::BidiControl));
                }
                if is_control(ch) {
                    return Err(self.fail_at(at + i, Code::ControlCharacter));
                }
                i += ch.len_utf8();
            } else {
                i += 1;
            }
        }
        self.pos = saved;
        out.push_str(&text[chunk..]);
        Ok(out)
    }

    fn check_length<S: AsRef<str>>(&self, s: S, open: usize, code: Code) -> R<S> {
        let (text, max) = (s.as_ref(), self.limits.max_string_length);
        if text.len() > max && text.chars().count() > max {
            return Err(self.fail_at(open, code));
        }
        Ok(s)
    }

    // ── trivia & helpers ───────────────────────────────────────

    #[inline]
    fn trivia(&mut self) -> R<()> {
        match self.peek() {
            Some(b' ' | b'\t' | b'\n' | b'\r' | b'/') => self.more_trivia(),
            _ => Ok(()),
        }
    }

    fn more_trivia(&mut self) -> R<()> {
        loop {
            match (self.peek(), self.at(1)) {
                (Some(b' ' | b'\t' | b'\n'), _) => self.pos += 1,
                (Some(b'\r'), Some(b'\n')) => self.pos += 2,
                (Some(b'\r'), _) => return Err(self.fail(Code::LoneCarriageReturn)),
                (Some(b'/'), Some(b'/')) => {
                    let end = self.src[self.pos..].find('\n').map_or(self.b.len(), |n| self.pos + n);
                    self.check_comment(self.pos, end)?;
                    self.pos = end;
                }
                (Some(b'/'), Some(b'*')) => self.block_comment()?,
                (Some(b'/'), _) => return Err(self.fail(Code::StraySlash)),
                _ => return Ok(()),
            }
        }
    }

    fn block_comment(&mut self) -> R<()> {
        let open = self.pos;
        let mut depth = 0;
        while self.pos < self.b.len() {
            let rest = &self.b[self.pos..];
            if rest.starts_with(b"/*") {
                depth += 1;
                self.pos += 2;
            } else if rest.starts_with(b"*/") {
                self.pos += 2;
                depth -= 1;
                if depth == 0 {
                    return self.check_comment(open, self.pos);
                }
            } else {
                self.pos += 1;
            }
        }
        self.check_comment(open, self.b.len())?;
        Err(self.fail_at(open, Code::UnterminatedComment))
    }

    fn check_comment(&self, start: usize, end: usize) -> R<()> {
        let text = &self.src[start..end];
        let bad = text.char_indices().find(|&(i, c)| {
            is_bidi(c)
                || (is_control(c) && c != '\t' && c != '\n' && !(c == '\r' && self.src[start + i + 1..].starts_with('\n')))
        });
        match bad {
            Some((i, c)) if is_bidi(c) => Err(self.fail_at(start + i, Code::BidiControl)),
            Some((i, '\r')) => Err(self.fail_at(start + i, Code::LoneCarriageReturn)),
            Some((i, _)) => Err(self.fail_at(start + i, Code::ControlCharacter)),
            None => Ok(()),
        }
    }

    fn name(&mut self, code: Code) -> R<&'a str> {
        let start = self.pos;
        let word = self.ident();
        self.check_length(word, start, code)
    }

    fn ident(&mut self) -> &'a str {
        let start = self.pos;
        self.pos = ident_end(self.b, start);
        &self.src[start..self.pos]
    }

    #[inline]
    fn peek(&self) -> Option<u8> {
        self.b.get(self.pos).copied()
    }
    #[inline]
    fn at(&self, n: usize) -> Option<u8> {
        self.b.get(self.pos + n).copied()
    }
    #[inline]
    fn eof(&self) -> bool {
        self.pos >= self.b.len()
    }

    fn fail(&self, code: Code) -> Fail {
        Fail { code, at: self.pos }
    }
    fn fail_at(&self, at: usize, code: Code) -> Fail {
        Fail { code, at }
    }
}

fn decimal_exponent(s: &str) -> Option<&str> {
    let s = s.strip_prefix('-').unwrap_or(s);
    let e = s.find(['e', 'E'])?;
    let (mantissa, exp) = (&s[..e], &s[e + 1..]);
    let (int, frac) = match mantissa.split_once('.') {
        Some((i, f)) => (i, Some(f)),
        None => (mantissa, None),
    };
    let digits_ = |t: &str| !t.is_empty() && t.bytes().all(|c| c.is_ascii_digit() || c == b'_');
    let int_ok = int == "0" || (int.starts_with(|c: char| ('1'..='9').contains(&c)) && digits_(int));
    let exp = exp.strip_prefix(['+', '-']).unwrap_or(exp);
    (int_ok && frac.is_none_or(digits_) && digits_(exp)).then_some(exp)
}

fn to_decimal(digits: &[u8], radix: u32) -> String {
    let mut limbs: Vec<u64> = vec![0];
    for &d in digits {
        let mut carry = u64::from((d as char).to_digit(radix).unwrap_or(0));
        for limb in &mut limbs {
            let v = *limb * u64::from(radix) + carry;
            *limb = v % 1_000_000_000;
            carry = v / 1_000_000_000;
        }
        if carry > 0 {
            limbs.push(carry);
        }
    }
    let first = limbs.last().copied().unwrap_or(0).to_string();
    limbs.iter().rev().skip(1).fold(first, |mut out, limb| {
        let _ = write!(out, "{limb:09}");
        out
    })
}

fn normalize_exponent(text: String) -> String {
    let Some(at) = text.find('e') else { return text };
    let (mantissa, exponent) = text.split_at(at + 1);
    let negative = exponent.starts_with('-');
    let digits = exponent.trim_start_matches(['+', '-']).trim_start_matches('0');
    let digits = if digits.is_empty() { "0" } else { digits };
    format!("{mantissa}{}{digits}", if negative && digits != "0" { "-" } else { "" })
}

/// Line and column (1-based, in code points) of byte offset `at` of `src`.
pub fn position(src: &str, at: usize) -> (usize, usize) {
    let mut at = at.min(src.len());
    while !src.is_char_boundary(at) {
        at -= 1;
    }
    src[..at].chars().fold((1, 1), |(line, column), c| if c == '\n' { (line + 1, 1) } else { (line, column + 1) })
}

/// The size in words of the node whose first word is `w`.
#[inline]
pub fn node_words(w: u32) -> usize {
    match w & 15 {
        K_ARR | K_REC => 2,
        K_VAR => 4,
        _ => 3,
    }
}

/// Turn the input offsets of the tape (strings, numbers, tags) from bytes
/// into UTF-16 units, in one pass: they are in document order.
pub fn to_utf16(src: &[u8], words: &mut [u32]) {
    let (mut b, mut u) = (0usize, 0usize);
    let mut advance = |to: usize| {
        u += utf16_units(&src[b..to]);
        b = to;
        u
    };
    let mut i = 0;
    while i < words.len() {
        let w = words[i];
        let at = match w & 15 {
            K_NUM_SRC | K_STR_SRC => Some(i + 1),
            K_VAR => Some(i + 2),
            _ => None,
        };
        if let Some(at) = at {
            let (start, len) = (words[at] as usize, words[at + 1] as usize);
            let us = advance(start);
            let ue = advance(start + len);
            words[at] = us as u32;
            words[at + 1] = (ue - us) as u32;
        }
        i += node_words(w);
    }
}
