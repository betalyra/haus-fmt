//! The load checks of a schema file's rules (spec/rules.md §8), and their
//! compiled form, a [`Program`].
//!
//! The definitions are checked in source order, each in the steps of §8.2,
//! each step over the whole definition before the next: the first error is
//! the file's. Then every function no definition calls (§8.1).
//!
//! Every pass over a tree is a loop over its arena run (see
//! [`super::syntax`]), so the passes before the nesting limit (step 3) take
//! no stack for deep text. Only the automaton's construction and the
//! lowering recurse, after the nesting limit holds, and calls are followed
//! without recursion where no limit holds yet (kinds).

use super::pattern::{Builder, Glu, accepts_only_tags};
use super::syntax::{
    Ast, B, BinOp, Builtin, Chain, CharsItem, Clause, Cond, Definition, E, Expr, Lit, Name, Num, P, Pat, Rule, Sub,
    Test as SynTest, pat_children,
};
use haus::ErrorCode as Code;
use haus::Value;
use haus::rules::{
    ArgKind, Bind, CapLoc, CaseClause, Check, Class, CmpOp, Condition, Literal, Matcher, Number, Op, Program,
    TagClause, Test, TypeRule,
};
use std::collections::{HashMap, HashSet};

pub const MAX_POSITIONS: u64 = 1024;
pub const MAX_POSITIONS_TRACKED: u64 = 256;
pub const MAX_COUNT: u128 = 255;
pub const MAX_CAPTURES: u64 = 32;
pub const MAX_DIGITS: u64 = 18;
pub const MAX_NODES: u64 = 4096;
pub const MAX_PATTERN_NODES: u64 = 65_536;
pub const MAX_NESTING: u64 = 128;
pub const MAX_EXAMPLES: usize = 64;
pub const MAX_FN_PARAMS: usize = 32;
pub const MAX_IS_PER_CLAUSE: usize = 256;
pub const MAX_CHARS_RUNS: usize = 4096;
/// The load cost of one schema (§7.8): 2²⁴, one budget for every file it loads.
pub const MAX_LOAD_COST: u64 = 1 << 24;
/// The load cost of std/time's patterns (§7.8): its types are built in and
/// their rules compiled apart, so a schema that imports std/time pays for
/// them once, at its first import (a test checks the number).
pub const STD_TIME_COST: u64 = 75_543;
/// The characters of a text, `by` or `otherwise`, after escapes (§4.1).
pub const MAX_TEXT: usize = 512;
/// The string limit of core §7: the interval of `len`.
const MAX_STRING: i128 = 16 * 1024 * 1024;

/// An error of a file's rules, at a place of the file.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RuleError {
    pub code: Code,
    pub pos: usize,
    pub message: String,
}

type R<T> = Result<T, RuleError>;

fn invalid<T>(pos: usize, m: impl Into<String>) -> R<T> {
    Err(RuleError { code: Code::RuleInvalid, pos, message: m.into() })
}

fn too_large<T>(pos: usize, m: impl Into<String>) -> R<T> {
    Err(RuleError { code: Code::RuleTooLarge, pos, message: m.into() })
}

// ── what the caller gives ────────────────────────────────────

/// An argument of a case, as a binder sees it (§4.2).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Arg {
    /// A type of the prelude without parameters, by its name: `String`.
    Prelude(String),
    /// A named type without arguments, by a key the caller's [`Shapes`] knows.
    Named(usize),
    /// Anything else: only `_` skips it.
    Other,
}

/// The one case of a type defined directly as a closed variant with one case.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SingleCase {
    pub tag: String,
    pub args: Vec<Arg>,
}

/// What the rules need of the file's types, as the caller resolved them.
pub trait Shapes {
    /// The one case of the named type `key` (see [`Arg::Named`]), if it is
    /// defined directly as a closed variant with exactly one case.
    fn single(&self, key: usize) -> Option<SingleCase>;
    /// Whether `value` is a value of the shape of the type `key` (§4.4,
    /// rules not applied); else why not.
    fn fits(&self, key: usize, value: &Value) -> Result<(), String>;
}

/// A type of the file.
#[derive(Debug, Clone)]
pub struct TypeItem<'a> {
    pub name: &'a str,
    pub pos: usize,
    /// Why a rule can't stand on it (§2.2), if it can't.
    pub misplaced: Option<String>,
    /// The cases written in its variant itself, with their arguments.
    pub cases: Vec<(String, Vec<Arg>)>,
    pub rule: Option<&'a Rule>,
    /// Its key for [`Shapes::fits`].
    pub key: usize,
    /// A type or parameter its shape reaches that the file doesn't define: only in the
    /// batch format, which resolves nothing (Appendix A).
    pub undefined: Option<String>,
}

/// A definition of the file, in source order.
#[derive(Debug, Clone)]
pub enum Item<'a> {
    Type(TypeItem<'a>),
    Def(&'a Definition),
}

impl Item<'_> {
    pub fn pos(&self) -> usize {
        match self {
            Item::Type(t) => t.pos,
            Item::Def(d) => d.pos(),
        }
    }
}

/// A file's rules, compiled: its program, and each type's rule in it.
#[derive(Debug, Clone, Default)]
pub struct Compiled {
    pub program: Program,
    /// Each type of the file, in source order, and the index of its rule
    /// in the program (None for a type without a rule).
    pub types: Vec<(String, Option<u32>)>,
    /// The schema's load cost after this file's uses (§7.8), saturating.
    pub cost: u64,
}

impl Compiled {
    /// The index of the rule of the type `name`, if it has one; None if the file has no such type.
    pub fn rule_of(&self, name: &str) -> Option<Option<u32>> {
        self.types.iter().find(|(n, _)| n == name).map(|(_, r)| *r)
    }
}

/// Runs the load checks on a file's definitions, in source order, with a
/// load budget of its own.
pub fn compile(ast: &Ast, items: &[Item], shapes: &dyn Shapes) -> R<Compiled> {
    compile_in(ast, items, shapes, 0)
}

/// Runs the load checks on a file's definitions, in source order; `spent`
/// is the schema's load cost before them (§7.8: one budget for every file a
/// compile loads), and [`Compiled::cost`] the cost after them.
pub fn compile_in(ast: &Ast, items: &[Item], shapes: &dyn Shapes, spent: u64) -> R<Compiled> {
    let mut c = Compiler {
        ast,
        shapes,
        names: HashMap::new(),
        type_names: HashSet::new(),
        fns: vec![],
        pats: vec![],
        classes: vec![],
        kinds: HashMap::new(),
        program: Program::default(),
        types: vec![],
        cost: spent,
    };
    for item in items {
        match item {
            Item::Def(Definition::Chars { name, items, pos }) => c.chars(name, items, *pos)?,
            Item::Def(Definition::Fn { name, params, body, pos }) => c.function(name, params, *body, *pos)?,
            Item::Def(Definition::Pattern { name, body, conds, pos }) => c.pattern(name, *body, conds, *pos)?,
            Item::Type(t) => c.type_item(t)?,
        }
    }
    match c.fns.iter().find(|f| !f.used) {
        Some(f) => invalid(f.pos, format!("no definition calls the function {}", f.name)),
        None => Ok(Compiled { program: c.program, types: c.types, cost: c.cost }),
    }
}

// ── kinds and intervals ──────────────────────────────────────

/// The type of a compared-only number (§6.6).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
enum NumType {
    Int,
    UInt64,
    Decimal,
    Float32,
    Float64,
}

impl NumType {
    /// The largest literal it holds exactly (§6.6), for the floats.
    fn exact(self) -> Option<i128> {
        match self {
            NumType::Float64 => Some(1 << 53),
            NumType::Float32 => Some(1 << 24),
            _ => None,
        }
    }

    fn float(self) -> bool {
        matches!(self, NumType::Float32 | NumType::Float64)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default)]
enum Kind {
    #[default]
    Int,
    Text,
    Bytes,
    Bool,
    Num(NumType),
}

type Iv = (i128, i128);

const I64: Iv = (i64::MIN as i128, i64::MAX as i128);

fn fits64((lo, hi): Iv) -> bool {
    lo >= I64.0 && hi <= I64.1
}

/// A binder name in scope.
#[derive(Debug, Clone)]
struct BindVar {
    name: String,
    kind: Kind,
    iv: Option<Iv>,
    path: Vec<u32>,
    arg: ArgKind,
}

/// A capture in scope.
#[derive(Debug, Clone)]
struct CapVar {
    name: String,
    int: bool,
    absent: bool,
    iv: Iv,
    /// Its node, which the automaton gives a slot.
    node: P,
}

/// What an expression may name.
#[derive(Clone, Copy)]
struct Scope<'s> {
    binds: &'s [BindVar],
    caps: &'s [CapVar],
    params: &'s [Name],
}

const NO_SCOPE: Scope<'static> = Scope { binds: &[], caps: &[], params: &[] };

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Ref {
    Param(usize),
    Bind(usize),
    Cap(usize),
}

impl Scope<'_> {
    fn find(&self, n: &str) -> Option<Ref> {
        (self.params.iter().position(|p| p.text == n).map(Ref::Param))
            .or_else(|| self.binds.iter().position(|b| b.name == n).map(Ref::Bind))
            .or_else(|| self.caps.iter().position(|c| c.name == n).map(Ref::Cap))
    }

    fn cap(&self, n: &str) -> Option<usize> {
        match self.find(n) {
            Some(Ref::Cap(i)) => Some(i),
            _ => None,
        }
    }
}

// ── sizes after inlining, computed without inlining ──────────

/// Nodes after inlining, as a function of the arguments' nodes: `c + Σ k[i] × size(argument i)`.
#[derive(Debug, Clone, Default)]
struct Affine {
    c: u64,
    k: Vec<u64>,
}

impl Affine {
    fn constant(c: u64, n: usize) -> Affine {
        Affine { c, k: vec![0; n] }
    }

    fn plus(mut self, o: &Affine) -> Affine {
        self.c = self.c.saturating_add(o.c);
        self.k.iter_mut().zip(&o.k).for_each(|(a, b)| *a = a.saturating_add(*b));
        self
    }

    fn times(&self, f: u64) -> Affine {
        Affine { c: self.c.saturating_mul(f), k: self.k.iter().map(|k| k.saturating_mul(f)).collect() }
    }
}

/// Nesting after inlining, as a function of the arguments' depths:
/// `max(c, d[i] + depth of argument i)` over the parameters the body uses
/// (`d[i]`: the deepest level a parameter stands at; None when unused).
#[derive(Debug, Clone)]
struct Depth {
    c: u64,
    d: Vec<Option<u64>>,
}

impl Depth {
    fn constant(c: u64, n: usize) -> Depth {
        Depth { c, d: vec![None; n] }
    }

    fn max(self, o: &Depth) -> Depth {
        let d = self.d.iter().zip(&o.d).map(|(a, b)| (*a).max(*b)).collect();
        Depth { c: self.c.max(o.c), d }
    }

    fn below(self, s: u64) -> Depth {
        Depth { c: self.c.saturating_add(s), d: self.d.iter().map(|d| d.map(|d| d.saturating_add(s))).collect() }
    }

    /// With every argument a leaf.
    fn alone(&self) -> u64 {
        self.d.iter().flatten().fold(self.c, |m, &d| m.max(d))
    }
}

/// What is known about a pattern without expanding it.
#[derive(Debug, Clone, Copy)]
struct Stats {
    positions: u64,
    nodes: u64,
    captures: u64,
    /// It has a capture or a use of a named pattern with conditions.
    tracked: bool,
    digits: bool,
    min: u64,
    /// Its longest text, if it has one.
    max: Option<u64>,
    /// The bound of length first (§9.2): the longest text, tightened by `len` bounds.
    bound: Option<u64>,
    /// The nodes of the conditions of the named patterns it uses.
    cond_nodes: u64,
    /// `R` of the load cost (§7.8): the sum over its positions of the
    /// ranges (maximal runs) of each position's set.
    ranges: u64,
}

impl Stats {
    /// Its load cost as a use (§7.8): `N + P × (P + R)`, saturating.
    fn cost(&self) -> u64 {
        self.nodes.saturating_add(self.positions.saturating_mul(self.positions.saturating_add(self.ranges)))
    }
}

/// `n` positions with `ranges` ranges among them.
fn leaf(n: u64, nodes: u64, digits: bool, ranges: u64) -> Stats {
    Stats {
        ranges,
        positions: n,
        nodes,
        captures: 0,
        tracked: false,
        digits,
        min: n,
        max: Some(n),
        bound: Some(n),
        cond_nodes: 0,
    }
}

/// `ranges` as maximal runs of consecutive code points, sorted: the same
/// set, which counts these runs as its ranges (§7.8).
fn merged(mut ranges: Vec<(u32, u32)>) -> Vec<(u32, u32)> {
    ranges.sort_unstable();
    let mut out: Vec<(u32, u32)> = Vec::with_capacity(ranges.len());
    for (lo, hi) in ranges {
        match out.last_mut() {
            Some(last) if lo <= last.1.saturating_add(1) => last.1 = last.1.max(hi),
            _ => out.push((lo, hi)),
        }
    }
    out
}

/// The characters of a text (§4.1), step 2: after escapes, no control
/// character (C0, DEL, C1), no bidirectional control, neither U+2028 nor
/// U+2029.
fn text_chars(text: Option<&str>, pos: usize) -> R<()> {
    let bad = |c: char| {
        c.is_control() || matches!(c, '\u{202A}'..='\u{202E}' | '\u{2066}'..='\u{2069}' | '\u{2028}' | '\u{2029}')
    };
    match text.and_then(|t| t.chars().find(|c| bad(*c))) {
        Some(c) => invalid(
            pos,
            format!(
                "a text (by, otherwise) holds U+{:04X}: no control or bidirectional control character, nor U+2028 or \
                 U+2029",
                c as u32
            ),
        ),
        None => Ok(()),
    }
}

/// The length of a text (§4.1), step 3: at most [`MAX_TEXT`] code points.
fn text_len(text: Option<&str>, pos: usize) -> R<()> {
    match text.map_or(0, |t| t.chars().count()) > MAX_TEXT {
        true => too_large(pos, format!("a text (by, otherwise) has more than {MAX_TEXT} characters")),
        false => Ok(()),
    }
}

fn sum_opt(a: Option<u64>, b: Option<u64>) -> Option<u64> {
    Some(a?.saturating_add(b?))
}

// ── the compiler ─────────────────────────────────────────────

#[derive(Clone, Copy)]
enum Def {
    Fn(usize),
    Pat(usize),
    Class(usize),
}

struct FnInfo<'a> {
    name: &'a str,
    params: &'a [Name],
    body: E,
    size: Affine,
    nest: Depth,
    callees: Vec<usize>,
    used: bool,
    pos: usize,
}

struct PatInfo {
    body: P,
    conds: Vec<(E, Option<String>)>,
    caps: Vec<CapVar>,
    stats: Stats,
    own_nodes: u64,
    bound: Option<u64>,
    /// The nesting of its body, for the levels below a reference to it.
    nest: u64,
    /// Its conditions' index in the program, if it has conditions.
    program: Option<u32>,
    /// The automaton built for its ambiguity check, kept when it tags
    /// nothing (no capture, no condition anywhere in it): `s is p` and
    /// `where tag is p` then use it as it is, instead of building it again.
    alone: Option<haus::rules::Automaton>,
}

struct Compiler<'a> {
    ast: &'a Ast,
    shapes: &'a dyn Shapes,
    names: HashMap<String, Def>,
    type_names: HashSet<String>,
    fns: Vec<FnInfo<'a>>,
    pats: Vec<PatInfo>,
    classes: Vec<Vec<(u32, u32)>>,
    /// A called function's parameter kinds, fixed at its first call (§6.4),
    /// and its body's kind with them.
    kinds: HashMap<usize, (Vec<Kind>, Kind)>,
    program: Program,
    types: Vec<(String, Option<u32>)>,
    /// The schema's load cost so far (§7.8), saturating: its earlier files' too.
    cost: u64,
}

/// A clause's `is` after scope and kinds: its argument, pattern and position.
struct IsInfo {
    bind: u32,
    /// The captures it brings into scope: `caps[caps.0..caps.1]`.
    caps: (usize, usize),
}

/// A clause between the steps of its type: a case clause's names in
/// scope, a tag clause's captures.
enum Step {
    Case(Scoped),
    Tag(Vec<CapVar>),
}

/// A case clause after its first steps.
struct Scoped {
    binds: Vec<BindVar>,
    caps: Vec<CapVar>,
    tests: Vec<Option<IsInfo>>,
}

/// State while expanding one pattern into an automaton.
struct Expansion {
    run: u32,
    slots: usize,
    checks: Vec<Check>,
    /// The slot of each capture node of the pattern written there (not inside named patterns).
    slot_of: HashMap<P, usize>,
}

impl<'a> Compiler<'a> {
    fn taken(&self, name: &Name) -> R<()> {
        match self.names.contains_key(&name.text) {
            true => invalid(name.pos, format!("{} is defined twice", name.text)),
            false => Ok(()),
        }
    }

    fn define(&mut self, name: &Name, def: Def) {
        self.names.insert(name.text.clone(), def);
    }

    /// Adds the cost of a use, `stats` (§7.8), to the schema's load cost: the
    /// use that brings it above [`MAX_LOAD_COST`] is `rule-too-large`.
    fn add_cost(&mut self, stats: &Stats, pos: usize) -> R<()> {
        self.cost = self.cost.saturating_add(stats.cost());
        match self.cost > MAX_LOAD_COST {
            true => too_large(
                pos,
                format!(
                    "the patterns of this schema cost more than {MAX_LOAD_COST} to load (§7.8: each use costs its \
                     nodes + positions × (positions + ranges)); this one costs {}",
                    stats.cost()
                ),
            ),
            false => Ok(()),
        }
    }

    // ── chars ───────────────────────────────────────────────────

    fn chars(&mut self, name: &Name, items: &[CharsItem], pos: usize) -> R<()> {
        self.taken(name)?;
        let mut ranges = vec![];
        let mut runs: usize = 0;
        for item in items {
            match item {
                CharsItem::Char(c) => {
                    let c = one_char(c, pos)? as u32;
                    runs = runs.saturating_add(1);
                    if runs > MAX_CHARS_RUNS {
                        return too_large(
                            pos,
                            format!("chars {} expands to more than {MAX_CHARS_RUNS} runs", name.text),
                        );
                    }
                    ranges.push((c, c));
                }
                CharsItem::Range(lo, hi) => {
                    let (lo, hi) = range_chars(lo, hi, pos)?;
                    runs = runs.saturating_add(1);
                    if runs > MAX_CHARS_RUNS {
                        return too_large(
                            pos,
                            format!("chars {} expands to more than {MAX_CHARS_RUNS} runs", name.text),
                        );
                    }
                    ranges.push((lo as u32, hi as u32));
                }
                CharsItem::Set(n) => match (Builtin::named(&n.text), self.names.get(&n.text)) {
                    (Some(b), _) => {
                        let rs = b.ranges();
                        runs = runs.saturating_add(rs.len());
                        if runs > MAX_CHARS_RUNS {
                            return too_large(
                                pos,
                                format!("chars {} expands to more than {MAX_CHARS_RUNS} runs", name.text),
                            );
                        }
                        ranges.extend(rs);
                    }
                    (None, Some(Def::Class(j))) => {
                        let rs = &self.classes[*j];
                        runs = runs.saturating_add(rs.len());
                        if runs > MAX_CHARS_RUNS {
                            return too_large(
                                pos,
                                format!("chars {} expands to more than {MAX_CHARS_RUNS} runs", name.text),
                            );
                        }
                        ranges.extend(rs.iter().copied());
                    }
                    _ => return invalid(n.pos, format!("no character set {} is defined before", n.text)),
                },
            }
        }
        self.define(name, Def::Class(self.classes.len()));
        self.classes.push(merged(ranges));
        Ok(())
    }

    // ── functions ───────────────────────────────────────────────

    fn function(&mut self, name: &'a Name, params: &'a [Name], body: E, pos: usize) -> R<()> {
        self.taken(name)?;
        if let Some((_, p)) = params.iter().enumerate().find(|(i, p)| params[..*i].iter().any(|q| q.text == p.text)) {
            return invalid(p.pos, format!("the parameter {} is named twice", p.text));
        }
        let scope = Scope { params, ..NO_SCOPE };
        let callees = self.names_in(body, scope, pos)?;
        if params.len() > MAX_FN_PARAMS {
            return too_large(pos, format!("fn {} has more than {MAX_FN_PARAMS} parameters", name.text));
        }
        let size = self.affine(body, params);
        let nest = self.depth_form(body, params);
        self.define(name, Def::Fn(self.fns.len()));
        self.fns.push(FnInfo { name: &name.text, params, body, size, nest, callees, used: false, pos });
        Ok(())
    }

    fn mark_used(&mut self, roots: &[usize]) {
        let mut todo = roots.to_vec();
        while let Some(f) = todo.pop() {
            if !std::mem::replace(&mut self.fns[f].used, true) {
                todo.extend(self.fns[f].callees.iter().copied());
            }
        }
    }

    // ── named patterns ──────────────────────────────────────────

    fn pattern(&mut self, name: &Name, body: P, conds: &[Cond], pos: usize) -> R<()> {
        // 1. Its name defined twice.
        self.taken(name)?;
        // 2. Scope and kinds.
        let mut caps = vec![];
        let stats = self.pat_stats(body);
        self.scope_pattern(body, &[], &mut caps, pos)?;
        let mut exprs = vec![];
        for c in conds {
            let SynTest::Expr(e) = c.test else {
                return invalid(c.pos, "`is` stands in a type's clause, on a bound argument, not in a named pattern");
            };
            let scope = Scope { caps: &caps, ..NO_SCOPE };
            self.condition(e, scope, c.pos)?;
            text_chars(c.otherwise.as_deref(), c.pos)?;
            exprs.push((e, c.otherwise.clone()));
        }
        // 3. Size, as if used alone: its own marker counts when it has conditions.
        let own = stats[stats.len() - 1];
        let body_nest = self.pat_depth(body);
        let cond_nest = exprs.iter().map(|(e, _)| self.expr_depth(*e)).max().unwrap_or(0);
        nesting(body_nest.max(cond_nest), pos)?;
        let alone = Stats { captures: own.captures.saturating_add(u64::from(!exprs.is_empty())), ..own };
        self.check_limits(body, &stats, &alone, !exprs.is_empty(), pos)?;
        // Its definition is a use (§7.8): built for the ambiguity check below.
        self.add_cost(&own, pos)?;
        for c in conds {
            text_len(c.otherwise.as_deref(), c.pos)?;
        }
        let own_nodes = exprs.iter().fold(0u64, |n, (e, _)| n.saturating_add(self.affine(*e, &[]).c));
        if own_nodes.saturating_add(own.cond_nodes) > MAX_NODES {
            return too_large(pos, format!("the conditions of {} have more than {MAX_NODES} nodes", name.text));
        }
        // 4. Intervals: capture ranges, then conditions.
        let caps = self.cap_ranges(caps, pos)?;
        for c in conds {
            if let SynTest::Expr(e) = c.test {
                self.interval(e, Scope { caps: &caps, ..NO_SCOPE }, &[], c.pos)?;
            }
        }
        // 5. Ambiguity.
        let len = len_limit(self.ast, body, conds.iter().filter_map(|c| test_expr(&c.test)));
        let bound = min_opt(own.bound, len);
        let mut x = Expansion { run: 0, slots: 0, checks: vec![], slot_of: HashMap::new() };
        let top = {
            let mut b = Builder::new();
            let g = self.expand(body, &mut b, &mut x, &caps);
            b.finish(g, x.slots)
        };
        let automaton = match top {
            Ok(automaton) => automaton,
            Err(w) => {
                return invalid(pos, format!("the pattern {} is ambiguous: {} has two readings", name.text, show(&w)));
            }
        };
        let alone = (x.slots == 0 && exprs.is_empty()).then_some(automaton);
        // Its conditions, lowered once; each use locates its captures.
        let program = match exprs.is_empty() {
            true => None,
            false => {
                let scope = Scope { caps: &caps, ..NO_SCOPE };
                let conditions =
                    exprs.iter().map(|(e, msg)| self.lower_condition(*e, scope, msg.clone())).collect::<Vec<_>>();
                self.program.patterns.push(conditions);
                Some((self.program.patterns.len() - 1) as u32)
            }
        };
        self.define(name, Def::Pat(self.pats.len()));
        self.pats.push(PatInfo {
            body,
            conds: exprs,
            caps,
            stats: own,
            own_nodes,
            bound,
            nest: body_nest,
            program,
            alone,
        });
        Ok(())
    }

    /// The automaton of the pattern `p`, if it is a named pattern used alone
    /// whose automaton was kept where it is defined ([`PatInfo::alone`]).
    fn kept(&self, p: P) -> Option<haus::rules::Automaton> {
        let Pat::Ref(name) = self.ast.pat(p) else { return None };
        match self.names.get(&name.text) {
            Some(Def::Pat(i)) => self.pats[*i].alone.clone(),
            _ => None,
        }
    }

    // ── types ───────────────────────────────────────────────────

    fn type_item(&mut self, t: &TypeItem) -> R<()> {
        if !self.type_names.insert(t.name.to_owned()) {
            return invalid(t.pos, format!("the type {} is defined twice", t.name));
        }
        let Some(rule) = t.rule else {
            self.types.push((t.name.to_owned(), None));
            return Ok(());
        };
        // 1. Place: the definition as a whole, then its clauses in source order.
        if let Some(why) = &t.misplaced {
            return invalid(
                rule.pos,
                format!(
                    "{}: a rule stands only on a variant written directly as the type's definition, without \
                     parameters; {} {why}",
                    t.name, t.name
                ),
            );
        }
        // A type the file doesn't define: only in the batch format (Appendix A).
        if let Some(n) = &t.undefined {
            return invalid(t.pos, format!("{}: its shape reaches {n}, which the file doesn't define", t.name));
        }
        if rule.clauses.is_empty() {
            return invalid(rule.pos, format!("{} has by \"…\" and no clause", t.name));
        }
        for ok in [true, false] {
            if !rule.examples.iter().any(|x| x.ok == ok) {
                return invalid(
                    rule.pos,
                    format!("{}: a rule needs a{} example", t.name, if ok { "n ok" } else { " bad" }),
                );
            }
        }
        let mut seen: Vec<Option<&str>> = vec![];
        let mut cases: Vec<&[Arg]> = vec![];
        for c in &rule.clauses {
            let key = match c {
                Clause::Tag { .. } => None,
                Clause::Case { binder, .. } => Some(self.ast.binders[*binder as usize].tag.as_str()),
            };
            if seen.contains(&key) {
                let what = key.map_or("two tag clauses".to_owned(), |k| format!("two clauses for {k}"));
                return invalid(c.pos(), format!("{} has {what}", t.name));
            }
            seen.push(key);
            if let Clause::Case { binder, pos, .. } = c {
                let tag = &self.ast.binders[*binder as usize].tag;
                let own = rule.own_cases.iter().any(|o| o == tag);
                let Some((_, args)) = t.cases.iter().find(|(c, _)| c == tag).filter(|_| own) else {
                    return invalid(*pos, format!("{} has no case {tag} written in its variant", t.name));
                };
                self.fit_binder(*binder, args, *pos)?;
                cases.push(args);
            }
        }
        // 2. Scope and kinds, in source order: the `by`'s characters first.
        text_chars(Some(&rule.by), rule.pos)?;
        let mut states = vec![];
        let mut arg_cases = cases.iter();
        for c in &rule.clauses {
            states.push(match c {
                Clause::Case { binder, conds, pos } => {
                    let args = arg_cases.next().expect("one per case clause");
                    Step::Case(self.scope_clause(*binder, args, conds, *pos)?)
                }
                Clause::Tag { pattern, pos, otherwise } => {
                    // Its captures are checked after the match, and seen by no condition.
                    let mut caps = vec![];
                    self.scope_pattern(*pattern, &[], &mut caps, *pos)?;
                    text_chars(otherwise.as_deref(), *pos)?;
                    Step::Tag(caps)
                }
            });
        }
        // 3. Size: the `by`'s length first.
        text_len(Some(&rule.by), rule.pos)?;
        for (c, state) in rule.clauses.iter().zip(&states) {
            match (c, state) {
                (Clause::Case { binder, conds, pos }, Step::Case(s)) => {
                    nesting(self.binder_depth(*binder), *pos)?;
                    self.size_clause(conds, s, *pos)?;
                }
                (Clause::Tag { pattern, pos, otherwise }, _) => {
                    nesting(self.pat_depth(*pattern), *pos)?;
                    let stats = self.pat_stats(*pattern);
                    let top = stats[stats.len() - 1];
                    self.check_limits(*pattern, &stats, &top, false, *pos)?;
                    self.add_cost(&top, *pos)?;
                    text_len(otherwise.as_deref(), *pos)?;
                    if top.cond_nodes > MAX_NODES {
                        let message = format!("the tag clause's conditions have more than {MAX_NODES} nodes");
                        return too_large(*pos, message);
                    }
                }
                _ => unreachable!("a state per clause"),
            }
        }
        let count = |ok: bool| rule.examples.iter().filter(|x| x.ok == ok).count();
        if count(true).max(count(false)) > MAX_EXAMPLES {
            return too_large(rule.pos, format!("{}: more than {MAX_EXAMPLES} examples of one kind", t.name));
        }
        // 4. Intervals: capture ranges, then conditions, in source order.
        let mut ranged = vec![];
        for (c, state) in rule.clauses.iter().zip(states) {
            ranged.push(match (c, state) {
                (Clause::Case { conds, .. }, Step::Case(s)) => Step::Case(self.intervals_clause(conds, s)?),
                (Clause::Tag { pos, .. }, Step::Tag(caps)) => Step::Tag(self.cap_ranges(caps, *pos)?),
                _ => unreachable!("a state per clause"),
            });
        }
        // 5. Patterns: ambiguity, a tag clause's pattern accepting only tags.
        let mut out = TypeRule::default();
        for (c, state) in rule.clauses.iter().zip(ranged) {
            match (c, state) {
                (Clause::Case { binder, conds, .. }, Step::Case(s)) => {
                    let tag = self.ast.binders[*binder as usize].tag.clone();
                    out.clauses.push(self.compile_clause(tag, conds, s)?);
                }
                (Clause::Tag { pattern, otherwise, pos }, Step::Tag(caps)) => {
                    let (automaton, checks) = match self.kept(*pattern) {
                        Some(kept) => (kept, vec![]),
                        None => self.automaton(*pattern, 0, &caps, *pos)?,
                    };
                    if !accepts_only_tags(&automaton) {
                        let message = format!(
                            "the tag pattern of {} accepts texts that aren't tags ([A-Z][A-Za-z0-9_]*)",
                            t.name
                        );
                        return invalid(*pos, message);
                    }
                    let matcher = Matcher { automaton, checks, bound: None };
                    out.tag = Some(TagClause { matcher, otherwise: otherwise.clone() });
                }
                _ => unreachable!("a state per clause"),
            }
        }
        // 6. Examples: each a value of the type's shape (§4.4); not run.
        for x in &rule.examples {
            if let Err(why) = self.shapes.fits(t.key, &x.value) {
                return invalid(x.pos, format!("{}: the example doesn't have the type's shape: {why}", t.name));
            }
        }
        self.program.types.push(out);
        self.types.push((t.name.to_owned(), Some((self.program.types.len() - 1) as u32)));
        Ok(())
    }

    /// A binder fits its case (§4.2): one sub per argument, names on
    /// arguments a name may bind, nested binders on closed variants of one
    /// case with that tag. Nested binders are followed without recursion.
    fn fit_binder(&self, root: B, args: &[Arg], pos: usize) -> R<()> {
        let mut todo: Vec<(B, Vec<Arg>)> = vec![(root, args.to_vec())];
        while let Some((b, args)) = todo.pop() {
            let binder = &self.ast.binders[b as usize];
            if binder.subs.len() != args.len() {
                let n = args.len();
                return invalid(
                    pos,
                    format!(
                        "{} has {n} argument{}, the binder {}",
                        binder.tag,
                        if n == 1 { "" } else { "s" },
                        binder.subs.len()
                    ),
                );
            }
            for (sub, arg) in binder.subs.iter().zip(&args) {
                match sub {
                    Sub::Skip => {}
                    Sub::Name(n) => {
                        if bind_kind(arg).is_none() {
                            return invalid(
                                n.pos,
                                format!("{}: this argument can only be skipped (_) or taken apart", n.text),
                            );
                        }
                    }
                    Sub::Binder(inner) => {
                        let tag = &self.ast.binders[*inner as usize].tag;
                        let single = match arg {
                            Arg::Named(key) => self.shapes.single(*key),
                            _ => None,
                        };
                        match single {
                            Some(s) if &s.tag == tag => todo.push((*inner, s.args)),
                            _ => {
                                return invalid(
                                    pos,
                                    format!(
                                        "{tag}(…) takes apart only a type defined directly as a closed variant with \
                                         that one case"
                                    ),
                                );
                            }
                        }
                    }
                }
            }
        }
        Ok(())
    }

    /// The names a binder binds, each with its path and kind, in source order.
    fn binds(&self, root: B, args: &[Arg], pos: usize) -> R<Vec<BindVar>> {
        let mut out: Vec<BindVar> = vec![];
        // Depth first, in source order: each frame a binder, its args, its path and the next sub.
        let mut stack: Vec<(B, Vec<Arg>, Vec<u32>, usize)> = vec![(root, args.to_vec(), vec![], 0)];
        while let Some((b, args, path, i)) = stack.pop() {
            let subs = &self.ast.binders[b as usize].subs;
            let Some(sub) = subs.get(i) else { continue };
            let arg = args[i].clone();
            let mut here = path.clone();
            here.push(i as u32);
            stack.push((b, args, path, i + 1));
            match sub {
                Sub::Skip => {}
                Sub::Name(n) => {
                    if out.iter().any(|o| o.name == n.text) {
                        return invalid(pos, format!("{} is bound twice", n.text));
                    }
                    let (kind, iv, arg_kind) = bind_kind(&arg).expect("the binder fits");
                    out.push(BindVar { name: n.text.clone(), kind, iv, path: here, arg: arg_kind });
                }
                Sub::Binder(inner) => {
                    let Arg::Named(key) = arg else { unreachable!("the binder fits") };
                    let single = self.shapes.single(key).expect("the binder fits");
                    stack.push((*inner, single.args, here, 0));
                }
            }
        }
        Ok(out)
    }

    /// Step 2 of a case clause: its binder's names, then its conditions in
    /// source order (an `is` brings its captures into scope).
    fn scope_clause(&mut self, binder: B, args: &[Arg], conds: &[Cond], pos: usize) -> R<Scoped> {
        let binds = self.binds(binder, args, pos)?;
        let mut caps: Vec<CapVar> = vec![];
        let mut tests = vec![];
        for c in conds {
            match &c.test {
                SynTest::Is(name, pattern) => {
                    let Some(i) = binds.iter().position(|b| b.name == name.text && b.kind == Kind::Text) else {
                        return invalid(c.pos, format!("{}: is stands only on a bound String argument", name.text));
                    };
                    let taken: Vec<&str> =
                        binds.iter().map(|b| b.name.as_str()).chain(caps.iter().map(|c| c.name.as_str())).collect();
                    let first = caps.len();
                    let mut own = vec![];
                    self.scope_pattern(*pattern, &taken, &mut own, c.pos)?;
                    caps.extend(own);
                    tests.push(Some(IsInfo { bind: i as u32, caps: (first, caps.len()) }));
                }
                SynTest::Expr(e) => {
                    self.condition(*e, Scope { binds: &binds, caps: &caps, params: &[] }, c.pos)?;
                    tests.push(None);
                }
            }
            text_chars(c.otherwise.as_deref(), c.pos)?;
        }
        Ok(Scoped { binds, caps, tests })
    }

    /// Nesting depth of a binder (0 for a flat binder, +1 per nested binder, §7.5), iterative.
    fn binder_depth(&self, root: B) -> u64 {
        let mut best = 0u64;
        let mut stack = vec![(root, 0u64)];
        while let Some((b, d)) = stack.pop() {
            best = best.max(d);
            for sub in &self.ast.binders[b as usize].subs {
                if let Sub::Binder(inner) = sub {
                    stack.push((*inner, d + 1));
                }
            }
        }
        best
    }

    /// Step 3 of a case clause: nesting, each pattern's limits and load
    /// cost, the length of its texts, and the nodes of its conditions.
    fn size_clause(&mut self, conds: &[Cond], s: &Scoped, pos: usize) -> R<()> {
        let mut nodes = 0u64;
        let mut is_count = 0usize;
        for (c, test) in conds.iter().zip(&s.tests) {
            match (&c.test, test) {
                (SynTest::Is(_, pattern), _) => {
                    is_count += 1;
                    if is_count > MAX_IS_PER_CLAUSE {
                        return too_large(
                            c.pos,
                            format!("more than {MAX_IS_PER_CLAUSE} 'is' conditions in one clause"),
                        );
                    }
                    nesting(self.pat_depth(*pattern), c.pos)?;
                    let stats = self.pat_stats(*pattern);
                    let top = stats[stats.len() - 1];
                    self.check_limits(*pattern, &stats, &top, false, c.pos)?;
                    self.add_cost(&top, c.pos)?;
                    nodes = nodes.saturating_add(top.cond_nodes);
                }
                (SynTest::Expr(e), _) => {
                    nesting(self.expr_depth(*e), c.pos)?;
                    nodes = nodes.saturating_add(self.affine(*e, &[]).c);
                }
            }
            text_len(c.otherwise.as_deref(), c.pos)?;
        }
        match nodes > MAX_NODES {
            true => too_large(pos, format!("the clause's conditions have more than {MAX_NODES} nodes")),
            false => Ok(()),
        }
    }

    /// Step 4 of a case clause: capture ranges and conditions fit 64 bits; ranges evaluated.
    fn intervals_clause(&self, conds: &[Cond], mut s: Scoped) -> R<Scoped> {
        for (c, test) in conds.iter().zip(&s.tests) {
            match (&c.test, test) {
                (SynTest::Is(..), Some(is)) => {
                    let (first, end) = is.caps;
                    let own = self.cap_ranges(s.caps[first..end].to_vec(), c.pos)?;
                    s.caps.splice(first..end, own);
                }
                (SynTest::Expr(e), _) => {
                    self.interval(*e, Scope { binds: &s.binds, caps: &s.caps, params: &[] }, &[], c.pos)?;
                }
                _ => {}
            }
        }
        Ok(s)
    }

    /// Step 5 of a case clause: each `is`'s automaton; the clause compiled.
    fn compile_clause(&mut self, tag: String, conds: &[Cond], s: Scoped) -> R<CaseClause> {
        let mut table: Vec<Option<CapLoc>> = vec![None; s.caps.len()];
        let mut conditions = vec![];
        let mut run = 0u32;
        // `len(c) <= n` anywhere in the clause, for an `is` whose pattern is exactly `{c: …}`.
        let exprs: Vec<E> = conds.iter().filter_map(|c| test_expr(&c.test)).collect();
        for (c, test) in conds.iter().zip(&s.tests) {
            let condition = match (&c.test, test) {
                (SynTest::Is(_, pattern), Some(is)) => {
                    let (first, end) = is.caps;
                    let own = &s.caps[first..end];
                    let mut x = Expansion { run, slots: 0, checks: vec![], slot_of: HashMap::new() };
                    // A named pattern used alone that tags nothing: the automaton of its definition.
                    let automaton = match self.kept(*pattern) {
                        Some(kept) => kept,
                        None => {
                            let mut b = Builder::new();
                            let g = self.expand(*pattern, &mut b, &mut x, own);
                            b.finish(g, x.slots).or_else(|w| {
                                invalid(c.pos, format!("the pattern is ambiguous: {} has two readings", show(&w)))
                            })?
                        }
                    };
                    for (k, cap) in own.iter().enumerate() {
                        let slot = x.slot_of[&cap.node] as u32;
                        table[first + k] = Some(CapLoc { run, slot, int: cap.int });
                    }
                    run += 1;
                    let stats = self.pat_stats(*pattern);
                    let len = len_limit(self.ast, *pattern, exprs.iter().copied());
                    let bound = min_opt(stats[stats.len() - 1].bound, len);
                    let matcher = Matcher { automaton, checks: x.checks, bound };
                    Condition { test: Test::Is { bind: is.bind, matcher }, otherwise: c.otherwise.clone(), nan: vec![] }
                }
                (SynTest::Expr(e), _) => {
                    let scope = Scope { binds: &s.binds, caps: &s.caps, params: &[] };
                    self.lower_condition(*e, scope, c.otherwise.clone())
                }
                _ => unreachable!("an is has its info"),
            };
            conditions.push(condition);
        }
        let binds = s.binds.iter().map(|b| Bind { path: b.path.clone(), kind: b.arg }).collect();
        let captures = table.into_iter().map(|l| l.expect("every capture has a slot")).collect();
        Ok(CaseClause { tag, binds, conditions, captures })
    }

    // ── patterns ────────────────────────────────────────────────

    /// The stats of every node of the pattern `root`'s tree, by offset (the root's last).
    fn pat_stats(&self, root: P) -> Vec<Stats> {
        let tree = self.ast.pat_tree(root);
        let first = *tree.start();
        let mut out: Vec<Stats> = Vec::with_capacity(tree.clone().count());
        let at = |out: &Vec<Stats>, p: P| out[(p - first) as usize];
        for id in tree {
            let s = match self.ast.pat(id) {
                Pat::Lit(cs) => {
                    let n = cs.len() as u64;
                    leaf(n, 1 + n, cs.iter().all(char::is_ascii_digit), n)
                }
                Pat::Range(a, b) => leaf(1, 1, a.chars().chain(b.chars()).all(|c| c.is_ascii_digit()), 1),
                Pat::Class(c) => leaf(1, 1, *c == Builtin::Digit, c.ranges().len() as u64),
                Pat::Seq(ps) => {
                    let s = ps
                        .iter()
                        .map(|q| at(&out, *q))
                        .reduce(|a, b| Stats {
                            positions: a.positions.saturating_add(b.positions),
                            nodes: a.nodes.saturating_add(b.nodes),
                            captures: a.captures.saturating_add(b.captures),
                            tracked: a.tracked || b.tracked,
                            digits: a.digits && b.digits,
                            min: a.min.saturating_add(b.min),
                            max: sum_opt(a.max, b.max),
                            bound: sum_opt(a.bound, b.bound),
                            cond_nodes: a.cond_nodes.saturating_add(b.cond_nodes),
                            ranges: a.ranges.saturating_add(b.ranges),
                        })
                        .expect("a sequence has parts");
                    Stats { nodes: s.nodes.saturating_add(1), ..s }
                }
                Pat::Alt(ps) => {
                    let s = ps
                        .iter()
                        .map(|q| at(&out, *q))
                        .reduce(|a, b| Stats {
                            positions: a.positions.saturating_add(b.positions),
                            nodes: a.nodes.saturating_add(b.nodes),
                            captures: a.captures.saturating_add(b.captures),
                            tracked: a.tracked || b.tracked,
                            digits: a.digits && b.digits,
                            min: a.min.min(b.min),
                            max: a.max.zip(b.max).map(|(x, y)| x.max(y)),
                            bound: a.bound.zip(b.bound).map(|(x, y)| x.max(y)),
                            cond_nodes: a.cond_nodes.saturating_add(b.cond_nodes),
                            ranges: a.ranges.saturating_add(b.ranges),
                        })
                        .expect("an alternative has parts");
                    Stats { nodes: s.nodes.saturating_add(1), ..s }
                }
                Pat::Opt(q) => {
                    let s = at(&out, *q);
                    Stats { min: 0, nodes: s.nodes.saturating_add(1), ..s }
                }
                Pat::Group(q) => at(&out, *q),
                Pat::Star(q) => {
                    let s = at(&out, *q);
                    let longest = s.max.filter(|&m| m == 0);
                    Stats {
                        min: 0,
                        nodes: s.nodes.saturating_add(1),
                        max: longest,
                        bound: s.bound.filter(|&m| m == 0),
                        ..s
                    }
                }
                Pat::Rep(q, lo, hi) => {
                    let s = at(&out, *q);
                    let lo64 = u64::try_from(*lo).unwrap_or(u64::MAX);
                    let hi64 = hi.map(|h| u64::try_from(h).unwrap_or(u64::MAX));
                    let copies = hi64.unwrap_or(lo64.saturating_add(1));
                    // Exact: `p*0` accepts only the empty text, whatever `p` is.
                    let times = |m: Option<u64>| match hi64 {
                        Some(0) => Some(0),
                        Some(h) => m.map(|m| m.saturating_mul(h)),
                        None => m.filter(|&m| m == 0),
                    };
                    // One sequence of the copies: `p*n..m` with the last m − n inside
                    // nested options, `p*n..` with a star of one more copy.
                    let wrappers = hi64.map_or(1, |h| h.saturating_sub(lo64));
                    Stats {
                        positions: s.positions.saturating_mul(copies),
                        nodes: s.nodes.saturating_mul(copies).saturating_add(wrappers).saturating_add(1),
                        min: s.min.saturating_mul(lo64),
                        max: times(s.max),
                        bound: times(s.bound),
                        cond_nodes: s.cond_nodes.saturating_mul(copies),
                        ranges: s.ranges.saturating_mul(copies),
                        ..s
                    }
                }
                Pat::Cap { body, range, .. } => {
                    let s = at(&out, *body);
                    // Its range's ends count as conditions (§7.4), before they are evaluated.
                    let ends =
                        range.map_or(0, |(lo, hi)| self.affine(lo, &[]).c.saturating_add(self.affine(hi, &[]).c));
                    Stats {
                        captures: s.captures.saturating_add(1),
                        tracked: true,
                        nodes: s.nodes.saturating_add(1),
                        cond_nodes: s.cond_nodes.saturating_add(ends),
                        ..s
                    }
                }
                Pat::Ref(name) => match self.names.get(&name.text) {
                    // Its ranges are merged into maximal runs where it is defined.
                    Some(Def::Class(k)) => leaf(1, 1, digits_only(&self.classes[*k]), self.classes[*k].len() as u64),
                    Some(Def::Pat(i)) => {
                        let info = &self.pats[*i];
                        let conds = !info.conds.is_empty();
                        Stats {
                            // Its captures, and one marker for a named pattern with conditions.
                            captures: info.stats.captures.saturating_add(u64::from(conds)),
                            tracked: info.stats.tracked || conds,
                            bound: info.bound,
                            cond_nodes: info.stats.cond_nodes.saturating_add(info.own_nodes),
                            ..info.stats
                        }
                    }
                    // Not defined: scope reports it.
                    _ => leaf(1, 1, false, 1),
                },
            };
            out.push(s);
        }
        out
    }

    /// Step 2 of a pattern: its names, ranges, counts and captures; its own
    /// captures collected (with whether each may be absent).
    fn scope_pattern(&mut self, root: P, taken: &[&str], caps: &mut Vec<CapVar>, pos: usize) -> R<()> {
        let tree = self.ast.pat_tree(root);
        let first = *tree.start();
        let n = (root - first + 1) as usize;
        // Inherited from the parents: inside a repetition; inside an option or alternative.
        let (mut in_rep, mut maybe) = (vec![false; n], vec![false; n]);
        for id in tree.clone().rev() {
            let k = (id - first) as usize;
            let p = self.ast.pat(id);
            let rep = matches!(p, Pat::Rep(..) | Pat::Star(_));
            let opt = matches!(p, Pat::Opt(_) | Pat::Alt(_) | Pat::Star(_)) || matches!(p, Pat::Rep(_, 0, _));
            for c in pat_children(p) {
                let j = (c - first) as usize;
                in_rep[j] = in_rep[k] || rep;
                maybe[j] = maybe[k] || opt;
            }
        }
        let stats = self.pat_stats(root);
        for id in tree {
            let k = (id - first) as usize;
            match self.ast.pat(id) {
                Pat::Range(a, b) => {
                    range_chars(a, b, pos)?;
                }
                Pat::Rep(_, lo, Some(hi)) if hi < lo => {
                    return invalid(pos, "a count whose upper end is below its lower end");
                }
                Pat::Cap { name, body, range } => {
                    if in_rep[k] {
                        return invalid(name.pos, format!("the capture {} is inside a repetition", name.text));
                    }
                    if taken.contains(&name.text.as_str()) || caps.iter().any(|c| c.name == name.text) {
                        return invalid(name.pos, format!("{} is bound twice", name.text));
                    }
                    if let Some((lo, hi)) = range {
                        let s = stats[(*body - first) as usize];
                        if !s.digits || s.min < 1 {
                            return invalid(
                                name.pos,
                                format!("{}: an integer capture accepts only digits, at least one", name.text),
                            );
                        }
                        for e in [*lo, *hi] {
                            self.constant(e, pos)?;
                        }
                    }
                    caps.push(CapVar {
                        name: name.text.clone(),
                        int: range.is_some(),
                        absent: maybe[k],
                        iv: (0, 0),
                        node: id,
                    });
                }
                Pat::Ref(name) => match self.names.get(&name.text) {
                    Some(Def::Pat(i))
                        if in_rep[k] && (self.pats[*i].stats.tracked || !self.pats[*i].conds.is_empty()) =>
                    {
                        return invalid(
                            name.pos,
                            format!("{} has captures or conditions and is inside a repetition", name.text),
                        );
                    }
                    Some(Def::Pat(_) | Def::Class(_)) => {}
                    _ => {
                        return invalid(
                            name.pos,
                            format!("no pattern or character set {} is defined before", name.text),
                        );
                    }
                },
                _ => {}
            }
        }
        Ok(())
    }

    /// A capture range's end, step 2: a constant integer expression (no
    /// names; literals, operators, `if`, calls with constant arguments).
    fn constant(&mut self, e: E, pos: usize) -> R<()> {
        let callees = self.names_in(e, NO_SCOPE, pos)?;
        self.mark_used(&callees);
        match self.kind_of(e, NO_SCOPE, &[], pos)? {
            Kind::Int => Ok(()),
            _ => invalid(pos, "a range's ends are constant integers"),
        }
    }

    /// Step 4 of a pattern's captures: their ranges fit 64 bits, evaluated, not empty.
    fn cap_ranges(&self, mut caps: Vec<CapVar>, pos: usize) -> R<Vec<CapVar>> {
        for c in caps.iter_mut() {
            let Pat::Cap { name, range: Some((lo, hi)), .. } = self.ast.pat(c.node) else { continue };
            let (a, b) = (self.evaluate(*lo, pos)?, self.evaluate(*hi, pos)?);
            if a > b {
                return invalid(name.pos, format!("the range of {} is empty", name.text));
            }
            c.iv = (a, b);
        }
        Ok(caps)
    }

    /// The nesting of a pattern (§7.5).
    fn pat_depth(&self, root: P) -> u64 {
        let tree = self.ast.pat_tree(root);
        let first = *tree.start();
        let mut out: Vec<u64> = vec![];
        for id in tree {
            let at = |p: &P| out[(*p - first) as usize];
            let d = match self.ast.pat(id) {
                Pat::Lit(_) | Pat::Range(..) | Pat::Class(_) => 0,
                Pat::Group(q) => 1 + at(q),
                Pat::Cap { body, range, .. } => {
                    let ends = range.map_or(0, |(lo, hi)| self.expr_depth(lo).max(self.expr_depth(hi)));
                    1 + at(body).max(ends)
                }
                Pat::Ref(name) => match self.names.get(&name.text) {
                    Some(Def::Pat(i)) => 1 + self.pats[*i].nest,
                    _ => 0,
                },
                Pat::Seq(ps) | Pat::Alt(ps) => ps.iter().map(at).max().unwrap_or(0),
                Pat::Opt(q) | Pat::Star(q) | Pat::Rep(q, ..) => at(q),
            };
            out.push(d);
        }
        out.last().copied().unwrap_or(0)
    }

    /// The limits of one pattern (§7), where it is defined or used.
    fn check_limits(&self, root: P, stats: &[Stats], s: &Stats, own_conds: bool, pos: usize) -> R<()> {
        let first = *self.ast.pat_tree(root).start();
        for id in self.ast.pat_tree(root) {
            match self.ast.pat(id) {
                Pat::Rep(_, lo, hi) if *lo > MAX_COUNT || hi.is_some_and(|h| h > MAX_COUNT) => {
                    return too_large(pos, format!("a count above {MAX_COUNT}"));
                }
                Pat::Cap { name, body, range: Some(_) } => {
                    let s = stats[(*body - first) as usize];
                    if s.max.is_none_or(|m| m > MAX_DIGITS) {
                        return too_large(
                            name.pos,
                            format!("{}: an integer capture has at most {MAX_DIGITS} digits", name.text),
                        );
                    }
                }
                _ => {}
            }
        }
        let limit = if s.tracked || own_conds { MAX_POSITIONS_TRACKED } else { MAX_POSITIONS };
        if s.positions > limit {
            return too_large(pos, format!("the pattern has {} positions, more than {limit}", s.positions));
        }
        if s.captures > MAX_CAPTURES {
            return too_large(pos, format!("the pattern has more than {MAX_CAPTURES} captures"));
        }
        if s.nodes > MAX_PATTERN_NODES {
            return too_large(pos, format!("the pattern has more than {MAX_PATTERN_NODES} nodes"));
        }
        Ok(())
    }

    /// The automaton of a pattern (unambiguous) and its checks after a match.
    fn automaton(&self, root: P, run: u32, caps: &[CapVar], pos: usize) -> R<(haus::rules::Automaton, Vec<Check>)> {
        let mut x = Expansion { run, slots: 0, checks: vec![], slot_of: HashMap::new() };
        let mut b = Builder::new();
        let g = self.expand(root, &mut b, &mut x, caps);
        match b.finish(g, x.slots) {
            Ok(auto) => Ok((auto, x.checks)),
            Err(w) => invalid(pos, format!("the pattern is ambiguous: {} has two readings", show(&w))),
        }
    }

    /// The expansion of a pattern (§5.5), its checks added in post-order.
    /// Recursive: run only once the nesting limit holds.
    fn expand(&self, p: P, b: &mut Builder, x: &mut Expansion, caps: &[CapVar]) -> Glu {
        match self.ast.pat(p) {
            Pat::Lit(cs) => cs.iter().fold(b.empty(), |g, c| {
                let pos = b.position(Class::new(vec![(*c as u32, *c as u32)]));
                b.seq(g, pos)
            }),
            Pat::Range(lo, hi) => {
                let (lo, hi) = range_chars(lo, hi, 0).expect("checked in scope");
                b.position(Class::new(vec![(lo as u32, hi as u32)]))
            }
            Pat::Class(c) => b.position(Class::new(c.ranges())),
            Pat::Seq(ps) => {
                let gs: Vec<Glu> = ps.iter().map(|q| self.expand(*q, b, x, caps)).collect();
                gs.into_iter().reduce(|g, h| b.seq(g, h)).expect("a sequence has parts")
            }
            Pat::Alt(ps) => {
                let gs: Vec<Glu> = ps.iter().map(|q| self.expand(*q, b, x, caps)).collect();
                gs.into_iter().reduce(|g, h| b.alt(g, h)).expect("an alternative has parts")
            }
            Pat::Opt(q) => {
                let g = self.expand(*q, b, x, caps);
                b.opt(g)
            }
            Pat::Group(q) => self.expand(*q, b, x, caps),
            Pat::Star(q) => {
                let g = self.expand(*q, b, x, caps);
                b.star(g)
            }
            Pat::Rep(q, lo, hi) => {
                let (lo, hi) = (*lo as u32, hi.map(|h| h as u32));
                let mut g = b.empty();
                for _ in 0..lo {
                    let c = self.expand(*q, b, x, caps);
                    g = b.seq(g, c);
                }
                let tail = match hi {
                    None => {
                        let c = self.expand(*q, b, x, caps);
                        b.star(c)
                    }
                    // `p*n..m`: the last m − n copies in nested options.
                    Some(h) => (lo..h).fold(b.empty(), |inner, k| {
                        let c = self.expand(*q, b, x, caps);
                        let body = if k == lo { c } else { b.seq(c, inner) };
                        b.opt(body)
                    }),
                };
                b.seq(g, tail)
            }
            Pat::Cap { body, .. } => {
                let slot = x.slots;
                x.slots += 1;
                x.slot_of.insert(p, slot);
                let g = self.expand(*body, b, x, caps);
                if let Some(c) = caps.iter().find(|c| c.node == p && c.int) {
                    x.checks.push(Check::Range { slot: slot as u32, lo: c.iv.0 as i64, hi: c.iv.1 as i64 });
                }
                b.wrap(g, slot as u16)
            }
            Pat::Ref(name) => {
                let i = match self.names.get(&name.text) {
                    Some(Def::Pat(i)) => *i,
                    Some(Def::Class(k)) => return b.position(Class::new(self.classes[*k].clone())),
                    _ => unreachable!("scope is checked first"),
                };
                let info = &self.pats[i];
                let mut inner = Expansion { run: x.run, slots: x.slots, checks: vec![], slot_of: HashMap::new() };
                let g = self.expand(info.body, b, &mut inner, &info.caps);
                x.slots = inner.slots;
                x.checks.append(&mut inner.checks);
                let Some(pattern) = info.program else { return g };
                let slot = x.slots;
                x.slots += 1;
                let captures = info
                    .caps
                    .iter()
                    .map(|c| CapLoc { run: x.run, slot: inner.slot_of[&c.node] as u32, int: c.int })
                    .collect();
                x.checks.push(Check::Conditions { slot: slot as u32, pattern, captures });
                b.wrap(g, slot as u16)
            }
        }
    }

    // ── expressions ─────────────────────────────────────────────

    /// A condition, steps 2: its names, then its kind (a condition).
    fn condition(&mut self, e: E, scope: Scope, pos: usize) -> R<()> {
        let callees = self.names_in(e, scope, pos)?;
        self.mark_used(&callees);
        match self.kind_of(e, scope, &[], pos)? {
            Kind::Bool => Ok(()),
            k => invalid(pos, format!("expected a condition, found {}", kind_name(k))),
        }
    }

    /// Scope on an expression as written: every name is in scope, every
    /// call to a function defined before with as many arguments, `has` and
    /// `??` on captures, the literals of `*`, `div` and `mod`. The functions it calls.
    fn names_in(&self, e: E, scope: Scope, pos: usize) -> R<Vec<usize>> {
        let mut calls = vec![];
        for id in self.ast.expr_tree(e) {
            match self.ast.expr(id) {
                Expr::Var(n) => {
                    if scope.find(&n.text).is_none() {
                        return invalid(n.pos, format!("{} is not defined here", n.text));
                    }
                }
                Expr::Has(n) | Expr::Default(n, _) => {
                    if scope.cap(&n.text).is_none() {
                        return invalid(n.pos, format!("has and ?? take a capture, not {}", n.text));
                    }
                }
                Expr::Call(f, args) if f.text == "len" => {
                    if args.len() != 1 {
                        return invalid(f.pos, "len takes 1 argument");
                    }
                }
                Expr::Call(f, _) if f.text == "has" => return invalid(f.pos, "has takes one capture"),
                Expr::Call(f, args) => {
                    let Some(&Def::Fn(i)) = self.names.get(&f.text) else {
                        return invalid(f.pos, format!("no function {} is defined before", f.text));
                    };
                    if args.len() != self.fns[i].params.len() {
                        return invalid(f.pos, format!("{} takes {} arguments", f.text, self.fns[i].params.len()));
                    }
                    calls.push(i);
                }
                Expr::Chain(Chain::Term, xs, ops) => {
                    for (i, op) in ops.iter().enumerate() {
                        let right = self.literal(xs[i + 1]);
                        let left = if i == 0 { self.literal(xs[0]) } else { None };
                        let ok = match op {
                            BinOp::Mul => left.is_some() || right.is_some(),
                            _ => matches!(self.ast.expr(xs[i + 1]), Expr::Num(n) if !n.neg && n.digits != "0"),
                        };
                        if !ok {
                            return invalid(
                                pos,
                                "* takes a number literal on one side, div and mod a positive literal",
                            );
                        }
                    }
                }
                _ => {}
            }
        }
        Ok(calls)
    }

    /// The value of a number literal written as one, optionally negated (`(3)` is none).
    fn literal(&self, e: E) -> Option<&Num> {
        match self.ast.expr(e) {
            Expr::Num(n) => Some(n),
            _ => None,
        }
    }

    /// The kind of an expression (§6.1); a call's is its body's with its
    /// arguments' kinds. `params` are the kinds of a function's parameters.
    fn kind_of(&mut self, e: E, scope: Scope, params: &[Kind], pos: usize) -> R<Kind> {
        loop {
            match self.kinds_in(e, scope, params, pos)? {
                Ok(k) => return Ok(k),
                Err((f, kinds)) => self.fn_kind(f, kinds, pos)?,
            }
        }
    }

    /// A function's first call (§6.4): its parameters take these kinds, and
    /// its body is checked for kinds with them, once. The functions the body
    /// calls for the first time are followed with a stack of their own, not
    /// by recursion (the nesting limit, which bounds a chain of calls, is
    /// checked later).
    fn fn_kind(&mut self, f: usize, kinds: Vec<Kind>, pos: usize) -> R<()> {
        let mut todo = vec![(f, kinds)];
        while let Some((g, ks)) = todo.last().cloned() {
            if self.kinds.contains_key(&g) {
                todo.pop();
                continue;
            }
            let (body, params) = (self.fns[g].body, self.fns[g].params);
            match self.kinds_in(body, Scope { params, ..NO_SCOPE }, &ks, pos)? {
                Ok(k) => {
                    self.kinds.insert(g, (ks, k));
                    todo.pop();
                }
                Err(first) => todo.push(first),
            }
        }
        Ok(())
    }

    /// The kind of an expression, or its first call to a function not called
    /// before, whose parameters' kinds that call fixes.
    fn kinds_in(&self, e: E, scope: Scope, params: &[Kind], pos: usize) -> R<Result<Kind, (usize, Vec<Kind>)>> {
        let tree = self.ast.expr_tree(e);
        let first = *tree.start();
        let mut out: Vec<Kind> = vec![];
        for id in tree {
            let k = |x: &E| out[(*x - first) as usize];
            let kind = match self.ast.expr(id) {
                Expr::Num(_) => Kind::Int,
                Expr::Str(_) => Kind::Text,
                Expr::Var(n) => match scope.find(&n.text) {
                    Some(Ref::Param(i)) => params[i],
                    Some(Ref::Bind(i)) => scope.binds[i].kind,
                    Some(Ref::Cap(i)) if scope.caps[i].absent => {
                        return invalid(n.pos, format!("{0} may be absent: write has({0}) or {0} ?? …", n.text));
                    }
                    Some(Ref::Cap(i)) => match scope.caps[i].int {
                        true => Kind::Int,
                        false => Kind::Text,
                    },
                    None => return invalid(n.pos, format!("{} is not defined here", n.text)),
                },
                Expr::Has(_) => Kind::Bool,
                Expr::Default(n, d) => {
                    let c = &scope.caps[scope.cap(&n.text).expect("checked by names")];
                    match (c.int, d) {
                        (true, Lit::Num(_)) => Kind::Int,
                        (false, Lit::Str(_)) => Kind::Text,
                        _ => return invalid(n.pos, format!("the default of {} is of another kind", n.text)),
                    }
                }
                Expr::Call(f, args) if f.text == "len" => match k(&args[0]) {
                    Kind::Text | Kind::Bytes => Kind::Int,
                    other => return invalid(f.pos, format!("len takes a text or bytes, not {}", kind_name(other))),
                },
                Expr::Call(f, args) => {
                    let Some(&Def::Fn(i)) = self.names.get(&f.text) else { unreachable!("checked by names") };
                    let kinds: Vec<Kind> = args.iter().map(k).collect();
                    match self.kinds.get(&i) {
                        Some((fixed, kind)) if *fixed == kinds => *kind,
                        Some((fixed, _)) => {
                            let show = |ks: &[Kind]| ks.iter().map(|&k| kind_name(k)).collect::<Vec<_>>().join(", ");
                            let (was, now) = (show(fixed), show(&kinds));
                            return invalid(
                                f.pos,
                                format!("{} takes ({was}) since its first call, not ({now})", f.text),
                            );
                        }
                        None => return Ok(Err((i, kinds))),
                    }
                }
                Expr::Group(a) => k(a),
                Expr::Neg(a) => want(k(a), Kind::Int, "-", pos)?,
                Expr::Not(a) => want(k(a), Kind::Bool, "not", pos)?,
                Expr::Chain(c, xs, _) => {
                    let w = match c {
                        Chain::Or | Chain::And => Kind::Bool,
                        Chain::Sum | Chain::Term => Kind::Int,
                    };
                    for x in xs {
                        want(k(x), w, "an operator", pos)?;
                    }
                    w
                }
                Expr::Cmp(op, a, b) => {
                    let ordered = !matches!(op, CmpOp::Eq | CmpOp::Ne);
                    self.compare(*a, k(a), *b, k(b), ordered, pos)?;
                    Kind::Bool
                }
                Expr::InRange(a, lo, hi) => {
                    self.compare(*a, k(a), *lo, k(lo), true, pos)?;
                    self.compare(*a, k(a), *hi, k(hi), true, pos)?;
                    Kind::Bool
                }
                Expr::InSet(a, set) => {
                    let ok = set.iter().all(|l| match (k(a), l) {
                        (Kind::Int, Lit::Num(_)) | (Kind::Text, Lit::Str(_)) => true,
                        (Kind::Num(t), Lit::Num(n)) => float_exact(t, n),
                        _ => false,
                    });
                    match ok {
                        true => Kind::Bool,
                        false => return invalid(pos, "in { … } takes literals of the kind on its left"),
                    }
                }
                Expr::If(c, a, b) => {
                    want(k(c), Kind::Bool, "if", pos)?;
                    match (k(a), k(b)) {
                        (Kind::Int, Kind::Int) => Kind::Int,
                        (Kind::Bool, Kind::Bool) => Kind::Bool,
                        _ => return invalid(pos, "if chooses between two integers or two conditions"),
                    }
                }
            };
            out.push(kind);
        }
        Ok(Ok(out.last().copied().unwrap_or(Kind::Int)))
    }

    /// A comparison's operands (§6.2): two integers, two texts (with == and
    /// != only), two compared-only numbers of one type, or one and a number
    /// literal, optionally negated, that its type holds exactly (§6.6).
    fn compare(&self, a: E, ka: Kind, b: E, kb: Kind, ordered: bool, pos: usize) -> R<()> {
        let ok = match (ka, kb) {
            (Kind::Int, Kind::Int) => true,
            (Kind::Text, Kind::Text) => !ordered,
            (Kind::Num(x), Kind::Num(y)) => x == y,
            (Kind::Num(t), Kind::Int) => self.literal(b).is_some_and(|n| float_exact(t, n)),
            (Kind::Int, Kind::Num(t)) => self.literal(a).is_some_and(|n| float_exact(t, n)),
            _ => false,
        };
        match ok {
            true => Ok(()),
            false => invalid(pos, format!("{} and {} can't be compared like this", kind_name(ka), kind_name(kb))),
        }
    }

    // ── sizes ───────────────────────────────────────────────────

    /// The nodes of an expression after inlining (§7.4), as a function of
    /// the nodes of the arguments of the function whose parameters are `params`.
    fn affine(&self, e: E, params: &[Name]) -> Affine {
        let n = params.len();
        let tree = self.ast.expr_tree(e);
        let first = *tree.start();
        let mut out: Vec<Affine> = vec![];
        for id in tree {
            let at = |x: &E| &out[(*x - first) as usize];
            let one = |parts: &[E], extra: u64| {
                parts.iter().fold(Affine::constant(1 + extra, n), |acc, p| acc.plus(&out[(*p - first) as usize]))
            };
            let a = match self.ast.expr(id) {
                Expr::Var(v) => match params.iter().position(|p| p.text == v.text) {
                    Some(i) => {
                        let mut a = Affine::constant(0, n);
                        a.k[i] = 1;
                        a
                    }
                    None => Affine::constant(1, n),
                },
                Expr::Num(_) | Expr::Str(_) | Expr::Has(_) | Expr::Default(..) => Affine::constant(1, n),
                Expr::Group(a) => at(a).clone(),
                Expr::Neg(a) | Expr::Not(a) => one(&[*a], 0),
                // The body with each parameter replaced by its argument; an argument
                // whose parameter the body doesn't use counts once, as written.
                Expr::Call(f, args) => match self.names.get(&f.text) {
                    Some(Def::Fn(i)) => {
                        let g = &self.fns[*i].size;
                        args.iter()
                            .zip(&g.k)
                            .fold(Affine::constant(g.c, n), |acc, (a, k)| acc.plus(&at(a).times((*k).max(1))))
                    }
                    _ => one(args, 0),
                },
                Expr::Chain(_, xs, _) => {
                    xs.iter().fold(Affine::constant(xs.len() as u64 - 1, n), |acc, x| acc.plus(at(x)))
                }
                Expr::Cmp(_, a, b) => one(&[*a, *b], 0),
                Expr::InRange(a, b, c) | Expr::If(a, b, c) => one(&[*a, *b, *c], 0),
                Expr::InSet(a, set) => one(&[*a], set.len() as u64),
            };
            out.push(a);
        }
        out.pop().unwrap_or_default()
    }

    /// The nesting of an expression after inlining (§7.5), as a function of
    /// the depths of the arguments of the function whose parameters are
    /// `params`. A call counts one level together with its arguments, each
    /// argument at its parameter's place in the body (an unused one at the call).
    fn depth_form(&self, e: E, params: &[Name]) -> Depth {
        let n = params.len();
        let tree = self.ast.expr_tree(e);
        let first = *tree.start();
        let mut out: Vec<Depth> = vec![];
        for id in tree {
            let at = |x: &E| out[(*x - first) as usize].clone();
            let of = |xs: &[E]| xs.iter().fold(Depth::constant(0, n), |acc, x| acc.max(&out[(*x - first) as usize]));
            let d = match self.ast.expr(id) {
                Expr::Var(v) => match params.iter().position(|p| p.text == v.text) {
                    Some(i) => {
                        let mut d = Depth::constant(0, n);
                        d.d[i] = Some(0);
                        d
                    }
                    None => Depth::constant(0, n),
                },
                Expr::Num(_) | Expr::Str(_) | Expr::Has(_) | Expr::Default(..) => Depth::constant(0, n),
                Expr::Group(a) | Expr::Neg(a) | Expr::Not(a) => at(a).below(1),
                Expr::If(c, a, b) => of(&[*c, *a, *b]).below(1),
                Expr::Chain(_, xs, _) => of(xs),
                Expr::Cmp(_, a, b) => of(&[*a, *b]),
                Expr::InRange(a, b, c) => of(&[*a, *b, *c]),
                Expr::InSet(a, _) => at(a),
                Expr::Call(f, args) => {
                    let callee = match self.names.get(&f.text) {
                        Some(Def::Fn(i)) if f.text != "len" => Some(&self.fns[*i].nest),
                        _ => None,
                    };
                    let place = |i: usize| callee.and_then(|g| g.d.get(i).copied().flatten()).unwrap_or(0);
                    let body = Depth::constant(callee.map_or(0, |g| g.c), n);
                    args.iter().enumerate().fold(body, |acc, (i, a)| acc.max(&at(a).below(place(i)))).below(1)
                }
            };
            out.push(d);
        }
        out.pop().unwrap_or(Depth::constant(0, n))
    }

    /// The nesting of a condition or a range's end, after inlining.
    fn expr_depth(&self, e: E) -> u64 {
        self.depth_form(e, &[]).alone()
    }

    // ── intervals ───────────────────────────────────────────────

    /// The interval of an integer expression (§6.5; None for the others),
    /// every one within 64 bits, else `rule-invalid`. Calls are followed
    /// into the body (run only after the size limits hold).
    fn interval(&self, e: E, scope: Scope, params: &[Option<Iv>], pos: usize) -> R<Option<Iv>> {
        let tree = self.ast.expr_tree(e);
        let first = *tree.start();
        let mut out: Vec<Option<Iv>> = vec![];
        for id in tree {
            let at = |x: &E| out[(*x - first) as usize];
            let iv: Option<Iv> = match self.ast.expr(id) {
                Expr::Num(n) => match n.as_i64() {
                    Some(v) => Some((v.into(), v.into())),
                    None => return invalid(pos, format!("the literal {} doesn't fit 64 bits", n.text())),
                },
                Expr::Str(_) | Expr::Has(_) | Expr::Not(_) => None,
                Expr::Var(v) => match scope.find(&v.text) {
                    Some(Ref::Param(i)) => params[i],
                    Some(Ref::Bind(i)) => scope.binds[i].iv,
                    Some(Ref::Cap(i)) => scope.caps[i].int.then_some(scope.caps[i].iv),
                    None => None,
                },
                Expr::Default(v, d) => match (scope.cap(&v.text).map(|i| &scope.caps[i]), d) {
                    (Some(c), Lit::Num(d)) if c.int => match d.as_i64() {
                        Some(d) => Some((c.iv.0.min(d.into()), c.iv.1.max(d.into()))),
                        None => return invalid(pos, format!("the default {} doesn't fit 64 bits", d.text())),
                    },
                    _ => None,
                },
                Expr::Call(f, _) if f.text == "len" => Some((0, MAX_STRING)),
                Expr::Call(f, args) => {
                    let Some(Def::Fn(i)) = self.names.get(&f.text) else { unreachable!("checked by names") };
                    let ps: Vec<Option<Iv>> = args.iter().map(at).collect();
                    let g = &self.fns[*i];
                    self.interval(g.body, Scope { params: g.params, ..NO_SCOPE }, &ps, pos)?
                }
                Expr::Group(a) => at(a),
                Expr::Neg(a) => at(a).map(|(lo, hi)| (-hi, -lo)),
                Expr::Chain(Chain::Sum, xs, ops) => {
                    let mut acc = at(&xs[0]).unwrap_or((0, 0));
                    for (op, x) in ops.iter().zip(&xs[1..]) {
                        let (lo, hi) = at(x).unwrap_or((0, 0));
                        acc = match op {
                            BinOp::Add => (acc.0 + lo, acc.1 + hi),
                            _ => (acc.0 - hi, acc.1 - lo),
                        };
                        check64(acc, pos)?;
                    }
                    Some(acc)
                }
                Expr::Chain(Chain::Term, xs, ops) => {
                    let mut acc = at(&xs[0]).unwrap_or((0, 0));
                    for (i, (op, x)) in ops.iter().zip(&xs[1..]).enumerate() {
                        let right = self.literal(*x).and_then(Num::value);
                        let left = if i == 0 { self.literal(xs[0]).and_then(Num::value) } else { None };
                        let other = at(x).unwrap_or((0, 0));
                        acc = match (op, right, left) {
                            (BinOp::Mul, Some(k), _) => scale(acc, k),
                            (BinOp::Mul, None, Some(k)) => scale(other, k),
                            (BinOp::Div, Some(k), _) => (acc.0.div_euclid(k), acc.1.div_euclid(k)),
                            (BinOp::Mod, Some(k), _) => (0, k - 1),
                            _ => unreachable!("the literals are checked by names"),
                        };
                        check64(acc, pos)?;
                    }
                    Some(acc)
                }
                Expr::Chain(..) | Expr::Cmp(..) | Expr::InRange(..) | Expr::InSet(..) => None,
                Expr::If(_, a, b) => at(a).zip(at(b)).map(|(x, y)| (x.0.min(y.0), x.1.max(y.1))),
            };
            if let Some(iv) = iv {
                check64(iv, pos)?;
            }
            out.push(iv);
        }
        Ok(out.pop().flatten())
    }

    /// A capture range's end (step 4): it fits 64 bits, and its value.
    fn evaluate(&self, e: E, pos: usize) -> R<i128> {
        self.interval(e, NO_SCOPE, &[], pos)?;
        Ok(match self.value(e, NO_SCOPE, &[]) {
            Cv::Int(n) => n,
            Cv::Bool(_) | Cv::Text(_) => 0,
        })
    }

    /// The value of a constant expression (checked: integers, and calls with constant arguments).
    fn value(&self, e: E, scope: Scope, params: &[Cv<'a>]) -> Cv<'a> {
        let tree = self.ast.expr_tree(e);
        let first = *tree.start();
        let mut out: Vec<Cv> = vec![];
        for id in tree {
            let at = |x: &E| out[(*x - first) as usize];
            let int = |x: &E| match at(x) {
                Cv::Int(n) => n,
                Cv::Bool(_) | Cv::Text(_) => 0,
            };
            let truth = |x: &E| matches!(at(x), Cv::Bool(true));
            let v = match self.ast.expr(id) {
                Expr::Num(n) => Cv::Int(n.value().unwrap_or(0)),
                Expr::Var(v) => match scope.find(&v.text) {
                    Some(Ref::Param(i)) => params[i],
                    _ => Cv::Int(0),
                },
                Expr::Group(a) => at(a),
                Expr::Neg(a) => Cv::Int(-int(a)),
                Expr::Not(a) => Cv::Bool(!truth(a)),
                // `len` of a string literal (§5.4).
                Expr::Call(f, args) if f.text == "len" => match args.first().map(at) {
                    Some(Cv::Text(s)) => Cv::Int(s.chars().count() as i128),
                    _ => Cv::Int(0),
                },
                Expr::Call(f, args) => match self.names.get(&f.text) {
                    Some(Def::Fn(i)) => {
                        let g = &self.fns[*i];
                        let ps: Vec<Cv> = args.iter().map(at).collect();
                        self.value(g.body, Scope { params: g.params, ..NO_SCOPE }, &ps)
                    }
                    _ => Cv::Int(0),
                },
                Expr::Chain(Chain::Or, xs, _) => Cv::Bool(xs.iter().any(truth)),
                Expr::Chain(Chain::And, xs, _) => Cv::Bool(xs.iter().all(truth)),
                Expr::Chain(_, xs, ops) => Cv::Int(ops.iter().zip(&xs[1..]).fold(int(&xs[0]), |acc, (op, x)| {
                    let y = int(x);
                    match op {
                        BinOp::Add => acc + y,
                        BinOp::Sub => acc - y,
                        BinOp::Mul => acc * y,
                        BinOp::Div => acc.div_euclid(y),
                        BinOp::Mod => acc.rem_euclid(y),
                    }
                })),
                Expr::Cmp(op, a, b) => {
                    let o = match (at(a), at(b)) {
                        (Cv::Text(x), Cv::Text(y)) => x.cmp(y),
                        _ => int(a).cmp(&int(b)),
                    };
                    Cv::Bool(match op {
                        CmpOp::Eq => o.is_eq(),
                        CmpOp::Ne => o.is_ne(),
                        CmpOp::Lt => o.is_lt(),
                        CmpOp::Le => o.is_le(),
                        CmpOp::Gt => o.is_gt(),
                        CmpOp::Ge => o.is_ge(),
                    })
                }
                Expr::InRange(a, lo, hi) => Cv::Bool(int(lo) <= int(a) && int(a) <= int(hi)),
                Expr::InSet(a, set) => Cv::Bool(set.iter().any(|l| match (l, at(a)) {
                    (Lit::Str(s), Cv::Text(x)) => s == x,
                    (Lit::Num(n), Cv::Int(x)) => n.value() == Some(x),
                    _ => false,
                })),
                Expr::If(c, a, b) => match truth(c) {
                    true => at(a),
                    false => at(b),
                },
                Expr::Str(s) => Cv::Text(s),
                Expr::Has(_) | Expr::Default(..) => Cv::Int(0),
            };
            out.push(v);
        }
        out.pop().unwrap_or(Cv::Int(0))
    }

    // ── lowering ────────────────────────────────────────────────

    /// A condition (an expression), compiled.
    fn lower_condition(&self, e: E, scope: Scope, otherwise: Option<String>) -> Condition {
        let (code, _) = self.lower(e, scope, &[]);
        // The floats whose names are written in it: a NaN among them fails it (§6.6).
        let mut nan: Vec<u32> = vec![];
        for id in self.ast.expr_tree(e) {
            if let Expr::Var(v) = self.ast.expr(id)
                && let Some(Ref::Bind(i)) = scope.find(&v.text)
                && scope.binds[i].arg == ArgKind::Float
                && !nan.contains(&(i as u32))
            {
                nan.push(i as u32);
            }
        }
        Condition { test: Test::Expr(haus::rules::Code::new(code)), otherwise, nan }
    }

    /// An expression as operations, with its calls inlined (each parameter
    /// replaced by its argument's code), and its kind. Recursive through
    /// calls only, after the limits hold (a chain of calls is at most 128).
    fn lower(&self, e: E, scope: Scope, params: &[(Vec<Op>, Kind)]) -> (Vec<Op>, Kind) {
        let tree = self.ast.expr_tree(e);
        let first = *tree.start();
        let mut out: Vec<(Vec<Op>, Kind)> = vec![];
        for id in tree {
            let take = |out: &mut Vec<(Vec<Op>, Kind)>, x: &E| std::mem::take(&mut out[(*x - first) as usize]);
            let lowered = match self.ast.expr(id) {
                Expr::Num(n) => (vec![Op::Int(n.as_i64().unwrap_or(0))], Kind::Int),
                Expr::Str(s) => (vec![Op::Text(s.clone())], Kind::Text),
                Expr::Var(v) => match scope.find(&v.text) {
                    Some(Ref::Param(i)) => params[i].clone(),
                    Some(Ref::Bind(i)) => (vec![Op::Arg(i as u32)], scope.binds[i].kind),
                    Some(Ref::Cap(i)) => {
                        let kind = if scope.caps[i].int { Kind::Int } else { Kind::Text };
                        (vec![Op::Cap(i as u32)], kind)
                    }
                    None => (vec![Op::Int(0)], Kind::Int),
                },
                Expr::Has(v) => (vec![Op::Has(scope.cap(&v.text).unwrap_or(0) as u32)], Kind::Bool),
                Expr::Default(v, d) => {
                    let i = scope.cap(&v.text).unwrap_or(0);
                    let kind = if scope.caps.get(i).is_some_and(|c| c.int) { Kind::Int } else { Kind::Text };
                    (vec![Op::Default(i as u32, literal(d))], kind)
                }
                Expr::Call(f, args) if f.text == "len" => {
                    let (mut code, _) = take(&mut out, &args[0]);
                    code.push(Op::Len);
                    (code, Kind::Int)
                }
                Expr::Call(f, args) => {
                    let Some(Def::Fn(i)) = self.names.get(&f.text) else { unreachable!("checked by names") };
                    let ps: Vec<(Vec<Op>, Kind)> = args.iter().map(|a| take(&mut out, a)).collect();
                    let g = &self.fns[*i];
                    self.lower(g.body, Scope { params: g.params, ..NO_SCOPE }, &ps)
                }
                Expr::Group(a) => take(&mut out, a),
                Expr::Neg(a) => {
                    let (mut code, _) = take(&mut out, a);
                    code.push(Op::Neg);
                    (code, Kind::Int)
                }
                Expr::Not(a) => {
                    let (mut code, _) = take(&mut out, a);
                    code.push(Op::Not);
                    (code, Kind::Bool)
                }
                Expr::Chain(c, xs, ops) => {
                    let (mut code, kind) = take(&mut out, &xs[0]);
                    for (i, x) in xs[1..].iter().enumerate() {
                        let (operand, _) = take(&mut out, x);
                        let k = || self.literal(*x).and_then(Num::as_i64).unwrap_or(1);
                        match (c, ops.get(i)) {
                            (Chain::Or, _) => code.extend(operand.into_iter().chain([Op::Or])),
                            (Chain::And, _) => code.extend(operand.into_iter().chain([Op::And])),
                            (_, Some(BinOp::Add)) => code.extend(operand.into_iter().chain([Op::Add])),
                            (_, Some(BinOp::Sub)) => code.extend(operand.into_iter().chain([Op::Sub])),
                            (_, Some(BinOp::Mul)) => code.extend(operand.into_iter().chain([Op::Mul])),
                            (_, Some(BinOp::Div)) => code.push(Op::Div(k())),
                            (_, Some(BinOp::Mod)) => code.push(Op::Mod(k())),
                            (_, None) => {}
                        }
                    }
                    (code, kind)
                }
                Expr::Cmp(op, a, b) => {
                    let ((ca, ka), (cb, kb)) = (take(&mut out, a), take(&mut out, b));
                    let num = matches!(ka, Kind::Num(_)) || matches!(kb, Kind::Num(_));
                    let mut code = compared(ca, num);
                    code.extend(compared(cb, num));
                    code.push(Op::Cmp(*op));
                    (code, Kind::Bool)
                }
                Expr::InRange(a, lo, hi) => {
                    let (ca, ka) = take(&mut out, a);
                    let num = matches!(ka, Kind::Num(_));
                    let mut code = ca;
                    code.extend(compared(take(&mut out, lo).0, num));
                    code.extend(compared(take(&mut out, hi).0, num));
                    code.push(Op::InRange);
                    (code, Kind::Bool)
                }
                Expr::InSet(a, set) => {
                    let (mut code, _) = take(&mut out, a);
                    code.push(Op::InSet(set.iter().map(literal).collect()));
                    (code, Kind::Bool)
                }
                Expr::If(c, a, b) => {
                    let (mut code, _) = take(&mut out, c);
                    let (ca, kind) = take(&mut out, a);
                    code.extend(ca);
                    code.extend(take(&mut out, b).0);
                    code.push(Op::Select);
                    (code, kind)
                }
            };
            out.push(lowered);
        }
        out.pop().unwrap_or((vec![Op::Int(0)], Kind::Int))
    }
}

/// A value of a constant expression.
#[derive(Debug, Clone, Copy)]
enum Cv<'s> {
    Int(i128),
    Bool(bool),
    Text(&'s str),
}

/// An operand of a comparison with a compared-only number: a literal is
/// compared by value with it (§6.6).
fn compared(code: Vec<Op>, num: bool) -> Vec<Op> {
    match (num, code.as_slice()) {
        (true, [Op::Int(n)]) => vec![Op::Lit(n.to_string())],
        _ => code,
    }
}

fn literal(l: &Lit) -> Literal {
    match l {
        Lit::Num(n) => Literal::Num(Number::new(n.text())),
        Lit::Str(s) => Literal::Text(s.clone()),
    }
}

fn scale((lo, hi): Iv, k: i128) -> Iv {
    let (a, b) = (lo.saturating_mul(k), hi.saturating_mul(k));
    (a.min(b), a.max(b))
}

fn check64(iv: Iv, pos: usize) -> R<()> {
    match fits64(iv) {
        true => Ok(()),
        false => invalid(pos, format!("an integer expression may leave 64 bits: {}..{}", iv.0, iv.1)),
    }
}

fn want(got: Kind, want: Kind, what: &str, pos: usize) -> R<Kind> {
    match got == want {
        true => Ok(want),
        false => invalid(pos, format!("{what} takes {}, not {}", kind_name(want), kind_name(got))),
    }
}

fn kind_name(k: Kind) -> &'static str {
    match k {
        Kind::Int => "an integer",
        Kind::Text => "a text",
        Kind::Bytes => "bytes",
        Kind::Bool => "a condition",
        Kind::Num(NumType::Int) => "an Int",
        Kind::Num(NumType::UInt64) => "a UInt64",
        Kind::Num(NumType::Decimal) => "a Decimal",
        Kind::Num(NumType::Float32) => "a Float32",
        Kind::Num(NumType::Float64) => "a Float64",
    }
}

/// Whether a literal compared with a number of type `t` is one the type holds exactly (§6.6).
fn float_exact(t: NumType, n: &Num) -> bool {
    match (t.exact(), n.value()) {
        (None, _) => true,
        (Some(max), Some(v)) => -max <= v && v <= max,
        (Some(_), None) => false,
    }
}

/// What a binder name binds an argument of this type to (§4.2, §6.1).
fn bind_kind(arg: &Arg) -> Option<(Kind, Option<Iv>, ArgKind)> {
    let Arg::Prelude(name) = arg else { return None };
    let int = |lo: i128, hi: i128| Some((Kind::Int, Some((lo, hi)), ArgKind::Int));
    let num = |t| Some((Kind::Num(t), None, if NumType::float(t) { ArgKind::Float } else { ArgKind::Exact }));
    match name.as_str() {
        "String" => Some((Kind::Text, None, ArgKind::Text)),
        "Bytes" => Some((Kind::Bytes, None, ArgKind::Bytes)),
        "Int8" => int(-128, 127),
        "Int16" => int(-32768, 32767),
        "Int32" => int(i32::MIN.into(), i32::MAX.into()),
        "Int64" => int(i64::MIN.into(), i64::MAX.into()),
        "UInt8" => int(0, 255),
        "UInt16" => int(0, 65535),
        "UInt32" => int(0, u32::MAX.into()),
        "Int" => num(NumType::Int),
        "UInt64" => num(NumType::UInt64),
        "Decimal" => num(NumType::Decimal),
        "Float32" => num(NumType::Float32),
        "Float64" => num(NumType::Float64),
        _ => None,
    }
}

fn test_expr(t: &SynTest) -> Option<E> {
    match t {
        SynTest::Expr(e) => Some(*e),
        SynTest::Is(..) => None,
    }
}

fn min_opt(a: Option<u64>, b: Option<u64>) -> Option<u64> {
    match (a, b) {
        (Some(x), Some(y)) => Some(x.min(y)),
        (x, y) => x.or(y),
    }
}

/// The tightest `len(c) <= n`, written in exactly this form, on a capture
/// `c` that is the whole of `body` (§9.2).
fn len_limit(ast: &Ast, body: P, conds: impl Iterator<Item = E>) -> Option<u64> {
    // Exactly `{c: …}`, not in parentheses.
    let Pat::Cap { name, .. } = ast.pat(body) else { return None };
    conds
        .filter_map(|e| match ast.expr(e) {
            Expr::Cmp(CmpOp::Le, a, n) => match (ast.expr(*a), ast.expr(*n)) {
                (Expr::Call(f, args), Expr::Num(n)) if f.text == "len" && !n.neg => match args.as_slice() {
                    [x] => match ast.expr(*x) {
                        Expr::Var(v) if v.text == name.text => Some(n.digits.parse::<u64>().unwrap_or(u64::MAX)),
                        _ => None,
                    },
                    _ => None,
                },
                _ => None,
            },
            _ => None,
        })
        .min()
}

/// A range's ends: one character each, both digits, lowercase or uppercase
/// letters, or outside ASCII, and in order (§5.1).
fn range_chars(a: &str, b: &str, pos: usize) -> R<(char, char)> {
    let (a, b) = (one_char(a, pos)?, one_char(b, pos)?);
    let kind = |c: char| match c {
        '0'..='9' => 0,
        'a'..='z' => 1,
        'A'..='Z' => 2,
        c if !c.is_ascii() => 3,
        _ => 4,
    };
    if kind(a) != kind(b) || kind(a) == 4 {
        return invalid(pos, format!("the range {a:?}..{b:?} mixes kinds of characters"));
    }
    if a > b {
        return invalid(pos, format!("the range {a:?}..{b:?} is empty"));
    }
    Ok((a, b))
}

/// A string that is exactly one character.
fn one_char(s: &str, pos: usize) -> R<char> {
    let mut cs = s.chars();
    match (cs.next(), cs.next()) {
        (Some(c), None) => Ok(c),
        _ => invalid(pos, format!("{} is not one character", crate::quote(s))),
    }
}

fn digits_only(ranges: &[(u32, u32)]) -> bool {
    ranges.iter().all(|&(lo, hi)| (48..=57).contains(&lo) && (48..=57).contains(&hi))
}

/// Nesting over 128 (§7.5): an error of the size step.
fn nesting(depth: u64, pos: usize) -> R<()> {
    match depth > MAX_NESTING {
        true => too_large(pos, format!("nested more than {MAX_NESTING} levels deep after inlining")),
        false => Ok(()),
    }
}

/// A text for a message: quoted as messages quote text.
fn show(text: &str) -> String {
    format!("\"{}\"", crate::quote(text))
}
