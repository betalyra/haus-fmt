//! The stream suite, test-suite/stream/limits.cases.haus (test-suite/README.md,
//! "Stream suite"): every case read whole, one character at a time, and split
//! in two at every position, with its value limit and strict mode (spec §6, §7);
//! a case with `whole` is parsed whole too (as `parse`, default limits). And
//! test-suite/stream/document.cases.haus: single documents (spec §6), read as
//! `from_str::<Value>`. Typed streams (typed.cases.haus) need a schema: they
//! are in haus-schema/tests/stream_suite.rs.
//! And the limits suite, test-suite/limits/cases.haus (spec §7).
//! `HAUS_STREAM_SUITE` names another directory holding the suite's files.

use haus::stream::{Options, Reader};
use haus::{Encode, Encoder, Limits, MAX_SUPPORTED_DEPTH, Value, canonical, equals};
use std::path::PathBuf;

/// The values read, or the code of the error.
type Outcome = Result<Vec<Value>, String>;

struct Case {
    /// UTF-8, but where the case gives a byte string.
    text: Vec<u8>,
    max_value_length: usize,
    strict: bool,
    result: Outcome,
    /// The values given before the error, where the case says them.
    before: Option<Vec<Value>>,
    /// What parsing the text whole gives, where the case says it.
    whole: Option<Outcome>,
}

/// `Ok([values])` or `Err("code")`.
fn outcome(v: &Value) -> Option<Outcome> {
    match v {
        Value::Variant { tag, args } => match (tag.as_str(), args.as_slice()) {
            ("Ok", [Value::Array(values)]) => Some(Ok(values.to_vec())),
            ("Err", [Value::String(code)]) => Some(Err(code.to_string())),
            _ => None,
        },
        _ => None,
    }
}

/// The text of a case: a string, or a byte string for one that isn't UTF-8.
fn text(v: &Value) -> Vec<u8> {
    match v.get("text") {
        Some(Value::String(text)) => text.as_bytes().to_vec(),
        Some(Value::Bytes(text)) => text.to_vec(),
        _ => panic!("not a case: {}", canonical(v)),
    }
}

fn case(v: &Value) -> Case {
    let fail = || panic!("not a case: {}", canonical(v));
    let Some(Value::Number(max)) = v.get("maxValueLength") else { fail() };
    let Some(mut result) = v.get("result").and_then(outcome) else { fail() };
    // `line` and `column`, both or neither: where the error is, for every split.
    match (v.get("line"), v.get("column"), &mut result) {
        (Some(Value::Number(line)), Some(Value::Number(column)), Err(code)) => {
            *code = format!("{code} at {line}:{column}")
        }
        (None, None, _) => {}
        _ => fail(),
    }
    let whole = v.get("whole").map(|w| outcome(w).unwrap_or_else(|| fail()));
    let strict = matches!(v.get("strict"), Some(Value::Variant { tag, .. }) if tag == "True");
    let before = v.get("before").map(|b| b.as_array().unwrap_or_else(|| fail()).to_vec());
    Case { text: text(v), max_value_length: max.parse().unwrap(), strict, result, before, whole }
}

/// The error's code, with its place if the case gives one.
fn error_of(c: &Case, e: haus::SyntaxError) -> String {
    error_like(&c.result, &e)
}

fn error_like(want: &Outcome, e: &haus::SyntaxError) -> String {
    match want {
        Err(want) if want.contains(" at ") => format!("{} at {}:{}", e.code, e.line, e.column),
        _ => e.code.to_string(),
    }
}

/// The values of the suite's file `name`.
fn suite_file(name: &str) -> Vec<Value> {
    let dir = std::env::var_os("HAUS_STREAM_SUITE")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../test-suite/stream"));
    let text = std::fs::read_to_string(dir.join(name)).unwrap();
    haus::parse(&text).unwrap()
}

fn cases() -> Vec<Case> {
    suite_file("limits.cases.haus").iter().map(case).collect()
}

/// The values read, and the error after them, if there is one.
fn read(c: &Case, chunks: &[&[u8]]) -> (Vec<Value>, Option<String>) {
    let limits = haus::Limits { max_text_length: c.max_value_length, ..haus::Limits::default() };
    let options = Options { limits, require_terminator: c.strict };
    let mut reader = Reader::new(options);
    let mut values = Vec::new();
    for chunk in chunks {
        match reader.push(chunk) {
            Ok(more) => values.extend(more),
            Err(e) => return (values, Some(error_of(c, e))),
        }
    }
    match reader.finish() {
        Ok(more) => (values.into_iter().chain(more).collect(), None),
        Err(e) => (values, Some(error_of(c, e))),
    }
}

/// Whole, one character at a time, and in two pieces split at every byte.
fn splits(text: &[u8]) -> Vec<(String, Vec<&[u8]>)> {
    let characters = match std::str::from_utf8(text) {
        Ok(text) => text.split_inclusive(|_| true).map(str::as_bytes).collect(),
        Err(_) => text.chunks(1).collect(),
    };
    let halves = (0..=text.len()).map(|i| (format!("split at byte {i}"), vec![&text[..i], &text[i..]]));
    [("whole".to_owned(), vec![text]), ("by character".to_owned(), characters)].into_iter().chain(halves).collect()
}

fn all_same(a: &[Value], b: &[Value]) -> bool {
    a.len() == b.len() && a.iter().zip(b).all(|(x, y)| equals(x, y))
}

fn same(got: &Outcome, want: &Outcome) -> bool {
    match (got, want) {
        (Ok(a), Ok(b)) => all_same(a, b),
        (Err(a), Err(b)) => a == b,
        _ => false,
    }
}

#[test]
fn stream_suite() {
    let cases = cases();
    // A lower bound, so that a new shared case needs no change here.
    assert!(cases.len() >= 32, "only {} cases", cases.len());
    assert!(cases.iter().any(|c| matches!(&c.result, Err(e) if e.contains(" at "))), "no cases with a place");
    let mut failures = Vec::new();
    for c in &cases {
        for (how, chunks) in splits(&c.text) {
            let (values, error) = read(c, &chunks);
            let pass = match (&c.result, &error) {
                (Ok(want), None) => all_same(&values, want),
                (Err(want), Some(error)) => {
                    want == error && c.before.as_ref().is_none_or(|before| all_same(&values, before))
                }
                _ => false,
            };
            if !pass {
                let shown: Vec<String> = values.iter().map(canonical).collect();
                let text = c.text.escape_ascii();
                failures.push(format!(
                    "\"{text}\" max {} strict {}, {how}: {shown:?}, {error:?}",
                    c.max_value_length, c.strict
                ));
            }
        }
    }
    assert!(failures.is_empty(), "{} failures:\n{}", failures.len(), failures.join("\n"));
}

/// The cases with `whole`: parsing the whole text (default limits, so no
/// value limit: it applies to stream readers only) gives these values.
#[test]
fn parsed_whole() {
    let cases: Vec<(Case, Outcome)> = cases().into_iter().filter_map(|c| c.whole.clone().map(|w| (c, w))).collect();
    assert!(!cases.is_empty(), "no cases with `whole`");
    let failures: Vec<String> = cases
        .iter()
        .filter_map(|(c, want)| {
            let got: Outcome = haus::parse_bytes(&c.text).map_err(|e| e.code.to_string());
            (!same(&got, want)).then(|| {
                let shown = got.map(|vs| vs.iter().map(canonical).collect::<Vec<_>>());
                format!("\"{}\" parsed whole: {shown:?}", c.text.escape_ascii())
            })
        })
        .collect();
    assert!(failures.is_empty(), "{} failures:\n{}", failures.len(), failures.join("\n"));
}

/// test-suite/stream/document.cases.haus: a single document (spec §6), read
/// as one value, gives `Ok(value)` or fails with `Err("code")`.
#[test]
fn single_documents() {
    let cases = suite_file("document.cases.haus");
    assert!(!cases.is_empty(), "no cases in document.cases.haus");
    let failures: Vec<String> = cases
        .iter()
        .filter_map(|c| {
            let Some(Value::Variant { tag, args }) = c.get("result") else { panic!("not a case: {}", canonical(c)) };
            let source = text(c);
            let want: Result<Value, String> = match (tag.as_str(), args.as_slice()) {
                ("Ok", [value]) => Ok(value.clone()),
                ("Err", [Value::String(code)]) => Err(code.to_string()),
                _ => panic!("not a case: {}", canonical(c)),
            };
            let got = match std::str::from_utf8(&source) {
                Ok(text) => haus::from_str::<Value>(text),
                Err(_) => haus::parse_bytes(&source).map(|_| Value::from(false)).map_err(haus::Error::from),
            };
            let pass = match (&got, &want) {
                (Ok(a), Ok(b)) => equals(a, b),
                (Err(e), Err(code)) => e.code().map(|c| c.as_str()) == Some(code.as_str()),
                _ => false,
            };
            (!pass).then(|| {
                let shown = got.as_ref().map(canonical).map_err(|e| format!("{:?} ({e})", e.code()));
                format!("\"{}\": {shown:?}, expected {:?}", source.escape_ascii(), want.as_ref().map(canonical))
            })
        })
        .collect();
    assert!(failures.is_empty(), "{} of {} cases failed:\n{}", failures.len(), cases.len(), failures.join("\n"));
}

/// A case of test-suite/limits/cases.haus, whose head says how one is written.
struct LimitCase {
    action: String,
    limits: Limits,
    text: String,
    want: Outcome,
}

/// A case, or why it isn't one: a case is never left out silently.
fn limit_case(v: &Value) -> Result<LimitCase, String> {
    let Value::Record(fields) = v else { return Err("not a record".into()) };
    let (mut limits, mut action, mut text, mut want) = (Limits::default(), None, None, None);
    let (mut line, mut column) = (None, None);
    for (key, value) in fields.iter() {
        match (key.as_str(), value) {
            ("do", Value::Variant { tag, args }) if args.is_empty() => action = Some(tag.to_string()),
            ("text", Value::String(s)) => text = Some(s.to_string()),
            ("result", v) => want = outcome(v),
            ("maxDepth", Value::Variant { tag, .. }) if tag == "Unsupported" => {
                limits.max_depth = MAX_SUPPORTED_DEPTH + 1
            }
            ("maxDepth", Value::Number(n)) => limits.max_depth = n.parse().unwrap(),
            ("maxNumberLength", Value::Number(n)) => limits.max_number_length = n.parse().unwrap(),
            ("maxExponent", Value::Number(n)) => limits.max_exponent = n.parse().unwrap(),
            ("maxTextLength", Value::Number(n)) => limits.max_text_length = n.parse().unwrap(),
            ("line", Value::Number(n)) => line = Some(n),
            ("column", Value::Number(n)) => column = Some(n),
            _ => return Err(format!("unknown field {key}")),
        }
    }
    let want = match (want.ok_or("no result")?, line, column) {
        (Err(code), Some(line), Some(column)) => Err(format!("{code} at {line}:{column}")),
        (want, None, None) => want,
        _ => return Err("line and column are of an error, both or neither".into()),
    };
    Ok(LimitCase { action: action.ok_or("no do")?, limits, text: text.ok_or("no text")?, want })
}

/// What the case's `do` gives, for each way of cutting the text into pieces
/// (one, but for `Stream`).
fn limited(LimitCase { action, limits, text, want }: &LimitCase) -> Vec<(String, Outcome)> {
    let failed = |e: haus::Error| match &e {
        haus::Error::Syntax(e) => error_like(want, e),
        _ => e.code().map_or_else(|| e.to_string(), |c| c.to_string()),
    };
    let once = |got: Result<Value, haus::Error>| vec![("whole".to_owned(), got.map(|v| vec![v]).map_err(failed))];
    match action.as_str() {
        "Parse" => once(haus::parse_one_with(text, limits).map_err(haus::Error::from)),
        "Stream" => splits(text.as_bytes())
            .into_iter()
            .map(|(how, chunks)| {
                let mut reader = Reader::new(Options { limits: *limits, ..Options::default() });
                let read = chunks
                    .into_iter()
                    .map(|chunk| reader.push(chunk))
                    .collect::<Result<Vec<_>, _>>()
                    .and_then(|values| Ok(values.into_iter().flatten().chain(reader.finish()?).collect()));
                (how, read.map_err(|e| error_like(want, &e)))
            })
            .collect(),
        "ReadJson" => once(haus::json::from_haus_json_with(text, limits)),
        "ImportJson" => once(haus::json::import_json_with(text, limits)),
        "ReadJsonLines" => {
            let read = haus::json::haus_values(text.as_bytes(), *limits).collect::<Result<_, _>>();
            vec![("whole".to_owned(), read.map_err(failed))]
        }
        "Write" => {
            let value = haus::from_str::<Value>(text).unwrap();
            once(value.encode_with(Encoder::new(limits)).map_err(haus::Error::Encode))
        }
        other => panic!("unknown do: {other}"),
    }
}

/// test-suite/limits/cases.haus: each case with limits of its own (spec §7).
#[test]
fn limits_suite() {
    let path = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../test-suite/limits/cases.haus");
    let cases = haus::parse(&std::fs::read_to_string(path).unwrap()).unwrap();
    assert!(!cases.is_empty(), "no cases in limits/cases.haus");
    let mut failures = Vec::new();
    for v in &cases {
        let c = limit_case(v).unwrap_or_else(|why| panic!("not a case, {why}: {}", canonical(v)));
        for (how, got) in limited(&c) {
            if !same(&got, &c.want) {
                let shown = got.map(|vs| vs.iter().map(canonical).collect::<Vec<_>>());
                failures.push(format!("{}, {how}: {shown:?}", canonical(v)));
            }
        }
    }
    println!("{} limits cases", cases.len());
    assert!(failures.is_empty(), "{} failures:\n{}", failures.len(), failures.join("\n"));
}

#[test]
fn limits_suite_refuses_an_unknown_field() {
    let case = haus::from_str::<Value>(r#"{ do: Parse, maxDeep: 1, text: "1", result: Ok([1]) }"#).unwrap();
    assert_eq!(limit_case(&case).err().as_deref(), Some("unknown field maxDeep"));
}

#[test]
#[should_panic(expected = "unknown do: Other")]
fn limits_suite_refuses_an_unknown_do() {
    let case = haus::from_str::<Value>(r#"{ do: Other, text: "1", result: Ok([1]) }"#).unwrap();
    limited(&limit_case(&case).unwrap());
}
