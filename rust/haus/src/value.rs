//! The haus data model, exactly as written in the source. No schema has been
//! applied: numbers are kept as exact literal text, and variants are generic.
//!
//! Every [`Value`] is a haus value (spec §1) within the limits it was built
//! with (spec §7, §11): its parts are types whose constructors check what
//! they are given, so that a value that exists can always be written, and
//! read back by a reader with those limits. Building is the one step that
//! can fail; writing, the canonical form, hashing, equality and order are
//! total (spec §11, §12).

use crate::keys::{FEW, Keys, first_repeated};
use crate::parser::MAX_SUPPORTED_DEPTH;
use crate::scan::{is_ident, plain_decimal, quoted_length, shown};
use crate::{ErrorCode, Limits, ValueError};
use std::borrow::Borrow;
use std::collections::BTreeMap;
use std::fmt;
use std::ops::Deref;
use std::str::FromStr;
use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};

/// A haus value.
///
/// Its parts check what they are given when they are built, with the
/// default limits of spec §7, so that the value is a haus value a reader
/// with the default limits reads back: a [`Text`], a [`ByteString`], a
/// [`Number`] (a number literal, normalized, within the number limits), a
/// [`Tag`] (a tag name), a [`Record`] (each key once) and a [`List`] (the
/// elements of an array or the arguments of a variant), the containers no
/// deeper than the depth limit, and all of them no longer, as they are
/// written out, than the text limit ([`Value::length`]). Building is the one
/// step that fails ([`ValueError`], with the code of the mistake): a value
/// that exists is written, and has a canonical form, a hash, equality and
/// order, without any error (spec §11, §12). The `…_with` constructors take
/// other limits than the default ones.
///
/// ```
/// use haus::{Record, Value};
/// let mut person = Record::new();
/// person.insert("name", "Ada")?;
/// person.insert("born", Value::variant("Date", vec![Value::string("1815-12-10")?])?)?;
/// person.insert("score", Value::number("1E+05")?)?;
/// assert_eq!(haus::ser::write(&Value::from(person)), r#"{ name: "Ada", born: Date("1815-12-10"), score: 1e5 }"#);
/// # Ok::<(), haus::ValueError>(())
/// ```
///
/// Values don't change once they are built (spec §11): the parts of a
/// value are reached through shared references only, so a container's
/// recorded depth and length always match its parts, and the safety net of spec §11
/// (`value-changed`, for a value changed after it was built) never fires in
/// Rust. So the copies of a container share its parts: cloning one takes the
/// same time however much is in it (a record that [`Record::insert`] added to
/// shares its fields once it is made a value with `From`). A value built in code nests at most the
/// depth limit (256 by default); one parsed at most the parser's limit, which
/// is at most [`crate::MAX_SUPPORTED_DEPTH`]. Dropping and comparing with `==`
/// take a heap stack rather than recursion. `==` compares the values as they
/// are: the same kind, text, tag, keys in the same order and equal parts;
/// [`crate::equals`] is haus equality (spec §2), for which key order doesn't
/// matter. `{:?}` shows the first [`crate::DEBUG_DEPTH`] levels, then `…`.
#[derive(Clone)]
pub enum Value {
    /// A number literal, normalized (spec §2): `19.90`, `-1e10`, `255`.
    Number(Number),
    String(Text),
    /// A byte string, written `x"0b34ff"`.
    Bytes(ByteString),
    Array(List),
    /// Fields in source order, each key once.
    Record(Record),
    /// `args` is empty for a bare tag; `Tag { … }` has one record argument.
    Variant {
        tag: Tag,
        args: List,
    },
}

impl Value {
    /// A number from its literal, normalized as the parser reads it: see
    /// [`Number::new`].
    pub fn number(literal: &str) -> Result<Value, ValueError> {
        Number::new(literal).map(Value::Number)
    }

    /// A number within the limits of `limits`: see [`Number::with_limits`].
    pub fn number_with(literal: &str, limits: &Limits) -> Result<Value, ValueError> {
        Number::with_limits(literal, limits).map(Value::Number)
    }

    /// A string, within the text limit: see [`Text::new`].
    pub fn string(text: impl Into<String>) -> Result<Value, ValueError> {
        Text::new(text).map(Value::String)
    }

    /// A string within the text limit of `limits`.
    pub fn string_with(text: impl Into<String>, limits: &Limits) -> Result<Value, ValueError> {
        Text::with_limits(text, limits).map(Value::String)
    }

    /// A byte string, within the text limit: see [`ByteString::new`].
    pub fn bytes(bytes: impl Into<Vec<u8>>) -> Result<Value, ValueError> {
        ByteString::new(bytes).map(Value::Bytes)
    }

    /// A byte string within the text limit of `limits`.
    pub fn bytes_with(bytes: impl Into<Vec<u8>>, limits: &Limits) -> Result<Value, ValueError> {
        ByteString::with_limits(bytes, limits).map(Value::Bytes)
    }

    /// An array of `items`, within the depth and text limits: see [`List::new`].
    pub fn array(items: Vec<Value>) -> Result<Value, ValueError> {
        List::new(items).map(Value::Array)
    }

    /// An array of `items` within `limits`: see [`List::with_limits`].
    pub fn array_with(items: Vec<Value>, limits: &Limits) -> Result<Value, ValueError> {
        List::with_limits(items, limits).map(Value::Array)
    }

    /// A variant: `tag` with `args`, none for a bare tag. Fails if `tag`
    /// isn't a tag name (`invalid-tag`), the payload is nested deeper than
    /// the depth limit (`nesting-too-deep`) or the variant is longer than
    /// the text limit (`text-too-long`).
    ///
    /// ```
    /// let some = haus::Value::variant("Some", vec![1.into()]).unwrap();
    /// assert_eq!(haus::canonical(&some), "Some(1)");
    /// assert!(haus::Value::variant("some", vec![]).is_err());
    /// ```
    pub fn variant(tag: &str, args: Vec<Value>) -> Result<Value, ValueError> {
        Value::variant_with(tag, args, &Limits::default())
    }

    /// [`Value::variant`], within `limits`.
    pub fn variant_with(tag: &str, args: Vec<Value>, limits: &Limits) -> Result<Value, ValueError> {
        supported(limits)?;
        let tag = Tag::with_limits(tag, limits)?;
        let value = Value::Variant { tag, args: List::from_checked(args) };
        if value.depth() > limits.max_depth {
            return Err(too_deep(limits));
        }
        check_length(value.written(), limits)?;
        Ok(value)
    }

    /// A record of `fields`, in order: see [`Record::from_fields`].
    pub fn record<K: Into<String>>(fields: impl IntoIterator<Item = (K, Value)>) -> Result<Value, ValueError> {
        Record::from_fields(fields).map(Value::Record)
    }

    /// A record of `fields` within `limits`: see [`Record::from_fields_with`].
    pub fn record_with<K: Into<String>>(
        fields: impl IntoIterator<Item = (K, Value)>,
        limits: &Limits,
    ) -> Result<Value, ValueError> {
        Record::from_fields_with(fields, limits).map(Value::Record)
    }

    /// A field of a record.
    pub fn get(&self, key: &str) -> Option<&Value> {
        self.as_record().and_then(|r| r.get(key))
    }

    /// The text of a string.
    pub fn as_str(&self) -> Option<&str> {
        match self {
            Value::String(s) => Some(s),
            _ => None,
        }
    }

    pub fn as_number(&self) -> Option<&Number> {
        match self {
            Value::Number(n) => Some(n),
            _ => None,
        }
    }

    pub fn as_bytes(&self) -> Option<&[u8]> {
        match self {
            Value::Bytes(b) => Some(b),
            _ => None,
        }
    }

    pub fn as_array(&self) -> Option<&[Value]> {
        match self {
            Value::Array(items) => Some(items),
            _ => None,
        }
    }

    pub fn as_record(&self) -> Option<&Record> {
        match self {
            Value::Record(r) => Some(r),
            _ => None,
        }
    }

    /// The tag and payload of a variant.
    pub fn as_variant(&self) -> Option<(&Tag, &[Value])> {
        match self {
            Value::Variant { tag, args } => Some((tag, args)),
            _ => None,
        }
    }

    /// How deep the value nests, counted as spec §7 counts values built in
    /// code: each array, record and parenthesized payload is a level, a
    /// record payload (`Tag { … }`) shares its tag's, and a value without
    /// parts (`1`, a bare tag) is at depth 0. Recorded when the containers
    /// are built: it takes no walk.
    ///
    /// ```
    /// let depth = |text: &str| haus::parse_one(text).unwrap().depth();
    /// assert_eq!((depth("1"), depth("[]"), depth("Some { a: 1 }"), depth("Some([])")), (0, 1, 1, 2));
    /// ```
    pub fn depth(&self) -> usize {
        match self {
            Value::Array(items) => items.depth(),
            Value::Record(r) => r.depth(),
            Value::Variant { args, .. } => match args.as_slice() {
                [] => 0,
                [Value::Record(r)] => r.depth(),
                _ => args.depth(),
            },
            _ => 0,
        }
    }

    /// Its length (spec §7.2): the characters of its canonical form, and 2
    /// for the comma and the line break that may follow it in a file. The
    /// constructors check it against the text limit. A container built in
    /// code records it; a parsed value is measured when it is first asked
    /// for, or first put into a container.
    ///
    /// ```
    /// let length = |text: &str| haus::parse_one(text).unwrap().length();
    /// assert_eq!((length("[1, 2]"), length("None"), length("Tag({ a: \"\\n\" })")), (7, 6, 13));
    /// ```
    pub fn length(&self) -> u64 {
        self.written().saturating_add(AFTER)
    }

    /// The characters of its canonical form.
    pub(crate) fn written(&self) -> u64 {
        match self.measured() {
            Ok(n) => n,
            Err((tag, container)) => tag + measure(container),
        }
    }

    /// The characters of its canonical form, if no container has to be
    /// measured for it; else those of its tag, and the container.
    fn measured(&self) -> Result<u64, (u64, Container<'_>)> {
        let (tag, container) = match self {
            Value::Number(n) => return Ok(n.len() as u64),
            Value::String(s) => return Ok(quoted_length(s)),
            Value::Bytes(b) => return Ok(hex_length(b)),
            Value::Array(items) => (0, Container::List(items)),
            Value::Record(r) => (0, Container::Record(r)),
            Value::Variant { tag, args } => match args.as_slice() {
                [] => return Ok(tag.len() as u64),
                [Value::Record(r)] => (tag.len() as u64, Container::Record(r)),
                _ => (tag.len() as u64, Container::List(args)),
            },
        };
        match container.recorded() {
            Some(n) => Ok(tag + n),
            None => Err((tag, container)),
        }
    }

    /// Whether this is an array, record or variant with at least one part.
    fn has_parts(&self) -> bool {
        match self {
            Value::Array(items) | Value::Variant { args: items, .. } => !items.is_empty(),
            Value::Record(r) => !r.is_empty(),
            _ => false,
        }
    }

    /// Drops the containers in this value.
    #[inline(never)]
    fn drop_nested(&mut self) {
        let mut stack = Vec::new();
        self.take_nested(&mut stack);
        while let Some(mut v) = stack.pop() {
            v.take_nested(&mut stack);
        }
    }

    /// Takes the parts that have parts of their own onto `stack`, if no other
    /// copy of the value shares them.
    fn take_nested(&mut self, stack: &mut Vec<Value>) {
        // A container of one level has no containers in it.
        match self {
            Value::Array(items) | Value::Variant { args: items, .. } if items.depth() > 1 => {
                let parts = items.0.unshared().unwrap_or_default().iter_mut();
                stack.extend(parts.filter(|v| v.has_parts()).map(Part::take));
            }
            Value::Record(r) if r.depth() > 1 => {
                let fields = r.unshared().unwrap_or_default().iter_mut();
                stack.extend(fields.map(|(_, v)| v).filter(|v| v.has_parts()).map(Part::take));
            }
            _ => {}
        }
    }
}

impl From<Number> for Value {
    fn from(n: Number) -> Value {
        Value::Number(n)
    }
}

impl From<Text> for Value {
    fn from(s: Text) -> Value {
        Value::String(s)
    }
}

impl From<ByteString> for Value {
    fn from(b: ByteString) -> Value {
        Value::Bytes(b)
    }
}

/// An array.
impl From<List> for Value {
    fn from(items: List) -> Value {
        Value::Array(items)
    }
}

impl From<Record> for Value {
    fn from(r: Record) -> Value {
        Value::Record(r.finished())
    }
}

/// A bare tag: `None`, `EUR`.
impl From<Tag> for Value {
    fn from(tag: Tag) -> Value {
        Value::Variant { tag, args: List::default() }
    }
}

/// `True` or `False`, as [`crate::Encode`] writes a `bool`.
impl From<bool> for Value {
    fn from(b: bool) -> Value {
        Tag::from_valid(if b { "True" } else { "False" }.to_owned()).into()
    }
}

/// A string, within the text limit ([`Text::new`]).
#[allow(unknown_lints, clippy::try_from_instead_of_from_str)]
impl TryFrom<&str> for Value {
    type Error = ValueError;
    fn try_from(s: &str) -> Result<Value, ValueError> {
        Value::string(s)
    }
}

/// A string, within the text limit ([`Text::new`]).
impl TryFrom<String> for Value {
    type Error = ValueError;
    fn try_from(s: String) -> Result<Value, ValueError> {
        Value::string(s)
    }
}

/// A byte string, within the text limit ([`ByteString::new`]).
impl TryFrom<Vec<u8>> for Value {
    type Error = ValueError;
    fn try_from(b: Vec<u8>) -> Result<Value, ValueError> {
        Value::bytes(b)
    }
}

/// An array, within the depth and text limits ([`List::new`]).
impl TryFrom<Vec<Value>> for Value {
    type Error = ValueError;
    fn try_from(items: Vec<Value>) -> Result<Value, ValueError> {
        Value::array(items)
    }
}

/// What can become a [`Value`], checked as its constructor checks it: what
/// [`Record::insert`] takes. Strings, byte strings and arrays are checked
/// against the default limits; numbers, tags, records and values already are.
pub trait IntoValue {
    fn into_value(self) -> Result<Value, ValueError>;
}

macro_rules! into_value_from {
    ($($t:ty),*) => {$(
        impl IntoValue for $t {
            fn into_value(self) -> Result<Value, ValueError> {
                Ok(self.into())
            }
        }
    )*};
}
into_value_from!(Value, Number, Text, ByteString, List, Record, Tag, bool);
into_value_from!(i8, i16, i32, i64, i128, isize, u8, u16, u32, u64, u128, usize);

macro_rules! into_value_try {
    ($($t:ty),*) => {$(
        impl IntoValue for $t {
            fn into_value(self) -> Result<Value, ValueError> {
                Value::try_from(self)
            }
        }
    )*};
}
into_value_try!(&str, String, Vec<u8>, Vec<Value>);

impl IntoValue for &String {
    fn into_value(self) -> Result<Value, ValueError> {
        Value::string(self.as_str())
    }
}

/// Without recursion: a value hands the parts that have parts themselves to
/// a stack, which takes theirs in turn, so each is dropped without parts.
/// Parts that a copy shares are left to it. Only when two threads drop the
/// last two copies at once can neither take them; that value's parts are then
/// dropped inside it, at most [`MAX_SUPPORTED_DEPTH`] levels.
impl Drop for Value {
    #[inline]
    fn drop(&mut self) {
        // Most values have no containers in them.
        if self.depth() > 1 {
            self.drop_nested();
        }
    }
}

/// As derived (`Variant { tag: Some, args: [Number(1)] }`), but only the
/// first [`crate::DEBUG_DEPTH`] levels: deeper containers are `…`.
impl fmt::Debug for Value {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        fmt::Debug::fmt(&DebugAt(self, 0), f)
    }
}

/// A value at `depth` levels, for `{:?}`.
struct DebugAt<'a>(&'a Value, usize);

impl fmt::Debug for DebugAt<'_> {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let DebugAt(v, depth) = *self;
        if depth >= crate::DEBUG_DEPTH && v.has_parts() {
            return f.write_str("…");
        }
        match v {
            Value::Number(n) => f.debug_tuple("Number").field(n).finish(),
            Value::String(s) => f.debug_tuple("String").field(s).finish(),
            Value::Bytes(b) => f.debug_tuple("Bytes").field(b).finish(),
            Value::Array(items) => f.debug_tuple("Array").field(&ItemsAt(items, depth + 1)).finish(),
            Value::Record(r) => f.debug_tuple("Record").field(&FieldsAt(r, depth + 1)).finish(),
            Value::Variant { tag, args } => {
                f.debug_struct("Variant").field("tag", tag).field("args", &ItemsAt(args, depth + 1)).finish()
            }
        }
    }
}

/// Elements or arguments at `depth` levels, for `{:?}`.
struct ItemsAt<'a>(&'a [Value], usize);

impl fmt::Debug for ItemsAt<'_> {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_list().entries(self.0.iter().map(|v| DebugAt(v, self.1))).finish()
    }
}

/// Fields whose values are at `depth` levels, for `{:?}`.
struct FieldsAt<'a>(&'a Record, usize);

impl fmt::Debug for FieldsAt<'_> {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_map().entries(self.0.iter().map(|(k, v)| (k, DebugAt(v, self.1)))).finish()
    }
}

/// Structural equality without recursion: the same kind, text, tag, keys in
/// the same order and equal parts.
impl PartialEq for Value {
    fn eq(&self, other: &Value) -> bool {
        // Values without parts are compared without a stack.
        match (self, other) {
            (Value::Number(x), Value::Number(y)) => return x == y,
            (Value::String(x), Value::String(y)) => return x == y,
            (Value::Bytes(x), Value::Bytes(y)) => return x == y,
            _ => {}
        }
        let mut todo = vec![(self, other)];
        while let Some((a, b)) = todo.pop() {
            let same = match (a, b) {
                (Value::Number(x), Value::Number(y)) => x == y,
                (Value::String(x), Value::String(y)) => x == y,
                (Value::Bytes(x), Value::Bytes(y)) => x == y,
                (Value::Array(x), Value::Array(y)) => {
                    x.len() == y.len() && {
                        todo.extend(x.iter().zip(y.iter()));
                        true
                    }
                }
                (Value::Record(x), Value::Record(y)) => {
                    x.len() == y.len()
                        && x.iter().zip(y).all(|((k, v), (l, w))| {
                            todo.push((v, w));
                            k == l
                        })
                }
                (Value::Variant { tag: s, args: x }, Value::Variant { tag: t, args: y }) => {
                    s == t && x.len() == y.len() && {
                        todo.extend(x.iter().zip(y.iter()));
                        true
                    }
                }
                _ => false,
            };
            if !same {
                return false;
            }
        }
        true
    }
}

impl Eq for Value {}

// ── limits ────────────────────────────────────────────────────

/// The depth of a variant with the arguments `args` (see [`Value::depth`]).
pub(crate) fn args_depth(args: &[Value]) -> usize {
    match args {
        [] => 0,
        [Value::Record(r)] => r.depth(),
        _ => 1 + args.iter().map(Value::depth).max().unwrap_or(0),
    }
}

/// The error for a container nested deeper than `limits` allow.
fn too_deep(limits: &Limits) -> ValueError {
    ValueError::new(ErrorCode::NestingTooDeep, format!("nesting deeper than {} levels", limits.max_depth))
}

/// Whether this binding supports `limits` (spec §7): an error naming
/// [`crate::MAX_SUPPORTED_DEPTH`] if the depth limit is above it.
fn supported(limits: &Limits) -> Result<(), ValueError> {
    limits.unsupported().map_or(Ok(()), |reason| Err(ValueError::new(ErrorCode::UnsupportedDepth, reason)))
}

/// What may follow a value in a file, a comma and a line break, which its length counts (spec §7.2).
const AFTER: u64 = 2;

/// Whether a value whose canonical form has `written` characters is within the text limit (spec §7.2).
pub(crate) fn check_length(written: u64, limits: &Limits) -> Result<(), ValueError> {
    match written.saturating_add(AFTER) > limits.max_text_length as u64 {
        true => Err(too_long(limits)),
        false => Ok(()),
    }
}

/// `text-too-long` for a value longer than `limits` allow.
#[cold]
pub(crate) fn too_long(limits: &Limits) -> ValueError {
    let reason = format!("a value written with more than {} characters", limits.max_text_length);
    ValueError::new(ErrorCode::TextTooLong, reason)
}

/// The characters of a byte string: `x"…"`, two for each byte.
pub(crate) fn hex_length(b: &[u8]) -> u64 {
    3 + 2 * b.len() as u64
}

/// The characters of a key: bare, or as a string (spec §12).
pub(crate) fn key_length(k: &str) -> u64 {
    if crate::ser::is_bare_key(k) { k.len() as u64 } else { quoted_length(k) }
}

/// What a container records of itself when it is built: how deep it nests
/// (the upper 16 bits), and the characters it is written with (the lower 48),
/// 0 until they are first needed: a parsed container is not measured. Both
/// stop at the most their bits hold.
#[derive(Debug)]
struct Extent(AtomicU64);

impl Extent {
    const LENGTH: u64 = (1 << 48) - 1;

    const fn new(depth: usize) -> Extent {
        let depth = if depth > 0xFFFF { 0xFFFF } else { depth as u64 };
        Extent(AtomicU64::new(depth << 48))
    }

    fn depth(&self) -> usize {
        (self.0.load(Ordering::Relaxed) >> 48) as usize
    }

    fn written(&self) -> Option<u64> {
        Some(self.0.load(Ordering::Relaxed) & Extent::LENGTH).filter(|&n| n > 0)
    }

    fn record(&self, written: u64) {
        let depth = self.0.load(Ordering::Relaxed) & !Extent::LENGTH;
        self.0.store(depth | written.min(Extent::LENGTH), Ordering::Relaxed);
    }
}

impl Clone for Extent {
    fn clone(&self) -> Extent {
        Extent(AtomicU64::new(self.0.load(Ordering::Relaxed)))
    }
}

/// The parts of a container, and what it records of itself. Its copies share
/// the parts, since a value doesn't change once it is built.
#[derive(Clone)]
struct Shared<T> {
    /// None if there are none: an empty container has no allocation.
    parts: Option<Arc<[T]>>,
    extent: Extent,
}

impl<T> Shared<T> {
    /// No parts: `[]` and `{}`, one level and 2 characters.
    const fn empty() -> Shared<T> {
        Shared { parts: None, extent: Extent(AtomicU64::new(1 << 48 | 2)) }
    }

    fn new(parts: Arc<[T]>, extent: Extent) -> Shared<T> {
        Shared { parts: Some(parts).filter(|parts| !parts.is_empty()), extent }
    }

    fn as_slice(&self) -> &[T] {
        self.parts.as_deref().unwrap_or(&[])
    }

    /// The parts, to take them, if no other copy shares them.
    fn unshared(&mut self) -> Option<&mut [T]> {
        self.parts.as_mut().and_then(Arc::get_mut)
    }
}

impl<T: Part> Shared<T> {
    /// The parts: copied only if they are shared.
    fn into_vec(mut self) -> Vec<T> {
        match self.unshared() {
            Some(parts) => parts.iter_mut().map(Part::take).collect(),
            None => self.as_slice().to_vec(),
        }
    }
}

/// A part of a container.
pub(crate) trait Part: Clone {
    /// One without an allocation, for the place of a part that was taken.
    fn empty() -> Self;

    fn take(&mut self) -> Self {
        std::mem::replace(self, Self::empty())
    }
}

impl Part for Value {
    fn empty() -> Value {
        Value::Array(List::empty())
    }
}

impl Part for (String, Value) {
    fn empty() -> (String, Value) {
        (String::new(), Value::empty())
    }
}

/// The parts that `make` makes of `items`, or its first error, after which it
/// makes no more. They take one allocation, as `items` tells their number;
/// collected as a `Result`, they would take a second one.
pub(crate) fn try_parts<X, T: Part, E>(
    items: impl IntoIterator<Item = X>,
    mut make: impl FnMut(X) -> Result<T, E>,
) -> Result<Arc<[T]>, E> {
    let mut failed = None;
    let part = |x| match failed {
        None => make(x).unwrap_or_else(|e| {
            failed = Some(e);
            T::empty()
        }),
        Some(_) => T::empty(),
    };
    let parts = items.into_iter().map(part).collect();
    failed.map_or(Ok(parts), Err)
}

/// A container to measure.
#[derive(Clone, Copy)]
enum Container<'a> {
    List(&'a List),
    Record(&'a Record),
}

impl<'a> Container<'a> {
    /// The characters it is written with, if they were recorded.
    fn recorded(self) -> Option<u64> {
        match self {
            Container::List(list) => list.0.extent.written(),
            Container::Record(record) => record.extent().written(),
        }
    }

    fn record(self, written: u64) {
        match self {
            Container::List(list) => list.0.extent.record(written),
            Container::Record(record) => record.extent().record(written),
        }
    }

    /// Its brackets, commas and keys: all but its parts.
    fn own_length(self) -> u64 {
        let commas = |n: usize| n.saturating_sub(1) as u64;
        match self {
            Container::List(list) => 2 + commas(list.len()),
            Container::Record(r) => 2 + commas(r.len()) + r.keys().map(|k| key_length(k) + 1).sum::<u64>(),
        }
    }

    fn written(self) -> u64 {
        self.recorded().unwrap_or_else(|| measure(self))
    }

    fn part(self, i: usize) -> Option<&'a Value> {
        match self {
            Container::List(list) => list.get(i),
            Container::Record(record) => record.as_slice().get(i).map(|(_, v)| v),
        }
    }
}

/// The characters `root` is written with, recorded in it and in every
/// container inside it that wasn't measured yet: a stack rather than recursion.
fn measure(root: Container) -> u64 {
    // The container being measured, its next part, and the characters so far;
    // and the same for the containers around it.
    let (mut container, mut next, mut sum) = (root, 0, root.own_length());
    let mut around = Vec::new();
    loop {
        if let Some(part) = container.part(next) {
            next += 1;
            match part.measured() {
                Ok(n) => sum += n,
                Err((tag, inner)) => {
                    around.push((container, next, sum + tag));
                    (container, next, sum) = (inner, 0, inner.own_length());
                }
            }
            continue;
        }
        container.record(sum);
        match around.pop() {
            Some((outer, part, before)) => (container, next, sum) = (outer, part, before + sum),
            None => return sum,
        }
    }
}

/// Whether a number's normalized literal is within the number limits
/// (spec §7, §11): its length first (`number-too-long`), then its exponent
/// (`exponent-too-large`).
pub(crate) fn check_number(n: &str, limits: &Limits) -> Result<(), ValueError> {
    if n.len() > limits.max_number_length {
        return Err(number_too_long(limits));
    }
    if let Some((_, exp)) = n.split_once('e')
        && limits.exponent_exceeds(exp.trim_start_matches('-'))
    {
        let reason = format!("exponent larger than {}", limits.max_exponent);
        return Err(ValueError::new(ErrorCode::ExponentTooLarge, reason));
    }
    Ok(())
}

fn number_too_long(limits: &Limits) -> ValueError {
    let reason = format!("number literal longer than {} characters", limits.max_number_length);
    ValueError::new(ErrorCode::NumberTooLong, reason)
}

/// The limits under which every value that exists was built: the deepest
/// any can be is [`MAX_SUPPORTED_DEPTH`], and no other limit is checked
/// again. For containers built from the parts of an existing value.
pub(crate) fn any() -> Limits {
    Limits {
        max_depth: MAX_SUPPORTED_DEPTH,
        max_number_length: usize::MAX,
        max_exponent: u64::MAX,
        max_text_length: usize::MAX,
    }
}

// ── strings ───────────────────────────────────────────────────

/// The text of a string: written as a value, no longer than the text limit
/// (spec §7.2). It derefs to its `str`, and compares with one: `text == "Ada"`.
///
/// ```
/// use haus::Text;
/// let t = Text::new("Ada").unwrap();
/// assert!(t == "Ada" && t.len() == 3);
/// let limits = haus::Limits { max_text_length: 6, ..haus::Limits::default() };
/// assert_eq!(Text::with_limits("Ada", &limits).unwrap_err().code, haus::ErrorCode::TextTooLong);
/// ```
#[derive(Clone, Default, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct Text(String);

impl Text {
    /// The text `s`, if the string is written with at most 16 Mi − 2 characters (`text-too-long`).
    pub fn new(s: impl Into<String>) -> Result<Text, ValueError> {
        Text::with_limits(s, &Limits::default())
    }

    /// The text `s`, within the text limit of `limits`.
    pub fn with_limits(s: impl Into<String>, limits: &Limits) -> Result<Text, ValueError> {
        /// The most characters a byte of a string is written with: `\u{7F}`.
        const WIDEST: usize = 6;
        let s = s.into();
        // Measured only where its bytes could be too long.
        if s.len() >= limits.max_text_length / WIDEST {
            check_length(quoted_length(&s), limits)?;
        }
        Ok(Text(s))
    }

    /// Text checked already (by the parser, or against an encoder's limits).
    pub(crate) fn from_checked(s: String) -> Text {
        Text(s)
    }

    pub fn as_str(&self) -> &str {
        &self.0
    }

    pub fn into_string(self) -> String {
        self.0
    }
}

impl Deref for Text {
    type Target = str;
    fn deref(&self) -> &str {
        &self.0
    }
}

impl AsRef<str> for Text {
    fn as_ref(&self) -> &str {
        &self.0
    }
}

impl Borrow<str> for Text {
    fn borrow(&self) -> &str {
        &self.0
    }
}

impl fmt::Display for Text {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.0)
    }
}

/// As a `String`: `"Ada"`.
impl fmt::Debug for Text {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        fmt::Debug::fmt(&self.0, f)
    }
}

impl PartialEq<str> for Text {
    fn eq(&self, other: &str) -> bool {
        self.0 == other
    }
}

impl PartialEq<&str> for Text {
    fn eq(&self, other: &&str) -> bool {
        self.0 == *other
    }
}

impl PartialEq<String> for Text {
    fn eq(&self, other: &String) -> bool {
        self.0 == *other
    }
}

#[allow(unknown_lints, clippy::try_from_instead_of_from_str)]
impl TryFrom<&str> for Text {
    type Error = ValueError;
    fn try_from(s: &str) -> Result<Text, ValueError> {
        Text::new(s)
    }
}

impl TryFrom<String> for Text {
    type Error = ValueError;
    fn try_from(s: String) -> Result<Text, ValueError> {
        Text::new(s)
    }
}

impl From<Text> for String {
    fn from(t: Text) -> String {
        t.0
    }
}

/// The bytes of a byte string: about half the text limit at most, since each
/// byte is written as two hex digits (spec §7.2). It derefs to its `[u8]`.
#[derive(Clone, Default, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct ByteString(Vec<u8>);

impl ByteString {
    /// The bytes `b`, if they are written with at most 16 Mi − 2 characters (`text-too-long`).
    pub fn new(b: impl Into<Vec<u8>>) -> Result<ByteString, ValueError> {
        ByteString::with_limits(b, &Limits::default())
    }

    /// The bytes `b`, within the text limit of `limits`.
    pub fn with_limits(b: impl Into<Vec<u8>>, limits: &Limits) -> Result<ByteString, ValueError> {
        let b = b.into();
        check_length(hex_length(&b), limits)?;
        Ok(ByteString(b))
    }

    /// Bytes checked already (by the parser, or against an encoder's limits).
    pub(crate) fn from_checked(b: Vec<u8>) -> ByteString {
        ByteString(b)
    }

    pub fn as_slice(&self) -> &[u8] {
        &self.0
    }

    pub fn into_vec(self) -> Vec<u8> {
        self.0
    }
}

impl Deref for ByteString {
    type Target = [u8];
    fn deref(&self) -> &[u8] {
        &self.0
    }
}

impl AsRef<[u8]> for ByteString {
    fn as_ref(&self) -> &[u8] {
        &self.0
    }
}

/// As a `Vec<u8>`: `[11, 52]`.
impl fmt::Debug for ByteString {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        fmt::Debug::fmt(&self.0, f)
    }
}

impl PartialEq<[u8]> for ByteString {
    fn eq(&self, other: &[u8]) -> bool {
        self.0 == other
    }
}

impl TryFrom<Vec<u8>> for ByteString {
    type Error = ValueError;
    fn try_from(b: Vec<u8>) -> Result<ByteString, ValueError> {
        ByteString::new(b)
    }
}

impl TryFrom<&[u8]> for ByteString {
    type Error = ValueError;
    fn try_from(b: &[u8]) -> Result<ByteString, ValueError> {
        ByteString::new(b)
    }
}

// ── lists ─────────────────────────────────────────────────────

/// The elements of an array, or the arguments of a variant: values in
/// order, nested at most the depth limit and written no longer than the text
/// limit (spec §7). It records its depth, one more than its deepest part's
/// (see [`Value::depth`]), and its length ([`Value::length`]), and derefs to
/// `[Value]`.
///
/// ```
/// use haus::{List, Value};
/// let mut deep = Value::from(1);
/// for _ in 0..256 {
///     deep = List::new(vec![deep]).unwrap().into();
/// }
/// assert_eq!(deep.depth(), 256);
/// assert_eq!(List::new(vec![deep]).unwrap_err().code, haus::ErrorCode::NestingTooDeep);
/// ```
#[derive(Clone)]
pub struct List(Shared<Value>);

/// The same values in the same order.
impl PartialEq for List {
    fn eq(&self, other: &List) -> bool {
        self.as_slice() == other.as_slice()
    }
}

impl Eq for List {}

impl List {
    /// The values `items`, if, as an array, they nest at most 256 levels
    /// (`nesting-too-deep`) and are written with at most 16 Mi − 2
    /// characters (`text-too-long`).
    pub fn new(items: Vec<Value>) -> Result<List, ValueError> {
        List::with_limits(items, &Limits::default())
    }

    /// The values `items`, nested within the depth limit and written within
    /// the text limit of `limits`. Only the depth and the length are checked:
    /// each part was checked when it was built, and keeps the limits it was
    /// built with (spec §7).
    pub fn with_limits(items: Vec<Value>, limits: &Limits) -> Result<List, ValueError> {
        supported(limits)?;
        let list = List::from_checked(items);
        if list.depth() > limits.max_depth {
            return Err(too_deep(limits));
        }
        check_length(Container::List(&list).written(), limits)?;
        Ok(list)
    }

    /// No values: `[]`, or a bare tag's payload.
    pub const fn empty() -> List {
        List(Shared::empty())
    }

    /// Values whose depth was checked already (by the parser, or against an
    /// encoder's limits): the depth is recorded, the length when it is needed.
    pub(crate) fn from_checked(items: impl Into<Arc<[Value]>>) -> List {
        let items = items.into();
        let deepest = items.iter().map(Value::depth).max().unwrap_or(0);
        List(Shared::new(items, Extent::new(deepest + 1)))
    }

    /// Parts of a value that was decoded, no deeper than it: decoding checks
    /// no limit of a value that exists (spec §7.2).
    #[doc(hidden)]
    pub fn of_decoded(items: Vec<Value>) -> List {
        List::from_checked(items)
    }

    /// How deep the values nest as an array: one more than the deepest.
    pub fn depth(&self) -> usize {
        self.0.extent.depth()
    }

    pub fn as_slice(&self) -> &[Value] {
        self.0.as_slice()
    }

    /// The values, copied only if a copy of the list shares them.
    pub fn into_vec(self) -> Vec<Value> {
        self.0.into_vec()
    }
}

/// No values: `[]`, or a bare tag's payload.
impl Default for List {
    fn default() -> List {
        List::empty()
    }
}

impl Deref for List {
    type Target = [Value];
    fn deref(&self) -> &[Value] {
        self.as_slice()
    }
}

impl AsRef<[Value]> for List {
    fn as_ref(&self) -> &[Value] {
        self.as_slice()
    }
}

/// As a `Vec<Value>`.
impl fmt::Debug for List {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        fmt::Debug::fmt(&ItemsAt(self, 1), f)
    }
}

impl TryFrom<Vec<Value>> for List {
    type Error = ValueError;
    fn try_from(items: Vec<Value>) -> Result<List, ValueError> {
        List::new(items)
    }
}

impl IntoIterator for List {
    type Item = Value;
    type IntoIter = std::vec::IntoIter<Value>;
    fn into_iter(self) -> Self::IntoIter {
        self.into_vec().into_iter()
    }
}

impl<'a> IntoIterator for &'a List {
    type Item = &'a Value;
    type IntoIter = std::slice::Iter<'a, Value>;
    fn into_iter(self) -> Self::IntoIter {
        self.as_slice().iter()
    }
}

// ── numbers ───────────────────────────────────────────────────

/// A number: a number literal, normalized as the parser reads it (spec §2),
/// within the number and text limits on that form (spec §7). Digit separators are
/// removed, the exponent is written `e` with no `+` or leading zeros, and
/// hex and binary literals are decimal integers; the scale stays (`19.90`
/// is not `19.9`).
///
/// ```
/// use haus::Number;
/// assert_eq!(Number::new("1E+05").unwrap(), "1e5");
/// assert_eq!(Number::new("0xFF").unwrap(), "255");
/// assert_eq!(Number::new("1_000.50").unwrap(), "1000.50");
/// assert_eq!(Number::from(-7).as_str(), "-7");
/// assert!(Number::new("01").is_err() && Number::new("NaN").is_err() && Number::new("").is_err());
/// assert_eq!(Number::new(&"9".repeat(1001)).unwrap_err().code, haus::ErrorCode::NumberTooLong);
/// assert_eq!(Number::new("1e9999").unwrap_err().code, haus::ErrorCode::ExponentTooLarge);
/// ```
#[derive(Clone, PartialEq, Eq, Hash)]
pub struct Number(String);

impl Number {
    /// The number of a literal (`1E+05`, `0xFF`, `1_000`), normalized
    /// (`1e5`, `255`, `1000`). Fails if `literal` isn't one number literal
    /// (`invalid-number`): `01`, `NaN`, `1.`, ` 1`, the empty text; and if
    /// its normalized literal is beyond the default number limits:
    /// longer than 1000 characters (`number-too-long`), or with an exponent
    /// above 6144 (`exponent-too-large`).
    pub fn new(literal: &str) -> Result<Number, ValueError> {
        Number::with_limits(literal, &Limits::default())
    }

    /// [`Number::new`], within the number and text limits of `limits`.
    pub fn with_limits(literal: &str, limits: &Limits) -> Result<Number, ValueError> {
        let n = Number::parse(literal, limits)?;
        check_number(&n.0, limits)?;
        check_length(n.len() as u64, limits)?;
        Ok(n)
    }

    /// The number of a literal, normalized; [`check_number`] checks it.
    fn parse(literal: &str, limits: &Limits) -> Result<Number, ValueError> {
        if plain_decimal(literal.as_bytes()) == Some(literal.len()) || is_normalized(literal) {
            return Ok(Number(literal.to_owned()));
        }
        match crate::parser::number_literal(literal, limits) {
            Some(Ok(n)) => Ok(n),
            Some(Err(crate::parser::TooLong)) => Err(number_too_long(limits)),
            None => Err(ValueError::new(
                ErrorCode::InvalidNumber,
                format!("invalid number '{}': not a number literal", shown(literal)),
            )),
        }
    }

    /// A literal the parser normalized, or one made normalized.
    pub(crate) fn from_normalized(text: String) -> Number {
        debug_assert!(is_normalized(&text), "{text:?} is a normalized literal");
        Number(text)
    }

    /// The normalized literal: `1e5`.
    pub fn as_str(&self) -> &str {
        &self.0
    }

    pub fn into_string(self) -> String {
        self.0
    }
}

macro_rules! integers {
    ($($t:ty),*) => {$(
        impl From<$t> for Number {
            fn from(n: $t) -> Number {
                Number(n.to_string())
            }
        }
        impl From<$t> for Value {
            fn from(n: $t) -> Value {
                Value::Number(n.into())
            }
        }
    )*};
}
integers!(i8, i16, i32, i64, i128, isize, u8, u16, u32, u64, u128, usize);

impl FromStr for Number {
    type Err = ValueError;
    fn from_str(literal: &str) -> Result<Number, ValueError> {
        Number::new(literal)
    }
}

impl TryFrom<&str> for Number {
    type Error = ValueError;
    fn try_from(literal: &str) -> Result<Number, ValueError> {
        Number::new(literal)
    }
}

/// The normalized literal.
impl Deref for Number {
    type Target = str;
    fn deref(&self) -> &str {
        &self.0
    }
}

impl AsRef<str> for Number {
    fn as_ref(&self) -> &str {
        &self.0
    }
}

/// The normalized literal: `1e5`.
impl fmt::Display for Number {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.0)
    }
}

/// The literal, as it is written: `Number(1e5)` in a [`Value`].
impl fmt::Debug for Number {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.0)
    }
}

/// Whether the normalized literal is `other`, as written (`"1e5"`, not `"1E5"`).
impl PartialEq<str> for Number {
    fn eq(&self, other: &str) -> bool {
        self.0 == other
    }
}

impl PartialEq<&str> for Number {
    fn eq(&self, other: &&str) -> bool {
        self.0 == *other
    }
}

/// Whether `text` is a normalized literal (spec §2), as the parser gives it:
/// `-?(0|[1-9][0-9]*)(.[0-9]+)?(e(0|-?[1-9][0-9]*))?`.
pub(crate) fn is_normalized(text: &str) -> bool {
    fn whole(s: &str) -> bool {
        s == "0" || (s.starts_with(|c: char| ('1'..='9').contains(&c)) && s.bytes().all(|c| c.is_ascii_digit()))
    }
    let (mantissa, exp) = text.split_once('e').map_or((text, None), |(m, e)| (m, Some(e)));
    let mantissa = mantissa.strip_prefix('-').unwrap_or(mantissa);
    let (int, frac) = mantissa.split_once('.').map_or((mantissa, None), |(i, f)| (i, Some(f)));
    whole(int)
        && frac.is_none_or(|f| !f.is_empty() && f.bytes().all(|c| c.is_ascii_digit()))
        && exp.is_none_or(|e| whole(e) || e.strip_prefix('-').is_some_and(|d| d != "0" && whole(d)))
}

// ── tags ──────────────────────────────────────────────────────

/// A tag name: `[A-Z][A-Za-z0-9_]*` (spec §4), within the text limit. It
/// derefs to its `str`, and compares with one: `tag == "None"`.
///
/// ```
/// use haus::Tag;
/// let tag = Tag::new("EUR").unwrap();
/// assert!(tag == "EUR" && tag.len() == 3);
/// assert!(Tag::new("eur").is_err() && Tag::new("E-R").is_err() && Tag::new("").is_err());
/// ```
#[derive(Clone, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct Tag(String);

impl Tag {
    /// The tag `name`. Fails if it isn't a tag name (`invalid-tag`, checked
    /// first), or is longer than 16 Mi − 2 characters (`text-too-long`).
    pub fn new(name: &str) -> Result<Tag, ValueError> {
        Tag::with_limits(name, &Limits::default())
    }

    /// [`Tag::new`], within the text limit of `limits`.
    pub fn with_limits(name: &str, limits: &Limits) -> Result<Tag, ValueError> {
        if !is_tag(name) {
            return Err(invalid_tag(name));
        }
        check_length(name.len() as u64, limits)?;
        Ok(Tag(name.to_owned()))
    }

    /// A name the parser read, or one known to be a tag name.
    pub(crate) fn from_valid(name: String) -> Tag {
        debug_assert!(is_tag(&name), "{name:?} is a tag name");
        Tag(name)
    }

    pub fn as_str(&self) -> &str {
        &self.0
    }

    pub fn into_string(self) -> String {
        self.0
    }
}

/// Whether `name` is a tag name: `[A-Z][A-Za-z0-9_]*`.
pub(crate) fn is_tag(name: &str) -> bool {
    name.as_bytes().first().is_some_and(u8::is_ascii_uppercase) && name.bytes().all(is_ident)
}

fn invalid_tag(name: &str) -> ValueError {
    let reason = format!("invalid tag '{}': a tag is A to Z, then letters, digits and _", shown(name));
    ValueError::new(ErrorCode::InvalidTag, reason)
}

impl FromStr for Tag {
    type Err = ValueError;
    fn from_str(name: &str) -> Result<Tag, ValueError> {
        Tag::new(name)
    }
}

impl TryFrom<&str> for Tag {
    type Error = ValueError;
    fn try_from(name: &str) -> Result<Tag, ValueError> {
        Tag::new(name)
    }
}

impl TryFrom<String> for Tag {
    type Error = ValueError;
    fn try_from(name: String) -> Result<Tag, ValueError> {
        Tag::new(&name)
    }
}

impl Deref for Tag {
    type Target = str;
    fn deref(&self) -> &str {
        &self.0
    }
}

impl AsRef<str> for Tag {
    fn as_ref(&self) -> &str {
        &self.0
    }
}

impl Borrow<str> for Tag {
    fn borrow(&self) -> &str {
        &self.0
    }
}

impl fmt::Display for Tag {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.0)
    }
}

/// The name, as it is written: `Variant { tag: Some, … }` in a [`Value`].
impl fmt::Debug for Tag {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.0)
    }
}

impl PartialEq<str> for Tag {
    fn eq(&self, other: &str) -> bool {
        self.0 == other
    }
}

impl PartialEq<&str> for Tag {
    fn eq(&self, other: &&str) -> bool {
        self.0 == *other
    }
}

impl PartialEq<Tag> for str {
    fn eq(&self, other: &Tag) -> bool {
        self == other.0
    }
}

impl PartialEq<Tag> for &str {
    fn eq(&self, other: &Tag) -> bool {
        *self == other.0
    }
}

// ── records ───────────────────────────────────────────────────

/// A record: fields in order, each key once (spec §1), nested at most the
/// depth limit and written no longer than the text limit (spec §7).
///
/// ```
/// use haus::{Record, Value};
/// let mut r = Record::new();
/// r.insert("name", "Ada").unwrap();
/// r.insert("born", 1815).unwrap();
/// assert_eq!(r.get("born"), Some(&Value::from(1815)));
/// assert_eq!(r.keys().collect::<Vec<_>>(), ["name", "born"]);
/// assert!(r.insert("name", "Grace").is_err());
/// assert!(Record::from_fields([("a", Value::from(1)), ("a", Value::from(2))]).is_err());
/// ```
pub struct Record(Fields);

enum Fields {
    /// Shared with the record's copies.
    Shared(Shared<(String, Value)>),
    /// While [`Record::insert`] adds to them.
    Growing(Growing),
}

/// The fields of a record that grows, with room for more.
struct Growing {
    fields: Vec<(String, Value)>,
    /// The keys, chained, once there are more than a few: each insert then
    /// compares its key with a few others only.
    keys: Option<Box<Keys>>,
    extent: Extent,
}

impl Record {
    /// A record without fields.
    pub fn new() -> Record {
        Record(Fields::Shared(Shared::empty()))
    }

    /// A record of `fields`, in order. Fails if a key is there twice
    /// (`duplicate-key`; finding that takes time linear in the keys), or the
    /// record nests deeper than 256 levels (`nesting-too-deep`) or is
    /// written with more than 16 Mi − 2 characters (`text-too-long`).
    pub fn from_fields<K: Into<String>>(fields: impl IntoIterator<Item = (K, Value)>) -> Result<Record, ValueError> {
        Record::from_fields_with(fields, &Limits::default())
    }

    /// [`Record::from_fields`], within `limits`: the record's depth and
    /// length. The values were checked when they were built.
    pub fn from_fields_with<K: Into<String>>(
        fields: impl IntoIterator<Item = (K, Value)>,
        limits: &Limits,
    ) -> Result<Record, ValueError> {
        supported(limits)?;
        let record = Record::distinct(fields.into_iter().map(|(k, v)| (k.into(), v)).collect::<Arc<[_]>>())?;
        if record.depth() > limits.max_depth {
            return Err(too_deep(limits));
        }
        check_length(Container::Record(&record).written(), limits)?;
        Ok(record)
    }

    /// Fields whose depth was checked, if no key is there twice.
    pub(crate) fn distinct(fields: impl Into<Arc<[(String, Value)]>>) -> Result<Record, ValueError> {
        let fields = fields.into();
        match first_repeated(&fields) {
            Some(i) => Err(duplicate_key(&fields[i].0)),
            None => Ok(Record::from_unique(fields)),
        }
    }

    /// Fields whose keys are known to be unique, and whose depth was checked
    /// (the parser, an encoder): the depth is recorded, the length when it
    /// is needed.
    pub(crate) fn from_unique(fields: impl Into<Arc<[(String, Value)]>>) -> Record {
        let fields = fields.into();
        let deepest = fields.iter().map(|(_, v)| v.depth()).max().unwrap_or(0);
        Record(Fields::Shared(Shared::new(fields, Extent::new(deepest + 1))))
    }

    /// The record with its fields shared by its copies: it grows no more.
    fn finished(self) -> Record {
        match self.0 {
            Fields::Shared(_) => self,
            Fields::Growing(growing) => Record(Fields::Shared(Shared::new(growing.fields.into(), growing.extent))),
        }
    }

    /// The fields to add to, taken from the copies of the record if they share them.
    fn growing(&mut self) -> &mut Growing {
        if let Fields::Shared(shared) = &mut self.0 {
            let shared = std::mem::replace(shared, Shared::empty());
            let extent = shared.extent.clone();
            self.0 = Fields::Growing(Growing { fields: shared.into_vec(), keys: None, extent });
        }
        match &mut self.0 {
            Fields::Growing(growing) => growing,
            Fields::Shared(_) => unreachable!("the fields grow"),
        }
    }

    /// The fields, to take their values, if no other copy shares them.
    fn unshared(&mut self) -> Option<&mut [(String, Value)]> {
        match &mut self.0 {
            Fields::Shared(shared) => shared.unshared(),
            Fields::Growing(growing) => Some(&mut growing.fields),
        }
    }

    fn extent(&self) -> &Extent {
        match &self.0 {
            Fields::Shared(shared) => &shared.extent,
            Fields::Growing(growing) => &growing.extent,
        }
    }

    /// Fields of a record that was decoded: their keys are unique, and it is
    /// no deeper than it (see [`List::of_decoded`]).
    #[doc(hidden)]
    pub fn of_decoded(fields: Vec<(String, Value)>) -> Record {
        Record::from_unique(fields)
    }

    /// Adds a field after the others. Fails if the record has the key
    /// already (`duplicate-key`), if the value isn't one ([`IntoValue`]), or
    /// if the record would nest deeper than 256 levels (`nesting-too-deep`)
    /// or be longer than the text limit (`text-too-long`), leaving it as it
    /// was. It never replaces a field's value. Takes time linear in the
    /// field, not in the record.
    pub fn insert(&mut self, key: impl Into<String>, value: impl IntoValue) -> Result<(), ValueError> {
        self.insert_with(key, value, &Limits::default())
    }

    /// [`Record::insert`], within the depth and text limits of `limits`.
    pub fn insert_with(
        &mut self,
        key: impl Into<String>,
        value: impl IntoValue,
        limits: &Limits,
    ) -> Result<(), ValueError> {
        supported(limits)?;
        // A record that grows is copied by `clone`: one inside another would be copied with it.
        let (key, mut value) = (key.into(), value.into_value()?);
        if let Value::Record(r) = &mut value {
            *r = std::mem::take(r).finished();
        }
        let depth = value.depth() + 1;
        if depth > limits.max_depth {
            return Err(too_deep(limits));
        }
        let before = Container::Record(self).written();
        let growing = self.growing();
        let comma = u64::from(!growing.fields.is_empty());
        let written = before + comma + key_length(&key) + 1 + value.written();
        check_length(written, limits)?;
        let fields = &growing.fields;
        let new = match &mut growing.keys {
            Some(keys) => keys.insert(fields, &key),
            None if fields.len() < FEW => !fields.iter().any(|(k, _)| *k == key),
            None => growing.keys.insert(Box::new(Keys::of(fields))).insert(fields, &key),
        };
        if !new {
            return Err(duplicate_key(&key));
        }
        growing.fields.push((key, value));
        growing.extent = Extent::new(growing.extent.depth().max(depth));
        growing.extent.record(written);
        Ok(())
    }

    /// How deep the record nests: one more than its deepest field.
    pub fn depth(&self) -> usize {
        self.extent().depth()
    }

    /// The value of field `key`.
    pub fn get(&self, key: &str) -> Option<&Value> {
        self.as_slice().iter().find(|(k, _)| k == key).map(|(_, v)| v)
    }

    pub fn contains_key(&self, key: &str) -> bool {
        self.get(key).is_some()
    }

    pub fn len(&self) -> usize {
        self.as_slice().len()
    }

    pub fn is_empty(&self) -> bool {
        self.as_slice().is_empty()
    }

    /// The fields, in order.
    pub fn iter(&self) -> std::slice::Iter<'_, (String, Value)> {
        self.as_slice().iter()
    }

    /// The keys, in order.
    pub fn keys(&self) -> impl Iterator<Item = &str> {
        self.as_slice().iter().map(|(k, _)| k.as_str())
    }

    /// The values, in order.
    pub fn values(&self) -> impl Iterator<Item = &Value> {
        self.as_slice().iter().map(|(_, v)| v)
    }

    /// The fields, in order.
    pub fn as_slice(&self) -> &[(String, Value)] {
        match &self.0 {
            Fields::Shared(shared) => shared.as_slice(),
            Fields::Growing(growing) => &growing.fields,
        }
    }

    /// The fields, in order, copied only if a copy of the record shares them.
    pub fn into_fields(self) -> Vec<(String, Value)> {
        match self.0 {
            Fields::Shared(shared) => shared.into_vec(),
            Fields::Growing(growing) => growing.fields,
        }
    }
}

impl Default for Record {
    fn default() -> Record {
        Record::new()
    }
}

fn duplicate_key(key: &str) -> ValueError {
    ValueError::new(ErrorCode::DuplicateKey, format!("duplicate key '{}'", shown(key)))
}

/// The copy shares the fields, unless [`Record::insert`] added to them: a
/// record that grows is copied, field by field.
impl Clone for Record {
    fn clone(&self) -> Record {
        match &self.0 {
            Fields::Shared(shared) => Record(Fields::Shared(shared.clone())),
            Fields::Growing(growing) => {
                Record(Fields::Shared(Shared::new(growing.fields[..].into(), growing.extent.clone())))
            }
        }
    }
}

/// The same fields in the same order.
impl PartialEq for Record {
    fn eq(&self, other: &Record) -> bool {
        self.as_slice() == other.as_slice()
    }
}

impl Eq for Record {}

/// The fields, as a map: the first [`crate::DEBUG_DEPTH`] levels (see [`Value`]).
impl fmt::Debug for Record {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        fmt::Debug::fmt(&FieldsAt(self, 1), f)
    }
}

impl TryFrom<Vec<(String, Value)>> for Record {
    type Error = ValueError;
    fn try_from(fields: Vec<(String, Value)>) -> Result<Record, ValueError> {
        Record::from_fields(fields)
    }
}

/// The map's entries, in key order: its keys are unique.
impl TryFrom<BTreeMap<String, Value>> for Record {
    type Error = ValueError;
    fn try_from(map: BTreeMap<String, Value>) -> Result<Record, ValueError> {
        Record::from_fields(map)
    }
}

impl IntoIterator for Record {
    type Item = (String, Value);
    type IntoIter = std::vec::IntoIter<(String, Value)>;
    fn into_iter(self) -> Self::IntoIter {
        self.into_fields().into_iter()
    }
}

impl<'a> IntoIterator for &'a Record {
    type Item = &'a (String, Value);
    type IntoIter = std::slice::Iter<'a, (String, Value)>;
    fn into_iter(self) -> Self::IntoIter {
        self.as_slice().iter()
    }
}
