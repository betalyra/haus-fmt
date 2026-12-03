//! The official packages' rules (packages.md §6), checked by the generated
//! code before any codec, and their crates' codecs (spec §13.4):
//! `haus_money::Iso`, `haus_money::IsoCurrency`, `haus_geo::Wgs84`,
//! `haus_geo::Wgs84BBox` and `haus_uuid::Rfc9562`.
//!
//! Every test vector of the rules (extensions/*/rules/), with their `looser` and `reshaped`
//! codecs, and each through the check-only mode too (haus-fmt-schema's
//! `Schema::check_text`); and the codecs in an application
//! (travel.schema.haus) whose package (packages/travel) uses the official
//! packages: they apply inside that package's types too, and don't change
//! what the rules see.

/// travel.schema.haus with the crates' codecs (see build.rs).
mod travel {
    haus::include_schema!("travel");
}

/// looser.schema.haus with iso's codec for Money and [`LooseCurrency`] (see build.rs).
mod looser {
    haus::include_schema!("looser");
}

/// reshaped.schema.haus with [`WrappedLatLng`] (see build.rs).
mod reshaped {
    haus::include_schema!("reshaped");
}

/// reshaped.schema.haus with [`MirroredLatLng`] (see build.rs).
mod mirrored {
    haus::include_schema!("mirrored");
}

use haus::{Codec, Coded, Value};
use haus_geo::{Bounds, Point, Wgs84, Wgs84BBox};
use haus_money::{CurrencyCode, Iso, IsoCurrency, IsoMoney};
use haus_schema::{Package, Schema, Sources};
use std::convert::Infallible;

/// An application's codec for `Currency` that accepts every value of its
/// schema: looser than the iso rule (the vectors' `looser`).
pub struct LooseCurrency;

impl Codec for LooseCurrency {
    const ID: &'static str = haus_money::CURRENCY_ID;
    type Base = haus_money::Currency;
    type Target = haus_money::Currency;
    type Error = Infallible;
    fn decode(currency: haus_money::Currency) -> Result<haus_money::Currency, Infallible> {
        Ok(currency)
    }
    fn encode(currency: &haus_money::Currency) -> haus_money::Currency {
        currency.clone()
    }
}

/// A host value of another form than the default one: a `LatLng` in a
/// wrapper of the application's.
#[derive(Debug, Clone, PartialEq)]
pub struct Wrapped(pub haus_geo::LatLng);

/// An application's codec for `LatLng` that accepts every value of its
/// schema and decodes it to [`Wrapped`], encoding it back to the value it
/// was decoded from (the vectors' `reshaped`).
pub struct WrappedLatLng;

impl Codec for WrappedLatLng {
    const ID: &'static str = haus_geo::LatLng::ID;
    type Base = haus_geo::LatLng;
    type Target = Wrapped;
    type Error = Infallible;
    fn decode(point: haus_geo::LatLng) -> Result<Wrapped, Infallible> {
        Ok(Wrapped(point))
    }
    fn encode(point: &Wrapped) -> haus_geo::LatLng {
        point.0.clone()
    }
}

/// An application's codec for `LatLng` whose host value is the point
/// mirrored through the earth's centre, written as it is: it changes the
/// value (breaking a codec's round trip on purpose, spec §13.4). A rule is
/// checked on the values the schema decoded, so it sees no difference
/// (packages.md §6).
pub struct MirroredLatLng;

impl Codec for MirroredLatLng {
    const ID: &'static str = haus_geo::LatLng::ID;
    type Base = haus_geo::LatLng;
    type Target = haus_geo::LatLng;
    type Error = Infallible;
    fn decode(haus_geo::LatLng(lat, lng): haus_geo::LatLng) -> Result<haus_geo::LatLng, Infallible> {
        Ok(haus_geo::LatLng(-lat, -lng))
    }
    fn encode(point: &haus_geo::LatLng) -> haus_geo::LatLng {
        point.clone()
    }
}

// ── the vectors ──

const MONEY: &str = include_str!("../../../extensions/money/rules/iso.vectors.haus");
const GEO: &str = include_str!("../../../extensions/geo/rules/wgs84.vectors.haus");
const UUID: &str = include_str!("../../../extensions/uuid/rules/rfc9562.vectors.haus");

/// A test vector: `Accept { type, value, output?, reshaped?, note? }` or
/// `Reject { type, value, looser?, note? }` (test-suite/README.md, "Rule vectors").
#[derive(Debug)]
struct Vector {
    accept: bool,
    ty: String,
    value: String,
    output: Option<String>,
    /// The types whose codecs are made looser, for a Reject run again.
    looser: Vec<String>,
    /// The types whose codecs give host values of another form, for an Accept run again.
    reshaped: Vec<String>,
}

fn vectors(text: &str) -> Vec<Vector> {
    let string = |v: &Value, key: &str| match v.get(key) {
        Some(Value::String(s)) => Some(s.to_string()),
        _ => None,
    };
    let strings = |v: &Value, key: &str| match v.get(key) {
        Some(Value::Array(items)) => items
            .iter()
            .map(|t| match t {
                Value::String(s) => s.to_string(),
                other => panic!("not a type name: {other:?}"),
            })
            .collect(),
        _ => vec![],
    };
    haus::parse(text)
        .expect("the vectors parse")
        .into_iter()
        .map(|v| match &v {
            Value::Variant { tag, args } if (tag == "Accept" || tag == "Reject") && args.len() == 1 => Vector {
                accept: tag == "Accept",
                ty: string(&args[0], "type").expect("a type"),
                value: string(&args[0], "value").expect("a value"),
                output: string(&args[0], "output"),
                looser: strings(&args[0], "looser"),
                reshaped: strings(&args[0], "reshaped"),
            },
            other => panic!("not a vector: {other:?}"),
        })
        .collect()
}

/// The rule of a file of vectors: its name, and the id of its package.
#[derive(Debug, Clone, Copy)]
struct VectorRule {
    package: &'static str,
    name: &'static str,
}

const ISO: VectorRule = VectorRule { package: "@haus-fmt/money@1", name: "iso" };
const WGS84: VectorRule = VectorRule { package: "@haus-fmt/geo@1", name: "wgs84" };
const RFC9562: VectorRule = VectorRule { package: "@haus-fmt/uuid@1", name: "rfc9562" };

impl VectorRule {
    /// Whether a Reject's error is right: `rule-rejected` by this rule, on a
    /// type of its package (test-suite/README.md, "Rule vectors").
    fn rejected(self, code: haus::ErrorCode, rejection: Option<haus::Rejection>) -> bool {
        let of_package = |id: &str| id.strip_prefix(self.package).is_some_and(|ty| ty.starts_with('#'));
        code == haus::ErrorCode::RuleRejected
            && matches!(rejection, Some(haus::Rejection::Rule { type_id, rule }) if rule == Some(self.name) && of_package(type_id))
    }
}

/// `text` decoded as the codec's base type (the schema and the package's
/// rule), in the one spelling of its type (spec §15).
fn normal<C: Codec>(text: &str) -> Result<String, String> {
    let base: C::Base = haus::from_str(text).map_err(|e| format!("the base type rejects it: {e}"))?;
    haus::to_string(&base).map_err(|e| e.to_string())
}

/// `text` decoded as the codec's type: the codec runs ([`Coded`], spec §13.4).
fn decode<C: Codec>(text: &str) -> Result<C::Target, haus::Error> {
    haus::from_str::<Coded<C>>(text).map(Coded::into_inner)
}

/// `text` decoded as the type of the codec `C`, whose package rule is `Ru`:
/// the rule, then the codec, as generated code decodes a field of the type
/// (packages.md §6). For a type whose Rust type is an alias (`Currency`),
/// which can't check its rule itself: a field of it.
fn decode_ruled<C: Codec, Ru: haus::Rule>(text: &str) -> Result<C::Target, haus::Error> {
    let limits = haus::Limits::default();
    Ok(haus::de::codec_ruled::<C, Ru>(&haus::parse_one(text)?, haus::Decoder::new(&limits))?)
}

/// Checks a vector of `rule` with the codec `C`, decoding the value as its
/// type with `decode` ([`decode`] or [`decode_ruled`]).
fn check<C: Codec>(
    rule: VectorRule,
    v: &Vector,
    decode: fn(&str) -> Result<C::Target, haus::Error>,
) -> Result<(), String>
where
    C::Target: PartialEq + std::fmt::Debug,
{
    // Every vector is valid under the schema: what is rejected, the rule
    // rejects (packages.md §6), before the codec, as `rule-rejected`.
    match (v.accept, decode(&v.value)) {
        (false, Err(haus::Error::Decode(e))) if rule.rejected(e.code, e.rejection()) => Ok(()),
        (false, Err(haus::Error::Decode(e))) => Err(format!("rejected with {:?} {:?}: {e}", e.code, e.rejection())),
        (false, Err(e)) => Err(format!("rejected with {:?}: {e}", e.code())),
        (false, Ok(x)) => Err(format!("accepted: {x:?}")),
        (true, Err(e)) => Err(format!("rejected: {e}")),
        (true, Ok(x)) => {
            let written = normal::<C>(&v.value)?;
            let encoded = haus::to_string(&C::encode(&x)).map_err(|e| e.to_string())?;
            let want = normal::<C>(v.output.as_deref().unwrap_or(&v.value))?;
            if encoded != want {
                return Err(format!("encoded as {encoded}, expected {want}"));
            }
            // The codec changes no value: it writes what the schema alone decodes.
            if encoded != written {
                return Err(format!("encoded as {encoded}, but the schema alone writes {written}"));
            }
            // Decode, encode, decode is decode.
            let again = decode(&encoded).map_err(|e| format!("{encoded} doesn't decode again: {e}"))?;
            if again != x {
                return Err(format!("{encoded} decodes again as {again:?}, not {x:?}"));
            }
            Ok(())
        }
    }
}

/// A Reject vector with `looser: ["Currency"]`, run again with
/// [`LooseCurrency`] and iso's codec for `Money`, inside an application's
/// type (looser.schema.haus): the package's rule is checked on the values
/// the schema decoded, so the value is still rejected (packages.md §6), at
/// the place of the `Currency` (`$.value[1]`).
fn check_looser(v: &Vector) -> Result<(), String> {
    if v.looser.is_empty() {
        return Ok(());
    }
    if v.ty != "Money" || v.looser != ["Currency"] {
        return Err(format!("no application type for {} with looser {:?}", v.ty, v.looser));
    }
    let currency = Some(haus_money::CURRENCY_ID);
    match haus::from_str::<looser::Root>(&format!("{{ value: {} }}", v.value)) {
        Err(haus::Error::Decode(e))
            if ISO.rejected(e.code, e.rejection())
                && e.place() == "$.value[1]"
                && e.rejection().map(haus::Rejection::type_id) == currency =>
        {
            Ok(())
        }
        other => Err(format!("with a looser Currency codec: {other:?}")),
    }
}

/// An Accept with `reshaped: ["LatLng"]`, run again with [`WrappedLatLng`]
/// inside an application's type (reshaped.schema.haus): BBox's rule sees the
/// values the schema decoded (packages.md §6), so the value is still
/// accepted, and written back the same, in haus and in schema-based JSON.
fn check_reshaped(v: &Vector) -> Result<(), String> {
    if v.reshaped.is_empty() {
        return Ok(());
    }
    if v.ty != "BBox" || v.reshaped != ["LatLng"] {
        return Err(format!("no application type for {} with reshaped {:?}", v.ty, v.reshaped));
    }
    let root: reshaped::Root = haus::from_str(&format!("{{ value: {} }}", v.value))
        .map_err(|e| format!("with a reshaped LatLng codec: {e}"))?;
    let want = format!("{{ value: {} }}", normal::<Wgs84BBox>(v.output.as_deref().unwrap_or(&v.value))?);
    let written = haus::to_string(&root).map_err(|e| e.to_string())?;
    if written != want {
        return Err(format!("with a reshaped LatLng codec, written as {written}, expected {want}"));
    }
    let json = haus::json::to_string(&root).map_err(|e| e.to_string())?;
    match haus::json::from_str::<reshaped::Root>(&json) {
        Ok(again) if again == root => Ok(()),
        other => Err(format!("with a reshaped LatLng codec, its JSON {json} reads as {other:?}")),
    }
}

/// A vector through the check-only mode ([`Schema::check_text`], which
/// takes no codecs), with `package` and its rules: an Accept passes the
/// check, and a Reject fails it with one `rule-rejected` by `rule`, at the
/// place decoding gives, with the same type (packages.md §6, "Checking
/// only"). Decoding at run time ([`Schema::decode`]) writes an Accept back
/// as the vector says.
fn check_only(rule: VectorRule, package: Package, v: &Vector) -> Result<(), String> {
    let app = format!("import {id} ({ty})\ntype Root = {{ value: {ty} }}", id = rule.package, ty = v.ty);
    let sources = Sources::make("app.schema.haus", [("app.schema.haus", app.as_str())])
        .and_then(|s| s.with_packages([package]))
        .map_err(|e| e.to_string())?;
    let schema = Schema::compile(&sources).map_err(|e| e.to_string())?;
    let data = format!("{{ value: {} }}", v.value);
    let issues = schema.check_text("Root", &data);
    let decoded = schema.decode("Root", &haus::parse_one(&data).map_err(|e| e.to_string())?);
    match (v.accept, issues.as_slice(), decoded) {
        (true, [], Ok(decoded)) => {
            let value = schema.encode("Root", &decoded).map_err(|e| e.to_string())?;
            let written = haus::to_string(&value).map_err(|e| e.to_string())?;
            let want = format!("{{ value: {} }}", v.output.as_deref().unwrap_or(&v.value));
            match written == want {
                true => Ok(()),
                false => Err(format!("decoded at run time, written as {written}, expected {want}")),
            }
        }
        (false, [i], Err(e))
            if rule.rejected(i.code, i.rejection())
                && (e.code, e.path_string()) == (i.code, i.path_string())
                && e.message == i.message
                && e.rejection().map(haus::Rejection::type_id) == i.rejection().map(haus::Rejection::type_id) =>
        {
            Ok(())
        }
        (_, issues, decoded) => {
            let issues: Vec<String> = issues.iter().map(|i| format!("{} {i}", i.code)).collect();
            Err(format!("checking only gives {issues:?}; decoding {decoded:?}"))
        }
    }
}

/// `@haus-fmt/money` with its rules.
fn money() -> Package {
    Package::make(haus_money::MANIFEST, haus_money::SCHEMA).unwrap().with_rule::<haus_money::rules::Iso>()
}

/// `@haus-fmt/geo` with its rules.
fn geo() -> Package {
    Package::make(haus_geo::MANIFEST, haus_geo::SCHEMA)
        .unwrap()
        .with_rule::<haus_geo::rules::Wgs84>()
        .with_rule::<haus_geo::rules::Wgs84BBox>()
}

/// `@haus-fmt/uuid` with its rules.
fn uuid() -> Package {
    Package::make(haus_uuid::MANIFEST, haus_uuid::SCHEMA).unwrap().with_rule::<haus_uuid::rules::Rfc9562>()
}

fn run(text: &str, check: impl Fn(&Vector) -> Result<(), String>) -> (usize, usize) {
    let vectors = vectors(text);
    let failures: Vec<String> = vectors
        .iter()
        .filter_map(|v| {
            check(v).err().map(|e| format!("{} {} {}: {e}", if v.accept { "Accept" } else { "Reject" }, v.ty, v.value))
        })
        .collect();
    assert!(failures.is_empty(), "{} of {} vectors fail:\n{}", failures.len(), vectors.len(), failures.join("\n"));
    let accepted = vectors.iter().filter(|v| v.accept).count();
    (accepted, vectors.len() - accepted)
}

#[test]
fn the_iso_vectors() {
    let (accepted, rejected) = run(MONEY, |v| {
        match v.ty.as_str() {
            "Money" => check::<Iso>(ISO, v, decode::<Iso>).and_then(|()| check_looser(v)),
            "Currency" => check::<IsoCurrency>(ISO, v, decode::<IsoCurrency>)
                .and_then(|()| check::<IsoCurrency>(ISO, v, decode_ruled::<IsoCurrency, haus_money::rules::Iso>)),
            other => Err(format!("no codec for {other}")),
        }
        .and_then(|()| check_only(ISO, money(), v))
    });
    assert!(accepted > 0 && rejected > 0, "{accepted} accepted, {rejected} rejected");
    assert!(vectors(MONEY).iter().any(|v| !v.looser.is_empty()), "a vector with looser");
}

#[test]
fn a_value_decoded_as_a_codecs_type_runs_the_codec() {
    // Spec §13.4: decoding CHF as a Currency runs the codec for Currency; the generated type is the base.
    assert_eq!(decode::<IsoCurrency>("CHF").unwrap(), code("CHF"));
    // `Currency` is an alias in Rust, which checks no rule; the codec's base,
    // `CurrencyCode`, checks it: `rule-rejected` with the type's id and the rule's name.
    let Err(haus::Error::Decode(e)) = haus::from_str::<Coded<IsoCurrency>>("Bitcoin") else { panic!() };
    assert_eq!(e.code, haus::ErrorCode::RuleRejected);
    let rejection = e.rejection().unwrap();
    assert_eq!((rejection.type_id(), rejection.rule()), (haus_money::CURRENCY_ID, Some("iso")));
    // Decoded as generated code decodes a Currency field, the rule rejects first.
    let e = decode_ruled::<IsoCurrency, haus_money::rules::Iso>("Bitcoin").unwrap_err();
    assert_eq!(e.code(), Some(haus::ErrorCode::RuleRejected));
    assert!(haus::from_str::<haus_money::Currency>("Bitcoin").is_ok(), "the schema alone takes it");
    // In schema-based JSON too.
    let json = haus::json::to_string(&Coded::<IsoCurrency>(code("EUR"))).unwrap();
    assert_eq!(haus::json::from_str::<Coded<IsoCurrency>>(&json).unwrap(), Coded(code("EUR")));
}

#[test]
fn a_rules_rejection_names_the_type_and_the_rule() {
    // packages.md §6: rule-rejected, at the place of the type, with its id
    // and the rule's name; the message is the rule's reason.
    let Err(haus::Error::Decode(e)) = haus::from_str::<haus_money::Money>("Money(1, US)") else { panic!() };
    assert_eq!((e.code, e.place()), (haus::ErrorCode::RuleRejected, "$[1]".to_owned()));
    let rejection = e.rejection().expect("a rule's rejection");
    assert_eq!((rejection.type_id(), rejection.rule()), (haus_money::CURRENCY_ID, Some("iso")));
    assert!(std::error::Error::source(&e).is_none(), "a rule has no cause");
    let reason = <haus_money::rules::Iso as haus::Rule>::check(&haus::parse_one("US").unwrap()).unwrap_err();
    assert_eq!(e.reason, reason);
    // The JSON form: the members type and rule (spec §17).
    let json = e.to_json();
    assert!(json.contains(r#""type":"@haus-fmt/money@1#Currency","rule":"iso","docs""#), "{json}");
    // Inside a Secret: invalid-secret, with nothing of the value, no type or rule (spec §15).
    let Err(haus::Error::Decode(e)) = haus::from_str::<haus::Secret<haus_money::Money>>("Money(1, US)") else {
        panic!()
    };
    assert_eq!((e.code, e.rejection().is_none()), (haus::ErrorCode::InvalidSecret, true));
    assert!(!e.to_json().contains("iso"), "{}", e.to_json());
    // Encoding a value the rule rejects: cannot-encode.
    let us = haus::AnyTag::Bare(haus::Tag::new("US").unwrap());
    let money = haus_money::Money(haus::Decimal::parse("1").unwrap(), us);
    assert_eq!(haus::to_string(&money).unwrap_err().code, haus::ErrorCode::CannotEncode);
    assert_eq!(haus::json::to_string(&money).unwrap_err().code, haus::ErrorCode::CannotEncode);
}

#[test]
fn the_wgs84_vectors() {
    let (accepted, rejected) = run(GEO, |v| {
        match v.ty.as_str() {
            "LatLng" => check::<Wgs84>(WGS84, v, decode::<Wgs84>),
            "BBox" => check::<Wgs84BBox>(WGS84, v, decode::<Wgs84BBox>).and_then(|()| check_reshaped(v)),
            other => Err(format!("no codec for {other}")),
        }
        .and_then(|()| check_only(WGS84, geo(), v))
    });
    assert!(accepted > 0 && rejected > 0, "{accepted} accepted, {rejected} rejected");
    assert!(vectors(GEO).iter().any(|v| !v.reshaped.is_empty()), "a vector with reshaped");
}

#[test]
fn the_rfc9562_vectors() {
    let (accepted, rejected) = run(UUID, |v| {
        match v.ty.as_str() {
            "Uuid" => check::<haus_uuid::Rfc9562>(RFC9562, v, decode::<haus_uuid::Rfc9562>),
            other => Err(format!("no codec for {other}")),
        }
        .and_then(|()| check_only(RFC9562, uuid(), v))
    });
    assert!(accepted > 0 && rejected > 0, "{accepted} accepted, {rejected} rejected");
}

#[test]
fn a_codec_inside_a_type_doesnt_change_what_its_rule_sees() {
    // MirroredLatLng makes LatLng(1, 2) the point (-1, -2): as the codec made
    // them, the corners of this box would be the wrong way round.
    let text = "{ value: BBox(LatLng(1, 2), LatLng(3, 4)) }";
    let root: mirrored::Root = haus::from_str(text).unwrap();
    assert_eq!((root.value.0.0, root.value.0.1), (-1.0, -2.0), "the codec ran");
    // In schema-based JSON too. (Read with `FromJson` itself: `haus::json::from_str`
    // also encodes what it read, which this codec writes as the mirrored box,
    // and that the rule rejects, `cannot-encode`.)
    let json = haus::json::to_string(&haus::from_str::<reshaped::Root>(text).unwrap()).unwrap();
    let read = |json: &str| {
        let limits = haus::Limits::default();
        let json = haus::json::parse(json).unwrap();
        <mirrored::Root as haus::FromJson>::from_json_with(&json, haus::Decoder::new(&limits))
            .map_err(haus::Error::from)
    };
    assert_eq!(read(&json).unwrap(), root);
    assert_eq!(haus::json::from_str::<mirrored::Root>(&json).unwrap_err().code(), Some(haus::ErrorCode::CannotEncode));
    // Nor make a box the rule rejects pass, though as the codec made them its
    // corners would be the right way round: rejected at the box.
    let place = |result: Result<mirrored::Root, haus::Error>| match result {
        Err(haus::Error::Decode(e)) if WGS84.rejected(e.code, e.rejection()) => e.place(),
        other => panic!("{other:?}"),
    };
    assert_eq!(place(haus::from_str("{ value: BBox(LatLng(3, 4), LatLng(1, 2)) }")), "$.value");
    assert_eq!(place(haus::from_str("{ value: BBox(LatLng(3, 4), LatLng(-5, 2)) }")), "$.value");
    // The corners swapped, in JSON.
    let swapped: String = json
        .chars()
        .map(|c| match c {
            '1' => '3',
            '3' => '1',
            '2' => '4',
            '4' => '2',
            c => c,
        })
        .collect();
    assert_eq!(place(read(&swapped)), "$.value");
}

// ── the codecs inside another package's types (the codec closure) ──

const TRAVEL: &str = r#"{ trips: [{ fare: Money(12.50, EUR), area: BBox(LatLng(0, 170), LatLng(10, -170)), stops: [LatLng(-0, 0), LatLng(38.7223, -9.1393)], legs: [Walk, Ride { fare: Money(3.10, EUR), from: LatLng(38.7, -9.1), to: LatLng(38.8, -9.2) }, Tip(CHF)] }], traveller: { name: "Ada" }, budget: Money(100.00, USD) }"#;

/// `x` has the type `T` (a compile-time check of type identity).
fn is<T>(_: &T) {}

fn code(text: &str) -> CurrencyCode {
    text.parse().unwrap()
}

#[test]
fn the_crates_codecs_apply_inside_another_packages_types() {
    let travel: travel::Travel = haus::from_str(TRAVEL).unwrap();
    // In the application's own type.
    is::<IsoMoney>(&travel.budget);
    assert_eq!((travel.budget.amount.as_str(), travel.budget.currency), ("100.00", code("USD")));
    // In @haus-test/travel's types, which the application's code copies: fields, arrays, payloads.
    let trip: &travel::haus_test_travel::Trip = &travel.trips[0];
    is::<IsoMoney>(&trip.fare);
    is::<Bounds>(&trip.area);
    is::<Vec<Point>>(&trip.stops);
    assert_eq!(trip.fare.amount.as_str(), "12.50");
    assert!(trip.area.crosses_antimeridian());
    assert!(trip.stops[0].lat().is_sign_negative(), "-0 is kept");
    use travel::haus_test_travel::Leg;
    assert!(
        matches!(&trip.legs[1], Leg::Ride { fare, from, .. } if fare.amount.as_str() == "3.10" && from.lat() == 38.7)
    );
    assert!(matches!(&trip.legs[2], Leg::Tip(c) if *c == code("CHF")));
    // The package's types without the codecs' types are its crate's.
    is::<haus_test_travel::Traveller>(&travel.traveller);
    assert_eq!(travel::haus_test_travel::Trip::ID, "@haus-test/travel@1#Trip");

    // Encoded back to the same text.
    assert_eq!(haus::to_string(&travel).unwrap(), TRAVEL);
    let json = haus::json::to_string(&travel).unwrap();
    assert_eq!(haus::json::from_str::<travel::Travel>(&json).unwrap(), travel);
}

#[test]
fn the_rules_reject_inside_another_packages_types() {
    let place = |from: &str, to: &str| {
        let text = TRAVEL.replacen(from, to, 1);
        assert_ne!(text, TRAVEL, "{from}");
        match haus::from_str::<travel::Travel>(&text) {
            Err(haus::Error::Decode(e)) => {
                assert!([ISO, WGS84].iter().any(|r| r.rejected(e.code, e.rejection())), "{e:?}");
                e.place()
            }
            other => panic!("{to}: {other:?}"),
        }
    };
    // Rules are checked from the inside out (spec §13.4): the Currency's
    // rule rejects first, at its own place inside the Money.
    assert_eq!(place("Money(3.10, EUR)", "Money(3.10, Eur)"), "$.trips[0].legs[1].fare[1]");
    assert_eq!(place("Tip(CHF)", "Tip(CHFR)"), "$.trips[0].legs[2][0]");
    assert_eq!(place("LatLng(-0, 0)", "LatLng(-0, 181)"), "$.trips[0].stops[0]");
    assert_eq!(place("LatLng(38.8, -9.2)", "LatLng(NaN, -9.2)"), "$.trips[0].legs[1].to");
    assert_eq!(place("LatLng(10, -170)", "LatLng(-10, -170)"), "$.trips[0].area");
    assert_eq!(place("Money(100.00, USD)", "Money(100.00, US)"), "$.budget[1]");
    // In schema-based JSON too, at the place in the JSON.
    let json = haus::json::to_string(&haus::from_str::<travel::Travel>(TRAVEL).unwrap()).unwrap();
    let json_place = |from: &str, to: &str| {
        let text = json.replacen(from, to, 1);
        assert_ne!(text, json, "{from}");
        match haus::json::from_str::<travel::Travel>(&text) {
            Err(haus::Error::Decode(e)) => {
                assert!([ISO, WGS84].iter().any(|r| r.rejected(e.code, e.rejection())), "{e:?}");
                e.place()
            }
            other => panic!("{to}: {other:?}"),
        }
    };
    assert_eq!(json_place(r#"{"_tag":"USD"}"#, r#"{"_tag":"US"}"#), "$.budget.values[1]");
}
