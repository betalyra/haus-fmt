//! Writing Rust values as schema-based JSON (spec §16.3): [`ToJson`] for the
//! prelude types, and the helpers that generated code calls.
//!
//! The text limit is counted here on the haus value, as encoding to haus
//! counts it (spec §7.2, §15): its strings, keys, tags, numbers and brackets
//! as the canonical form writes them. The JSON itself has no limit (spec §16).

use super::{Json, JsonNumber, JsonObject, ToJson, base64};
use crate::de::{AnyTag, Bytes, Decimal, Int, Unknown};
use crate::scan::quoted_length;
use crate::ser::{apart, check_number};
use crate::value::{hex_length, key_length};
use crate::{Codec, Encode, EncodeError, Encoder, ErrorCode, Ruled, Secret, Segment, Value};
use std::collections::BTreeMap;

type R = Result<Json, EncodeError>;

fn member(name: &str, json: Json) -> (String, Json) {
    (name.to_owned(), json)
}

/// An object from fields in order, leaving out missing optional ones: a
/// record, encoded inside it.
pub fn object<'k, const N: usize>(e: Encoder, fields: impl FnOnce(Encoder) -> [(&'k str, Option<R>); N]) -> R {
    let inner = e.record_level()?;
    let members = fields(inner)
        .into_iter()
        .filter_map(|(k, v)| Some(v?.map(|v| member(k, v)).map_err(|e| e.within(Segment::Field(k.to_owned())))))
        .collect::<Result<Vec<_>, _>>()?;
    count_record(e, members.iter().map(|(k, _)| k.as_str()))?;
    Ok(Json::object(members)?)
}

/// The brackets, commas and keys of a record whose fields were counted.
fn count_record<'k>(e: Encoder, keys: impl ExactSizeIterator<Item = &'k str>) -> Result<(), EncodeError> {
    e.brackets(keys.len())?;
    e.count(keys.map(|k| key_length(k) + 1).sum())?;
    e.made_record();
    Ok(())
}

/// A case with a record payload: `{"_tag": "Circle", "r": 1.5}`.
pub fn tagged_object<'k, const N: usize>(
    tag: &str,
    e: Encoder,
    fields: impl FnOnce(Encoder) -> [(&'k str, Option<R>); N],
) -> R {
    let mut json = object(e, fields)?;
    e.tag_name(tag)?;
    if let Json::Object(members) = &mut json {
        return Ok(with_tag(tag, std::mem::take(members))?);
    }
    Ok(json)
}

/// A record case whose record is a named type (spec §15: `Box BoxRec`): the
/// record's members beside `"_tag"`, `{"_tag": "Box", "w": 1}`, as for `Box {
/// w: Int32 }`. `record` is the record written with `e`, the tag's encoder.
pub fn record_case(tag: &str, e: Encoder, record: R) -> R {
    e.tag_name(tag)?;
    match &mut record? {
        Json::Object(members) => Ok(with_tag(tag, std::mem::take(members))?),
        other => Err(EncodeError::new(
            ErrorCode::CannotEncode,
            format!(
                "{} takes a record, whose JSON is an object; found {}",
                crate::scan::shown(tag),
                super::de::describe(other)
            ),
        )),
    }
}

/// `{"_tag": tag}` and `members`: none of them may be named `_tag`.
fn with_tag(tag: &str, members: JsonObject) -> Result<Json, crate::ValueError> {
    Json::object([member("_tag", Json::String(tag.to_owned()))].into_iter().chain(members))
}

/// A case with `N` positional values: `{"_tag": "Empty"}`, `{"_tag": "Wrap",
/// "value": 3}`, `{"_tag": "Point", "values": [1, 2]}`. The values are
/// encoded inside the payload, a level of the haus value. An error is at
/// its place in the haus value (`$[1]`, spec §15), as when encoding to haus.
pub fn tagged<const N: usize>(tag: &str, e: Encoder, values: impl FnOnce(Encoder) -> [R; N]) -> R {
    e.tag_name(tag)?;
    let tag_member = member("_tag", Json::String(tag.to_owned()));
    if N == 0 {
        return Ok(Json::Object(JsonObject::from_unique(vec![tag_member])));
    }
    let values = values(if N == 1 { e.payload()? } else { e.nested()? });
    e.parentheses(N)?;
    let mut values = values
        .into_iter()
        .enumerate()
        .map(|(i, v)| v.map_err(|e| e.within(Segment::Index(i)).within(Segment::Tag(tag.to_owned()))));
    Ok(Json::Object(JsonObject::from_unique(match N {
        1 => vec![tag_member, member("value", values.next().unwrap_or(Ok(Json::Null))?)],
        _ => vec![tag_member, member("values", Json::Array(values.collect::<Result<_, _>>()?))],
    })))
}

/// A closed variant whose tags have no payload: the tag as a string.
pub fn tag_name(tag: &str, e: Encoder) -> R {
    e.tag_name(tag)?;
    Ok(Json::String(tag.to_owned()))
}

/// A case whose record payload has a field named `_tag` or `_args` (`field`):
/// it has no schema-based form (spec §16.3).
pub fn no_json_form(tag: &str, field: &str) -> R {
    Err(EncodeError::new(ErrorCode::NoJsonForm, no_json_form_reason(tag, field)))
}

pub(crate) fn no_json_form_reason(tag: &str, field: &str) -> String {
    let tag = crate::scan::shown(tag);
    format!("{tag} has a field named {field}, so it has no schema-based JSON form")
}

/// An unknown value: `{"_tag": "Hexagon"}`, with `"_args"`, the arguments'
/// self-describing values (without the envelope), if it has any (spec §16.3).
pub fn unknown(u: &Unknown, e: Encoder) -> R {
    e.check_unknown(u)?;
    let tag = member("_tag", Json::String(u.tag.to_string()));
    if u.args.is_empty() {
        return Ok(Json::Object(JsonObject::from_unique(vec![tag])));
    }
    let args = u.args.iter().map(super::haus_json::to_value).collect();
    Ok(Json::Object(JsonObject::from_unique(vec![tag, member("_args", Json::Array(args))])))
}

pub fn array<T>(items: &[T], e: Encoder, f: impl Fn(&T, Encoder) -> R) -> R {
    let inner = e.nested()?;
    e.brackets(items.len())?;
    items
        .iter()
        .enumerate()
        .map(|(i, x)| f(x, inner).map_err(|e| e.within(Segment::Index(i))))
        .collect::<Result<_, _>>()
        .map(Json::Array)
}

pub fn map<T>(m: &BTreeMap<String, T>, e: Encoder, f: impl Fn(&T, Encoder) -> R) -> R {
    let inner = e.record_level()?;
    let members = m
        .iter()
        .map(|(k, v)| Ok((k.clone(), f(v, inner).map_err(|e| e.within(Segment::Field(k.clone())))?)))
        .collect::<Result<_, EncodeError>>()?;
    count_record(e, m.keys().map(String::as_str))?;
    Ok(Json::Object(JsonObject::from_unique(members)))
}

/// `Maybe a`: `null` or `a`, when `a`'s JSON can't be `null` (`nullable` is
/// false); otherwise `{"_tag": "None"}` or `{"_tag": "Some", "value": …}`.
/// `Some` is a level of the haus value either way, and an error in `a` is at
/// its place in the haus value (`$[0]`), also where the JSON has no `Some`.
pub fn maybe<T>(m: &Option<T>, e: Encoder, nullable: bool, f: impl FnOnce(&T, Encoder) -> R) -> R {
    match (nullable, m) {
        (false, None) => e.tag("None").map(|_| Json::Null),
        (false, Some(x)) => {
            let inside = |e: EncodeError| e.within(Segment::Index(0)).within(Segment::Tag("Some".to_owned()));
            let json = f(x, e.payload()?).map_err(inside)?;
            e.parentheses(1)?;
            e.tag("Some")?;
            Ok(json)
        }
        (true, None) => tagged("None", e, |_| []),
        (true, Some(x)) => tagged("Some", e, |e| [f(x, e)]),
    }
}

pub fn result<A, E>(
    r: &Result<A, E>,
    e: Encoder,
    ok: impl FnOnce(&A, Encoder) -> R,
    err: impl FnOnce(&E, Encoder) -> R,
) -> R {
    match r {
        Ok(x) => tagged("Ok", e, |e| [ok(x, e)]),
        Err(x) => tagged("Err", e, |e| [err(x, e)]),
    }
}

/// `Secret a`: refused unless the encoder reveals secrets (`cannot-encode`,
/// at the secret, spec §15); revealed, the value in full, and an error says
/// only that it isn't a valid `what`, never where in it.
pub fn secret<T>(s: &Secret<T>, e: Encoder, what: &str, f: impl FnOnce(&T, Encoder) -> R) -> R {
    match e.reveals_secrets() {
        true => f(s.expose(), e).map_err(|_| crate::ser::invalid_secret(what)),
        false => Err(crate::ser::refused_secret(what)),
    }
}

/// A type with a codec: back to its base type, then written.
pub fn codec<C: Codec>(x: &C::Target, e: Encoder) -> R
where
    C::Base: ToJson,
{
    apart(|| C::encode(x)).to_json_with(e)
}

/// A value `x` of a type with the rule `Ru` (rules.md §9.1): the
/// rule decides on the haus value `x` encodes to, and a value it rejects is
/// `cannot-encode`, at the place of the type; then `x` is written. Only what
/// is written counts against the text limit, not the value checked.
pub fn ruled<Ru: Ruled, T: Encode + ToJson + ?Sized>(x: &T, e: Encoder) -> R {
    let checked = match e.checks_rules() {
        true => apart(|| crate::ser::ruled::<Ru>(x.encode_with(e)?, e)).map(|_| e.without_rules())?,
        false => e,
    };
    x.to_json_with(checked)
}

/// The encoder to write a value `x` of a type with a rule with, once its
/// rules are checked: encoding `x` checks its own and every one inside it
/// (rules.md §9.1), so the encoder then checks none again, and a value
/// with rules nested in it is encoded once, not once for each rule around
/// it (spec §7, `limits.work.proportional`).
pub fn rules_checked<T: Encode + ?Sized>(x: &T, e: Encoder) -> Result<Encoder, EncodeError> {
    match e.checks_rules() {
        true => apart(|| x.encode_with(e)).map(|_| e.without_rules()),
        false => Ok(e),
    }
}

/// A type with the rule `Ru` and the codec `C`: back to its base
/// type, checked by the rule, then written.
pub fn codec_ruled<C: Codec, Ru: Ruled>(x: &C::Target, e: Encoder) -> R
where
    C::Base: ToJson,
{
    ruled::<Ru, _>(&apart(|| C::encode(x)), e)
}

impl<T: ToJson + ?Sized> ToJson for &T {
    const NULLABLE: bool = T::NULLABLE;
    fn to_json_with(&self, e: Encoder) -> R {
        (**self).to_json_with(e)
    }
}
impl<T: ToJson> ToJson for Box<T> {
    const NULLABLE: bool = T::NULLABLE;
    fn to_json_with(&self, e: Encoder) -> R {
        (**self).to_json_with(e)
    }
}
impl<T: ToJson> ToJson for Secret<T> {
    const NULLABLE: bool = T::NULLABLE;
    fn to_json_with(&self, e: Encoder) -> R {
        secret(self, e, "Secret", T::to_json_with)
    }
}
impl<T: ToJson> ToJson for Vec<T> {
    fn to_json_with(&self, e: Encoder) -> R {
        array(self, e, T::to_json_with)
    }
}
impl<T: ToJson> ToJson for [T] {
    fn to_json_with(&self, e: Encoder) -> R {
        array(self, e, T::to_json_with)
    }
}
impl<T: ToJson> ToJson for BTreeMap<String, T> {
    fn to_json_with(&self, e: Encoder) -> R {
        map(self, e, T::to_json_with)
    }
}
impl<T: ToJson> ToJson for Option<T> {
    const NULLABLE: bool = !T::NULLABLE;
    fn to_json_with(&self, e: Encoder) -> R {
        maybe(self, e, T::NULLABLE, T::to_json_with)
    }
}
impl<A: ToJson, E: ToJson> ToJson for Result<A, E> {
    fn to_json_with(&self, e: Encoder) -> R {
        result(self, e, A::to_json_with, E::to_json_with)
    }
}

/// `Any`: its self-describing value (spec §16.2), without the envelope, if
/// it nests within the depth limit here.
impl ToJson for Value {
    fn to_json_with(&self, e: Encoder) -> R {
        e.check(self)?;
        if matches!(self, Value::Record(_)) {
            e.made_record();
        }
        Ok(super::haus_json::to_value(self))
    }
}
impl ToJson for Unknown {
    fn to_json_with(&self, e: Encoder) -> R {
        unknown(self, e)
    }
}
impl ToJson for AnyTag {
    fn to_json_with(&self, e: Encoder) -> R {
        match self {
            AnyTag::Bare(tag) => unknown(&Unknown::new(tag.clone(), vec![]), e),
            AnyTag::Other(u) => unknown(u, e),
        }
    }
}
impl ToJson for String {
    fn to_json_with(&self, e: Encoder) -> R {
        self.as_str().to_json_with(e)
    }
}
impl ToJson for str {
    fn to_json_with(&self, e: Encoder) -> R {
        e.count(quoted_length(self))?;
        Ok(Json::String(self.to_owned()))
    }
}
/// `Bytes`: base64 with padding (RFC 4648 §4).
impl ToJson for Bytes {
    fn to_json_with(&self, e: Encoder) -> R {
        e.count(hex_length(&self.0))?;
        Ok(Json::String(base64::encode(&self.0)))
    }
}
impl ToJson for bool {
    fn to_json_with(&self, e: Encoder) -> R {
        e.tag(if *self { "True" } else { "False" })?;
        Ok(Json::Bool(*self))
    }
}
macro_rules! numbers {
    ($($t:ty),*) => {$(
        impl ToJson for $t {
            fn to_json_with(&self, e: Encoder) -> R {
                let n = JsonNumber::from(*self);
                e.count(n.len() as u64)?;
                Ok(Json::Number(n))
            }
        }
    )*};
}
numbers!(i8, i16, i32, u8, u16, u32);
/// `Int64` and `UInt64` are strings: many JSON parsers round integers beyond 2⁵³.
macro_rules! strings {
    ($($t:ty),*) => {$(
        impl ToJson for $t {
            fn to_json_with(&self, e: Encoder) -> R {
                let n = self.to_string();
                e.count(n.len() as u64)?;
                Ok(Json::String(n))
            }
        }
    )*};
}
strings!(i64, u64);
/// `Int`: a string, the decimal integer, within the number limit.
impl ToJson for Int {
    fn to_json_with(&self, e: Encoder) -> R {
        check_number(&self.0, e.limits())?;
        e.count(self.0.len() as u64)?;
        Ok(Json::String(self.as_str().to_owned()))
    }
}
/// `Decimal`: a string, the normalized literal (`"19.90"`).
impl ToJson for Decimal {
    fn to_json_with(&self, e: Encoder) -> R {
        check_number(&self.0, e.limits())?;
        e.count(self.0.len() as u64)?;
        Ok(Json::String(self.as_str().to_owned()))
    }
}
/// Floats in the spelling of spec §15, or `"NaN"`, `"Infinity"`, `"-Infinity"`.
macro_rules! floats {
    ($($t:ty),*) => {$(
        impl ToJson for $t {
            fn to_json_with(&self, e: Encoder) -> R {
                // The tag `NegInfinity` is `"-Infinity"` in JSON.
                let special = |tag, text: &str| e.tag(tag).map(|_| Json::String(text.into()));
                match self {
                    x if x.is_nan() => special("NaN", "NaN"),
                    x if x.is_infinite() && *x > 0.0 => special("Infinity", "Infinity"),
                    x if x.is_infinite() => special("NegInfinity", "-Infinity"),
                    x => {
                        let n = crate::float::text(*x);
                        e.count(n.len() as u64)?;
                        Ok(Json::Number(JsonNumber::from_valid(n)))
                    }
                }
            }
        }
    )*};
}
floats!(f32, f64);
/// std/time: the string as written, checked as the haus value
/// `Date("…")`: the tag, and the string inside its payload.
macro_rules! times {
    ($($name:ident),*) => {$(
        impl ToJson for crate::time::$name {
            fn to_json_with(&self, e: Encoder) -> R {
                let json = self.as_str().to_json_with(e.payload()?)?;
                e.parentheses(1)?;
                e.tag(stringify!($name))?;
                Ok(json)
            }
        }
    )*};
}
times!(Date, Time, DateTime, Instant, ZonedDateTime, Duration, YearMonth, TimeZone);
