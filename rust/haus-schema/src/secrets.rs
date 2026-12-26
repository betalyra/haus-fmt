//! Which types have a `Secret` below them (spec §15, "Secrets"): what a tool
//! may show of the text around an issue depends on it ([`Visible`]).

use crate::resolve::Schema;
use crate::types::{Payload, Type, TypeId};
use std::collections::HashMap;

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

/// The types of a schema that have a `Secret` below them, at any depth: per type, by its number.
#[derive(Debug, Clone)]
pub(crate) struct Secrets(Vec<bool>);

impl Secrets {
    /// Found in time linear in the schema: from each `Secret` up through the
    /// types that refer to it.
    pub(crate) fn of(schema: &Schema) -> Secrets {
        let types = schema.types();
        let mut parents: Vec<Vec<u32>> = vec![vec![]; types.len()];
        // After the types, a vertex for each payload, which the copies of a case share.
        let mut payloads = HashMap::new();
        let mut holding = vec![false; types.len()];
        let mut up = vec![];
        for (ty, n) in types.iter().zip(0u32..) {
            let inside: Vec<TypeId> = match ty {
                Type::Secret(_) => {
                    holding[n as usize] = true;
                    up.push(n);
                    vec![]
                }
                Type::Builtin(_) | Type::Time(_) | Type::Param(_) => vec![],
                Type::Array(t) | Type::Map(t) | Type::Maybe(t) => vec![*t],
                Type::Ref(id) => vec![schema.instance(*id).body],
                Type::Applied(id, args) => args.iter().copied().chain([schema.instance(*id).body]).collect(),
                Type::Record(r) => r.fields.iter().map(|f| f.ty).collect(),
                Type::Variant(v) => {
                    for c in &v.cases {
                        let vertex = match &c.payload {
                            Payload::None => continue,
                            Payload::Record(t) => t.0,
                            Payload::Positional(args) => *payloads.entry(args.as_ptr()).or_insert_with(|| {
                                let vertex = parents.len() as u32;
                                parents.push(vec![]);
                                args.iter().for_each(|t| parents[t.index()].push(vertex));
                                vertex
                            }),
                        };
                        parents[vertex as usize].push(n);
                    }
                    vec![]
                }
            };
            inside.into_iter().for_each(|t| parents[t.index()].push(n));
        }
        holding.resize(parents.len(), false);
        while let Some(n) = up.pop() {
            for &parent in &parents[n as usize] {
                if !std::mem::replace(&mut holding[parent as usize], true) {
                    up.push(parent);
                }
            }
        }
        Secrets(holding)
    }

    /// Whether the schema has a `Secret` anywhere.
    pub(crate) fn any(&self) -> bool {
        self.0.contains(&true)
    }

    /// Whether a value of the type `ty`, of the schema, can have a secret in it, or be one.
    #[inline]
    pub(crate) fn below(&self, ty: TypeId) -> bool {
        self.0[ty.index()]
    }
}
