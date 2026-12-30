//! The text limit (spec §7.2), the one limit of length: of a text given
//! whole, of each value of a stream and each line of JSON Lines, of a JSON
//! text, and of a value built in code as it is written out. Each at the
//! limit and one character past it.

use haus::ErrorCode::{InvalidUtf8, StreamTruncated, TextTooLong, UnexpectedCloser};
use haus::json::{self, Json};
use haus::stream::{Options, Reader};
use haus::{
    ByteString, Bytes, Encode, Encoder, ErrorCode, FormatOptions, Limits, List, Number, Record, Style, Tag, Text,
    ToJson, Value,
};
use std::collections::BTreeMap;

/// The default limits, with a text limit of `max` characters.
fn within(max: usize) -> Limits {
    Limits { max_text_length: max, ..Limits::default() }
}

fn parsed(text: &str) -> Value {
    haus::parse_one(text).unwrap()
}

// ── texts ────────────────────────────────────────────────────────

/// The code, line and column of the error of a text given whole.
fn whole(text: &[u8], max: usize) -> Result<usize, (ErrorCode, usize, usize)> {
    haus::parse_bytes_with(text, &within(max)).map(|v| v.len()).map_err(|e| (e.code, e.line, e.column))
}

#[test]
fn a_text_given_whole_is_counted_whole() {
    assert_eq!(Limits::default().max_text_length, 16_777_216);
    // Values, whitespace, comments and commas; characters, not bytes.
    for text in ["1, 2 ", "1//ab", "[1,2]", "\"äöü\"", "\n\n\n\n1", "     "] {
        assert_eq!(text.chars().count(), 5, "{text:?}");
        assert!(whole(text.as_bytes(), 5).is_ok(), "{text:?}");
        assert_eq!(whole(text.as_bytes(), 4), Err((TextTooLong, 1, 1)), "{text:?}");
        // Not a byte order mark at the start.
        let marked = format!("\u{FEFF}{text}");
        assert!(whole(marked.as_bytes(), 5).is_ok(), "{text:?}");
        assert_eq!(whole(marked.as_bytes(), 4), Err((TextTooLong, 1, 2)), "{text:?}");
    }
    // Before anything is parsed, and after an invalid byte only if it stands within the limit.
    assert_eq!(whole(b"[1,,2,3,4]", 5), Err((TextTooLong, 1, 1)));
    assert_eq!(whole(b"12345\xFF", 5), Err((InvalidUtf8, 1, 6)));
    assert_eq!(whole(b"123456\xFF", 5), Err((TextTooLong, 1, 1)));
    // Each way to read a text.
    let five = within(5);
    assert_eq!(haus::parse_one_with("123456", &five).unwrap_err().code, TextTooLong);
    assert_eq!(haus::parse_each("1,2,3,4", &five).next().unwrap().unwrap_err().code, TextTooLong);
    assert_eq!(haus::has_comments("123456", &five).unwrap_err().code, TextTooLong);
    let options = haus::FormatOptions { limits: five, ..Default::default() };
    assert_eq!(haus::format("[1]", &options).unwrap(), "[1]\n");
    assert_eq!(haus::format("[1, 2]", &options).unwrap_err().code(), Some(TextTooLong));
}

/// Formatted text is within the limit too (spec §11, "Sizes"), so that it
/// can be read back: the whole of it, or each item of a stream.
#[test]
fn formatted_text_is_counted() {
    let of = |text: &str, max: usize, style: Style, stream: bool| {
        let options = FormatOptions { limits: within(max), style, stream, ..Default::default() };
        let whole = haus::format(text, &options).map_err(|e| match e {
            haus::Error::Encode(e) => (e.code, e.place()),
            e => panic!("{e}"),
        });
        // To a sink the same, or what is before the place where it goes over.
        let mut sink = vec![];
        let written = haus::format_to(text, &options, &mut sink);
        let sink = String::from_utf8(sink).unwrap();
        assert_eq!(written.is_ok(), whole.is_ok(), "{text}");
        if let Ok(whole) = &whole {
            assert_eq!(whole, &sink);
        }
        (whole, sink)
    };
    let long = |place: &str| Err((TextTooLong, place.to_owned()));
    // The whole text, its line breaks and commas included: characters, not bytes.
    let broken = "{\n  a: \"ä\",\n}\n";
    assert_eq!(of("{a:\"ä\"}", 14, Style::Pretty, false), (Ok(broken.to_owned()), broken.to_owned()));
    assert_eq!(of("{a:\"ä\"}", 13, Style::Pretty, false), (long("$"), broken.trim_end().to_owned()));
    assert_eq!(of("[1,2]", 7, Style::Compact, false).0, Ok("[1, 2]\n".to_owned()));
    assert_eq!(of("[1,2]", 6, Style::Compact, false).0, long("$"));
    assert_eq!(of("[1,2]", 5, Style::Minimised, false).0, long("$"));
    assert_eq!(of("1,2,3", 9, Style::Compact, false).0, Ok("1,\n2,\n3,\n".to_owned()));
    assert_eq!(of("1,2,3", 8, Style::Pretty, false).0, long("$"));
    // Of a stream each item, without the commas around it, with the line break after the one before.
    for style in [Style::Pretty, Style::Compact, Style::Minimised] {
        assert_eq!(of("1,2,34", 6, style, true).0, Ok("1,\n2,\n34,\n".to_owned()));
        let exact = "[12],\n[3,4],\n";
        if style == Style::Minimised {
            assert_eq!(of("[12],[3,4]", 10, style, true).0, Ok(exact.to_owned()));
        }
    }
    // The text read is counted in the same way.
    assert_eq!(of("[1],[2],[3]", 5, Style::Compact, true).0, Ok("[1],\n[2],\n[3],\n".to_owned()));
    let long_input = FormatOptions { limits: within(5), stream: true, ..Default::default() };
    assert_eq!(
        haus::format("1, [2,3,4],", &long_input).unwrap_err().to_string(),
        "value longer than 5 characters at 1:3"
    );
    let items = "1234567, [2,3,4,5,6,7,8,9]";
    assert_eq!(of(items, 26, Style::Pretty, true).0, Ok("1234567,\n[2, 3, 4, 5, 6, 7, 8, 9],\n".to_owned()));
    let deep = "1, [[[[1]]]]";
    let written = "1,\n[\n  [\n    [\n";
    assert_eq!(of(deep, 13, Style::Pretty, true), (long("$[1]"), written.to_owned()));
}

/// Nesting makes pretty text hundreds of times as long as it was read: it
/// stops at the limit.
#[test]
fn deep_pretty_text_stops_at_the_limit() {
    let options = FormatOptions { limits: within(1 << 20), ..Default::default() };
    let text = format!("{}{}", "[".repeat(255), "]".repeat(255));
    let text = format!("[{}]", vec![text; 200].join(","));
    assert_eq!(haus::format(&text, &options).unwrap_err().code(), Some(TextTooLong));
    let mut sink = vec![];
    assert_eq!(haus::format_to(&text, &options, &mut sink).unwrap_err().code(), Some(TextTooLong));
    assert!(sink.len() <= 1 << 20 && sink.len() > (1 << 20) - 1024, "{}", sink.len());
}

/// The values and the error (code, line, column) of a stream, the same however it is cut.
type Read = (Vec<Value>, Option<(ErrorCode, usize, usize)>);

fn stream(text: &[u8], max: usize) -> Read {
    let options = Options { limits: within(max), require_terminator: false };
    let read = |size: usize| {
        let mut values = vec![];
        let mut reader = Reader::new(options);
        let error = text.chunks(size).find_map(|chunk| {
            values.extend(reader.push(chunk).unwrap_or_default());
            reader.error().cloned()
        });
        let error = error.or_else(|| match reader.finish() {
            Ok(rest) => {
                values.extend(rest);
                None
            }
            Err(e) => Some(e),
        });
        (values, error.map(|e| (e.code, e.line, e.column)))
    };
    let results: Vec<Read> = (1..=text.len()).map(read).collect();
    assert!(results.iter().all(|r| *r == results[0]), "{text:?}: {results:?}");
    results[0].clone()
}

#[test]
fn a_stream_is_counted_value_by_value() {
    let one = || vec![Value::from(1)];
    // Between the commas, whitespace and comments included.
    assert_eq!(stream(b"1,\n 234,5", 5), (vec![1, 234, 5].into_iter().map(Value::from).collect(), None));
    assert_eq!(stream(b"1,\n 1234567", 5), (one(), Some((TextTooLong, 1, 3))));
    assert_eq!(stream(b"1,\n 2345,", 5), (one(), Some((TextTooLong, 1, 3))));
    assert_eq!(stream(b"123456,1", 5), (vec![], Some((TextTooLong, 1, 1))));
    assert_eq!(stream("\u{FEFF}12345,1".as_bytes(), 5).1, None);
    assert_eq!(stream("\u{FEFF}123456".as_bytes(), 5), (vec![], Some((TextTooLong, 1, 2))));
    // What follows the last comma, also without a value in it.
    assert_eq!(stream(b"1,//abc", 5), (one(), None));
    assert_eq!(stream(b"1,//abcd", 5), (one(), Some((TextTooLong, 1, 3))));
    assert_eq!(stream(b"1,      ", 5), (one(), Some((TextTooLong, 1, 3))));
    // Before its errors, as far as the item goes, which may end early.
    assert_eq!(stream(b"[1,,2,3,4]", 5), (vec![], Some((TextTooLong, 1, 1))));
    assert_eq!(stream(b"[1}xxxx", 5), (vec![], Some((UnexpectedCloser, 1, 3))));
    assert_eq!(stream(b"12345\xFF", 5), (vec![], Some((InvalidUtf8, 1, 6))));
    assert_eq!(stream(b"123456\xFF", 5), (vec![], Some((TextTooLong, 1, 1))));
}

#[test]
fn a_stream_given_whole_has_no_limit_of_its_own() {
    // 17 Mi characters of short values.
    let text = "1234567,".repeat(17 << 17);
    assert_eq!(haus::parse(&text).unwrap_err().code, TextTooLong);
    let values: Vec<u32> = haus::from_str_all(&text).unwrap();
    assert_eq!((values.len(), values[17]), (17 << 17, 1_234_567));
    // The error of a value comes before a mistake in a later one.
    let e = haus::from_str_all::<String>("1,\n\"ok\",\n\"ok\" \"oops\"").unwrap_err();
    assert_eq!(e.code(), Some(ErrorCode::TypeMismatch));
}

#[test]
fn a_stream_cut_off_in_strict_mode_is_truncated_before_nothing_else() {
    let options = Options { limits: within(5), require_terminator: true };
    let mut reader = Reader::new(options);
    assert_eq!(reader.push(b"12345").unwrap(), []);
    assert_eq!(reader.finish().unwrap_err().code, StreamTruncated);
    assert_eq!(Reader::new(options).push(b"123456").unwrap_err().code, TextTooLong);
}

#[test]
fn json_texts_and_lines_are_counted_as_written() {
    let read = |text: &str, max: usize| json::parse_with(text, &within(max)).map(|_| ()).map_err(|e| e.code);
    for text in [r#""\u0061""#, "[1,2,3] ", "{\"a\": 1}"] {
        assert_eq!(text.len(), 8);
        assert_eq!((read(text, 8), read(text, 7)), (Ok(()), Err(TextTooLong)), "{text}");
    }
    // Before a mistake in it; the members a type ignores are part of it.
    assert_eq!(read("[1,,2]", 5), Err(TextTooLong));
    // What it holds has no limit of its own: this value is written with 14 characters.
    let nine = within(9);
    assert!(json::from_str_with::<Vec<Vec<u8>>>("[[1,2,3]]", &nine).is_ok());
    let value = json::from_str_with::<Vec<Option<bool>>>("[[true]]", &nine);
    assert!(value.is_err());
    assert!(json::from_str_with::<Vec<Option<bool>>>("[true]", &within(6)).is_ok());

    let lines = |text: &[u8], max: usize| {
        let read = json::decode_with::<u32, _>(text, within(max)).collect::<Vec<_>>();
        read.into_iter().map(|r| r.map_err(|e| e.to_string())).collect::<Vec<_>>()
    };
    let too_long = |line: usize, max: usize, column: usize| {
        Err(format!("JSON Lines: line {line} is longer than {max} characters at {line}:{column}"))
    };
    // Without the line end, CR LF too; also a line of only whitespace.
    assert_eq!(lines(b"12345\n12345\r\n67", 5), [Ok(12345), Ok(12345), Ok(67)]);
    assert_eq!(lines(b"1\n123456\n2", 5), [Ok(1), too_long(2, 5, 1)]);
    assert_eq!(lines(b"1\n      \n2", 5), [Ok(1), too_long(2, 5, 1)]);
    assert_eq!(lines("\u{FEFF}12345\n".as_bytes(), 5), [Ok(12345)]);
    assert_eq!(lines("\u{FEFF}123456\n".as_bytes(), 5), [too_long(1, 5, 2)]);
    // As a stream: the characters before an invalid byte are counted first.
    assert_eq!(lines(b"12345\xFF\n", 5), [Err("invalid UTF-8 at 1:6".to_owned())]);
    assert_eq!(lines(b"123456\xFF\n", 5), [too_long(1, 5, 1)]);
    assert_eq!(lines(b"\xEF\xBB\xBF123456\xFF\n", 5), [too_long(1, 5, 2)]);
    // Before it, a carriage return is no line end.
    assert_eq!(lines(b"1234\r\xFF\n", 5), [Err("invalid UTF-8 at 1:6".to_owned())]);
    assert_eq!(lines(b"12345\r\xFF\n", 5), [too_long(1, 5, 1)]);
    assert_eq!(lines(b"\xEF\xBB\xBF", 5), []);
}

// ── values built in code ─────────────────────────────────────────

/// Builds with `build` at the limit `length`, and not with one less.
fn at_limit<T>(length: usize, build: impl Fn(&Limits) -> Result<T, haus::ValueError>) {
    assert!(build(&within(length)).is_ok(), "{length}");
    assert_eq!(build(&within(length - 1)).err().map(|e| e.code), Some(TextTooLong), "{length}");
}

#[test]
fn a_length_is_that_of_the_canonical_form_and_two() {
    let texts = [
        "1",
        "-19.90",
        "None",
        "[]",
        "{}",
        "\"\"",
        "x\"\"",
        "[1,2]",
        "{ b: 1, \"a b\": [x\"00ff\"] }",
        "T { a: { b: T(1, 2) } }",
        "T({ a: 1 }, 2)",
        "Some(Some({}))",
        "[\"\\u{2028}\\u{0}\\n\\\"\\\\é😀\"]",
        "{ \"é\": 0xFF, \"\": 1E+05 }",
    ];
    for text in texts {
        let v = parsed(text);
        assert_eq!(v.length(), haus::canonical(&v).chars().count() as u64 + 2, "{text}");
    }
    let odd = Value::string("\u{2028}\0\n\"\\\u{202E}é😀\u{7F}\u{85}\t\r").unwrap();
    assert_eq!(odd.length(), haus::canonical(&odd).chars().count() as u64 + 2);
}

#[test]
fn every_constructor_checks_the_length() {
    at_limit(7, |l| Number::with_limits("12345", l));
    at_limit(5, |l| Number::with_limits("0xFF", l));
    at_limit(6, |l| Tag::with_limits("None", l));
    at_limit(7, |l| Text::with_limits("äöü", l));
    // With its escapes.
    at_limit(4 + 2 + 8 + 6, |l| Text::with_limits("\n\u{2028}\u{7F}", l));
    at_limit(4 + 1 + 4, |l| ByteString::with_limits(vec![0, 1], l));
    at_limit(7, |l| List::with_limits(vec![1.into(), 2.into()], l));
    at_limit(4, |l| Value::array_with(vec![], l));
    at_limit(6, |l| Value::variant_with("T", vec![1.into()], l));
    at_limit(8, |l| Value::variant_with("T", vec![parsed("{ a: 1 }")], l));
    at_limit(7, |l| Record::from_fields_with([("a", Value::from(1))], l));
    // A key that is quoted.
    at_limit(9, |l| Record::from_fields_with([("é", Value::from(1))], l));
    at_limit(11, |l| {
        let mut r = Record::new();
        r.insert("a", 1).unwrap();
        r.insert_with("b", 2, l).map(|()| r)
    });
    // The rest of a record stays as it was.
    let mut r = Record::from_fields([("a", Value::from(1))]).unwrap();
    assert_eq!(r.insert_with("b", 2, &within(10)).unwrap_err().code, TextTooLong);
    assert_eq!(Value::from(r.clone()).length(), 7);
    r.insert("b", "x").unwrap();
    assert_eq!(haus::canonical(&r.into()), r#"{a:1,b:"x"}"#);
}

/// The default limit, 16 Mi characters.
#[test]
fn the_default_limit_is_applied() {
    const MAX: usize = 16 * 1024 * 1024;
    // The quotes, and two more.
    assert!(Text::new("ä".repeat(MAX - 4)).is_ok());
    assert_eq!(Text::new("x".repeat(MAX - 3)).unwrap_err().code, TextTooLong);
    assert!(ByteString::new(vec![0; MAX / 2 - 3]).is_ok());
    assert_eq!(ByteString::new(vec![0; MAX / 2 - 2]).unwrap_err().code, TextTooLong);
    assert_eq!(Tag::new(&"T".repeat(MAX - 1)).unwrap_err().code, TextTooLong);
    // A tag that breaks the tag rule is that first.
    assert_eq!(Tag::new(&"t".repeat(MAX - 1)).unwrap_err().code, ErrorCode::InvalidTag);
    let half = Value::string("x".repeat(MAX / 2)).unwrap();
    assert_eq!(Value::array(vec![half.clone(), half]).unwrap_err().code, TextTooLong);
}

/// x₀ = [], xₙ₊₁ = [xₙ, xₙ]: refused where it is built (spec §7.2).
#[test]
fn a_value_that_doubles_is_refused_at_the_limit() {
    let mut v = Value::array(vec![]).unwrap();
    let mut n = 0;
    let e = loop {
        match Value::array(vec![v.clone(), v.clone()]) {
            Ok(next) => v = next,
            Err(e) => break e,
        }
        n += 1;
    };
    // The canonical form of xₙ has 5 · 2ⁿ − 3 characters.
    assert_eq!((e.code, n), (TextTooLong, 21));
    assert_eq!(v.length(), 5 * (1 << 21) - 3 + 2);
}

#[test]
fn a_part_keeps_the_limits_it_was_built_with() {
    let long = Value::number_with(&"7".repeat(2000), &Limits { max_number_length: 3000, ..Limits::default() }).unwrap();
    // Its length counts, and nothing else of it is checked again.
    assert_eq!(Value::array(vec![long.clone()]).unwrap().length(), 2004);
    at_limit(2004, |l| Value::array_with(vec![long.clone()], l));
    // A value parsed: its own length, not that of its text.
    let spaced = parsed("[ 1 , /* two */ 2 ]");
    at_limit(9, |l| Value::array_with(vec![spaced.clone()], l));
    let zeros = parsed("\"\\u{002028}\"");
    at_limit(4 + 8 + 2, |l| Value::array_with(vec![zeros.clone()], l));
}

/// A value at the limit is read back minimised, as a document and in a stream.
#[test]
fn a_value_within_the_limit_is_read_back() {
    let v = parsed(r#"T { a: [1, "é\n"], b: Some(None), "c d": x"00" }"#);
    let limits = within(v.length() as usize);
    let text = haus::ser::write_minimised(&v);
    assert_eq!(haus::parse_one_with(&format!("{text},\n"), &limits).unwrap(), v);
    let options = Options { limits, ..Options::default() };
    let twice = format!("{text},\n{text},\n");
    let values: Result<Vec<Value>, _> = haus::stream::values_with(twice.as_bytes(), options).collect();
    assert_eq!(values.unwrap(), [v.clone(), v]);
}

// ── encoders ─────────────────────────────────────────────────────

/// Encoded to haus and to JSON, a value counts the characters of its canonical form.
fn encoded_at_its_length<T: Encode + ToJson>(x: T) {
    let e = |max: u64| Encoder::new(&within(max as usize)).reveal_secrets();
    let length = x.encode_with(e(1 << 30)).unwrap().length();
    let codes =
        |max: u64| [x.encode_with(e(max)).err(), x.to_json_with(e(max)).err()].map(|e| e.map(|e| (e.code, e.place())));
    let text = haus::to_string_with(&x, e(length)).unwrap();
    assert_eq!(codes(length), [None, None], "{text}");
    let too_long = Some((TextTooLong, "$".to_owned()));
    assert_eq!(codes(length - 1), [too_long.clone(), too_long], "{text}");
}

#[test]
fn encoders_count_the_canonical_form() {
    let map = |k: &str, v: Option<u8>| BTreeMap::from([(k.to_owned(), v), ("z".to_owned(), None)]);
    encoded_at_its_length(12345u32);
    encoded_at_its_length(-12345i64);
    encoded_at_its_length(haus::Int::from(123_456_789_012_345_678_901i128));
    encoded_at_its_length(haus::Decimal::new("19.90").unwrap());
    encoded_at_its_length(vec![0.1f64, 1e300, f64::NAN, f64::INFINITY, f64::NEG_INFINITY]);
    encoded_at_its_length(vec![true, false]);
    encoded_at_its_length("é\n\u{2028}\"".to_owned());
    encoded_at_its_length(Bytes(vec![1, 2, 3]));
    encoded_at_its_length(vec![map("a", Some(1)), map("b c", None)]);
    // A record payload has no parentheses.
    encoded_at_its_length(Some(map("a", Some(1))));
    encoded_at_its_length(vec![Some(Some(vec![1u8])), Some(None), None]);
    encoded_at_its_length(vec![Ok(map("a", None)), Err("no".to_owned())]);
    encoded_at_its_length(haus::Secret::new(Some("abc".to_owned())).into_inner());
    encoded_at_its_length(haus::time::Date::new("2026-11-18").unwrap());
    encoded_at_its_length(vec![haus::uuid::Uuid::new("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57").unwrap()]);
    encoded_at_its_length(vec![Some(parsed("{ a: 1 }")), Some(parsed("[1]")), None]);
    encoded_at_its_length(vec![
        haus::from_str::<haus::AnyTag>("T { a: 1 }").unwrap(),
        haus::from_str("T(1, 2)").unwrap(),
        haus::from_str("Abc").unwrap(),
    ]);
}

#[test]
fn a_stream_says_which_value_is_too_long() {
    let few = Encoder::new(&within(9));
    let mut out = Vec::new();
    let e = haus::stream::encode_with(&mut out, [vec!["abc".to_owned()], vec!["abcd".to_owned()]], few).unwrap_err();
    let haus::Error::Encode(e) = e else { panic!("{e}") };
    assert_eq!((e.code, e.place()), (TextTooLong, "$[1]".to_owned()));
    assert_eq!(String::from_utf8(out).unwrap(), "[\"abc\"],\n");
}

/// A value that exists is written, whatever the limits, and decoded.
#[test]
fn writers_and_decoders_never_check_it() {
    let raised = within(1 << 26);
    let long = Value::array_with(vec![Value::string_with("x".repeat(17 << 20), &raised).unwrap()], &raised).unwrap();
    assert_eq!(haus::ser::write(&long).len() as u64, long.length() - 2);
    assert_eq!(haus::canonical(&long).len() as u64, long.length() - 2);
    assert_eq!(<Vec<String> as haus::Decode>::decode(&long).unwrap()[0].len(), 17 << 20);
    assert!(haus::to_haus_json(&long).len() > 17 << 20);
    let Json::Object(_) = json::to_self_describing(&long) else { panic!("an envelope") };
}

/// Constructors apply the number limits to the normalized literal, and don't convert one that can't meet them.
#[test]
fn constructors_apply_the_number_limits() {
    let huge = format!("{}.5e-{}", "9".repeat(5000), "9".repeat(30));
    let code = |text: &str| Number::new(text).map(|n| n.len()).map_err(|e| e.code);
    assert_eq!(code(&huge), Err(ErrorCode::NumberTooLong));
    assert_eq!(code("1e9999"), Err(ErrorCode::ExponentTooLarge));
    for prefix in ["0x", "-0x", "0b"] {
        let start = std::time::Instant::now();
        assert_eq!(code(&format!("{prefix}{}", "1".repeat(2_000_000))), Err(ErrorCode::NumberTooLong));
        // Converting it digit by digit takes over a minute.
        assert!(start.elapsed().as_secs() < 5);
        assert_eq!(code(&format!("{prefix}{}1", "0".repeat(10_000))), Ok(prefix.len() - 1));
        assert_eq!(code(&format!("{prefix}{}g", "1".repeat(10_000))), Err(ErrorCode::InvalidNumber));
    }
    // 600 digits with a `_` between each two: more than 1000 characters, and a number of 600.
    let separated = vec!["1"; 600].join("_");
    assert_eq!(code(&separated), Ok(600));
    assert!(Encoder::default().number(&separated).is_ok());
    // The least number with 1001 digits, and the one before it, in hex.
    let limits = Limits { max_number_length: 4, ..Limits::default() };
    let small = |text: &str| Number::with_limits(text, &limits).map(|n| n.to_string()).map_err(|e| e.code);
    assert_eq!((small("0x270F"), small("0x2710")), (Ok("9999".to_owned()), Err(ErrorCode::NumberTooLong)));
    // A value parsed with larger limits has them, and its canonical form has no limit.
    let raised = Limits { max_number_length: 6000, max_exponent: u64::MAX, ..Limits::default() };
    assert_eq!(haus::canonical(&haus::parse_one_with(&huge, &raised).unwrap()), huge);
}
