//! From the types as they are written ([`Graph`]) to the types of the
//! schema: the instances of every definition, their members after spreads,
//! and where names lead (spec §14, "The compiled schema").
//!
//! An instance has the nodes of its definition again, the arguments in
//! place of the parameters, and pays for them before it is made. Its types
//! refer to those of its arguments, and a member copied by a spread to the
//! types it has where it is written: nothing else is copied. Two arguments
//! are the same type when they have the same number: a type written in an
//! argument is looked up among those there are, by the numbers of its parts.

use crate::cost::Budget;
use crate::graph::{End, Graph, Kind, Member, Wrap, Wrong, components, size};
use crate::quote;
use crate::types::{Builtin, Case, Field, Instance, InstanceId, Payload, Record, Type, TypeId, Variant};
use haus::ErrorCode as Code;
use std::collections::{HashMap, HashSet};
use std::sync::Arc;

/// So many `Secret`s may stand directly around one another (spec §14).
const MAX_SECRETS: u32 = 4;

/// The types and instances of a schema, by their numbers. The instance of
/// the definition with the number `d` is the `d`-th: its type if it has no
/// parameters, else its template; the instances of generic types come after.
#[derive(Debug, Default)]
pub(crate) struct Types {
    pub types: Vec<Type>,
    pub instances: Vec<Instance>,
}

/// What a type in an argument is, by the numbers of its parts: two that are
/// equal are one type. The others are one by themselves: a built-in type, a
/// parameter, and a named type (its reference).
#[derive(PartialEq, Eq, Hash)]
enum Term {
    Wrap(Wrap, TypeId),
    Result(TypeId, TypeId),
    /// A generic type applied, in a template.
    Applied(u32, Arc<[TypeId]>),
    /// A record or variant written in an argument: where, and what the
    /// parameters that occur in it stand for.
    Inline(u32, Box<[TypeId]>),
}

/// What the instances need of the nodes, found once.
struct Facts {
    /// Whether a node stands in an argument of a definition, not below a record or variant there.
    in_argument: Vec<bool>,
    /// For a record or variant that does, the parameters that occur in it, each once.
    occurs: Vec<Box<[u32]>>,
}

type R<T> = Result<T, Wrong>;

struct Maker<'a> {
    graph: &'a Graph,
    facts: Facts,
    out: Types,
    /// Per instance: whether its body is made.
    made: Vec<bool>,
    /// The instances of generic definitions, by the definition and the arguments.
    applied: HashMap<(u32, Arc<[TypeId]>), InstanceId>,
    terms: HashMap<Term, TypeId>,
    builtins: HashMap<Builtin, TypeId>,
    times: HashMap<&'static str, TypeId>,
    /// Per type in an argument, how many `Secret`s stand directly around one another at its top.
    secrets: HashMap<TypeId, u32>,
    /// Per key or tag, the record or variant it was last seen in.
    seen: Vec<u32>,
    shape: u32,
}

/// The types of the schema `graph`, whose definitions come in the order
/// `order`. Every definition pays for its entries before anything is made,
/// and every instance before it is.
pub(crate) fn types(graph: &Graph, order: &[u32], budget: &Budget) -> R<Types> {
    for (d, def) in graph.defs.iter().enumerate() {
        pay(graph, d as u32, d as u32, def.pos, budget)?;
    }
    let mut m = Maker {
        graph,
        facts: Facts::new(graph, budget)?,
        out: Types::default(),
        made: vec![],
        applied: HashMap::new(),
        terms: HashMap::new(),
        builtins: HashMap::new(),
        times: HashMap::new(),
        secrets: HashMap::new(),
        seen: vec![0; graph.names.len()],
        shape: 0,
    };
    for (d, def) in graph.defs.iter().enumerate() {
        let args = def.params.iter().map(|p| m.add(Type::Param(p.clone()))).collect();
        m.instance(d as u32, args);
    }
    // Each after the types it spreads, whose members it copies.
    for &d in order {
        m.make(InstanceId(d), budget)?;
        if graph.def(d).params.is_empty() {
            m.lead(InstanceId(d), budget)?;
        }
    }
    let mut next = graph.defs.len();
    while next < m.out.instances.len() {
        m.make(InstanceId(next as u32), budget)?;
        next += 1;
    }
    for i in 0..m.out.instances.len() {
        m.lead(InstanceId(i as u32), budget)?;
    }
    Ok(m.out)
}

/// The entries of the definition `d`, paid in `at` at `pos`.
fn pay(graph: &Graph, d: u32, at: u32, pos: usize, budget: &Budget) -> R<()> {
    let def = graph.def(d);
    if !def.standard {
        budget.turn(def.unit, def.name.clone(), def.paid.get());
        def.paid.update(|paid| paid.saturating_add(def.size));
    }
    budget.pay(def.standard, def.size, 0).map_err(|over| graph.over(at, pos, over, budget))
}

impl Facts {
    fn new(graph: &Graph, budget: &Budget) -> R<Facts> {
        let count = graph.nodes.len();
        let mut in_argument = vec![false; count];
        // From the whole to its parts, which come before it.
        for n in (0..count as u32).rev() {
            let inherits = in_argument[n as usize];
            match &graph.node(n).kind {
                Kind::Named(..) => graph.inside(n).for_each(|a| in_argument[a as usize] = true),
                Kind::Wrap(..) | Kind::Result(..) if inherits => {
                    graph.inside(n).for_each(|a| in_argument[a as usize] = true);
                }
                _ => {}
            }
        }
        // Where the nodes of each expression start: they are one run.
        let mut first: Vec<u32> = Vec::with_capacity(count);
        let mut occurs = vec![Box::default(); count];
        let mut last_in = HashMap::new();
        for n in 0..count as u32 {
            first.push(graph.inside(n).map(|k| first[k as usize]).min().unwrap_or(n));
            let shape = matches!(graph.node(n).kind, Kind::Record { .. } | Kind::Variant { .. });
            if shape && in_argument[n as usize] && !graph.def(graph.node(n).def).params.is_empty() {
                graph.step(graph.node(n).def, (n - first[n as usize]) as usize, budget)?;
                let params = (first[n as usize]..n)
                    .filter_map(|k| if let Kind::Param(p) = graph.node(k).kind { Some(p) } else { None });
                occurs[n as usize] = params.filter(|&p| last_in.insert(p, n) != Some(n)).collect();
            }
        }
        Ok(Facts { in_argument, occurs })
    }
}

impl Maker<'_> {
    fn add(&mut self, ty: Type) -> TypeId {
        self.out.types.push(ty);
        TypeId(self.out.types.len() as u32 - 1)
    }

    /// A new instance of the definition `d`, whose body is made later.
    fn instance(&mut self, d: u32, args: Arc<[TypeId]>) -> InstanceId {
        let id = InstanceId(self.out.instances.len() as u32);
        let def = self.graph.def(d);
        let refers = self.add(Type::Ref(id));
        self.out.instances.push(Instance {
            name: def.name.clone(),
            id: def.id.clone(),
            args,
            body: refers,
            stream: def.stream,
            head: id,
            refers,
            def: d,
        });
        self.made.push(false);
        id
    }

    /// The definition `d` applied to `args` in the definition `at`: the
    /// instance there is, or a new one, whose entries are paid first.
    fn apply(&mut self, d: u32, args: Arc<[TypeId]>, at: u32, pos: usize, budget: &Budget) -> R<InstanceId> {
        if let Some(&id) = self.applied.get(&(d, args.clone())) {
            return Ok(id);
        }
        pay(self.graph, d, at, pos, budget)?;
        let id = self.instance(d, args.clone());
        self.applied.insert((d, args), id);
        Ok(id)
    }

    /// The type of a term in an argument: the one there is, or the one `new` makes.
    fn term(&mut self, term: Term, new: impl FnOnce() -> Type) -> TypeId {
        if let Some(&ty) = self.terms.get(&term) {
            return ty;
        }
        let ty = self.add(new());
        self.terms.insert(term, ty);
        ty
    }

    /// Makes the body of the instance `id`: a type for each node of its
    /// definition, in order. The instances it applies are made later.
    fn make(&mut self, id: InstanceId, budget: &Budget) -> R<()> {
        if std::mem::replace(&mut self.made[id.index()], true) {
            return Ok(());
        }
        let graph = self.graph;
        let (d, args) = (self.out.instances[id.index()].def, self.out.instances[id.index()].args.clone());
        let def = graph.def(d);
        let template = id.index() < graph.defs.len() && !def.params.is_empty();
        let base = def.nodes.start;
        let mut types: Vec<TypeId> = Vec::with_capacity(def.nodes.len());
        graph.step(d, 1 + args.len(), budget)?;
        for n in def.nodes.clone() {
            let node = graph.node(n);
            let in_argument = self.facts.in_argument[n as usize];
            let part = |k: u32| types[(k - base) as usize];
            graph.step(d, 1 + self.facts.occurs[n as usize].len(), budget)?;
            let ty = match &node.kind {
                Kind::Param(p) => args[*p as usize],
                &Kind::Builtin(b) => match self.builtins.get(&b) {
                    Some(&ty) => ty,
                    None => {
                        let ty = self.add(Type::Builtin(b));
                        self.builtins.insert(b, ty);
                        ty
                    }
                },
                &Kind::Time(name) => match self.times.get(name) {
                    Some(&ty) => ty,
                    None => {
                        let ty = self.add(Type::Time(name));
                        self.times.insert(name, ty);
                        ty
                    }
                },
                &Kind::Wrap(wrap, inner) => {
                    let inner = part(inner);
                    let new = || match wrap {
                        Wrap::Array => Type::Array(inner),
                        Wrap::Map => Type::Map(inner),
                        Wrap::Maybe => Type::Maybe(inner),
                        Wrap::Secret => Type::Secret(inner),
                    };
                    if in_argument { self.term(Term::Wrap(wrap, inner), new) } else { self.add(new()) }
                }
                &Kind::Result(err, ok) => {
                    let (err, ok) = (part(err), part(ok));
                    let new = || Type::Variant(result(err, ok));
                    if in_argument { self.term(Term::Result(err, ok), new) } else { self.add(new()) }
                }
                Kind::Named(callee, _) if graph.def(*callee).params.is_empty() => {
                    self.out.instances[*callee as usize].refers
                }
                Kind::Named(callee, given) => {
                    graph.step(d, given.len(), budget)?;
                    let given: Arc<[TypeId]> = given.iter().map(|&k| part(k)).collect();
                    match template {
                        true => {
                            let applied = Type::Applied(InstanceId(*callee), given.clone());
                            self.term(Term::Applied(*callee, given), || applied)
                        }
                        false => {
                            let id = self.apply(*callee, given, d, node.pos, budget)?;
                            self.out.instances[id.index()].refers
                        }
                    }
                }
                Kind::Record { .. } | Kind::Variant { .. } => {
                    // In a template, what is inside it is not what an instance has there.
                    let term = (in_argument && !template).then(|| {
                        Term::Inline(n, self.facts.occurs[n as usize].iter().map(|&p| args[p as usize]).collect())
                    });
                    match term.as_ref().and_then(|t| self.terms.get(t)) {
                        Some(&ty) => ty,
                        None => {
                            graph.step(d, self.turns(n), budget)?;
                            let shape = self.shape(n, d, part)?;
                            let ty = self.add(shape);
                            if let Some(term) = term {
                                self.terms.insert(term, ty);
                            }
                            ty
                        }
                    }
                }
                // Nothing refers to it.
                Kind::Stream => self.out.instances[id.index()].refers,
            };
            if !template {
                self.count_secrets(n, d, &args, ty)?;
            }
            types.push(ty);
        }
        // One left out keeps its reference, which nothing reaches.
        if !types.is_empty() {
            self.out.instances[id.index()].body = types[(def.root - base) as usize];
        }
        Ok(())
    }

    /// At most [`MAX_SECRETS`] `Secret`s directly around one another, from
    /// the node `n`, whose type is `ty`, through names and the argument that
    /// a parameter stands for.
    fn count_secrets(&mut self, n: u32, d: u32, args: &[TypeId], ty: TypeId) -> R<()> {
        let End { param, secrets, .. } = self.graph.secrets[n as usize];
        let given = param.and_then(|p| self.secrets.get(&args[p as usize]).copied()).unwrap_or(0);
        let secrets = secrets.saturating_add(given);
        if secrets > MAX_SECRETS {
            let reason = format!("more than {MAX_SECRETS} Secrets directly around one another");
            return Err(self.graph.wrong(d, self.graph.def(d).pos, Code::TypeTooDeep, reason));
        }
        if secrets > 0 && self.facts.in_argument[n as usize] {
            self.secrets.insert(ty, secrets);
        }
        Ok(())
    }

    /// The members that making the record or variant at the node `n` goes
    /// through: those written, those copied in, and the arguments of its cases.
    fn turns(&self, n: u32) -> usize {
        let args = |m: &Member| if let Member::Case { args, .. } = m { args.len() } else { 0 };
        let written = self.graph.filled(n);
        let copied = self.graph.shapes[n as usize].members as usize;
        written.len() + copied + written.iter().map(args).sum::<usize>()
    }

    /// The record or variant at the node `n`, its spreads copied in: `part`
    /// gives the types of the nodes in it. A key or tag that is there twice,
    /// also one copied in, is an error.
    fn shape(&mut self, n: u32, d: u32, part: impl Fn(u32) -> TypeId) -> R<Type> {
        let graph = self.graph;
        self.shape += 1;
        let shape = self.shape;
        let (count, written) = (graph.shapes[n as usize].members as usize, graph.filled(n));
        // The spread types are made already: they come before in the order.
        let spread = |out: &Types, def: u32| {
            let head = out.instances[def as usize].head;
            out.instances[head.index()].body.index()
        };
        match graph.node(n).kind {
            Kind::Record { closed, .. } => {
                let mut fields: Vec<Field> = Vec::with_capacity(count);
                for m in written {
                    let (new, at) = match m {
                        Member::Field { sym, key, optional, ty, deprecated, pos } => {
                            let (sym, key, optional, ty) = (*sym, key.clone(), *optional, part(*ty));
                            fields.push(Field { key, sym, optional, ty, deprecated: deprecated.clone() });
                            (fields.len() - 1, *pos)
                        }
                        Member::Spread { def, pos } => {
                            let new = fields.len();
                            if let Type::Record(r) = &self.out.types[spread(&self.out, *def)] {
                                fields.extend_from_slice(&r.fields);
                            }
                            (new, *pos)
                        }
                        Member::Case { .. } => continue,
                    };
                    for f in &fields[new..] {
                        if std::mem::replace(&mut self.seen[f.sym as usize], shape) == shape {
                            let reason = format!("duplicate field {}", quote(&f.key));
                            return Err(graph.wrong(d, at, Code::DuplicateField, reason));
                        }
                    }
                }
                Ok(Type::Record(Record::new(closed, fields)))
            }
            Kind::Variant { closed, .. } => {
                let mut cases: Vec<Case> = Vec::with_capacity(count);
                for m in written {
                    let (new, at) = match m {
                        Member::Case { sym, tag, args, deprecated, pos } => {
                            let payload = match args[..] {
                                [] => Payload::None,
                                [one] if graph.is_record(one) => Payload::Record(part(one)),
                                _ => Payload::Positional(args.iter().map(|&a| part(a)).collect()),
                            };
                            cases.push(Case { tag: tag.clone(), sym: *sym, payload, deprecated: deprecated.clone() });
                            (cases.len() - 1, *pos)
                        }
                        Member::Spread { def, pos } => {
                            let new = cases.len();
                            if let Type::Variant(v) = &self.out.types[spread(&self.out, *def)] {
                                cases.extend_from_slice(&v.cases);
                            }
                            (new, *pos)
                        }
                        Member::Field { .. } => continue,
                    };
                    for c in &cases[new..] {
                        if std::mem::replace(&mut self.seen[c.sym as usize], shape) == shape {
                            let reason = format!("duplicate tag {}", quote(&c.tag));
                            return Err(graph.wrong(d, at, Code::DuplicateTag, reason));
                        }
                    }
                }
                Ok(Type::Variant(Variant::new(!closed, cases)))
            }
            _ => unreachable!("a record or variant"),
        }
    }

    /// Where the names of the instance `id` lead: each hop taken once,
    /// whatever chains it is in, and an instance on the way made if it isn't yet.
    fn lead(&mut self, id: InstanceId, budget: &Budget) -> R<()> {
        let mut way = vec![];
        let mut at = id;
        let head = loop {
            self.graph.step(self.out.instances[at.index()].def, 1, budget)?;
            self.make(at, budget)?;
            let instance = &self.out.instances[at.index()];
            if instance.head != at {
                break instance.head;
            }
            match self.out.types[instance.body.index()] {
                Type::Ref(next) if next != at => {
                    way.push(at);
                    at = next;
                }
                _ => break at,
            }
        };
        way.into_iter().for_each(|i| self.out.instances[i.index()].head = head);
        Ok(())
    }
}

/// `Result e a`: `closed < Err e | Ok a >`.
fn result(err: TypeId, ok: TypeId) -> Variant {
    let case = |tag: &str, sym: u32, ty: TypeId| Case {
        tag: tag.into(),
        sym,
        payload: Payload::Positional([ty].into()),
        deprecated: None,
    };
    Variant::new(false, vec![case("Err", 0, err), case("Ok", 1, ok)])
}

/// The definitions without a value that lead back to themselves (spec §14,
/// "Types without a value"), looked at in the definitions without parameters
/// and the instances, each once.
///
/// A least fixed point: each type waits for as many others as it needs a
/// value of, and has one when the last of them does. A payload that spreads
/// copied is looked at once.
pub(crate) fn uninhabited(graph: &Graph, t: &Types, budget: &Budget) -> R<Vec<u32>> {
    // The types, then a vertex for each payload, which needs a value of each argument.
    let mut waits: Vec<u32> = vec![1; t.types.len()];
    let mut waiting: Vec<Vec<u32>> = vec![vec![]; t.types.len()];
    let mut leads: Vec<Vec<u32>> = vec![vec![]; t.types.len()];
    let mut have: Vec<u32> = vec![];
    let mut payloads: HashMap<*const TypeId, u32> = HashMap::new();
    for (i, ty) in t.types.iter().enumerate() {
        let n = i as u32;
        let members = match ty {
            Type::Record(r) => r.fields.len(),
            Type::Variant(v) => v.cases.len(),
            _ => 0,
        };
        graph.step(0, 1 + members, budget)?;
        // What it needs a value of, and what else is in it.
        let (needs, others): (Vec<TypeId>, Vec<TypeId>) = match ty {
            Type::Ref(id) => (vec![t.instances[id.index()].body], vec![]),
            Type::Secret(inner) => (vec![*inner], vec![]),
            Type::Array(inner) | Type::Map(inner) | Type::Maybe(inner) => (vec![], vec![*inner]),
            Type::Record(r) => {
                let (optional, required): (Vec<_>, Vec<_>) = r.fields.iter().partition(|f| f.optional);
                let types = |fields: Vec<&Field>| fields.into_iter().map(|f| f.ty).collect();
                (types(required), types(optional))
            }
            _ => (vec![], vec![]),
        };
        leads[i].extend(needs.iter().chain(&others).map(|ty| ty.0));
        waits[i] = needs.len() as u32;
        needs.iter().for_each(|ty| waiting[ty.index()].push(n));
        match ty {
            Type::Variant(v) => {
                // Of any case.
                waits[i] = 1;
                if v.open {
                    have.push(n);
                }
                for c in &v.cases {
                    let args: &[TypeId] = match &c.payload {
                        Payload::None => {
                            have.push(n);
                            continue;
                        }
                        Payload::Record(ty) => std::slice::from_ref(ty),
                        Payload::Positional(args) => args,
                    };
                    // A record case is one type; the arguments of the others are shared by its copies.
                    let payload = match &c.payload {
                        Payload::Record(ty) => ty.0,
                        _ => *payloads.entry(args.as_ptr()).or_insert_with(|| {
                            let payload = waits.len() as u32;
                            waits.push(args.len() as u32);
                            waiting.push(vec![]);
                            args.iter().for_each(|a| waiting[a.index()].push(payload));
                            leads.push(args.iter().map(|a| a.0).collect());
                            payload
                        }),
                    };
                    waiting[payload as usize].push(n);
                    leads[i].push(payload);
                }
            }
            _ if needs.is_empty() => have.push(n),
            _ => {}
        }
    }
    graph.step(0, size(&waiting) + size(&leads), budget)?;
    let mut has = vec![false; waits.len()];
    while let Some(n) = have.pop() {
        if std::mem::replace(&mut has[n as usize], true) {
            continue;
        }
        for &w in &waiting[n as usize] {
            let left = &mut waits[w as usize];
            *left = left.saturating_sub(1);
            if *left == 0 {
                have.push(w);
            }
        }
    }
    let templates = |i: usize| i < graph.defs.len() && !graph.defs[i].params.is_empty();
    let empty: Vec<&Instance> = (t.instances.iter().enumerate())
        .filter(|(i, x)| !templates(*i) && !has[x.body.index()])
        .map(|(_, x)| x)
        .collect();
    if empty.is_empty() {
        return Ok(vec![]);
    }
    let component = components(&leads);
    let mut together = vec![0u32; component.len()];
    component.iter().for_each(|&c| together[c as usize] += 1);
    let mut told = HashSet::new();
    let back = |ty: TypeId| together[component[ty.index()] as usize] > 1 || leads[ty.index()].contains(&ty.0);
    Ok(empty.iter().filter(|x| back(x.body) && told.insert(x.def)).map(|x| x.def).collect())
}
