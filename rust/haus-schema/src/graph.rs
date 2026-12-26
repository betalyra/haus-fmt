//! The types of a schema's files as they are written (spec §14, "The
//! compiled schema"): each type expression a node, and what follows from
//! the nodes alone, before any instance is made: what names stand for,
//! recursion that no value ends (§9.9, §9.10), types that spread
//! themselves, and how many entries each definition has.
//!
//! The nodes of all files are in one list, a node after those inside it, so
//! the nodes of a definition are one run of it. A written type nests at most
//! 128 levels deep, and only that is read by recursion: references between
//! definitions are followed with lists, each once (§14, "The work of loading").

use crate::cost::{Budget, Over};
use crate::resolve::Fail;
use crate::syntax::{self, Ty, deprecation, unknown_type};
use crate::types::{Builtin, Deprecation, Names};
use crate::{MAX_WARNINGS, quote};
use haus::ErrorCode as Code;
use std::cell::Cell;
use std::collections::{BTreeMap, HashMap, HashSet, VecDeque};
use std::ops::Range;
use std::sync::Arc;

/// The prelude's types with one argument.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub(crate) enum Wrap {
    Array,
    Map,
    Maybe,
    Secret,
}

#[derive(Debug)]
pub(crate) enum Kind {
    /// A parameter of the definition, by its place.
    Param(u32),
    Builtin(Builtin),
    /// A type of std/time.
    Time(&'static str),
    Wrap(Wrap, u32),
    Result(u32, u32),
    /// A definition, by its number, applied to arguments.
    Named(u32, Box<[u32]>),
    /// The members as written, in [`Graph::members`].
    Record {
        closed: bool,
        members: Range<u32>,
    },
    Variant {
        closed: bool,
        members: Range<u32>,
    },
    /// `Stream a`, the whole type of a definition; nothing refers to it.
    Stream,
}

#[derive(Debug)]
pub(crate) struct Node {
    pub kind: Kind,
    /// The definition it is in.
    pub def: u32,
    /// Where it is, in the definition's file.
    pub pos: usize,
}

/// A member of a record or variant, as it is written.
#[derive(Debug)]
pub(crate) enum Member {
    Field {
        sym: u32,
        key: Arc<str>,
        optional: bool,
        ty: u32,
        deprecated: Option<Deprecation>,
        pos: usize,
    },
    Case {
        sym: u32,
        tag: Arc<str>,
        args: Box<[u32]>,
        deprecated: Option<Deprecation>,
        pos: usize,
    },
    /// `...Name`: the members of the definition.
    Spread {
        def: u32,
        pos: usize,
    },
}

/// A type definition.
#[derive(Debug)]
pub(crate) struct Def {
    /// Its file, and its place among the types of the file.
    pub unit: usize,
    pub place: usize,
    pub name: Arc<str>,
    /// Its id (spec §13.3): `@haus-fmt/money@1#Money`.
    pub id: Arc<str>,
    pub pos: usize,
    pub params: Arc<[Arc<str>]>,
    pub deprecated: Option<Deprecation>,
    pub stream: bool,
    /// A variant written directly, not in parentheses.
    pub direct: bool,
    pub ruled: bool,
    /// Of a standard module: it adds nothing to the load cost, and can't be spread.
    pub standard: bool,
    /// Its nodes; its type is `root`, for a `Stream` that of an item.
    pub nodes: Range<u32>,
    pub root: u32,
    /// Its entries: its nodes, and the members of its records and variants after their spreads.
    pub size: u64,
    /// The entries paid for it and its instances so far.
    pub paid: Cell<u64>,
}

/// A file of a schema.
pub(crate) struct Source<'a> {
    pub file: &'a syntax::File,
    /// The part of its types' ids before `#`.
    pub id: &'a str,
    /// Its own types and those it imports from files and packages: (file, type).
    pub scope: &'a HashMap<String, (usize, usize)>,
    /// Those it imports from std/time.
    pub time: &'a HashMap<String, &'static str>,
    /// It is a standard module.
    pub standard: bool,
}

/// Definitions of the first file that the batch format of rules.md Appendix
/// A leaves out or takes for `Any`, by their places: their types don't resolve.
#[derive(Debug, Default)]
pub(crate) struct Unresolved {
    pub left_out: HashSet<usize>,
    pub any: HashSet<usize>,
}

/// An error about a definition.
pub(crate) struct Wrong {
    pub fail: Fail,
    pub def: Option<u32>,
}

/// What to point out about a schema's files: their warnings (spec §14), the
/// first [`MAX_WARNINGS`] in the order of the files and in source order. A
/// warning past them is counted, and nothing is made for it.
#[derive(Debug, Clone, Default)]
pub(crate) struct Notices {
    /// By file, place, and how they were found: of two at one place, a use of
    /// a deprecated type is the last.
    kept: BTreeMap<(usize, usize, bool, usize), (Code, String)>,
    /// How many were found.
    found: usize,
}

impl Notices {
    pub(crate) fn add(&mut self, unit: usize, pos: usize, code: Code, reason: impl FnOnce() -> String) {
        let at = (unit, pos, code == Code::Deprecated, self.found);
        self.found += 1;
        if self.kept.len() == MAX_WARNINGS {
            if self.kept.last_key_value().is_some_and(|(last, _)| *last < at) {
                return;
            }
            self.kept.pop_last();
        }
        self.kept.insert(at, (code, reason()));
    }

    /// Counts `n` more, which are after all others of their file.
    pub(crate) fn leave_out(&mut self, n: usize) {
        self.found += n;
    }

    /// How many are left out.
    pub(crate) fn left_out(&self) -> usize {
        self.found - self.kept.len()
    }

    /// Those of the file `unit`, in source order: their places, codes and reasons.
    pub(crate) fn of(&self, unit: usize) -> impl Iterator<Item = (usize, Code, &str)> {
        let of_unit = self.kept.range((unit, 0, false, 0)..(unit + 1, 0, false, 0));
        of_unit.map(|(&(_, pos, _, _), (code, reason))| (pos, *code, reason.as_str()))
    }
}

/// The types of a schema's files, as nodes.
#[derive(Debug, Default)]
pub(crate) struct Graph {
    pub defs: Vec<Def>,
    pub nodes: Vec<Node>,
    pub members: Vec<Member>,
    pub names: Names,
    /// Where the names from each node end.
    pub ends: Vec<End>,
    /// The same, through `Secret`s, which are counted.
    pub secrets: Vec<End>,
    /// Per record and variant node: what it has after its spreads.
    pub shapes: Vec<Shape>,
    /// The uses of deprecated types.
    pub notices: Notices,
}

/// Where the names from a node end: a node that is no name, or a parameter
/// of the definition the node is in.
#[derive(Debug, Clone, Copy, Default)]
pub(crate) struct End {
    pub node: u32,
    pub param: Option<u32>,
    /// The `Secret`s passed on the way.
    pub secrets: u32,
}

/// What a record or variant has after its spreads, known by arithmetic.
#[derive(Debug, Clone, Copy, Default)]
pub(crate) struct Shape {
    /// How many members.
    pub members: u64,
    /// How many of the members written bring one or more: these stand first,
    /// and the spreads of types without members after them.
    pub filled: usize,
    /// The last one, as it is written: the only one, if there is one.
    pub last: Option<u32>,
    /// Its first field that schema-based JSON has another use for (spec §16.3).
    pub reserved: Option<&'static str>,
}

type R<T> = Result<T, Wrong>;

impl Graph {
    /// The types of `sources`, with every rule of spec §14 that needs no
    /// instance checked, and the order in which types are built: each
    /// definition after those it spreads and the names it stands for.
    pub(crate) fn new(sources: &[Source], leave: &Unresolved, budget: &Budget) -> R<(Graph, Vec<u32>)> {
        let mut g = Graph::default();
        let mut first = vec![];
        for (unit, s) in sources.iter().enumerate() {
            first.push(g.defs.len());
            g.declare(unit, s);
        }
        for (unit, s) in sources.iter().enumerate() {
            let mut names = HashSet::new();
            for (place, def) in s.file.types.iter().enumerate() {
                let d = first[unit] + place;
                if !names.insert(def.name.as_str()) && !(unit == 0 && leave.left_out.contains(&place)) {
                    let reason = format!("{} is defined twice", quote(&def.name));
                    return Err(g.wrong(d as u32, def.pos, Code::DuplicateType, reason));
                }
                Reader { graph: &mut g, sources, first: &first, leave, def: d as u32, params: HashMap::new() }
                    .read(def)?;
                let (nodes, params) = (g.defs[d].nodes.len(), def.params.len());
                budget.step(1 + params + nodes).map_err(|over| g.over(d as u32, def.pos, over, budget))?;
            }
        }
        g.secrets = g.follow(true, budget)?;
        g.ends = g.follow(false, budget)?;
        g.growth(budget)?;
        let order = g.order(budget)?;
        g.sizes(&order, budget)?;
        Ok((g, order))
    }

    fn declare(&mut self, unit: usize, s: &Source) {
        for (place, def) in s.file.types.iter().enumerate() {
            let params: Vec<Arc<str>> = def.params.iter().map(|p| p.as_str().into()).collect();
            self.defs.push(Def {
                unit,
                place,
                name: def.name.as_str().into(),
                id: format!("{}#{}", s.id, def.name).into(),
                pos: def.pos,
                params: params.into(),
                deprecated: deprecated(&def.attrs),
                stream: matches!(&def.ty, Ty::Name { name, .. } if name == "Stream"),
                direct: def.direct,
                ruled: def.rule.is_some(),
                standard: s.standard,
                nodes: 0..0,
                root: 0,
                size: 0,
                paid: Cell::default(),
            });
        }
    }

    pub(crate) fn def(&self, d: u32) -> &Def {
        &self.defs[d as usize]
    }

    pub(crate) fn node(&self, n: u32) -> &Node {
        &self.nodes[n as usize]
    }

    /// The members written in a record or variant.
    pub(crate) fn members(&self, node: u32) -> &[Member] {
        match &self.node(node).kind {
            Kind::Record { members, .. } | Kind::Variant { members, .. } => {
                &self.members[members.start as usize..members.end as usize]
            }
            _ => &[],
        }
    }

    /// Those that bring a member, or more.
    pub(crate) fn filled(&self, node: u32) -> &[Member] {
        &self.members(node)[..self.shapes[node as usize].filled]
    }

    pub(crate) fn wrong(&self, def: u32, pos: usize, code: Code, reason: impl Into<String>) -> Wrong {
        Wrong { fail: Fail { unit: self.def(def).unit, pos, code, reason: reason.into() }, def: Some(def) }
    }

    /// The definition `def` costs too much, or loading it takes too long.
    pub(crate) fn over(&self, def: u32, pos: usize, over: Over, budget: &Budget) -> Wrong {
        self.wrong(def, pos, over.code(), budget.reason(over))
    }

    /// Counts `n` steps of loading the definition `def`.
    pub(crate) fn step(&self, def: u32, n: usize, budget: &Budget) -> R<()> {
        budget.step(n).map_err(|over| self.over(def, self.def(def).pos, over, budget))
    }

    /// The nodes right inside the node `n`, in order.
    pub(crate) fn inside(&self, n: u32) -> impl Iterator<Item = u32> {
        let (few, args): ([Option<u32>; 2], &[u32]) = match &self.node(n).kind {
            Kind::Wrap(_, a) => ([Some(*a), None], &[]),
            Kind::Result(e, a) => ([Some(*e), Some(*a)], &[]),
            Kind::Named(_, args) => ([None, None], args),
            _ => ([None, None], &[]),
        };
        let members = self.members(n).iter().flat_map(|m| match m {
            Member::Field { ty, .. } => std::slice::from_ref(ty),
            Member::Case { args, .. } => args,
            Member::Spread { .. } => &[],
        });
        few.into_iter().flatten().chain(args.iter().copied()).chain(members.copied())
    }

    /// The end of the names from each node (`secrets`: through `Secret`s
    /// too). A name's is that of its definition's type or, where that is a
    /// parameter, that of the argument given for it. A node that leads back
    /// to itself is recursion that consumes no input (§9.9): `type Q a = Q
    /// a`, used or not. Each node is looked at once, whatever chain it is in.
    fn follow(&self, secrets: bool, budget: &Budget) -> R<Vec<End>> {
        #[derive(Clone, Copy, PartialEq)]
        enum State {
            New,
            Busy,
            Done,
        }
        let mut out = vec![End::default(); self.nodes.len()];
        let mut state = vec![State::New; self.nodes.len()];
        let mut stack = vec![];
        for start in 0..self.nodes.len() as u32 {
            if state[start as usize] == State::New {
                state[start as usize] = State::Busy;
                stack.push(start);
            }
            while let Some(&n) = stack.last() {
                self.step(self.node(n).def, 1, budget)?;
                let done = |n: u32| state[n as usize] == State::Done;
                let here = End { node: n, param: None, secrets: 0 };
                // The node's end, or the node it needs first.
                let end = match &self.node(n).kind {
                    Kind::Param(p) => Ok(End { param: Some(*p), ..here }),
                    Kind::Named(d, args) => match self.def(*d).root {
                        root if !done(root) => Err(root),
                        root => match out[root as usize] {
                            End { param: Some(p), .. } if !done(args[p as usize]) => Err(args[p as usize]),
                            End { param: Some(p), secrets, .. } => {
                                let given = out[args[p as usize] as usize];
                                Ok(End { secrets: given.secrets.saturating_add(secrets), ..given })
                            }
                            end => Ok(end),
                        },
                    },
                    Kind::Wrap(Wrap::Secret, inner) if secrets => match done(*inner) {
                        false => Err(*inner),
                        true => {
                            let end = out[*inner as usize];
                            Ok(End { secrets: end.secrets.saturating_add(1), ..end })
                        }
                    },
                    _ => Ok(here),
                };
                match end {
                    Ok(end) => {
                        out[n as usize] = end;
                        state[n as usize] = State::Done;
                        stack.pop();
                    }
                    Err(next) if state[next as usize] == State::Busy => {
                        let def = self.node(next).def;
                        let reason = format!(
                            "{} refers to itself without a record field, array element or variant payload in between, \
                             so decoding it would never end",
                            quote(&self.def(def).name)
                        );
                        return Err(self.wrong(def, self.def(def).pos, Code::UnguardedRecursion, reason));
                    }
                    Err(next) => {
                        state[next as usize] = State::Busy;
                        stack.push(next);
                    }
                }
            }
        }
        Ok(out)
    }

    /// §9.10, the expansive-cycle rule: draw an edge from each parameter `a`
    /// of a definition `A` that occurs in the argument `tᵢ` of a reference `B
    /// t₁ … tₙ` in it to the i-th parameter of `B`, *expanding* unless `tᵢ` is
    /// `a` itself; an expanding edge on a cycle could make instances that grow
    /// without bound (`type T a = < X (T (Pair a a)) >`).
    ///
    /// Drawn in linear time: an argument in which several parameters occur
    /// gets a vertex of its own that they lead to, and its edge stands for
    /// those of all of them. Paths between parameters, and so cycles, are the same.
    fn growth(&self, budget: &Budget) -> R<()> {
        let mut first = Vec::with_capacity(self.defs.len());
        let mut owner = vec![];
        for (d, def) in self.defs.iter().enumerate() {
            first.push(owner.len());
            owner.resize(owner.len() + def.params.len(), d as u32);
        }
        if owner.is_empty() {
            return Ok(());
        }
        let params = owner.len();
        let mut edges: Vec<Vec<u32>> = vec![vec![]; params];
        // Per node, the vertex that the parameters occurring in it lead to.
        let mut flow: Vec<Option<u32>> = vec![None; self.nodes.len()];
        // The expanding edges: from where, to where, and the reference.
        let mut expanding: Vec<(u32, u32, u32)> = vec![];
        for (d, def) in self.defs.iter().enumerate().filter(|(_, def)| !def.params.is_empty()) {
            for n in def.nodes.clone() {
                self.step(d as u32, 1 + self.inside(n).count(), budget)?;
                if let Kind::Param(p) = self.node(n).kind {
                    flow[n as usize] = Some((first[d] as u32) + p);
                    continue;
                }
                if let Kind::Named(callee, args) = &self.node(n).kind {
                    for (i, &arg) in args.iter().enumerate() {
                        let Some(from) = flow[arg as usize] else { continue };
                        let to = (first[*callee as usize] + i) as u32;
                        edges[from as usize].push(to);
                        if !matches!(self.node(arg).kind, Kind::Param(_)) {
                            expanding.push((from, to, n));
                        }
                    }
                }
                let mut one: Option<u32> = None;
                let mut joined = None;
                for from in self.inside(n).filter_map(|k| flow[k as usize]) {
                    match (one, joined) {
                        (None, _) => one = Some(from),
                        (Some(o), None) if o == from => {}
                        (Some(o), None) => {
                            let new = edges.len() as u32;
                            edges.push(vec![]);
                            owner.push(d as u32);
                            edges[o as usize].push(new);
                            edges[from as usize].push(new);
                            joined = Some(new);
                        }
                        (Some(_), Some(j)) => edges[from as usize].push(j),
                    }
                }
                flow[n as usize] = joined.or(one);
            }
        }
        self.step(0, size(&edges), budget)?;
        let component = components(&edges);
        // The first as they are written: the outermost reference of a definition first.
        let on_cycle = expanding.iter().filter(|(from, to, _)| component[*from as usize] == component[*to as usize]);
        let Some(&(from, to, n)) = on_cycle.min_by_key(|(_, _, n)| (self.node(*n).def, self.node(*n).pos)) else {
            return Ok(());
        };
        let way = way(&edges, &component, to, from);
        let (def, target) = (self.node(n).def, owner[to as usize]);
        let name = |d: u32| quote(&self.def(d).name);
        // The parameter that comes back: the last on the way, or the one before the argument it is in.
        let is_param = |&&v: &&u32| (v as usize) < params;
        let back = *way.iter().rev().find(is_param).unwrap_or(&to);
        let place = back as usize - first[owner[back as usize] as usize];
        let param = quote(&self.def(owner[back as usize]).params[place]);
        let reason = match target == def && way.iter().all(|&v| owner[v as usize] == def) {
            true => format!(
                "{} passes its parameter {param} to itself inside a bigger type: instances could grow without bound",
                name(def)
            ),
            false => {
                let mut through = vec![def];
                through.extend(way.iter().map(|&v| owner[v as usize]));
                through.dedup();
                let shown: Vec<String> = through.iter().take(8).map(|&d| name(d)).collect();
                let more = if through.len() > 8 { " → …" } else { "" };
                format!(
                    "{} passes its parameter {param} to {} inside a bigger type, and it comes back ({}{more}): \
                     instances could grow without bound",
                    name(def),
                    if target == def { "itself".to_owned() } else { name(target) },
                    shown.join(" → ")
                )
            }
        };
        Err(self.wrong(def, self.node(n).pos, Code::GrowingRecursion, reason))
    }

    /// The definitions, each after those it spreads and those its names
    /// stand for. One that spreads itself, at any depth and through any
    /// names, is `spread-cycle`.
    fn order(&self, budget: &Budget) -> R<Vec<u32>> {
        let needs = |def: &Def| {
            if def.nodes.is_empty() {
                return vec![]; // left out
            }
            let written = def.nodes.clone().flat_map(|n| self.members(n));
            let mut out: Vec<u32> =
                written.filter_map(|m| if let Member::Spread { def, .. } = m { Some(*def) } else { None }).collect();
            // The names it stands for: that of its type, then those of the argument that one passes through.
            let mut n = def.root;
            while let Some(Node { kind: Kind::Named(d, args), .. }) = self.nodes.get(n as usize) {
                out.push(*d);
                match self.ends[self.def(*d).root as usize].param {
                    Some(p) => n = args[p as usize],
                    None => break,
                }
            }
            out
        };
        let edges: Vec<Vec<u32>> = self.defs.iter().map(needs).collect();
        self.step(0, size(&edges), budget)?;
        let component = components(&edges);
        let mut together = vec![0u32; self.defs.len()];
        component.iter().for_each(|&c| together[c as usize] += 1);
        let cyclic = |d: usize| together[component[d] as usize] > 1 || edges[d].contains(&(d as u32));
        if let Some(d) = (0..self.defs.len()).find(|&d| cyclic(d)) {
            let def = &self.defs[d];
            let reason = format!("type {} spreads itself (directly or through another type)", quote(&def.name));
            return Err(self.wrong(d as u32, def.pos, Code::SpreadCycle, reason));
        }
        // A component is one definition, numbered after those it needs.
        let mut order = vec![0; self.defs.len()];
        component.iter().zip(0..).for_each(|(&c, d)| order[c as usize] = d);
        Ok(order)
    }

    /// The members of each record and variant after its spreads, counted, and the entries of each definition.
    fn sizes(&mut self, order: &[u32], budget: &Budget) -> R<()> {
        self.shapes = vec![Shape::default(); self.nodes.len()];
        for &d in order {
            let mut size = self.def(d).nodes.len() as u64;
            for n in self.def(d).nodes.clone() {
                let (want, members) = match &self.node(n).kind {
                    Kind::Record { members, .. } => ("record", members.clone()),
                    Kind::Variant { members, .. } => ("variant", members.clone()),
                    _ => continue,
                };
                self.step(d, 1 + members.len(), budget)?;
                let mut shape = Shape::default();
                let start = members.start;
                for m in members {
                    // Where it stands from now on, unless it brings none.
                    let place = start + shape.filled as u32;
                    let reserved = match &self.members[m as usize] {
                        &Member::Spread { def, pos } => {
                            let spread = self.spread(def, want).ok_or_else(|| {
                                let name = quote(&self.def(def).name);
                                let reason = format!("{name} is not a {want}, so it can't be spread here");
                                self.wrong(d, pos, Code::InvalidSpread, reason)
                            })?;
                            if spread.members == 0 {
                                continue;
                            }
                            shape.members = shape.members.saturating_add(spread.members);
                            shape.last = spread.last.or(shape.last);
                            spread.reserved
                        }
                        member => {
                            shape.members = shape.members.saturating_add(1);
                            shape.last = Some(place);
                            match member {
                                Member::Field { key, .. } => ["_tag", "_args"].into_iter().find(|r| **key == **r),
                                _ => None,
                            }
                        }
                    };
                    shape.reserved = shape.reserved.or(reserved);
                    self.members.swap(m as usize, place as usize);
                    shape.filled += 1;
                }
                size = size.saturating_add(shape.members);
                self.shapes[n as usize] = shape;
            }
            self.defs[d as usize].size = size;
        }
        Ok(())
    }

    /// What `...Name` copies, the definition `d` being that name's: the
    /// record or variant it stands for, unless that is a standard module's.
    fn spread(&self, d: u32, want: &str) -> Option<Shape> {
        let end = self.ends[self.def(d).root as usize].node;
        let fits = match self.node(end).kind {
            Kind::Record { .. } => want == "record",
            Kind::Variant { .. } => want == "variant",
            _ => false,
        };
        (fits && !self.def(self.node(end).def).standard).then(|| self.shapes[end as usize])
    }

    /// Whether `n`, the one argument of a case, makes it a record case (spec
    /// §15), decided where it is written: names are followed to what they
    /// stand for, and a parameter of the definition is no record.
    pub(crate) fn is_record(&self, n: u32) -> bool {
        let end = self.ends[n as usize];
        end.param.is_none() && matches!(self.node(end.node).kind, Kind::Record { .. })
    }
}

pub(crate) fn deprecated(attrs: &[syntax::Attribute]) -> Option<Deprecation> {
    deprecation(attrs).map(|why| Deprecation { message: why.map(Arc::from) })
}

/// Reads the types of a definition into nodes.
struct Reader<'g, 's> {
    graph: &'g mut Graph,
    sources: &'s [Source<'s>],
    /// The number of each file's first definition.
    first: &'g [usize],
    leave: &'g Unresolved,
    def: u32,
    /// The definition's parameters, by name.
    params: HashMap<&'s str, u32>,
}

impl<'s> Reader<'_, 's> {
    fn read(mut self, def: &'s syntax::TypeDef) -> R<()> {
        let d = self.def as usize;
        let (unit, place) = (self.graph.defs[d].unit, self.graph.defs[d].place);
        let start = self.graph.nodes.len() as u32;
        if unit == 0 && self.leave.left_out.contains(&place) {
            return Ok(());
        }
        let root = if unit == 0 && self.leave.any.contains(&place) {
            self.node(Kind::Builtin(Builtin::Any), def.pos)
        } else {
            self.params = def.params.iter().map(String::as_str).zip(0..).collect();
            match &def.ty {
                Ty::Name { name, args, pos } if name == "Stream" => {
                    self.arity(name, 1, args.len(), *pos)?;
                    let item = self.ty(&args[0])?;
                    self.node(Kind::Stream, *pos);
                    item
                }
                ty => self.ty(ty)?,
            }
        };
        let def = &mut self.graph.defs[d];
        def.root = root;
        def.nodes = start..self.graph.nodes.len() as u32;
        Ok(())
    }

    fn node(&mut self, kind: Kind, pos: usize) -> u32 {
        self.graph.nodes.push(Node { kind, def: self.def, pos });
        self.graph.nodes.len() as u32 - 1
    }

    fn fail<T>(&self, pos: usize, code: Code, reason: impl Into<String>) -> R<T> {
        Err(self.graph.wrong(self.def, pos, code, reason))
    }

    fn arity(&self, name: &str, takes: usize, found: usize, pos: usize) -> R<()> {
        match takes == found {
            true => Ok(()),
            false => {
                let reason = format!("{} takes {takes} argument(s), found {found}", quote(name));
                self.fail(pos, Code::WrongArity, reason)
            }
        }
    }

    /// The definition that `name` stands for in the file.
    fn find(&self, name: &str) -> Option<u32> {
        let unit = self.graph.def(self.def).unit;
        let &(u, place) = self.sources[unit].scope.get(name)?;
        let left_out = u == 0 && self.leave.left_out.contains(&place);
        (!left_out).then(|| (self.first[u] + place) as u32)
    }

    /// The node of a type expression, after those inside it. Recursive: a
    /// type nests at most 128 levels deep, checked before the file is parsed.
    fn ty(&mut self, ty: &'s Ty) -> R<u32> {
        Ok(match ty {
            Ty::Param { name, pos } => match self.params.get(name.as_str()) {
                Some(&p) => self.node(Kind::Param(p), *pos),
                None => {
                    return self.fail(*pos, Code::UnknownParameter, format!("unknown type parameter {}", quote(name)));
                }
            },
            Ty::Name { name, args, pos } => self.named(name, args, *pos)?,
            Ty::Record { closed, fields, spreads, pos } => {
                let mut own = Vec::with_capacity(fields.len());
                for f in fields {
                    let ty = self.ty(&f.ty)?;
                    let (sym, key) = self.graph.names.add(&f.key);
                    let deprecated = deprecated(&f.attrs);
                    own.push(Member::Field { sym, key, optional: f.optional, ty, deprecated, pos: f.pos });
                }
                let members = self.members(own, spreads, "record")?;
                self.node(Kind::Record { closed: *closed, members }, *pos)
            }
            Ty::Variant { closed, cases, spreads, pos } => {
                let mut own = Vec::with_capacity(cases.len());
                for c in cases {
                    let args = c.payload.iter().map(|p| self.ty(p)).collect::<R<Box<[u32]>>>()?;
                    let (sym, tag) = self.graph.names.add(&c.tag);
                    own.push(Member::Case { sym, tag, args, deprecated: deprecated(&c.attrs), pos: c.pos });
                }
                let members = self.members(own, spreads, "variant")?;
                self.node(Kind::Variant { closed: *closed, members }, *pos)
            }
        })
    }

    fn named(&mut self, name: &str, args: &'s [Ty], pos: usize) -> R<u32> {
        let wrap = match name {
            "Array" => Some(Wrap::Array),
            "Map" => Some(Wrap::Map),
            "Maybe" => Some(Wrap::Maybe),
            "Secret" => Some(Wrap::Secret),
            _ => None,
        };
        if wrap.is_some() || name == "Stream" {
            self.arity(name, 1, args.len(), pos)?;
        }
        if let Some(wrap) = wrap {
            let inner = self.ty(&args[0])?;
            return Ok(self.node(Kind::Wrap(wrap, inner), pos));
        }
        if name == "Stream" {
            return self.fail(pos, Code::MisplacedStream, "Stream is only allowed as the whole type of a definition");
        }
        if name == "Result" {
            self.arity(name, 2, args.len(), pos)?;
            let (err, ok) = (self.ty(&args[0])?, self.ty(&args[1])?);
            return Ok(self.node(Kind::Result(err, ok), pos));
        }
        if let Some(d) = self.find(name) {
            let def = self.graph.def(d);
            self.arity(name, def.params.len(), args.len(), pos)?;
            if def.stream {
                let reason =
                    format!("{} is a Stream; a stream can only be the whole file, not part of a type", quote(name));
                return self.fail(pos, Code::MisplacedStream, reason);
            }
            let args = args.iter().map(|a| self.ty(a)).collect::<R<Box<[u32]>>>()?;
            self.used(d, pos);
            return Ok(self.node(Kind::Named(d, args), pos));
        }
        let unit = self.graph.def(self.def).unit;
        let time = self.sources[unit].time.get(name).map(|t| Kind::Time(t));
        let Some(kind) = time.or_else(|| Builtin::from_name(name).map(Kind::Builtin)) else {
            return self.fail(pos, Code::UnknownType, unknown_type(name));
        };
        self.arity(name, 0, args.len(), pos)?;
        Ok(self.node(kind, pos))
    }

    /// The members of a record or variant, its spreads at their places.
    fn members(&mut self, own: Vec<Member>, spreads: &[syntax::Spread], want: &str) -> R<Range<u32>> {
        let start = self.graph.members.len() as u32;
        let mut spreads = spreads.iter().peekable();
        let count = own.len();
        for (i, member) in own.into_iter().map(Some).chain([None]).enumerate() {
            while let Some(s) = spreads.next_if(|s| s.at == i || i == count) {
                let def = self.spread(s, want)?;
                self.graph.members.push(Member::Spread { def, pos: s.pos });
            }
            self.graph.members.extend(member);
        }
        Ok(start..self.graph.members.len() as u32)
    }

    fn spread(&mut self, s: &syntax::Spread, want: &str) -> R<u32> {
        let name = quote(&s.name);
        let Some(d) = self.find(&s.name) else {
            // A standard or built-in type is known, just not a record or variant.
            let unit = self.graph.def(self.def).unit;
            let known = self.sources[unit].time.contains_key(&s.name)
                || syntax::PRELUDE.iter().any(|(n, _)| *n == s.name.as_str());
            return match known {
                true => {
                    let reason = format!("{name} is not a {want}, so it can't be spread here");
                    self.fail(s.pos, Code::InvalidSpread, reason)
                }
                false => self.fail(s.pos, Code::UnknownType, unknown_type(&s.name)),
            };
        };
        let def = self.graph.def(d);
        let why = if !def.params.is_empty() {
            let shown: Vec<String> = def.params.iter().take(4).map(|p| quote(p)).collect();
            let params = shown.join(" ") + if def.params.len() > 4 { " …" } else { "" };
            Some(format!("{name} has parameters ({name} {params}); only a type without parameters can be spread"))
        } else if def.stream {
            Some(format!("{name} is a Stream and can't be spread"))
        } else {
            None
        };
        if let Some(why) = why {
            return self.fail(s.pos, Code::InvalidSpread, why);
        }
        self.used(d, s.pos);
        Ok(d)
    }

    /// A use of a definition: a notice if it is deprecated, outside
    /// deprecated types (spec §14).
    fn used(&mut self, d: u32, pos: usize) {
        let Graph { defs, notices, .. } = &mut *self.graph;
        let (user, used) = (&defs[self.def as usize], &defs[d as usize]);
        // A standard module is haus's own.
        if user.deprecated.is_none()
            && !user.standard
            && let Some(why) = &used.deprecated
        {
            notices.add(user.unit, pos, Code::Deprecated, || why.note(&quote(&used.name)));
        }
    }
}

/// A shortest way from the vertex `from` to `to`, both of one component: the vertices on it, both ends included.
fn way(edges: &[Vec<u32>], component: &[u32], from: u32, to: u32) -> Vec<u32> {
    let mut before = vec![None; edges.len()];
    let mut queue = VecDeque::from([from]);
    before[from as usize] = Some(from);
    while let Some(v) = queue.pop_front().filter(|&v| v != to) {
        for &w in &edges[v as usize] {
            if before[w as usize].is_none() && component[w as usize] == component[to as usize] {
                before[w as usize] = Some(v);
                queue.push_back(w);
            }
        }
    }
    let mut way = vec![to];
    while let Some(v) = before[way[way.len() - 1] as usize].filter(|&v| v != way[way.len() - 1]) {
        way.push(v);
    }
    way.reverse();
    way
}

/// How many vertices and edges a graph has, the edges of vertex `v` in `edges[v]`.
pub(crate) fn size(edges: &[Vec<u32>]) -> usize {
    edges.iter().map(|e| 1 + e.len()).sum()
}

/// The strongly connected components of a graph, the edges of vertex `v` in
/// `edges[v]`: the number of each vertex's. An edge between two components
/// leads to the smaller number (Tarjan's algorithm, its calls on a list).
pub fn components(edges: &[Vec<u32>]) -> Vec<u32> {
    const NONE: u32 = u32::MAX;
    let n = edges.len();
    let (mut index, mut low, mut component) = (vec![NONE; n], vec![0u32; n], vec![NONE; n]);
    let (mut stack, mut work, mut next, mut count) = (vec![], vec![], 0, 0);
    for start in 0..n {
        if index[start] != NONE {
            continue;
        }
        work.push((start, 0));
        while let Some((v, i)) = work.last_mut() {
            let v = *v;
            if *i == 0 && index[v] == NONE {
                (index[v], low[v]) = (next, next);
                next += 1;
                stack.push(v);
            }
            if let Some(&w) = edges[v].get(*i) {
                *i += 1;
                let w = w as usize;
                if index[w] == NONE {
                    work.push((w, 0));
                } else if component[w] == NONE {
                    low[v] = low[v].min(index[w]);
                }
                continue;
            }
            work.pop();
            if let Some(&(parent, _)) = work.last() {
                low[parent] = low[parent].min(low[v]);
            }
            if low[v] == index[v] {
                while let Some(w) = stack.pop() {
                    component[w] = count;
                    if w == v {
                        break;
                    }
                }
                count += 1;
            }
        }
    }
    component
}

#[cfg(test)]
mod tests {
    use super::components;

    #[test]
    fn components_come_after_those_they_lead_to() {
        let edges = [vec![1], vec![2], vec![0], vec![2, 4], vec![]];
        assert_eq!(components(&edges), [0, 0, 0, 2, 1]);
    }
}
