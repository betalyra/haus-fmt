//! Streams: values arrive in chunks split anywhere (the same cases as the
//! TypeScript binding's StreamReader tests).

use haus::stream::{Options, Reader, decode, encode, values};
use haus::{Limits, SyntaxError, Value};
use std::fs;
use std::path::{Path, PathBuf};

fn tag(t: &str) -> Value {
    Value::variant(t, vec![]).unwrap()
}

/// All values of `bytes`, read in chunks of `size` bytes.
fn chunked(bytes: &[u8], size: usize) -> Result<Vec<Value>, SyntaxError> {
    let mut reader = Reader::default();
    let mut out = bytes.chunks(size).map(|c| reader.push(c)).collect::<Result<Vec<_>, _>>()?.concat();
    out.extend(reader.finish()?);
    Ok(out)
}

fn paths(dir: &str) -> Vec<PathBuf> {
    let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../test-suite").join(dir);
    let mut paths: Vec<_> = fs::read_dir(dir)
        .unwrap()
        .map(|e| e.unwrap().path())
        .filter(|p| p.extension().is_some_and(|e| e == "haus"))
        .collect();
    paths.sort();
    paths
}

fn suite(dir: &str) -> Vec<Vec<u8>> {
    paths(dir).iter().map(|p| fs::read(p).unwrap()).collect()
}

#[test]
fn any_chunking_gives_the_same_values() {
    for bytes in suite("valid") {
        let whole = haus::parse_bytes(&bytes).unwrap();
        for size in (1..10).chain([bytes.len().max(1)]) {
            assert_eq!(chunked(&bytes, size).unwrap(), whole, "chunk size {size}: {}", String::from_utf8_lossy(&bytes));
        }
    }
}

/// With the code of `NAME.error` (spec §17).
#[test]
fn invalid_input_is_rejected_in_any_chunking() {
    for path in paths("invalid") {
        let bytes = fs::read(&path).unwrap();
        let expected = fs::read_to_string(path.with_extension("error")).unwrap().trim().to_owned();
        for size in [1, 5, bytes.len().max(1)] {
            match chunked(&bytes, size) {
                Ok(_) => panic!("chunk size {size} accepted: {}", String::from_utf8_lossy(&bytes)),
                Err(e) => {
                    assert_eq!(e.code.as_str(), expected, "chunk size {size}: {e}: {}", String::from_utf8_lossy(&bytes))
                }
            }
        }
    }
}

#[test]
fn emits_each_value_as_soon_as_its_comma_arrives() {
    let mut r = Reader::default();
    assert_eq!(r.push(b"UserCreated { id: 1 ").unwrap(), []);
    assert_eq!(r.push(b"}").unwrap(), []); // a payload could still follow
    assert_eq!(r.push(b",\nHeart").unwrap().len(), 1);
    assert_eq!(r.push(b"beat").unwrap(), []);
    assert_eq!(r.finish().unwrap(), [tag("Heartbeat")]);
}

#[test]
fn does_not_split_on_commas_inside_strings_comments_or_payloads() {
    let text = "\"a,b\", /* , */ Pair(1, 2), // ,\n\"\"\"\n  x,\n  \"\"\",";
    let all = chunked(text.as_bytes(), 1).unwrap();
    assert_eq!(all[0], Value::string("a,b").unwrap());
    assert!(matches!(&all[1], Value::Variant { tag, args } if tag == "Pair" && args.len() == 2));
    assert_eq!(all[2], Value::string("x,").unwrap());
}

#[test]
fn reads_comments_between_values_split_anywhere() {
    let text = "// header, with a comma\nA { x: 1 }, // after A, [unbalanced\n/* block, with } and \" and /* nested, */ */\nB(2),\n\n// before C\nC { s: \"// not a comment\" } /* before the comma */ ,\n// trailing comment, {";
    let whole = haus::parse(text).unwrap();
    assert_eq!(whole.len(), 3);
    let bytes = text.as_bytes();
    for k in 0..=bytes.len() {
        let mut r = Reader::default();
        let mut got = r.push(&bytes[..k]).unwrap();
        got.extend(r.push(&bytes[k..]).unwrap());
        got.extend(r.finish().unwrap());
        assert_eq!(got, whole, "split at {k}");
    }
}

#[test]
fn errors_have_positions_in_the_whole_stream() {
    let mut r = Reader::default();
    r.push(b"A,\nB,\n").unwrap();
    let e = r.push(b"{ ok: true },").unwrap_err();
    assert_eq!((e.line, e.column), (3, 7));
}

#[test]
fn require_terminator_reports_a_cut_off_last_value() {
    let mut r = Reader::new(Options { require_terminator: true, ..Options::default() });
    assert_eq!(r.push(b"1000,\n100").unwrap().len(), 1);
    assert!(r.finish().unwrap_err().reason.contains("truncated"));
}

#[test]
fn the_text_limit_bounds_memory_for_a_value_that_never_ends() {
    let limits = Limits { max_text_length: 100, ..Limits::default() };
    let mut r = Reader::new(Options { limits, ..Options::default() });
    let e = r.push(format!("[{}", "1, ".repeat(100)).as_bytes()).unwrap_err();
    assert!(e.reason.contains("value longer than 100"));
}

#[test]
fn limits_apply_to_each_value() {
    let limits = Limits { max_number_length: 5, ..Limits::default() };
    let mut r = Reader::new(Options { limits, ..Options::default() });
    assert_eq!(r.push(b"12345, 123456,").unwrap(), [Value::from(12345)]);
    assert!(r.finish().unwrap_err().reason.contains("number literal longer than 5"));
}

#[test]
fn utf8_split_across_chunks() {
    let bytes = "\"Olá 😀\",".as_bytes();
    assert_eq!(chunked(bytes, 1).unwrap(), [Value::string("Olá 😀").unwrap()]);
}

/// The values `reader` gives for `chunks`, and the code of the error it ends with.
fn values_then_error(chunks: &[&[u8]]) -> (Vec<Value>, Option<haus::ErrorCode>) {
    let mut reader = Reader::default();
    let mut values = vec![];
    for chunk in chunks {
        match reader.push(chunk) {
            Ok(more) => values.extend(more),
            Err(e) => return (values, Some(e.code)),
        }
    }
    match reader.finish() {
        Ok(more) => (values.into_iter().chain(more).collect(), None),
        Err(e) => (values, Some(e.code)),
    }
}

/// Each chunk is checked for UTF-8 as it arrives (spec §4), so bytes that
/// aren't characters are never kept: a run of continuation bytes, which
/// start none, isn't read past its first chunk (spec §7,
/// `limits.memory.stream-reader`).
#[test]
fn invalid_utf8_is_found_in_the_chunk_that_has_it() {
    /// `start`, then `0x80` without end; counts the bytes read.
    struct Endless<'a>(&'a [u8], &'a std::cell::Cell<usize>);
    impl std::io::Read for Endless<'_> {
        fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
            assert!(self.1.get() < 1 << 20, "still reading after 1 MiB");
            let n = std::io::Read::read(&mut self.0, buf)?;
            buf[n..].fill(0x80);
            self.1.set(self.1.get() + buf.len());
            Ok(buf.len())
        }
    }
    for start in ["", "\"", "// ", "\"\"\"\n", "[1, "] {
        let read = std::cell::Cell::new(0);
        let e = values(Endless(start.as_bytes(), &read)).next().unwrap().unwrap_err();
        assert_eq!(e.code(), Some(haus::ErrorCode::InvalidUtf8), "{start:?}: {e}");
    }
}

/// Only the start of a character waits for the next chunk: bytes that can't
/// become one are an error at once, and one the input ends in is too.
#[test]
fn an_incomplete_character_waits_for_the_next_chunk() {
    let mut r = Reader::default();
    assert_eq!(r.push(b"\"\xF0\x9F").unwrap(), []);
    assert_eq!(r.push(b"\x98").unwrap(), []);
    assert_eq!(r.push(b"\x80\",").unwrap(), [Value::string("😀").unwrap()]);
    for bad in [b"\"\xE0\x80".as_slice(), b"\"\xED\xA0", b"\"\xF0\x80", b"\"\xF5", b"\"\xC0"] {
        assert_eq!(Reader::default().push(bad).unwrap_err().code, haus::ErrorCode::InvalidUtf8, "{bad:?}");
    }
    let mut r = Reader::default();
    assert_eq!(r.push(b"1 \xE2\x82").unwrap(), []);
    let e = r.finish().unwrap_err();
    assert_eq!((e.code, e.line, e.column), (haus::ErrorCode::InvalidUtf8, 1, 3));
}

/// The values before the bad byte come first, then `invalid-utf8`, at its
/// place in the stream, in every way to cut the input.
#[test]
fn values_before_invalid_utf8_come_first() {
    let text = b"1,\n2,\n \"a\xFF\", 3,";
    let expected = (vec![Value::from(1), Value::from(2)], Some(haus::ErrorCode::InvalidUtf8));
    for size in 1..=text.len() {
        assert_eq!(values_then_error(&text.chunks(size).collect::<Vec<_>>()), expected, "chunk size {size}");
    }

    let mut read = values(text.as_slice());
    assert!(read.next().unwrap().is_ok() && read.next().unwrap().is_ok());
    let Some(Err(haus::Error::Syntax(e))) = read.next() else { panic!("no error") };
    assert_eq!((e.code, e.line, e.column, e.offset), (haus::ErrorCode::InvalidUtf8, 3, 4, 9));
    assert!(read.next().is_none());
}

/// The errors of a stream come in its order, item by item, however the input
/// is cut: a syntax error in an item before the bad byte comes first, and
/// `invalid-utf8` before one in the item the byte is in.
#[test]
fn errors_come_in_stream_order() {
    use haus::ErrorCode::{InvalidUtf8, MissingComma, TextTooLong};
    for (text, code) in [
        (b"1, [2 3], \xFF".as_slice(), MissingComma),
        (b"1, [2 3],\xFF 4,", MissingComma),
        (b"1, [2 3 \xFF], 4,", InvalidUtf8),
        (b"1, [2 \xFF 3 4], 5,", InvalidUtf8),
        (b"1, // \xFF\n [2 3],", InvalidUtf8),
        (b"1, [2 3 \xE2\x82", InvalidUtf8),
    ] {
        for size in 1..=text.len() {
            let got = values_then_error(&text.chunks(size).collect::<Vec<_>>());
            assert_eq!(got, (vec![Value::from(1)], Some(code)), "{text:?}, chunk size {size}");
        }
    }
    // The text limit is reached before the bad byte.
    for size in 1..=12 {
        let mut r = Reader::new(Options {
            limits: haus::Limits { max_text_length: 5, ..Default::default() },
            ..Options::default()
        });
        let mut pushed = b"\"1234567\xFF\",".chunks(size).map(|c| r.push(c));
        assert_eq!(pushed.find_map(Result::err).unwrap().code, TextTooLong, "chunk size {size}");
    }
}

/// So do the values before a syntax error in the same chunk: an item's error
/// comes before a syntax error in a later item (spec §15, "Streams").
#[test]
fn values_before_a_syntax_error_come_first() {
    let expected = (vec![Value::from(1)], Some(haus::ErrorCode::MissingComma));
    assert_eq!(values_then_error(&[b"1, [1 2], 3,"]), expected);
    let e = decode::<String, _>("1, [1 2],".as_bytes()).next().unwrap().unwrap_err();
    assert_eq!(e.code(), Some(haus::ErrorCode::TypeMismatch), "{e}");
}

/// A source that gives each of its chunks to one read, then `end`s.
struct Chunks<'a, F>(std::slice::Iter<'a, &'a str>, F);

impl<F: FnMut() -> std::io::Result<usize>> std::io::Read for Chunks<'_, F> {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        match self.0.next() {
            Some(chunk) => std::io::Read::read(&mut chunk.as_bytes(), buf),
            None => (self.1)(),
        }
    }
}

/// A value is returned once its comma is read, whatever it ends with: a peer
/// that waits for an answer to it sends nothing more until then.
#[test]
fn a_value_waits_for_nothing_after_its_comma() {
    let ends = [
        "1,",
        "1,\n",
        "\"\",",
        "\"a\",",
        "x\"\",",
        "\"\"\"\n  a\n  \"\"\",",
        "\"\\\\\",",
        "[1, 2],",
        "T(1),",
        "1 /* c */,",
        "1 // c\n,",
    ];
    for text in ends {
        let expected = haus::parse(text).unwrap();
        // Whole, then one byte at a time.
        let bytes: Vec<&str> = (0..text.len()).map(|i| &text[i..i + 1]).collect();
        for chunks in [&[text][..], &bytes] {
            let blocked = || panic!("reads on after {text:?}");
            let read: Vec<Value> = values(Chunks(chunks.iter(), blocked)).take(1).map(Result::unwrap).collect();
            assert_eq!(read, expected, "{text:?}");
        }
    }
}

/// When a read fails, the values completed by the data read before it come
/// first, then the error.
#[test]
fn values_before_a_failed_read_come_first() {
    let failed = || Err(std::io::Error::other("connection reset"));
    let mut read = values(Chunks(["1,\n2, 3", "4, 5"].iter(), failed));
    let first: Vec<Value> = read.by_ref().take(3).map(Result::unwrap).collect();
    assert_eq!(first, [Value::from(1), Value::from(2), Value::from(34)]);
    assert!(matches!(read.next(), Some(Err(haus::Error::Io(_)))));
    assert!(read.next().is_none());
}

/// An error ends the stream: the reader gives it again, whatever comes after it.
#[test]
fn an_error_is_final() {
    let mut r = Reader::default();
    let e = r.push(b"1 2,").unwrap_err();
    assert_eq!(r.push(b"3,").unwrap_err(), e);
    assert_eq!(r.finish().unwrap_err(), e);
}

#[test]
fn reads_from_io_and_decodes() {
    let input = "Some(1),\nNone,\nSome(3),\n".as_bytes();
    assert_eq!(values(input).count(), 3);
    let decoded: Vec<Option<u8>> = decode(input).collect::<Result<_, _>>().unwrap();
    assert_eq!(decoded, [Some(1), None, Some(3)]);

    let e = decode::<Option<u8>, _>("Some(1),\nSome(300),\n".as_bytes()).find_map(Result::err).unwrap();
    assert_eq!(e.to_string(), "[1](Some)[0]: 300 is out of range for UInt8 (0 to 255)");
}

#[test]
fn encodes_one_value_per_line() {
    let mut out = Vec::new();
    encode(&mut out, [Some(1u8), None]).unwrap();
    assert_eq!(String::from_utf8(out).unwrap(), "Some(1),\nNone,\n");
}

#[test]
fn a_slash_at_the_end_is_an_error_not_a_panic() {
    // Found by fuzz/: `finish` read one byte past the end.
    for text in ["1 /", "/", "[1] /", "1, /"] {
        let mut r = Reader::default();
        let pushed = r.push(text.as_bytes());
        assert!(pushed.is_err() || r.finish().is_err(), "{text:?} should be rejected");
    }
}

#[test]
fn a_byte_order_mark_is_only_skipped_at_the_start() {
    // Found by fuzz/: the reader skipped one after every comma.
    let read = |text: &str| {
        let mut r = Reader::default();
        r.push(text.as_bytes()).and_then(|mut vs| {
            vs.extend(r.finish()?);
            Ok(vs)
        })
    };
    assert!(read("\u{FEFF}A, B").is_ok());
    assert!(read("A,\u{FEFF}").is_err());
    assert!(read("A,\u{FEFF} B, C").is_err());
}

/// A leading byte order mark is column 1, as in the whole-text parser
/// (design review S18): the reader skipped it without counting it.
#[test]
fn positions_after_a_byte_order_mark_are_the_parser_positions() {
    for text in ["\u{FEFF}{ ok: true }", "\u{FEFF}\u{1B}", "\u{FEFF}\",x"] {
        let whole = haus::parse(text).unwrap_err();
        let e = chunked(text.as_bytes(), text.len()).unwrap_err();
        assert_eq!(whole.line, 1, "{text:?}");
        assert_eq!((e.line, e.column, e.offset), (whole.line, whole.column, whole.offset), "{text:?}");
    }
}

#[test]
fn invalid_input_after_a_byte_order_mark_has_the_parser_positions() {
    for bytes in suite("invalid") {
        let bytes = [b"\xEF\xBB\xBF".as_slice(), &bytes].concat();
        let whole = haus::parse_bytes(&bytes).unwrap_err();
        for size in [1, 5, bytes.len()] {
            let e = chunked(&bytes, size).unwrap_err();
            assert_eq!(
                (e.line, e.column, e.code),
                (whole.line, whole.column, whole.code),
                "chunk size {size}: {}",
                String::from_utf8_lossy(&bytes)
            );
        }
    }
}

/// Many values in one chunk take linear time (design review S17): 200,000
/// values took about 14 s when each value moved the rest of the buffer.
#[test]
fn many_values_in_one_chunk_take_linear_time() {
    let text: String = (0..200_000).map(|i| format!("{{ id: {i} }},\n")).collect();
    let started = std::time::Instant::now();
    let values = Reader::default().push(text.as_bytes()).unwrap();
    assert_eq!(values.len(), 200_000);
    assert!(started.elapsed() < std::time::Duration::from_secs(5), "took {:?}", started.elapsed());
}

/// An empty item between commas is reported as the whole-file parser
/// reports it: the same code, message and place, in any chunking.
#[test]
fn an_empty_item_is_the_error_of_the_whole_file() {
    let seen = |e: &SyntaxError| (e.code.as_str(), e.reason.clone(), e.line, e.column);
    for text in ["1,,2", "1, ,2", "1,/*c*/,2", ",1", "1,\n// c\n,2", "1,,", "-,2"] {
        let whole = haus::parse(text).expect_err(text);
        if text != "-,2" {
            assert_eq!((whole.code.as_str(), whole.reason.as_str()), ("expected-value", "expected a value, found ','"));
        }
        for size in [1, 2, text.len()] {
            let streamed = chunked(text.as_bytes(), size).expect_err(text);
            assert_eq!(seen(&streamed), seen(&whole), "{text:?}, chunk size {size}");
        }
        let read: Result<Vec<Value>, _> = values(text.as_bytes()).collect();
        assert_eq!(read.expect_err(text).to_string(), haus::Error::from(whole).to_string(), "{text:?}");
    }
}

/// A stream of a later version is refused at the `s` of `#haus`, before
/// anything after it arrives (spec §6); what only starts like it goes on as
/// any text (`x""` after a letter is no byte string).
#[test]
fn a_version_directive_ends_the_stream_at_once() {
    for start in ["#haus", "\u{FEFF}#haus"] {
        let limits = haus::Limits { max_text_length: 4, ..haus::Limits::default() };
        let mut reader = haus::stream::Reader::new(haus::stream::Options { limits, ..Default::default() });
        let (last, before) = start.as_bytes().split_last().unwrap();
        for byte in before {
            assert_eq!(reader.push(&[*byte]).unwrap(), [], "{start:?}");
        }
        let e = reader.push(&[*last]).unwrap_err();
        let column = start.chars().count() - 4;
        assert_eq!((e.code, e.line, e.column), (haus::ErrorCode::VersionDirective, 1, column), "{start:?}");
    }
    for text in ["#h, 1", "#haux\"zz\", 1", "#x\"zz\", 1", "1, #haus"] {
        let e = haus::stream::values(text.as_bytes()).find_map(Result::err).unwrap();
        assert!(e.to_string().contains("expected a value, found '#'"), "{text:?}: {e}");
    }
}

/// CVE-2026-18401 / 68494: 1-byte chunked streaming numbers fail promptly at limits.
#[test]
fn chunked_streaming_numbers_respect_limits() {
    let limits = Limits { max_text_length: 32, max_number_length: 10, ..Limits::default() };
    let mut reader = Reader::new(Options { limits, ..Default::default() });
    let mut fed = 0;
    let mut code = None;
    for _ in 0..500 {
        fed += 1;
        if let Err(e) = reader.push(b"9") {
            code = Some(e.code);
            break;
        }
    }
    assert_eq!(code, Some(haus::ErrorCode::TextTooLong));
    assert!(fed <= 34, "fed {fed}");

    for text in ["99999999999,", "99999999999", "0xfffffffffff,"] {
        let limits = Limits { max_text_length: 1000, max_number_length: 10, ..Limits::default() };
        let mut r = Reader::new(Options { limits, ..Default::default() });
        let res =
            text.as_bytes().iter().try_for_each(|&b| r.push(&[b]).map(|_| ())).and_then(|()| r.finish().map(|_| ()));
        assert_eq!(res.unwrap_err().code, haus::ErrorCode::NumberTooLong, "{text}");
    }
}

/// CVE-2026-89425 / CVE-2025-49128: a 1 MiB duplicate key produces a bounded error message quickly.
#[test]
fn huge_invalid_token_error_is_bounded() {
    let huge = "a".repeat(1_000_000);
    let text = format!("{{ {huge}: 1, {huge}: 2 }}");
    let started = std::time::Instant::now();
    let err = haus::parse(&text).unwrap_err();
    assert!(started.elapsed() < std::time::Duration::from_secs(1));
    assert_eq!(err.code, haus::ErrorCode::DuplicateKey);
    assert!(err.to_string().len() < 512, "len {}", err.to_string().len());
}
