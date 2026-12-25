//! Which types have a `Secret` below them (spec §15, "Secrets"): what a tool
//! may show of the text around an issue depends on it ([`Visible`]).

use crate::resolve::Schema;
use crate::types::{Payload, Record, Type, Variant};
use std::collections::{HashMap, HashSet};

/// What a tool that shows the source line of an issue may show of it (spec
/// §15: tools should mask the values of a `Secret`), beside its place, its
/// path and its message, which never quote a secret.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum Visible {
    /// The line: the type the data is checked with has no `Secret` in it.
    Line,
    /// Only the text of the issue's own span: what is beside it on the line
    /// may be a secret.
    Span,
    /// Nothing: the span itself may hold a secret.
    #[default]
    Nothing,
}

/// A type that others refer to, by its place in the schema: those of records
/// and variants don't change, as a schema holds them in an `Arc`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
enum Node {
    Instance(usize),
    Record(usize),
    Variant(usize),
}

/// What a type is, below its arrays, maps and maybes.
enum Below<'t> {
    Secret,
    Node(Node, Parts<'t>),
    /// A scalar.
    Nothing,
}

/// The types right inside one.
enum Parts<'t> {
    Instance,
    Record(&'t Record),
    Variant(&'t Variant),
}

fn record(r: &Record) -> Node {
    Node::Record(std::ptr::from_ref(r).addr())
}

fn below(mut ty: &Type) -> Below<'_> {
    loop {
        match ty {
            Type::Secret(_) => return Below::Secret,
            Type::Array(item) | Type::Map(item) | Type::Maybe(item) => ty = item,
            Type::Ref(id) => return Below::Node(Node::Instance(id.0), Parts::Instance),
            Type::Record(r) => return Below::Node(record(r), Parts::Record(r)),
            Type::Variant(v) => {
                return Below::Node(Node::Variant(std::ptr::from_ref(&**v).addr()), Parts::Variant(v));
            }
            Type::Builtin(_) | Type::Time(_) | Type::Param(_) => return Below::Nothing,
        }
    }
}

/// The types of a schema that have a `Secret` below them, at any depth.
#[derive(Debug, Clone)]
pub(crate) struct Secrets(HashSet<Node>);

impl Secrets {
    /// Found in time linear in the schema: from the types that have a
    /// `Secret` right inside, up through those that refer to them.
    pub(crate) fn of(schema: &Schema) -> Secrets {
        let mut parents: HashMap<Node, Vec<Node>> = HashMap::new();
        let mut holding: HashSet<Node> = HashSet::new();
        let mut seen: HashSet<Node> = HashSet::new();
        // Each type still to look at, and what it is right inside.
        let mut todo: Vec<(Node, &Type)> =
            schema.instances().iter().enumerate().map(|(i, x)| (Node::Instance(i), &x.body)).collect();
        while let Some((parent, ty)) = todo.pop() {
            let (node, parts) = match below(ty) {
                Below::Nothing => continue,
                Below::Secret => {
                    holding.insert(parent);
                    continue;
                }
                Below::Node(node, parts) => (node, parts),
            };
            parents.entry(node).or_default().push(parent);
            if !seen.insert(node) {
                continue;
            }
            match parts {
                Parts::Instance => {}
                Parts::Record(r) => todo.extend(r.fields.iter().map(|f| (node, &f.ty))),
                Parts::Variant(v) => {
                    for case in &v.cases {
                        match &case.payload {
                            Payload::None => {}
                            Payload::Named(t) => todo.push((node, t)),
                            Payload::Positional(items) => todo.extend(items.iter().map(|t| (node, t))),
                            Payload::Record(r) => {
                                parents.entry(record(r)).or_default().push(node);
                                todo.extend(r.fields.iter().map(|f| (record(r), &f.ty)));
                            }
                        }
                    }
                }
            }
        }
        let mut up: Vec<Node> = holding.iter().copied().collect();
        while let Some(node) = up.pop() {
            for &parent in parents.get(&node).into_iter().flatten() {
                if holding.insert(parent) {
                    up.push(parent);
                }
            }
        }
        Secrets(holding)
    }

    /// Whether the schema has a `Secret` anywhere.
    pub(crate) fn any(&self) -> bool {
        !self.0.is_empty()
    }

    /// Whether a value of the type `ty`, of the schema, can have a secret in it, or be one.
    pub(crate) fn below(&self, ty: &Type) -> bool {
        match below(ty) {
            Below::Secret => true,
            Below::Node(node, _) => self.0.contains(&node),
            Below::Nothing => false,
        }
    }

    /// [`Secrets::below`] for a record type.
    pub(crate) fn below_record(&self, r: &Record) -> bool {
        self.0.contains(&record(r))
    }
}
