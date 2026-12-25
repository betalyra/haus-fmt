//! Whether a type's schema-based JSON can be `null` (spec §16.3), found once
//! for each definition of a schema: only a `Maybe` makes it so, and one that
//! reaches itself through `Maybe`, `Secret` and names never does.

use crate::graph::Parts;
use haus_schema::{InstanceId, Schema, SchemaFile, Type, TypeId};
use std::collections::{HashMap, HashSet};

/// Whether the JSON of a definition can be `null`: always, never, or as its
/// `i`-th argument's can be, or can't (`negated`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum Null {
    Is(bool),
    Argument { i: usize, negated: bool },
}

#[derive(Debug, Default)]
pub(super) struct Nullables {
    /// The `Maybe`s that reach themselves: they use the tagged form.
    circular: HashSet<TypeId>,
    definitions: HashMap<InstanceId, Null>,
}

/// The type that `ty` leads to: the item of a `Maybe` or a `Secret`, the body of a name.
fn next(schema: &Schema, ty: TypeId) -> Option<TypeId> {
    match schema.ty(ty) {
        Type::Maybe(t) | Type::Secret(t) => Some(*t),
        Type::Ref(name) | Type::Applied(name, _) => Some(schema.instance(*name).body),
        _ => None,
    }
}

impl Nullables {
    pub fn of(schema: &Schema, parts: &Parts) -> Nullables {
        let mut all = Nullables { circular: circular(schema, parts), ..Nullables::default() };
        for start in schema.files().iter().flat_map(SchemaFile::definitions).map(|d| d.template) {
            // The names on the way, each with the type looked at and whether
            // an odd number of `Maybe`s is around it: no chain is followed twice.
            let mut way = vec![(start, schema.instance(start).body, false)];
            while let Some(&(id, at, odd)) = way.last() {
                if all.definitions.contains_key(&id) {
                    way.pop();
                    continue;
                }
                let on = |at, odd| Ok((at, odd));
                let step = match schema.ty(at) {
                    Type::Maybe(item) if !all.circular.contains(&at) => on(*item, !odd),
                    Type::Secret(item) => on(*item, odd),
                    Type::Param(p) => {
                        let params = &schema.instance(id).args;
                        let i = params.iter().position(|&a| matches!(schema.ty(a), Type::Param(q) if q == p));
                        Err(i.map_or(Null::Is(odd), |i| Null::Argument { i, negated: odd }))
                    }
                    Type::Ref(name) | Type::Applied(name, _) => match all.definitions.get(name) {
                        None => {
                            way.push((*name, schema.instance(*name).body, false));
                            continue;
                        }
                        Some(Null::Is(null)) => Err(Null::Is(null ^ odd)),
                        Some(&Null::Argument { i, negated }) => match schema.ty(at) {
                            Type::Applied(_, args) if i < args.len() => on(args[i], odd ^ negated),
                            _ => Err(Null::Is(odd)),
                        },
                    },
                    _ => Err(Null::Is(odd)),
                };
                match step {
                    Ok((at, odd)) => *way.last_mut().expect("the type looked at") = (id, at, odd),
                    Err(null) => drop(all.definitions.insert(id, null)),
                }
            }
        }
        all
    }

    pub fn definition(&self, id: InstanceId) -> Null {
        self.definitions.get(&id).copied().unwrap_or(Null::Is(false))
    }

    /// Whether the `Maybe` `ty`, of a type without parameters, uses the
    /// tagged form in JSON: its item's JSON can be `null`, or it reaches itself.
    pub fn tagged(&self, schema: &Schema, ty: TypeId) -> bool {
        let (mut at, mut null) = (ty, false);
        while !self.circular.contains(&at)
            && let Some(inner) = next(schema, at)
        {
            null ^= matches!(schema.ty(at), Type::Maybe(_));
            at = inner;
        }
        !null
    }
}

/// The `Maybe`s that reach themselves through `Maybe`, `Secret` and names.
/// Each type leads to one at most, so each is walked over once: a walk that
/// meets itself has found a circle.
fn circular(schema: &Schema, parts: &Parts) -> HashSet<TypeId> {
    let (mut walked, mut circular): (HashMap<TypeId, usize>, HashSet<TypeId>) = Default::default();
    for (walk, start) in parts.types().enumerate() {
        let mut at = Some(start);
        while let Some(ty) = at.filter(|ty| !walked.contains_key(ty)) {
            walked.insert(ty, walk);
            at = next(schema, ty);
        }
        let Some(first) = at.filter(|ty| walked[ty] == walk) else { continue };
        let mut ty = first;
        loop {
            if matches!(schema.ty(ty), Type::Maybe(_)) {
                circular.insert(ty);
            }
            match next(schema, ty) {
                Some(inner) if inner != first => ty = inner,
                _ => break,
            }
        }
    }
    circular
}
