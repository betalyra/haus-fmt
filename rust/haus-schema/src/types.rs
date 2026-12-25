//! Resolved types: what a schema means once its names are looked up, its
//! imports loaded and its generic types applied (spec §14, "The compiled
//! schema"). They carry no attributes, only what tools need of them: whether
//! a field, tag or type is deprecated. Decoding never looks at that.
//!
//! The types of a schema are the nodes of a graph, which the
//! [`Schema`](crate::Schema) holds in one list. A type names those inside it
//! by their numbers ([`TypeId`]), and a named type by its instance
//! ([`InstanceId`]), so nothing is copied that is used twice, a type can lead
//! back to itself, and none is nested in another: no chain of types, however
//! long, is followed on the call stack, not even to free it.

use std::collections::HashMap;
use std::sync::Arc;

/// A built-in type of the prelude without parameters (spec §13).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Builtin {
    String,
    Bytes,
    Bool,
    Decimal,
    Int,
    Int8,
    Int16,
    Int32,
    Int64,
    UInt8,
    UInt16,
    UInt32,
    UInt64,
    Float32,
    Float64,
    Any,
}

impl Builtin {
    pub const ALL: [Builtin; 16] = [
        Builtin::String,
        Builtin::Bytes,
        Builtin::Bool,
        Builtin::Decimal,
        Builtin::Int,
        Builtin::Int8,
        Builtin::Int16,
        Builtin::Int32,
        Builtin::Int64,
        Builtin::UInt8,
        Builtin::UInt16,
        Builtin::UInt32,
        Builtin::UInt64,
        Builtin::Float32,
        Builtin::Float64,
        Builtin::Any,
    ];

    /// Its name in schemas: `UInt8`.
    pub fn name(self) -> &'static str {
        match self {
            Builtin::String => "String",
            Builtin::Bytes => "Bytes",
            Builtin::Bool => "Bool",
            Builtin::Decimal => "Decimal",
            Builtin::Int => "Int",
            Builtin::Int8 => "Int8",
            Builtin::Int16 => "Int16",
            Builtin::Int32 => "Int32",
            Builtin::Int64 => "Int64",
            Builtin::UInt8 => "UInt8",
            Builtin::UInt16 => "UInt16",
            Builtin::UInt32 => "UInt32",
            Builtin::UInt64 => "UInt64",
            Builtin::Float32 => "Float32",
            Builtin::Float64 => "Float64",
            Builtin::Any => "Any",
        }
    }

    /// The built-in type called `name`.
    pub fn from_name(name: &str) -> Option<Builtin> {
        Builtin::ALL.into_iter().find(|b| b.name() == name)
    }
}

/// A type of a schema, by its number: [`Schema::ty`](crate::Schema::ty).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct TypeId(pub(crate) u32);

/// A named type applied to its arguments, by its number: [`Schema::instance`](crate::Schema::instance).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct InstanceId(pub(crate) u32);

impl TypeId {
    pub(crate) fn index(self) -> usize {
        self.0 as usize
    }
}

impl InstanceId {
    pub(crate) fn index(self) -> usize {
        self.0 as usize
    }
}

/// A type.
#[derive(Debug, Clone)]
pub enum Type {
    Builtin(Builtin),
    /// A type of std/time: `Date`, `Instant`, …
    Time(&'static str),
    Array(TypeId),
    Map(TypeId),
    Maybe(TypeId),
    /// `Secret a`: the same data as `a`, never shown (spec §15).
    Secret(TypeId),
    Record(Record),
    /// Also `Result e a`, as `closed < Err e | Ok a >`.
    Variant(Variant),
    /// A named type: `Comment`, `List Int`. Recursive types refer to themselves this way.
    Ref(InstanceId),
    /// A type parameter, by its name: only in the template of a generic type.
    Param(Arc<str>),
    /// A generic type applied to arguments, in the template of a generic
    /// type: its template, and the arguments. Its instances are made where
    /// that generic type is applied (spec §14, "Instances").
    Applied(InstanceId, Arc<[TypeId]>),
}

/// The keys and tags of a schema, each with its number: a name is read and
/// hashed once, where it is written, and members are told apart by numbers.
/// The hash is std's, with a seed of its own: no names can be made to collide.
#[derive(Debug, Clone, Default)]
pub(crate) struct Names(HashMap<Arc<str>, u32>);

impl Names {
    /// The number of `name`, a new one if it is new, and its shared text.
    pub(crate) fn add(&mut self, name: &str) -> (u32, Arc<str>) {
        if let Some((text, &sym)) = self.0.get_key_value(name) {
            return (sym, text.clone());
        }
        let (sym, text) = (self.0.len() as u32, Arc::<str>::from(name));
        self.0.insert(text.clone(), sym);
        (sym, text)
    }

    pub(crate) fn len(&self) -> usize {
        self.0.len()
    }

    /// The place of the member called `name` of a record or variant whose
    /// members have the names `members` and the index `index`: one look-up,
    /// however many there are (spec §9.8).
    #[inline]
    fn place<'m>(
        &self,
        name: &str,
        mut members: impl ExactSizeIterator<Item = &'m Arc<str>>,
        index: &[(u32, u32)],
    ) -> Option<usize> {
        if index.is_empty() {
            return members.position(|m| **m == *name);
        }
        let sym = *self.0.get(name)?;
        index.binary_search_by_key(&sym, |&(sym, _)| sym).ok().map(|i| index[i].1 as usize)
    }
}

/// Up to so many members are looked through, more have an index.
const FEW: usize = 8;

/// The members' names by number, each with its place, in order; empty for a few.
fn index(syms: impl ExactSizeIterator<Item = u32>) -> Box<[(u32, u32)]> {
    if syms.len() <= FEW {
        return Box::default();
    }
    let mut index: Vec<(u32, u32)> = syms.zip(0..).collect();
    index.sort_unstable();
    index.into()
}

/// `{ … }` or `closed { … }`, its spreads copied in.
#[derive(Debug, Clone)]
pub struct Record {
    /// Other fields are an error; an open record ignores them.
    pub closed: bool,
    pub fields: Vec<Field>,
    index: Box<[(u32, u32)]>,
    /// How many fields aren't optional.
    required: u32,
}

impl Record {
    /// The record with the fields `fields`, whose keys are all different.
    pub(crate) fn new(closed: bool, fields: Vec<Field>) -> Record {
        let required = fields.iter().filter(|f| !f.optional).count() as u32;
        let index = index(fields.iter().map(|f| f.sym));
        Record { closed, fields, index, required }
    }

    /// The field `key`, found by going through the fields.
    pub fn field(&self, key: &str) -> Option<&Field> {
        self.fields.iter().find(|f| *f.key == *key)
    }

    /// The place of the field `key`, looked up. As the fields of a value
    /// mostly come in the order of the type, the few from `next` on are
    /// looked at first: the place after that of the field before it.
    #[inline]
    pub(crate) fn position(&self, key: &str, next: usize, names: &Names) -> Option<usize> {
        let few = self.fields.iter().enumerate().skip(next).take(FEW);
        if let Some((i, _)) = few.into_iter().find(|(_, f)| *f.key == *key) {
            return Some(i);
        }
        names.place(key, self.fields.iter().map(|f| &f.key), &self.index)
    }

    pub(crate) fn required(&self) -> usize {
        self.required as usize
    }
}

#[derive(Debug, Clone)]
pub struct Field {
    pub key: Arc<str>,
    /// The key's number among the schema's [`Names`].
    pub(crate) sym: u32,
    /// `key?: T`: it may be missing.
    pub optional: bool,
    pub ty: TypeId,
    pub deprecated: Option<Deprecation>,
}

/// `< … >` or `closed < … >`, its spreads copied in.
#[derive(Debug, Clone)]
pub struct Variant {
    /// Other tags are unknown values; in a closed variant they are errors.
    pub open: bool,
    pub cases: Vec<Case>,
    index: Box<[(u32, u32)]>,
}

impl Variant {
    /// The variant with the cases `cases`, whose tags are all different.
    pub(crate) fn new(open: bool, cases: Vec<Case>) -> Variant {
        let index = index(cases.iter().map(|c| c.sym));
        Variant { open, cases, index }
    }

    /// The case of `tag`, found by going through the cases.
    pub fn case(&self, tag: &str) -> Option<&Case> {
        self.cases.iter().find(|c| *c.tag == *tag)
    }

    /// The case of `tag`, looked up: dispatch is one look-up (spec §9.8).
    #[inline]
    pub(crate) fn find(&self, tag: &str, names: &Names) -> Option<&Case> {
        names.place(tag, self.cases.iter().map(|c| &c.tag), &self.index).map(|i| &self.cases[i])
    }
}

#[derive(Debug, Clone)]
pub struct Case {
    pub tag: Arc<str>,
    /// The tag's number among the schema's [`Names`].
    pub(crate) sym: u32,
    pub payload: Payload,
    pub deprecated: Option<Deprecation>,
}

/// What a tag takes.
#[derive(Debug, Clone)]
pub enum Payload {
    /// `Tag`.
    None,
    /// `Tag { … }`: one record, the record type written there or a named type
    /// that stands for one (`Wrap Box` with `type Box = { … }`, through
    /// aliases, or an applied name that gives one, `Found (Page Int)`): a
    /// record case (spec §15), whose type resolves to a [`Type::Record`]. A
    /// type parameter is never one, even where its argument is a record.
    Record(TypeId),
    /// `Tag A B`: exactly these values.
    Positional(Arc<[TypeId]>),
}

/// `@deprecated` or `@deprecated("why")` (spec §14).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Deprecation {
    /// Why, and what to use instead: at most 512 characters, none of them a control.
    pub message: Option<Arc<str>>,
}

impl Deprecation {
    /// What tools say about a use of `name`: `mail is deprecated: use email`,
    /// the text whole (spec §9, item 2).
    pub fn note(&self, name: &str) -> String {
        match self.message.as_deref().filter(|m| !m.is_empty()) {
            Some(why) => format!("{name} is deprecated: {why}"),
            None => format!("{name} is deprecated"),
        }
    }
}

/// A named type applied to arguments: its body with the parameters replaced.
#[derive(Debug, Clone)]
pub struct Instance {
    pub name: Arc<str>,
    /// The type's id, the same in every language (spec §13.3): `@haus-fmt/money@1#Money`.
    pub id: Arc<str>,
    pub args: Arc<[TypeId]>,
    pub body: TypeId,
    /// `type Events = Stream Event`: a file of `body`s.
    pub stream: bool,
    /// Where its chain of names ends: the instance, itself or one it stands
    /// for, whose body is no name.
    pub(crate) head: InstanceId,
    /// The type that refers to it.
    pub(crate) refers: TypeId,
    /// The definition it applies, among those of the schema's files.
    pub(crate) def: u32,
}
