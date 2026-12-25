//! What spreads copy (spreads.schema.haus): a type written inline in a copied
//! member is the one of the type copied, in whichever file that is; and the
//! rules and secrets of types inside others.

#[allow(dead_code)]
mod spreads {
    haus::include_schema!("spreads");
}

use haus::{ErrorCode as Code, from_str, to_string};
use spreads::lang_shapes::{InnerStatus, ParcelPlacedBy};
use spreads::*;

/// The code and message of the error of `text` as a `T`, in haus text.
fn error<T: haus::Decode + std::fmt::Debug>(text: &str) -> (Code, String) {
    let e = from_str::<T>(text).unwrap_err();
    (e.code().expect("a code"), format!("{e} {e:?}"))
}

#[test]
fn copied_members_have_the_types_of_the_type_copied() {
    let text = "{ status: Done, next: { base: Some { status: Open } }, x: 1 }";
    let copy: Copy = from_str(text).unwrap();
    assert_eq!(copy.status, BaseStatus::Done);
    let next: Option<BaseNext> = copy.next.clone();
    assert_eq!(next.unwrap().base.unwrap().status, BaseStatus::Open);
    assert_eq!(to_string(&copy).unwrap(), text);

    let text = "{ a: { status: Open, x: 1 }, status: Done { at: 3 }, parts: [{ n: 1 }] }";
    let both: Both = from_str(text).unwrap();
    assert_eq!((both.a.status.clone(), both.status.clone()), (BaseStatus::Open, InnerStatus::Done { at: 3i64.into() }));
    assert_eq!(to_string(&both).unwrap(), text);

    // The record a tag takes is written out in the copy.
    let Event::Placed { by, .. } = from_str("Placed { id: 1, by: { name: \"ada\" } }").unwrap() else { panic!() };
    assert_eq!(by, ParcelPlacedBy { name: "ada".into() });
}

#[test]
fn members_of_an_applied_generic_type_are_copied_with_its_arguments() {
    let text = "{ items: [None, Some(1)], at: { cursor: Some(2), more: False }, total: 9 }";
    let listing: Listing = from_str(text).unwrap();
    assert_eq!((listing.items.as_slice(), &listing.at.cursor), (&[None, Some(1i8)][..], &Some(2)));
    assert_eq!(to_string(&listing).unwrap(), text);
    let json = haus::json::to_string(&listing).unwrap();
    assert_eq!(haus::json::from_str::<Listing>(&json).unwrap(), listing);
}

#[test]
fn a_tag_with_a_wide_record_holds_a_struct() {
    let fields: Vec<String> = (0..33).map(|i| format!("f{i}: {i}")).collect();
    let text = format!("Filled {{ {}, last: {{ z: True }} }}", fields.join(", "));
    let (Form::Filled(form), Form2::Filled(copy)) = (from_str(&text).unwrap(), from_str(&text).unwrap()) else {
        panic!()
    };
    let same: FormFilled = form;
    assert_eq!(same, copy);
    assert_eq!(to_string(&Form2::Filled(copy.clone())).unwrap(), text);
    let json = haus::json::to_string(&Form2::Filled(copy)).unwrap();
    assert!(json.starts_with(r#"{"_tag":"Filled","f0":0,"#), "{json}");
    assert_eq!(haus::json::from_str::<Form>(&json).unwrap(), Form::Filled(same));
}

#[test]
fn a_tag_that_may_be_a_secret_is_not_shown() {
    for json in [false, true] {
        let error = |e: haus::Error| (e.code(), format!("{e} {e:?}"));
        let access = match json {
            false => error(from_str::<Access>("Hunter2").unwrap_err()),
            true => error(haus::json::from_str::<Access>(r#"{"_tag": "Hunter2"}"#).unwrap_err()),
        };
        let pin = match json {
            false => error(from_str::<Pin>("Hunter2 { a: 1 }").unwrap_err()),
            true => error(haus::json::from_str::<Pin>(r#"{"_tag": "Hunter2", "a": 1}"#).unwrap_err()),
        };
        for (code, shown) in [access, pin] {
            assert_eq!(code, Some(Code::UnknownTag));
            assert!(!shown.contains("Hunter2"), "{shown}");
        }
    }
    // A variant without a secret says which tag it found.
    assert!(error::<Plain>("Hunter2").1.contains("Hunter2"));
}

#[test]
fn a_rule_holds_wherever_its_type_stands() {
    let ok = "{ codes: [EUR], pair: { first: EUR, second: Some(USD) }, map: { a: CHF } }";
    let coded: Coded = from_str(ok).unwrap();
    assert_eq!(to_string(&coded).unwrap(), ok);
    assert_eq!(coded.codes[0].to_string(), "EUR");
    for (from, to) in [("[EUR]", "[Eur]"), ("first: EUR", "first: Eur"), ("Some(USD)", "Some(Usd)"), ("CHF", "CHF(1)")]
    {
        assert_eq!(error::<Coded>(&ok.replace(from, to)).0, Code::RuleRejected, "{to}");
    }
    assert_eq!(error::<Codes>("[EUR, Eur]").0, Code::RuleRejected);
    // Encoding checks it too.
    let bad = spreads::lang_codes::Code(haus::AnyTag::Bare("Eur".parse().unwrap()));
    assert_eq!(to_string(&vec![bad]).unwrap_err().code, Code::CannotEncode);
}
