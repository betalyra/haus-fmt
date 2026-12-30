//! The fuzzing runner (fuzz/README.md): `fuzz_runner [--stream] DIR N` parses
//! DIR/00000.haus … DIR/{N-1}.haus and prints one line each:
//! `ok <values>` in the test-suite JSON encoding, or `err <line> <column> <code> <reason>`
//! (the error code of spec §17).
//! With `--stream`, each file goes through the stream reader in chunks
//! (see `chunks`); with `--canonical`, `ok` is followed by the canonical form
//! of each value (spec §12) as a JSON array of strings. `fuzz_runner
//! --stream-stdin` reads one stream from standard input and prints `ok COUNT`
//! (the timing suite's flat-memory check).
//!
//! `--limits FILE` is the limits fuzzer's mode (fuzz/README.md, "Limits"), a case a
//! line with limits of its own: see `limit_line`.
//!
//! The formatter fuzzer (`main.ts --format`) uses two more modes:
//! `--format STYLE [--indent N] [--width N] DIR N` formats each file in the
//! layout STYLE (`pretty`, `compact` or `minimised`) and prints `ok` and the
//! output as a JSON string; `--write STYLE DIR N` parses each file and writes
//! every value with the value writer, `haus::to_string` (`compact`) or
//! `haus::to_string_minimised` (`minimised`), and the values as a stream with
//! `haus::to_string_all` (`compact`; `null` for `minimised`, which has no
//! writer of lists), and prints `ok {"values": [<line>, …], "stream": …,
//! "file": …}`, `file` being the list as `--stream` or not says. An
//! encoding error is `err 0 0 <code> <reason>`. With `--format` or `--write`,
//! `--stream` anywhere before DIR says the file is a stream (spec §11):
//! `FormatOptions::stream`, and `WriteOptions::stream` of `to_string_all_with`.

use haus::Value;
use serde_json::{Map, Value as Json, json};
use std::io::{BufWriter, Write};
use std::{env, fs};

/// A JSON object of the given members. Not `json!` around a computed value:
/// `json!` serializes such a value again (`to_value`), which copies the whole
/// subtree at every level, quadratic in the depth (the timing suite found it).
fn object<const N: usize>(members: [(&str, Json); N]) -> Json {
    Json::Object(members.into_iter().map(|(k, v)| (k.to_string(), v)).collect())
}

fn canonical(v: &Value) -> Json {
    match v {
        Value::String(s) => json!(s.as_str()),
        Value::Number(n) => json!({ "num": n.as_str() }),
        Value::Bytes(b) => json!({ "bytes": b.iter().map(|x| format!("{x:02x}")).collect::<String>() }),
        Value::Array(items) => Json::Array(items.iter().map(canonical).collect()),
        Value::Record(fields) => object([(
            "rec",
            Json::Object(fields.iter().map(|(k, v)| (k.clone(), canonical(v))).collect::<Map<_, _>>()),
        )]),
        Value::Variant { tag, args } if args.is_empty() => json!({ "tag": tag.as_str() }),
        Value::Variant { tag, args } => {
            object([("tag", json!(tag.as_str())), ("args", Json::Array(args.iter().map(canonical).collect()))])
        }
    }
}

fn line(result: Result<Vec<Value>, haus::SyntaxError>) -> String {
    match result {
        Ok(values) => format!("ok {}", Json::Array(values.iter().map(canonical).collect())),
        Err(e) => format!("err {} {} {} {}", e.line, e.column, e.code, e.reason.replace(['\n', '\r'], " ")),
    }
}

/// The chunks of case `i`, the same in every runner: chunk k has size
/// SIZES[(i + k) % 7], so cuts fall inside escapes, comments and UTF-8 sequences.
fn chunks(bytes: &[u8], i: usize) -> Vec<&[u8]> {
    const SIZES: [usize; 7] = [1, 2, 3, 5, 8, 13, 64];
    let mut out = Vec::new();
    let (mut at, mut k) = (0, 0);
    while at < bytes.len() {
        let end = (at + SIZES[(i + k) % 7]).min(bytes.len());
        out.push(&bytes[at..end]);
        at = end;
        k += 1;
    }
    out
}

fn streamed(bytes: &[u8], i: usize) -> Result<Vec<Value>, haus::SyntaxError> {
    read_all(haus::stream::Reader::default(), chunks(bytes, i))
}

fn read_all(mut reader: haus::stream::Reader, chunks: Vec<&[u8]>) -> Result<Vec<Value>, haus::SyntaxError> {
    let mut values = Vec::new();
    for chunk in chunks {
        values.extend(reader.push(chunk)?);
    }
    values.extend(reader.finish()?);
    Ok(values)
}

/// With `--canonical`: the canonical form of each value (spec §12), as JSON strings.
fn canonical_line(result: Result<Vec<Value>, haus::SyntaxError>) -> String {
    match result {
        Ok(values) => format!("ok {}", Json::Array(values.iter().map(|v| json!(haus::canonical(v))).collect())),
        Err(e) => line(Err(e)),
    }
}

/// With `--format`: the file in the layout of `options`, as a JSON string.
fn format_line(bytes: &[u8], options: &haus::FormatOptions) -> String {
    let formatted =
        std::str::from_utf8(bytes).map_err(|_| ()).and_then(|text| haus::format(text, options).map_err(|_| ()));
    match formatted {
        Ok(out) => format!("ok {}", json!(out)),
        // The parser's error: run it for its position and code.
        Err(()) => line(haus::parse_bytes(bytes)),
    }
}

/// With `--write`: every value through the value writer, and the values
/// through the stream writer, as JSON strings. The stream writer writes a
/// comma after every value, a single one included: what a writer told that
/// the file is a stream writes (spec §11), so `--stream` changes nothing.
fn write_line(bytes: &[u8], style: haus::Style, as_stream: bool) -> String {
    let values = match haus::parse_bytes(bytes) {
        Ok(values) => values,
        Err(e) => return line(Err(e)),
    };
    let minimised = style == haus::Style::Minimised;
    let written = || -> Result<Json, haus::EncodeError> {
        let lines = values
            .iter()
            .map(|v| if minimised { haus::to_string_minimised(v) } else { haus::to_string(v) })
            .collect::<Result<Vec<_>, _>>()?;
        if minimised {
            return Ok(json!({ "values": lines, "stream": null }));
        }
        let all = |stream| haus::to_string_all_with(&values, haus::WriteOptions { stream, ..Default::default() });
        Ok(json!({ "values": lines, "stream": all(true)?, "file": all(as_stream)? }))
    };
    match written() {
        Ok(out) => format!("ok {out}"),
        Err(e) => format!("err 0 0 {} {}", e.code, e.to_string().replace(['\n', '\r'], " ")),
    }
}

fn style(name: &str) -> haus::Style {
    match name {
        "pretty" => haus::Style::Pretty,
        "compact" => haus::Style::Compact,
        "minimised" => haus::Style::Minimised,
        _ => panic!("unknown style {name}: pretty, compact or minimised"),
    }
}

fn unhex(hex: &str) -> Vec<u8> {
    let digit = |c: u8| if c.is_ascii_digit() { c - b'0' } else { c - b'a' + 10 };
    hex.as_bytes().chunks(2).map(|p| digit(p[0]) * 16 + digit(p[1])).collect()
}

/// An error of haus text: `err LINE:COLUMN CODE REASON`.
fn text_error(e: haus::SyntaxError) -> String {
    format!("err {}:{} {} {}", e.line, e.column, e.code, e.reason)
}

/// An error of JSON or of a value: its path, and its place in the text if it has one.
fn placed_error(e: haus::Error) -> String {
    match e {
        haus::Error::Syntax(e) => format!("err $:{}:{} {} {}", e.line, e.column, e.code, e.reason),
        haus::Error::Decode(e) => format!("err {} {} {e}", e.place(), e.code),
        haus::Error::Encode(e) => format!("err {} {} {e}", e.place(), e.code),
        haus::Error::Io(e) => format!("crash {e}"),
    }
}

fn forms(values: Vec<Value>) -> String {
    values.iter().map(haus::canonical).collect::<Vec<_>>().join(",")
}

/// With `--limits`: case `i`, `DEPTH NUMBERLENGTH EXPONENT TEXTLENGTH KIND HEX`,
/// with these limits. KIND says what is done with the bytes: `parse` (one
/// value), `stream` (in pieces), `json-read` and `json-lines`
/// (self-describing JSON), `json-import`, or `write`: parsed with the default
/// limits, then encoded with the case's. Prints `ok` and the canonical forms,
/// a comma between two, an error, or `skip` for bytes the function doesn't take.
fn limit_line(line: &str, i: usize) -> String {
    let [depth, number, exponent, length, kind, hex] = line.split(' ').collect::<Vec<_>>()[..] else {
        return "crash bad line".into();
    };
    let limits = haus::Limits {
        max_depth: depth.parse().expect("DEPTH"),
        max_number_length: number.parse().expect("NUMBERLENGTH"),
        max_exponent: exponent.parse().expect("EXPONENT"),
        max_text_length: length.parse().expect("TEXTLENGTH"),
    };
    let bytes = unhex(hex);
    // The JSON readers take text: bytes that are none are no input of theirs.
    let text = || std::str::from_utf8(&bytes).map_err(|_| "skip not UTF-8".to_string());
    let out = match kind {
        "parse" => match std::str::from_utf8(&bytes) {
            Ok(text) => haus::parse_one_with(text, &limits).map(|v| haus::canonical(&v)).map_err(text_error),
            // Not UTF-8: only the function that takes bytes can say which error comes first.
            Err(_) => haus::parse_bytes_with(&bytes, &limits).map(forms).map_err(text_error),
        },
        "stream" => {
            let reader = haus::stream::Reader::new(haus::stream::Options { limits, ..Default::default() });
            // The pieces of a long text are of 64 KiB.
            let pieces = if bytes.len() > 1 << 20 { bytes.chunks(1 << 16).collect() } else { chunks(&bytes, i) };
            read_all(reader, pieces).map(forms).map_err(text_error)
        }
        "json-read" => text().and_then(|t| {
            haus::json::from_haus_json_with(t, &limits).map(|v| haus::canonical(&v)).map_err(placed_error)
        }),
        "json-import" => text()
            .and_then(|t| haus::json::import_json_with(t, &limits).map(|v| haus::canonical(&v)).map_err(placed_error)),
        "json-lines" => {
            haus::json::haus_values(&bytes[..], limits).collect::<Result<Vec<_>, _>>().map(forms).map_err(placed_error)
        }
        "write" => haus::parse_bytes(&bytes).map_err(text_error).and_then(|vs| match &vs[..] {
            [v] => haus::Encode::encode_with(v, haus::Encoder::new(&limits))
                .map(|v| haus::canonical(&v))
                .map_err(|e| placed_error(haus::Error::Encode(e))),
            _ => Err("crash not a single value".into()),
        }),
        _ => Err("crash unknown kind".into()),
    };
    out.map_or_else(|e| e, |forms| format!("ok {forms}")).replace(['\n', '\r'], " ")
}

enum Mode {
    Parse,
    Stream,
    Canonical,
    Format(haus::FormatOptions),
    Write(haus::Style),
}

const USAGE: &str = "usage: fuzz_runner [--stream | --canonical | --format STYLE [--indent N] [--width N] [--stream] | --write STYLE [--stream]] DIR N | --limits FILE";

/// With `--stream-stdin` (the timing suite's flat-memory check): one stream
/// from standard input through `haus::stream::values`, each value dropped as
/// it comes; `ok COUNT` or the error line.
fn stream_stdin() -> String {
    let mut count = 0u64;
    for v in haus::stream::values(std::io::stdin().lock()) {
        match v {
            Ok(_) => count += 1,
            Err(haus::Error::Syntax(e)) => return line(Err(e)),
            Err(e) => return format!("err 0 0 {} {e}", e.code().map_or("io".to_string(), |c| c.to_string())),
        }
    }
    format!("ok {count}")
}

fn main() {
    let mut args: Vec<String> = env::args().skip(1).collect();
    if args == ["--stream-stdin"] {
        println!("{}", stream_stdin());
        return;
    }
    if let [flag, file] = &args[..]
        && flag == "--limits"
    {
        let mut out = BufWriter::new(std::io::stdout().lock());
        for (i, line) in fs::read_to_string(file).expect("read FILE").lines().enumerate() {
            writeln!(out, "{}", limit_line(line, i)).unwrap();
        }
        return;
    }
    assert!(args.len() >= 2, "{USAGE}");
    let n: usize = args.pop().expect("N").parse().expect("N");
    let dir = args.pop().expect("DIR");
    // `--stream` alone is the stream reader; with `--format` or `--write`, anywhere before DIR, the file is a stream.
    let as_stream = args.len() > 1 && args.iter().any(|a| a == "--stream");
    args.retain(|a| !(as_stream && a == "--stream"));
    let mode = match args.as_slice() {
        [] => Mode::Parse,
        [flag] if flag == "--stream" => Mode::Stream,
        [flag] if flag == "--canonical" => Mode::Canonical,
        [flag, name] if flag == "--write" => Mode::Write(style(name)),
        [flag, name, rest @ ..] if flag == "--format" => {
            let mut options = haus::FormatOptions { style: style(name), stream: as_stream, ..Default::default() };
            for pair in rest.chunks(2) {
                match pair {
                    [k, v] if k == "--indent" => options.indent = v.parse().expect("--indent N"),
                    [k, v] if k == "--width" => options.width = v.parse().expect("--width N"),
                    _ => panic!("{USAGE}"),
                }
            }
            Mode::Format(options)
        }
        _ => panic!("{USAGE}"),
    };
    let mut out = BufWriter::new(std::io::stdout().lock());
    for i in 0..n {
        let bytes = fs::read(format!("{dir}/{i:05}.haus")).expect("read case");
        let result = match &mode {
            Mode::Stream => line(streamed(&bytes, i)),
            Mode::Canonical => canonical_line(haus::parse_bytes(&bytes)),
            Mode::Parse => line(haus::parse_bytes(&bytes)),
            Mode::Format(options) => format_line(&bytes, options),
            Mode::Write(style) => write_line(&bytes, *style, as_stream),
        };
        writeln!(out, "{result}").unwrap();
    }
}
