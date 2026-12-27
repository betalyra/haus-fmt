//! Secrets decoded with a schema (spec §15, "Secrets"): the generic decoder's
//! result hides them, and only an explicit call reveals them.

use haus::{Value, canonical};
use haus_schema::{Decoded, EncodeOptions, Schema};

const SCHEMA: &str = r#"
type Root = {
  user: String,
  key: Secret String,
  keys: Array (Secret String),
  vault: Map (Secret Int),
  backup: Maybe (Secret Bytes),
  login: Login,
  pair: Pair,
  plain: { n: Int },
}
type Login = < Password { hash: Secret String } | Token (Secret String) | Anonymous >
type Pair = closed < Pair String (Secret { pin: Int }) >
"#;

const DATA: &str = r#"{ user: "ada", key: "sk-123", keys: ["k-one", "k-two"], vault: { a: 4711, b: 4712 },
  backup: Some(x"c0ffee"), login: Password { hash: "h-secret" }, pair: Pair("visible", { pin: 9876 }), plain: { n: 1 } }"#;

/// Every secret of DATA, as its text shows it.
const SECRETS: [&str; 9] = ["sk-123", "k-one", "k-two", "4711", "4712", "c0ffee", "h-secret", "9876", "pin"];

fn decode(data: &str) -> (Schema, Decoded) {
    let schema = Schema::parse(SCHEMA).unwrap_or_else(|e| panic!("{e}"));
    let decoded = schema.decode("Root", &haus::parse_one(data).unwrap()).unwrap_or_else(|e| panic!("{e}"));
    (schema, decoded)
}

#[test]
fn a_secret_never_shows() {
    let (_, decoded) = decode(DATA);
    let (debug, display, pretty) = (format!("{decoded:?}"), decoded.to_string(), format!("{decoded:#?}"));
    for secret in SECRETS {
        for shown in [&debug, &display, &pretty] {
            assert!(!shown.contains(secret), "{secret} in {shown}");
        }
    }
    assert!(display.contains(r#"user:"ada""#) && display.contains(r#""visible""#), "{display}");
    assert_eq!(display.matches("<redacted>").count(), 8, "{display}");
    assert!(decoded.has_secret() && decoded.as_value().is_none());
    // The parts without a secret are plain values.
    let Decoded::Record(fields) = &decoded else { panic!("{decoded:?}") };
    let plain = fields.iter().find(|(k, _)| k == "plain").map(|(_, x)| x.as_value());
    assert_eq!(plain, Some(Some(&haus::parse_one("{ n: 1 }").unwrap())));
}

#[test]
fn revealing_and_encoding_give_the_secrets_in_full() {
    let (schema, decoded) = decode(DATA);
    let expected = canonical(&haus::parse_one(DATA).unwrap());
    assert_eq!(canonical(&decoded.clone().reveal()), expected);
    // Decode, then encode with the schema: refused, unless secrets are revealed;
    // then the same value, secrets and all.
    let refused = schema.encode("Root", &decoded).unwrap_err();
    assert_eq!(refused.code, haus::ErrorCode::CannotEncode);
    assert!(!refused.to_string().contains("secret-"), "{refused}");
    let reveal = haus_schema::EncodeOptions { reveal_secrets: true, ..Default::default() };
    let encoded = schema.encode_with("Root", &decoded, &reveal).unwrap();
    assert_eq!(canonical(&encoded), expected);
    assert_eq!(schema.decode("Root", &encoded).unwrap(), decoded);
    // The other cases of the variant.
    let token = DATA.replace(r#"Password { hash: "h-secret" }"#, r#"Token("t-secret")"#);
    let (_, decoded) = decode(&token);
    assert!(!format!("{decoded:?}{decoded}").contains("t-secret"));
    let encoded = schema.encode_with("Root", &decoded, &reveal).unwrap();
    assert_eq!(canonical(&encoded), canonical(&haus::parse_one(&token).unwrap()));
}

/// A plain value where the type has a `Secret` is a secret too: it is refused
/// at the outermost `Secret`, and no part of the error shows it.
#[test]
fn a_plain_value_at_a_secret_is_refused() {
    let schema = Schema::parse(
        r#"type Field = { n: Int, k: Secret String }
type List = Array (Secret String)
type Keys = Map (Secret String)
type Perhaps = Maybe (Secret String)
type Args = < Pair Int (Secret String) | Login { k: Secret String } >
type Box a = { value: a }
type Generic = Box (Secret String)
type Tree = { k?: Secret String, kids: Array Tree }
type Name = Secret String
type Named = { k: Name }
type Twice = Secret Name
type Whole = Secret { hunter2: Secret String }
type Open = { inner: Whole }
type Items = Stream Name
type Failing = { n: Int, k: Secret Int }"#,
    )
    .unwrap_or_else(|e| panic!("{e}"));
    let cases = [
        ("Field", r#"{ n: 1, k: "hunter2" }"#, "$.k"),
        ("List", r#"["hunter2"]"#, "$[0]"),
        ("Keys", r#"{ a: "hunter2" }"#, "$.a"),
        ("Perhaps", r#"Some("hunter2")"#, "$[0]"),
        ("Args", r#"Pair(1, "hunter2")"#, "$[1]"),
        ("Args", r#"Login { k: "hunter2" }"#, "$.k"),
        ("Generic", r#"{ value: "hunter2" }"#, "$.value"),
        ("Tree", r#"{ kids: [{ kids: [] }, { k: "hunter2", kids: [] }] }"#, "$.kids[1].k"),
        ("Named", r#"{ k: "hunter2" }"#, "$.k"),
        ("Twice", r#""hunter2""#, "$"),
        ("Whole", r#"{ hunter2: "hunter2" }"#, "$"),
        ("Open", r#"{ inner: { hunter2: "hunter2" } }"#, "$.inner"),
        ("Items", r#""hunter2""#, "$"),
        // Not what the type takes: still nothing of it.
        ("Failing", r#"{ n: 1, k: "hunter2" }"#, "$.k"),
    ];
    let refused = |name: &str, value: &Decoded, path: &str| {
        let e = schema.encode(name, value).unwrap_err();
        assert_eq!((e.code, e.whole_path_string().as_str()), (haus::ErrorCode::CannotEncode, path), "{name}: {e}");
        let shown = format!("{e} {e:?} {} {}", e.to_json(), e.hint());
        assert!(!shown.contains("hunter2"), "{name}: {shown}");
    };
    let reveal = haus_schema::EncodeOptions { reveal_secrets: true, ..Default::default() };
    for (name, text, path) in cases {
        let value = haus::parse_one(text).unwrap();
        refused(name, &Decoded::Value(value.clone()), path);
        if name != "Failing" {
            assert_eq!(schema.encode_with(name, &Decoded::Value(value.clone()), &reveal).unwrap(), value);
        }
    }
    // Partly hidden: inside a plain record where the type has a `Secret`,
    // whose keys are part of the secret, and beside a plain one.
    const TEXT: &str = "\"hunter2\"";
    let plain = || Decoded::Value(haus::parse_one(TEXT).unwrap());
    let secret = || Decoded::Secret(haus::Secret::new(haus::parse_one(TEXT).unwrap()));
    let record =
        |fields: Vec<(&str, Decoded)>| Decoded::Record(fields.into_iter().map(|(k, x)| (k.to_owned(), x)).collect());
    refused("Whole", &record(vec![("hunter2", secret())]), "$");
    refused("Open", &record(vec![("inner", record(vec![("hunter2", secret())]))]), "$.inner");
    refused("List", &Decoded::Array(vec![plain()]), "$[0]");
    refused("List", &Decoded::Array(vec![plain(), secret()]), "$[1]");
    // Hidden where the type has no `Secret`.
    refused("Field", &record(vec![("n", secret()), ("k", plain())]), "$.n");
    let login = Decoded::Variant { tag: haus::Tag::new("Login").unwrap(), args: vec![record(vec![("k", secret())])] };
    refused("Args", &login, "$.k");
}

#[test]
fn a_value_without_secrets_is_a_plain_value() {
    let schema = Schema::parse("type Root = { id: Int, tags: Array String }").unwrap();
    let decoded = schema.decode("Root", &haus::parse_one(r#"{ id: 0x10, tags: ["a"] }"#).unwrap()).unwrap();
    assert!(!decoded.has_secret());
    assert_eq!(decoded.as_value().map(canonical).as_deref(), Some(r#"{id:16,tags:["a"]}"#));
    assert_eq!(decoded.to_string(), r#"{id:16,tags:["a"]}"#);
}

#[test]
fn a_whole_secret_and_secrets_in_secrets() {
    let schema = Schema::parse("type Root = Secret { inner: Secret String }").unwrap();
    let value = haus::parse_one(r#"{ inner: "deep" }"#).unwrap();
    let decoded = schema.decode("Root", &value).unwrap();
    assert!(matches!(decoded, Decoded::Secret(_)));
    assert_eq!((format!("{decoded:?}"), decoded.to_string()), ("Secret(<redacted>)".into(), "<redacted>".into()));
    assert_eq!(decoded.reveal(), value);
    // In a stream, each value on its own.
    let schema = Schema::parse("type Key = Secret String\ntype Root = Stream Key").unwrap();
    let values: Vec<Value> = haus::parse(r#""a1", "b2""#).unwrap();
    let decoded = schema.decode_stream("Root", &values).unwrap();
    assert_eq!(decoded.iter().map(ToString::to_string).collect::<Vec<_>>(), ["<redacted>", "<redacted>"]);
    assert_eq!(decoded.into_iter().map(Decoded::reveal).collect::<Vec<_>>(), values);
}

/// Which types have a secret below them, however they reach it: a tool shows
/// less of the text of data checked with one.
#[test]
fn types_with_a_secret() {
    let schema = Schema::parse(
        "type Direct = Secret Int
type Deep = Array (Map (Maybe Direct))
type Tree = { value: Int, kids: Array Tree }
type Keyed = { key?: Secret String, next: Maybe Keyed }
type Loop = < Go Loop2 | Stop >
type Loop2 = { back: Maybe Loop, keyed: Maybe Keyed }
type Inline = < A { b: Direct } >
type Box a = { value: a }
type Full = Box Direct
type Empty = Box Int
type Many = Stream Keyed
type Few = Stream Tree",
    )
    .unwrap();
    for name in ["Direct", "Deep", "Keyed", "Loop", "Loop2", "Inline", "Full", "Many"] {
        assert!(schema.has_secret(name), "{name}");
    }
    for name in ["Tree", "Empty", "Few"] {
        assert!(!schema.has_secret(name), "{name}");
    }
    // Which can't describe a file: the schema has a secret somewhere.
    assert!(schema.has_secret("Box") && schema.has_secret("Nowhere"));
    assert!(!Schema::parse("type Box a = { value: a }").unwrap().has_secret("Box"));
}

/// The forgotten `Some` of a `Maybe (Secret a)`: the value is not in the
/// message, when decoding and when checking.
#[test]
fn a_secret_without_its_some_is_not_shown() {
    let schema = Schema::parse("type Root = { key: Maybe (Secret String), n: Maybe Int }").unwrap();
    for value in [r#""hunter2""#, "4711", "Hunter2", "[Hunter2]"] {
        let data = format!("{{ key: {value}, n: Some(1) }}");
        let e = schema.decode("Root", &haus::parse_one(&data).unwrap()).unwrap_err();
        let issues = schema.check_text("Root", &data);
        for e in issues.iter().chain([&e]) {
            assert_eq!(e.visible(), haus_schema::Visible::Nothing, "{e}");
            assert!(e.to_json().contains("expected None or Some"), "{e}");
            assert!(!["unter2", "4711"].iter().any(|s| e.to_json().contains(s)), "{e}");
        }
    }
    let e = &schema.check_text("Root", r#"{ key: None, n: "x" }"#)[0];
    assert!(e.message.ends_with(r#"found the string "x""#) && e.visible() == haus_schema::Visible::Span, "{e}");
}

/// Encoding measures what is written, with its own text limit, at `$` (spec §7.2); decoding measures nothing.
#[test]
fn an_encoded_value_is_within_the_encoders_text_limit() {
    let schema = Schema::parse("type Root = { a: Array Int, s: Secret String }").unwrap();
    // `{a:[1,2],s:"xy"}` has 16 characters, and two may follow it.
    let value = haus::parse_one(r#"{ a: [1, 0x2], s: "xy" }"#).unwrap();
    let within = |max_text_length| haus::Limits { max_text_length, ..haus::Limits::default() };
    let decoded = schema.decode_with("Root", &value, &within(5)).unwrap();
    let encode = |most| {
        let options = EncodeOptions { reveal_secrets: true, limits: within(most) };
        schema.encode_with("Root", &decoded, &options).map(|v| canonical(&v)).map_err(|e| (e.code, e.path_string()))
    };
    assert_eq!(encode(18).as_deref(), Ok(r#"{a:[1,2],s:"xy"}"#));
    assert_eq!(encode(17), Err((haus::ErrorCode::TextTooLong, "$".to_owned())));
}
