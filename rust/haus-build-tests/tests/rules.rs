//! The official packages' rules (packages.md §6, in their schemas), checked
//! by the generated code before any codec, and their crates' codecs (spec
//! §13.4): `haus_money::MoneyCodec`, `haus_money::CurrencyCodec`,
//! `haus_geo::LatLngCodec` and `haus_geo::BBoxCodec`; and std/uuid's `haus::uuid::Uuid`.
//!
//! Every `ok` and `bad` example of the rules (rules.md §10) through the
//! codecs, a bad currency again with a looser codec and an ok box with a
//! reshaped one, and each through the check-only mode too (haus-fmt-schema's
//! `Schema::check_text`); and the codecs in an application
//! (travel.schema.haus) whose package (packages/travel) uses the official
//! packages: they apply inside that package's types too, and don't change
//! what the rules see.

/// travel.schema.haus with the crates' codecs (see build.rs).
mod travel {
    haus::include_schema!("travel");
}

/// looser.schema.haus with the money crate's codec for Money and [`LooseCurrency`] (see build.rs).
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

use haus::{Codec, Coded};
use haus_geo::{BBoxCodec, Bounds, LatLngCodec, Point};
use haus_money::{CurrencyCode, CurrencyCodec, MoneyCodec, MoneyValue};
use haus_schema::{Package, Schema, Sources};
use std::convert::Infallible;

/// An application's codec for `Currency` that accepts every value of its
/// shape: looser than its rule.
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
/// was decoded from.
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
/// (packages.md §7).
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

// ── the examples ──

/// A rule's example (spec/rules.md §10): `ok VALUE` or `bad VALUE`, of a type.
#[derive(Debug)]
struct Example {
    ok: bool,
    ty: String,
    value: String,
}

/// The examples of the rules of the schema `text`, in the order of the file.
fn examples(text: &str) -> Vec<Example> {
    let file = haus_schema::syntax::parse(text).expect("the schema parses");
    file.types
        .iter()
        .filter_map(|def| Some((def.name.as_str(), def.rule.as_deref()?)))
        .flat_map(|(ty, rule)| {
            rule.examples.iter().map(move |x| Example {
                ok: x.ok,
                ty: ty.to_owned(),
                value: haus::ser::write(&x.value),
            })
        })
        .collect()
}

/// The package whose types' rules an example is of.
#[derive(Debug, Clone, Copy)]
struct Of(&'static str);

const MONEY: Of = Of("@haus-fmt/money@1");
const GEO: Of = Of("@haus-fmt/geo@1");
const NET: Of = Of("@haus-fmt/net@1");

impl Of {
    /// Whether a bad example's error is right: `rule-rejected` by the rule
    /// of a type of this package (rules.md §10).
    fn rejected(self, code: haus::ErrorCode, rejection: Option<haus::Rejection>) -> bool {
        let of_package = |id: &str| id.strip_prefix(self.0).is_some_and(|ty| ty.starts_with('#'));
        code == haus::ErrorCode::RuleRejected && rejection.is_some_and(|r| of_package(r.type_id()))
    }
}

/// `text` decoded as the codec's base type (the schema, rules included), in
/// the one spelling of its type (spec §15).
fn normal<C: Codec>(text: &str) -> Result<String, String> {
    let base: C::Base = haus::from_str(text).map_err(|e| format!("the base type rejects it: {e}"))?;
    haus::to_string(&base).map_err(|e| e.to_string())
}

/// `text` decoded as the codec's type: the codec runs ([`Coded`], spec §13.4).
fn decode<C: Codec>(text: &str) -> Result<C::Target, haus::Error> {
    haus::from_str::<Coded<C>>(text).map(Coded::into_inner)
}

/// `text` decoded as the type of the codec `C`, whose rule is `Ru`: the
/// rule, then the codec, as generated code decodes a field of the type
/// (packages.md §7). For a type whose Rust type is an alias (`Currency`),
/// which can't check its rule itself: a field of it.
fn decode_ruled<C: Codec, Ru: haus::Ruled>(text: &str) -> Result<C::Target, haus::Error> {
    let limits = haus::Limits::default();
    Ok(haus::de::codec_ruled::<C, Ru>(&haus::parse_one(text)?, haus::Decoder::new(&limits))?)
}

/// Checks an example of a rule of `of` with the codec `C`, decoding the
/// value as its type with `decode` ([`decode`] or [`decode_ruled`]).
fn check<C: Codec>(of: Of, x: &Example, decode: fn(&str) -> Result<C::Target, haus::Error>) -> Result<(), String>
where
    C::Target: PartialEq + std::fmt::Debug,
{
    // What is rejected, the rule rejects, before the codec, as `rule-rejected`.
    match (x.ok, decode(&x.value)) {
        (false, Err(haus::Error::Decode(e))) if of.rejected(e.code, e.rejection()) => Ok(()),
        (false, Err(haus::Error::Decode(e))) => Err(format!("rejected with {:?} {:?}: {e}", e.code, e.rejection())),
        (false, Err(e)) => Err(format!("rejected with {:?}: {e}", e.code())),
        (false, Ok(v)) => Err(format!("accepted: {v:?}")),
        (true, Err(e)) => Err(format!("rejected: {e}")),
        (true, Ok(v)) => {
            let written = normal::<C>(&x.value)?;
            let encoded = haus::to_string(&C::encode(&v)).map_err(|e| e.to_string())?;
            // The codec changes no value: it writes what the schema alone decodes.
            if encoded != written {
                return Err(format!("encoded as {encoded}, but the schema alone writes {written}"));
            }
            // Decode, encode, decode is decode.
            let again = decode(&encoded).map_err(|e| format!("{encoded} doesn't decode again: {e}"))?;
            if again != v {
                return Err(format!("{encoded} decodes again as {again:?}, not {v:?}"));
            }
            Ok(())
        }
    }
}

/// A bad example of `Currency`, run again inside a `Money` with
/// [`LooseCurrency`] and the crate's codec for `Money`, inside an
/// application's type (looser.schema.haus): the rule is checked on the
/// values the schema decoded, so the value is still rejected (packages.md
/// §7), at the place of the `Currency` (`$.value[1]`).
fn check_looser(x: &Example) -> Result<(), String> {
    if x.ok || x.ty != "Currency" {
        return Ok(());
    }
    let currency = Some(haus_money::CURRENCY_ID);
    match haus::from_str::<looser::Root>(&format!("{{ value: Money(1, {}) }}", x.value)) {
        Err(haus::Error::Decode(e))
            if MONEY.rejected(e.code, e.rejection())
                && e.place() == "$.value[1]"
                && e.rejection().map(haus::Rejection::type_id) == currency =>
        {
            Ok(())
        }
        other => Err(format!("with a looser Currency codec: {other:?}")),
    }
}

/// An ok example of `BBox`, run again with [`WrappedLatLng`] inside an
/// application's type (reshaped.schema.haus): BBox's rule sees the values
/// the schema decoded (packages.md §7), so the value is still accepted, and
/// written back the same, in haus and in schema-based JSON.
fn check_reshaped(x: &Example) -> Result<(), String> {
    if !x.ok || x.ty != "BBox" {
        return Ok(());
    }
    let root: reshaped::Root = haus::from_str(&format!("{{ value: {} }}", x.value))
        .map_err(|e| format!("with a reshaped LatLng codec: {e}"))?;
    let want = format!("{{ value: {} }}", normal::<BBoxCodec>(&x.value)?);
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

/// An example through the check-only mode ([`Schema::check_text`], which
/// takes no codecs), with `package`: an ok example passes the check, and a
/// bad one fails it with one `rule-rejected`, at the place decoding gives,
/// with the same type (packages.md §6). Decoding at run time
/// ([`Schema::decode`]) writes an ok example back as the type writes it.
fn check_only(of: Of, package: Package, x: &Example) -> Result<(), String> {
    let app = format!("import {id} ({ty})\ntype Root = {{ value: {ty} }}", id = of.0, ty = x.ty);
    let sources = Sources::make("app.schema.haus", [("app.schema.haus", app.as_str())])
        .and_then(|s| s.with_packages([package]))
        .map_err(|e| e.to_string())?;
    let schema = Schema::compile(&sources).map_err(|e| e.to_string())?;
    let data = format!("{{ value: {} }}", x.value);
    let issues = schema.check_text("Root", &data);
    let decoded = schema.decode("Root", &haus::parse_one(&data).map_err(|e| e.to_string())?);
    match (x.ok, issues.as_slice(), decoded) {
        (true, [], Ok(decoded)) => schema.encode("Root", &decoded).map(drop).map_err(|e| e.to_string()),
        (false, [i], Err(e))
            if of.rejected(i.code, i.rejection())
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

/// `@haus-fmt/money`, its rules in its schema.
fn money() -> Package {
    Package::make(haus_money::MANIFEST, haus_money::SCHEMA).unwrap()
}

/// `@haus-fmt/geo`, its rules in its schema.
fn geo() -> Package {
    Package::make(haus_geo::MANIFEST, haus_geo::SCHEMA).unwrap()
}

/// `@haus-fmt/net`, its rules in its schema.
fn net() -> Package {
    Package::make(haus_net::MANIFEST, haus_net::SCHEMA).unwrap()
}

/// Runs `check` on every example of `schema`: how many ok and bad ones.
fn run(schema: &str, check: impl Fn(&Example) -> Result<(), String>) -> (usize, usize) {
    let examples = examples(schema);
    let failures: Vec<String> = examples
        .iter()
        .filter_map(|x| {
            check(x).err().map(|e| format!("{} {} {}: {e}", if x.ok { "ok" } else { "bad" }, x.ty, x.value))
        })
        .collect();
    assert!(failures.is_empty(), "{} of {} examples fail:\n{}", failures.len(), examples.len(), failures.join("\n"));
    let ok = examples.iter().filter(|x| x.ok).count();
    (ok, examples.len() - ok)
}

#[test]
fn the_money_examples() {
    let (ok, bad) = run(haus_money::SCHEMA, |x| {
        match x.ty.as_str() {
            "Currency" => check::<CurrencyCodec>(MONEY, x, decode::<CurrencyCodec>)
                .and_then(|()| check::<CurrencyCodec>(MONEY, x, decode_ruled::<CurrencyCodec, Rule>))
                // Inside a Money, through the crate's codec for Money.
                .and_then(|()| {
                    let money = Example { ok: x.ok, ty: "Money".into(), value: format!("Money(19.90, {})", x.value) };
                    check::<MoneyCodec>(MONEY, &money, decode::<MoneyCodec>)
                })
                .and_then(|()| check_looser(x)),
            other => Err(format!("no codec for {other}")),
        }
        .and_then(|()| check_only(MONEY, money(), x))
    });
    assert!(ok > 0 && bad > 0, "{ok} ok, {bad} bad");
}

/// The rule of `@haus-fmt/money@1#Currency`, as its crate's generated code checks it.
type Rule = haus_money::__haus_rules::Currency;

#[test]
fn a_value_decoded_as_a_codecs_type_runs_the_codec() {
    // Spec §13.4: decoding CHF as a Currency runs the codec for Currency; the generated type is the base.
    assert_eq!(decode::<CurrencyCodec>("CHF").unwrap(), code("CHF"));
    // The codec's base, `CurrencyCode`, checks the rule: `rule-rejected` with the type's id.
    let Err(haus::Error::Decode(e)) = haus::from_str::<Coded<CurrencyCodec>>("Bitcoin") else { panic!() };
    assert_eq!(e.code, haus::ErrorCode::RuleRejected);
    assert_eq!(e.rejection().unwrap().type_id(), haus_money::CURRENCY_ID);
    // Decoded as generated code decodes a Currency field, the rule rejects first.
    let e = decode_ruled::<CurrencyCodec, Rule>("Bitcoin").unwrap_err();
    assert_eq!(e.code(), Some(haus::ErrorCode::RuleRejected));
    // And so does the type without a codec, wherever it stands.
    let e = haus::from_str::<Vec<haus_money::Currency>>("[EUR, Bitcoin]").unwrap_err();
    assert_eq!(e.code(), Some(haus::ErrorCode::RuleRejected));
    // In schema-based JSON too.
    let json = haus::json::to_string(&Coded::<CurrencyCodec>(code("EUR"))).unwrap();
    assert_eq!(haus::json::from_str::<Coded<CurrencyCodec>>(&json).unwrap(), Coded(code("EUR")));
}

#[test]
fn a_rules_rejection_names_the_type() {
    // rules.md §9.5: rule-rejected, at the place of the type, with its id;
    // the message is the rule's.
    let Err(haus::Error::Decode(e)) = haus::from_str::<haus_money::Money>("Money(1, US)") else { panic!() };
    assert_eq!((e.code, e.place()), (haus::ErrorCode::RuleRejected, "$[1]".to_owned()));
    assert_eq!(e.rejection().expect("a rule's rejection").type_id(), haus_money::CURRENCY_ID);
    assert!(std::error::Error::source(&e).is_none(), "a rule has no cause");
    let reason = <Rule as haus::Ruled>::check(&haus::parse_one("US").unwrap(), &mut 0).unwrap_err();
    assert_eq!(e.reason, reason);
    assert_eq!(reason, "a currency is three capital letters A-Z, without payload");
    // The JSON form: the member type (spec §17).
    let json = e.to_json();
    assert!(json.contains(r#""type":"@haus-fmt/money@1#Currency","docs""#), "{json}");
    // Inside a Secret: invalid-secret, with nothing of the value, no type (spec §15).
    let Err(haus::Error::Decode(e)) = haus::from_str::<haus::Secret<haus_money::Money>>("Money(1, US)") else {
        panic!()
    };
    assert_eq!((e.code, e.rejection().is_none()), (haus::ErrorCode::InvalidSecret, true));
    assert!(!e.to_json().contains("Currency"), "{}", e.to_json());
    // Encoding a value the rule rejects: cannot-encode.
    let us = haus_money::Currency(haus::AnyTag::Bare(haus::Tag::new("US").unwrap()));
    let money = haus_money::Money(haus::Decimal::parse("1").unwrap(), us);
    assert_eq!(haus::to_string(&money).unwrap_err().code, haus::ErrorCode::CannotEncode);
    assert_eq!(haus::json::to_string(&money).unwrap_err().code, haus::ErrorCode::CannotEncode);
}

#[test]
fn the_geo_examples() {
    let (ok, bad) = run(haus_geo::SCHEMA, |x| {
        match x.ty.as_str() {
            "LatLng" => check::<LatLngCodec>(GEO, x, decode::<LatLngCodec>),
            "BBox" => check::<BBoxCodec>(GEO, x, decode::<BBoxCodec>).and_then(|()| check_reshaped(x)),
            other => Err(format!("no codec for {other}")),
        }
        .and_then(|()| check_only(GEO, geo(), x))
    });
    assert!(ok > 0 && bad > 0, "{ok} ok, {bad} bad");
}

/// `T`'s example `x` through the type generated for it: an ok one decodes
/// and is written back as it was, a bad one is `rule-rejected` by `T`'s rule
/// and can't be encoded either.
fn net_example<T: haus::Decode + haus::Encode + std::fmt::Debug>(id: &str, x: &Example) -> Result<(), String> {
    match (x.ok, haus::from_str::<T>(&x.value)) {
        (true, Ok(v)) => match haus::to_string(&v) {
            Ok(written) if written == x.value => Ok(()),
            other => Err(format!("written as {other:?}")),
        },
        (false, Err(haus::Error::Decode(e)))
            if NET.rejected(e.code, e.rejection()) && e.rejection().map(|r| r.type_id()) == Some(id) =>
        {
            Ok(())
        }
        (_, other) => Err(format!("{other:?}")),
    }
}

/// `@haus-fmt/net`: its types are strings in a tag, generated without
/// codecs; each checks its rule (an absolute URI, an email address, IP
/// addresses) on decoding and encoding.
#[test]
fn the_net_examples() {
    let (ok, bad) = run(haus_net::SCHEMA, |x| {
        match x.ty.as_str() {
            "Url" => net_example::<haus_net::Url>(haus_net::Url::ID, x),
            "HttpUrl" => net_example::<haus_net::HttpUrl>(haus_net::HttpUrl::ID, x),
            "Email" => net_example::<haus_net::Email>(haus_net::Email::ID, x),
            "Ipv4" => net_example::<haus_net::Ipv4>(haus_net::Ipv4::ID, x),
            "Ipv6" => net_example::<haus_net::Ipv6>(haus_net::Ipv6::ID, x),
            "Ip" => net_example::<haus_net::Ip>(haus_net::Ip::ID, x),
            other => Err(format!("no type {other}")),
        }
        .and_then(|()| check_only(NET, net(), x))
    });
    assert!(ok > 0 && bad > 0, "{ok} ok, {bad} bad");
    // Encoding a value the rule rejects: cannot-encode, in haus and in JSON.
    let url = haus_net::Url("example.org".to_owned());
    assert_eq!(haus::to_string(&url).unwrap_err().code, haus::ErrorCode::CannotEncode);
    assert_eq!(haus::json::to_string(&url).unwrap_err().code, haus::ErrorCode::CannotEncode);
    let http = haus_net::HttpUrl("http:bla".to_owned());
    assert_eq!(haus::to_string(&http).unwrap_err().code, haus::ErrorCode::CannotEncode);
    assert_eq!(haus::json::to_string(&http).unwrap_err().code, haus::ErrorCode::CannotEncode);
}

/// std/uuid (spec §13.2): `haus::uuid::Uuid`, generated from its schema,
/// checks its rule as any generated type does.
#[test]
fn the_std_uuid_examples() {
    let (ok, bad) = run(haus_schema::std_module("std/uuid").unwrap(), |x| {
        match (x.ok, haus::from_str::<haus::uuid::Uuid>(&x.value)) {
            (true, Ok(uuid)) => match haus::to_string(&uuid) {
                Ok(written) if written == x.value => Ok(()),
                other => Err(format!("written as {other:?}")),
            },
            (false, Err(haus::Error::Decode(e)))
                if e.code == haus::ErrorCode::RuleRejected
                    && e.rejection().map(|r| r.type_id()) == Some(haus::uuid::Uuid::ID) =>
            {
                Ok(())
            }
            (_, other) => Err(format!("{other:?}")),
        }
    });
    assert!(ok > 0 && bad > 0, "{ok} ok, {bad} bad");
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
        Err(haus::Error::Decode(e)) if GEO.rejected(e.code, e.rejection()) => e.place(),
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
    is::<MoneyValue>(&travel.budget);
    assert_eq!((travel.budget.amount.as_str(), travel.budget.currency), ("100.00", code("USD")));
    // In @haus-test/travel's types, which the application's code copies: fields, arrays, payloads.
    let trip: &travel::haus_test_travel::Trip = &travel.trips[0];
    is::<MoneyValue>(&trip.fare);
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
                assert!([MONEY, GEO].iter().any(|r| r.rejected(e.code, e.rejection())), "{e:?}");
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
                assert!([MONEY, GEO].iter().any(|r| r.rejected(e.code, e.rejection())), "{e:?}");
                e.place()
            }
            other => panic!("{to}: {other:?}"),
        }
    };
    assert_eq!(json_place(r#"{"_tag":"USD"}"#, r#"{"_tag":"US"}"#), "$.budget.values[1]");
}
