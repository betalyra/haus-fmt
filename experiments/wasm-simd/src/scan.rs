//! Scanning bytes for the tape parser: a copy of rust/haus/src/scan.rs (the
//! parts the parser needs), with explicit simd128 versions of the hot
//! scanners behind the `explicit-simd` feature. Without the feature these
//! are rust/haus's own: eight bytes at a time in a u64 (SWAR).
//!
//! The simd128 versions keep the scalar ones' results exactly: each returns
//! the same position for every input (tests below, run natively against the
//! SWAR versions, which are the reference's).

use std::ops::RangeInclusive;

const C0_CONTROLS: RangeInclusive<char> = '\u{0}'..='\u{1F}';
const DEL: char = '\u{7F}';
const C1_CONTROLS: RangeInclusive<char> = '\u{80}'..='\u{9F}';
const LINE_SEPARATORS: RangeInclusive<char> = '\u{2028}'..='\u{2029}';
const BIDI_EMBEDDINGS: RangeInclusive<char> = '\u{202A}'..='\u{202E}';
const BIDI_ISOLATES: RangeInclusive<char> = '\u{2066}'..='\u{2069}';

pub(crate) fn is_control(c: char) -> bool {
    C0_CONTROLS.contains(&c) || c == DEL || C1_CONTROLS.contains(&c)
}

pub(crate) fn is_bidi(c: char) -> bool {
    BIDI_EMBEDDINGS.contains(&c) || BIDI_ISOLATES.contains(&c)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Special {
    Quote,
    Backslash,
    Control,
    C1,
    Bidi,
    LineSeparator,
}

impl Special {
    pub(crate) const fn width(self) -> usize {
        match self {
            Special::Quote | Special::Backslash | Special::Control => 1,
            Special::C1 => 2,
            Special::Bidi | Special::LineSeparator => 3,
        }
    }

    fn of(c: char) -> Option<Special> {
        match c {
            '"' => Some(Special::Quote),
            '\\' => Some(Special::Backslash),
            c if C0_CONTROLS.contains(&c) || c == DEL => Some(Special::Control),
            c if C1_CONTROLS.contains(&c) => Some(Special::C1),
            c if LINE_SEPARATORS.contains(&c) => Some(Special::LineSeparator),
            c if is_bidi(c) => Some(Special::Bidi),
            _ => None,
        }
    }
}

const fn first_byte(c: char) -> usize {
    let mut utf8 = [0; 4];
    c.encode_utf8(&mut utf8);
    utf8[0] as usize
}

static STRING_STOP: [bool; 256] = {
    let mut t = [false; 256];
    let mut c = 0;
    while c <= *C0_CONTROLS.end() as usize {
        t[c] = true;
        c += 1;
    }
    t[b'"' as usize] = true;
    t[b'\\' as usize] = true;
    t[DEL as usize] = true;
    t[first_byte(*C1_CONTROLS.start())] = true;
    t[first_byte(*LINE_SEPARATORS.start())] = true;
    t[first_byte(*BIDI_EMBEDDINGS.start())] = true;
    t[first_byte(*BIDI_ISOLATES.start())] = true;
    t
};

/// The next [`Special`] character of the string text `s` from `i`.
#[inline]
pub(crate) fn next_special(s: &str, mut i: usize) -> Option<(usize, Special)> {
    let b = s.as_bytes();
    loop {
        i = skip_to_stop(b, i);
        let end = (i + 8).min(b.len());
        while i < end && !STRING_STOP[usize::from(b[i])] {
            i += 1;
        }
        let &c = b.get(i)?;
        if STRING_STOP[usize::from(c)] {
            match s[i..].chars().next().and_then(Special::of) {
                Some(special) => return Some((i, special)),
                None => i += 1,
            }
        }
    }
}

// ── eight bytes at a time (rust/haus) ───────────────────────────

const ONES: u64 = 0x0101_0101_0101_0101;
const HIGH: u64 = 0x8080_8080_8080_8080;

#[inline]
fn word_at(b: &[u8], i: usize) -> Option<u64> {
    b.get(i..)?.first_chunk().map(|chunk| u64::from_le_bytes(*chunk))
}

const fn has_zero(x: u64) -> bool {
    x.wrapping_sub(ONES) & !x & HIGH != 0
}

const fn may_stop(x: u64) -> bool {
    x & HIGH != 0
        || x.wrapping_sub(ONES * 0x20) & HIGH != 0
        || has_zero(x ^ (ONES * b'"' as u64))
        || has_zero(x ^ (ONES * b'\\' as u64))
        || has_zero(x ^ (ONES * DEL as u64))
}

/// rust/haus's `skip_plain_ascii`: past whole blocks of eight plain ASCII bytes.
#[inline]
pub(crate) fn skip_plain_ascii_swar(b: &[u8], mut i: usize) -> usize {
    while let Some(x) = word_at(b, i) {
        if may_stop(x) {
            break;
        }
        i += 8;
    }
    i
}

/// Somewhere at or before the next stop byte of string text from `i`
/// ([`next_special`] goes on from there byte by byte).
#[inline]
fn skip_to_stop(b: &[u8], i: usize) -> usize {
    #[cfg(all(target_arch = "wasm32", target_feature = "simd128", feature = "explicit-simd"))]
    {
        simd::skip_to_stop(b, i)
    }
    #[cfg(not(all(target_arch = "wasm32", target_feature = "simd128", feature = "explicit-simd")))]
    {
        skip_plain_ascii_swar(b, i)
    }
}

static IDENT: [bool; 256] = {
    let mut t = [false; 256];
    let mut c = 0;
    while c < 256 {
        t[c] = (c as u8).is_ascii_alphanumeric() || c == b'_' as usize;
        c += 1;
    }
    t
};

pub(crate) fn is_ident(c: u8) -> bool {
    IDENT[usize::from(c)]
}

/// rust/haus's `ident_end`.
pub(crate) fn ident_end_swar(b: &[u8], mut i: usize) -> usize {
    let at_least = |x: u64, lo: u8| x.wrapping_add(ONES * u64::from(0x80 - lo));
    let within = |x: u64, lo: u8, hi: u8| at_least(x, lo) & !at_least(x, hi + 1);
    while let Some(x) = word_at(b, i) {
        let ascii = x & !HIGH;
        let underscore = ascii ^ (ONES * u64::from(b'_'));
        let is_underscore = !((underscore & !HIGH).wrapping_add(!HIGH) | underscore);
        let ident = (within(ascii, b'0', b'9') | within(ascii | (ONES * 0x20), b'a', b'z') | is_underscore) & !x & HIGH;
        let other = !ident & HIGH;
        if other != 0 {
            return i + (other.trailing_zeros() / 8) as usize;
        }
        i += 8;
    }
    i + b[i..].iter().position(|&c| !is_ident(c)).unwrap_or(b.len() - i)
}

/// Where the identifier bytes (`[A-Za-z0-9_]`) from `i` end.
#[inline]
pub(crate) fn ident_end(b: &[u8], i: usize) -> usize {
    #[cfg(all(target_arch = "wasm32", target_feature = "simd128", feature = "explicit-simd"))]
    {
        simd::ident_end(b, i)
    }
    #[cfg(not(all(target_arch = "wasm32", target_feature = "simd128", feature = "explicit-simd")))]
    {
        ident_end_swar(b, i)
    }
}

/// Where the ASCII digits from `i` end. The simd128 version only with the
/// feature `simd-digits` too: digit runs in the corpora are short (2 to 8
/// digits), and a 16-byte load for each was slower than the byte loop.
#[inline]
fn digits_end(b: &[u8], i: usize) -> usize {
    #[cfg(all(target_arch = "wasm32", target_feature = "simd128", feature = "explicit-simd", feature = "simd-digits"))]
    {
        simd::digits_end(b, i)
    }
    #[cfg(not(all(target_arch = "wasm32", target_feature = "simd128", feature = "explicit-simd", feature = "simd-digits")))]
    {
        let mut i = i;
        while matches!(b.get(i), Some(b'0'..=b'9')) {
            i += 1;
        }
        i
    }
}

/// The length of the decimal literal without separators or exponent at the
/// start of `b`, `-?(0|[1-9][0-9]*)(.[0-9]+)?`, if there is one.
#[inline]
pub(crate) fn plain_decimal(b: &[u8]) -> Option<usize> {
    let mut i = usize::from(b.first() == Some(&b'-'));
    i = match b.get(i) {
        Some(b'0') => i + 1,
        Some(b'1'..=b'9') => digits_end(b, i + 1),
        _ => return None,
    };
    if b.get(i) == Some(&b'.') {
        let fraction = i + 1;
        i = digits_end(b, fraction);
        if i == fraction {
            return None;
        }
    }
    Some(i)
}

/// Whether every byte is ASCII (then byte offsets are UTF-16 offsets).
pub(crate) fn is_ascii(b: &[u8]) -> bool {
    #[cfg(all(target_arch = "wasm32", target_feature = "simd128", feature = "explicit-simd"))]
    {
        simd::is_ascii(b)
    }
    #[cfg(not(all(target_arch = "wasm32", target_feature = "simd128", feature = "explicit-simd")))]
    {
        b.is_ascii()
    }
}

/// The UTF-16 length of the UTF-8 text `b`: one unit per character, two for
/// those of four bytes (a byte that is no continuation byte, and one more
/// for each lead byte F0–F4).
#[inline]
pub(crate) fn utf16_units(b: &[u8]) -> usize {
    #[cfg(all(target_arch = "wasm32", target_feature = "simd128", feature = "explicit-simd"))]
    {
        simd::utf16_units(b)
    }
    #[cfg(not(all(target_arch = "wasm32", target_feature = "simd128", feature = "explicit-simd")))]
    {
        utf16_units_swar(b)
    }
}

/// [`utf16_units`] eight bytes at a time: continuation bytes are `10xxxxxx`
/// (bit 7 set, bit 6 clear), four-byte leads `11110xxx` (bits 7 to 4 set).
pub(crate) fn utf16_units_swar(b: &[u8]) -> usize {
    let mut units = b.len();
    let (words, rest) = b.as_chunks::<8>();
    for w in words {
        let x = u64::from_le_bytes(*w);
        let continuation = x & !(x << 1) & HIGH;
        let four = x & (x << 1) & (x << 2) & (x << 3) & HIGH;
        units = units - continuation.count_ones() as usize + four.count_ones() as usize;
    }
    for &c in rest {
        units = units - usize::from(c & 0xC0 == 0x80) + usize::from(c >= 0xF0);
    }
    units
}

// ── sixteen bytes at a time (wasm simd128) ──────────────────────

#[cfg(all(target_arch = "wasm32", target_feature = "simd128", feature = "explicit-simd"))]
mod simd {
    use core::arch::wasm32::*;

    #[inline(always)]
    fn load(b: &[u8], i: usize) -> v128 {
        debug_assert!(i + 16 <= b.len());
        // SAFETY: the 16 bytes at `i` are within `b` (every caller checks).
        unsafe { v128_load(b.as_ptr().add(i) as *const v128) }
    }

    /// The first stop byte of string text from `i` (control, `"`, `\`, DEL,
    /// and the lead bytes C2 and E2 of the C1 controls and the separators
    /// and bidi controls), in blocks of 16; at the last incomplete block,
    /// its start.
    #[inline]
    pub(super) fn skip_to_stop(b: &[u8], mut i: usize) -> usize {
        while i + 16 <= b.len() {
            let v = load(b, i);
            let stop = v128_or(
                v128_or(u8x16_lt(v, u8x16_splat(0x20)), u8x16_eq(v, u8x16_splat(b'"'))),
                v128_or(
                    v128_or(u8x16_eq(v, u8x16_splat(b'\\')), u8x16_eq(v, u8x16_splat(0x7F))),
                    v128_or(u8x16_eq(v, u8x16_splat(0xC2)), u8x16_eq(v, u8x16_splat(0xE2))),
                ),
            );
            let mask = u8x16_bitmask(stop);
            if mask != 0 {
                return i + mask.trailing_zeros() as usize;
            }
            i += 16;
        }
        i
    }

    #[inline]
    pub(super) fn ident_end(b: &[u8], mut i: usize) -> usize {
        while i + 16 <= b.len() {
            let v = load(b, i);
            let lower = v128_or(v, u8x16_splat(0x20));
            let alpha = v128_and(u8x16_ge(lower, u8x16_splat(b'a')), u8x16_le(lower, u8x16_splat(b'z')));
            let digit = v128_and(u8x16_ge(v, u8x16_splat(b'0')), u8x16_le(v, u8x16_splat(b'9')));
            let ident = v128_or(v128_or(alpha, digit), u8x16_eq(v, u8x16_splat(b'_')));
            let other = !u8x16_bitmask(ident);
            if other != 0 {
                return i + other.trailing_zeros() as usize;
            }
            i += 16;
        }
        i + b[i..].iter().position(|&c| !super::is_ident(c)).unwrap_or(b.len() - i)
    }

    #[cfg(feature = "simd-digits")]
    #[inline]
    pub(super) fn digits_end(b: &[u8], mut i: usize) -> usize {
        while i + 16 <= b.len() {
            let v = load(b, i);
            let digit = v128_and(u8x16_ge(v, u8x16_splat(b'0')), u8x16_le(v, u8x16_splat(b'9')));
            let other = !u8x16_bitmask(digit);
            if other != 0 {
                return i + other.trailing_zeros() as usize;
            }
            i += 16;
        }
        while matches!(b.get(i), Some(b'0'..=b'9')) {
            i += 1;
        }
        i
    }

    pub(super) fn utf16_units(b: &[u8]) -> usize {
        let mut units = b.len();
        let mut i = 0;
        while i + 16 <= b.len() {
            let v = load(b, i);
            // Continuation bytes are 0x80–0xBF: as signed bytes, below -64.
            let continuation = i8x16_lt(v, i8x16_splat(-64));
            let four = u8x16_ge(v, u8x16_splat(0xF0));
            units = units - u8x16_bitmask(continuation).count_ones() as usize + u8x16_bitmask(four).count_ones() as usize;
            i += 16;
        }
        for &c in &b[i..] {
            units = units - usize::from(c & 0xC0 == 0x80) + usize::from(c >= 0xF0);
        }
        units
    }

    pub(super) fn is_ascii(b: &[u8]) -> bool {
        let mut i = 0;
        let mut acc = u8x16_splat(0);
        while i + 64 <= b.len() {
            acc = v128_or(acc, v128_or(v128_or(load(b, i), load(b, i + 16)), v128_or(load(b, i + 32), load(b, i + 48))));
            i += 64;
        }
        while i + 16 <= b.len() {
            acc = v128_or(acc, load(b, i));
            i += 16;
        }
        u8x16_bitmask(acc) == 0 && b[i..].is_ascii()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn numbers() -> impl FnMut(usize) -> usize {
        let mut state = 0x2545_f491_4f6c_dd1d_u64;
        move |n| {
            state ^= state << 13;
            state ^= state >> 7;
            state ^= state << 17;
            (state % n as u64) as usize
        }
    }

    #[test]
    fn plain_decimals() {
        for (text, len) in [
            ("0", Some(1)),
            ("-12", Some(3)),
            ("0.5,", Some(3)),
            ("12.50]", Some(5)),
            ("-0.0", Some(4)),
            ("01", Some(1)),
            ("1e5", Some(1)),
            ("1_000", Some(1)),
            ("1.", None),
            ("-", None),
            (".5", None),
            ("", None),
            ("12345678901234567890.123456789012345678901", Some(42)),
        ] {
            assert_eq!(plain_decimal(text.as_bytes()), len, "{text}");
        }
    }

    #[test]
    fn utf16_units_of_text() {
        let mut next = numbers();
        let alphabet = ['a', 'é', '€', '😀', '\u{7F}', '\u{80}', '\u{FFFF}', '\u{10FFFF}'];
        for _ in 0..20000 {
            let n = next(60);
            let s: String = (0..n).map(|_| alphabet[next(alphabet.len())]).collect();
            assert_eq!(utf16_units(s.as_bytes()), s.encode_utf16().count(), "{s:?}");
            assert_eq!(utf16_units_swar(s.as_bytes()), s.encode_utf16().count(), "{s:?}");
        }
    }

    #[test]
    fn idents() {
        let mut next = numbers();
        let alphabet = b"azAZ09_@[`{/: -.\x00\x7f\xc3";
        for _ in 0..20000 {
            let n = next(40);
            let b: Vec<u8> = (0..n).map(|_| alphabet[next(alphabet.len())]).collect();
            for start in 0..=b.len() {
                let expected = (start..b.len()).find(|&i| !is_ident(b[i])).unwrap_or(b.len());
                assert_eq!(ident_end(&b, start), expected);
            }
        }
    }
}
