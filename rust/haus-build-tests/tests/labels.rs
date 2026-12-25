//! A definition written `< >` is a type of its own with and without a rule:
//! the same code compiles with the types of labels/plain.schema.haus and of
//! labels/ruled.schema.haus, and the rule is checked wherever the type stands.

use haus::{AnyTag, ErrorCode as Code};

const ROW: &str = "{ label: EUR, same: EUR, all: [EUR], boxed: { item: EUR }, by: { a: EUR }, any: Eur }";

/// Each place of a `Label` in a `Row`, as `ROW` has it and with a tag the rule rejects.
const PLACES: [(&str, &str); 5] = [
    ("label: EUR", "label: Eur"),
    ("same: EUR", "same: Eur"),
    ("all: [EUR]", "all: [Eur]"),
    ("item: EUR", "item: Eur"),
    ("a: EUR", "a: Eur"),
];

/// What a user of the generated types writes, for the types of `$schema`.
macro_rules! user_code {
    ($module:ident, $schema:literal) => {
        #[allow(dead_code)]
        mod $module {
            haus::include_schema!($schema);

            use haus::{AnyTag, Codec, Decode, Encode, FromJson, ToJson};
            use std::collections::BTreeMap;

            pub fn label(tag: &str) -> Label {
                Label(AnyTag::Bare(tag.parse().unwrap()))
            }

            pub fn row(tag: &str) -> Row {
                Row {
                    label: label(tag),
                    same: Some(label(tag)),
                    all: vec![label(tag)],
                    boxed: Box { item: label(tag) },
                    by: BTreeMap::from([("a".to_owned(), label(tag))]),
                    // Written inline.
                    any: AnyTag::Bare(tag.parse().unwrap()),
                }
            }

            // The definitions that only name another type are aliases.
            pub fn aliases(x: Label) -> (Same, Labels, Boxed, ByName) {
                (x.clone(), vec![x.clone()], Box { item: x.clone() }, BTreeMap::from([("a".to_owned(), x)]))
            }

            pub fn interface<T>(x: &T) -> (String, String)
            where
                T: Clone + PartialEq + std::fmt::Debug + std::fmt::Display + Decode + Encode + FromJson + ToJson,
            {
                assert_eq!(&x.clone(), x);
                (x.to_string(), format!("{x:?}"))
            }

            pub struct Upper;
            impl Codec for Upper {
                const ID: &'static str = Label::ID;
                type Base = Label;
                type Target = String;
                type Error = String;
                fn decode(base: Label) -> Result<String, String> {
                    let AnyTag::Bare(tag) = base.0 else { return Err("a payload".into()) };
                    Ok(tag.to_string())
                }
                fn encode(tag: &String) -> Label {
                    label(tag)
                }
            }
        }
    };
}

user_code!(plain, "labels_plain");
user_code!(ruled, "labels_ruled");

#[test]
fn the_schemas_differ_in_the_rule_alone() {
    let lines = |text: &'static str| text.lines().filter(|l| !l.starts_with("//")).collect::<Vec<_>>();
    let ruled = lines(include_str!("../labels/ruled.schema.haus"));
    let (rule, rest): (Vec<_>, Vec<_>) = ruled.into_iter().partition(|l| l.starts_with(' '));
    assert_eq!(rule.len(), 4);
    assert_eq!(rest, lines(include_str!("../labels/plain.schema.haus")));
}

#[test]
fn a_rule_changes_no_code_that_uses_the_type() {
    assert_eq!((plain::Label::ID, ruled::Label::ID), ("./labels/plain#Label", "./labels/ruled#Label"));
    let shown = ("EUR".to_owned(), "Label(Bare(EUR))".to_owned());
    assert_eq!(plain::interface(&plain::label("EUR")), shown);
    assert_eq!(ruled::interface(&ruled::label("EUR")), shown);

    let (a, b) = (plain::row("EUR"), ruled::row("EUR"));
    let (text, json) = (haus::to_string(&a).unwrap(), haus::json::to_string(&a).unwrap());
    assert_eq!((haus::to_string(&b).unwrap(), haus::json::to_string(&b).unwrap()), (text.clone(), json.clone()));
    assert_eq!((haus::from_str(&text).unwrap(), haus::json::from_str(&json).unwrap()), (a.clone(), a));
    assert_eq!((haus::from_str(&text).unwrap(), haus::json::from_str(&json).unwrap()), (b.clone(), b));

    let (same, all, boxed, by) = plain::aliases(plain::label("Eur"));
    assert_eq!((&all[0], &boxed.item, &by["a"]), (&same, &same, &same));
    let (same, all, boxed, by) = ruled::aliases(ruled::label("Eur"));
    assert_eq!((&all[0], &boxed.item, &by["a"]), (&same, &same, &same));
}

#[test]
fn the_rule_is_checked_in_each_place() {
    let json = haus::json::to_string(&ruled::row("EUR")).unwrap();
    // The tag written inline has no rule: `any: Eur` is fine.
    haus::from_str::<ruled::Row>(ROW).unwrap();
    for (from, to) in PLACES {
        let text = ROW.replacen(from, to, 1);
        assert_ne!(text, ROW);
        haus::from_str::<plain::Row>(&text).unwrap();
        assert_eq!(haus::from_str::<ruled::Row>(&text).unwrap_err().code(), Some(Code::RuleRejected), "{to}");
    }
    // The places of its JSON: each EUR but the last, that of `any`.
    let places: Vec<usize> = json.match_indices("EUR").map(|(i, _)| i).collect();
    assert_eq!(places.len(), PLACES.len() + 1, "{json}");
    for (n, i) in places.into_iter().enumerate() {
        let bad = format!("{}Eur{}", &json[..i], &json[i + 3..]);
        haus::json::from_str::<plain::Row>(&bad).unwrap();
        let read = haus::json::from_str::<ruled::Row>(&bad);
        match n == PLACES.len() {
            true => drop(read.unwrap()),
            false => assert_eq!(read.unwrap_err().code(), Some(Code::RuleRejected), "{bad}"),
        }
    }
}

#[test]
fn the_rule_is_checked_by_each_type_alone_and_when_written() {
    fn bad<T: haus::Decode + haus::Encode + haus::FromJson + std::fmt::Debug>(text: &str, json: &str) {
        assert_eq!(haus::from_str::<T>(text).unwrap_err().code(), Some(Code::RuleRejected), "{text}");
        assert_eq!(haus::json::from_str::<T>(json).unwrap_err().code(), Some(Code::RuleRejected), "{json}");
    }
    let tag = r#"{"_tag":"Eur"}"#;
    bad::<ruled::Label>("Eur", tag);
    bad::<ruled::Same>("Eur", tag);
    bad::<ruled::Labels>("[EUR, Eur]", &format!("[{tag}]"));
    bad::<ruled::Boxed>("{ item: Eur }", &format!(r#"{{"item":{tag}}}"#));
    bad::<ruled::ByName>("{ a: Eur }", &format!(r#"{{"a":{tag}}}"#));
    bad::<haus::Coded<ruled::Upper>>("Eur", tag);
    // A payload is no tag.
    bad::<ruled::Label>("EUR(1)", r#"{"_tag":"EUR","_args":["1"]}"#);

    let (x, y) = (ruled::label("Eur"), plain::label("Eur"));
    assert_eq!(haus::to_string(&x).unwrap_err().code, Code::CannotEncode);
    assert_eq!(haus::json::to_string(&x).unwrap_err().code, Code::CannotEncode);
    assert_eq!((haus::to_string(&y).unwrap(), haus::json::to_string(&y).unwrap()), ("Eur".into(), tag.into()));
    let other = haus::from_str::<plain::Label>("EUR(1)").unwrap();
    assert!(matches!(other.0, AnyTag::Other(_)));
}
