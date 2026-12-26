//! Encoding native values (spec §9.8, §15): the depth is checked while the
//! value is traversed, so a value nested far deeper than the limit fails
//! with the encoder's error instead of overflowing the stack; a `Secret` is
//! refused unless the encoder reveals secrets, and an error inside a
//! revealed one is reported at the secret, without anything inside it.
//!
//! A [`Value`] drops without recursion; Rust drops a deeply nested native
//! value recursively, so these tests take one apart in a loop
//! ([`Nest::dismantle`]) rather than dropping it.

use haus::json::{self, Json, ToJson};
use haus::{Encode, EncodeError, Encoder, ErrorCode, Limits, Secret, Value, ser};
use std::collections::BTreeMap;
use std::rc::Rc;

/// A native recursive type: an array of itself.
struct Nest(Vec<Nest>);

impl Nest {
    /// `depth` (at least 1) arrays, one inside the other.
    fn new(depth: usize) -> Nest {
        (1..depth).fold(Nest(vec![]), |inner, _| Nest(vec![inner]))
    }

    /// Dropped level by level, without recursion.
    fn dismantle(mut self) {
        while let Some(inner) = self.0.pop() {
            self = inner;
        }
    }
}

impl Encode for Nest {
    fn encode_with(&self, e: Encoder) -> Result<Value, EncodeError> {
        ser::array(&self.0, e, Nest::encode_with)
    }
}

impl ToJson for Nest {
    fn to_json_with(&self, e: Encoder) -> Result<Json, EncodeError> {
        json::ser::array(&self.0, e, Nest::to_json_with)
    }
}

/// A native value whose parts are shared (a DAG): each level holds the
/// level below twice, so `levels` levels are 2^(levels + 1) − 1 values when
/// written out.
struct Dag(Vec<Rc<Dag>>);

impl Dag {
    fn new(levels: usize) -> Dag {
        let below = (1..levels).fold(Rc::new(Dag(vec![])), |d, _| Rc::new(Dag(vec![d.clone(), d])));
        Dag(if levels == 0 { vec![] } else { vec![below.clone(), below] })
    }
}

impl Encode for Dag {
    fn encode_with(&self, e: Encoder) -> Result<Value, EncodeError> {
        ser::array(&self.0, e, |d, e| d.encode_with(e))
    }
}

impl ToJson for Dag {
    fn to_json_with(&self, e: Encoder) -> Result<Json, EncodeError> {
        json::ser::array(&self.0, e, |d, e| d.to_json_with(e))
    }
}

/// `n` levels of `[...]` as the error path.
fn path(n: usize) -> String {
    "[0]".repeat(n)
}

/// An encoder with the default limits, but `limits` changed.
fn with(limits: Limits) -> Encoder {
    Encoder::new(&limits)
}

#[test]
fn native_values_at_the_depth_limit_are_written() {
    let nest = Nest::new(256);
    assert_eq!(haus::to_string(&nest).unwrap(), format!("{}{}", "[".repeat(256), "]".repeat(256)));
    assert_eq!(json::to_string(&nest).unwrap(), format!("{}{}", "[".repeat(256), "]".repeat(256)));
    nest.dismantle();

    let small = Limits { max_depth: 3, ..Limits::default() };
    assert_eq!(haus::to_string_with(&Nest::new(3), with(small)).unwrap(), "[[[]]]");
    assert_eq!(json::to_string_with(&Nest::new(3), with(small)).unwrap(), "[[[]]]");
}

#[test]
fn native_values_beyond_the_depth_limit_fail_at_the_limit() {
    let deeper = format!("{}: nesting deeper than 256 levels", path(256));
    let nest = Nest::new(257);
    assert_eq!(haus::to_string(&nest).unwrap_err().to_string(), deeper);
    assert_eq!(json::to_string(&nest).unwrap_err().to_string(), deeper);
    assert_eq!(nest.encode().unwrap_err().to_string(), deeper);
    nest.dismantle();

    let small = Limits { max_depth: 3, ..Limits::default() };
    let error = haus::to_string_with(&Nest::new(4), with(small)).unwrap_err();
    assert_eq!(error.to_string(), format!("{}: nesting deeper than 3 levels", path(3)));
    let error = json::to_string_with(&Nest::new(4), with(small)).unwrap_err();
    assert_eq!(error.to_string(), format!("{}: nesting deeper than 3 levels", path(3)));

    // `Some` and payloads are levels too, as the writer counts them: an
    // `Any` holding a value 256 levels deep fits at the top, not inside `Some`.
    let options = (0..256).fold(Value::from(1), |v, _| Value::variant("Some", vec![v]).unwrap());
    assert!(haus::to_string(&options).is_ok());
    let one_more = Some(options.clone());
    assert!(haus::to_string(&one_more).unwrap_err().to_string().ends_with("nesting deeper than 256 levels"));
    assert!(json::to_string(&one_more).unwrap_err().to_string().ends_with("nesting deeper than 256 levels"));
}

#[test]
fn very_deep_native_values_fail_without_overflowing_the_stack() {
    // Far deeper than any call stack: the encoder stops at the limit.
    let nest = Nest::new(1_000_000);
    let deeper = format!("{}: nesting deeper than 256 levels", path(256));
    assert_eq!(haus::to_string(&nest).unwrap_err().to_string(), deeper);
    assert_eq!(json::to_string(&nest).unwrap_err().to_string(), deeper);
    let mut out = Vec::new();
    assert!(haus::stream::encode(&mut out, [&nest]).is_err());
    nest.dismantle();
}

/// The deepest value there is, of every kind of container.
fn deepest(bottom: &str) -> Value {
    (0..256).fold(Value::number(bottom).unwrap(), |v, i| match i % 3 {
        0 => Value::array(vec![Value::bytes(vec![1]).unwrap(), v]).unwrap(),
        1 => Value::record([("a", v), ("b", Value::string("x").unwrap())]).unwrap(),
        _ => Value::variant("Some", vec![v]).unwrap(),
    })
}

#[test]
fn the_deepest_values_drop_clone_compare_and_write_without_recursion_trouble() {
    // A thread of its own, with the default stack (2 MiB; tests/limits.rs
    // runs every path in 512 KiB in an optimized build).
    std::thread::Builder::new()
        .spawn(|| {
            let deep = deepest("1");
            let copy = deep.clone();
            assert!(copy == deep);
            assert!(deepest("2") != deep, "a difference at the bottom");
            assert!(haus::equals(&copy, &deep));
            assert!(haus::parse_one(&ser::write(&deep)).is_ok());
            assert!(haus::from_haus_json(&haus::to_haus_json(&deep)).is_ok());
            // Encoding a value 256 levels deep as an `Any` inside anything else is one level too deep.
            let arrays = (0..256).fold(Value::from(1), |v, _| Value::array(vec![v]).unwrap());
            assert_eq!(haus::to_string(&vec![arrays]).unwrap_err().code, ErrorCode::NestingTooDeep);
            drop(copy);
            drop(deep);
        })
        .unwrap()
        .join()
        .expect("no stack overflow");
}

/// A record with a key that names the secret, and a value an encoder with
/// [`small`] limits rejects.
fn leaky(bad: Value) -> Value {
    Value::record([("hunter2", bad)]).unwrap()
}

/// Limits a few values exceed: 60 characters, 5 digits, 3 levels.
fn small() -> Limits {
    Limits { max_text_length: 60, max_number_length: 5, max_depth: 3, ..Limits::default() }
}

#[test]
fn secrets_are_refused_unless_revealed() {
    let refused = "a Secret is not written unless the encoder reveals secrets (Encoder::reveal_secrets)";
    let secret = Secret::new(Value::string("sk-123").unwrap());
    let in_a_record: BTreeMap<String, &Secret<Value>> = [("vault".to_owned(), &secret)].into();
    for e in [haus::to_string(&secret).unwrap_err(), json::to_string(&secret).unwrap_err()] {
        assert_eq!((e.code, e.to_string()), (ErrorCode::CannotEncode, refused.to_owned()));
    }
    for e in [haus::to_string(&in_a_record).unwrap_err(), json::to_string(&in_a_record).unwrap_err()] {
        assert_eq!((e.code, e.to_string()), (ErrorCode::CannotEncode, format!(".vault: {refused}")));
        assert!(!e.to_string().contains("sk-123"));
    }
    // Revealed, in full.
    let revealing = Encoder::default().reveal_secrets();
    assert_eq!(haus::to_string_with(&in_a_record, revealing).unwrap(), r#"{ vault: "sk-123" }"#);
    assert_eq!(json::to_string_with(&in_a_record, revealing).unwrap(), r#"{"vault":"sk-123"}"#);
}

/// A secret holding `bad`, which an encoder with [`small`] limits rejects:
/// the error says only that the secret isn't valid, at it.
fn hidden_inside<T: Encode + ToJson>(bad: T) {
    let hidden = "not a valid Secret (the value is hidden)";
    let revealing = Encoder::new(&small()).reveal_secrets();
    let secret = Secret::new(bad);
    let in_a_record: BTreeMap<String, &Secret<T>> = [("safe".to_owned(), &secret)].into();
    for e in
        [haus::to_string_with(&secret, revealing).unwrap_err(), json::to_string_with(&secret, revealing).unwrap_err()]
    {
        assert_eq!((e.code, e.to_string()), (ErrorCode::InvalidSecret, hidden.to_owned()));
    }
    for e in [
        haus::to_string_with(&in_a_record, revealing).unwrap_err(),
        json::to_string_with(&in_a_record, revealing).unwrap_err(),
    ] {
        assert_eq!(e.to_string(), format!(".safe: {hidden}"));
    }
}

#[test]
fn errors_inside_a_secret_name_only_the_secret() {
    let hidden = "not a valid Secret (the value is hidden)";
    let revealing = Encoder::new(&small()).reveal_secrets();
    hidden_inside(haus::Int::from(123456i64));
    hidden_inside("abcde".repeat(12));
    // A raw value keeps the lengths it was built with; its depth counts where it is put.
    hidden_inside(leaky(Value::array(vec![Value::array(vec![Value::array(vec![]).unwrap()]).unwrap()]).unwrap()));

    // Native values inside a secret, too: a map key in the path would reveal it.
    let keys: Secret<BTreeMap<String, u32>> = Secret::new([("hunter2".to_owned(), 123_456)].into());
    let e = haus::to_string_with(&keys, revealing).unwrap_err();
    assert_eq!(e.to_string(), hidden);
    assert!(e.path.is_empty());
    // Outside a secret, the error says where.
    let e = haus::to_string_with(keys.expose(), revealing).unwrap_err();
    assert_eq!(e.to_string(), ".hunter2: number literal longer than 5 characters");
}

/// An encoder with a text limit of `max` characters.
fn within(max: usize) -> Encoder {
    Encoder::new(&Limits { max_text_length: max, ..Limits::default() })
}

#[test]
fn shared_parts_expand_only_within_the_text_limit() {
    // 2^41 − 1 arrays written out, from 41 in memory: the encoders stop at
    // the text limit (spec §7.2, §9.8), at `$`.
    let dag = Dag::new(40);
    let reason = "a value written with more than 100000 characters";
    for e in [dag.encode_with(within(100_000)).unwrap_err(), dag.to_json_with(within(100_000)).unwrap_err()] {
        assert_eq!((e.code, e.reason.as_str(), e.place()), (ErrorCode::TextTooLong, reason, "$".to_owned()));
    }

    // Exactly as many as the canonical form has, and two.
    let length = |levels: usize| Dag::new(levels).encode().unwrap().length() as usize;
    let three = length(3);
    assert_eq!(three, haus::canonical(&haus::parse_one(&dag_text(3)).unwrap()).len() + 2);
    for _ in 0..3 {
        // Each encoding has its own count.
        assert!(Dag::new(3).encode_with(within(three)).is_ok() && Dag::new(3).to_json_with(within(three)).is_ok());
    }
    assert_eq!(Dag::new(3).encode_with(within(three - 1)).unwrap_err().code, ErrorCode::TextTooLong);
    assert_eq!(Dag::new(3).to_json_with(within(three - 1)).unwrap_err().code, ErrorCode::TextTooLong);
    // The encoders apply the limit set for them, each top-level value on its own.
    let e = within(three);
    for _ in 0..3 {
        assert!(haus::to_string_with(&Dag::new(3), e).is_ok());
    }
    let error = haus::to_string_with(&Dag::new(4), e).unwrap_err();
    assert_eq!((error.code, error.place()), (ErrorCode::TextTooLong, "$".to_owned()));
    assert_eq!(json::to_string_with(&Dag::new(4), e).unwrap_err().code, ErrorCode::TextTooLong);
}

/// The compact text of [`Dag::new`]`(levels)`.
fn dag_text(levels: usize) -> String {
    haus::to_string(&Dag::new(levels)).unwrap()
}

/// A value of a type with a rule is encoded to check the rule, then written
/// as JSON: only what is written counts, once.
#[test]
fn a_value_checked_by_its_rule_counts_once() {
    struct Short;
    impl haus::Ruled for Short {
        const ID: &'static str = "./test#Short";
        fn check(value: &Value, _: &mut u64) -> Result<(), String> {
            (value.length() <= 9).then_some(()).ok_or_else(|| "too long".to_owned())
        }
    }
    struct Shorts(Vec<Vec<u8>>);
    impl ToJson for Shorts {
        fn to_json_with(&self, e: Encoder) -> Result<Json, EncodeError> {
            json::ser::array(&self.0, e, json::ser::ruled::<Short, _>)
        }
    }
    /// The same, its rules checked before any of it is written.
    struct Checked(Vec<u8>);
    impl ToJson for Checked {
        fn to_json_with(&self, e: Encoder) -> Result<Json, EncodeError> {
            self.0.to_json_with(json::ser::rules_checked(&self.0, e)?)
        }
    }
    // The length of the haus value, here as long as its JSON, and two.
    let (value, text) = (Shorts(vec![vec![1, 2, 3]; 3]), "[[1,2,3],[1,2,3],[1,2,3]]");
    assert_eq!(json::to_string_with(&value, within(text.len() + 2)).unwrap(), text);
    assert_eq!(json::to_string_with(&value, within(text.len() + 1)).unwrap_err().code, ErrorCode::TextTooLong);
    assert!(json::to_string_with(&Checked(vec![1, 2, 3]), within(9)).is_ok());
    assert_eq!(json::to_string_with(&Checked(vec![1, 2, 3]), within(8)).unwrap_err().code, ErrorCode::TextTooLong);
}

/// A codec whose code encodes values of its own doesn't start the count of
/// the encoding around it again: a value whose parts are shared still ends
/// at the text limit (spec §7.2, §9.8).
#[test]
fn an_encoding_inside_a_codec_leaves_the_count_around_it() {
    struct Text;
    impl haus::Codec for Text {
        const ID: &'static str = "./test#Text";
        type Base = String;
        type Target = u8;
        type Error = String;
        fn decode(base: String) -> Result<u8, String> {
            haus::from_str(&base).map_err(|e| e.to_string())
        }
        fn encode(value: &u8) -> String {
            // By each way to encode: with a text written, and without.
            assert_eq!(haus::canonical(&value.encode().unwrap()), json::to_string(value).unwrap());
            haus::to_string(value).unwrap()
        }
    }
    /// Encodes by hand, with an encoding of its own inside.
    struct ByHand(u8);
    impl Encode for ByHand {
        fn encode_with(&self, e: Encoder) -> Result<Value, EncodeError> {
            e.string(&haus::to_string(&self.0)?)
        }
    }
    // An array of nine strings of one character: 9 · 3, the commas and the brackets, and two.
    let coded: Vec<haus::Coded<Text>> = (0..9).map(haus::Coded).collect();
    let by_hand: Vec<ByHand> = (0..9).map(ByHand).collect();
    let results = |max: usize| {
        [
            haus::to_string_with(&coded, within(max)),
            json::to_string_with(&coded, within(max)),
            haus::to_string_with(&by_hand, within(max)),
        ]
    };
    assert!(results(39).iter().all(Result::is_ok), "{:?}", results(39));
    for result in results(38) {
        assert_eq!(result.unwrap_err().code, ErrorCode::TextTooLong);
    }
}
