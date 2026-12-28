//! Encoding Rust values as haus: the [`Encode`] trait, and the compact and
//! minimised writers (spec §11: one value per line), which can't fail.

use crate::de::{AnyTag, Bytes, Decimal, Int, Unknown};
use crate::scan::{Special, is_ident, next_special, quoted_length};
use crate::value::{self, args_depth, hex_length, key_length, try_parts};
use crate::{
    ByteString, Codec, EncodeError, ErrorCode as Code, Limits, List, Number, Record, Ruled, Secret, Segment, Tag, Text,
    Value,
};
use std::cell::Cell;
use std::collections::BTreeMap;
use std::convert::Infallible;
use std::io;
use std::sync::atomic::{AtomicU64, Ordering};

/// A Rust type that encodes to a haus value.
///
/// Encoding builds the value and checks it as the constructors of
/// [`Value`] do, with the limits of an [`Encoder`] (spec §7, §9.8): the
/// nesting depth before each container, so that a value nested deeper than
/// the limit fails with `nesting-too-deep` instead of recursing on, and
/// every number and tag in it. It also counts the characters the value is
/// written with against the text limit ([`Limits::max_text_length`], 16 Mi
/// by default), so that a value whose parts are shared (an `Rc` reached many
/// times, a DAG) fails with `text-too-long` instead of expanding without
/// bound (spec §7.2). A [`Secret`] is refused (`cannot-encode`, at the secret) unless the encoder
/// reveals secrets ([`Encoder::reveal_secrets`], spec §15).
pub trait Encode {
    /// The haus value, checked with `e`'s limits, at `e`'s depth.
    fn encode_with(&self, e: Encoder) -> R;

    /// The haus value, checked with the default limits; secrets refused.
    fn encode(&self) -> R {
        self.encode_with(Encoder::default())
    }

    /// The [`Value`] itself, if this is one: the writers write it as it is,
    /// instead of encoding a copy of it first.
    #[doc(hidden)]
    fn as_value(&self) -> Option<&Value> {
        None
    }
}

type R = Result<Value, EncodeError>;

/// Where a value is encoded: the limits of the reader it is for, how many
/// containers (records, arrays, payloads) it is inside, counted as the
/// writer counts them, and whether secrets are written. Encoding a container
/// takes [`Encoder::nested`].
///
/// The characters of every value made, as the canonical form writes it, count
/// against the text limit ([`Limits::max_text_length`], spec §7.2, §9.8) of
/// the encoding the encoder belongs to, which [`Encoder::new`] starts: the
/// encoders made from it by [`Encoder::nested`] share the count. The count is kept per thread, for the encoding that
/// counted last: start another encoding in the middle of one (a hand-written
/// [`Encode`] that calls [`Encode::encode`] instead of passing its encoder
/// on) and the outer one counts again from 0 when it continues.
///
/// ```
/// let key = haus::Secret::new("sk-123".to_owned());
/// assert_eq!(haus::to_string(&key).unwrap_err().code, haus::ErrorCode::CannotEncode);
/// let revealed = haus::Encode::encode_with(&key, haus::Encoder::default().reveal_secrets()).unwrap();
/// assert_eq!(haus::ser::write(&revealed), r#""sk-123""#);
/// ```
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Encoder {
    limits: Limits,
    depth: usize,
    /// The value is a tag's only payload: a record here is written
    /// `Tag { … }`, inside the payload's level rather than one more (§7).
    payload: bool,
    /// Secrets are written in full (spec §15, `revealSecrets`).
    reveal: bool,
    /// Rules are checked ([`ruled`]): not when a decoder encodes a
    /// value whose rules it checked as it decoded it.
    rules: bool,
    budget: Budget,
}

impl Default for Encoder {
    /// At the top, for a reader with the default limits; secrets refused.
    fn default() -> Encoder {
        Encoder::new(&Limits::default())
    }
}

/// The budget of one encoding: its id, and the most characters it may write.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct Budget {
    id: u64,
    max: u64,
}

/// Ids of encodings, unique in the process.
static ENCODINGS: AtomicU64 = AtomicU64::new(1);

thread_local! {
    /// The encoding that wrote last on this thread, its characters, and
    /// whether the last value it made is a record (see [`Encoder::made_record`]).
    static WRITTEN: Cell<(u64, u64, bool)> = const { Cell::new((0, 0, false)) };
}

impl Budget {
    /// No budget: the characters are not counted (no encoding has the id 0).
    const UNCOUNTED: Budget = Budget { id: 0, max: u64::MAX };

    /// A new encoding within the text limit, less the comma and the line
    /// break a value's length counts (spec §7.2).
    fn new(limits: &Limits) -> Budget {
        let max = (limits.max_text_length as u64).saturating_sub(2);
        Budget { id: ENCODINGS.fetch_add(1, Ordering::Relaxed), max }
    }

    /// Whether `n` more characters fit.
    fn take(self, n: u64) -> bool {
        if self.id == Budget::UNCOUNTED.id {
            return true;
        }
        let written = WRITTEN.with(|cell| {
            let (id, written, _) = cell.get();
            let written = if id == self.id { written } else { 0 }.saturating_add(n);
            cell.set((self.id, written, false));
            written
        });
        written <= self.max
    }
}

/// Runs `f`, which may start encodings of its own (a codec's code), or make
/// values that aren't written: they don't count in the encoding around it,
/// whose count goes on from where it was.
pub(crate) fn apart<T>(f: impl FnOnce() -> T) -> T {
    let around = WRITTEN.get();
    let out = f();
    WRITTEN.set(around);
    out
}

impl Encoder {
    /// At the top, for a reader with `limits`, starting an encoding that may
    /// write at most `limits.max_text_length` characters. Secrets are refused.
    pub fn new(limits: &Limits) -> Encoder {
        Encoder { limits: *limits, depth: 0, payload: false, reveal: false, rules: true, budget: Budget::new(limits) }
    }

    /// An encoder at the top for a reader with `limits`, which counts no
    /// characters against the text limit: for the parts of the value a decoder
    /// hands a rule ([`crate::de::ruled_value`]), each built from parts it
    /// decoded, so that building them takes no budget of its own (a
    /// [`Budget::new`] for each part would be a step on a counter shared by
    /// every thread). Secrets are refused.
    pub(crate) fn uncounted(limits: &Limits) -> Encoder {
        Encoder { limits: *limits, depth: 0, payload: false, reveal: false, rules: true, budget: Budget::UNCOUNTED }
    }

    /// The same encoder, checking no rule: for the value a decoder
    /// hands a rule ([`crate::de::ruled`]), whose parts' rules it checked,
    /// and for writing the JSON of a value whose rules were checked
    /// ([`crate::json::ser::rules_checked`]).
    pub(crate) fn without_rules(self) -> Encoder {
        Encoder { rules: false, ..self }
    }

    /// Whether rules are checked: not for the parts of a value whose rules
    /// were checked already.
    pub(crate) fn checks_rules(&self) -> bool {
        self.rules
    }

    /// The same encoder, writing every secret in full (spec §15,
    /// `revealSecrets`): the value it builds is then ordinary data, and its
    /// canonical form and hash include the secrets. Off by default, so that
    /// a secret leaves the program only by the program's choice; a program
    /// that saves a document with a secret again (a configuration file) sets it.
    pub fn reveal_secrets(self) -> Encoder {
        Encoder { reveal: true, ..self }
    }

    /// Whether secrets are written ([`Encoder::reveal_secrets`]).
    pub fn reveals_secrets(&self) -> bool {
        self.reveal
    }

    /// The same encoder at the top, starting an encoding of its own: for
    /// each top-level value, which the text limit counts on its own (spec §7.2).
    pub(crate) fn restarted(self) -> Encoder {
        Encoder { depth: 0, payload: false, budget: Budget::new(&self.limits), ..self }
    }

    /// `n` more characters of the value written, as the canonical form writes
    /// it (spec §12): `text-too-long` beyond the text limit. An encoder that
    /// uses none of the [`Encoder`]'s methods to make a value (a `ToJson`
    /// for a number, say) counts its characters here.
    pub fn count(&self, n: u64) -> Result<(), EncodeError> {
        supported(&self.limits)?;
        match self.budget.take(n) {
            true => Ok(()),
            false => Err(value::too_long(&self.limits).into()),
        }
    }

    /// The value just counted is a record: as a tag's only payload it is
    /// written without parentheses. For the JSON encoders, whose values
    /// don't say what haus values they stand for.
    pub(crate) fn made_record(&self) {
        let (id, written, _) = WRITTEN.get();
        WRITTEN.set((id, written, true));
    }

    /// The parentheses around the payload of a tag whose values, `n` of
    /// them, were just counted.
    pub(crate) fn parentheses(&self, n: usize) -> Result<(), EncodeError> {
        match n == 1 && WRITTEN.get().2 {
            true => Ok(()),
            false => self.brackets(n),
        }
    }

    /// The brackets of a container and the commas between its `n` parts.
    pub(crate) fn brackets(&self, n: usize) -> Result<(), EncodeError> {
        self.count(2 + n.saturating_sub(1) as u64)
    }

    pub fn limits(&self) -> &Limits {
        &self.limits
    }

    /// How many containers the value is inside.
    pub fn depth(&self) -> usize {
        self.depth
    }

    /// Inside one more container, if the depth limit allows it. Fails too
    /// if the limit is more than [`crate::MAX_SUPPORTED_DEPTH`].
    pub fn nested(self) -> Result<Encoder, EncodeError> {
        let depth = open(&self.limits, self.depth)?;
        Ok(Encoder { depth, payload: false, ..self })
    }

    /// Inside a tag's only payload: like [`Encoder::nested`], but a record
    /// right inside takes no level of its own (`Tag { … }`).
    pub(crate) fn payload(self) -> Result<Encoder, EncodeError> {
        self.nested().map(|e| Encoder { payload: true, ..e })
    }

    /// Inside a record or map: one more level, unless the record is a tag's
    /// only payload and so shares its level.
    pub(crate) fn record_level(self) -> Result<Encoder, EncodeError> {
        match self.payload {
            true => Ok(Encoder { payload: false, ..self }),
            false => self.nested(),
        }
    }

    /// A number literal, normalized (`1E+05` is `1e5`), if it is one
    /// (`invalid-number`) within the number limits.
    pub fn number(self, literal: &str) -> R {
        // The text limit is that of the whole value, counted below.
        self.number_value(Number::with_limits(literal, &Limits { max_text_length: usize::MAX, ..self.limits })?)
    }

    /// A number, if it is within the number limits.
    pub(crate) fn number_value(self, n: Number) -> R {
        check_number(&n, &self.limits)?;
        self.count(n.len() as u64)?;
        Ok(Value::Number(n))
    }

    /// A tag without a payload: `None`, `Circle`, if it is a tag name.
    pub fn tag(self, tag: &str) -> R {
        self.tag_name(tag).map(Value::from)
    }

    /// The tag `name` of a variant, if it is a tag name (spec §4).
    pub(crate) fn tag_name(self, name: &str) -> Result<Tag, EncodeError> {
        self.count(name.len() as u64)?;
        Ok(Tag::with_limits(name, &value::any())?)
    }

    /// A string.
    pub fn string(self, s: &str) -> R {
        self.count(quoted_length(s))?;
        Ok(Value::String(Text::from_checked(s.to_owned())))
    }

    /// A byte string.
    pub fn bytes(self, b: &[u8]) -> R {
        self.count(hex_length(b))?;
        Ok(Value::Bytes(ByteString::from_checked(b.to_vec())))
    }

    /// A [`Value`] that exists (an `Any`), if it nests within the depth
    /// limit here and its numbers are within the number limits (spec §15),
    /// counted with its length: it can have been built with larger ones.
    pub fn value(self, v: &Value) -> R {
        self.check(v)?;
        Ok(v.clone())
    }

    /// Whether `v` nests within the depth limit here, as [`Encoder::value`]
    /// checks it, without copying it.
    pub fn check(self, v: &Value) -> Result<(), EncodeError> {
        // A record that is a tag's only payload shares the payload's level.
        let at = match (self.payload, v) {
            (true, Value::Record(_)) => self.depth - 1,
            _ => self.depth,
        };
        self.fits(at, v.depth())?;
        self.count(v.written())?;
        self.numbers(vec![v])
    }

    /// Whether the numbers in `values` are within the number limits. After
    /// their length is counted, which bounds how many there are: a value can
    /// hold the same part many times.
    fn numbers(self, mut values: Vec<&Value>) -> Result<(), EncodeError> {
        if self.limits.max_number_length == usize::MAX && self.limits.max_exponent == u64::MAX {
            return Ok(());
        }
        // A list of what is left rather than recursion, for any depth.
        while let Some(v) = values.pop() {
            match v {
                Value::Number(n) => check_number(n, &self.limits)?,
                Value::Array(items) | Value::Variant { args: items, .. } => values.extend(items.as_slice()),
                Value::Record(r) => values.extend(r.values()),
                Value::String(_) | Value::Bytes(_) => {}
            }
        }
        Ok(())
    }

    /// Whether a value `depth` levels deep fits inside `at` containers.
    fn fits(self, at: usize, depth: usize) -> Result<(), EncodeError> {
        supported(&self.limits)?;
        match at + depth > self.limits.max_depth {
            true => Err(nesting_too_deep(&self.limits)),
            false => Ok(()),
        }
    }

    /// Whether the unknown variant `u` (its tag and arguments) fits here.
    pub(crate) fn check_unknown(self, u: &Unknown) -> Result<(), EncodeError> {
        self.fits(self.depth, args_depth(&u.args))?;
        self.count(u.tag.len() as u64 + u.args.iter().map(Value::written).sum::<u64>())?;
        self.numbers(u.args.iter().collect())?;
        match u.args.as_slice() {
            // `Tag { … }` and a bare tag have no parentheses.
            [] | [Value::Record(_)] => Ok(()),
            args => self.brackets(args.len()),
        }
    }
}

/// The depth inside one more container, after `depth`, if `limits` allow it.
pub(crate) fn open(limits: &Limits, depth: usize) -> Result<usize, EncodeError> {
    supported(limits)?;
    match depth >= limits.max_depth {
        true => Err(nesting_too_deep(limits)),
        false => Ok(depth + 1),
    }
}

fn nesting_too_deep(limits: &Limits) -> EncodeError {
    EncodeError::new(Code::NestingTooDeep, format!("nesting deeper than {} levels", limits.max_depth))
}

/// Whether this binding supports `limits` (spec §7): an error naming
/// [`crate::MAX_SUPPORTED_DEPTH`] if the depth limit is above it.
pub(crate) fn supported(limits: &Limits) -> Result<(), EncodeError> {
    limits.unsupported().map_or(Ok(()), |reason| Err(EncodeError::new(Code::UnsupportedDepth, reason)))
}

/// A case with `N` positional values: `Empty`, `Wrap(3)`, `Point(1, 2)`.
/// The values are encoded inside the payload, which is a level of its own.
pub fn tagged<const N: usize>(tag: &str, e: Encoder, values: impl FnOnce(Encoder) -> [R; N]) -> R {
    if N == 0 {
        return e.tag(tag);
    }
    let tag = e.tag_name(tag)?;
    let inner = if N == 1 { e.payload()? } else { e.nested()? };
    let args = try_parts(values(inner).into_iter().enumerate(), |(i, v)| {
        v.map_err(|e| e.within(Segment::Index(i)).within(Segment::Tag(tag.to_string())))
    })?;
    // `Tag { … }` is written without parentheses.
    if !matches!(*args, [Value::Record(_)]) {
        e.brackets(N)?;
    }
    Ok(Value::Variant { tag, args: List::from_checked(args) })
}

/// A case with a record payload: `Circle { r: 1.5 }`. The record is the
/// payload's only level.
pub fn tagged_record<'k, const N: usize>(
    tag: &str,
    e: Encoder,
    fields: impl FnOnce(Encoder) -> [(&'k str, Option<R>); N],
) -> R {
    let tag = e.tag_name(tag)?;
    let payload = record(e, fields).map_err(|e| e.within(Segment::Tag(tag.to_string())))?;
    Ok(Value::Variant { tag, args: List::from_checked([payload]) })
}

/// A record from fields in order, leaving out missing optional ones. Fails
/// for a key given twice (`duplicate-key`).
pub fn record<'k, const N: usize>(e: Encoder, fields: impl FnOnce(Encoder) -> [(&'k str, Option<R>); N]) -> R {
    let inner = e.record_level()?;
    let fields: Vec<(String, Value)> = fields(inner)
        .into_iter()
        .filter_map(|(k, v)| Some(v?.map(|v| (k.to_owned(), v)).map_err(|e| e.within(Segment::Field(k.to_owned())))))
        .collect::<Result<_, _>>()?;
    e.brackets(fields.len())?;
    e.count(fields.iter().map(|(k, _)| key_length(k) + 1).sum())?;
    // The depth and the length were checked as the fields were encoded.
    Ok(Record::distinct(fields)?.into())
}

pub fn array<T>(items: &[T], e: Encoder, f: impl Fn(&T, Encoder) -> R) -> R {
    let inner = e.nested()?;
    e.brackets(items.len())?;
    try_parts(items.iter().enumerate(), |(i, x)| f(x, inner).map_err(|e| e.within(Segment::Index(i))))
        .map(|items| Value::Array(List::from_checked(items)))
}

/// An array of values built already, as [`array`] builds it.
pub(crate) fn array_of(items: Vec<Value>, e: Encoder) -> R {
    e.nested()?;
    Ok(Value::Array(List::from_checked(items)))
}

/// A map of values built already, in key order, as [`map`] builds it.
pub(crate) fn map_of(entries: Vec<(String, Value)>, e: Encoder) -> R {
    e.record_level()?;
    Ok(Value::Record(Record::from_unique(entries)))
}

pub fn map<T>(m: &BTreeMap<String, T>, e: Encoder, f: impl Fn(&T, Encoder) -> R) -> R {
    let inner = e.record_level()?;
    e.brackets(m.len())?;
    m.iter()
        .map(|(k, v)| {
            e.count(key_length(k) + 1)?;
            Ok((k.clone(), f(v, inner).map_err(|e| e.within(Segment::Field(k.clone())))?))
        })
        .collect::<Result<Vec<_>, _>>()
        .map(|fields| Value::Record(Record::from_unique(fields)))
}

pub fn maybe<T>(m: &Option<T>, e: Encoder, f: impl FnOnce(&T, Encoder) -> R) -> R {
    match m {
        None => e.tag("None"),
        Some(x) => tagged("Some", e, |e| [f(x, e)]),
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

/// `Secret a`: refused unless the encoder reveals secrets
/// ([`Encoder::reveal_secrets`], spec §15): `cannot-encode`, at the secret,
/// in an error that doesn't show it. Revealed, the value in full; an error
/// inside it is reported here, saying only that it isn't a valid `what`
/// (`invalid-secret`): never the value, nor where in it, since a key of a
/// `Map` or an `Any` in the path could reveal it.
pub fn secret<T>(s: &Secret<T>, e: Encoder, what: &str, f: impl FnOnce(&T, Encoder) -> R) -> R {
    match e.reveal {
        true => f(s.expose(), e).map_err(|_| invalid_secret(what)),
        false => Err(refused_secret(what)),
    }
}

/// `cannot-encode` for a secret (a `what`) encoded without revealing secrets.
pub(crate) fn refused_secret(what: &str) -> EncodeError {
    EncodeError::new(
        Code::CannotEncode,
        format!("a {what} is not written unless the encoder reveals secrets (Encoder::reveal_secrets)"),
    )
}

/// `invalid-secret`: a revealed secret (a `what`) whose content can't be written.
pub(crate) fn invalid_secret(what: &str) -> EncodeError {
    EncodeError::new(Code::InvalidSecret, format!("not a valid {what} (the value is hidden)"))
}

/// A type with a codec: back to its base type, then encoded.
pub fn codec<C: Codec>(x: &C::Target, e: Encoder) -> R {
    apart(|| C::encode(x)).encode_with(e)
}

/// A value of a type with the rule `Ru`, encoded with `e`: the rule decides
/// on the value encoded (rules.md §9.1), and a value it rejects is
/// `cannot-encode`, at the place of the type.
pub fn ruled<Ru: Ruled>(value: Value, e: Encoder) -> R {
    match e.rules {
        true => Ru::check(&value, &mut 0).map(|()| value).map_err(cannot_encode::<Ru>),
        false => Ok(value),
    }
}

/// A value the rule `Ru` rejects for `reason`, when encoding.
#[cold]
#[inline(never)]
fn cannot_encode<Ru: Ruled>(reason: String) -> EncodeError {
    EncodeError::new(Code::CannotEncode, format!("{reason} (the rule of {})", Ru::ID))
}

/// A type with the rule `Ru` and the codec `C`: back to its base type,
/// encoded, then checked by the rule.
pub fn codec_ruled<C: Codec, Ru: Ruled>(x: &C::Target, e: Encoder) -> R {
    ruled::<Ru>(codec::<C>(x, e)?, e)
}

impl<T: Encode + ?Sized> Encode for &T {
    fn encode_with(&self, e: Encoder) -> R {
        (**self).encode_with(e)
    }
    fn as_value(&self) -> Option<&Value> {
        (**self).as_value()
    }
}
impl<T: Encode> Encode for Secret<T> {
    fn encode_with(&self, e: Encoder) -> R {
        secret(self, e, "Secret", T::encode_with)
    }
}
impl<T: Encode> Encode for Box<T> {
    fn encode_with(&self, e: Encoder) -> R {
        (**self).encode_with(e)
    }
    fn as_value(&self) -> Option<&Value> {
        (**self).as_value()
    }
}
impl<T: Encode> Encode for Vec<T> {
    fn encode_with(&self, e: Encoder) -> R {
        array(self, e, T::encode_with)
    }
}
impl<T: Encode> Encode for [T] {
    fn encode_with(&self, e: Encoder) -> R {
        array(self, e, T::encode_with)
    }
}
impl<T: Encode> Encode for BTreeMap<String, T> {
    fn encode_with(&self, e: Encoder) -> R {
        map(self, e, T::encode_with)
    }
}
impl<T: Encode> Encode for Option<T> {
    fn encode_with(&self, e: Encoder) -> R {
        maybe(self, e, T::encode_with)
    }
}
impl<A: Encode, E: Encode> Encode for Result<A, E> {
    fn encode_with(&self, e: Encoder) -> R {
        result(self, e, A::encode_with, E::encode_with)
    }
}
/// `Any`: the value as it is, if it nests within the depth limit here.
impl Encode for Value {
    fn encode_with(&self, e: Encoder) -> R {
        e.value(self)
    }
    fn as_value(&self) -> Option<&Value> {
        Some(self)
    }
}
impl Encode for String {
    fn encode_with(&self, e: Encoder) -> R {
        e.string(self)
    }
}
impl Encode for str {
    fn encode_with(&self, e: Encoder) -> R {
        e.string(self)
    }
}
impl Encode for Bytes {
    fn encode_with(&self, e: Encoder) -> R {
        e.bytes(&self.0)
    }
}
impl Encode for bool {
    fn encode_with(&self, e: Encoder) -> R {
        e.tag(if *self { "True" } else { "False" })
    }
}
macro_rules! integers {
    ($($t:ty),*) => {$(
        impl Encode for $t {
            fn encode_with(&self, e: Encoder) -> R {
                e.number_value(Number::from(*self))
            }
        }
    )*};
}
integers!(i8, i16, i32, i64, u8, u16, u32, u64);
macro_rules! floats {
    ($($t:ty),*) => {$(
        impl Encode for $t {
            fn encode_with(&self, e: Encoder) -> R {
                if self.is_nan() {
                    e.tag("NaN")
                } else if self.is_infinite() {
                    e.tag(if *self > 0.0 { "Infinity" } else { "NegInfinity" })
                } else {
                    e.number(&crate::float::text(*self))
                }
            }
        }
    )*};
}
floats!(f32, f64);
impl Encode for Int {
    fn encode_with(&self, e: Encoder) -> R {
        e.number_value(self.0.clone())
    }
}
impl Encode for Decimal {
    fn encode_with(&self, e: Encoder) -> R {
        e.number_value(self.0.clone())
    }
}
/// An unknown variant: its tag and payload, if they fit here.
impl Encode for Unknown {
    fn encode_with(&self, e: Encoder) -> R {
        e.check_unknown(self)?;
        Ok(Value::Variant { tag: self.tag.clone(), args: List::from_checked(self.args.clone()) })
    }
}
impl Encode for AnyTag {
    fn encode_with(&self, e: Encoder) -> R {
        match self {
            AnyTag::Bare(tag) => {
                e.count(tag.len() as u64)?;
                Ok(tag.clone().into())
            }
            AnyTag::Other(u) => u.encode_with(e),
        }
    }
}

// ── where writers write ──────────────────────────────────────

/// Where a writer writes text: a string, which can't fail, or a sink.
pub(crate) trait Out {
    type Error;
    fn text(&mut self, s: &str) -> Result<(), Self::Error>;
    fn char(&mut self, c: char) -> Result<(), Self::Error> {
        self.text(c.encode_utf8(&mut [0; 4]))
    }
    /// The end of an item of a file, with the comma after it, if it has one.
    fn item_end(&mut self, comma: &str) -> Result<(), Self::Error> {
        self.text(comma)
    }
}

impl Out for String {
    type Error = Infallible;
    #[inline]
    fn text(&mut self, s: &str) -> Result<(), Infallible> {
        self.push_str(s);
        Ok(())
    }
    #[inline]
    fn char(&mut self, c: char) -> Result<(), Infallible> {
        self.push(c);
        Ok(())
    }
}

/// Text written to a sink in pieces (spec §7.1, "Memory of writers"): a
/// file, a socket, a hash. Holds one piece.
pub(crate) struct Pieces<W> {
    sink: W,
    piece: String,
}

impl<W: io::Write> Pieces<W> {
    const SIZE: usize = 16 * 1024;

    /// Runs `write`, whose text goes to `sink`.
    pub(crate) fn write(sink: W, write: impl FnOnce(&mut Pieces<W>) -> io::Result<()>) -> io::Result<()> {
        let mut out = Pieces { sink, piece: String::with_capacity(Pieces::<W>::SIZE) };
        write(&mut out)?;
        out.sink.write_all(out.piece.as_bytes())
    }
}

impl<W: io::Write> Out for Pieces<W> {
    type Error = io::Error;
    fn text(&mut self, s: &str) -> io::Result<()> {
        if self.piece.len() + s.len() > Pieces::<W>::SIZE {
            self.sink.write_all(self.piece.as_bytes())?;
            self.piece.clear();
            if s.len() > Pieces::<W>::SIZE {
                return self.sink.write_all(s.as_bytes());
            }
        }
        self.piece.push_str(s);
        Ok(())
    }
}

// ── the compact and minimised writers ────────────────────────

/// One value on one line, in the compact layout (spec §11). It can't fail:
/// a value that exists is within the limits it was built with (spec §7).
/// Integers are written in decimal. [`write_to`] writes it to a sink.
///
/// ```
/// let v = haus::parse_one(r#"Person { name: "Ada", tags: [0x10, 2] }"#).unwrap();
/// assert_eq!(haus::ser::write(&v), r#"Person { name: "Ada", tags: [16, 2] }"#);
/// ```
pub fn write(v: &Value) -> String {
    write_line(v, true)
}

/// [`write()`], to `sink`, in pieces: the text is never held whole.
///
/// ```
/// let v = haus::parse_one("[1, 2]").unwrap();
/// let mut out = Vec::new();
/// haus::ser::write_to(&v, &mut out).unwrap();
/// assert_eq!(out, b"[1, 2]");
/// ```
pub fn write_to(v: &Value, sink: impl io::Write) -> io::Result<()> {
    Pieces::write(sink, |out| Writer { out, spaced: true }.value(v))
}

/// One value on one line in the minimised layout (spec §11): the compact
/// layout without the whitespace between tokens, `Person{name:"Ada",tags:[1,2]}`.
pub fn write_minimised(v: &Value) -> String {
    write_line(v, false)
}

/// [`write_minimised`], to `sink`, in pieces.
pub fn write_minimised_to(v: &Value, sink: impl io::Write) -> io::Result<()> {
    Pieces::write(sink, |out| Writer { out, spaced: false }.value(v))
}

/// One value on one line: compact if `spaced`, minimised otherwise.
pub(crate) fn write_line(v: &Value, spaced: bool) -> String {
    let mut out = String::new();
    let Ok(()) = Writer { out: &mut out, spaced }.value(v);
    out
}

struct Writer<'a, O> {
    out: &'a mut O,
    /// Compact has spaces between tokens; minimised has none.
    spaced: bool,
}

impl<O: Out> Writer<'_, O> {
    /// `v`. Recurses once per level: a value nests at most
    /// [`crate::MAX_SUPPORTED_DEPTH`] levels. The steps that don't recurse
    /// are functions of their own, so that this frame stays small.
    fn value(&mut self, v: &Value) -> Result<(), O::Error> {
        match v {
            Value::Array(items) => self.list('[', items, ']'),
            Value::Record(r) => self.record(r.as_slice()),
            Value::Variant { tag, args } => {
                self.out.text(tag)?;
                match args.as_slice() {
                    [] => Ok(()),
                    [Value::Record(r)] => {
                        self.gap(" ", "")?;
                        self.record(r.as_slice())
                    }
                    _ => self.list('(', args, ')'),
                }
            }
            scalar => self.scalar(scalar),
        }
    }

    fn scalar(&mut self, v: &Value) -> Result<(), O::Error> {
        match v {
            Value::Number(n) => self.out.text(n.as_str()),
            Value::String(s) => quote(s, self.out),
            Value::Bytes(b) => bytes(b, self.out),
            _ => Ok(()),
        }
    }

    /// `open item, item, … close`: an array or a payload.
    fn list(&mut self, open: char, items: &[Value], close: char) -> Result<(), O::Error> {
        self.out.char(open)?;
        for (i, x) in items.iter().enumerate() {
            if i > 0 {
                self.gap(", ", ",")?;
            }
            self.value(x)?;
        }
        self.out.char(close)
    }

    fn record(&mut self, fields: &[(String, Value)]) -> Result<(), O::Error> {
        if fields.is_empty() {
            return self.out.text("{}");
        }
        self.gap("{ ", "{")?;
        for (i, (k, v)) in fields.iter().enumerate() {
            if i > 0 {
                self.gap(", ", ",")?;
            }
            key(k, self.out)?;
            self.gap(": ", ":")?;
            self.value(v)?;
        }
        self.gap(" }", "}")
    }

    /// Writes `spaced` in compact, or `minimised`, the same without its
    /// spaces. Inlined, so that writing texts this short takes no call.
    #[inline(always)]
    fn gap(&mut self, spaced: &'static str, minimised: &'static str) -> Result<(), O::Error> {
        if self.spaced { self.out.text(spaced) } else { self.out.text(minimised) }
    }
}

/// A byte string, `x"…"`: two lowercase hex digits for each byte.
pub(crate) fn bytes<O: Out>(b: &[u8], out: &mut O) -> Result<(), O::Error> {
    out.text("x\"")?;
    hex(b, out)?;
    out.text("\"")
}

/// Bytes as two lowercase hex digits each.
pub(crate) fn hex<O: Out>(b: &[u8], out: &mut O) -> Result<(), O::Error> {
    const DIGITS: &[u8; 16] = b"0123456789abcdef";
    b.chunks(64).try_for_each(|chunk| {
        let mut digits = [0; 128];
        for (pair, x) in digits.chunks_mut(2).zip(chunk) {
            pair.copy_from_slice(&[DIGITS[usize::from(x >> 4)], DIGITS[usize::from(x & 0xF)]]);
        }
        out.text(std::str::from_utf8(&digits[..2 * chunk.len()]).unwrap_or_default())
    })
}

// ── checks against an encoder's limits ───────────────────────

type W = Result<(), EncodeError>;

/// A key: bare if it is an identifier (`[a-z_][A-Za-z0-9_]*`), quoted otherwise.
pub(crate) fn key<O: Out>(k: &str, out: &mut O) -> Result<(), O::Error> {
    if is_bare_key(k) { out.text(k) } else { quote(k, out) }
}

/// Whether a key is an identifier (`[a-z_][A-Za-z0-9_]*`), written bare.
pub(crate) fn is_bare_key(k: &str) -> bool {
    k.as_bytes().first().is_some_and(|&c| c.is_ascii_lowercase() || c == b'_') && k.bytes().all(is_ident)
}

/// Whether a number is within the number limits (spec §7): one longer than
/// the number limit is an error (`number-too-long`), and so is one with a
/// larger exponent (`exponent-too-large`). The length first, as a parser
/// meets it.
pub(crate) fn check_number(n: &str, limits: &Limits) -> W {
    Ok(value::check_number(n, limits)?)
}

/// A `"…"` string with the minimal escapes: `\"`, `\\`, `\n`, `\r`, `\t`,
/// and `\u{…}` (uppercase hex) for the other control characters, the bidi
/// controls and the line and paragraph separators U+2028 and U+2029 (spec
/// §11, §12). The same in every layout and in the canonical form.
pub(crate) fn quote<O: Out>(s: &str, out: &mut O) -> Result<(), O::Error> {
    out.char('"')?;
    // Runs of characters written as they are, copied whole.
    let mut run = 0;
    while let Some((at, special)) = next_special(s, run) {
        out.text(&s[run..at])?;
        match (special, s.as_bytes()[at]) {
            (Special::Quote, _) => out.text("\\\"")?,
            (Special::Backslash, _) => out.text("\\\\")?,
            (Special::Control, b'\n') => out.text("\\n")?,
            (Special::Control, b'\r') => out.text("\\r")?,
            (Special::Control, b'\t') => out.text("\\t")?,
            // The other controls, the bidirectional ones and the separators.
            (Special::Control | Special::C1 | Special::Bidi | Special::LineSeparator, _) => {
                let c = s[at..].chars().next().unwrap_or_default();
                out.text(&format!("\\u{{{:X}}}", u32::from(c)))?;
            }
        }
        run = at + special.width();
    }
    out.text(&s[run..])?;
    out.char('"')
}
