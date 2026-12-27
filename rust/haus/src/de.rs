//! Decoding values into Rust types: the [`Decode`] trait, its implementations
//! for the prelude types, and the helpers that generated code calls.
//!
//! Decoding is linear in the input (spec §9): records are indexed once, and a
//! variant's case is chosen by its tag, never by trying cases in turn. The
//! [`Decoder`] counts the steps of each decode, and ends one that takes more
//! than any schema can need (spec §9.8, §15). The input is a [`Value`], which
//! owns its parts: one built in code can't share them (a DAG) or contain itself.

use crate::meter::{Input, Meter, characters, json_characters};
use crate::scan::shown;
use crate::{Codec, DecodeError, Encode, Encoder, ErrorCode as Code, Limits, Number, Ruled, Secret, Tag, Value};
use std::collections::{BTreeMap, HashMap, HashSet};

type R<T> = Result<T, DecodeError>;

/// Where a value is read with a type, as [`Encoder`] is
/// where one is written: the limits of the reader, and how many containers
/// (records, arrays, payloads) the value is inside, counted as the parser
/// counts them. Decoding ([`Decode`]) and reading schema-based JSON
/// ([`FromJson`](crate::FromJson)) take one, and reading a container takes
/// [`Decoder::nested`], so that a value nested deeper than the depth limit
/// (a [`Value`] or [`Json`](crate::Json) built in code may be nested
/// arbitrarily deep) fails there instead of recursing on (spec §9.8).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct Decoder {
    limits: Limits,
    depth: usize,
    /// The record is read from a tag's object, beside its `"_tag"` (a record
    /// case whose record is a named type, spec §16.3): `"_tag"` is not one of
    /// its fields. Only the next object read takes it.
    in_tag: bool,
    /// The value is a tag's only argument: a record here is `Tag { … }`,
    /// inside the payload's level rather than one more (§7).
    payload: bool,
    /// The steps of the decode it belongs to (spec §9.8), which the first
    /// value read with it starts.
    meter: Meter,
}

impl Decoder {
    /// At the top, for a reader with `limits`.
    pub fn new(limits: &Limits) -> Decoder {
        Decoder { limits: *limits, ..Decoder::default() }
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
    pub fn nested(self) -> R<Decoder> {
        crate::json::open(&self.limits, self.depth).map(|depth| Decoder {
            depth,
            in_tag: false,
            payload: false,
            ..self
        })
    }

    /// Inside a tag's only argument: like [`Decoder::nested`], but a record
    /// right inside takes no level of its own (`Tag { … }`).
    pub fn payload(self) -> R<Decoder> {
        self.nested().map(|d| Decoder { payload: true, ..d })
    }

    /// Inside a record or map: one more level, unless the record is a tag's
    /// only argument and so shares its level.
    pub fn record_level(self) -> R<Decoder> {
        match self.payload {
            true => Ok(Decoder { payload: false, in_tag: false, ..self }),
            false => self.nested(),
        }
    }

    /// How many containers a record here is inside, without the level of a
    /// tag's payload that it shares.
    pub(crate) fn record_depth(&self) -> usize {
        self.depth - usize::from(self.payload)
    }

    /// Inside the arguments of a tag with `n` of them: [`Decoder::payload`]
    /// for one, [`Decoder::nested`] for more.
    pub fn args(self, n: usize) -> R<Decoder> {
        if n == 1 { self.payload() } else { self.nested() }
    }

    /// For the record of a record case (spec §15) whose record is a named
    /// type, read from the tag's object: its members other than `"_tag"`
    /// are the record's fields.
    pub(crate) fn in_tag(self) -> Decoder {
        Decoder { in_tag: true, ..self }
    }

    /// Whether the object read here is a tag's (see [`Decoder::in_tag`]).
    pub(crate) fn is_in_tag(&self) -> bool {
        self.in_tag
    }

    /// Reads `v`: its steps are counted (spec §15), one for it and one for
    /// each of its characters, `step-budget` if the decode takes too many.
    /// The first value read starts the decode, whose input it is; the
    /// decoder for its parts, returned, belongs to it.
    #[inline]
    pub(crate) fn read(self, v: &Value) -> R<Decoder> {
        self.count(|| Input::of(v), 1 + characters(v))
    }

    /// [`Decoder::read`] for a JSON value.
    #[inline]
    pub(crate) fn read_json(self, json: &crate::Json) -> R<Decoder> {
        self.count(|| Input::of_json(json), 1 + json_characters(json))
    }

    /// [`Decoder::read`] for a value kept as it is (an `Any`), with the steps
    /// of everything in it.
    pub(crate) fn read_whole(self, v: &Value) -> R<Decoder> {
        let input = Input::of(v);
        self.count(|| input, input.values + input.characters)
    }

    /// [`Decoder::read_whole`] for a JSON value.
    pub(crate) fn read_whole_json(self, json: &crate::Json) -> R<Decoder> {
        let input = Input::of_json(json);
        self.count(|| input, input.values + input.characters)
    }

    #[inline]
    fn count(self, input: impl FnOnce() -> Input, steps: u64) -> R<Decoder> {
        let meter = if self.meter.is_running() { self.meter } else { Meter::start(input()) };
        meter.count(steps)?;
        Ok(Decoder { meter, ..self })
    }

    /// `n` more steps of a decode that has begun: the check of a rule, or a
    /// `Secret` around a value.
    pub(crate) fn steps(&self, n: u64) -> R<()> {
        if self.meter.is_running() { self.meter.count(n) } else { Ok(()) }
    }
}

/// A Rust type that a haus value decodes to.
///
/// Decoding checks the nesting depth as it goes, for a reader with the
/// limits of a [`Decoder`] (spec §7, §9.8): before each container, so that
/// a [`Value`] built in code nested deeper than the limit fails with
/// `nesting-too-deep` instead of recursing on, also inside an `Any`.
pub trait Decode: Sized {
    /// The value, decoded at `d`'s depth, for a reader with `d`'s limits.
    fn decode_with(v: &Value, d: Decoder) -> R<Self>;

    /// The value, decoded for a reader with the default limits.
    fn decode(v: &Value) -> R<Self> {
        Self::decode_with(v, Decoder::default())
    }

    /// The value, decoded at `d` as [`Decode::decode_with`] decodes it, and
    /// the haus value the schema decoded (see [`Seen`]). Generated code and
    /// this crate's types give that value; a hand-written type gives `None`,
    /// and is encoded where it is needed.
    #[doc(hidden)]
    fn decode_with_value(v: &Value, d: Decoder) -> R<Seen<Self>> {
        Self::decode_with(v, d).map(|x| (x, None))
    }
}

/// A decoded value and the haus value the schema decoded, free of codecs
/// and with its secrets (rules.md §2.3), which a rule is checked on: built
/// alongside, from the values of its parts, so that a type with a rule
/// inside another one is decoded once, not once for each rule around it
/// (spec §7, `limits.work.proportional`). `None` if not known (a type with a
/// hand-written [`Decode`]): the value is then encoded where it is needed.
pub type Seen<T> = (T, Option<Value>);

/// [`Decode::decode_with_value`] for a type without parts that have values
/// of their own (a number, a string, an `Any`): the value is what it encodes to.
macro_rules! seen_encoded {
    () => {
        fn decode_with_value(v: &Value, d: Decoder) -> R<Seen<Self>> {
            encoded(Self::decode_with(v, d), d)
        }
    };
}

/// Whether `v` nests within the depth limit at `d` (a raw value kept as it
/// is: an `Any`, or the payload of an unknown tag), counted as the writer
/// counts it. Stops at the limit, so it recurses at most that deep.
pub fn within_depth(v: &Value, d: Decoder) -> R<()> {
    let d = d.read(v)?;
    match v {
        Value::Array(items) => {
            let inner = d.nested()?;
            items.iter().enumerate().try_for_each(|(i, x)| within_depth(x, inner).map_err(|e| e.index(i)))
        }
        Value::Record(fields) => {
            let inner = d.record_level()?;
            fields.iter().try_for_each(|(k, x)| within_depth(x, inner).map_err(|e| e.field(k)))
        }
        Value::Variant { tag, args } => args_within_depth(tag, args, d),
        _ => Ok(()),
    }
}

/// Whether the arguments of `tag` nest within the depth limit at `d`, the
/// variant's place: a record payload's fields are steps from the tag.
fn args_within_depth(tag: &str, args: &[Value], d: Decoder) -> R<()> {
    if args.is_empty() {
        return Ok(());
    }
    let inner = d.args(args.len())?;
    match args {
        [Value::Record(fields)] => {
            let inner = inner.record_level()?;
            fields.iter().try_for_each(|(k, x)| within_depth(x, inner).map_err(|e| e.field(k).tag(tag)))
        }
        _ => args.iter().enumerate().try_for_each(|(i, x)| within_depth(x, inner).map_err(|e| e.index(i).tag(tag))),
    }
}

/// What a value is, for messages: `a string`, `the tag Open`.
pub fn describe(v: &Value) -> String {
    match v {
        Value::Number(n) => format!("the number {}", shown(n)),
        Value::String(_) => "a string".into(),
        Value::Bytes(_) => "a byte string".into(),
        Value::Array(_) => "an array".into(),
        Value::Record(_) => "a record".into(),
        Value::Variant { tag, args } if args.is_empty() => format!("the tag {}", shown(tag)),
        Value::Variant { tag, .. } => format!("{}(…)", shown(tag)),
    }
}

/// What kind of value a value is, without anything it says: for a message
/// where a type with a `Secret` inside may be expected (spec §15).
fn kind(v: &Value) -> &'static str {
    match v {
        Value::Number(_) => "a number",
        Value::String(_) => "a string",
        Value::Bytes(_) => "a byte string",
        Value::Array(_) => "an array",
        Value::Record(_) => "a record",
        Value::Variant { .. } => "a tag",
    }
}

/// `expected <what>, found <the kind of v>`: a value of another kind in the
/// place of a container, whose parts may be secrets.
fn other_kind(what: &str, v: &Value) -> DecodeError {
    let found = kind(v);
    DecodeError::new(Code::TypeMismatch, format!("expected {what}, found {found}")).with_expected_found(what, found)
}

/// `expected <what>, found <v>`: a value of another kind (`type-mismatch`).
pub fn mismatch(what: &str, v: &Value) -> DecodeError {
    mismatch_as(Code::TypeMismatch, what, v)
}

/// `expected <what>, found <v>`, with `code`.
fn mismatch_as(code: Code, what: &str, v: &Value) -> DecodeError {
    let found = describe(v);
    DecodeError::new(code, format!("expected {what}, found {found}")).with_expected_found(what, found)
}

/// `v` isn't one of the cases of a closed variant with `tags` (`Bool`,
/// `Maybe`, `Result`): an unknown tag, a known tag with the wrong payload, or
/// not a variant at all (spec §17). Its message names the kind of what was
/// found, and a tag only if it is one of `tags`: what `Maybe` and `Result`
/// hold may be a secret.
fn not_case(what: &str, v: &Value, tags: &[&str]) -> DecodeError {
    match v {
        Value::Variant { tag, .. } if tags.contains(&tag.as_str()) => {
            // The prelude's cases: `True`, `False` and `None` take nothing, the others one value.
            let n = usize::from(!matches!(tag.as_str(), "True" | "False" | "None"));
            mismatch_as(Code::WrongPayload, what, v).with_hint(positional_hint(tag, n, &[]))
        }
        Value::Variant { .. } => other_kind(what, v).with_code(Code::UnknownTag),
        _ => other_kind(what, v),
    }
}

// ── records ──────────────────────────────────────────────────

/// A record, indexed by key once.
pub struct Record<'a> {
    fields: &'a [(String, Value)],
    index: HashMap<&'a str, &'a Value>,
    /// The payload of this tag, for error paths.
    tag: Option<&'a str>,
    /// Where the fields are: inside the record.
    d: Decoder,
}

impl<'a> Record<'a> {
    /// `v` as a record, at `d`; `what` names the expected type in errors.
    pub fn new(v: &'a Value, d: Decoder, what: &str) -> R<Record<'a>> {
        let d = d.read(v)?;
        match v {
            Value::Record(r) => {
                let index = r.iter().map(|(k, v)| (k.as_str(), v)).collect();
                Ok(Record { fields: r.as_slice(), index, tag: None, d: d.record_level()? })
            }
            _ => Err(other_kind(&format!("a record ({})", shown(what)), v)),
        }
    }

    fn at(&self, e: DecodeError) -> DecodeError {
        match self.tag {
            Some(tag) => e.tag(tag),
            None => e,
        }
    }

    /// A closed record has only the fields listed.
    pub fn closed(&self, known: &[&str]) -> R<()> {
        match unlisted(self.fields.iter().map(|(k, _)| k.as_str()), known) {
            Some(k) => {
                let e =
                    DecodeError::new(Code::UnknownField, format!("unknown field \"{}\" in a closed record", shown(k)));
                Err(self.at(e.field(k)))
            }
            None => Ok(()),
        }
    }

    pub fn required<T>(&self, key: &str, f: impl FnOnce(&Value, Decoder) -> R<T>) -> R<T> {
        match self.index.get(key) {
            Some(v) => f(v, self.d).map_err(|e| self.at(e.field(key))),
            None => {
                let e = DecodeError::new(Code::MissingField, format!("missing field {}", crate::error::shown_key(key)));
                Err(self.at(e.with_expected(format!("the field '{}'", shown(key)))))
            }
        }
    }

    /// `key?: T`: the field may be missing.
    pub fn optional<T>(&self, key: &str, f: impl FnOnce(&Value, Decoder) -> R<T>) -> R<Option<T>> {
        self.index.get(key).map(|v| f(v, self.d).map_err(|e| self.at(e.field(key)))).transpose()
    }
}

/// The first of `names` that isn't one of `known`: the names listed are
/// looked up, not gone through for each name.
pub(crate) fn unlisted<'k>(mut names: impl Iterator<Item = &'k str>, known: &[&str]) -> Option<&'k str> {
    const FEW: usize = 8;
    if known.len() <= FEW {
        return names.find(|k| !known.contains(k));
    }
    let mut names = names.peekable();
    names.peek()?;
    let known: HashSet<&str> = known.iter().copied().collect();
    names.find(|k| !known.contains(k))
}

// ── variants ─────────────────────────────────────────────────

/// `v` as a variant, read at `d`: its tag and payload, and the decoder to
/// read the payload with, where the variant is.
pub fn variant<'a>(v: &'a Value, d: Decoder, what: &str) -> R<(&'a str, &'a [Value], Decoder)> {
    let d = d.read(v)?;
    match v {
        Value::Variant { tag, args } => Ok((tag.as_str(), args, d)),
        _ => Err(other_kind(&format!("a variant ({})", shown(what)), v)),
    }
}

/// The payload of `tag`: exactly `N` values.
pub fn args<'a, const N: usize>(tag: &str, args: &'a [Value]) -> R<&'a [Value; N]> {
    typed_args::<N>(tag, args, &[])
}

/// The payload of `tag`: exactly `N` values, of the schema types `types`
/// (`["Float64", "Float64"]`), which the hint names; `[]` if not known.
pub fn typed_args<'a, const N: usize>(tag: &str, args: &'a [Value], types: &[&str]) -> R<&'a [Value; N]> {
    args.try_into().map_err(|_| {
        let hint = positional_hint(tag, N, types);
        let tag = shown(tag);
        let (reason, expected) = match N {
            0 => (format!("{tag} takes no payload"), "no payload".to_owned()),
            1 => (format!("{tag} takes one value, found {}", args.len()), "one value".to_owned()),
            n => (format!("{tag} takes {n} values, found {}", args.len()), format!("{n} values")),
        };
        DecodeError::new(Code::WrongPayload, reason)
            .with_expected_found(expected, format!("{} argument(s)", args.len()))
            .with_hint(hint)
    })
}

/// The most names a message lists.
const FEW: usize = 6;

/// The first of `names`, for a message: `A, B`, or `A, B, C, D, E, F, …` of more than six.
fn few(names: &[&str]) -> String {
    let shown: Vec<String> = names.iter().take(FEW).map(|n| shown(n)).collect();
    shown.join(", ") + if names.len() > FEW { ", …" } else { "" }
}

/// What a tag with `n` positional values takes, as a hint:
/// ``Point takes 2 arguments (Float64, Float64): write `Point(…, …)`.``
/// `types` are the schema types, or `[]` if not known.
pub fn positional_hint(tag: &str, n: usize, types: &[&str]) -> String {
    let tag = shown(tag);
    if n == 0 {
        return format!("{tag} takes no payload: write `{tag}`.");
    }
    let s = if n == 1 { "" } else { "s" };
    let types = match types.len() == n {
        true => format!(" ({})", few(types)),
        false => String::new(),
    };
    format!("{tag} takes {n} argument{s}{types}: write `{tag}({})`.", vec!["…"; n.min(FEW)].join(", "))
}

/// What a tag with a record payload takes, as a hint:
/// ``Circle takes one argument, a record { r: Float64 }: write `Circle { … }`.``
/// `record` is the record type as the schema writes it, or `""` if not known.
pub fn record_hint(tag: &str, record: &str) -> String {
    let tag = shown(tag);
    let record = match record.is_empty() {
        true => String::new(),
        false => format!(" {record}"),
    };
    format!("{tag} takes one argument, a record{record}: write `{tag} {{ … }}`.")
}

/// Decode payload value `i` of `tag`, one of `N`, whose variant is at `d`.
pub fn arg<const N: usize, T>(
    tag: &str,
    i: usize,
    v: &Value,
    d: Decoder,
    f: impl FnOnce(&Value, Decoder) -> R<T>,
) -> R<T> {
    f(v, d.args(N)?).map_err(|e| e.index(i).tag(tag))
}

/// The record payload of `Tag { … }`, whose variant is at `d`.
pub fn payload<'a>(tag: &'a str, args: &'a [Value], d: Decoder) -> R<Record<'a>> {
    record_payload(tag, args, d, "")
}

/// The record payload of `Tag { … }`, whose record type the schema writes
/// `record` (`{ r: Float64 }`, for the hint; `""` if not known). Anything
/// but one record, `Circle(1.5)` too, is the wrong payload (spec §15),
/// reported at the variant.
pub fn record_payload<'a>(tag: &'a str, args: &'a [Value], d: Decoder, record: &str) -> R<Record<'a>> {
    match args {
        [v @ Value::Record(_)] => Record::new(v, d.payload()?, tag).map(|r| Record { tag: Some(tag), ..r }),
        _ => Err(not_one_record(tag, args, record)),
    }
}

/// The record of a record case whose record is a named type (spec §15:
/// `Wrap Box` with `type Box = { w: Int }`), decoded with `f`: the same as
/// `Tag { … }`, so anything but one record, `Wrap(1)` too, is the wrong
/// payload, and errors in the record are at the variant's place. `record`
/// names the type for the hint (`""` if not known).
pub fn record_arg<T>(
    tag: &str,
    args: &[Value],
    d: Decoder,
    record: &str,
    f: impl FnOnce(&Value, Decoder) -> R<T>,
) -> R<T> {
    match args {
        [v @ Value::Record(_)] => f(v, d.payload()?).map_err(|e| e.tag(tag)),
        _ => Err(not_one_record(tag, args, record)),
    }
}

/// `wrong-payload`: `tag` takes one argument, a record, and `args` isn't one.
fn not_one_record(tag: &str, args: &[Value], record: &str) -> DecodeError {
    let found = match args {
        [] => "no payload".to_owned(),
        [v] => kind(v).to_owned(),
        _ => format!("{} arguments", args.len()),
    };
    DecodeError::new(Code::WrongPayload, format!("{} takes one argument, a record; found {found}", shown(tag)))
        .with_expected_found("one argument, a record", found)
        .with_hint(record_hint(tag, record))
}

/// A tag a closed variant doesn't list.
pub fn unknown_tag(tag: &str, known: &[&str]) -> DecodeError {
    let expected = format!("one of {}", few(known));
    DecodeError::new(Code::UnknownTag, format!("unknown tag {}; expected {expected}", shown(tag)))
        .with_expected_found(expected, shown(tag))
}

/// [`unknown_tag`] where a case of the variant has a `Secret` in it: the tag
/// found isn't shown, as it may be the secret, written without its case (spec §15).
pub fn hidden_tag(known: &[&str]) -> DecodeError {
    let expected = format!("one of {}", few(known));
    let reason = format!("expected {expected}, found another tag (hidden, as it may be a secret)");
    DecodeError::new(Code::UnknownTag, reason).with_expected_found(expected, "another tag")
}

/// A tag an open variant doesn't list: kept as it was (spec §9: untrusted).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Unknown {
    pub tag: Tag,
    pub args: Vec<Value>,
}

impl Unknown {
    pub fn new(tag: Tag, args: Vec<Value>) -> Unknown {
        Unknown { tag, args }
    }
}

/// A tag an open variant at `d` doesn't list, kept as it was if its payload
/// nests within the depth limit (see [`within_depth`]). Fails for a `tag`
/// that isn't a tag name (`invalid-tag`), which no variant read has.
pub fn unknown(tag: &str, args: &[Value], d: Decoder) -> R<Unknown> {
    let tag = Tag::new(tag)?;
    args.iter().try_for_each(|v| d.read_whole(v).map(drop))?;
    args_within_depth(&tag, args, d)?;
    Ok(Unknown::new(tag, args.to_vec()))
}

/// `< >`: a variant with any tag. A bare tag is its name.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum AnyTag {
    Bare(Tag),
    Other(Unknown),
}

impl std::fmt::Display for AnyTag {
    /// The tag: `EUR`; a tag with a payload as `Tag(…)`.
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            AnyTag::Bare(tag) => f.write_str(tag),
            AnyTag::Other(u) => write!(f, "{}(…)", u.tag),
        }
    }
}

impl Decode for AnyTag {
    seen_encoded!();
    fn decode_with(v: &Value, d: Decoder) -> R<Self> {
        let d = d.read(v)?;
        match v {
            Value::Variant { tag, args } if args.is_empty() => Ok(AnyTag::Bare(tag.clone())),
            Value::Variant { tag, args } => {
                args_within_depth(tag, args, d)?;
                Ok(AnyTag::Other(Unknown::new(tag.clone(), args.to_vec())))
            }
            _ => Err(mismatch("a variant (a tag)", v)),
        }
    }
}

// ── containers ───────────────────────────────────────────────

/// `Array a`, at `d`.
pub fn array<T>(v: &Value, d: Decoder, f: impl Fn(&Value, Decoder) -> R<T>) -> R<Vec<T>> {
    let d = d.read(v)?;
    match v {
        Value::Array(items) => {
            let inner = d.nested()?;
            items.iter().enumerate().map(|(i, x)| f(x, inner).map_err(|e| e.index(i))).collect()
        }
        _ => Err(other_kind("an array", v)),
    }
}

/// `Map v`: a record used as a dictionary, at `d`.
pub fn map<T>(v: &Value, d: Decoder, f: impl Fn(&Value, Decoder) -> R<T>) -> R<BTreeMap<String, T>> {
    let d = d.read(v)?;
    match v {
        Value::Record(fields) => {
            let inner = d.record_level()?;
            fields.iter().map(|(k, x)| Ok((k.clone(), f(x, inner).map_err(|e| e.field(k))?))).collect()
        }
        _ => Err(other_kind("a record (Map)", v)),
    }
}

/// `Maybe a`: `None` or `Some(a)`, at `d`.
pub fn maybe<T>(v: &Value, d: Decoder, f: impl FnOnce(&Value, Decoder) -> R<T>) -> R<Option<T>> {
    let d = d.read(v)?;
    match v {
        Value::Variant { tag, args } if tag == "None" && args.is_empty() => Ok(None),
        Value::Variant { tag, args } if tag == "Some" && args.len() == 1 => {
            f(&args[0], d.payload()?).map(Some).map_err(|e| e.index(0).tag("Some"))
        }
        _ => Err(not_case("None or Some(…)", v, &["None", "Some"])),
    }
}

/// `Result e a`: `Err(e)` or `Ok(a)`, at `d`.
pub fn result<A, E>(
    v: &Value,
    d: Decoder,
    ok: impl FnOnce(&Value, Decoder) -> R<A>,
    err: impl FnOnce(&Value, Decoder) -> R<E>,
) -> R<Result<A, E>> {
    let d = d.read(v)?;
    match v {
        Value::Variant { tag, args } if tag == "Ok" && args.len() == 1 => {
            ok(&args[0], d.payload()?).map(Ok).map_err(|e| e.index(0).tag("Ok"))
        }
        Value::Variant { tag, args } if tag == "Err" && args.len() == 1 => {
            err(&args[0], d.payload()?).map(Err).map_err(|e| e.index(0).tag("Err"))
        }
        _ => Err(not_case("Ok(…) or Err(…)", v, &["Ok", "Err"])),
    }
}

/// `Secret a`: decoded as `a` decodes, but an error says only that the value
/// isn't a valid `what` (`Secret String`), never what was found or where in
/// it (spec §15). The path to the secret itself is added on the way out.
pub fn secret<T>(v: &Value, d: Decoder, what: &str, f: impl FnOnce(&Value, Decoder) -> R<T>) -> R<Secret<T>> {
    // A step for the secret, beside those of the value in it.
    f(v, d).and_then(|x| d.steps(1).map(|()| Secret::new(x))).map_err(|_| hidden(what))
}

/// The error for a `Secret` (`what`) whose value doesn't decode: nothing of the value (spec §15).
pub(crate) fn hidden(what: &str) -> DecodeError {
    DecodeError::new(Code::InvalidSecret, format!("not a valid {what} (the value is hidden)"))
}

/// A type decoded by a codec: its base type first, then the codec (spec §13.4).
pub fn codec<C: Codec>(v: &Value, d: Decoder) -> R<C::Target> {
    C::decode(C::Base::decode_with(v, d)?).map_err(codec_rejected::<C>)
}

/// A value the codec `C` rejects with `cause`: `codec-rejected`, which keeps it (spec §13.4).
#[cold]
#[inline(never)]
pub(crate) fn codec_rejected<C: Codec>(cause: C::Error) -> DecodeError {
    DecodeError::codec_rejected(C::ID, cause)
}

/// [`codec`], with the value the schema decoded: the base type's (no codec
/// changes what a rule sees, rules.md §2.3). A base with a hand-written
/// [`Decode`] gives none: it is encoded here, this part alone, so that the
/// values around it are known and built from their parts' (the containers'
/// and generated types' values are only known if all their parts' are).
pub fn codec_value<C: Codec>(v: &Value, d: Decoder) -> R<Seen<C::Target>> {
    let (base, value) = C::Base::decode_with_value(v, d)?;
    let value = known(&base, value, d)?;
    C::decode(base).map(|x| (x, Some(value))).map_err(codec_rejected::<C>)
}

/// [`codec`] for a type that contains other codecs' types: `Inner`, the
/// type with those codecs (generated code's copy of a package's type),
/// decodes `v` first, so that they run before `C`, and the first that
/// rejects gives the error, at its own place (spec §13.4: from the inside
/// out, `$[1]` for a `Currency` inside a `Money`).
pub fn codec_inside_out<C: Codec, Inner: Decode>(v: &Value, d: Decoder) -> R<C::Target> {
    Inner::decode_with(v, d)?;
    codec::<C>(v, d)
}

/// [`codec_inside_out`], with the value the schema decoded: `Inner`'s, which
/// is free of codecs as the base type's is.
pub fn codec_inside_out_value<C: Codec, Inner: Decode>(v: &Value, d: Decoder) -> R<Seen<C::Target>> {
    let (_, value) = Inner::decode_with_value(v, d)?;
    let base = C::Base::decode_with(v, d)?;
    let value = known(&base, value, d)?;
    C::decode(base).map(|x| (x, Some(value))).map_err(codec_rejected::<C>)
}

/// A value of a type with the rule `Ru`, as the schema decoded it (`x`),
/// checked by the rule (rules.md §9.1): on the value the schema decoded
/// (what `x` encodes to, its secrets included), before any codec. A value
/// the rule rejects is `rule-rejected`, at the place of the type, with the
/// type's id. The rules of the types inside `x` were checked when they were
/// decoded: encoding it checks none. Generated code checks the value built
/// as it decoded ([`ruled_value`]) instead of encoding it again.
pub fn ruled<Ru: Ruled, T: Encode>(x: T, d: Decoder) -> R<T> {
    ruled_value::<Ru, T>(Ok((x, None)), d).map(|(x, _)| x)
}

/// A value of a type with the rule `Ru` and the value the schema decoded
/// (encoded from it if not known), decoded by `decoded`, checked by the
/// rule as [`ruled`] checks it.
pub fn ruled_value<Ru: Ruled, T: Encode>(decoded: R<Seen<T>>, d: Decoder) -> R<Seen<T>> {
    let (x, value) = decoded?;
    let value = known(&x, value, d)?;
    let mut steps = 0;
    Ru::check(&value, &mut steps).map_err(rule_rejected::<Ru>)?;
    d.steps(steps)?;
    Ok((x, Some(value)))
}

/// A value the rule `Ru` rejects for `reason`: `rule-rejected` (rules.md §9.5).
#[cold]
#[inline(never)]
fn rule_rejected<Ru: Ruled>(reason: String) -> DecodeError {
    DecodeError::rule_rejected(Ru::ID, reason)
}

/// A type with the rule `Ru` and the codec `C`: its base type decoded,
/// checked by the rule, then given to the codec (packages.md §7: no codec
/// can make a value pass a rule).
pub fn codec_ruled<C: Codec, Ru: Ruled>(v: &Value, d: Decoder) -> R<C::Target> {
    codec_ruled_value::<C, Ru>(v, d).map(|(x, _)| x)
}

/// [`codec_ruled`], with the value the schema decoded.
pub fn codec_ruled_value<C: Codec, Ru: Ruled>(v: &Value, d: Decoder) -> R<Seen<C::Target>> {
    let (base, value) = ruled_value::<Ru, _>(C::Base::decode_with_value(v, d), d)?;
    C::decode(base).map(|x| (x, value)).map_err(codec_rejected::<C>)
}

// ── the value the schema decoded ─────────────────────────────

/// The encoder that builds the value a rule sees from the values of its
/// parts: secrets revealed, no rules checked (the decoder checks them), and
/// no count of characters (the parts were decoded, not expanded).
fn seen_by_rules(d: Decoder) -> Encoder {
    Encoder::uncounted(d.limits()).reveal_secrets().without_rules()
}

/// `value`, or if it isn't known (a type with a hand-written [`Decode`],
/// which only a codec's base can be inside a generated type: see
/// [`codec_value`]), what `x` encodes to: of any length, as it was decoded
/// from a value that exists (spec §7.2).
pub(crate) fn known<T: Encode>(x: &T, value: Option<Value>, d: Decoder) -> R<Value> {
    match value {
        Some(value) => Ok(value),
        None => x.encode_with(seen_by_rules(d)).map_err(crate::EncodeError::into_decode),
    }
}

/// A value whose type has no parts with values of their own (a number, a
/// string, an `Any`): with what it encodes to.
pub fn encoded<T: Encode>(decoded: R<T>, d: Decoder) -> R<Seen<T>> {
    let x = decoded?;
    let value = x.encode_with(seen_by_rules(d)).map_err(crate::EncodeError::into_decode)?;
    Ok((x, Some(value)))
}

/// The values, if all are known.
fn all<const N: usize>(values: [Option<Value>; N]) -> Option<[Value; N]> {
    values.into_iter().collect::<Option<Vec<_>>>().and_then(|v| v.try_into().ok())
}

/// The value of a field `key?: T` that may be missing, split.
pub fn optional<T>(field: Option<Seen<T>>) -> (Option<T>, Option<Option<Value>>) {
    match field {
        Some((x, value)) => (Some(x), Some(value)),
        None => (None, None),
    }
}

/// The fields given (`Some`), if each value is known.
fn fields<const N: usize>(fields: [(&str, Option<Option<Value>>); N]) -> Option<[(&str, Option<Value>); N]> {
    let known = fields.into_iter().map(|(k, v)| match v {
        Some(v) => v.map(|v| (k, Some(v))),
        None => Some((k, None)),
    });
    known.collect::<Option<Vec<_>>>().and_then(|f| f.try_into().ok())
}

/// The record of the fields `fields` (missing optional ones are `None`), as
/// [`crate::ser::record`] builds it.
pub fn record_value<const N: usize>(d: Decoder, fields: [(&str, Option<Option<Value>>); N]) -> R<Option<Value>> {
    self::fields(fields)
        .map(|f| crate::ser::record(seen_by_rules(d), |_| f.map(|(k, v)| (k, v.map(Ok)))))
        .transpose()
        .map_err(crate::EncodeError::into_decode)
}

/// `Tag { … }` with the fields `fields`, as [`crate::ser::tagged_record`] builds it.
pub fn tagged_record_value<const N: usize>(
    tag: &str,
    d: Decoder,
    fields: [(&str, Option<Option<Value>>); N],
) -> R<Option<Value>> {
    self::fields(fields)
        .map(|f| crate::ser::tagged_record(tag, seen_by_rules(d), |_| f.map(|(k, v)| (k, v.map(Ok)))))
        .transpose()
        .map_err(crate::EncodeError::into_decode)
}

/// `Tag(…)` with `values`, or the tag alone, as [`crate::ser::tagged`] builds it.
pub fn tagged_value<const N: usize>(tag: &str, d: Decoder, values: [Option<Value>; N]) -> R<Option<Value>> {
    all(values)
        .map(|v| crate::ser::tagged(tag, seen_by_rules(d), |_| v.map(Ok)))
        .transpose()
        .map_err(crate::EncodeError::into_decode)
}

/// A tag an open variant doesn't list, as it encodes.
pub fn unknown_value(u: &Unknown, d: Decoder) -> R<Option<Value>> {
    u.encode_with(seen_by_rules(d)).map(Some).map_err(crate::EncodeError::into_decode)
}

/// [`array()`] of values with the values the schema decoded.
pub fn array_value<T>(items: R<Vec<Seen<T>>>, d: Decoder) -> R<Seen<Vec<T>>> {
    let (items, values): (Vec<T>, Vec<Option<Value>>) = items?.into_iter().unzip();
    let value = values.into_iter().collect::<Option<Vec<_>>>().map(|v| crate::ser::array_of(v, seen_by_rules(d)));
    Ok((items, value.transpose().map_err(crate::EncodeError::into_decode)?))
}

/// [`map`] of values with the values the schema decoded.
pub fn map_value<T>(entries: R<BTreeMap<String, Seen<T>>>, d: Decoder) -> R<Seen<BTreeMap<String, T>>> {
    let (mut map, mut values) = (BTreeMap::new(), Some(vec![]));
    for (k, (x, value)) in entries? {
        values = values.zip(value).map(|(mut vs, v)| {
            vs.push((k.clone(), v));
            vs
        });
        map.insert(k, x);
    }
    let value = values.map(|v| crate::ser::map_of(v, seen_by_rules(d)));
    Ok((map, value.transpose().map_err(crate::EncodeError::into_decode)?))
}

/// [`maybe`] of a value with the value the schema decoded.
pub fn maybe_value<T>(decoded: R<Option<Seen<T>>>, d: Decoder) -> R<Seen<Option<T>>> {
    match decoded? {
        None => Ok((None, tagged_value("None", d, [])?)),
        Some((x, value)) => Ok((Some(x), tagged_value("Some", d, [value])?)),
    }
}

/// [`result`] of values with the values the schema decoded.
pub fn result_value<A, E>(decoded: R<Result<Seen<A>, Seen<E>>>, d: Decoder) -> R<Seen<Result<A, E>>> {
    match decoded? {
        Ok((x, value)) => Ok((Ok(x), tagged_value("Ok", d, [value])?)),
        Err((x, value)) => Ok((Err(x), tagged_value("Err", d, [value])?)),
    }
}

/// [`secret`] of a value with the value the schema decoded: the secret's,
/// revealed (rules.md §2.3).
pub fn secret_value<T>(decoded: R<Secret<Seen<T>>>) -> R<Seen<Secret<T>>> {
    let (x, value) = decoded?.into_inner();
    Ok((Secret::new(x), value))
}

/// A boxed value with the value the schema decoded.
pub fn boxed_value<T>(decoded: R<Seen<T>>) -> R<Seen<Box<T>>> {
    decoded.map(|(x, value)| (Box::new(x), value))
}

impl<T: Decode> Decode for Vec<T> {
    fn decode_with(v: &Value, d: Decoder) -> R<Self> {
        array(v, d, T::decode_with)
    }
    fn decode_with_value(v: &Value, d: Decoder) -> R<Seen<Self>> {
        array_value(array(v, d, T::decode_with_value), d)
    }
}
impl<T: Decode> Decode for BTreeMap<String, T> {
    fn decode_with(v: &Value, d: Decoder) -> R<Self> {
        map(v, d, T::decode_with)
    }
    fn decode_with_value(v: &Value, d: Decoder) -> R<Seen<Self>> {
        map_value(map(v, d, T::decode_with_value), d)
    }
}
impl<T: Decode> Decode for Option<T> {
    fn decode_with(v: &Value, d: Decoder) -> R<Self> {
        maybe(v, d, T::decode_with)
    }
    fn decode_with_value(v: &Value, d: Decoder) -> R<Seen<Self>> {
        maybe_value(maybe(v, d, T::decode_with_value), d)
    }
}
impl<A: Decode, E: Decode> Decode for Result<A, E> {
    fn decode_with(v: &Value, d: Decoder) -> R<Self> {
        result(v, d, A::decode_with, E::decode_with)
    }
    fn decode_with_value(v: &Value, d: Decoder) -> R<Seen<Self>> {
        result_value(result(v, d, A::decode_with_value, E::decode_with_value), d)
    }
}
impl<T: Decode> Decode for Box<T> {
    fn decode_with(v: &Value, d: Decoder) -> R<Self> {
        T::decode_with(v, d).map(Box::new)
    }
    fn decode_with_value(v: &Value, d: Decoder) -> R<Seen<Self>> {
        boxed_value(T::decode_with_value(v, d))
    }
}

// ── scalars ──────────────────────────────────────────────────

/// `Any`: the value as it is, if it nests within the depth limit here.
impl Decode for Value {
    seen_encoded!();
    fn decode_with(v: &Value, d: Decoder) -> R<Self> {
        within_depth(v, d.read_whole(v)?).map(|()| v.clone())
    }
}

impl Decode for String {
    seen_encoded!();
    fn decode_with(v: &Value, d: Decoder) -> R<Self> {
        d.read(v)?;
        match v {
            Value::String(s) => Ok(s.to_string()),
            _ => Err(mismatch("a string", v)),
        }
    }
}

/// `Bytes`.
#[derive(Debug, Clone, PartialEq, Eq, Hash, Default)]
pub struct Bytes(pub Vec<u8>);

impl Decode for Bytes {
    seen_encoded!();
    fn decode_with(v: &Value, d: Decoder) -> R<Self> {
        d.read(v)?;
        match v {
            Value::Bytes(b) => Ok(Bytes(b.to_vec())),
            _ => Err(mismatch("a byte string", v)),
        }
    }
}

impl Decode for bool {
    seen_encoded!();
    fn decode_with(v: &Value, d: Decoder) -> R<Self> {
        match variant(v, d, "Bool")? {
            ("True", [], _) => Ok(true),
            ("False", [], _) => Ok(false),
            _ => Err(not_case("True or False", v, &["True", "False"])),
        }
    }
}

/// The digits of a whole number literal (`-12`, `0`), or None (`1.5`, `1e3`).
/// `-0` is 0 (spec §15).
fn whole(text: &str) -> Option<&str> {
    let digits = text.strip_prefix('-').unwrap_or(text);
    let is_whole = !digits.is_empty() && digits.bytes().all(|c| c.is_ascii_digit());
    is_whole.then_some(if digits == "0" { digits } else { text })
}

/// A number with a fraction or an exponent where an integer type (`name`) is expected.
fn not_whole(name: &str, text: &str) -> DecodeError {
    DecodeError::new(Code::NotAnInteger, format!("expected a whole number ({name}), found {}", shown(text)))
        .with_expected_found(name, shown(text))
}

macro_rules! integers {
    ($($t:ty => $name:literal),*) => {$(
        impl Decode for $t {
            seen_encoded!();
            fn decode_with(v: &Value, d: Decoder) -> R<Self> {
                d.read(v)?;
                let Value::Number(text) = v else { return Err(mismatch(concat!("a number (", $name, ")"), v)) };
                let Some(n) = whole(text) else { return Err(not_whole($name, text)) };
                n.parse().map_err(|_| {
                    let range = format!("{} ({} to {})", $name, <$t>::MIN, <$t>::MAX);
                    DecodeError::new(Code::OutOfRange, format!("{} is out of range for {range}", shown(text)))
                        .with_expected_found(range, shown(text))
                })
            }
        }
    )*};
}
integers!(i8 => "Int8", i16 => "Int16", i32 => "Int32", i64 => "Int64", u8 => "UInt8", u16 => "UInt16", u32 => "UInt32", u64 => "UInt64");

/// `Float32` and `Float64`: a number rounded to the nearest value of the type
/// directly from its exact decimal value (ties to even; Rust's `parse` does
/// that for both), or a tag `NaN`, `Infinity`, `NegInfinity` (spec §15). A
/// finite number too large for the type, one that rounds to an infinity, is
/// an error.
macro_rules! floats {
    ($($t:ty => $name:literal),*) => {$(
        impl Decode for $t {
            seen_encoded!();
            fn decode_with(v: &Value, d: Decoder) -> R<Self> {
                d.read(v)?;
                match v {
                    Value::Number(text) => match text.parse::<$t>() {
                        Ok(x) if x.is_finite() => Ok(x),
                        Ok(_) => Err(DecodeError::new(Code::OutOfRange, format!("{} is too large for {}", shown(text), $name))
                            .with_expected_found($name, shown(text))),
                        Err(_) => Err(DecodeError::new(Code::TypeMismatch, format!("{} is not a {}", shown(text), $name))),
                    },
                    Value::Variant { tag, args } if args.is_empty() && tag == "NaN" => Ok(<$t>::NAN),
                    Value::Variant { tag, args } if args.is_empty() && tag == "Infinity" => Ok(<$t>::INFINITY),
                    Value::Variant { tag, args } if args.is_empty() && tag == "NegInfinity" => Ok(<$t>::NEG_INFINITY),
                    _ => Err(mismatch(concat!("a number (", $name, ")"), v)),
                }
            }
        }
    )*};
}
floats!(f32 => "Float32", f64 => "Float64");

/// `Int`: an integer of any size, as its decimal digits. Writing it gives the
/// same digits back. Convert it with [`Int::to_i64`] / [`Int::to_i128`], or to
/// `num_bigint::BigInt` with the `bigint` feature. For a native integer that
/// must fit, the schema says `Int64` (decoded as `i64`, out of range is an error).
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct Int(pub(crate) Number);

impl Int {
    pub fn as_str(&self) -> &str {
        &self.0
    }
    /// The value, if it fits.
    pub fn to_i64(&self) -> Option<i64> {
        self.0.parse().ok()
    }
    /// The value, if it fits.
    pub fn to_i128(&self) -> Option<i128> {
        self.0.parse().ok()
    }
}

#[cfg(feature = "bigint")]
impl From<num_bigint::BigInt> for Int {
    fn from(n: num_bigint::BigInt) -> Self {
        Int(Number::from_normalized(n.to_string()))
    }
}

#[cfg(feature = "bigint")]
impl From<&Int> for num_bigint::BigInt {
    fn from(n: &Int) -> Self {
        // An Int holds decimal digits with an optional minus sign, which always parse.
        n.0.parse().expect("an Int is a decimal integer")
    }
}

#[cfg(feature = "bigint")]
impl From<Int> for num_bigint::BigInt {
    fn from(n: Int) -> Self {
        (&n).into()
    }
}

impl From<i64> for Int {
    fn from(n: i64) -> Self {
        Int(n.into())
    }
}

impl From<i128> for Int {
    fn from(n: i128) -> Self {
        Int(n.into())
    }
}

impl Decode for Int {
    seen_encoded!();
    fn decode_with(v: &Value, d: Decoder) -> R<Self> {
        d.read(v)?;
        match v {
            Value::Number(text) => match whole(text) {
                Some(n) => Ok(Int(Number::from_normalized(n.to_owned()))),
                None => Err(not_whole("Int", text)),
            },
            _ => Err(mismatch("a number (Int)", v)),
        }
    }
}

/// `Decimal`: an exact decimal as written, scale kept (`19.90` is not `19.9`).
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct Decimal(pub(crate) Number);

impl Decimal {
    /// The literal: `19.90`, `-1e10`.
    pub fn as_str(&self) -> &str {
        &self.0
    }

    /// The value in units of 10^-`scale`, if that is exact and fits:
    /// `44.40` at scale 2 is `4440`; `19.999` at scale 2 is None.
    pub fn scaled(&self, scale: u32) -> Option<i128> {
        let (negative, text) = match self.0.strip_prefix('-') {
            Some(rest) => (true, rest),
            None => (false, self.0.as_str()),
        };
        let (mantissa, exp) = match text.split_once('e') {
            Some((m, e)) => (m, e.parse::<i64>().ok()?),
            None => (text, 0),
        };
        let (int, frac) = mantissa.split_once('.').unwrap_or((mantissa, ""));
        let digits = format!("{int}{frac}");
        // value = digits × 10^shift
        let shift = exp - i64::try_from(frac.len()).ok()? + i64::from(scale);
        let digits = if shift >= 0 {
            digits + &"0".repeat(usize::try_from(shift).ok().filter(|&s| s <= 40)?)
        } else {
            let cut = digits.len().saturating_sub(usize::try_from(-shift).ok()?);
            let (kept, dropped) = digits.split_at(cut);
            if dropped.bytes().any(|d| d != b'0') {
                return None;
            }
            kept.to_owned()
        };
        let n: i128 = if digits.is_empty() { 0 } else { digits.parse().ok()? };
        Some(if negative { -n } else { n })
    }

    /// `n` × 10^-`scale`, written with exactly `scale` decimal places: (4440, 2) is `44.40`.
    pub fn from_scaled(n: i128, scale: u32) -> Decimal {
        let digits = format!("{:0>width$}", n.unsigned_abs(), width = scale as usize + 1);
        let (int, frac) = digits.split_at(digits.len() - scale as usize);
        let sign = if n < 0 { "-" } else { "" };
        let text = if frac.is_empty() { format!("{sign}{int}") } else { format!("{sign}{int}.{frac}") };
        Decimal(Number::from_normalized(text))
    }

    /// An exact decimal from a normalized haus number literal (`19.90`, `-0`,
    /// `1e5`). Does not normalize: `1E+05`, `1_000`, `0xFF`, `01`, `+1` are
    /// rejected (`invalid-number`), as are numbers beyond the default limits
    /// (`number-too-long`, `exponent-too-large`).
    pub fn new(text: &str) -> std::result::Result<Decimal, crate::ValueError> {
        if !crate::value::is_normalized(text) {
            return Err(crate::ValueError::new(
                Code::InvalidNumber,
                format!("invalid decimal '{}': expected an exact haus number spelling", shown(text)),
            ));
        }
        crate::value::check_number(text, &crate::Limits::default())?;
        Ok(Decimal(Number::from_normalized(text.to_owned())))
    }

    /// An exact decimal from a normalized haus number literal (`19.90`, `-0`,
    /// `1e5`), without normalizing; None if `text` isn't one (see [`Decimal::new`]).
    pub fn parse(text: &str) -> Option<Decimal> {
        Decimal::new(text).ok()
    }

    /// The number.
    pub fn as_number(&self) -> &Number {
        &self.0
    }
}

impl std::fmt::Display for Decimal {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.0)
    }
}

impl From<Number> for Decimal {
    fn from(n: Number) -> Decimal {
        Decimal(n)
    }
}

impl Decode for Decimal {
    seen_encoded!();
    fn decode_with(v: &Value, d: Decoder) -> R<Self> {
        d.read(v)?;
        match v {
            Value::Number(text) => Ok(Decimal(text.clone())),
            _ => Err(mismatch("a number (Decimal)", v)),
        }
    }
}
