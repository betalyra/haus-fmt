//! The depth limit when schema-based JSON is read is that of the haus value
//! (spec §7.3, §16 "Limits"), whatever brackets JSON writes for it.

#[allow(dead_code)]
mod levels {
    haus::include_schema!("levels");
}

use haus::{ErrorCode, Limits, json};
use levels::{Hidden, Node, Plain};

/// Members of a `Node`, and the levels of the haus value of the node with it.
const NODES: &[(&str, usize)] = &[
    (r#""maybe":null"#, 1),
    (r#""twice":{"_tag":"None"}"#, 1),
    (r#""variant":{"_tag":"Unit"}"#, 1),
    (r#""any":{"_tag":"T"}"#, 1),
    (r#""ignored":[[]]"#, 1),
    (r#""record":{}"#, 2),
    (r#""maybe":{}"#, 2),
    (r#""twice":{"_tag":"Some","value":null}"#, 2),
    (r#""twice":{"_tag":"Some","value":{}}"#, 3),
    (r#""array":[]"#, 2),
    (r#""array":[{}]"#, 3),
    (r#""map":{}"#, 2),
    (r#""map":{"k":{}}"#, 3),
    (r#""variant":{"_tag":"Fields"}"#, 2),
    (r#""variant":{"_tag":"Fields","node":{}}"#, 3),
    (r#""variant":{"_tag":"Named"}"#, 2),
    (r#""variant":{"_tag":"Named","maybe":{}}"#, 3),
    (r#""variant":{"_tag":"One","value":[]}"#, 3),
    (r#""variant":{"_tag":"Two","values":[1,{}]}"#, 3),
    (r#""variant":{"_tag":"New","a":1}"#, 2),
    (r#""variant":{"_tag":"New","a":[]}"#, 3),
    (r#""variant":{"_tag":"New","_args":["x"]}"#, 2),
    (r#""variant":{"_tag":"New","_args":[{"_rec":{}}]}"#, 2),
    (r#""variant":{"_tag":"New","_args":[[]]}"#, 3),
    (r#""result":{"_tag":"Err","value":1}"#, 2),
    (r#""result":{"_tag":"Ok","value":{}}"#, 2),
    (r#""any":[]"#, 2),
    (r#""any":{"_rec":{}}"#, 2),
    (r#""any":{"_tag":"T","_args":["x"]}"#, 2),
    (r#""any":{"_tag":"T","_args":[{"_rec":{}}]}"#, 2),
    (r#""any":[[]]"#, 3),
    (r#""maybeAny":{"_rec":{}}"#, 2),
    (r#""maybeAny":[]"#, 3),
    (r#""maybeMap":{"k":1}"#, 2),
    (r#""date":"2026-01-01""#, 2),
    (r#""maybeDate":"2026-01-01""#, 3),
    (r#""uuid":"01890a5d-ac96-774b-bcce-b302099a8057""#, 2),
    (r#""secret":{}"#, 2),
    (r#""maybeSecret":{}"#, 2),
    (r#""maybeSecret":{"array":[]}"#, 3),
];

/// Reads `text`, and writes what was read with the same limit.
fn read(text: &str, max_depth: usize) -> Result<(), haus::Error> {
    let limits = Limits { max_depth, ..Limits::default() };
    let node = json::from_str_with::<Node>(text, &limits)?;
    let revealing = haus::Encoder::new(&limits).reveal_secrets();
    haus::to_string_with(&node, revealing).unwrap_or_else(|e| panic!("{text} at {max_depth}: {e}"));
    json::to_string_with(&node, revealing).unwrap_or_else(|e| panic!("{text} at {max_depth}: {e}"));
    Ok(())
}

/// The code and the place of the error of reading `text`.
fn refused(text: &str, max_depth: usize) -> (ErrorCode, String) {
    match read(text, max_depth) {
        Err(haus::Error::Decode(e)) => (e.code, e.place()),
        other => panic!("{text} at {max_depth}: {other:?}"),
    }
}

#[test]
fn json_is_read_to_the_depth_of_its_haus_value() {
    for (member, levels) in NODES {
        for max_depth in 1..=8_usize {
            let within = |n: usize| format!("{}{{{member}}}{}", r#"{"maybe":"#.repeat(n), "}".repeat(n));
            if let Some(around) = max_depth.checked_sub(*levels) {
                read(&within(around), max_depth).unwrap_or_else(|e| panic!("{member} at {max_depth}: {e}"));
            }
            let (code, _) = refused(&within((max_depth + 1).saturating_sub(*levels)), max_depth);
            let hidden = code == ErrorCode::InvalidSecret && member.contains("ecret");
            assert!(code == ErrorCode::NestingTooDeep || hidden, "{member} beyond {max_depth}: {code:?}");
        }
    }
}

#[test]
fn a_level_too_deep_in_a_secret_is_the_secrets_error() {
    let error = |code, place: &str| (code, place.to_owned());
    assert_eq!(refused(r#"{"secret":{}}"#, 1), error(ErrorCode::InvalidSecret, "$.secret"));
    assert_eq!(refused(r#"{"maybeSecret":{}}"#, 1), error(ErrorCode::NestingTooDeep, "$.maybeSecret"));
    assert_eq!(refused(r#"{"maybeSecret":{"array":[]}}"#, 2), error(ErrorCode::InvalidSecret, "$.maybeSecret"));
}

#[test]
fn a_value_without_a_json_form_is_an_error_at_its_place_or_at_the_secret_around_it() {
    let revealing = haus::Encoder::default().reveal_secrets();
    let plain: Plain = haus::from_str("Some(Ok(Odd { _tag: 1 }))").unwrap();
    let e = json::to_string_with(&plain, revealing).unwrap_err();
    assert_eq!((e.code, e.place().as_str()), (ErrorCode::NoJsonForm, "$[0][0]"));
    let hidden: Hidden = haus::from_str("{ key: Some([Odd { _tag: 1 }]) }").unwrap();
    let e = json::to_string_with(&hidden, revealing).unwrap_err();
    assert_eq!((e.code, e.place().as_str()), (ErrorCode::InvalidSecret, "$.key[0]"));
    assert!(!e.to_string().contains("Odd {") && !e.to_string().contains("_tag"), "{e}");
}
