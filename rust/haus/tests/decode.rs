//! Decoding with a depth limit (spec §9.8): decoding checks the depth before
//! each container and fails at the limit with `nesting-too-deep` instead of
//! recursing on, also inside an `Any`. A [`Json`] built in code can nest
//! far deeper than any parser allows; it drops without recursion.

use haus::json::{self, Json};
use haus::{Decode, DecodeError, Decoder, ErrorCode, FromJson, Limits, Unknown, Value, de};

/// A native recursive type: an array of itself.
#[derive(Debug)]
struct Nest(Vec<Nest>);

impl Decode for Nest {
    fn decode_with(v: &Value, d: Decoder) -> Result<Nest, DecodeError> {
        de::array(v, d, Nest::decode_with).map(Nest)
    }
}

impl FromJson for Nest {
    fn from_json_with(j: &Json, d: Decoder) -> Result<Nest, DecodeError> {
        json::de::array(j, d, Nest::from_json_with).map(Nest)
    }
}

/// A native recursive type through `Maybe`: `Some(Some(…))`.
#[derive(Debug)]
struct Chain(Option<Box<Chain>>);

impl Decode for Chain {
    fn decode_with(v: &Value, d: Decoder) -> Result<Chain, DecodeError> {
        de::maybe(v, d, |x, d| Chain::decode_with(x, d).map(Box::new)).map(Chain)
    }
}

type Built = Result<Value, haus::ValueError>;

/// `n` levels of `wrap` around an empty array.
fn deep(n: usize, wrap: impl Fn(Value) -> Built) -> Value {
    (0..n).fold(Value::array(vec![]).unwrap(), |v, _| wrap(v).unwrap())
}

fn array(v: Value) -> Built {
    Value::array(vec![v])
}

fn some(v: Value) -> Built {
    Value::variant("Some", vec![v])
}

fn record(v: Value) -> Built {
    Value::record([("a", v)])
}

fn tagged_record(v: Value) -> Built {
    Value::variant("A", vec![record(v)?])
}

/// A decoder whose depth limit is `n`.
fn at_most(n: usize) -> Decoder {
    Decoder::new(&Limits { max_depth: n, ..Limits::default() })
}

#[test]
fn a_value_deeper_than_the_decoders_limit_fails_at_the_limit() {
    // The deepest value there is, decoded with a lower limit: decoding stops at it.
    let v = deep(255, array);
    let deeper = |path: &str| format!("{path}: nesting deeper than 100 levels");
    let low = at_most(100);
    for e in [
        Value::decode_with(&v, low).unwrap_err(),
        Nest::decode_with(&v, low).unwrap_err(),
        <Vec<Value>>::decode_with(&v, low).unwrap_err(),
    ] {
        assert_eq!((e.code, e.to_string()), (ErrorCode::NestingTooDeep, deeper(&"[0]".repeat(100))));
    }
    // Through `Maybe`, as a raw value in a record, and the payload of an unknown tag.
    let chain = deep(255, some);
    assert_eq!(Chain::decode_with(&chain, low).unwrap_err().to_string(), deeper(&"(Some)[0]".repeat(100)));
    let e = Value::decode_with(&chain, low).unwrap_err();
    assert_eq!(e.to_string(), deeper(&"(Some)[0]".repeat(100)));
    let Value::Variant { tag, args } = &chain else { unreachable!() };
    let unknown = de::unknown(tag, args, low).unwrap_err();
    assert_eq!(unknown.to_string(), deeper(&"(Some)[0]".repeat(100)));
    let wrapped = Value::record([("raw", deep(200, array))]).unwrap();
    let e = <std::collections::BTreeMap<String, Value>>::decode_with(&wrapped, low).unwrap_err();
    assert_eq!(e.to_string(), deeper(&format!(".raw{}", "[0]".repeat(99))));
}

#[test]
fn decoding_counts_levels_as_the_parser_does() {
    for wrap in [array, some, record, tagged_record] {
        // 256 levels around `[]`: the array itself is the 257th, refused where it is built.
        let at_limit = deep(255, wrap);
        assert!(haus::parse(&haus::ser::write(&at_limit)).is_ok());
        assert_eq!(Value::decode(&at_limit).unwrap(), at_limit);
        assert_eq!(wrap(at_limit.clone()).unwrap_err().code, ErrorCode::NestingTooDeep);
        let e = Value::decode_with(&at_limit, at_most(255)).unwrap_err();
        assert_eq!(e.code, ErrorCode::NestingTooDeep, "{e}");
    }
    // A configured limit, here 3: `[[[]]]` is fine, `[[[[]]]]` isn't.
    let small = at_most(3);
    assert_eq!(Nest::decode_with(&deep(2, array), small).unwrap().0.len(), 1);
    let none = Value::variant("None", vec![]).unwrap();
    assert!(Chain::decode_with(&some(none).unwrap(), small).unwrap().0.is_some_and(|inner| inner.0.is_none()));
    let e = Nest::decode_with(&deep(3, array), small).unwrap_err();
    assert_eq!(e.to_string(), "[0][0][0]: nesting deeper than 3 levels");
    let e = Value::decode_with(&deep(3, tagged_record), small).unwrap_err();
    assert_eq!(e.to_string(), "(A).a(A).a(A).a: nesting deeper than 3 levels");
    // A tag's arguments are a level: `Some(…)` at the limit isn't, `None` is.
    let at_zero = at_most(0);
    assert!(Option::<u8>::decode_with(&Value::variant("None", vec![]).unwrap(), at_zero).is_ok());
    let e = Option::<u8>::decode_with(&some(Value::from(1)).unwrap(), at_zero).unwrap_err();
    assert_eq!(e.code, ErrorCode::NestingTooDeep);
    let date = Value::variant("Date", vec![Value::string("2026-11-18").unwrap()]).unwrap();
    assert_eq!(haus::time::Date::decode_with(&date, at_zero).unwrap_err().code, ErrorCode::NestingTooDeep);
    let u = Unknown { tag: "X".parse().unwrap(), args: vec![Value::from(1)] };
    assert!(de::unknown(&u.tag, &u.args, at_zero).is_err() && de::unknown("X", &[], at_zero).is_ok());
}

#[test]
fn json_built_a_million_levels_deep_fails_at_the_depth_limit() {
    let j = (0..1_000_000).fold(Json::Array(vec![]), |j, _| Json::Array(vec![j]));
    let e = Nest::from_json_with(&j, Decoder::default()).unwrap_err();
    assert_eq!(e.to_string(), format!("{}: nesting deeper than 256 levels", "[0]".repeat(256)));
    assert!(json::import(&j, &Limits::default()).is_err());
}

/// A value of another kind than a container's may be a secret in the wrong
/// place: the error names its kind, and nothing of its text (spec §15).
#[test]
fn errors_name_the_kind_of_what_was_found_not_its_text() {
    use haus::json;
    use std::collections::BTreeMap;
    type S = haus::Secret<String>;
    fn hidden<T: haus::Decode + haus::FromJson + haus::Encode>(expected: &str) {
        let shown = |e: haus::Error| {
            let haus::Error::Decode(e) = e else { panic!("{e}") };
            format!("{e} {e:?} {}", e.to_json())
        };
        for (text, kind) in [("\"hunter2\"", "a string"), ("4711", "a number"), ("x\"4711\"", "a byte string")] {
            let e = shown(haus::from_str::<T>(text).err().unwrap());
            assert!(!e.contains("hunter2") && !e.contains("4711"), "{e}");
            assert!(e.contains(expected) && e.contains(kind), "{e}");
        }
        let e = shown(json::from_str::<T>("\"hunter2\"").err().unwrap());
        assert!(!e.contains("hunter2"), "{e}");
    }
    hidden::<Vec<S>>("an array");
    hidden::<BTreeMap<String, S>>("a record (Map)");
    hidden::<Result<S, S>>("Ok(…) or Err(…)");
    // Secret in both: a JSON string is one of `Option<S>`.
    for text in ["\"hunter2\"", "[\"hunter2\"]", "Some(\"hunter2\", 1)", "Hunter2(\"hunter2\")"] {
        let e = haus::from_str::<Option<S>>(text).unwrap_err().to_string();
        assert!(!e.to_lowercase().contains("hunter2"), "{e}");
    }
    let e = haus::from_str::<Option<S>>("Some(4711)").unwrap_err();
    assert_eq!(e.code(), Some(haus::ErrorCode::InvalidSecret));
    assert!(!e.to_string().contains("4711"), "{e}");
}

/// The names of a schema that a message shows are escaped and cut, as text of the data is (spec §9, item 2).
#[test]
fn names_of_the_schema_are_shown_as_text_is() {
    use haus::de::{Decoder, Record, args, payload};
    let (long, odd) = ("k".repeat(100_000), "a\u{1B}[2Jb");
    let empty = haus::parse_one("{}").unwrap();
    let record = Record::new(&empty, Decoder::default(), &long).unwrap();
    let missing = |key: &str| record.required(key, |_, _| Ok(())).unwrap_err();
    assert_eq!(missing(odd).reason, "missing field \"a\\u{1B}[2Jb\"");
    let tag = format!("T{long}");
    let errors = [
        missing(&long),
        missing(odd),
        args::<1>(&tag, &[]).unwrap_err(),
        payload(&tag, &[], Decoder::default()).err().unwrap(),
        Record::new(&haus::parse_one("1").unwrap(), Decoder::default(), &long).err().unwrap(),
    ];
    for e in errors {
        for part in [e.to_string(), e.hint().to_owned(), e.expected().unwrap_or_default().to_owned()] {
            assert!(!part.contains('\u{1B}') && part.len() < 300, "{part:.400}");
        }
    }
}
