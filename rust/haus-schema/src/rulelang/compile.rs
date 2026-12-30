//! The load checks of a schema file's rules (spec/rules.md §8), and their
//! compiled form, a [`Program`].
//!
//! The definitions are checked in source order, each in the steps of §8.2,
//! each step over the whole definition before the next: the first error is
//! the file's. Then every function no definition calls (§8.1). What a
//! definition costs to load is paid before the work it stands for, and what
//! a rule takes to check is counted here, once: its [`Certificate`].
//!
//! Every pass over a tree is a loop over its run of the arena (see
//! [`super::syntax`]), and a named pattern is used by copying what is known
//! of it, so nothing here recurses.

use super::expr::{Calls, Code, Exprs, Functions, Interval, Kind, Number, Reads, Scope, Slot, Source, Value};
use super::pattern::{Expansion, Refused, accepts_only_tags};
use super::syntax::{
    Ast, B, Builtin, CharsItem, Clause, Cond, Definition, E, Expr, Name, P, Pat, Rule, Sub, Test as Written,
    pat_children,
};
use super::{R, invalid, too_large};
use crate::cost::Budget;
use crate::graph::{Graph, Kind as Node, Member, Wrap};
use crate::resolve::Schema;
use crate::types::{Builtin as Prelude, InstanceId};
use crate::{MAX_TEXT, is_long, quote, unshowable};
use haus::rules::{
    ArgKind, Automaton, Bind, Capture, CaseClause, Check, Class, CmpOp, Condition, Matcher, Nested, Operand, Program,
    TypeRule,
};
use std::collections::{HashMap, HashSet};
use std::rc::Rc;
use std::sync::Arc;

/// The most operations of a tag clause for one value, and of a case clause
/// (§7.4). A value is checked by one of them only.
const MAX_TAG_OPERATIONS: u64 = 32;
const MAX_CASE_OPERATIONS: u64 = 96;
/// The most steps for each character of a string, a tag or a number (§7.5).
const MAX_STEPS: u64 = 64;
/// The most digits of an integer capture (§5.4).
const MAX_DIGITS: u64 = 18;

// ── what loading gives ───────────────────────────────────────

/// A file's rules, compiled: its program, and each type's rule in it.
#[derive(Debug, Clone, Default)]
pub struct Compiled {
    /// Shared by the rules of the file's types.
    pub program: Arc<Program>,
    /// Each type with a rule, in source order: its name, and the index of its rule in the program.
    pub types: Vec<(Arc<str>, u32)>,
    /// Of each of these types, in the same order; the schema takes them once its files are loaded.
    pub(crate) certificates: Vec<Certificate>,
    /// The definitions of the file's named patterns, each a use (§7.3).
    pub(crate) patterns: Vec<(String, Use)>,
}

impl Compiled {
    /// The index of the rule of the type `name`, if it has one.
    pub fn rule_of(&self, name: &str) -> Option<u32> {
        self.types.iter().find(|(n, _)| **n == *name).map(|(_, r)| *r)
    }
}

/// What the rule of a type costs at most for one value, computed when it is loaded (§7).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Certificate {
    /// The definition the type is.
    pub(crate) def: u32,
    /// The operations of the clause that has the most (§7.4).
    pub operations: u64,
    /// The steps for each character of the tag, if it has a tag clause (§7.5).
    pub tag: Option<u64>,
    /// The arguments its case clauses read.
    pub arguments: Vec<Argument>,
    /// The patterns it uses, in source order.
    pub uses: Vec<Use>,
}

/// An argument that a case clause reads the characters of.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Argument {
    /// The clause's case.
    pub case: Arc<str>,
    /// Where the clause is.
    pub(crate) pos: usize,
    /// Its place in the value: the argument's index, then the index inside each nested binder.
    pub path: Box<[u32]>,
    /// The definitions of the types the nested binders take apart, outermost first.
    pub(crate) through: Box<[u32]>,
    /// The steps the clause takes for each of its characters.
    pub(crate) own: u64,
    /// The steps that every rule which reads it takes, those of the types inside included (§7.5).
    pub steps: u64,
}

/// A use of a pattern (§7.3).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Use {
    /// `N`, its nodes.
    pub nodes: u64,
    /// `P`, its positions.
    pub positions: u64,
    /// `R`, the runs of its positions' sets.
    pub runs: u64,
    pub width: u32,
}

/// The steps that case clauses take themselves for each character of an
/// argument (§7.5), by the definition of their type and the argument's place.
#[derive(Debug, Default)]
pub(crate) struct Steps(HashMap<(u32, Box<[u32]>), u64>);

impl Steps {
    /// Adds up the steps of every rule that reads each argument of `c`, from
    /// its own type's outwards, once all of them are loaded (§8.1): over
    /// [`MAX_STEPS`], `rule-too-large` at the clause.
    pub(crate) fn sum(&self, c: &mut Certificate, budget: &Budget) -> R<()> {
        for a in &mut c.arguments {
            budget.step(1 + a.through.len()).map_err(|over| over.at(a.pos, budget))?;
            let inside = |(k, &def): (usize, &u32)| self.0.get(&(def, a.path[k + 1..].into())).copied().unwrap_or(0);
            a.steps = a.own.saturating_add(a.through.iter().enumerate().map(inside).sum());
            if a.steps > MAX_STEPS {
                let whose = format!("the clause of {} and those of the types inside take", quote(&a.case));
                return too_many_steps(a.pos, &whose, a.steps, "an argument");
            }
        }
        Ok(())
    }
}

/// `whose` clause takes `steps` for each character of what it reads.
fn too_many_steps<T>(pos: usize, whose: &str, steps: u64, of: &str) -> R<T> {
    let reason = format!("{whose} {steps} steps for each character of {of}, at most {MAX_STEPS} (rules.md §7.5)");
    too_large(pos, reason)
}

/// `$[1][0]`: the place of an argument in the value of the type.
pub(crate) fn path(path: &[u32]) -> String {
    path.iter().fold("$".to_owned(), |out, i| out + &format!("[{i}]"))
}

// ── what the caller gives ────────────────────────────────────

/// A type of the file.
pub(crate) struct TypeItem<'a> {
    pub def: u32,
    pub rule: Option<&'a Rule>,
    /// Its types don't resolve: only in the batch format (Appendix A).
    pub left_out: bool,
}

/// A definition of the file.
pub(crate) enum Item<'a> {
    Type(TypeItem<'a>),
    Rule(&'a Definition),
}

// ── what is known of a definition ────────────────────────────

/// What is counted of a pattern without expanding it, saturating.
#[derive(Debug, Clone, Copy)]
struct Facts {
    /// `N`, `P` and `R` (§7.3).
    nodes: u64,
    positions: u64,
    runs: u64,
    /// It accepts the empty text.
    nullable: bool,
    /// Every literal, range and set in it holds only digits, as written.
    digits: bool,
    /// Its longest text, if it has one.
    longest: Option<u64>,
    /// The bound of length first (§9.2): the longest text, or less.
    bound: Option<u64>,
    /// It has a capture or a use of a named pattern with conditions.
    tagged: bool,
    /// The entries of the conditions and ranges of the named patterns in it (§7.2).
    entries: u64,
    /// The operations it brings along: captures, ranges, uses of named patterns with conditions.
    operations: u64,
}

impl Facts {
    /// `n` positions with `runs` runs.
    fn of(n: u64, nodes: u64, runs: u64, digits: bool) -> Facts {
        Facts {
            nodes,
            positions: n,
            runs,
            nullable: n == 0,
            digits,
            longest: Some(n),
            bound: Some(n),
            tagged: false,
            entries: 0,
            operations: 0,
        }
    }

    /// Both, their texts one after the other, or one of them (`either`).
    fn and(self, o: Facts, either: bool) -> Facts {
        let length =
            |a: Option<u64>, b: Option<u64>| a.zip(b).map(|(a, b)| if either { a.max(b) } else { a.saturating_add(b) });
        Facts {
            nodes: self.nodes.saturating_add(o.nodes),
            positions: self.positions.saturating_add(o.positions),
            runs: self.runs.saturating_add(o.runs),
            nullable: if either { self.nullable || o.nullable } else { self.nullable && o.nullable },
            digits: self.digits && o.digits,
            longest: length(self.longest, o.longest),
            bound: length(self.bound, o.bound),
            tagged: self.tagged || o.tagged,
            entries: self.entries.saturating_add(o.entries),
            operations: self.operations.saturating_add(o.operations),
        }
    }

    /// With one node more, around it.
    fn within(self) -> Facts {
        Facts { nodes: self.nodes.saturating_add(1), ..self }
    }

    fn star(self) -> Facts {
        let empty = self.longest.filter(|&n| n == 0);
        Facts { nullable: true, longest: empty, bound: empty, ..self.within() }
    }

    /// `p*0` counts like `p*1`: what it repeats is written, though it reads nothing.
    fn repeated(self, least: u64, most: Option<u64>) -> Facts {
        let copies = most.unwrap_or(least.saturating_add(1)).max(1);
        // An option for each of the last copies, or a star around the last one; and the sequence.
        let around = most.map_or(1, |m| m.saturating_sub(least)).saturating_add(1);
        let empty = self.longest.filter(|&n| n == 0);
        let times = |n: Option<u64>| match most {
            Some(0) => Some(0),
            Some(m) => n.map(|n| n.saturating_mul(m)),
            None => empty,
        };
        Facts {
            nodes: self.nodes.saturating_mul(copies).saturating_add(around),
            positions: self.positions.saturating_mul(copies),
            runs: self.runs.saturating_mul(copies),
            nullable: least == 0 || self.nullable,
            longest: times(self.longest),
            bound: times(self.bound),
            ..self
        }
    }
}

/// What stands at a slot of an expansion, and is checked after a match.
#[derive(Debug, Clone, Copy)]
enum Mark {
    /// A capture that is a text.
    Text,
    /// An integer capture, and its range.
    Integer(Interval),
    /// A use of a named pattern with conditions, by its number; the slots
    /// of its body's tags start at `first`.
    Conditions { pattern: u32, first: u32 },
}

/// A capture written in a pattern.
struct Captured<'a> {
    name: &'a Name,
    absent: bool,
    /// The ends of an integer capture's range, each with its nodes.
    range: Option<[(E, u64); 2]>,
    /// Its longest text is over [`MAX_DIGITS`].
    long: bool,
}

/// A pattern ready to be used: its expansion, what stands at each slot, and
/// the slots of the captures written in it.
#[derive(Default)]
struct Expanded {
    pattern: Expansion,
    marks: Vec<Mark>,
    captures: Vec<u32>,
}

/// A named pattern.
struct Named<'a> {
    facts: Facts,
    expanded: Expanded,
    conditions: &'a [Cond],
    /// Its automaton and width, if it has no slot: a use of it alone is the same.
    alone: Option<Rc<(Automaton, u32)>>,
}

#[derive(Clone, Copy)]
enum Defined {
    Function,
    Pattern(u32),
    /// A character set: its class, and whether it holds only digits.
    Class(u32, bool),
}

/// The names and the nested binders of a clause's binder.
#[derive(Default)]
struct Binders<'a> {
    names: Vec<Bound<'a>>,
    nested: Vec<Nested>,
    /// Of each nested binder, the definition of the type that it takes apart.
    through: Vec<u32>,
}

impl Binders<'_> {
    /// The place of the name `b` in the value, and the definitions of the
    /// types that the binders on the way take apart, outermost first.
    fn place(&self, b: &Bound) -> (Box<[u32]>, Box<[u32]>) {
        let (mut path, mut through) = (vec![b.at.index], vec![]);
        let mut of = b.at.of;
        while let Some(i) = (of as usize).checked_sub(1) {
            path.push(self.nested[i].index);
            through.push(self.through[i]);
            of = self.nested[i].of;
        }
        path.reverse();
        through.reverse();
        (path.into(), through.into())
    }
}

/// A name a binder binds.
struct Bound<'a> {
    name: &'a Name,
    /// Its argument, and what that is.
    at: Bind,
    kind: Kind,
    interval: Option<Interval>,
    /// How rules read its characters, if they do (§7.5).
    reads: Option<Source>,
}

/// A clause's condition after scope and kinds.
enum Checked<'a> {
    Is { arg: u32, pattern: P, facts: Facts, captures: Vec<Captured<'a>>, bound: Option<u64> },
    Expr { e: E, nodes: u64, nan: Vec<u32> },
}

/// A clause after scope and kinds: the names its binder binds (none for a
/// tag clause) and its conditions, each with its message and place.
struct Scoped<'a> {
    binders: Binders<'a>,
    conditions: Vec<(Checked<'a>, &'a Option<Arc<str>>, usize)>,
}

/// A clause's condition once its operations are found: what is left is its automaton.
enum Sized {
    Is {
        arg: u32,
        expanded: Expanded,
        kept: Option<Rc<(Automaton, u32)>>,
        checks: Vec<Check>,
        bound: Option<u64>,
    },
    /// Its result, and the binder names of floats written in it.
    Expr(Operand, Vec<u32>),
}

/// A clause after sizes.
struct Compiling<'a> {
    /// The case of the clause, or the type of a tag clause.
    name: &'a str,
    code: Code,
    captures: Vec<Capture>,
    conditions: Vec<Sized>,
    operations: u64,
    /// The most operations the clause may take.
    most: u64,
    /// Where the clause is.
    pos: usize,
    /// Per argument read, the steps for each of its characters.
    steps: HashMap<u32, u64>,
}

impl Compiling<'_> {
    /// `n` operations more.
    fn count(&mut self, n: u64) -> R<()> {
        self.operations = self.operations.saturating_add(n);
        match self.operations > self.most {
            true => {
                let (most, name) = (self.most, quote(self.name));
                let clause = if most == MAX_TAG_OPERATIONS { "tag clause" } else { "clause" };
                let takes = format!("takes more than {most} operations for one value (rules.md §7.4)");
                too_large(self.pos, format!("the {clause} of {name} {takes}"))
            }
            false => Ok(()),
        }
    }
}

// ── the loader ───────────────────────────────────────────────

/// Loads the rules of one file.
pub(crate) struct Loader<'a> {
    ast: &'a Ast,
    graph: &'a Graph,
    /// Decodes the examples, with no rule.
    schema: &'a Schema,
    budget: &'a Budget,
    /// The file.
    unit: usize,
    /// It is a standard module, with a budget of their own.
    standard: bool,
    steps: &'a mut Steps,
    exprs: Exprs<'a>,
    names: HashMap<&'a str, Defined>,
    functions: Functions<'a>,
    patterns: Vec<Named<'a>>,
    /// The classes of the characters, ranges and sets written so far, each once.
    classes: Vec<Class>,
    numbers: HashMap<Class, u32>,
    rules: Vec<TypeRule>,
    out: Compiled,
}

impl<'a> Loader<'a> {
    pub(crate) fn new(
        ast: &'a Ast,
        graph: &'a Graph,
        schema: &'a Schema,
        budget: &'a Budget,
        unit: usize,
        standard: bool,
        steps: &'a mut Steps,
    ) -> Loader<'a> {
        Loader {
            ast,
            graph,
            schema,
            budget,
            unit,
            standard,
            steps,
            exprs: Exprs::new(ast, budget),
            names: HashMap::new(),
            functions: HashMap::new(),
            patterns: vec![],
            classes: vec![],
            numbers: HashMap::new(),
            rules: vec![],
            out: Compiled::default(),
        }
    }

    /// Runs the load checks on the file's definitions, in source order.
    pub(crate) fn load(mut self, items: &[Item<'a>]) -> R<Compiled> {
        let mut types = HashSet::new();
        for item in items {
            match item {
                Item::Rule(Definition::Chars { name, items, pos }) => self.chars(name, items, *pos)?,
                Item::Rule(Definition::Fn { name, params, body, pos }) => {
                    self.taken(name)?;
                    let f = self.exprs.define(name, params, *body, *pos, &self.functions)?;
                    self.functions.insert(&name.text, f);
                    self.names.insert(&name.text, Defined::Function);
                }
                Item::Rule(Definition::Pattern { name, body, conds, pos }) => self.pattern(name, *body, conds, *pos)?,
                Item::Type(t) => {
                    let def = self.graph.def(t.def);
                    let twice = !types.insert(&def.name);
                    if t.left_out && (twice || t.rule.is_some()) {
                        let reason = "is defined twice, or its shape reaches a type the file doesn't define";
                        return invalid(def.pos, format!("the type {} {reason}", quote(&def.name)));
                    }
                    if let Some(rule) = t.rule {
                        self.rule(t.def, rule)?;
                    }
                }
            }
        }
        self.exprs.uncalled()?;
        Ok(Compiled { program: self.exprs.builder.finish(self.rules).into(), ..self.out })
    }

    fn taken(&self, name: &Name) -> R<()> {
        match self.names.contains_key(name.text.as_str()) {
            true => invalid(name.pos, format!("{} is defined twice", quote(&name.text))),
            false => Ok(()),
        }
    }

    /// What is paid from here on is for the definition `name`, for which `entries` are paid already.
    fn turn(&self, name: &str, entries: u64) {
        if !self.standard {
            self.budget.turn(self.unit, name.into(), entries);
        }
    }

    fn pay(&self, entries: u64, pairs: u64, pos: usize) -> R<()> {
        self.budget.pay(self.standard, entries, pairs).map_err(|over| over.at(pos, self.budget))
    }

    /// The entries paid so far.
    fn entries(&self) -> u64 {
        self.budget.paid(self.standard).entries
    }

    fn step(&self, n: usize, pos: usize) -> R<()> {
        self.budget.step(n).map_err(|over| over.at(pos, self.budget))
    }

    /// The number of a class.
    fn class(&mut self, class: Class) -> u32 {
        if let Some(&i) = self.numbers.get(&class) {
            return i;
        }
        let i = self.classes.len() as u32;
        self.classes.push(class.clone());
        self.numbers.insert(class, i);
        i
    }

    // ── character sets ──────────────────────────────────────────

    fn chars(&mut self, name: &'a Name, items: &[CharsItem], pos: usize) -> R<()> {
        self.turn(&name.text, 0);
        self.taken(name)?;
        self.step(items.len(), pos)?;
        let mut parts: Vec<Vec<(u32, u32)>> = vec![];
        let mut sets = vec![];
        let mut runs = 0u64;
        for item in items {
            let own = match item {
                CharsItem::Char(c) => {
                    let c = one_char(c, pos)? as u32;
                    vec![(c, c)]
                }
                CharsItem::Range(lo, hi) => vec![range_chars(lo, hi, pos)?],
                CharsItem::Set(n) => match (Builtin::named(&n.text), self.names.get(n.text.as_str())) {
                    (Some(b), _) => b.ranges(),
                    (None, Some(&Defined::Class(class, _))) => {
                        // Copied once it is paid.
                        sets.push(class);
                        runs = runs.saturating_add(self.classes[class as usize].runs().len() as u64);
                        vec![]
                    }
                    _ => return invalid(n.pos, format!("no character set {} is defined before", quote(&n.text))),
                },
            };
            runs = runs.saturating_add(own.len() as u64);
            parts.push(own);
        }
        self.pay(runs, 0, pos)?;
        self.step(runs as usize, pos)?;
        parts.extend(sets.iter().map(|&class| self.classes[class as usize].runs().to_vec()));
        let class = Class::new(parts.concat());
        let digits = class.runs().iter().all(|&(lo, hi)| 48 <= lo && hi <= 57);
        let class = self.class(class);
        self.names.insert(&name.text, Defined::Class(class, digits));
        Ok(())
    }

    // ── patterns ────────────────────────────────────────────────

    /// Step 2 of a pattern: its names, ranges, counts and captures (§8.2).
    /// Its facts, and its captures in source order; `taken` are the names
    /// bound before, to which its own are added.
    fn scope(&mut self, root: P, taken: &mut HashSet<&'a str>, pos: usize) -> R<(Facts, Vec<Captured<'a>>)> {
        let ast = self.ast;
        let tree = ast.pat_tree(root);
        let first = *tree.start();
        let count = (root - first + 1) as usize;
        self.step(count, pos)?;
        // From the whole to its parts: what stands in a repetition, and in an option or alternative.
        let (mut repeated, mut maybe) = (vec![false; count], vec![false; count]);
        for id in tree.clone().rev() {
            let (k, p) = ((id - first) as usize, ast.pat(id));
            let rep = matches!(p, Pat::Rep { .. } | Pat::Star(_));
            let opt = matches!(p, Pat::Opt(_) | Pat::Alt(_));
            for c in pat_children(p) {
                let j = (c - first) as usize;
                (repeated[j], maybe[j]) = (repeated[k] || rep, maybe[k] || opt);
            }
        }
        let mut facts: Vec<Facts> = Vec::with_capacity(count);
        let mut captures = vec![];
        for id in tree {
            let k = (id - first) as usize;
            let of = |p: &P| facts[(*p - first) as usize];
            let all = |ps: &[P], either: bool| {
                let parts = ps.iter().map(of).reduce(|a, b| a.and(b, either));
                parts.unwrap_or(Facts::of(0, 0, 0, true)).within()
            };
            let f = match ast.pat(id) {
                Pat::Lit(cs) => {
                    let n = cs.len() as u64;
                    Facts::of(n, 1 + n, n, cs.iter().all(char::is_ascii_digit))
                }
                Pat::Range(a, b) => {
                    let (lo, hi) = range_chars(a, b, pos)?;
                    Facts::of(1, 1, 1, 48 <= lo && hi <= 57)
                }
                Pat::Class(c) => Facts::of(1, 1, c.ranges().len() as u64, *c == Builtin::Digit),
                Pat::Ref(name) => match self.names.get(name.text.as_str()) {
                    Some(&Defined::Class(class, digits)) => {
                        Facts::of(1, 1, self.classes[class as usize].runs().len() as u64, digits)
                    }
                    Some(&Defined::Pattern(p)) => {
                        let named = self.patterns[p as usize].facts;
                        if repeated[k] && named.tagged {
                            let name = quote(&name.text);
                            let reason = format!("{name} has captures or conditions and is inside a repetition");
                            return invalid(pos, reason);
                        }
                        named
                    }
                    _ => {
                        let reason = format!("no pattern or character set {} is defined before", quote(&name.text));
                        return invalid(name.pos, reason);
                    }
                },
                Pat::Group(p) => of(p),
                Pat::Seq(ps) => all(ps, false),
                Pat::Alt(ps) => all(ps, true),
                Pat::Opt(p) => Facts { nullable: true, ..of(p).within() },
                Pat::Star(p) => of(p).star(),
                Pat::Rep { reversed: true, .. } => {
                    return invalid(pos, "a count whose upper end is below its lower end");
                }
                Pat::Rep { body, least, most, .. } => of(body).repeated(*least, *most),
                Pat::Cap { name, body, range } => {
                    if repeated[k] {
                        return invalid(name.pos, format!("the capture {} is inside a repetition", quote(&name.text)));
                    }
                    if !taken.insert(&name.text) {
                        return invalid(name.pos, format!("{} is bound twice", quote(&name.text)));
                    }
                    let inside = of(body);
                    let range = match range {
                        None => None,
                        Some(_) if !inside.digits || inside.nullable => {
                            let reason = "an integer capture accepts only digits, at least one";
                            return invalid(name.pos, format!("{}: {reason}", quote(&name.text)));
                        }
                        Some((lo, hi)) => Some([(*lo, self.constant(*lo, pos)?), (*hi, self.constant(*hi, pos)?)]),
                    };
                    let long = range.is_some() && inside.longest.is_none_or(|n| n > MAX_DIGITS);
                    let operations = inside.operations.saturating_add(1 + u64::from(range.is_some()));
                    captures.push(Captured { name, absent: maybe[k], range, long });
                    Facts { tagged: true, operations, ..inside.within() }
                }
            };
            facts.push(f);
        }
        Ok((facts[count - 1], captures))
    }

    /// An end of a capture's range, step 2: a constant integer expression
    /// (no names). Its nodes.
    fn constant(&mut self, e: E, pos: usize) -> R<u64> {
        let nodes = self.exprs.resolve(e, &Scope::new(), false, &self.functions, pos)?;
        match self.exprs.kind(e, &[], pos)? {
            Kind::Int => Ok(nodes),
            _ => invalid(pos, "a range's ends are constant integers"),
        }
    }

    /// Step 3 of a pattern: what a use of it costs, paid before anything is
    /// built, and the ranges of its captures, worked out. The first that
    /// doesn't fit 64 bits, or is empty, goes into `unfit` (step 4); the
    /// entries of the ranges written in it are given.
    fn size(
        &mut self,
        facts: &Facts,
        captures: &[Captured],
        pos: usize,
        unfit: &mut Option<(usize, String)>,
    ) -> R<(Vec<Option<Interval>>, u64)> {
        if let Some(c) = captures.iter().find(|c| c.long) {
            let reason = format!("{}: an integer capture has at most {MAX_DIGITS} digits", quote(&c.name.text));
            return too_large(c.name.pos, reason);
        }
        let Facts { nodes, positions, runs, entries, .. } = *facts;
        self.pay(nodes.saturating_add(entries), positions.saturating_mul(positions.saturating_add(runs)), pos)?;
        let before = self.entries();
        let mut ranges = vec![];
        for c in captures {
            let Some(ends) = c.range else {
                ranges.push(None);
                continue;
            };
            let mut range = [0i128; 2];
            for (end, (e, nodes)) in range.iter_mut().zip(ends) {
                self.pay(nodes, 0, pos)?;
                let mut code = Code::default();
                let pay = |n| self.budget.pay(self.standard, n, 0);
                let value = self.exprs.value(&mut code, &mut Calls::new(), e, &[], pos, pay)?;
                *unfit = unfit.take().or(code.unfit);
                if let Some(Operand::Int(n)) = self.exprs.builder.constant(code.ops, value.operand) {
                    *end = n.into();
                }
            }
            if range[0] > range[1] {
                unfit.get_or_insert_with(|| (c.name.pos, format!("the range of {} is empty", quote(&c.name.text))));
            }
            ranges.push(Some((range[0], range[1])));
        }
        Ok((ranges, self.entries() - before))
    }

    /// The expansion of a pattern (§5.5), its cost paid before; `ranges` are those of its captures.
    fn expand(&mut self, root: P, ranges: &[Option<Interval>], pos: usize) -> R<Expanded> {
        let ast = self.ast;
        let tree = ast.pat_tree(root);
        let first = *tree.start();
        // Where the expansion of each node starts.
        let mut starts: Vec<usize> = Vec::with_capacity((root - first + 1) as usize);
        let mut out = Expanded::default();
        for id in tree {
            self.step(1, pos)?;
            let start = |p: &P| starts[(*p - first) as usize];
            let x = &mut out.pattern;
            let here = x.end();
            starts.push(match ast.pat(id) {
                Pat::Lit(cs) => {
                    self.step(cs.len(), pos)?;
                    for &c in cs {
                        let class = self.class(Class::new(vec![(c as u32, c as u32)]));
                        x.class(class);
                    }
                    x.seq(cs.len(), here);
                    here
                }
                Pat::Range(a, b) => {
                    let range = range_chars(a, b, 0).expect("checked in scope");
                    x.class(self.class(Class::new(vec![range])));
                    here
                }
                Pat::Class(c) => {
                    x.class(self.class(Class::new(c.ranges())));
                    here
                }
                Pat::Ref(name) => {
                    match self.names[name.text.as_str()] {
                        Defined::Class(class, _) => x.class(class),
                        Defined::Pattern(p) => {
                            let shift = x.slots();
                            let named = &self.patterns[p as usize].expanded;
                            self.step(named.pattern.end(), pos)?;
                            x.append(&named.pattern);
                            out.marks.extend(named.marks.iter().map(|m| match *m {
                                Mark::Conditions { pattern, first } => {
                                    Mark::Conditions { pattern, first: first + shift }
                                }
                                mark => mark,
                            }));
                        }
                        Defined::Function => unreachable!("checked in scope"),
                    }
                    here
                }
                Pat::Group(p) => start(p),
                Pat::Seq(ps) => {
                    x.seq(ps.len(), start(&ps[0]));
                    start(&ps[0])
                }
                Pat::Alt(ps) => {
                    x.alt(ps.len(), start(&ps[0]));
                    start(&ps[0])
                }
                Pat::Opt(p) => {
                    x.opt(start(p));
                    start(p)
                }
                Pat::Star(p) => {
                    x.star(start(p));
                    start(p)
                }
                Pat::Rep { body, least, most, .. } => {
                    x.repeat(start(body), *least, *most, self.budget).map_err(|over| over.at(pos, self.budget))?;
                    start(body)
                }
                Pat::Cap { body, .. } => {
                    let range = ranges[out.captures.len()];
                    out.captures.push(x.tag(start(body)));
                    out.marks.push(range.map_or(Mark::Text, Mark::Integer));
                    start(body)
                }
            });
        }
        Ok(out)
    }

    /// Step 5 of a use: its automaton and width. One of two readings is `rule-invalid`.
    fn automaton(&self, x: &Expanded, tagged: bool, what: &str, pos: usize) -> R<(Automaton, u32)> {
        x.pattern.automaton(&self.classes, tagged, self.budget).or_else(|refused| match refused {
            Refused::Ambiguous(text) => {
                invalid(pos, format!("{what} is ambiguous: \"{}\" has two readings", quote(&text)))
            }
            Refused::Over(over) => Err(over.at(pos, self.budget)),
        })
    }

    /// The named pattern that `p` is and nothing more, if it has no slot.
    fn alone(&self, p: P) -> Option<Rc<(Automaton, u32)>> {
        let Pat::Ref(name) = self.ast.pat(p) else { return None };
        match self.names.get(name.text.as_str()) {
            Some(&Defined::Pattern(p)) => self.patterns[p as usize].alone.clone(),
            _ => None,
        }
    }

    /// The `len` bounds among `conditions`: per capture, the tightest `len(c)
    /// <= n`, a whole condition written in exactly this form (§9.2).
    fn length_bounds(&self, conditions: &'a [Cond]) -> HashMap<&'a str, u64> {
        let ast = self.ast;
        let bound = |c: &Cond| {
            let Written::Expr(e) = c.test else { return None };
            let Expr::Cmp(CmpOp::Le, a, n) = ast.expr(e) else { return None };
            let (Expr::Call(f, args), Expr::Num(n)) = (ast.expr(*a), ast.expr(*n)) else { return None };
            let [arg] = args[..] else { return None };
            let Expr::Var(c) = ast.expr(arg) else { return None };
            let fits = f.text == "len" && !n.neg && n.fraction.is_none();
            fits.then(|| (c.text.as_str(), n.digits.parse().unwrap_or(u64::MAX)))
        };
        let mut out = HashMap::new();
        for (name, n) in conditions.iter().filter_map(bound) {
            out.entry(name).and_modify(|least: &mut u64| *least = n.min(*least)).or_insert(n);
        }
        out
    }

    /// The bound among `bounds` of the capture that is the whole of `body`:
    /// exactly `{c: …}`, not in parentheses.
    fn length_bound(&self, body: P, bounds: &HashMap<&str, u64>) -> Option<u64> {
        let Pat::Cap { name, .. } = self.ast.pat(body) else { return None };
        bounds.get(name.text.as_str()).copied()
    }

    fn pattern(&mut self, name: &'a Name, body: P, conditions: &'a [Cond], pos: usize) -> R<()> {
        // 1. Its name.
        self.turn(&name.text, 0);
        self.taken(name)?;
        // 2. Scope and kinds.
        let (facts, captures) = self.scope(body, &mut HashSet::new(), pos)?;
        let mut scope = Scope::new();
        captures.iter().zip(0..).for_each(|(c, i)| _ = scope.insert(&c.name.text, i));
        let slots: Vec<Slot> = captures.iter().map(captured).collect();
        let mut nodes = vec![];
        for c in conditions {
            let Written::Expr(e) = c.test else {
                return invalid(c.pos, "`is` stands in a type's clause, on a bound argument, not in a named pattern");
            };
            nodes.push(self.condition(e, &scope, &slots, c.pos)?);
        }
        for c in conditions {
            text_chars(c.otherwise.as_deref(), c.pos)?;
        }
        // 3. Size.
        for c in conditions {
            text_length(c.otherwise.as_deref(), c.pos)?;
        }
        let mut unfit = None;
        let (ranges, own) = self.size(&facts, &captures, pos, &mut unfit)?;
        let before = self.entries();
        let mut code = Code::default();
        let mut calls = Calls::new();
        let values: Vec<Value> = (0..).zip(&ranges).map(|(i, range)| capture(i, *range, None)).collect();
        for (c, nodes) in conditions.iter().zip(nodes) {
            self.pay(nodes, 0, c.pos)?;
            let Written::Expr(e) = c.test else { continue };
            let pay = |n| self.budget.pay(self.standard, n, 0);
            self.exprs.value(&mut code, &mut calls, e, &values, c.pos, pay)?;
        }
        let entries = self.entries() - before + own;
        // 4. Intervals.
        if let Some((at, reason)) = unfit.or(code.unfit) {
            return invalid(at, reason);
        }
        // 5. Ambiguity.
        let mut expanded = self.expand(body, &ranges, pos)?;
        let what = format!("the pattern {}", quote(&name.text));
        let plain = expanded.pattern.slots() == 0;
        let automaton = self.automaton(&expanded, false, &what, pos)?;
        let width = automaton.1;
        let Facts { nodes, positions, runs, .. } = facts;
        self.out.patterns.push((name.text.clone(), Use { nodes, positions, runs, width }));
        let number = self.patterns.len() as u32;
        let marked = !conditions.is_empty();
        if marked {
            expanded.pattern.tag(0);
            expanded.marks.push(Mark::Conditions { pattern: number, first: 0 });
        }
        let len = self.length_bound(body, &self.length_bounds(conditions));
        let facts = Facts {
            bound: facts.bound.into_iter().chain(len).min(),
            tagged: facts.tagged || marked,
            entries: facts.entries.saturating_add(entries),
            operations: facts.operations.saturating_add(marked.into()),
            ..facts
        };
        let alone = (plain && !marked).then(|| Rc::new(automaton));
        self.patterns.push(Named { facts, expanded, conditions, alone });
        self.names.insert(&name.text, Defined::Pattern(number));
        Ok(())
    }

    /// A condition, step 2: its names, then its kind. Its nodes.
    fn condition(&mut self, e: E, scope: &Scope, slots: &[Slot], pos: usize) -> R<u64> {
        let nodes = self.exprs.resolve(e, scope, false, &self.functions, pos)?;
        match self.exprs.kind(e, slots, pos)? {
            Kind::Condition => Ok(nodes),
            kind => invalid(pos, format!("expected a condition, found {}", kind.name())),
        }
    }

    // ── types ───────────────────────────────────────────────────

    fn rule(&mut self, d: u32, rule: &'a Rule) -> R<()> {
        let def = self.graph.def(d);
        self.turn(&def.name, def.paid.get());
        // 1. Place: the definition as a whole, then its clauses in source order.
        let binders = self.place(d, rule)?;
        // 2. Scope and kinds.
        text_chars(Some(&rule.by), rule.pos)?;
        let mut scoped = vec![];
        for (clause, binders) in rule.clauses.iter().zip(binders) {
            scoped.push(self.scope_clause(clause, binders)?);
        }
        // 3. Size.
        text_length(Some(&rule.by), rule.pos)?;
        let mut unfit = None;
        let mut sized = vec![];
        for (clause, scoped) in rule.clauses.iter().zip(&scoped) {
            sized.push(self.size_clause(d, clause, scoped, &mut unfit)?);
        }
        // 4. Intervals.
        if let Some((at, reason)) = unfit {
            return invalid(at, reason);
        }
        // 5. Patterns, of every clause; 6. the steps for each character, reported after them.
        let mut out = TypeRule::default();
        let operations = sized.iter().map(|c| c.operations).max().unwrap_or(0);
        let mut certificate = Certificate { def: d, operations, tag: None, arguments: vec![], uses: vec![] };
        let mut over = None;
        for ((clause, scoped), sized) in rule.clauses.iter().zip(scoped).zip(sized) {
            let name = sized.name;
            let most = self.finish_clause(clause, scoped, sized, &mut out, &mut certificate)?;
            over = over.or((most > MAX_STEPS).then_some((clause, name, most)));
        }
        if let Some((clause, name, most)) = over {
            let (what, of) = match clause {
                Clause::Case { .. } => ("clause", "an argument"),
                Clause::Tag { .. } => ("tag clause", "the tag"),
            };
            return too_many_steps(clause.pos(), &format!("the {what} of {} takes", quote(name)), most, of);
        }
        // 7. Examples: each a value of the type's shape (§4.4); not run.
        self.step(rule.examples.len(), rule.pos)?;
        for x in &rule.examples {
            if let Err(why) = self.schema.decode_shape(InstanceId(d), &x.value) {
                let name = quote(&self.graph.def(d).name);
                return invalid(x.pos, format!("{name}: the example doesn't have the type's shape: {why}"));
            }
        }
        self.out.types.push((self.graph.def(d).name.clone(), self.rules.len() as u32));
        self.out.certificates.push(certificate);
        self.rules.push(out);
        Ok(())
    }

    /// Step 1: where the rule stands, and its clauses and binders (§2.2,
    /// §4.2). Per clause, its binder's names and nested binders.
    fn place(&self, d: u32, rule: &'a Rule) -> R<Vec<Binders<'a>>> {
        let def = self.graph.def(d);
        let name = quote(&def.name);
        let misplaced = match (def.params.is_empty(), def.stream, def.direct) {
            (false, _, _) => Some("has type parameters"),
            (true, true, _) => Some("is a Stream"),
            (true, false, false) => Some(
                "is not a variant written directly; put it on a type of its own, such as `type Email = closed < Email String >`",
            ),
            (true, false, true) => None,
        };
        if let Some(why) = misplaced {
            let reason =
                "a rule stands only on a variant written directly as the type's definition, without parameters";
            return invalid(rule.pos, format!("{name}: {reason}; {name} {why}"));
        }
        if rule.clauses.is_empty() {
            return invalid(rule.pos, format!("{name} has by \"…\" and no clause"));
        }
        for (ok, what) in [(true, "n ok"), (false, " bad")] {
            if !rule.examples.iter().any(|x| x.ok == ok) {
                return invalid(rule.pos, format!("{name}: a rule needs a{what} example"));
            }
        }
        // The cases written in the variant itself.
        self.step(self.graph.members(def.root).len() + rule.clauses.len(), rule.pos)?;
        let mut cases: HashMap<&str, &[u32]> = HashMap::new();
        for m in self.graph.members(def.root) {
            if let Member::Case { tag, args, .. } = m {
                cases.insert(tag, args);
            }
        }
        let tagged = rule.clauses.iter().any(|c| matches!(c, Clause::Tag { .. }));
        let mut seen = HashSet::new();
        let mut out = vec![];
        for c in &rule.clauses {
            let Clause::Case { binder, pos, .. } = c else {
                if !seen.insert(None) {
                    return invalid(c.pos(), format!("{name} has two tag clauses"));
                }
                out.push(Binders::default());
                continue;
            };
            let tag = self.ast.binders[*binder as usize].tag.as_str();
            if !seen.insert(Some(tag)) {
                return invalid(*pos, format!("{name} has two clauses for {}", quote(tag)));
            }
            let Some(args) = cases.get(tag) else {
                return invalid(*pos, format!("{name} has no case {} written in its variant", quote(tag)));
            };
            if tagged && !args.is_empty() {
                let reason = "has a payload, which the tag clause rejects: the clause is never reached";
                return invalid(*pos, format!("{name}: {} {reason}", quote(tag)));
            }
            out.push(self.binds(*binder, args, *pos)?);
        }
        Ok(out)
    }

    /// The names that a binder binds, in source order, and the binders nested
    /// in it: one `sub` for each argument, a name for one that a name may
    /// bind, a nested binder for a type defined directly as a closed variant
    /// with that one case (§4.2).
    fn binds(&self, root: B, args: &'a [u32], pos: usize) -> R<Binders<'a>> {
        let mut out = Binders::default();
        // Depth first: each frame a binder, its arguments, which payload they are, and its next sub.
        let mut stack: Vec<(B, &'a [u32], u32, usize)> = vec![(root, args, 0, 0)];
        while let Some((b, args, of, i)) = stack.pop() {
            let binder = &self.ast.binders[b as usize];
            if i == 0 && binder.subs.len() != args.len() {
                let (n, s) = (args.len(), if args.len() == 1 { "" } else { "s" });
                let reason = format!("{} has {n} argument{s}, the binder {}", quote(&binder.tag), binder.subs.len());
                return invalid(pos, reason);
            }
            let Some(sub) = binder.subs.get(i) else { continue };
            self.step(1, pos)?;
            stack.push((b, args, of, i + 1));
            let index = i as u32;
            match sub {
                Sub::Skip => {}
                Sub::Name(name) => {
                    let Some((kind, interval, arg, reads)) = self.bindable(args[i]) else {
                        let reason = "this argument can only be skipped (_) or taken apart";
                        return invalid(name.pos, format!("{}: {reason}", quote(&name.text)));
                    };
                    out.names.push(Bound { name, at: Bind { of, index, kind: arg }, kind, interval, reads });
                }
                Sub::Binder(inner) => {
                    let tag = &self.ast.binders[*inner as usize].tag;
                    let Some((def, args)) = self.single(args[i], tag) else {
                        let reason = "takes apart only a type defined directly as a closed variant with that one case";
                        return invalid(pos, format!("{}(…) {reason}", quote(tag)));
                    };
                    out.nested.push(Nested { of, index });
                    out.through.push(def);
                    stack.push((*inner, args, out.nested.len() as u32, 0));
                }
            }
        }
        Ok(out)
    }

    /// The definition that the argument at the node `n` names, and the
    /// arguments of its case, if it is defined directly as a closed variant
    /// with exactly one case, whose tag is `tag`.
    fn single(&self, n: u32, tag: &str) -> Option<(u32, &'a [u32])> {
        let Node::Named(d, applied) = &self.graph.node(n).kind else { return None };
        let def = self.graph.def(*d);
        let closed = matches!(self.graph.node(def.root).kind, Node::Variant { closed: true, .. });
        let shape = self.graph.shapes[def.root as usize];
        if !applied.is_empty() || !def.direct || !closed || shape.members != 1 {
            return None;
        }
        match &self.graph.members[shape.last? as usize] {
            Member::Case { tag: one, args, .. } if **one == *tag => Some((*d, args)),
            _ => None,
        }
    }

    /// What a name bound to the argument at the node `n` is (§4.2, §6.1), if one may be.
    fn bindable(&self, n: u32) -> Option<(Kind, Option<Interval>, ArgKind, Option<Source>)> {
        let int = |lo: i128, hi: i128| Some((Kind::Int, Some((lo, hi)), ArgKind::Int, None));
        let compared = |t: Number, kind, reads| Some((Kind::Compared(t), None, kind, reads));
        let prelude = match self.graph.node(n).kind {
            Node::Wrap(Wrap::Array | Wrap::Map, _) => {
                return Some((Kind::Collection, None, ArgKind::Collection, None));
            }
            Node::Builtin(b) => b,
            _ => return None,
        };
        match prelude {
            Prelude::String => Some((Kind::Text, None, ArgKind::Text, Some(Source::Text))),
            Prelude::Bytes => Some((Kind::Bytes, None, ArgKind::Bytes, None)),
            Prelude::Int8 => int(-128, 127),
            Prelude::Int16 => int(-32768, 32767),
            Prelude::Int32 => int(i32::MIN.into(), i32::MAX.into()),
            Prelude::Int64 => int(i64::MIN.into(), i64::MAX.into()),
            Prelude::UInt8 => int(0, 255),
            Prelude::UInt16 => int(0, 65535),
            Prelude::UInt32 => int(0, u32::MAX.into()),
            Prelude::Int => compared(Number::Int, ArgKind::Exact, Some(Source::Number)),
            Prelude::UInt64 => compared(Number::UInt64, ArgKind::UInt64, Some(Source::UInt64)),
            Prelude::Decimal => compared(Number::Decimal, ArgKind::Exact, Some(Source::Number)),
            Prelude::Float32 => compared(Number::Float32, ArgKind::Float, None),
            Prelude::Float64 => compared(Number::Float64, ArgKind::Float, None),
            Prelude::Bool | Prelude::Any => None,
        }
    }

    /// Step 2 of a clause: its binder's names, then its conditions in source
    /// order (an `is` brings its captures into scope).
    fn scope_clause(&mut self, clause: &'a Clause, binders: Binders<'a>) -> R<Scoped<'a>> {
        let binds = &binders.names;
        let (conds, pos) = match clause {
            Clause::Tag { pattern, otherwise, pos } => {
                // Its captures are checked after the match, and seen by no condition.
                let (facts, captures) = self.scope(*pattern, &mut HashSet::new(), *pos)?;
                text_chars(otherwise.as_deref(), *pos)?;
                let checked = Checked::Is { arg: 0, pattern: *pattern, facts, captures, bound: None };
                return Ok(Scoped { binders, conditions: vec![(checked, otherwise, *pos)] });
            }
            Clause::Case { conds, pos, .. } => (conds, *pos),
        };
        let mut slots: Vec<Slot> = vec![];
        let mut scope = Scope::new();
        let mut taken = HashSet::new();
        for b in binds {
            if !taken.insert(b.name.text.as_str()) {
                return invalid(pos, format!("{} is bound twice", quote(&b.name.text)));
            }
            scope.insert(&b.name.text, slots.len() as u32);
            slots.push(Slot { kind: b.kind, capture: false, absent: false });
        }
        let bounds = self.length_bounds(conds);
        let mut conditions = vec![];
        for c in conds {
            let checked = match &c.test {
                Written::Is(name, pattern) => {
                    let bound = scope.get(name.text.as_str()).filter(|&&i| (i as usize) < binds.len());
                    let Some(&arg) = bound.filter(|&&i| binds[i as usize].kind == Kind::Text) else {
                        return invalid(
                            c.pos,
                            format!("{}: is stands only on a bound String argument", quote(&name.text)),
                        );
                    };
                    let (facts, captures) = self.scope(*pattern, &mut taken, c.pos)?;
                    for captured_here in &captures {
                        scope.insert(&captured_here.name.text, slots.len() as u32);
                        slots.push(captured(captured_here));
                    }
                    let len = self.length_bound(*pattern, &bounds);
                    let bound = facts.bound.into_iter().chain(len).min();
                    Checked::Is { arg, pattern: *pattern, facts, captures, bound }
                }
                Written::Expr(e) => {
                    let nodes = self.condition(*e, &scope, &slots, c.pos)?;
                    let float = |i: &u32| binds.get(*i as usize).is_some_and(|b| b.at.kind == ArgKind::Float);
                    let mut nan: Vec<u32> = self.exprs.names(*e).filter(float).collect();
                    nan.sort_unstable();
                    nan.dedup();
                    Checked::Expr { e: *e, nodes, nan }
                }
            };
            text_chars(c.otherwise.as_deref(), c.pos)?;
            conditions.push((checked, &c.otherwise, c.pos));
        }
        Ok(Scoped { binders, conditions })
    }

    /// Step 3 of a clause: the lengths of its texts, and its operations,
    /// everything paid before it is done. The first integer that doesn't
    /// fit goes into `unfit`.
    fn size_clause(
        &mut self,
        d: u32,
        clause: &Clause,
        scoped: &Scoped<'a>,
        unfit: &mut Option<(usize, String)>,
    ) -> R<Compiling<'a>> {
        for (_, otherwise, pos) in &scoped.conditions {
            text_length(otherwise.as_deref(), *pos)?;
        }
        let (name, most) = match clause {
            Clause::Case { binder, .. } => (self.ast.binders[*binder as usize].tag.as_str(), MAX_CASE_OPERATIONS),
            Clause::Tag { .. } => (&*self.graph.def(d).name, MAX_TAG_OPERATIONS),
        };
        let mut c = Compiling {
            name,
            code: Code::default(),
            captures: vec![],
            conditions: vec![],
            operations: 0,
            most,
            pos: clause.pos(),
            steps: HashMap::new(),
        };
        c.count(scoped.binders.nested.len() as u64)?;
        let arg = |(i, b): (u32, &Bound)| Value {
            operand: Operand::Arg(i),
            interval: b.interval,
            reads: b.reads.map(|source| Reads { arg: i, source }),
        };
        let mut values: Vec<Value> = (0..).zip(&scoped.binders.names).map(arg).collect();
        let mut calls = Calls::new();
        let mut run = 0;
        for (checked, _, at) in &scoped.conditions {
            match checked {
                Checked::Is { arg, pattern, facts, captures, bound } => {
                    // `s is p` is a node; a tag clause has none of its own (§7.2).
                    self.pay(u64::from(!scoped.binders.names.is_empty()), 0, *at)?;
                    let (ranges, _) = self.size(facts, captures, *at, unfit)?;
                    c.count(facts.operations.saturating_add(1))?;
                    let kept = self.alone(*pattern);
                    let expanded = match kept {
                        Some(_) => Expanded::default(),
                        None => self.expand(*pattern, &ranges, *at)?,
                    };
                    for (&slot, range) in expanded.captures.iter().zip(&ranges) {
                        values.push(capture(c.captures.len() as u32, *range, Some(*arg)));
                        c.captures.push(Capture { run, slot, int: range.is_some() });
                    }
                    let checks = self.checks(&expanded.marks, run, *arg, &mut c, *at)?;
                    run += 1;
                    c.conditions.push(Sized::Is { arg: *arg, expanded, kept, checks, bound: *bound });
                }
                Checked::Expr { e, nodes, nan } => {
                    self.pay(*nodes, 0, *at)?;
                    let pay = |n| self.budget.pay(self.standard, n, 0);
                    let value = self.exprs.value(&mut c.code, &mut calls, *e, &values, *at, pay)?;
                    let needed = c.code.need(value.operand, &mut c.steps);
                    c.count(needed.saturating_add(nan.len() as u64))?;
                    c.conditions.push(Sized::Expr(value.operand, nan.clone()));
                }
            }
        }
        *unfit = unfit.take().or(c.code.unfit.take());
        Ok(c)
    }

    /// What is checked after a match, in post-order (§9.2): the slots of an
    /// expansion are in that order. The conditions of each use of a named
    /// pattern are compiled into the clause's program; their entries are
    /// the use's, paid before.
    fn checks(&self, marks: &[Mark], run: u32, arg: u32, c: &mut Compiling, pos: usize) -> R<Vec<Check>> {
        let mut out = vec![];
        self.step(marks.len(), pos)?;
        for (mark, slot) in marks.iter().zip(0..) {
            match *mark {
                Mark::Text => {}
                // Ends that don't fit 64 bits are an error of the next step.
                Mark::Integer((lo, hi)) => out.push(Check::Range { slot, lo: clamp(lo), hi: clamp(hi) }),
                Mark::Conditions { pattern, first } => {
                    let named = &self.patterns[pattern as usize];
                    self.step(named.expanded.captures.len() + named.conditions.len(), pos)?;
                    let mut values = vec![];
                    for &own in &named.expanded.captures {
                        let range = match named.expanded.marks[own as usize] {
                            Mark::Integer(range) => Some(range),
                            _ => None,
                        };
                        values.push(capture(c.captures.len() as u32, range, Some(arg)));
                        c.captures.push(Capture { run, slot: first + own, int: range.is_some() });
                    }
                    let mut calls = Calls::new();
                    let (mut conditions, mut held) = (vec![], HashSet::new());
                    for cond in named.conditions {
                        let Written::Expr(e) = cond.test else { continue };
                        let value = self.exprs.value(&mut c.code, &mut calls, e, &values, pos, |_| Ok(()))?;
                        let needed = c.code.need(value.operand, &mut c.steps);
                        c.count(needed)?;
                        if held.insert(value.operand) {
                            conditions.push(Condition::holds(value.operand, cond.otherwise.clone(), vec![]));
                        }
                    }
                    out.push(Check::Conditions { slot, conditions });
                }
            }
        }
        Ok(out)
    }

    /// Step 5 of a clause: its automata, their widths, and the clause as it
    /// is checked. The most steps it takes for each character of what it reads.
    fn finish_clause(
        &mut self,
        clause: &Clause,
        scoped: Scoped,
        c: Compiling,
        out: &mut TypeRule,
        certificate: &mut Certificate,
    ) -> R<u64> {
        // The operations found are gone through again to choose those that are needed.
        self.step(c.code.ops.len() + c.captures.len() + c.conditions.len(), c.pos)?;
        let mut steps = c.steps;
        // One with the result of a condition before it holds where that one
        // did: it is left out, so that a clause takes its operations and no
        // more, however many conditions are written.
        let (mut conditions, mut held) = (vec![], HashSet::new());
        for ((checked, otherwise, pos), sized) in scoped.conditions.iter().zip(c.conditions) {
            conditions.push(match (sized, checked) {
                (Sized::Is { arg, expanded, kept, checks, bound }, Checked::Is { facts, .. }) => {
                    let (automaton, width) = match kept {
                        Some(kept) => {
                            let targets = kept.0.follows.iter().map(|f| f.targets.len()).sum::<usize>();
                            self.step(kept.0.reads.len() + targets, *pos)?;
                            (*kept).clone()
                        }
                        None => self.automaton(&expanded, expanded.pattern.slots() > 0, "the pattern", *pos)?,
                    };
                    if matches!(clause, Clause::Tag { .. }) && !accepts_only_tags(&automaton) {
                        let name = quote(&self.graph.def(certificate.def).name);
                        let reason = "accepts texts that aren't tags ([A-Z][A-Za-z0-9_]*)";
                        return invalid(*pos, format!("the tag pattern of {name} {reason}"));
                    }
                    let Facts { nodes, positions, runs, .. } = *facts;
                    certificate.uses.push(Use { nodes, positions, runs, width });
                    *steps.entry(arg).or_default() += 2 * u64::from(width);
                    Condition::is(arg, Matcher { automaton, checks, bound }, (*otherwise).clone())
                }
                (Sized::Expr(result, nan), _) => {
                    if !held.insert(result) && nan.is_empty() {
                        continue;
                    }
                    Condition::holds(result, (*otherwise).clone(), nan)
                }
                (Sized::Is { .. }, Checked::Expr { .. }) => unreachable!("one for each condition"),
            });
        }
        let clauses = self.exprs.builder.clause(c.code.ops, c.captures, conditions, scoped.binders.nested.len() as u32);
        let most = steps.values().copied().max().unwrap_or(0);
        let Clause::Case { binder, pos, .. } = clause else {
            certificate.tag = Some(most);
            out.tag = Some(clauses);
            return Ok(most);
        };
        let tag = &self.ast.binders[*binder as usize].tag;
        // The names that a rule reads the characters of are few: at most two for each operation.
        let Binders { names, nested, .. } = &scoped.binders;
        let case: Arc<str> = if steps.is_empty() { "".into() } else { tag.as_str().into() };
        for (b, i) in names.iter().zip(0..) {
            if let Some(&own) = steps.get(&i) {
                let (path, through) = scoped.binders.place(b);
                self.steps.0.insert((certificate.def, path.clone()), own);
                certificate.arguments.push(Argument { case: case.clone(), pos: *pos, path, through, own, steps: own });
            }
        }
        let binds: Vec<Bind> = names.iter().map(|b| b.at).collect();
        out.cases.push(CaseClause::new(tag.clone(), nested.clone(), &binds, clauses));
        Ok(most)
    }
}

// ── small parts ──────────────────────────────────────────────

/// The slot of a capture.
fn captured(c: &Captured) -> Slot {
    let kind = if c.range.is_some() { Kind::Int } else { Kind::Text };
    Slot { kind, capture: true, absent: c.absent }
}

/// The value of the `i`-th capture of a clause, of the text of the argument
/// `arg`: a number has at most 18 digits, whose reading is an operation (§7.5).
fn capture(i: u32, range: Option<Interval>, arg: Option<u32>) -> Value {
    let reads = arg.filter(|_| range.is_none()).map(|arg| Reads { arg, source: Source::Capture });
    Value { operand: Operand::Capture(i), interval: range, reads }
}

fn clamp(n: i128) -> i64 {
    i64::try_from(n).unwrap_or(if n < 0 { i64::MIN } else { i64::MAX })
}

/// The characters of a text (§4.1), after escapes: none that can't be shown, and not only spaces.
fn text_chars(text: Option<&str>, pos: usize) -> R<()> {
    match text.and_then(unshowable) {
        Some(why) => invalid(pos, format!("a text (by, otherwise) {why}")),
        None => Ok(()),
    }
}

/// The length of a text (§4.1): at most [`MAX_TEXT`] code points.
fn text_length(text: Option<&str>, pos: usize) -> R<()> {
    match text.is_some_and(is_long) {
        true => too_large(pos, format!("a text (by, otherwise) has more than {MAX_TEXT} characters")),
        false => Ok(()),
    }
}

/// A range's ends: one character each, both digits, lowercase or uppercase
/// letters, or outside ASCII, and in order (§5.1).
fn range_chars(a: &str, b: &str, pos: usize) -> R<(u32, u32)> {
    let (a, b) = (one_char(a, pos)?, one_char(b, pos)?);
    let kind = |c: char| match c {
        '0'..='9' => 0,
        'a'..='z' => 1,
        'A'..='Z' => 2,
        c if !c.is_ascii() => 3,
        _ => 4,
    };
    let shown = || format!("the range \"{}\"..\"{}\"", quote(&a.to_string()), quote(&b.to_string()));
    if kind(a) != kind(b) || kind(a) == 4 {
        return invalid(pos, format!("{} mixes kinds of characters", shown()));
    }
    if a > b {
        return invalid(pos, format!("{} is empty", shown()));
    }
    Ok((a as u32, b as u32))
}

/// A string that is exactly one character.
fn one_char(s: &str, pos: usize) -> R<char> {
    let mut cs = s.chars();
    match (cs.next(), cs.next()) {
        (Some(c), None) => Ok(c),
        _ => invalid(pos, format!("{} is not one character", quote(s))),
    }
}
