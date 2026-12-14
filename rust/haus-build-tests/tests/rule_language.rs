//! Rules in the rule language (spec/rules.md), checked by the code
//! haus-fmt-build generates (lang.schema.haus, and the tag clause of an
//! imported file, lang/codes.schema.haus): decoding haus text and
//! schema-based JSON, and encoding, as haus-fmt-schema's decoder does:
//! after the value's parts, at the value's place, as `rule-rejected` with
//! the type's id and no rule name.

/// lang.schema.haus (see build.rs).
mod lang {
    haus::include_schema!("lang");
}

use haus::{ErrorCode as Code, Rejection};
use lang::{BBox, Day, LatLng, Leg, Trip};

const TRIP: &str = r#"{
  box: BBox(LatLng(0, 170), LatLng(10, -170)),
  code: EUR,
  stops: [LatLng(38.7223, -9.1393)],
  days: { start: Day("2024-02-28") },
  legs: [Walk { km: 3 }, Ride(EUR, 250)],
}"#;

fn rejected<T: std::fmt::Debug>(r: Result<T, haus::Error>) -> (String, String, Option<String>) {
    let e = match r {
        Err(haus::Error::Decode(e)) => e,
        other => panic!("expected a decoding error, found {other:?}"),
    };
    assert_eq!(e.code, Code::RuleRejected, "{e}");
    let Some(Rejection::Rule { type_id }) = e.rejection() else { panic!("{e:?}") };
    (e.place(), e.reason.clone(), Some(type_id.to_owned()))
}

#[test]
fn values_its_rules_accept_decode() {
    let trip: Trip = haus::from_str(TRIP).expect("a valid trip");
    assert_eq!(trip.stops, [LatLng(38.7223, -9.1393)]);
    assert!(matches!(trip.legs[1], Leg::Ride(_, 250)));
}

#[test]
fn decoding_checks_each_rule_at_its_place() {
    let cases = [
        ("LatLng(38.7223, -9.1393)]", "LatLng(91, 0)]", "$.stops[0]", "the latitude is out of range", "LatLng"),
        ("code: EUR", "code: Eur", "$.code", "not a code", "lang/codes#Code"),
        ("Day(\"2024-02-28\")", "Day(\"2024-02-29\")", "$.days.start", "February has 28 days here", "Day"),
        ("Ride(EUR, 250)", "Ride(EUR, 0)", "$.legs[1]", "a ride costs something", "Leg"),
        ("Ride(EUR, 250)", "Ride(Eur, 250)", "$.legs[1][0]", "not a code", "lang/codes#Code"),
        (
            "BBox(LatLng(0, 170), LatLng(10, -170))",
            "BBox(LatLng(10, 170), LatLng(0, -170))",
            "$.box",
            "the south edge is north of the north edge",
            "BBox",
        ),
        // The parts first: the rule of the box's corner, at its place.
        (
            "BBox(LatLng(0, 170), LatLng(10, -170))",
            "BBox(LatLng(0, 170), LatLng(10, -181))",
            "$.box[1]",
            "the longitude is out of range",
            "LatLng",
        ),
    ];
    for (good, bad, place, message, ty) in cases {
        let text = TRIP.replace(good, bad);
        assert_ne!(text, TRIP, "{bad}");
        let (at, why, id) = rejected(haus::from_str::<Trip>(&text));
        assert_eq!((at.as_str(), why.as_str()), (place, message), "{bad}");
        let id = id.expect("a type id");
        // lang.schema.haus or the file it imports, lang/codes.schema.haus: paths from the crate's directory.
        assert!(id == format!("./lang#{ty}") || id == format!("./{ty}"), "{id}");
    }
}

#[test]
fn schema_based_json_checks_the_rules() {
    let trip: Trip = haus::from_str(TRIP).expect("a valid trip");
    let json = haus::json::to_string(&trip).expect("written");
    assert!(haus::json::from_str::<Trip>(&json).is_ok(), "{json}");
    let bad = json.replacen("38.7223", "91", 1);
    assert_ne!(bad, json);
    let (at, why, _) = rejected(haus::json::from_str::<Trip>(&bad));
    assert_eq!((at.as_str(), why.as_str()), ("$.stops[0]", "the latitude is out of range"));
}

#[test]
fn encoding_a_value_its_rule_rejects_fails() {
    let e = haus::to_string(&LatLng(91.0, 0.0)).expect_err("rejected");
    assert_eq!(e.code, Code::CannotEncode);
    assert!(e.to_string().contains("(the rule of ./lang#LatLng)"), "{e}");
    let e = haus::to_string(&BBox(LatLng(10.0, 0.0), LatLng(0.0, 0.0))).expect_err("rejected");
    assert_eq!(e.code, Code::CannotEncode);
    assert!(haus::to_string(&Day("2024-02-28".into())).is_ok());
    // NaN fails every condition that names it.
    assert_eq!(haus::to_string(&LatLng(f64::NAN, 0.0)).expect_err("rejected").code, Code::CannotEncode);
}
