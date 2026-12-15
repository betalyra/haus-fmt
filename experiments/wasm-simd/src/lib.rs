//! The haus parser in WebAssembly: raw exports over linear memory, no
//! wasm-bindgen. JavaScript writes the input into a buffer this module
//! owns (`input_ptr`), calls an export with its length, and reads the
//! results (the tape, a text, floats, error details) straight out of
//! memory. Everything is reused from call to call: one document at a time,
//! single-threaded.
//!
//! Two parsers:
//! - the tape parser (src/tape.rs): a copy of rust/haus's parser that writes
//!   a flat tape instead of `haus::Value`s, with the simd128 scanners of
//!   src/scan.rs when built with `--features explicit-simd`;
//! - rust/haus itself (`haus::parse_one`), for the canonical form, the hash
//!   and self-describing JSON, and as the reference.

mod keys;
// With explicit-simd, the SWAR scanners are only the tests' reference.
#[cfg_attr(feature = "explicit-simd", allow(dead_code))]
mod scan;
pub mod tape;

use haus::{ErrorCode, Limits};
use tape::{K_ARR, K_NUM_ARENA, K_NUM_SRC, K_REC, K_STR_SRC, K_VAR, Tape, node_words};

/// Flags of the exports that read the input.
const VALIDATE_UTF8: u32 = 1; // the input is bytes from elsewhere: check it is UTF-8 (encodeInto's output always is)
const UTF16: u32 = 2; // turn the tape's offsets into UTF-16 offsets when the input isn't ASCII
const ONE_VALUE: u32 = 4; // exactly one top-level value (`parse` in TypeScript), else not-one-value

struct State {
    input: Vec<u8>,
    paths: Vec<u8>,
    tape: Tape,
    out: Vec<u8>,
    floats: Vec<f64>,
    found: Vec<u32>,
    /// [ascii, error code ptr, error code len, error offset (bytes), line, column, out len, tape values]
    info: [u32; 8],
}

static mut STATE: State = State {
    input: Vec::new(),
    paths: Vec::new(),
    tape: Tape::new(),
    out: Vec::new(),
    floats: Vec::new(),
    found: Vec::new(),
    info: [0; 8],
};

fn state() -> &'static mut State {
    // SAFETY: WebAssembly here is single-threaded, and no export calls
    // another: one reference at a time.
    unsafe { &mut *std::ptr::addr_of_mut!(STATE) }
}

static LIMITS: Limits = Limits {
    max_depth: 256,
    max_number_length: 1000,
    max_exponent: 6144,
    max_string_length: 16 * 1024 * 1024,
    max_nodes: 64 * 1024 * 1024,
};

/// A buffer of at least `cap` bytes for the input; its address (stable until the next call with a larger `cap`).
#[unsafe(no_mangle)]
pub extern "C" fn input_ptr(cap: usize) -> *mut u8 {
    let s = state();
    if s.input.len() < cap {
        s.input.resize(cap.next_power_of_two(), 0);
    }
    s.input.as_mut_ptr()
}

/// A buffer of at least `cap` bytes for the paths of `lookup`.
#[unsafe(no_mangle)]
pub extern "C" fn paths_ptr(cap: usize) -> *mut u8 {
    let s = state();
    if s.paths.len() < cap {
        s.paths.resize(cap.next_power_of_two(), 0);
    }
    s.paths.as_mut_ptr()
}

#[unsafe(no_mangle)]
pub extern "C" fn info_ptr() -> *const u32 {
    state().info.as_ptr()
}
#[unsafe(no_mangle)]
pub extern "C" fn tape_ptr() -> *const u32 {
    state().tape.words.as_ptr()
}
#[unsafe(no_mangle)]
pub extern "C" fn tape_len() -> usize {
    state().tape.words.len()
}
#[unsafe(no_mangle)]
pub extern "C" fn arena_ptr() -> *const u8 {
    state().tape.arena.as_ptr()
}
#[unsafe(no_mangle)]
pub extern "C" fn out_ptr() -> *const u8 {
    state().out.as_ptr()
}
#[unsafe(no_mangle)]
pub extern "C" fn floats_ptr() -> *const f64 {
    state().floats.as_ptr()
}
#[unsafe(no_mangle)]
pub extern "C" fn found_ptr() -> *const u32 {
    state().found.as_ptr()
}

/// Nothing: the cost of a call across the boundary.
#[unsafe(no_mangle)]
pub extern "C" fn noop(len: usize) -> i32 {
    len as i32
}

fn fail(info: &mut [u32; 8], src: &str, code: ErrorCode, at: usize) -> i32 {
    let name = code.as_str();
    let (line, column) = tape::position(src, at);
    info[1] = name.as_ptr() as u32;
    info[2] = name.len() as u32;
    info[3] = at as u32;
    info[4] = line as u32;
    info[5] = column as u32;
    -1
}

/// The input as text: checked to be UTF-8 when it is bytes from elsewhere.
fn text<'a>(input: &'a [u8], flags: u32, info: &mut [u32; 8]) -> Result<&'a str, i32> {
    if flags & VALIDATE_UTF8 == 0 {
        // SAFETY: the caller says so: TextEncoder's output is UTF-8.
        return Ok(unsafe { std::str::from_utf8_unchecked(input) });
    }
    std::str::from_utf8(input).map_err(|e| {
        let valid = &input[..e.valid_up_to()];
        // SAFETY: the bytes before `valid_up_to` are UTF-8.
        fail(info, unsafe { std::str::from_utf8_unchecked(valid) }, ErrorCode::InvalidUtf8, valid.len())
    })
}

/// Parse the input with the tape parser: how many top-level values (-1: an error, in info).
#[unsafe(no_mangle)]
pub extern "C" fn parse(len: usize, flags: u32) -> i32 {
    let s = state();
    let src = match text(&s.input[..len], flags, &mut s.info) {
        Ok(src) => src,
        Err(e) => return e,
    };
    match tape::parse(src, &LIMITS, &mut s.tape) {
        Err(e) => fail(&mut s.info, src, e.code, e.at),
        Ok(n) if flags & ONE_VALUE != 0 && n != 1 => fail(&mut s.info, src, ErrorCode::NotOneValue, src.len()),
        Ok(n) => {
            let ascii = scan::is_ascii(src.as_bytes());
            s.info[0] = u32::from(ascii);
            s.info[7] = n as u32;
            if flags & UTF16 != 0 && !ascii {
                tape::to_utf16(src.as_bytes(), &mut s.tape.words);
            }
            n as i32
        }
    }
}

/// Parse the input with rust/haus (`haus::parse_one`): 1, or -1 and the error in info.
#[unsafe(no_mangle)]
pub extern "C" fn parse_ref(len: usize, flags: u32) -> i32 {
    with_value(len, flags, |_, _| {})
}

fn with_value(len: usize, flags: u32, then: impl FnOnce(&haus::Value, &mut Vec<u8>)) -> i32 {
    let s = state();
    let src = match text(&s.input[..len], flags, &mut s.info) {
        Ok(src) => src,
        Err(e) => return e,
    };
    match haus::parse_one_with(src, &LIMITS) {
        Ok(v) => {
            s.out.clear();
            then(&v, &mut s.out);
            s.info[6] = s.out.len() as u32;
            1
        }
        Err(e) => {
            let name = e.code.as_str();
            s.info[1] = name.as_ptr() as u32;
            s.info[2] = name.len() as u32;
            s.info[3] = e.offset as u32;
            s.info[4] = e.line as u32;
            s.info[5] = e.column as u32;
            -1
        }
    }
}

/// The canonical form of the one value of the input (spec §12), into out.
#[unsafe(no_mangle)]
pub extern "C" fn canonical(len: usize, flags: u32) -> i32 {
    with_value(len, flags, |v, out| out.extend_from_slice(haus::canonical(v).as_bytes()))
}

/// The hash of the one value of the input (SHA-256 of its canonical form, 64 hex digits), into out.
#[unsafe(no_mangle)]
pub extern "C" fn hash(len: usize, flags: u32) -> i32 {
    with_value(len, flags, |v, out| out.extend_from_slice(haus::hash(v).as_bytes()))
}

/// The one value of the input as self-describing JSON (spec §16.2), into out.
#[unsafe(no_mangle)]
pub extern "C" fn to_haus_json(len: usize, flags: u32) -> i32 {
    with_value(len, flags, |v, out| out.extend_from_slice(haus::to_haus_json(v).as_bytes()))
}

// ── on-demand access: paths on the tape ─────────────────────────

/// The index after the node at `i` and everything in it.
#[inline]
fn after(words: &[u32], i: usize) -> usize {
    match words[i] & 15 {
        K_ARR | K_REC | K_VAR => words[i + 1] as usize,
        _ => i + 3,
    }
}

/// The bytes of a text node (string or number) at `i`.
#[inline]
fn bytes_of<'a>(input: &'a [u8], arena: &'a [u8], words: &[u32], i: usize) -> &'a [u8] {
    let (at, len) = (words[i + 1] as usize, words[i + 2] as usize);
    match words[i] & 15 {
        K_STR_SRC | K_NUM_SRC => &input[at..at + len],
        _ => &arena[at..at + len],
    }
}

/// The node of the field `key` of the record at `i` (or of the record of `Tag { … }`).
fn field(input: &[u8], arena: &[u8], words: &[u32], mut i: usize, key: &[u8]) -> Option<usize> {
    let w = words[i];
    if w & 15 == K_VAR && w >> 4 == 1 && words[i + 4] & 15 == K_REC {
        i += 4;
    }
    let w = words[i];
    if w & 15 != K_REC {
        return None;
    }
    let mut at = i + 2;
    for _ in 0..w >> 4 {
        let value = at + 3;
        if bytes_of(input, arena, words, at) == key {
            return Some(value);
        }
        at = after(words, value);
    }
    None
}

/// The node of item `k` of the array at `i` (or argument `k` of a variant).
fn item(words: &[u32], i: usize, k: u32) -> Option<usize> {
    let w = words[i];
    let mut at = match w & 15 {
        K_ARR => i + 2,
        K_VAR => i + 4,
        _ => return None,
    };
    if k >= w >> 4 {
        return None;
    }
    for _ in 0..k {
        at = after(words, at);
    }
    Some(at)
}

/// Each path of the paths buffer (`len` bytes) on the tape of the last
/// `parse` without UTF16: its node index, or u32::MAX, into found. A path is
/// its segments, each a key (UTF-8) or 0xFE and the index in decimal,
/// separated by 0xFF; paths are separated by 0xFD (no UTF-8 byte is one of
/// these three). How many paths.
#[unsafe(no_mangle)]
pub extern "C" fn lookup(len: usize) -> i32 {
    let s = state();
    let (input, arena, words) = (&s.input[..], &s.tape.arena[..], &s.tape.words[..]);
    s.found.clear();
    for path in s.paths[..len].split(|&c| c == 0xFD) {
        let mut at = Some(0);
        for seg in path.split(|&c| c == 0xFF) {
            let Some(i) = at else { break };
            at = match seg.split_first() {
                Some((0xFE, digits)) => {
                    let k = digits.iter().fold(0u32, |n, &d| n * 10 + u32::from(d - b'0'));
                    item(words, i, k)
                }
                _ => field(input, arena, words, i, seg),
            };
        }
        s.found.push(at.map_or(u32::MAX, |i| i as u32));
    }
    s.found.len() as i32
}

// ── columns: the numbers of a field into a Float64Array ─────────

/// Parse the input (one value, a record; with `stream`, a stream of them),
/// and every number inside the field `geometry` of each (in document order)
/// as a float64 into floats: how many (-1: a syntax error, in info; -2: a
/// value without that field).
fn geometry(len: usize, flags: u32, stream: bool) -> i32 {
    let n = parse(len, flags & !UTF16 | if stream { 0 } else { ONE_VALUE });
    if n < 0 {
        return n;
    }
    let s = state();
    let (input, arena, words) = (&s.input[..], &s.tape.arena[..], &s.tape.words[..]);
    s.floats.clear();
    let mut value = 0;
    for _ in 0..n {
        let Some(start) = field(input, arena, words, value, b"geometry") else { return -2 };
        let end = after(words, start);
        let mut i = start;
        while i < end {
            let w = words[i];
            if matches!(w & 15, K_NUM_SRC | K_NUM_ARENA) {
                // SAFETY: number literals are ASCII.
                let text = unsafe { std::str::from_utf8_unchecked(bytes_of(input, arena, words, i)) };
                s.floats.push(text.parse::<f64>().unwrap_or(f64::NAN));
            }
            i += node_words(w);
        }
        value = after(words, value);
    }
    s.floats.len() as i32
}

/// [`geometry`] of one document.
#[unsafe(no_mangle)]
pub extern "C" fn geometry_floats(len: usize, flags: u32) -> i32 {
    geometry(len, flags, false)
}

/// [`geometry`] of a stream (`a, b, c,`): the numbers of all its values, into one column.
#[unsafe(no_mangle)]
pub extern "C" fn stream_geometry_floats(len: usize, flags: u32) -> i32 {
    geometry(len, flags, true)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The tape parser rejects what rust/haus rejects, with the same code
    /// and position, and accepts what it accepts: on the conformance suite.
    #[test]
    fn same_as_rust_haus_on_the_test_suite() {
        let root = concat!(env!("CARGO_MANIFEST_DIR"), "/../../test-suite");
        let mut checked = 0;
        for dir in ["valid", "invalid"] {
            for entry in std::fs::read_dir(format!("{root}/{dir}")).unwrap() {
                let path = entry.unwrap().path();
                if path.extension().is_none_or(|e| e != "haus") {
                    continue;
                }
                let bytes = std::fs::read(&path).unwrap();
                let Ok(src) = std::str::from_utf8(&bytes) else { continue };
                let reference = haus::parse(src);
                let mut t = Tape::default();
                let ours = tape::parse(src, &LIMITS, &mut t);
                match (reference, ours) {
                    (Ok(vs), Ok(n)) => assert_eq!(vs.len(), n, "{path:?}"),
                    (Err(e), Err(f)) => {
                        assert_eq!(e.code, f.code, "{path:?}");
                        assert_eq!((e.line, e.column), tape::position(src, f.at), "{path:?}");
                    }
                    (r, o) => panic!("{path:?}: rust/haus {r:?}, tape {o:?}"),
                }
                checked += 1;
            }
        }
        assert!(checked >= 160, "{checked}");
    }
}
