//! A schema loaded by haus-fmt-schema, as the generators need it: the files
//! to generate code for (the root, and the application's files it imports,
//! directly or not), each parsed, with where each imported type comes from.
//!
//! A codec applies wherever its type occurs, inside packages' types too
//! (spec §13.4). A package's types are generated in its own crate or Roc
//! module, without the application's codecs, so the types of packages that
//! contain a codec's type, directly or not, and that the application uses
//! are copied into its code: the **codec closure**. Each package with such
//! types is a unit of its own, with only those types; the copies use the
//! package's other types from its crate or module, and each other's copies.
//!
//! haus-fmt-schema has already checked the whole graph (spec §13.3): the
//! packages and their manifests, versions and `@major`s, containment, one
//! package per name, cycles, and every rule of §14. The generators only
//! read the files it loaded.
//!
//! # Spreads
//!
//! A spread (`{ ...Base, x: Int }`) copies the fields or cases of `Base`,
//! one level deep (spec §14, "Members"), and the generated code is as large
//! as that, whatever the copied members hold ([`Files`]):
//!
//! - a type written inline in a copied member (`status: < Open | Done >` in
//!   `Base`) is not generated again: the copy names the type generated for
//!   it where it is written, `BaseStatus` ([`Place`]). Else a chain of
//!   records that each copy the one before into two fields would double in
//!   size at each step;
//! - the record a copied case takes (`Placed { id: Int }`) is written out in
//!   the copy, unless it has more than [`WIDE`] fields;
//! - a type of more than [`LARGE`] names in a copied member becomes an alias
//!   of the file it is copied to, once for all its copies.
//!
//! A copied member's types are named in the file they come from, so in a
//! copy in another file each named type is the key of an import of its own:
//! the type's id (`../shared/money#Money`), which no name in a file can be.
//! So is a type written inline: `../shared/money#MoneyParts`.
//!
//! So a copy adds its name, its attributes and at most [`LARGE`] names, and
//! only the values of a positional payload are more; [`MAX_COPIED`] bounds
//! what all the copies add.
//!
//! Nothing here follows a chain of definitions on the call stack.

use crate::codegen::unknown_type;
use crate::schema::{self, Attribute, Case, Field, PRELUDE, Spread, Ty, TypeDef};
use crate::{Error, Result};
use haus::ErrorCode as Code;
use haus_schema::{Definition, InstanceId, Payload, Schema, SchemaFile, Type, TypeId, components};
use std::cell::{Cell, RefCell};
use std::collections::{HashMap, HashSet};
use std::path::{Component, Path, PathBuf};
use std::rc::Rc;
use std::sync::Arc;

/// The record a case takes is a type of its own where it has more fields:
/// copies of the case name it.
pub(crate) const WIDE: usize = 32;

/// The most names of a type written out in a copied member.
const LARGE: usize = 64;

/// The most text that copies may add to the generated code, before the code
/// around it. A copied field or tag is one entry of the schema's load cost
/// (spec §14), however long its name and what is written before it, and a
/// copied tag also has the values it takes: a schema within the load budget
/// can copy more than any program is made of.
const MAX_COPIED: usize = 1 << 26;

/// What a name of a type counts as: about the code that reads and writes a value of it.
const NAME: usize = 64;

/// A file to generate code for: the root, or an application's file it imports.
pub(crate) struct Unit {
    /// Its real path (None for a schema given as text).
    pub path: Option<PathBuf>,
    pub text: String,
    /// Its types, the members that spreads copy among the others.
    pub file: schema::File,
    /// `shop/src/order`, `@haus-fmt/money@1`.
    pub id: String,
    /// Its path from the root file's directory, without the extension, `..`
    /// as `up`: `["billing", "common"]`. Empty for the root.
    pub segments: Vec<String>,
    /// Where each type it imports comes from, by the name it has in the
    /// file, and the types that copied fields and cases name by their ids
    /// (see [`type_name`]). In a copy of a package's types, the package's
    /// other types it uses too.
    pub imports: HashMap<String, Origin>,
    /// The keys of `imports` that the file's own imports don't list, sorted:
    /// those ids, and in a copy of a package's types every key (the copy
    /// lists no imports of its own).
    pub copied: Vec<String>,
    /// What is known of each of the file's own types, by its name.
    pub own: HashMap<String, Own>,
    /// For a copy of a package's types (the codec closure): the package.
    pub package: Option<String>,
    /// The file's index in the schema's files.
    pub index: usize,
}

/// What is known of a definition from the schema.
#[derive(Debug, Clone)]
pub(crate) struct Own {
    pub shape: Shape,
    pub template: InstanceId,
    /// Whether it has a `Secret` in it, at any depth.
    pub secret: bool,
}

/// The name of the type that `key`, a key of [`Unit::imports`], stands
/// for: `Money` for `Money`, and for `../shared/money#Money`, the id of a
/// type named by a field a spread copied.
pub(crate) fn type_name(key: &str) -> &str {
    key.rsplit_once('#').map_or(key, |(_, name)| name)
}

/// Where the code of a type is.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum Place {
    /// A standard module (spec §13.2), by its name after `std/`: `time`,
    /// `uuid`. Its types ship with haus.
    Std(String),
    /// A schema package (`@haus-fmt/money`), whose code is generated elsewhere.
    Package(String),
    /// The application's code: the index of the [`Unit`], which for a type
    /// written inline in a copied member may be the unit itself.
    Unit(usize),
}

/// Where a type that a file doesn't define by name comes from, and what it is.
#[derive(Debug, Clone)]
pub(crate) struct Origin {
    pub place: Place,
    /// Its id (spec §13.3); for a type written inline, its file's id and
    /// the name generated for it.
    pub id: String,
    pub params: usize,
    pub shape: Shape,
    /// Whether the base of a codec for it checks its rule: the base is the
    /// type itself, a struct or an enum. For a `< >` it may also be
    /// `haus::AnyTag`, which has no rule, so the codec's uses check it.
    pub nominal: bool,
    /// Its template in the schema; None for std/time's types, which are
    /// built in, and for one written inline.
    pub template: Option<InstanceId>,
    /// Whether it has a `Secret` in it, at any depth.
    pub secret: bool,
    pub inline: Option<Inline>,
}

/// A type written inline in a member that a spread copied.
#[derive(Debug, Clone)]
pub(crate) struct Inline {
    /// The definition it is written in.
    pub within: String,
    /// As messages show it: `{ … }`.
    pub shown: String,
}

/// `ty` as the schema writes it, for messages and hints: `Array Money`,
/// `{ … }`, also where a spread copied it from another file and names its
/// types by their keys in `imports`.
pub(crate) fn written(ty: &Ty, inline: &dyn Fn(&str) -> Option<String>) -> String {
    let Ty::Name { name, args, .. } = ty else { return ty.to_string() };
    if let Some(shown) = inline(name) {
        return shown;
    }
    args.iter().fold(type_name(name).to_owned(), |out, a| {
        let arg = written(a, inline);
        match a {
            Ty::Name { args, .. } if !args.is_empty() => format!("{out} ({arg})"),
            _ => format!("{out} {arg}"),
        }
    })
}

/// Whether a value of the type `ty` can have a secret in it, or be one, by
/// what `secret` says of the names in it; what a parameter stands for isn't
/// known here, so it can.
///
/// Where it can, an error at the value says only what kind of value was
/// found (spec §15): `Hunter2`, given for a `closed < Key (Secret String) >`,
/// is likely the secret itself, written without its case.
pub(crate) fn can_hold_secret(ty: &Ty, secret: &dyn Fn(&str) -> bool) -> bool {
    match ty {
        Ty::Param { .. } => true,
        Ty::Record { fields, .. } => fields.iter().any(|f| can_hold_secret(&f.ty, secret)),
        Ty::Variant { cases, .. } => cases.iter().flat_map(|c| &c.payload).any(|t| can_hold_secret(t, secret)),
        Ty::Name { name, args, .. } => {
            name == "Secret" || secret(name) || args.iter().any(|a| can_hold_secret(a, secret))
        }
    }
}

/// What a named type is, as far as record cases go (spec §15): a case
/// `Tag T` is one if `T` is a record, through names and applied generic types.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Shape {
    /// A record: the first of its fields named `_tag` or `_args`, if any
    /// (such a case has no schema-based JSON form, §16.3).
    Record(Option<String>),
    /// One of its parameters, the `i`-th: `type Id a = a`.
    Param(usize),
    Other,
}

/// The first of the fields `keys` that a record case with a schema-based
/// JSON form can't have (spec §16.3).
pub(crate) fn reserved<'k>(mut keys: impl Iterator<Item = &'k str>) -> Option<String> {
    keys.find(|k| matches!(*k, "_tag" | "_args")).map(str::to_owned)
}

/// Whether `ty`, the one argument of a case, is a record type: then the
/// case is a record case (spec §15), as `Tag { … }` is. Names are followed
/// by what `shape` says they are (aliases, applied generic types, `Found
/// (Page Int)`). A type parameter never is one, even where its argument is a
/// record. If it is, the first of the record's fields named `_tag` or
/// `_args`, if any.
pub(crate) fn record_case(ty: &Ty, shape: impl Fn(&str) -> Option<Shape>) -> Option<Option<String>> {
    let mut ty = ty;
    loop {
        match ty {
            Ty::Record { fields, .. } => return Some(reserved(fields.iter().map(|f| f.key.as_str()))),
            Ty::Name { name, args, .. } => match shape(name)? {
                Shape::Record(reserved) => return Some(reserved),
                Shape::Param(i) => ty = args.get(i)?,
                Shape::Other => return None,
            },
            Ty::Param { .. } | Ty::Variant { .. } => return None,
        }
    }
}

/// What each definition of the schema's files is, by its template.
fn shapes(schema: &Schema) -> HashMap<InstanceId, Shape> {
    /// What the type at a place says: what it is, or where that is said.
    enum Step {
        Is(Shape),
        Argument(TypeId),
        Name(InstanceId),
    }
    let mut known: HashMap<InstanceId, Shape> = HashMap::new();
    for definition in schema.files().iter().flat_map(SchemaFile::definitions) {
        // The names on the way, each with the type its shape is read from:
        // a chain of names is followed once, on this list.
        let mut way = vec![(definition.template, schema.instance(definition.template).body)];
        while let Some(&(id, at)) = way.last() {
            if known.contains_key(&id) {
                way.pop();
                continue;
            }
            let of = |name: InstanceId| known.get(&name).cloned().map_or(Step::Name(name), Step::Is);
            let step = match schema.ty(at) {
                Type::Record(r) => Step::Is(Shape::Record(reserved(r.fields.iter().map(|f| &*f.key)))),
                Type::Param(p) => {
                    let params = &schema.instance(id).args;
                    let i = params.iter().position(|&a| matches!(schema.ty(a), Type::Param(q) if q == p));
                    Step::Is(i.map_or(Shape::Other, Shape::Param))
                }
                Type::Ref(name) => of(*name),
                Type::Applied(name, args) => match of(*name) {
                    Step::Is(Shape::Param(i)) => args.get(i).map_or(Step::Is(Shape::Other), |&a| Step::Argument(a)),
                    step => step,
                },
                _ => Step::Is(Shape::Other),
            };
            match step {
                Step::Is(shape) => drop(known.insert(id, shape)),
                Step::Argument(a) => *way.last_mut().expect("the type looked at") = (id, a),
                Step::Name(name) => way.push((name, schema.instance(name).body)),
            }
        }
    }
    known
}

/// The number of each of `defs`' group, two of them being in one if each
/// leads to the other by `leads`, and those that lead back to themselves.
pub(crate) fn groups<'a>(
    defs: &HashMap<&'a str, &'a TypeDef>,
    leads: impl Fn(&'a TypeDef) -> Vec<&'a str>,
) -> (HashMap<&'a str, u32>, HashSet<&'a str>) {
    let order: Vec<&TypeDef> = defs.values().copied().collect();
    let place: HashMap<&str, u32> = order.iter().zip(0..).map(|(d, i)| (d.name.as_str(), i)).collect();
    let edges: Vec<Vec<u32>> =
        order.iter().map(|d| leads(d).iter().filter_map(|n| place.get(n).copied()).collect()).collect();
    let group = components(&edges);
    let mut size: HashMap<u32, usize> = HashMap::new();
    group.iter().for_each(|&g| *size.entry(g).or_default() += 1);
    let back = |&(i, _): &(usize, &&TypeDef)| size[&group[i]] > 1 || edges[i].contains(&(i as u32));
    let circular = order.iter().enumerate().filter(back).map(|(_, d)| d.name.as_str()).collect();
    (order.iter().zip(&group).map(|(d, &g)| (d.name.as_str(), g)).collect(), circular)
}

/// How a generator names the types written inline: after where they are,
/// `Order.status` is `OrderStatus`.
#[derive(Clone, Copy)]
pub(crate) struct Naming {
    /// What the values of a map add: `Value`.
    pub map: &'static str,
    /// What the value of a `Maybe` adds; None if nothing, as `Secret`
    /// (except as the whole type of a definition: then both add `Value`).
    pub maybe: Option<&'static str>,
    /// What a tag adds.
    pub tag: fn(&str) -> String,
    /// What a field adds.
    pub key: fn(&str) -> String,
}

impl Naming {
    /// What the `i`-th argument of `name`, a prelude type or a generic one,
    /// adds to the name of its place, `hint`; `top` is the definition's.
    pub fn argument(self, name: &str, i: usize, hint: &str, top: &str) -> String {
        let own = match (name, i) {
            ("Array", _) => "Item",
            ("Map", _) => self.map,
            ("Maybe", _) if self.maybe.is_some() => self.maybe.unwrap_or_default(),
            ("Maybe" | "Secret", _) => return if hint == top { format!("{hint}Value") } else { hint.to_owned() },
            ("Result", 0) => "Err",
            ("Result", _) => "Ok",
            _ => return format!("{hint}{}", i + 1),
        };
        format!("{hint}{own}")
    }

    /// What the `i`-th of the `n` values of the case `tag` adds.
    pub fn payload(self, tag: &str, i: usize, n: usize, hint: &str) -> String {
        let tag = (self.tag)(tag);
        if n == 1 { format!("{hint}{tag}") } else { format!("{hint}{tag}{i}") }
    }

    pub fn field(self, key: &str, hint: &str) -> String {
        format!("{hint}{}", (self.key)(key))
    }

    /// The names of the types written inline in `def`, by their positions.
    pub fn inline(self, def: &TypeDef) -> HashMap<usize, String> {
        fn walk(naming: Naming, ty: &Ty, hint: String, top: &str, out: &mut HashMap<usize, String>) {
            match ty {
                Ty::Param { .. } => {}
                Ty::Name { name, args, .. } => {
                    for (i, a) in args.iter().enumerate() {
                        walk(naming, a, naming.argument(name, i, &hint, top), top, out);
                    }
                }
                Ty::Record { fields, pos, .. } => {
                    fields.iter().for_each(|f| walk(naming, &f.ty, naming.field(&f.key, &hint), top, out));
                    out.insert(*pos, hint);
                }
                Ty::Variant { cases, pos, .. } => {
                    for c in cases {
                        for (i, t) in c.payload.iter().enumerate() {
                            walk(naming, t, naming.payload(&c.tag, i, c.payload.len(), &hint), top, out);
                        }
                    }
                    out.insert(*pos, hint);
                }
            }
        }
        let mut out = HashMap::new();
        walk(self, &def.ty, def.name.clone(), &def.name, &mut out);
        out
    }
}

/// The files of `schema` to generate code for, the root first, each with
/// the text haus-fmt-schema read (each file is read once, spec §13.3), then
/// the packages with types to copy for the codecs with the ids `codecs`
/// (the codec closure). With `codec_types`, a package's type that has a
/// codec and contains another codec's type is copied too, so that the inner
/// codecs can run first, at their own places (spec §13.4: codecs run from
/// the inside out). Its codec still decodes the package's own type.
pub(crate) fn units(
    schema: &Schema,
    without_attributes: bool,
    codecs: &[&str],
    codec_types: bool,
    naming: Naming,
) -> Result<Vec<Unit>> {
    let files = schema.files();
    let root_dir = files[0].path.as_deref().and_then(Path::parent);
    // The root, and every file outside packages (the standard modules ship with haus).
    let app: Vec<usize> =
        (0..files.len()).filter(|&i| i == 0 || (files[i].package.is_none() && !files[i].is_standard())).collect();
    // Every file, packages' too: spreads copy from them.
    let parsed = files
        .iter()
        .map(|f| {
            let file = schema::parse(&f.text).map_err(|e| in_file(f, Error::from(e)))?;
            Ok(if without_attributes { schema::without_attributes(file) } else { file })
        })
        .collect::<Result<Vec<_>>>()?;
    let mut all = Files::new(schema, &parsed, naming);
    all.copies = closure(&all, &app, codecs, codec_types)?;
    let copied_from = |i: usize| files[i].definitions().iter().any(|d| all.copies.contains(&*d.id));
    let packages = (1..files.len()).filter(|&i| files[i].package.is_some() && copied_from(i));
    let indices: Vec<usize> = app.iter().copied().chain(packages).collect();
    all.unit_of = indices.iter().enumerate().map(|(u, &i)| (i, u)).collect();
    indices
        .iter()
        .map(|&i| {
            let f = &files[i];
            // A copy of a package's types: only those to copy.
            let package = f.package.clone().filter(|_| i != 0);
            let id = f.id.clone().unwrap_or_default();
            let copy = |d: &&TypeDef| package.is_none() || all.copies.contains(format!("{id}#{}", d.name).as_str());
            let mut out = Out { to: i, ..Out::default() };
            let types: Vec<TypeDef> =
                all.types(parsed[i].types.iter().filter(copy), &mut out).map_err(|e| in_file(f, e))?;
            // The names the file's imports list; in a copy, the names its types use.
            let names: Vec<String> = match package {
                None => parsed[i].imports.iter().flat_map(|imp| &imp.names).map(|(n, _)| n.clone()).collect(),
                Some(_) => used_names(&types),
            };
            let mut imports = HashMap::new();
            for name in names {
                match all.origin(i, &name).map_err(|e| in_file(f, e))? {
                    Some(origin) => imports.insert(name, origin),
                    // The prelude's types, which a copy's types use too.
                    None if package.is_some() => continue,
                    None => return Err(in_file(f, Error::new(Code::UnknownType, unknown_type(&name)))),
                };
            }
            let listed = if package.is_none() { parsed[i].imports.clone() } else { vec![] };
            let file = schema::File {
                imports: listed,
                types,
                warnings: vec![],
                warnings_left_out: 0,
                rules: Default::default(),
            };
            let mut keys: Vec<String> = out.imports.keys().cloned().collect();
            imports.extend(out.imports);
            if package.is_some() {
                keys = imports.keys().cloned().collect();
            }
            keys.sort();
            let segments = match (&package, root_dir, &f.path) {
                // `@acme/orders` → ["acme", "orders"].
                (Some(name), _, _) => name.trim_start_matches('@').split('/').map(str::to_owned).collect(),
                _ if i == 0 => vec![],
                (_, Some(dir), Some(path)) => segments(dir, path),
                _ => vec![],
            };
            let (path, text) = (f.path.clone(), f.text.clone());
            let known = |d: &Definition| {
                let own =
                    Own { shape: all.shape(d.template), template: d.template, secret: all.secret.contains(&d.id) };
                (d.name.to_string(), own)
            };
            let own = f.definitions().iter().map(known).collect();
            Ok(Unit { path, text, file, id, segments, imports, copied: keys, own, package, index: i })
        })
        .collect()
}

/// The names of named types that `types` use, other than their own, sorted.
fn used_names(types: &[TypeDef]) -> Vec<String> {
    fn names<'a>(ty: &'a Ty, out: &mut HashSet<&'a str>) {
        match ty {
            Ty::Name { name, args, .. } => {
                out.insert(name);
                args.iter().for_each(|a| names(a, out));
            }
            Ty::Param { .. } => {}
            Ty::Record { fields, .. } => fields.iter().for_each(|f| names(&f.ty, out)),
            Ty::Variant { cases, .. } => cases.iter().flat_map(|c| &c.payload).for_each(|t| names(t, out)),
        }
    }
    let mut out = HashSet::new();
    types.iter().for_each(|d| names(&d.ty, &mut out));
    let own: HashSet<&str> = types.iter().map(|d| d.name.as_str()).collect();
    out.retain(|name| !own.contains(name));
    // Ids (`@acme/ids@1#Id`) are the keys of types that copied members name: those are known already.
    let mut out: Vec<String> = out.into_iter().filter(|n| !n.contains('#')).map(str::to_owned).collect();
    out.sort();
    out
}

/// The ids of the packages' types to copy into the application's code, so
/// that the codecs with the ids `codecs` apply inside them (spec §13.4):
/// the types the application's files `app` use, directly or not, that
/// contain a codec's type, directly or not, and have no codec of their own
/// (that codec decodes the package's type, as with `Money` and `Currency`),
/// unless `codec_types`: then a type with a codec that contains another
/// codec's type is copied too (see [`units`]). Packages' other types
/// are their crates' or modules'.
fn closure(all: &Files, app: &[usize], codecs: &[&str], codec_types: bool) -> Result<HashSet<String>> {
    if codecs.is_empty() {
        return Ok(HashSet::new());
    }
    let (schema, files, parts) = (all.schema, all.schema.files(), &all.parts);
    let start = app.iter().flat_map(|&i| files[i].definitions()).map(|d| schema.instance(d.template).body);
    let mut used = parts.ids_below(start);
    // A type written inline in a member that a spread copied is its owner's:
    // the copy names the type generated with the owner.
    used.extend(all.owners()?);
    // The types that contain the type of each codec.
    let around: Vec<(&str, HashSet<TypeId>)> = codecs.iter().map(|c| (*c, parts.around(c))).collect();
    let contains_codec = |d: &Definition| {
        let body = schema.instance(d.template).body;
        around.iter().any(|(c, around)| **c != *d.id && around.contains(&body))
    };
    let has_codec = |d: &Definition| codecs.contains(&&*d.id);
    let packages = files.iter().enumerate().filter(|(i, f)| *i != 0 && f.package.is_some());
    Ok(packages
        .flat_map(|(_, f)| f.definitions())
        // A type with a codec of its own isn't copied: its codec decodes the package's type.
        .filter(|d| used.contains(&*d.id) && (codec_types || !has_codec(d)) && contains_codec(d))
        .map(|d| d.id.to_string())
        .collect())
}

/// What each type of a schema holds directly, for the types that its
/// definitions lead to.
pub(crate) struct Parts<'a> {
    schema: &'a Schema,
    inside: HashMap<Part, Vec<Part>>,
    /// What holds each directly.
    holders: HashMap<Part, Vec<Part>>,
}

/// A type, or the values that a tag takes, by their address: the copies of a
/// case share them.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
enum Part {
    Type(TypeId),
    Payload(*const TypeId),
}

impl<'a> Parts<'a> {
    pub fn of(schema: &'a Schema) -> Parts<'a> {
        let mut inside: HashMap<Part, Vec<Part>> = HashMap::new();
        let bodies = schema.files().iter().flat_map(|f| f.definitions()).map(|d| schema.instance(d.template).body);
        let mut todo: Vec<TypeId> = bodies.collect();
        while let Some(ty) = todo.pop() {
            if inside.contains_key(&Part::Type(ty)) {
                continue;
            }
            let mut payloads = vec![];
            let types: Vec<TypeId> = match schema.ty(ty) {
                Type::Builtin(_) | Type::Time(_) | Type::Param(_) => vec![],
                Type::Array(t) | Type::Map(t) | Type::Maybe(t) | Type::Secret(t) => vec![*t],
                Type::Record(r) => r.fields.iter().map(|f| f.ty).collect(),
                Type::Variant(v) => {
                    let mut records = vec![];
                    for c in &v.cases {
                        match &c.payload {
                            Payload::None => {}
                            Payload::Record(t) => records.push(*t),
                            Payload::Positional(items) => {
                                let payload = Part::Payload(items.as_ptr());
                                payloads.push(payload);
                                inside.entry(payload).or_insert_with(|| {
                                    todo.extend(items.iter());
                                    items.iter().copied().map(Part::Type).collect()
                                });
                            }
                        }
                    }
                    records
                }
                Type::Ref(name) => {
                    let instance = schema.instance(*name);
                    instance.args.iter().copied().chain([instance.body]).collect()
                }
                Type::Applied(name, args) => args.iter().copied().chain([schema.instance(*name).body]).collect(),
            };
            todo.extend(&types);
            inside.insert(Part::Type(ty), types.into_iter().map(Part::Type).chain(payloads).collect());
        }
        let mut holders: HashMap<Part, Vec<Part>> = HashMap::new();
        for (&part, parts) in &inside {
            parts.iter().for_each(|&p| holders.entry(p).or_default().push(part));
        }
        Parts { schema, inside, holders }
    }

    /// The types that the schema's definitions lead to.
    pub fn types(&self) -> impl Iterator<Item = TypeId> {
        self.inside.keys().filter_map(|part| if let Part::Type(ty) = part { Some(*ty) } else { None })
    }

    /// The id of the named type, std/time type or prelude type that `ty` is (`prelude#Decimal`).
    fn id(&self, ty: TypeId) -> Option<String> {
        match self.schema.ty(ty) {
            Type::Builtin(b) => Some(format!("prelude#{}", b.name())),
            Type::Time(name) => Some(format!("std/time#{name}")),
            Type::Ref(name) | Type::Applied(name, _) => Some(self.schema.instance(*name).id.to_string()),
            _ => None,
        }
    }

    /// `start`, and what `leads` leads to from there, directly or not.
    fn reached(&self, start: impl Iterator<Item = TypeId>, leads: &HashMap<Part, Vec<Part>>) -> HashSet<TypeId> {
        let (mut seen, mut todo) = (HashSet::new(), start.map(Part::Type).collect::<Vec<_>>());
        while let Some(part) = todo.pop() {
            if seen.insert(part) {
                todo.extend(leads.get(&part).into_iter().flatten());
            }
        }
        seen.into_iter().filter_map(|part| if let Part::Type(ty) = part { Some(ty) } else { None }).collect()
    }

    /// The ids of the named types that `start` use, directly or not, and of
    /// std/time and prelude types.
    fn ids_below(&self, start: impl Iterator<Item = TypeId>) -> HashSet<String> {
        self.reached(start, &self.inside).into_iter().filter_map(|ty| self.id(ty)).collect()
    }

    /// The types with the id `id`, and those that hold one, directly or not.
    pub fn around(&self, id: &str) -> HashSet<TypeId> {
        self.reached(self.types().filter(|&ty| self.id(ty).as_deref() == Some(id)), &self.holders)
    }

    /// The ids of the definitions with a `Secret` in them.
    fn secret(&self) -> HashSet<Arc<str>> {
        let secrets = self.types().filter(|&ty| matches!(self.schema.ty(ty), Type::Secret(_)));
        let holding = self.reached(secrets, &self.holders);
        let definitions = self.schema.files().iter().flat_map(SchemaFile::definitions);
        let secret = definitions.filter(|d| holding.contains(&self.schema.instance(d.template).body));
        secret.map(|d| d.id.clone()).collect()
    }
}

fn in_file(f: &SchemaFile, e: Error) -> Error {
    match &f.path {
        Some(path) if e.path().is_none() => e.in_file(path),
        _ => e,
    }
}

// ── copied members ───────────────────────────────────────────

/// Where a type is written: the file, the definition, and what the
/// definition's parameters stand for, by its index in [`Files::given`], in a
/// copy of a generic type's members (`type Ints = Page Int`, `{ ...Ints }`).
#[derive(Clone, Copy)]
struct Scope<'a> {
    file: usize,
    owner: &'a TypeDef,
    given: Option<usize>,
}

/// A type, and where it is written.
type At<'a> = (Scope<'a>, &'a Ty);

/// Tells a type apart from every other: its file, its position, and what
/// its definition's parameters stand for.
type Key = (usize, usize, Option<usize>);

/// A field or a case of a record or variant that is spread, and where it is written.
#[derive(Clone, Copy)]
enum Member<'a> {
    Field(Scope<'a>, &'a Field),
    Case(Scope<'a>, &'a Case),
}

/// A file being made. The members copied to it name their types by keys.
#[derive(Default)]
struct Out<'a> {
    /// The file, by its index.
    to: usize,
    /// The types that copied members name by their ids.
    imports: HashMap<String, Origin>,
    /// The names of the aliases for large types ([`LARGE`]).
    aliases: HashMap<Key, String>,
    /// Those to define yet.
    pending: Vec<(String, At<'a>)>,
}

/// What a file's names stand for.
struct Names<'a> {
    types: HashMap<&'a str, usize>,
    /// The module each imported name comes from.
    modules: HashMap<&'a str, &'a str>,
    own: HashMap<&'a str, &'a Definition>,
    imported: HashMap<&'a str, &'a Definition>,
}

/// What was found for a key, however often it is asked for.
type Once<K, T> = RefCell<HashMap<K, Rc<T>>>;

/// Every file of a schema, parsed: what the names in each stand for, and
/// the members that spreads copy.
struct Files<'a> {
    schema: &'a Schema,
    parts: Parts<'a>,
    /// The ids of the definitions with a `Secret` in them.
    secret: HashSet<Arc<str>>,
    parsed: &'a [schema::File],
    names: Vec<Names<'a>>,
    /// For each file, what is added to the positions of the members copied
    /// from it to another: they are past the end of every file, so that they
    /// neither point into the wrong file nor coincide with a position of
    /// another (the generators tell some types apart by position).
    bases: Vec<usize>,
    /// The unit of each file that is one.
    unit_of: HashMap<usize, usize>,
    file_by_id: HashMap<&'a str, usize>,
    /// The ids of the packages' types copied into the application's code.
    copies: HashSet<String>,
    shapes: HashMap<InstanceId, Shape>,
    naming: Naming,
    // What is found once, however often it is asked for.
    /// What parameters stand for ([`Scope::given`]).
    given: RefCell<Vec<Vec<At<'a>>>>,
    /// The record or variant that a definition stands for.
    bodies: RefCell<HashMap<(usize, usize), At<'a>>>,
    /// The members of a record or variant that is spread.
    members: Once<Key, Vec<Member<'a>>>,
    /// The names of the types written inline in a definition, by its file and position.
    inline: Once<(usize, usize), HashMap<usize, String>>,
    /// The parameters that occur in a type written inline, by its file and position.
    occurs: Once<(usize, usize), Vec<usize>>,
    /// Types without a `Secret` in them.
    without_secret: RefCell<HashSet<Key>>,
    /// How much text copies have added ([`MAX_COPIED`]).
    copied: Cell<usize>,
}

impl<'a> Files<'a> {
    fn new(schema: &'a Schema, parsed: &'a [schema::File], naming: Naming) -> Files<'a> {
        let files = schema.files();
        let names = |(f, file): (&'a SchemaFile, &'a schema::File)| Names {
            types: file.types.iter().enumerate().map(|(i, d)| (d.name.as_str(), i)).collect(),
            modules: file.imports.iter().flat_map(|m| m.names.iter().map(|(n, _)| (n.as_str(), &*m.module))).collect(),
            own: f.definitions().iter().map(|d| (&*d.name, d)).collect(),
            imported: f.imported().iter().map(|d| (&*d.name, d)).collect(),
        };
        let past = |n: usize| files[..n].iter().map(|f| f.text.len() + 1).sum::<usize>();
        let parts = Parts::of(schema);
        Files {
            schema,
            secret: parts.secret(),
            parts,
            parsed,
            names: files.iter().zip(parsed).map(names).collect(),
            bases: (0..files.len()).map(|i| past(files.len()) + past(i)).collect(),
            unit_of: HashMap::new(),
            file_by_id: files.iter().enumerate().filter_map(|(i, f)| Some((f.id.as_deref()?, i))).rev().collect(),
            copies: HashSet::new(),
            shapes: shapes(schema),
            naming,
            given: RefCell::default(),
            bodies: RefCell::default(),
            members: RefCell::default(),
            inline: RefCell::default(),
            occurs: RefCell::default(),
            without_secret: RefCell::default(),
            copied: Cell::new(0),
        }
    }

    fn shape(&self, template: InstanceId) -> Shape {
        self.shapes.get(&template).cloned().unwrap_or(Shape::Other)
    }

    fn id(&self, file: usize, name: &str) -> String {
        format!("{}#{name}", self.schema.files()[file].id.as_deref().unwrap_or_default())
    }

    /// Where the type `name` of file `i` comes from: its own, or imported
    /// (from a standard module, another file or a package). None for the prelude's.
    fn origin(&self, i: usize, name: &str) -> Result<Option<Origin>> {
        if self.names[i].modules.get(name) == Some(&"std/time") {
            return Ok(Some(Origin {
                place: Place::Std("time".to_owned()),
                id: format!("std/time#{name}"),
                params: 0,
                shape: Shape::Other,
                nominal: true,
                template: None,
                secret: false,
                inline: None,
            }));
        }
        Ok(self.source(i, name)?.map(|(at, def)| self.origin_of(at, def)))
    }

    /// The file a type of file `i`, its own or imported from a file or
    /// package, is defined in, and its definition there. None for the
    /// prelude's and std/time's.
    fn source(&self, i: usize, name: &str) -> Result<Option<(usize, &'a Definition)>> {
        let names = &self.names[i];
        if let Some(&def) = names.own.get(name) {
            return Ok(Some((i, def)));
        }
        let Some(&module) = names.modules.get(name).filter(|m| **m != "std/time") else { return Ok(None) };
        let def = names
            .imported
            .get(name)
            .ok_or_else(|| Error::new(Code::UnknownImport, format!("{module} has no type {name}")))?;
        let from = def.id.rsplit_once('#').map_or("", |(file, _)| file);
        let at = *self
            .file_by_id
            .get(from)
            .ok_or_else(|| Error::new(Code::ImportNotFound, format!("no file has the id {from}")))?;
        Ok(Some((at, def)))
    }

    /// Where the code of the type with the id `id` of file `at` is, for the
    /// files that use it: a standard module's in haus, a package's in its
    /// crate or module, unless it is copied.
    fn place(&self, at: usize, id: &str) -> Place {
        let file = &self.schema.files()[at];
        if let Some(module) = file.id.as_deref().and_then(|id| id.strip_prefix("std/")).filter(|_| file.is_standard()) {
            return Place::Std(module.to_owned());
        }
        match &file.package {
            Some(package) if at != 0 && !self.copies.contains(id) => Place::Package(package.clone()),
            _ => Place::Unit(self.unit_of[&at]),
        }
    }

    /// Where `def`, a type of file `at`, comes from for the files that use it.
    fn origin_of(&self, at: usize, def: &Definition) -> Origin {
        let place = self.place(at, &def.id);
        let nominal = match self.schema.ty(self.schema.instance(def.template).body) {
            _ if matches!(place, Place::Std(_)) => true,
            Type::Record(_) => true,
            Type::Variant(v) => !(v.open && v.cases.is_empty()),
            _ => false,
        };
        Origin {
            place,
            id: def.id.to_string(),
            params: def.params.len(),
            shape: self.shape(def.template),
            nominal,
            template: Some(def.template),
            secret: self.secret.contains(&def.id),
            inline: None,
        }
    }

    /// The types `defs` of the file `out.to`, the members that spreads copy
    /// among the others, then the aliases for large types in those.
    fn types(&self, defs: impl Iterator<Item = &'a TypeDef>, out: &mut Out<'a>) -> Result<Vec<TypeDef>> {
        let mut types = vec![];
        for owner in defs {
            // The comment above a line is that of every type on it.
            self.add(owner.doc.len())?;
            types.push(TypeDef {
                name: owner.name.clone(),
                params: owner.params.clone(),
                ty: self.own(out.to, &owner.ty, out)?,
                pos: owner.pos,
                doc: owner.doc.clone(),
                attrs: owner.attrs.clone(),
                direct: owner.direct,
                rule: None,
            });
        }
        while let Some((name, (scope, ty))) = out.pending.pop() {
            // Its outermost name written out, each argument a copy by itself.
            let (key, args) = self.name(scope, ty, out)?;
            let args = args.into_iter().map(|at| self.copy(at, out)).collect::<Result<_>>()?;
            types.push(TypeDef {
                name,
                params: vec![],
                ty: Ty::Name { name: key, args, pos: self.pos(scope, ty.pos(), out) },
                pos: 0,
                doc: format!("A part of a type copied from `{}`.", scope.owner.name).into(),
                attrs: vec![],
                direct: false,
                rule: None,
            });
        }
        Ok(types)
    }

    /// `ty` of the file `file`, being made, as it is written, its spreads
    /// replaced by the members they copy.
    fn own(&self, file: usize, ty: &'a Ty, out: &mut Out<'a>) -> Result<Ty> {
        Ok(match ty {
            Ty::Name { name, args, pos } => {
                let args = args.iter().map(|a| self.own(file, a, out)).collect::<Result<_>>()?;
                Ty::Name { name: name.clone(), args, pos: *pos }
            }
            Ty::Param { .. } => ty.clone(),
            Ty::Record { closed, fields, spreads, pos } => {
                let copies = self.spread(file, spreads, "record")?;
                let fields = merged(fields, spreads, copies, |m| match m {
                    Merged::Own(f) => self.own(file, &f.ty, out).map(|ty| Field {
                        key: f.key.clone(),
                        optional: f.optional,
                        ty,
                        pos: f.pos,
                        attrs: f.attrs.clone(),
                    }),
                    Merged::Copy(Member::Field(scope, f)) => self.field(scope, f, out),
                    Merged::Copy(Member::Case(..)) => unreachable!("a record's member"),
                })?;
                Ty::Record { closed: *closed, fields, spreads: vec![], pos: *pos }
            }
            Ty::Variant { closed, cases, spreads, pos } => {
                let copies = self.spread(file, spreads, "variant")?;
                let cases = merged(cases, spreads, copies, |m| match m {
                    Merged::Own(c) => Ok(Case {
                        tag: c.tag.clone(),
                        payload: c.payload.iter().map(|t| self.own(file, t, out)).collect::<Result<_>>()?,
                        positional: c.positional,
                        pos: c.pos,
                        attrs: c.attrs.clone(),
                    }),
                    Merged::Copy(Member::Case(scope, c)) => self.case(scope, c, out),
                    Merged::Copy(Member::Field(..)) => unreachable!("a variant's member"),
                })?;
                Ty::Variant { closed: *closed, cases, spreads: vec![], pos: *pos }
            }
        })
    }

    /// The position `pos` of a member copied from `scope`.
    fn pos(&self, scope: Scope, pos: usize, out: &Out) -> usize {
        if scope.file == out.to { pos } else { self.bases[scope.file] + pos }
    }

    fn attrs(&self, scope: Scope, attrs: &[Attribute], out: &Out) -> Vec<Attribute> {
        attrs.iter().map(|a| Attribute { pos: self.pos(scope, a.pos, out), ..a.clone() }).collect()
    }

    /// Counts `n` more characters that a copy adds.
    fn add(&self, n: usize) -> Result<()> {
        self.copied.set(self.copied.get().saturating_add(n));
        if self.copied.get() > MAX_COPIED {
            let reason = "the generated code would be too large: spreads copy fields and tags too often (name the \
                          type instead), or many types on one line share a long comment";
            return Err(Error::new(Code::SchemaTooLarge, reason));
        }
        Ok(())
    }

    /// A copy of the field `f`.
    fn field(&self, scope: Scope<'a>, f: &'a Field, out: &mut Out<'a>) -> Result<Field> {
        self.add(f.key.len() + attributes_length(&f.attrs))?;
        Ok(Field {
            key: f.key.clone(),
            optional: f.optional,
            ty: self.copy((scope, &f.ty), out)?,
            pos: self.pos(scope, f.pos, out),
            attrs: self.attrs(scope, &f.attrs, out),
        })
    }

    /// A copy of the case `c`: the record it takes is written out, unless it is wide.
    fn case(&self, scope: Scope<'a>, c: &'a Case, out: &mut Out<'a>) -> Result<Case> {
        self.add(c.tag.len() + attributes_length(&c.attrs))?;
        // Whether it is a record case is decided where it is written.
        let positional = match c.payload.as_slice() {
            [one @ (Ty::Name { .. } | Ty::Param { .. })] => {
                let shape = |name: &str| self.origin(scope.file, name).ok().flatten().map(|o| o.shape);
                record_case(one, shape).is_none()
            }
            _ => false,
        };
        let payload = match c.payload.as_slice() {
            [record @ Ty::Record { closed, pos, .. }] => {
                let members = self.members((scope, record))?;
                if members.len() > WIDE {
                    vec![self.copy((scope, record), out)?]
                } else {
                    let field = |m: &Member<'a>| match *m {
                        Member::Field(scope, f) => self.field(scope, f, out),
                        Member::Case(..) => unreachable!("a record's member"),
                    };
                    let fields = members.iter().map(field).collect::<Result<_>>()?;
                    vec![Ty::Record { closed: *closed, fields, spreads: vec![], pos: self.pos(scope, *pos, out) }]
                }
            }
            items => items.iter().map(|t| self.copy((scope, t), out)).collect::<Result<_>>()?,
        };
        Ok(Case {
            tag: c.tag.clone(),
            payload,
            positional,
            pos: self.pos(scope, c.pos, out),
            attrs: self.attrs(scope, &c.attrs, out),
        })
    }

    /// A copy of a type in a member: it names the types written inline in
    /// it, and is an alias of the file, once for all its copies, if it is large.
    fn copy(&self, at: At<'a>, out: &mut Out<'a>) -> Result<Ty> {
        if let Some(ty) = self.small(at, out, &mut { LARGE })? {
            return Ok(ty);
        }
        let (scope, ty) = self.argument(at);
        let key = (scope.file, ty.pos(), scope.given);
        let name = match out.aliases.get(&key) {
            Some(name) => name.clone(),
            None => {
                let names = &self.names[out.to];
                let free = |name: &String| {
                    !names.types.contains_key(name.as_str()) && !names.modules.contains_key(name.as_str())
                };
                let name = (out.aliases.len() + 1..)
                    .map(|n| format!("{}Part{n}", scope.owner.name))
                    .find(|name| free(name) && !out.aliases.values().any(|n| n == name))
                    .expect("one of the names is free");
                out.aliases.insert(key, name.clone());
                out.pending.push((name.clone(), (scope, ty)));
                name
            }
        };
        Ok(Ty::Name { name, args: vec![], pos: self.pos(scope, ty.pos(), out) })
    }

    /// A copy of a type of at most `left` names; None if it has more.
    fn small(&self, at: At<'a>, out: &mut Out<'a>, left: &mut usize) -> Result<Option<Ty>> {
        let (scope, ty) = self.argument(at);
        let width = if let Ty::Name { args, .. } = ty { args.len() } else { 0 };
        if width >= *left {
            return Ok(None);
        }
        *left -= 1;
        self.add(NAME)?;
        if let Ty::Param { .. } = ty {
            return Ok(Some(ty.clone()));
        }
        let (name, parts) = self.name(scope, ty, out)?;
        let mut args = Vec::with_capacity(parts.len());
        for part in parts {
            match self.small(part, out, left)? {
                Some(arg) => args.push(arg),
                None => return Ok(None),
            }
        }
        Ok(Some(Ty::Name { name, args, pos: self.pos(scope, ty.pos(), out) }))
    }

    /// The name of `ty`, no parameter, in the file being made, and what it
    /// is applied to: the name it has in its own file, else its key in
    /// `out.imports`, the id of the type or of the one written inline there.
    fn name(&self, scope: Scope<'a>, ty: &'a Ty, out: &mut Out<'a>) -> Result<(String, Vec<At<'a>>)> {
        if let Ty::Name { name, args, .. } = ty {
            let args = args.iter().map(|a| (scope, a)).collect();
            if scope.file == out.to {
                return Ok((name.clone(), args));
            }
            let Some(origin) = self.origin(scope.file, name)? else { return Ok((name.clone(), args)) };
            let key = origin.id.clone();
            out.imports.entry(key.clone()).or_insert(origin);
            return Ok((key, args));
        }
        let (file, owner) = (scope.file, scope.owner);
        let id = self.id(file, &self.inline_names(file, owner)[&ty.pos()]);
        let occurs = self.occurs(file, owner, ty);
        let given = self.given.borrow();
        let args = scope.given.map_or(vec![], |g| occurs.iter().map(|&i| given[g][i]).collect());
        drop(given);
        if !out.imports.contains_key(&id) {
            let shape = match ty {
                Ty::Record { .. } => {
                    Shape::Record(reserved(self.members((scope, ty))?.iter().filter_map(|m| match m {
                        Member::Field(_, f) => Some(f.key.as_str()),
                        Member::Case(..) => None,
                    })))
                }
                _ => Shape::Other,
            };
            let origin = Origin {
                place: self.place(file, &self.id(file, &owner.name)),
                id: id.clone(),
                params: occurs.len(),
                shape,
                nominal: true,
                template: None,
                secret: self.holds_secret((scope, ty))?,
                inline: Some(Inline { within: owner.name.clone(), shown: ty.to_string() }),
            };
            out.imports.insert(id.clone(), origin);
        }
        Ok((id, args))
    }

    /// Whether `ty`, written inline, has a `Secret` in it, at any depth.
    fn holds_secret(&self, at: At<'a>) -> Result<bool> {
        let without = &mut *self.without_secret.borrow_mut();
        let (mut seen, mut todo) = (HashSet::new(), vec![at]);
        while let Some((scope, ty)) = todo.pop() {
            let key = (scope.file, ty.pos(), scope.given);
            // Nothing in a definition without one has one.
            let none = !self.secret.contains(self.id(scope.file, &scope.owner.name).as_str());
            if none || without.contains(&key) || !seen.insert(key) {
                continue;
            }
            match ty {
                Ty::Param { .. } => {}
                Ty::Name { name, args, .. } => {
                    if name == "Secret"
                        || self.source(scope.file, name)?.is_some_and(|(_, d)| self.secret.contains(&d.id))
                    {
                        return Ok(true);
                    }
                    todo.extend(args.iter().map(|a| (scope, a)));
                }
                Ty::Record { .. } | Ty::Variant { .. } => {
                    todo.extend(self.members((scope, ty))?.iter().flat_map(|m| match *m {
                        Member::Field(scope, f) => vec![(scope, &f.ty)],
                        Member::Case(scope, c) => c.payload.iter().map(|t| (scope, t)).collect(),
                    }));
                }
            }
        }
        without.extend(seen);
        Ok(false)
    }

    fn inline_names(&self, file: usize, owner: &TypeDef) -> Rc<HashMap<usize, String>> {
        let known = &mut *self.inline.borrow_mut();
        known.entry((file, owner.pos)).or_insert_with(|| Rc::new(self.naming.inline(owner))).clone()
    }

    /// The parameters of `owner` that occur in `ty`, written inline in it, by their places.
    fn occurs(&self, file: usize, owner: &TypeDef, ty: &Ty) -> Rc<Vec<usize>> {
        let find = || {
            let mut found = HashSet::new();
            crate::codegen::params_in(ty, &mut found);
            Rc::new((0..owner.params.len()).filter(|&i| found.contains(owner.params[i].as_str())).collect())
        };
        self.occurs.borrow_mut().entry((file, ty.pos())).or_insert_with(find).clone()
    }

    /// For a parameter, the argument it stands for, and where that is written.
    fn argument(&self, (scope, ty): At<'a>) -> At<'a> {
        let (Ty::Param { name, .. }, Some(given)) = (ty, scope.given) else { return (scope, ty) };
        let place = scope.owner.params.iter().position(|p| p == name);
        place.and_then(|i| self.given.borrow()[given].get(i).copied()).unwrap_or((scope, ty))
    }

    /// The record or variant that the name `name` in file `i` stands for, if
    /// it does: each chain of names is followed once.
    fn body(&self, i: usize, name: &str) -> Result<Option<At<'a>>> {
        let written = |i: usize, name: &str| -> Result<Option<(usize, usize)>> {
            let Some((file, def)) = self.source(i, name)? else { return Ok(None) };
            Ok(self.names[file].types.get(type_name(&def.id)).map(|&d| (file, d)))
        };
        let mut next = written(i, name)?;
        let mut args: Vec<At> = vec![];
        let mut way = vec![];
        let body = loop {
            let Some((file, d)) = next else { return Ok(None) };
            let owner = &self.parsed[file].types[d];
            let given = if owner.params.is_empty() {
                if let Some(&body) = self.bodies.borrow().get(&(file, d)) {
                    break body;
                }
                way.push((file, d));
                None
            } else {
                let mut all = self.given.borrow_mut();
                all.push(std::mem::take(&mut args));
                Some(all.len() - 1)
            };
            let (scope, ty) = self.argument((Scope { file, owner, given }, &owner.ty));
            match ty {
                Ty::Record { .. } | Ty::Variant { .. } => break (scope, ty),
                Ty::Param { .. } => return Ok(None),
                Ty::Name { name, args: written_args, .. } => {
                    args = written_args.iter().map(|a| self.argument((scope, a))).collect();
                    next = written(scope.file, name)?;
                }
            }
        };
        self.bodies.borrow_mut().extend(way.into_iter().map(|d| (d, body)));
        Ok(Some(body))
    }

    /// For each of `spreads`, written in file `i`, the members it copies.
    fn spread(&self, i: usize, spreads: &[Spread], want: &str) -> Result<Vec<Rc<Vec<Member<'a>>>>> {
        spreads.iter().map(|s| self.members(self.spread_body(i, s, want)?)).collect()
    }

    /// The record or variant that `s`, written in file `i`, copies the
    /// members of. haus-fmt-schema has checked that it is one; the error is for safety.
    fn spread_body(&self, i: usize, s: &Spread, want: &str) -> Result<At<'a>> {
        let fits = |ty: &Ty| match ty {
            Ty::Record { .. } => want == "record",
            Ty::Variant { .. } => want == "variant",
            _ => false,
        };
        self.body(i, &s.name)?.filter(|(_, ty)| fits(ty)).ok_or_else(|| {
            Error::new(Code::InvalidSpread, format!("{} is not a {want}, so it can't be spread here", s.name))
        })
    }

    /// The members of the record or variant `at`, those its spreads copy among them.
    fn members(&self, at: At<'a>) -> Result<Rc<Vec<Member<'a>>>> {
        let key = |(scope, ty): At| (scope.file, ty.pos(), scope.given);
        // Those that it copies from come first, on this list.
        let mut todo = vec![at];
        while let Some(&(scope, ty)) = todo.last() {
            if self.members.borrow().contains_key(&key((scope, ty))) {
                todo.pop();
                continue;
            }
            let (spreads, want) = match ty {
                Ty::Record { spreads, .. } => (spreads, "record"),
                Ty::Variant { spreads, .. } => (spreads, "variant"),
                _ => (const { &vec![] }, ""),
            };
            let bodies = spreads.iter().map(|s| self.spread_body(scope.file, s, want)).collect::<Result<Vec<_>>>()?;
            let known = self.members.borrow();
            let missing: Vec<At> = bodies.iter().copied().filter(|&b| !known.contains_key(&key(b))).collect();
            if !missing.is_empty() {
                todo.extend(missing);
                continue;
            }
            let copies = bodies.iter().map(|&b| known[&key(b)].clone()).collect();
            drop(known);
            let members = match ty {
                Ty::Record { fields, .. } => merged(fields, spreads, copies, |m| {
                    Ok(match m {
                        Merged::Own(f) => Member::Field(scope, f),
                        Merged::Copy(m) => m,
                    })
                })?,
                Ty::Variant { cases, .. } => merged(cases, spreads, copies, |m| {
                    Ok(match m {
                        Merged::Own(c) => Member::Case(scope, c),
                        Merged::Copy(m) => m,
                    })
                })?,
                _ => vec![],
            };
            self.members.borrow_mut().insert(key((scope, ty)), Rc::new(members));
        }
        Ok(self.members.borrow()[&key(at)].clone())
    }

    /// The ids of the definitions in which the types are written inline
    /// that copied members hold, in any file.
    fn owners(&self) -> Result<HashSet<String>> {
        let (mut owners, mut seen) = (HashSet::new(), HashSet::new());
        // Every type written in a file, then the types of the members copied there.
        let mut own: Vec<(usize, &'a Ty)> = vec![];
        own.extend(self.parsed.iter().enumerate().flat_map(|(i, f)| f.types.iter().map(move |d| (i, &d.ty))));
        let mut copied: Vec<At> = vec![];
        while let Some((i, ty)) = own.pop() {
            let copies = match ty {
                Ty::Param { .. } => vec![],
                Ty::Name { args, .. } => {
                    own.extend(args.iter().map(|a| (i, a)));
                    vec![]
                }
                Ty::Record { fields, spreads, .. } => {
                    own.extend(fields.iter().map(|f| (i, &f.ty)));
                    self.spread(i, spreads, "record")?
                }
                Ty::Variant { cases, spreads, .. } => {
                    own.extend(cases.iter().flat_map(|c| &c.payload).map(|t| (i, t)));
                    self.spread(i, spreads, "variant")?
                }
            };
            for member in copies.iter().flat_map(|c| c.iter()) {
                match *member {
                    Member::Field(scope, f) => copied.push((scope, &f.ty)),
                    // The record of a case is written out in the copy, unless it is wide.
                    Member::Case(scope, Case { payload, .. }) => match payload.as_slice() {
                        [record @ Ty::Record { .. }] if self.members((scope, record))?.len() <= WIDE => {
                            for m in self.members((scope, record))?.iter() {
                                if let Member::Field(scope, f) = *m {
                                    copied.push((scope, &f.ty));
                                }
                            }
                        }
                        items => copied.extend(items.iter().map(|t| (scope, t))),
                    },
                }
            }
            while let Some(at) = copied.pop() {
                let (scope, ty) = self.argument(at);
                if !seen.insert((scope.file, ty.pos(), scope.given)) {
                    continue;
                }
                match ty {
                    Ty::Param { .. } => {}
                    Ty::Name { args, .. } => copied.extend(args.iter().map(|a| (scope, a))),
                    Ty::Record { .. } | Ty::Variant { .. } => {
                        owners.insert(self.id(scope.file, &scope.owner.name));
                    }
                }
            }
        }
        Ok(owners)
    }
}

/// How much text the attributes add: the message of `@deprecated`.
fn attributes_length(attrs: &[Attribute]) -> usize {
    schema::deprecation(attrs).map_or(0, |why| why.unwrap_or_default().len())
}

/// A member of a record or variant: its own, or a copy.
enum Merged<'a, T> {
    Own(&'a T),
    Copy(Member<'a>),
}

/// The members `own` with those that `spreads` copy, each spread's where it
/// is written: before the own member `s.at`, or after the last one.
fn merged<'a, T, U>(
    own: &'a [T],
    spreads: &[Spread],
    copies: Vec<Rc<Vec<Member<'a>>>>,
    mut make: impl FnMut(Merged<'a, T>) -> Result<U>,
) -> Result<Vec<U>> {
    let mut out = Vec::with_capacity(own.len() + copies.iter().map(|c| c.len()).sum::<usize>());
    let mut spreads = spreads.iter().zip(&copies).peekable();
    for i in 0..=own.len() {
        while let Some((_, copies)) = spreads.next_if(|(s, _)| s.at <= i || i == own.len()) {
            for &member in copies.iter() {
                out.push(make(Merged::Copy(member))?);
            }
        }
        if let Some(member) = own.get(i) {
            out.push(make(Merged::Own(member))?);
        }
    }
    Ok(out)
}

/// The path of `path` from the directory `dir`, without the extension, with
/// `..` as `up`: `["billing", "common"]`, `["up", "shared", "money"]`.
fn segments(dir: &Path, path: &Path) -> Vec<String> {
    let (dir, path): (Vec<Component>, Vec<Component>) = (dir.components().collect(), path.components().collect());
    let common = dir.iter().zip(&path).take_while(|(a, b)| a == b).count();
    let up = (common..dir.len()).map(|_| "up".to_owned());
    let down = path[common..].iter().map(|c| c.as_os_str().to_string_lossy().into_owned());
    let mut all: Vec<String> = up.chain(down).collect();
    if let Some(last) = all.last_mut() {
        *last = last.strip_suffix(".schema.haus").unwrap_or(last).to_owned();
    }
    all
}

/// Names for the units after the root, made by `name` from their segments,
/// different from each other and from `taken`: a second `billing_common`
/// is `billing_common<sep>2`.
pub(crate) fn module_names(
    units: &[Unit],
    taken: &[&str],
    sep: &str,
    name: impl Fn(&[String]) -> String,
) -> Vec<String> {
    let mut used: HashSet<String> = taken.iter().map(|t| t.to_string()).collect();
    units
        .iter()
        .map(|u| {
            let base = name(&u.segments);
            let mut candidate = base.clone();
            let mut n = 1;
            while !used.insert(candidate.clone()) {
                n += 1;
                candidate = format!("{base}{sep}{n}");
            }
            candidate
        })
        .collect()
}

/// Checks the codecs' ids (spec §13.4): one codec per id, and each names a
/// type of the schema that the generated code has, or a type of the prelude
/// without parameters (`prelude#Decimal`). Types used inside packages'
/// types are among them: the units include the codec closure ([`units`]).
/// Both are mistakes of the build's configuration, rejected: two codecs for
/// one id without a code (not a mistake in a schema or data), and a codec
/// whose id names no type as `unused-codec` (spec §13.4: which MAY be an
/// error instead of a warning).
pub(crate) fn check_codecs<'a>(units: &[Unit], ids: impl IntoIterator<Item = &'a str>) -> Result<()> {
    let ids: Vec<&str> = ids.into_iter().collect();
    let mut seen = HashSet::new();
    if let Some(twice) = ids.iter().find(|id| !seen.insert(**id)) {
        return Err(Error::config(format!("two codecs for {twice}: an id has one codec")));
    }
    if ids.is_empty() {
        return Ok(());
    }
    // A codec for a type that can't have one never runs (packages.md §7):
    // a generic type, or a Stream definition.
    for id in &ids {
        if let Some(why) = no_codec(units, id) {
            return Err(Error::config(format!("a codec for {id}, which can't have one: {why}")));
        }
    }
    // Every type the generated code has: the units' own, and what they import.
    let mut known: Vec<String> = units
        .iter()
        .flat_map(|u| {
            let own = u.file.types.iter().map(|d| format!("{}#{}", u.id, d.name));
            own.chain(u.imports.values().filter(|o| o.inline.is_none()).map(|o| o.id.clone())).collect::<Vec<_>>()
        })
        .collect();
    known.sort();
    known.dedup();
    let prelude = |id: &str| id.strip_prefix("prelude#").is_some_and(|n| PRELUDE.contains(&(n, 0)));
    match ids.iter().find(|c| !prelude(c) && !known.iter().any(|k| k == *c)) {
        Some(codec) => Err(Error::new(
            Code::UnusedCodec,
            format!(
                "a codec for {codec}, but the schema has no such type (it has {}, and the prelude's)",
                known.join(", ")
            ),
        )),
        None => Ok(()),
    }
}

/// Why the type with the id `id` can't have a codec, if it can't: a generic
/// type of the prelude or of the units (`prelude#Maybe`, `@acme/lib@1#Pair`),
/// or a `Stream` definition (`Log is a Stream: set the codec for Entry`).
fn no_codec(units: &[Unit], id: &str) -> Option<String> {
    if let Some(name) = id.strip_prefix("prelude#") {
        return PRELUDE.iter().find(|(n, params)| *n == name && *params > 0).map(|(n, params)| {
            format!("{n} has {params} parameter(s): codecs are for named types without parameters")
        });
    }
    let (file, name) = id.rsplit_once('#')?;
    let def = units.iter().filter(|u| u.id == file).flat_map(|u| &u.file.types).find(|d| d.name == name);
    if let Some(def) = def {
        if !def.params.is_empty() {
            let params = def.params.join(" ");
            return Some(format!("{name} {params} has parameters: codecs are for named types without parameters"));
        }
        if let schema::Ty::Name { name: stream, args, .. } = &def.ty
            && stream == "Stream"
        {
            let item = match args.as_slice() {
                [schema::Ty::Name { name, .. }] => name.as_str(),
                _ => "its items' type",
            };
            return Some(format!("{name} is a Stream: set the codec for {item}"));
        }
    }
    let imported = units.iter().flat_map(|u| &u.imports).find(|(_, o)| o.id == id && o.template.is_some());
    imported
        .filter(|(_, o)| o.params > 0)
        .map(|(key, _)| format!("{} has parameters: codecs are for named types without parameters", type_name(key)))
}
