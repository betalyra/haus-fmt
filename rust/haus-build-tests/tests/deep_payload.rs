//! Reading, writing and comparing take time linear in the text however deep
//! it is nested (spec §7, §9.8): the same payload takes about as long inside
//! 200 levels as inside one or three. An operation that copies the rest of
//! the value, or of the text, at each level takes many times as long, and
//! only here: a document of ordinary depth hides it, and nesting without a
//! payload (haus/tests/linear.rs) has nothing to copy.

#[allow(dead_code)]
mod nested {
    haus::include_schema!("nested");
}

use haus::{Decode, Encode, FormatOptions, FromJson, Style, ToJson, Value, json, stream};
use haus_schema::Schema;
use nested::{Nested, Raw};
use std::time::{Duration, Instant};

/// How many times longer the deep value may take. The levels themselves cost
/// a little; copying the payload in each gives 15 and more.
const RATIO: f64 = 8.0;
/// How many times the two are timed; the best of each counts.
const TRIES: usize = 8;
/// The least time that counts for the shallow value: an operation that shares
/// its parts takes a few microseconds.
const FLOOR: Duration = Duration::from_micros(100);

/// A payload inside levels of records, arrays and variants.
struct Nesting {
    name: String,
    open: &'static str,
    close: &'static str,
    /// How often `open` is repeated.
    shallow: usize,
    deep: usize,
    payload: String,
    pretty: bool,
}

impl Nesting {
    fn text(&self, levels: usize) -> String {
        format!("{}{}{}", self.open.repeat(levels), self.payload, self.close.repeat(levels))
    }

    /// The text with a comment at every level and in the payload.
    fn commented(&self, levels: usize) -> String {
        let open = format!("{} // level\n", self.open.trim_end());
        let payload = self.payload.replacen('[', "[ // first\n", 1);
        format!("{}{payload}{}", open.repeat(levels), self.close.repeat(levels))
    }

    /// `run` on `make(deep)` takes at most [`RATIO`] times what it takes on
    /// `make(shallow)`. What a run returns is dropped outside the timed region.
    fn check<T, R>(&self, what: &str, make: impl Fn(usize) -> T, run: impl Fn(&T) -> R) {
        let (shallow, deep) = (make(self.shallow), make(self.deep));
        let time = |input: &T| {
            let start = Instant::now();
            let result = run(input);
            let took = start.elapsed();
            drop(result);
            took
        };
        let (mut few, mut many) = (Duration::MAX, Duration::MAX);
        let mut ratio = f64::INFINITY;
        for attempt in 0..TRIES {
            (few, many) = (few.min(time(&shallow)), many.min(time(&deep)));
            ratio = many.as_secs_f64() / few.max(FLOOR).as_secs_f64();
            if attempt > 0 && ratio < RATIO {
                break;
            }
        }
        println!("{ratio:.2} {}, {what} ({few:?}, {many:?})", self.name);
        assert!(ratio < RATIO, "{}, {what}: {ratio:.1} times as long at 200 levels ({few:?}, {many:?})", self.name);
    }
}

fn ones() -> String {
    format!("[{}1]", "1,".repeat(20_000))
}

/// Long lines, so that the indentation of 200 levels is little beside them.
/// Copying their text costs more than reading it, as for ones copying the
/// items does.
fn lines() -> String {
    format!("[{}\"\"]", format!("\"{}\",", "x".repeat(10_000)).repeat(20))
}

fn value(text: &str) -> Value {
    haus::parse_one(text).unwrap()
}

/// Every operation that takes a text or a value, with the type `T` of the
/// schema, which it calls `name`.
fn every_operation<T: Decode + Encode + ToJson + FromJson>(n: &Nesting, name: &str) {
    let text = |levels| n.text(levels);
    let parsed = |levels| value(&n.text(levels));
    let typed = |levels| haus::from_str::<T>(&n.text(levels)).unwrap();

    n.check("parse", text, |t| haus::parse(t).unwrap());
    let in_a_stream = |levels| n.text(levels) + ",";
    n.check("stream", in_a_stream, |t| {
        let mut reader = stream::Reader::default();
        t.as_bytes().chunks(64).map(|chunk| reader.push(chunk).unwrap()).filter(|values| !values.is_empty()).count()
    });
    for style in [Style::Minimised, Style::Compact, Style::Pretty] {
        // The indentation of 200 levels before each one would be most of the text.
        if n.pretty || !matches!(style, Style::Pretty) {
            let options = FormatOptions { style, ..FormatOptions::default() };
            let format = |t: &String| haus::format(t, &options).unwrap();
            n.check(&format!("format {style:?}"), |levels| n.commented(levels), format);
        }
    }
    n.check("write", parsed, |v| haus::to_string(v).unwrap());
    n.check("write minimised", parsed, |v| haus::to_string_minimised(v).unwrap());
    n.check("canonical", parsed, haus::canonical);
    // What `haus::hash` does (a feature this crate is built without), with another sink.
    n.check("canonical to a sink", parsed, |v| haus::canonical_to(v, std::io::sink()).unwrap());
    // Two values of the same content: one compared with itself may be equal at once.
    let pair = |levels| (parsed(levels), parsed(levels));
    n.check("equals", pair, |(a, b)| assert!(haus::equals(a, b)));
    n.check("compare", pair, |(a, b)| assert!(haus::compare(a, b).is_eq()));
    n.check("write self-describing JSON", parsed, haus::to_haus_json);
    let describing = |levels| haus::to_haus_json(&parsed(levels));
    n.check("read self-describing JSON", describing, |t| haus::from_haus_json(t).unwrap());

    n.check("typed parse", text, |t| haus::from_str::<T>(t).unwrap());
    n.check("decode", parsed, |v| T::decode(v).unwrap());
    n.check("encode", typed, |x| x.encode().unwrap());
    n.check("typed write", typed, |x| haus::to_string(x).unwrap());
    n.check("typed write minimised", typed, |x| haus::to_string_minimised(x).unwrap());
    n.check("write JSON", typed, |x| json::to_string(x).unwrap());
    n.check("read JSON", |levels| json::to_string(&typed(levels)).unwrap(), |t| json::from_str::<T>(t).unwrap());

    let schema = Schema::parse(include_str!("../nested.schema.haus")).unwrap();
    n.check("check with the schema", text, |t| assert!(schema.check_text(name, t).is_empty()));
    n.check("decode with the schema", parsed, |v| schema.decode(name, v).unwrap());
    let decoded = |levels| schema.decode(name, &parsed(levels)).unwrap();
    n.check("encode with the schema", decoded, |d| schema.encode(name, d).unwrap());
}

#[test]
fn depth_costs_nothing_per_byte() {
    for (what, payload) in [("Ones", ones()), ("Lines", lines())] {
        let pretty = what == "Lines";
        let nesting = |kind: &str, open, close, deep, payload: &str| Nesting {
            name: format!("{what} in {kind}"),
            open,
            close,
            shallow: 1,
            deep,
            payload: payload.to_owned(),
            pretty,
        };
        let arrays = nesting("arrays", "[", "]", 199, &payload);
        let records = nesting("records", "{\"a\": ", "}", 199, &payload);
        every_operation::<Raw>(&arrays, "Raw");
        for n in [arrays, records] {
            n.check("import JSON", |levels| n.text(levels), |t| haus::import_json(t).unwrap());
        }
        every_operation::<Nested>(
            &nesting("all kinds", "L([R { a: ", " }])", 66, &format!("{what}({payload})")),
            "Nested",
        );
    }
}
