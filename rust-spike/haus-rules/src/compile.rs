//! Compiling a rules file: the load checks of the draft's "Compiling a schema
//! with rules" (scope and kinds, size, intervals, patterns), and checking a value.

use std::collections::{HashMap, HashSet};

use crate::ast::*;
use crate::eval::{CapLoc, Env, RExpr, Val, digits, eval};
use crate::parser::{MAX_NESTING, parse};
use crate::pattern::{Automaton, Builder, Class, Glu};
use crate::{Code, Error, Rejected};

pub const MAX_POSITIONS: u64 = 1024;
pub const MAX_POSITIONS_TRACKED: u64 = 256;
pub const MAX_COUNT: u32 = 255;
pub const MAX_CAPTURES: u64 = 32;
pub const MAX_DIGITS: u64 = 18;
pub const MAX_NODES: u64 = 4096;
/// Nodes of a pattern after expanding counts and inlining: not in the draft (see the report).
pub const MAX_EXPANDED: u64 = 1 << 16;
pub const MAX_EXAMPLES: usize = 64;
/// The string limit of core §7: the bound of `len` for the 64-bit check.
const MAX_STRING: i128 = 16 * 1024 * 1024;

type Iv = (i128, i128);

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
enum Kind {
    Int,
    Text,
    Bool,
}

/// A capture visible to conditions.
#[derive(Clone, Debug)]
struct CapVar {
    name: String,
    int: bool,
    absent: bool,
    iv: Iv,
}

/// A function's node count after inlining: `c + Σ k[i] × size(argument i)`.
#[derive(Clone, Debug, Default)]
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

/// Nesting after inlining, as a function of the arguments' own depths:
/// `max(c, d[i] + depth of argument i)` over the parameters the body uses
/// (`d[i]` is the level a parameter stands at; None when it is unused).
#[derive(Clone, Debug)]
struct Depth {
    c: u64,
    d: Vec<Option<u64>>,
}

impl Depth {
    fn constant(c: u64, n: usize) -> Depth {
        Depth { c, d: vec![None; n] }
    }

    fn param(i: usize, n: usize) -> Depth {
        let mut d = Depth::constant(0, n);
        d.d[i] = Some(0);
        d
    }

    fn max(self, o: &Depth) -> Depth {
        let d = self.d.iter().zip(&o.d).map(|(a, b)| (*a).max(*b)).collect();
        Depth { c: self.c.max(o.c), d }
    }

    /// `s` levels further down.
    fn below(self, s: u64) -> Depth {
        Depth { c: self.c.saturating_add(s), d: self.d.iter().map(|d| d.map(|d| d.saturating_add(s))).collect() }
    }

    /// The nesting of the body alone, each parameter a leaf.
    fn alone(&self) -> u64 {
        self.d.iter().flatten().fold(self.c, |m, &d| m.max(d))
    }
}

#[derive(Debug)]
pub struct FnInfo {
    pub body: RExpr,
    name: String,
    arity: usize,
    size: Affine,
    /// Its body's nesting after inlining, as a function of its arguments' depths.
    nest: Depth,
    callees: Vec<usize>,
    used: bool,
    line: Line,
}

/// What is known about a pattern without expanding it.
#[derive(Clone, Copy, Debug)]
struct Stats {
    positions: u64,
    nodes: u64,
    captures: u64,
    tracked: bool,
    digits: bool,
    min: u64,
    max: Option<u64>,
    /// The longest text, also counting `len(c) <= n` of a named pattern's whole capture.
    bound: Option<u64>,
    cond_nodes: u64,
}

#[derive(Debug)]
struct PatInfo {
    body: Pat,
    caps: Vec<CapVar>,
    conds: Vec<(RExpr, Option<String>)>,
    stats: Stats,
    own_nodes: u64,
    bound: Option<u64>,
    /// Its nesting after inlining, for the levels below a reference to it.
    nest: u64,
}

/// A check after matching, in post-order: a capture's range, or a named pattern's conditions.
#[derive(Debug)]
enum Check {
    Range { slot: usize, lo: i64, hi: i64 },
    Conds { slot: usize, pat: usize, table: Vec<CapLoc> },
}

#[derive(Debug)]
struct Matcher {
    auto: Automaton,
    checks: Vec<Check>,
    /// Length first: a longer text is rejected before matching ("longer than N characters").
    bound: Option<u64>,
}

#[derive(Debug)]
enum Test {
    Is(usize, Matcher),
    Expr(RExpr),
}

#[derive(Debug)]
struct Clause {
    conds: Vec<(Test, Option<String>)>,
    table: Vec<CapLoc>,
}

/// A tag clause: its pattern, checked as an `is` without length first (§4.3).
#[derive(Debug)]
struct TagClause {
    matcher: Matcher,
    otherwise: Option<String>,
}

/// A type of the file; one without a rule has neither clauses nor a tag clause.
#[derive(Debug, Default)]
struct RuleType {
    tag: Option<TagClause>,
    /// The compiled clause of each case that has one.
    clauses: HashMap<String, Clause>,
}

/// A compiled rules file.
#[derive(Debug)]
pub struct Rules {
    fns: Vec<FnInfo>,
    pats: Vec<PatInfo>,
    types: HashMap<String, RuleType>,
}

fn invalid<T>(line: Line, m: impl AsRef<str>) -> Result<T, Error> {
    Err(Error::new(Code::Invalid, line, m.as_ref()))
}

fn too_large<T>(line: Line, m: impl AsRef<str>) -> Result<T, Error> {
    Err(Error::new(Code::TooLarge, line, m.as_ref()))
}

fn sum_opt(a: Option<u64>, b: Option<u64>) -> Option<u64> {
    Some(a?.saturating_add(b?))
}

impl Rules {
    pub fn compile(src: &str) -> Result<Rules, Error> {
        let mut c = Compiler::default();
        let items = parse(src)?;
        definition_names_as_names(&items)?;
        for item in items {
            match item {
                // Imports are resolved by a schema binding, never by a rules file alone.
                Item::Import(_) => {}
                Item::Fn(f) => c.def_fn(f)?,
                Item::Pattern(p) => c.def_pattern(p)?,
                Item::Class(k) => c.def_class(k)?,
                Item::Type(t) => c.def_type(t)?,
            }
        }
        match c.fns.iter().find(|f| !f.used) {
            Some(f) => invalid(f.line, format!("the function {} is not called by any rule", f.name)),
            None => Ok(Rules { fns: c.fns, pats: c.pats, types: c.types }),
        }
    }

    pub fn has_type(&self, name: &str) -> bool {
        self.types.contains_key(name)
    }

    /// Checks `Type("text")`, the value of the case whose tag is the type's name,
    /// with one `String` argument (Appendix A): the type's tag clause, which
    /// rejects it as it has a payload, then that case's clause. The value's shape
    /// is not checked: a type without a rule, or without a clause for the case,
    /// accepts it.
    pub fn check(&self, type_name: &str, text: &str) -> Result<(), Rejected> {
        let ty = self.rule_type(type_name)?;
        let reject = |message: String| Rejected { type_name: type_name.to_string(), message };
        if let Some(tag) = &ty.tag {
            return Err(reject(message(&tag.otherwise, NO_MATCH)));
        }
        match ty.clauses.get(type_name) {
            Some(clause) => self.check_clause(clause, &[text]).map_err(reject),
            None => Ok(()),
        }
    }

    /// Checks the value without payload whose tag is `tag` (Appendix A, `@TYPE`):
    /// the type's tag clause only, as an `is` without length first (§4.3, §9.1).
    /// A type without a tag clause accepts it.
    pub fn check_tag(&self, type_name: &str, tag: &str) -> Result<(), Rejected> {
        let ty = self.rule_type(type_name)?;
        let reject = |message: String| Rejected { type_name: type_name.to_string(), message };
        match &ty.tag {
            Some(clause) => {
                self.check_is(&clause.matcher, tag, &clause.otherwise, &[], &mut Vec::new()).map_err(reject)
            }
            None => Ok(()),
        }
    }

    fn rule_type(&self, type_name: &str) -> Result<&RuleType, Rejected> {
        self.types.get(type_name).ok_or_else(|| Rejected {
            type_name: type_name.to_string(),
            message: "not a type of these rules".to_string(),
        })
    }

    /// A case clause's conditions in source order (§9.1); the message of the first that fails.
    fn check_clause(&self, clause: &Clause, args: &[&str]) -> Result<(), String> {
        let mut runs = Vec::new();
        for (test, msg) in &clause.conds {
            match test {
                Test::Is(arg, m) => self.check_is(m, args[*arg], msg, args, &mut runs)?,
                Test::Expr(e) => {
                    let env = Env { fns: &self.fns, args, runs: &runs, table: &clause.table, params: &[] };
                    if eval(e, &env) != Val::Bool(true) {
                        return Err(message(msg, NOT_HOLDING));
                    }
                }
            }
        }
        Ok(())
    }

    /// `s is p` (§9.2): length first, the match, then post-order; `msg` is the
    /// condition's `otherwise` (a tag clause's, for a tag). The run is added to `runs`.
    fn check_is<'a>(
        &self,
        m: &Matcher,
        s: &'a str,
        msg: &Option<String>,
        args: &[&str],
        runs: &mut Vec<(&'a str, Vec<usize>)>,
    ) -> Result<(), String> {
        if let Some(b) = m.bound.filter(|&b| too_long(s, b)) {
            return Err(format!("longer than {b} characters"));
        }
        let offsets = m.auto.run(s).ok_or_else(|| message(msg, NO_MATCH))?;
        runs.push((s, offsets));
        self.post_order(m, args, runs).map_err(|failed| match failed {
            // Without a message of its own, the `is` condition's, else the fixed text.
            Failed::Range => message(msg, OUT_OF_RANGE),
            Failed::Cond(Some(own)) => own.clone(),
            Failed::Cond(None) => message(msg, NOT_HOLDING),
        })
    }

    /// The ranges and named patterns' conditions of the last run, innermost first.
    fn post_order<'a>(&'a self, m: &'a Matcher, args: &[&str], runs: &[(&str, Vec<usize>)]) -> Result<(), Failed<'a>> {
        let (text, offsets) = runs.last().unwrap();
        let took_part = |slot: usize| offsets[2 * slot] != crate::pattern::NONE;
        for check in &m.checks {
            match check {
                Check::Range { slot, lo, hi } if took_part(*slot) => {
                    let v = digits(&text[offsets[2 * slot]..offsets[2 * slot + 1]]);
                    if v < *lo || v > *hi {
                        return Err(Failed::Range);
                    }
                }
                Check::Conds { slot, pat, table } if took_part(*slot) => {
                    let env = Env { fns: &self.fns, args, runs, table, params: &[] };
                    if let Some((_, msg)) = self.pats[*pat].conds.iter().find(|(e, _)| eval(e, &env) != Val::Bool(true))
                    {
                        return Err(Failed::Cond(msg));
                    }
                }
                _ => {}
            }
        }
        Ok(())
    }
}

/// The fixed texts of a condition without `otherwise` (and of length first, above).
const NO_MATCH: &str = "does not match";
const OUT_OF_RANGE: &str = "a capture is out of its range";
const NOT_HOLDING: &str = "a condition does not hold";

/// A failure's message: the condition's `otherwise`, else the fixed text.
fn message(otherwise: &Option<String>, fixed: &str) -> String {
    otherwise.clone().unwrap_or_else(|| fixed.to_string())
}

/// What failed after a match: a capture's range, or a named pattern's condition (with its message).
enum Failed<'a> {
    Range,
    Cond(&'a Option<String>),
}

/// Whether `s` has more than `bound` code points, counting at most `bound + 1`.
fn too_long(s: &str, bound: u64) -> bool {
    s.len() as u64 > bound && s.chars().take(bound as usize + 1).count() as u64 > bound
}

#[derive(Default)]
struct Compiler {
    fns: Vec<FnInfo>,
    pats: Vec<PatInfo>,
    classes: Vec<Class>,
    names: HashMap<String, Def>,
    types: HashMap<String, RuleType>,
    kinds: HashMap<(usize, Vec<Kind>), Kind>,
}

#[derive(Clone, Copy)]
enum Def {
    Fn(usize),
    Pat(usize),
    Class(usize),
}

/// What names an expression may use.
struct Scope<'a> {
    args: &'a [(String, usize)],
    caps: &'a [CapVar],
    params: &'a [String],
}

/// A condition of a case clause after scope and kinds.
enum Resolved<'t> {
    /// `s is p`: the bound argument and the pattern.
    Is(usize, &'t Pat),
    Expr(RExpr),
}

/// A case clause after scope and kinds: its captures in order, and its conditions.
struct Scoped<'t> {
    caps: Vec<CapVar>,
    tests: Vec<Resolved<'t>>,
}

/// State while expanding one pattern into an automaton.
struct Expansion {
    m: usize,
    slots: usize,
    checks: Vec<Check>,
}

impl Compiler {
    fn define(&mut self, name: &str, def: Def, line: Line) -> Result<(), Error> {
        match self.names.insert(name.to_string(), def) {
            Some(_) => invalid(line, format!("{name} is defined twice")),
            None => Ok(()),
        }
    }

    // ── definitions ─────────────────────────────────────────────

    fn def_fn(&mut self, f: FnDef) -> Result<(), Error> {
        if let Some(p) = f.params.iter().enumerate().find(|(i, p)| f.params[..*i].contains(p)) {
            return invalid(f.line, format!("the parameter {} is named twice", p.1));
        }
        let mut callees = Vec::new();
        let sc = Scope { args: &[], caps: &[], params: &f.params };
        let body = self.resolve(&f.body, &sc, &mut callees, f.line)?;
        let nest = self.depth(&f.body, &f.params);
        nesting(nest.alone().max(u64::from(f.depth)), f.line)?;
        let size = self.affine(&body, f.params.len());
        self.define(&f.name, Def::Fn(self.fns.len()), f.line)?;
        let info = FnInfo { body, name: f.name, arity: f.params.len(), size, nest, callees, used: false, line: f.line };
        self.fns.push(info);
        Ok(())
    }

    fn def_pattern(&mut self, p: PatDef) -> Result<(), Error> {
        // Scope and kinds.
        let mut caps = Vec::new();
        self.scope_pattern(&p.body, false, &[], &mut caps, p.line)?;
        mark_absent(&p.body, &mut caps);
        let mut conds = Vec::new();
        for c in &p.conds {
            let Test_::Expr(e) = test_of(c) else {
                return invalid(c.line, "`is` is written in a clause, on a bound argument");
            };
            let e = self.rule_expr(e, &Scope { args: &[], caps: &caps, params: &[] }, c.line)?;
            conds.push((e, c.otherwise.clone()));
        }
        // Size.
        let stats = self.stats(&p.body);
        let nest = self.nest(p.depth, &p.refs, range_ends(&p.body).into_iter().chain(p.conds.iter().flat_map(roots)));
        nesting(nest, p.line)?;
        // As if used alone (`s is p`): its own marker counts when it has conditions.
        let alone = Stats { captures: stats.captures.saturating_add(u64::from(!conds.is_empty())), ..stats };
        self.check_limits(&p.body, &alone, !conds.is_empty(), p.line)?;
        let own_nodes = conds.iter().fold(0u64, |n, (e, _)| n.saturating_add(self.affine(e, 0).c));
        if own_nodes.saturating_add(stats.cond_nodes) > MAX_NODES {
            return too_large(p.line, format!("the conditions of {} have more than {MAX_NODES} nodes", p.name));
        }
        // Intervals.
        for (e, _) in &conds {
            self.interval(e, &caps, &[], p.line)?;
        }
        let exprs = p.conds.iter().filter_map(|c| match &c.test {
            crate::ast::Test::Expr(e) => Some(e),
            crate::ast::Test::Is(..) => None,
        });
        let bound = len_bound(&p.body, exprs, stats.bound);
        // Patterns.
        self.automaton(&p.body, 0, &mut Vec::new(), p.line)?;
        self.define(&p.name, Def::Pat(self.pats.len()), p.line)?;
        self.pats.push(PatInfo { body: p.body, caps, conds, stats, own_nodes, bound, nest });
        Ok(())
    }

    /// `chars name = …`: a set of code points, one position wherever it is used.
    fn def_class(&mut self, k: ClassDef) -> Result<(), Error> {
        let mut ranges = Vec::new();
        for item in &k.items {
            match item {
                ClassItem::Char(c) => {
                    let c = one_char(c, k.line)? as u32;
                    ranges.push((c, c));
                }
                ClassItem::Range(lo, hi) => {
                    let (lo, hi) = range_chars(lo, hi, k.line)?;
                    ranges.push((lo as u32, hi as u32));
                }
                ClassItem::Class(name) => match (builtin_class(name), self.names.get(name)) {
                    (Some(c), _) => ranges.extend(c.ranges().iter().copied()),
                    (None, Some(Def::Class(j))) => ranges.extend(self.classes[*j].ranges().iter().copied()),
                    _ => return invalid(k.line, format!("no character set {name} is defined before")),
                },
            }
        }
        self.define(&k.name, Def::Class(self.classes.len()), k.line)?;
        self.classes.push(Class::from_ranges(ranges));
        Ok(())
    }

    fn def_type(&mut self, t: TypeDef) -> Result<(), Error> {
        if self.types.contains_key(&t.name) {
            return invalid(t.line, format!("the type {} is defined twice", t.name));
        }
        if t.by.is_none() {
            // No rule: shape only, every value of it passes.
            self.types.insert(t.name, RuleType::default());
            return Ok(());
        }
        // The steps of §8.2, each over the whole definition before the next.
        // 1. Place.
        let Shape::Variant(variant) = &t.shape else {
            return invalid(t.line, "a rule is written only on a variant type");
        };
        if !t.params.is_empty() {
            return invalid(t.line, "a rule on a type with parameters");
        }
        if t.clauses.is_empty() && t.tag_clauses.is_empty() {
            return invalid(t.line, "`by` with no clause");
        }
        for ok in [true, false] {
            if !t.examples.iter().any(|e| e.ok == ok) {
                return invalid(t.line, format!("{} has no `{}` example", t.name, if ok { "ok" } else { "bad" }));
            }
        }
        if let Some(second) = t.tag_clauses.get(1) {
            return invalid(second.line, "a second tag clause");
        }
        let mut bound = Vec::new();
        for (k, c) in t.clauses.iter().enumerate() {
            let Some(case) = variant.cases.iter().find(|case| case.tag == c.binder.tag) else {
                return invalid(c.line, format!("{} has no case {}", t.name, c.binder.tag));
            };
            if t.clauses[..k].iter().any(|o| o.binder.tag == c.binder.tag) {
                return invalid(c.line, format!("a second clause for {}", c.binder.tag));
            }
            bound.push(bind(&c.binder, &case.args, c.line)?);
        }
        let tag = t.tag_clauses.first().map(|c| (tag_pattern(c), c));
        // 2. Scope and kinds.
        let scoped: Vec<Scoped> = t
            .clauses
            .iter()
            .zip(&bound)
            .map(|(c, args)| self.scope_clause(args, &c.conds))
            .collect::<Result<_, _>>()?;
        if let Some((pat, c)) = tag {
            // Its captures are checked after the match, and seen by no condition.
            self.scope_pattern(pat, false, &[], &mut Vec::new(), c.line)?;
        }
        // 3. Size.
        let conds = t.clauses.iter().flat_map(|c| &c.conds).chain(&t.tag_clauses);
        nesting(self.nest(t.depth, &t.refs, conds.flat_map(roots)), t.line)?;
        for (s, c) in scoped.iter().zip(&t.clauses) {
            self.size_clause(s, c.line)?;
        }
        if let Some((pat, c)) = tag {
            // A tag clause's nodes are those of the named patterns its pattern uses (§7.4).
            let stats = self.stats(pat);
            self.check_limits(pat, &stats, false, c.line)?;
            if stats.cond_nodes > MAX_NODES {
                return too_large(c.line, format!("the tag clause's conditions have more than {MAX_NODES} nodes"));
            }
        }
        if t.examples.iter().filter(|e| e.ok).count().max(t.examples.iter().filter(|e| !e.ok).count()) > MAX_EXAMPLES {
            return too_large(t.line, format!("more than {MAX_EXAMPLES} examples of one kind"));
        }
        // 4. Intervals.
        for (s, c) in scoped.iter().zip(&t.clauses) {
            for test in &s.tests {
                if let Resolved::Expr(e) = test {
                    self.interval(e, &s.caps, &[], c.line)?;
                }
            }
        }
        // 5. Patterns.
        let mut clauses = HashMap::new();
        for (s, c) in scoped.into_iter().zip(&t.clauses) {
            clauses.insert(c.binder.tag.clone(), self.compile_clause(s, &c.conds)?);
        }
        let tag = tag.map(|(pat, c)| self.tag_clause(pat, c)).transpose()?;
        // 6. Examples.
        if let Some(ex) = t.examples.iter().find(|ex| !fits(variant, &ex.value)) {
            return invalid(ex.line, format!("the example is not a value of {}", t.name));
        }
        self.types.insert(t.name, RuleType { tag, clauses });
        Ok(())
    }

    /// A tag clause's automaton: unambiguous, and accepting only tags (§4.3).
    fn tag_clause(&self, pat: &Pat, c: &Cond) -> Result<TagClause, Error> {
        let (auto, checks) = self.automaton(pat, 0, &mut Vec::new(), c.line)?;
        if !auto.accepts_only_tags() {
            return invalid(c.line, "the tag pattern accepts a text that is not a tag");
        }
        // No length first: the tag is checked as `s is pattern` is, without it.
        Ok(TagClause { matcher: Matcher { auto, checks, bound: None }, otherwise: c.otherwise.clone() })
    }

    /// Step 2 for a case clause, in source order: an `is` brings its captures into scope.
    fn scope_clause<'t>(&mut self, args: &[(String, usize)], conds: &'t [Cond]) -> Result<Scoped<'t>, Error> {
        let mut caps: Vec<CapVar> = Vec::new();
        let mut tests = Vec::new();
        for c in conds {
            match test_of(c) {
                Test_::Is(name, pat) => {
                    let Some(&(_, arg)) = args.iter().find(|a| &a.0 == name) else {
                        return invalid(c.line, format!("{name} is not a bound String argument"));
                    };
                    let taken: Vec<&str> =
                        args.iter().map(|a| a.0.as_str()).chain(caps.iter().map(|c| c.name.as_str())).collect();
                    let mut own = Vec::new();
                    self.scope_pattern(pat, false, &taken, &mut own, c.line)?;
                    mark_absent(pat, &mut own);
                    tests.push(Resolved::Is(arg, pat));
                    caps.extend(own);
                }
                Test_::Expr(e) => {
                    let e = self.rule_expr(e, &Scope { args, caps: &caps, params: &[] }, c.line)?;
                    tests.push(Resolved::Expr(e));
                }
            }
        }
        Ok(Scoped { caps, tests })
    }

    /// Step 3 for a case clause: each pattern's limits, and the nodes of its conditions.
    fn size_clause(&self, s: &Scoped, line: Line) -> Result<(), Error> {
        let mut nodes = 0u64;
        for test in &s.tests {
            nodes = nodes.saturating_add(match test {
                Resolved::Is(_, pat) => {
                    let stats = self.stats(pat);
                    self.check_limits(pat, &stats, false, line)?;
                    stats.cond_nodes
                }
                Resolved::Expr(e) => self.affine(e, 0).c,
            });
        }
        if nodes > MAX_NODES {
            return too_large(line, format!("the clause's conditions have more than {MAX_NODES} nodes"));
        }
        Ok(())
    }

    /// Step 5 for a case clause: each `is`'s automaton, and the clause as checked.
    fn compile_clause(&self, s: Scoped, conds: &[Cond]) -> Result<Clause, Error> {
        let mut table = Vec::new();
        let mut out = Vec::new();
        let mut m = 0;
        for (test, c) in s.tests.into_iter().zip(conds) {
            let test = match test {
                Resolved::Is(arg, pat) => {
                    let (auto, checks) = self.automaton(pat, m, &mut table, c.line)?;
                    m += 1;
                    Test::Is(arg, Matcher { auto, checks, bound: self.stats(pat).bound })
                }
                Resolved::Expr(e) => Test::Expr(e),
            };
            out.push((test, c.otherwise.clone()));
        }
        let out = clause_bound(out, conds);
        for (loc, var) in table.iter_mut().zip(&s.caps) {
            loc.int = var.int;
        }
        Ok(Clause { conds: out, table })
    }

    // ── scope and kinds ─────────────────────────────────────────

    /// Checks a pattern's names, captures and ranges; collects its own captures in order.
    fn scope_pattern(
        &mut self,
        p: &Pat,
        in_rep: bool,
        taken: &[&str],
        caps: &mut Vec<CapVar>,
        line: Line,
    ) -> Result<(), Error> {
        match p {
            Pat::Lit(_) | Pat::Class(_) => Ok(()),
            Pat::Range(a, b) => range_chars(a, b, line).map(|_| ()),
            Pat::Seq(ps) | Pat::Alt(ps) => ps.iter().try_for_each(|q| self.scope_pattern(q, in_rep, taken, caps, line)),
            Pat::Opt(q) => self.scope_pattern(q, in_rep, taken, caps, line),
            Pat::Rep(q, min, max) => {
                if max.is_some_and(|m| m < *min) {
                    return invalid(line, "a count whose upper end is below its lower end");
                }
                self.scope_pattern(q, true, taken, caps, line)
            }
            Pat::Cap(c) => {
                if in_rep {
                    return invalid(line, format!("the capture {} is inside a repetition", c.name));
                }
                if taken.contains(&c.name.as_str()) || caps.iter().any(|v| v.name == c.name) {
                    return invalid(line, format!("{} is bound twice", c.name));
                }
                // Its body first (pre-order: the capture, then the ones inside it), so
                // every name in it is known before its statistics are computed.
                let at = caps.len();
                caps.push(CapVar { name: c.name.clone(), int: false, absent: false, iv: (0, 0) });
                self.scope_pattern(&c.body, in_rep, taken, caps, line)?;
                // An integer capture exactly when written with `in a..b`.
                let int = c.range.is_some();
                let iv = match &c.range {
                    Some((lo, hi)) => {
                        let s = self.stats(&c.body);
                        if !s.digits || s.min < 1 {
                            return invalid(
                                line,
                                format!("{}: an integer capture accepts only digits, at least one", c.name),
                            );
                        }
                        let iv = (self.constant(lo, line)? as i128, self.constant(hi, line)? as i128);
                        if iv.0 > iv.1 {
                            return invalid(line, format!("the range of {} is empty", c.name));
                        }
                        iv
                    }
                    None => (0, 0),
                };
                caps[at] = CapVar { name: c.name.clone(), int, absent: false, iv };
                Ok(())
            }
            Pat::Ref(name) => match self.names.get(name) {
                Some(Def::Pat(i)) if in_rep && (self.pats[*i].stats.tracked || !self.pats[*i].conds.is_empty()) => {
                    invalid(line, format!("{name} has captures or conditions and is inside a repetition"))
                }
                Some(Def::Pat(_) | Def::Class(_)) => Ok(()),
                _ => invalid(line, format!("no pattern or character set {name} is defined before")),
            },
        }
    }

    /// A range end: a constant integer expression, fitting 64 bits.
    fn constant(&mut self, e: &Expr, line: Line) -> Result<i64, Error> {
        let r = self.rule_expr_kind(e, &Scope { args: &[], caps: &[], params: &[] }, Kind::Int, line)?;
        self.interval(&r, &[], &[], line)?;
        let env = Env { fns: &self.fns, args: &[], runs: &[], table: &[], params: &[] };
        match eval(&r, &env) {
            Val::Int(n) => Ok(n),
            _ => unreachable!(),
        }
    }

    /// A condition of a rule: resolved, its calls marked used, and of kind Bool.
    fn rule_expr(&mut self, e: &Expr, sc: &Scope, line: Line) -> Result<RExpr, Error> {
        self.rule_expr_kind(e, sc, Kind::Bool, line)
    }

    fn rule_expr_kind(&mut self, e: &Expr, sc: &Scope, want: Kind, line: Line) -> Result<RExpr, Error> {
        let mut calls = Vec::new();
        let r = self.resolve(e, sc, &mut calls, line)?;
        calls.into_iter().for_each(|f| self.mark_used(f));
        match self.kind(&r, sc.caps, &[], line)? {
            k if k == want => Ok(r),
            k => invalid(line, format!("expected {want:?}, found {k:?}")),
        }
    }

    fn mark_used(&mut self, f: usize) {
        if !std::mem::replace(&mut self.fns[f].used, true) {
            for g in self.fns[f].callees.clone() {
                self.mark_used(g);
            }
        }
    }

    fn resolve(&self, e: &Expr, sc: &Scope, calls: &mut Vec<usize>, line: Line) -> Result<RExpr, Error> {
        let mut r = |e: &Expr| self.resolve(e, sc, calls, line).map(Box::new);
        let cap = |n: &str| sc.caps.iter().position(|c| c.name == n);
        Ok(match e {
            Expr::Num(n) => RExpr::Int(*n),
            Expr::Str(s) => RExpr::Str(s.clone()),
            Expr::Var(n) => {
                if let Some(i) = sc.params.iter().position(|p| p == n) {
                    RExpr::Param(i)
                } else if let Some(&(_, i)) = sc.args.iter().find(|a| &a.0 == n) {
                    RExpr::Arg(i)
                } else if let Some(i) = cap(n) {
                    RExpr::Cap(i)
                } else {
                    return invalid(line, format!("{n} is not defined here"));
                }
            }
            Expr::Default(n, d) => {
                let Some(i) = cap(n) else { return invalid(line, format!("{n} is not a capture")) };
                RExpr::Default(i, d.clone())
            }
            Expr::Call(f, args) if f == "len" => match args.as_slice() {
                [a] => RExpr::Len(r(a)?),
                _ => return invalid(line, "len takes 1 argument"),
            },
            Expr::Call(f, args) if f == "has" => match args.as_slice() {
                [Expr::Var(n)] => match cap(n) {
                    Some(i) => RExpr::Has(i),
                    None => return invalid(line, format!("{n} is not a capture")),
                },
                [_] => return invalid(line, "has takes a capture"),
                _ => return invalid(line, "has takes 1 argument"),
            },
            Expr::Call(f, args) => {
                let Some(&Def::Fn(i)) = self.names.get(f) else {
                    return invalid(line, format!("no function {f} is defined before"));
                };
                if args.len() != self.fns[i].arity {
                    return invalid(line, format!("{f} takes {} arguments", self.fns[i].arity));
                }
                calls.push(i);
                RExpr::Call(i, args.iter().map(|a| self.resolve(a, sc, calls, line)).collect::<Result<_, _>>()?)
            }
            Expr::Neg(a) => RExpr::Neg(r(a)?),
            Expr::Not(a) => RExpr::Not(r(a)?),
            Expr::Bin(op, a, b) => {
                let ok = match op {
                    BinOp::Add | BinOp::Sub => true,
                    BinOp::Mul => matches!(**a, Expr::Num(_)) || matches!(**b, Expr::Num(_)),
                    BinOp::Div | BinOp::Mod => matches!(**b, Expr::Num(n) if n > 0),
                };
                if !ok {
                    return invalid(line, "`*` takes a literal, `div` and `mod` a positive literal");
                }
                RExpr::Bin(*op, r(a)?, r(b)?)
            }
            Expr::Group(e) => return self.resolve(e, sc, calls, line),
            Expr::Cmp(op, a, b) => RExpr::Cmp(*op, r(a)?, r(b)?),
            Expr::And(a, b) => RExpr::And(r(a)?, r(b)?),
            Expr::Or(a, b) => RExpr::Or(r(a)?, r(b)?),
            Expr::InRange(a, lo, hi) => RExpr::InRange(r(a)?, r(lo)?, r(hi)?),
            Expr::InSet(a, lits) => RExpr::InSet(r(a)?, lits.clone()),
            Expr::If(c, a, b) => RExpr::If(r(c)?, r(a)?, r(b)?),
        })
    }

    /// The kind of `e`; a function's body is checked per call, for its arguments' kinds.
    fn kind(&mut self, e: &RExpr, caps: &[CapVar], params: &[Kind], line: Line) -> Result<Kind, Error> {
        use Kind::*;
        let mut k = |e: &RExpr| self.kind(e, caps, params, line);
        let want = |got: Kind, want: Kind, what: &str| {
            if got == want { Ok(()) } else { invalid(line, format!("{what}: expected {want:?}, found {got:?}")) }
        };
        Ok(match e {
            RExpr::Int(_) => Int,
            RExpr::Str(_) => Text,
            RExpr::Arg(_) => Text,
            RExpr::Param(i) => params[*i],
            RExpr::Cap(i) if caps[*i].absent => {
                return invalid(line, format!("{0} may be absent: write has({0}) or {0} ?? …", caps[*i].name));
            }
            RExpr::Cap(i) => {
                if caps[*i].int {
                    Int
                } else {
                    Text
                }
            }
            RExpr::Has(_) => Bool,
            RExpr::Default(i, d) => match (caps[*i].int, d) {
                (true, Lit::Num(_)) => Int,
                (false, Lit::Str(_)) => Text,
                _ => return invalid(line, format!("the default of {} is of another kind", caps[*i].name)),
            },
            RExpr::Len(a) => {
                want(k(a)?, Text, "len")?;
                Int
            }
            RExpr::Neg(a) => {
                want(k(a)?, Int, "-")?;
                Int
            }
            // The literal of `*`, `div` and `mod` is checked on the syntax, in `resolve`.
            RExpr::Bin(_, a, b) => {
                want(k(a)?, Int, "arithmetic")?;
                want(k(b)?, Int, "arithmetic")?;
                Int
            }
            RExpr::Cmp(op, a, b) => {
                let (x, y) = (k(a)?, k(b)?);
                let ok = x == y && (x == Int || (x == Text && matches!(op, CmpOp::Eq | CmpOp::Ne)));
                if !ok {
                    return invalid(line, format!("cannot compare {x:?} with {y:?} by {op:?}"));
                }
                Bool
            }
            RExpr::InRange(a, lo, hi) => {
                for x in [a, lo, hi] {
                    want(k(x)?, Int, "in ..")?;
                }
                Bool
            }
            RExpr::InSet(a, lits) => {
                let x = k(a)?;
                let ok = lits.iter().all(|l| matches!((x, l), (Int, Lit::Num(_)) | (Text, Lit::Str(_))));
                if !ok {
                    return invalid(line, "a set's literals are of the kind of the value");
                }
                Bool
            }
            RExpr::Not(a) => {
                want(k(a)?, Bool, "not")?;
                Bool
            }
            RExpr::And(a, b) | RExpr::Or(a, b) => {
                want(k(a)?, Bool, "and/or")?;
                want(k(b)?, Bool, "and/or")?;
                Bool
            }
            RExpr::If(c, a, b) => {
                want(k(c)?, Bool, "if")?;
                let (x, y) = (k(a)?, k(b)?);
                if x != y || x == Text {
                    return invalid(line, "if chooses between two integers or two conditions");
                }
                x
            }
            RExpr::Call(f, args) => {
                let kinds = args.iter().map(&mut k).collect::<Result<Vec<_>, _>>()?;
                let key = (*f, kinds);
                if let Some(&r) = self.kinds.get(&key) {
                    return Ok(r);
                }
                let body = self.fns[*f].body.clone();
                let r = self.kind(&body, &[], &key.1, line)?;
                self.kinds.insert(key, r);
                r
            }
        })
    }

    // ── size ────────────────────────────────────────────────────

    /// Nodes after inlining, as an affine function of the parameters' sizes.
    fn affine(&self, e: &RExpr, n: usize) -> Affine {
        let one = |parts: &[&RExpr], extra: u64| {
            parts.iter().fold(Affine::constant(1 + extra, n), |acc, p| acc.plus(&self.affine(p, n)))
        };
        match e {
            RExpr::Param(i) => {
                let mut a = Affine::constant(0, n);
                a.k[*i] = 1;
                a
            }
            // The body with each parameter replaced by its argument; an argument
            // whose parameter the body doesn't use counts once, as written.
            RExpr::Call(f, args) => {
                let g = &self.fns[*f].size;
                args.iter()
                    .zip(&g.k)
                    .fold(Affine::constant(g.c, n), |acc, (a, k)| acc.plus(&self.affine(a, n).times((*k).max(1))))
            }
            RExpr::Int(_) | RExpr::Str(_) | RExpr::Arg(_) | RExpr::Cap(_) | RExpr::Has(_) | RExpr::Default(..) => {
                one(&[], 0)
            }
            RExpr::Len(a) | RExpr::Neg(a) | RExpr::Not(a) => one(&[a], 0),
            RExpr::Bin(_, a, b) | RExpr::Cmp(_, a, b) | RExpr::And(a, b) | RExpr::Or(a, b) => one(&[a, b], 0),
            RExpr::InRange(a, b, c) | RExpr::If(a, b, c) => one(&[a, b, c], 0),
            RExpr::InSet(a, lits) => one(&[a], lits.len() as u64),
        }
    }

    fn stats(&self, p: &Pat) -> Stats {
        let leaf = |n: u64, nodes: u64, digits: bool| Stats {
            positions: n,
            nodes,
            captures: 0,
            tracked: false,
            digits,
            min: n,
            max: Some(n),
            bound: Some(n),
            cond_nodes: 0,
        };
        match p {
            Pat::Lit(cs) => leaf(cs.len() as u64, 1 + cs.len() as u64, cs.iter().all(char::is_ascii_digit)),
            Pat::Range(a, b) => leaf(1, 1, a.chars().chain(b.chars()).all(|c| c.is_ascii_digit())),
            Pat::Class(c) => leaf(1, 1, *c == ClassName::Digit),
            // A sequence and an alternative count 1 besides their parts.
            Pat::Seq(ps) => ps
                .iter()
                .map(|q| self.stats(q))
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
                })
                .map(|s| Stats { nodes: s.nodes.saturating_add(1), ..s })
                .unwrap(),
            Pat::Alt(ps) => ps
                .iter()
                .map(|q| self.stats(q))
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
                })
                .map(|s| Stats { nodes: s.nodes.saturating_add(1), ..s })
                .unwrap(),
            Pat::Opt(q) => Stats { min: 0, nodes: self.stats(q).nodes.saturating_add(1), ..self.stats(q) },
            Pat::Rep(q, lo, hi) => {
                let s = self.stats(q);
                let copies = u64::from(hi.unwrap_or(lo.saturating_add(1)));
                // Exact: `p*0` accepts only the empty text, whatever `p` is.
                let times = |m: Option<u64>| match hi {
                    Some(0) => Some(0),
                    Some(h) => m.map(|m| m.saturating_mul(u64::from(*h))),
                    None => m.filter(|&m| m == 0),
                };
                // One sequence of the copies: `p*n..m` with the last m − n inside nested
                // options, `p*n..` with a star of one more copy.
                let wrappers = match hi {
                    Some(h) => u64::from(h.saturating_sub(*lo)),
                    None => 1,
                };
                Stats {
                    positions: s.positions.saturating_mul(copies),
                    nodes: s.nodes.saturating_mul(copies).saturating_add(wrappers).saturating_add(1),
                    min: s.min.saturating_mul(u64::from(*lo)),
                    max: times(s.max),
                    bound: times(s.bound),
                    cond_nodes: s.cond_nodes.saturating_mul(copies),
                    ..s
                }
            }
            Pat::Cap(c) => {
                let s = self.stats(&c.body);
                Stats { captures: s.captures.saturating_add(1), tracked: true, nodes: s.nodes.saturating_add(1), ..s }
            }
            Pat::Ref(name) => match self.names.get(name) {
                Some(Def::Class(k)) => leaf(1, 1, self.classes[*k].digits_only()),
                Some(Def::Pat(i)) => {
                    let info = &self.pats[*i];
                    let conds = !info.conds.is_empty();
                    Stats {
                        // Inner captures, and one marker for a named pattern with conditions.
                        captures: info.stats.captures.saturating_add(u64::from(conds)),
                        tracked: info.stats.tracked || conds,
                        bound: info.bound,
                        cond_nodes: info.stats.cond_nodes.saturating_add(info.own_nodes),
                        ..info.stats
                    }
                }
                _ => unreachable!("scope is checked first"),
            },
        }
    }

    /// The limits of one pattern (step 4), where it is defined and where it is used.
    fn check_limits(&self, p: &Pat, s: &Stats, own_conds: bool, line: Line) -> Result<(), Error> {
        max_count(p, line)?;
        self.integer_digits(p, line)?;
        let tracked = s.tracked || own_conds;
        let limit = if tracked { MAX_POSITIONS_TRACKED } else { MAX_POSITIONS };
        if s.positions > limit {
            return too_large(line, format!("the pattern has {} positions, more than {limit}", s.positions));
        }
        if s.captures > MAX_CAPTURES {
            return too_large(line, format!("the pattern has more than {MAX_CAPTURES} captures"));
        }
        if s.nodes > MAX_EXPANDED {
            return too_large(line, format!("the pattern expands to more than {MAX_EXPANDED} nodes"));
        }
        Ok(())
    }

    /// Integer captures have at most 18 digits (a step-4 limit).
    fn integer_digits(&self, p: &Pat, line: Line) -> Result<(), Error> {
        match p {
            Pat::Cap(c) => {
                if c.range.is_some() && self.stats(&c.body).max.is_none_or(|m| m > MAX_DIGITS) {
                    return too_large(line, format!("{}: an integer capture has at most {MAX_DIGITS} digits", c.name));
                }
                self.integer_digits(&c.body, line)
            }
            Pat::Seq(ps) | Pat::Alt(ps) => ps.iter().try_for_each(|q| self.integer_digits(q, line)),
            Pat::Opt(q) | Pat::Rep(q, ..) => self.integer_digits(q, line),
            Pat::Lit(_) | Pat::Range(..) | Pat::Class(_) | Pat::Ref(_) => Ok(()),
        }
    }

    /// Nesting after inlining: the source nesting, each reference to a named
    /// pattern one level with the pattern's own nesting below it, and each
    /// expression (at the level it stands) with its calls inlined.
    fn nest<'e>(&self, own: u32, refs: &[(String, u32)], exprs: impl IntoIterator<Item = (&'e Expr, u32)>) -> u64 {
        let refs = refs.iter().filter_map(|(name, at)| match self.names.get(name)? {
            Def::Pat(i) => Some(u64::from(*at) + 1 + self.pats[*i].nest),
            Def::Fn(_) | Def::Class(_) => None,
        });
        let exprs = exprs.into_iter().map(|(e, at)| u64::from(at) + self.depth(e, &[]).alone());
        refs.chain(exprs).fold(u64::from(own), u64::max)
    }

    /// The nesting of an expression after inlining, over the parameters `params`.
    /// A call counts one level, with its body below it and each argument at the
    /// level of its parameter there; an argument whose parameter the body doesn't
    /// use counts at the call, as written (so does any argument of `len`, or of
    /// a name not yet known, which step 3 reports).
    fn depth(&self, e: &Expr, params: &[String]) -> Depth {
        let n = params.len();
        let of = |es: &[&Expr]| es.iter().fold(Depth::constant(0, n), |acc, e| acc.max(&self.depth(e, params)));
        match e {
            Expr::Var(v) => params.iter().position(|p| p == v).map_or(Depth::constant(0, n), |i| Depth::param(i, n)),
            Expr::Num(_) | Expr::Str(_) | Expr::Default(..) => Depth::constant(0, n),
            Expr::Call(f, _) if f == "has" => Depth::constant(0, n),
            Expr::Call(f, args) => {
                let callee = match self.names.get(f) {
                    Some(Def::Fn(i)) => Some(&self.fns[*i].nest),
                    _ => None,
                };
                let at = |i: usize| callee.and_then(|g| g.d.get(i).copied().flatten()).unwrap_or(0);
                let body = Depth::constant(callee.map_or(0, |g| g.c), n);
                args.iter().enumerate().fold(body, |acc, (i, a)| acc.max(&self.depth(a, params).below(at(i)))).below(1)
            }
            Expr::Neg(a) | Expr::Group(a) | Expr::Not(a) => self.depth(a, params).below(1),
            Expr::If(c, a, b) => of(&[c, a, b]).below(1),
            Expr::Bin(_, a, b) | Expr::Cmp(_, a, b) | Expr::And(a, b) | Expr::Or(a, b) => of(&[a, b]),
            Expr::InRange(a, lo, hi) => of(&[a, lo, hi]),
            Expr::InSet(a, _) => self.depth(a, params),
        }
    }

    // ── intervals ───────────────────────────────────────────────

    /// The interval of an integer expression (None for others), every
    /// intermediate within 64 bits. Calls are followed into the body.
    fn interval(&self, e: &RExpr, caps: &[CapVar], params: &[Option<Iv>], line: Line) -> Result<Option<Iv>, Error> {
        let iv = |e: &RExpr| self.interval(e, caps, params, line);
        let ints = |a: &RExpr, b: &RExpr| -> Result<(Iv, Iv), Error> { Ok((iv(a)?.unwrap(), iv(b)?.unwrap())) };
        let r: Option<Iv> = match e {
            RExpr::Int(n) => Some((*n as i128, *n as i128)),
            RExpr::Str(_) | RExpr::Arg(_) | RExpr::Has(_) => None,
            RExpr::Cap(i) => caps[*i].int.then_some(caps[*i].iv),
            RExpr::Param(i) => params[*i],
            RExpr::Default(i, d) => match d {
                Lit::Num(n) => Some((caps[*i].iv.0.min(*n as i128), caps[*i].iv.1.max(*n as i128))),
                Lit::Str(_) => None,
            },
            RExpr::Len(a) => {
                iv(a)?;
                Some((0, MAX_STRING))
            }
            RExpr::Neg(a) => iv(a)?.map(|(lo, hi)| (-hi, -lo)),
            RExpr::Bin(op, a, b) => {
                let ((al, ah), (bl, bh)) = ints(a, b)?;
                Some(match op {
                    BinOp::Add => (al + bl, ah + bh),
                    BinOp::Sub => (al - bh, ah - bl),
                    BinOp::Mul => {
                        let ps = [al * bl, al * bh, ah * bl, ah * bh];
                        (*ps.iter().min().unwrap(), *ps.iter().max().unwrap())
                    }
                    BinOp::Div => (al.div_euclid(bl), ah.div_euclid(bl)),
                    BinOp::Mod => (0, bl - 1),
                })
            }
            RExpr::Cmp(_, a, b) | RExpr::And(a, b) | RExpr::Or(a, b) => {
                iv(a)?;
                iv(b)?;
                None
            }
            RExpr::InRange(a, b, c) => {
                iv(a)?;
                iv(b)?;
                iv(c)?;
                None
            }
            RExpr::InSet(a, _) | RExpr::Not(a) => {
                iv(a)?;
                None
            }
            RExpr::If(c, a, b) => {
                iv(c)?;
                iv(a)?.zip(iv(b)?).map(|(x, y)| (x.0.min(y.0), x.1.max(y.1)))
            }
            RExpr::Call(f, args) => {
                let ps = args.iter().map(&iv).collect::<Result<Vec<_>, _>>()?;
                self.interval(&self.fns[*f].body, &[], &ps, line)?
            }
        };
        match r {
            Some((lo, hi)) if lo < i64::MIN as i128 || hi > i64::MAX as i128 => {
                invalid(line, format!("an integer expression may leave 64 bits: {lo}..{hi}"))
            }
            r => Ok(r),
        }
    }

    // ── patterns ────────────────────────────────────────────────

    /// The position automaton of `p` (unambiguous) and its post-order checks.
    fn automaton(
        &self,
        p: &Pat,
        m: usize,
        table: &mut Vec<CapLoc>,
        line: Line,
    ) -> Result<(Automaton, Vec<Check>), Error> {
        let mut b = Builder::new();
        let mut x = Expansion { m, slots: 0, checks: Vec::new() };
        let top = self.expand(p, &mut b, &mut x, table);
        match b.finish(top, x.slots as u16) {
            Ok(auto) => Ok((auto, x.checks)),
            Err(w) => invalid(line, format!("the pattern is ambiguous: {w:?} has two readings")),
        }
    }

    fn expand(&self, p: &Pat, b: &mut Builder, x: &mut Expansion, table: &mut Vec<CapLoc>) -> Glu {
        match p {
            Pat::Lit(cs) => cs.iter().fold(b.empty(), |g, c| {
                let pos = b.position(Class::from_ranges(vec![(*c as u32, *c as u32)]));
                b.seq(g, pos)
            }),
            Pat::Range(lo, hi) => {
                let (lo, hi) = range_chars(lo, hi, 0).expect("checked in scope");
                b.position(Class::from_ranges(vec![(lo as u32, hi as u32)]))
            }
            Pat::Class(c) => b.position(Class::named(*c)),
            Pat::Seq(ps) => {
                let gs: Vec<Glu> = ps.iter().map(|q| self.expand(q, b, x, table)).collect();
                gs.into_iter().reduce(|g, h| b.seq(g, h)).unwrap()
            }
            Pat::Alt(ps) => {
                let gs: Vec<Glu> = ps.iter().map(|q| self.expand(q, b, x, table)).collect();
                gs.into_iter().reduce(|g, h| b.alt(g, h)).unwrap()
            }
            Pat::Opt(q) => {
                let g = self.expand(q, b, x, table);
                b.opt(g)
            }
            Pat::Rep(q, lo, hi) => self.repeat(q, *lo, *hi, b, x, table),
            Pat::Cap(c) => {
                let slot = x.slots;
                x.slots += 1;
                table.push(CapLoc { m: x.m, slot, int: false });
                let g = self.expand(&c.body, b, x, table);
                if let Some((lo, hi)) = &c.range {
                    let (lo, hi) = (self.constant_value(lo), self.constant_value(hi));
                    x.checks.push(Check::Range { slot, lo, hi });
                }
                b.wrap(g, slot as u16)
            }
            Pat::Ref(name) => {
                let i = match self.names.get(name) {
                    Some(Def::Pat(i)) => i,
                    Some(Def::Class(k)) => return b.position(self.classes[*k].clone()),
                    _ => unreachable!("scope is checked first"),
                };
                let info = &self.pats[*i];
                let mut own = Vec::new();
                let g = self.expand(&info.body, b, x, &mut own);
                for (loc, var) in own.iter_mut().zip(&info.caps) {
                    loc.int = var.int;
                }
                if info.conds.is_empty() {
                    return g;
                }
                let slot = x.slots;
                x.slots += 1;
                x.checks.push(Check::Conds { slot, pat: *i, table: own });
                b.wrap(g, slot as u16)
            }
        }
    }

    /// `p*n..m`: `n` copies and `m − n` nested options; `p*n..`: `n` copies and `p*`.
    fn repeat(
        &self,
        q: &Pat,
        lo: u32,
        hi: Option<u32>,
        b: &mut Builder,
        x: &mut Expansion,
        table: &mut Vec<CapLoc>,
    ) -> Glu {
        let mut g = b.empty();
        for _ in 0..lo {
            let c = self.expand(q, b, x, table);
            g = b.seq(g, c);
        }
        let tail = match hi {
            None => {
                let c = self.expand(q, b, x, table);
                b.star(c)
            }
            Some(h) => (lo..h).fold(b.empty(), |inner, k| {
                let c = self.expand(q, b, x, table);
                let body = if k == lo { c } else { b.seq(c, inner) };
                b.opt(body)
            }),
        };
        b.seq(g, tail)
    }

    /// A range end already checked by [`Compiler::constant`].
    fn constant_value(&self, e: &Expr) -> i64 {
        let r = self.resolve(e, &Scope { args: &[], caps: &[], params: &[] }, &mut Vec::new(), 0).unwrap();
        let env = Env { fns: &self.fns, args: &[], runs: &[], table: &[], params: &[] };
        match eval(&r, &env) {
            Val::Int(n) => n,
            _ => unreachable!(),
        }
    }
}

// ── helpers without state ───────────────────────────────────────

enum Test_<'a> {
    Is(&'a String, &'a Pat),
    Expr(&'a Expr),
}

fn test_of(c: &Cond) -> Test_<'_> {
    match &c.test {
        crate::ast::Test::Is(n, p) => Test_::Is(n, p),
        crate::ast::Test::Expr(e) => Test_::Expr(e),
    }
}

/// The pattern of a tag clause, which the parser reads as `tag is PATTERN`.
fn tag_pattern(c: &Cond) -> &Pat {
    match test_of(c) {
        Test_::Is(_, p) => p,
        Test_::Expr(_) => unreachable!("a tag clause is parsed as an `is`"),
    }
}

/// A condition's expressions, each with the level it stands at: the condition
/// itself at 0, or the range ends of its pattern's captures.
fn roots(c: &Cond) -> Vec<(&Expr, u32)> {
    match test_of(c) {
        Test_::Expr(e) => vec![(e, 0)],
        Test_::Is(_, p) => range_ends(p),
    }
}

/// The range ends of a pattern's captures, at their captures' levels (not
/// those of named patterns it uses: they count in the pattern's own nesting).
fn range_ends(p: &Pat) -> Vec<(&Expr, u32)> {
    match p {
        Pat::Cap(c) => {
            let ends = c.range.iter().flat_map(|(lo, hi)| [(lo, c.level), (hi, c.level)]);
            ends.chain(range_ends(&c.body)).collect()
        }
        Pat::Seq(ps) | Pat::Alt(ps) => ps.iter().flat_map(range_ends).collect(),
        Pat::Opt(q) | Pat::Rep(q, ..) => range_ends(q),
        Pat::Lit(_) | Pat::Range(..) | Pat::Class(_) | Pat::Ref(_) => Vec::new(),
    }
}

/// A range's ends: one character each, both digits, lowercase or uppercase
/// letters, or outside ASCII, and in order.
fn range_chars(a: &str, b: &str, line: Line) -> Result<(char, char), Error> {
    let (a, b) = (one_char(a, line)?, one_char(b, line)?);
    let kind = |c: char| match c {
        '0'..='9' => 0,
        'a'..='z' => 1,
        'A'..='Z' => 2,
        c if !c.is_ascii() => 3,
        _ => 4,
    };
    if kind(a) != kind(b) || kind(a) == 4 {
        return invalid(line, format!("the range {a:?}..{b:?} mixes kinds of characters"));
    }
    if a > b {
        return invalid(line, format!("the range {a:?}..{b:?} is empty"));
    }
    Ok((a, b))
}

/// A string that must be exactly one character (a range's end, an item of a `chars`).
fn one_char(s: &str, line: Line) -> Result<char, Error> {
    let mut cs = s.chars();
    match (cs.next(), cs.next()) {
        (Some(c), None) => Ok(c),
        _ => invalid(line, format!("{s:?} is not one character")),
    }
}

/// Nesting of patterns and expressions over 128: an error of step 4.
fn nesting(depth: u64, line: Line) -> Result<(), Error> {
    if depth > u64::from(MAX_NESTING) {
        return too_large(line, format!("nested more than {MAX_NESTING} levels deep"));
    }
    Ok(())
}

fn max_count(p: &Pat, line: Line) -> Result<(), Error> {
    match p {
        Pat::Rep(q, lo, hi) => {
            if *lo > MAX_COUNT || hi.is_some_and(|h| h > MAX_COUNT) {
                return too_large(line, format!("a count above {MAX_COUNT}"));
            }
            max_count(q, line)
        }
        Pat::Seq(ps) | Pat::Alt(ps) => ps.iter().try_for_each(|q| max_count(q, line)),
        Pat::Opt(q) => max_count(q, line),
        Pat::Cap(c) => max_count(&c.body, line),
        Pat::Lit(_) | Pat::Range(..) | Pat::Class(_) | Pat::Ref(_) => Ok(()),
    }
}

/// The captures every reading passes through (named patterns' captures are their own).
fn must(p: &Pat) -> Vec<&str> {
    match p {
        Pat::Seq(ps) => ps.iter().flat_map(must).collect(),
        Pat::Alt(ps) => {
            let sets: Vec<Vec<&str>> = ps.iter().map(must).collect();
            sets[0].iter().filter(|n| sets.iter().all(|s| s.contains(n))).copied().collect()
        }
        Pat::Rep(q, lo, _) if *lo > 0 => must(q),
        Pat::Cap(c) => std::iter::once(c.name.as_str()).chain(must(&c.body)).collect(),
        _ => Vec::new(),
    }
}

fn mark_absent(p: &Pat, caps: &mut [CapVar]) {
    let present = must(p);
    caps.iter_mut().for_each(|c| c.absent = !present.contains(&c.name.as_str()));
}

/// The tightest condition `len(c) <= n` on a capture `c` that is the whole of
/// `body`: only this bare whole condition, not inside `and`, not `n >= len(c)`,
/// not in parentheses.
fn len_limit<'a>(body: &Pat, conds: impl Iterator<Item = &'a Expr>) -> Option<u64> {
    let Pat::Cap(c) = body else { return None };
    let limits = conds.filter_map(|e| match e {
        Expr::Cmp(CmpOp::Le, a, n) => match (&**a, &**n) {
            (Expr::Call(f, args), Expr::Num(n))
                if f == "len" && matches!(args.as_slice(), [Expr::Var(x)] if *x == c.name) =>
            {
                u64::try_from(*n).ok()
            }
            _ => None,
        },
        _ => None,
    });
    limits.min()
}

/// A pattern's longest text, tightened by a `len` condition on its whole capture.
fn len_bound<'a>(body: &Pat, conds: impl Iterator<Item = &'a Expr>, bound: Option<u64>) -> Option<u64> {
    match (len_limit(body, conds), bound) {
        (Some(n), Some(b)) => Some(n.min(b)),
        (n, b) => n.or(b),
    }
}

/// Length first for a clause: `s is {c: …}` with a clause condition `len(c) <= n`.
fn clause_bound(out: Vec<(Test, Option<String>)>, conds: &[Cond]) -> Vec<(Test, Option<String>)> {
    let exprs: Vec<&Expr> = conds
        .iter()
        .filter_map(|c| match &c.test {
            crate::ast::Test::Expr(e) => Some(e),
            crate::ast::Test::Is(..) => None,
        })
        .collect();
    out.into_iter()
        .zip(conds)
        .map(|((t, msg), c)| match (t, &c.test) {
            (Test::Is(arg, mut m), crate::ast::Test::Is(_, pat)) => {
                m.bound = len_bound(pat, exprs.iter().copied(), m.bound);
                (Test::Is(arg, m), msg)
            }
            (t, _) => (t, msg),
        })
        .collect()
}

/// The bound names of a clause's binder: only `String` arguments in this spike.
fn bind(b: &Binder, types: &[String], line: Line) -> Result<Vec<(String, usize)>, Error> {
    if b.subs.len() != types.len() {
        return invalid(line, format!("{} takes {} arguments", b.tag, types.len()));
    }
    let mut out: Vec<(String, usize)> = Vec::new();
    for (i, (sub, ty)) in b.subs.iter().zip(types).enumerate() {
        match sub {
            Sub::Skip => {}
            Sub::Name(n) if ty != "String" => {
                return invalid(line, format!("{n}: only String arguments are bound in this spike ({ty})"));
            }
            Sub::Name(n) if out.iter().any(|o| &o.0 == n) => return invalid(line, format!("{n} is bound twice")),
            Sub::Name(n) => out.push((n.clone(), i)),
            Sub::Binder(_) => return invalid(line, "nested binders are not supported by this spike"),
        }
    }
    Ok(out)
}

/// Whether an example is a value of the variant's shape (§4.4; never run here):
/// a case's tag with as many arguments, a `String` where the case has one; or,
/// in an open variant, any other tag with any payload (an unknown value). A
/// tag a spread may copy is not known here, and passes.
fn fits(v: &Variant, value: &Value) -> bool {
    let Value::Tag(tag, args) = value else { return false };
    match v.cases.iter().find(|c| c.tag == *tag) {
        Some(c) => {
            c.args.len() == args.len()
                && c.args.iter().zip(args).all(|(ty, a)| ty != "String" || matches!(a, Value::Str(_)))
        }
        None => v.open || v.spread,
    }
}

fn builtin_class(name: &str) -> Option<Class> {
    let c = match name {
        "digit" => ClassName::Digit,
        "upper" => ClassName::Upper,
        "lower" => ClassName::Lower,
        "alpha" => ClassName::Alpha,
        "alnum" => ClassName::Alnum,
        _ => return None,
    };
    Some(Class::named(c))
}

/// Names of character sets, patterns and functions (one namespace) can't name a
/// capture, parameter or binder: `schema-syntax`, like reserved words, checked
/// once the whole file is parsed, against every definition in the file.
fn definition_names_as_names(items: &[Item]) -> Result<(), Error> {
    let defs: HashSet<&str> = items
        .iter()
        .filter_map(|i| match i {
            Item::Fn(f) => Some(f.name.as_str()),
            Item::Pattern(p) => Some(p.name.as_str()),
            Item::Class(k) => Some(k.name.as_str()),
            Item::Type(_) | Item::Import(_) => None,
        })
        .collect();
    let clash = |names: Vec<&str>, line: Line| match names.into_iter().find(|n| defs.contains(n)) {
        Some(n) => Err(Error::new(
            Code::Syntax,
            line,
            &format!("{n} names a definition, so it can't name a capture, parameter or binder"),
        )),
        None => Ok(()),
    };
    for item in items {
        match item {
            Item::Fn(f) => clash(f.params.iter().map(String::as_str).collect(), f.line)?,
            Item::Pattern(p) => {
                clash(capture_names(&p.body), p.line)?;
                cond_captures(&p.conds).into_iter().try_for_each(|(n, l)| clash(n, l))?;
            }
            Item::Class(_) => {}
            Item::Type(t) => {
                for c in &t.clauses {
                    clash(binder_names(&c.binder), c.line)?;
                    cond_captures(&c.conds).into_iter().try_for_each(|(n, l)| clash(n, l))?;
                }
                cond_captures(&t.tag_clauses).into_iter().try_for_each(|(n, l)| clash(n, l))?;
            }
            Item::Import(_) => {}
        }
    }
    Ok(())
}

/// The capture names of each `is` among conditions, with its line.
fn cond_captures(conds: &[Cond]) -> Vec<(Vec<&str>, Line)> {
    conds
        .iter()
        .filter_map(|c| match &c.test {
            crate::ast::Test::Is(_, p) => Some((capture_names(p), c.line)),
            crate::ast::Test::Expr(_) => None,
        })
        .collect()
}

fn capture_names(p: &Pat) -> Vec<&str> {
    match p {
        Pat::Cap(c) => std::iter::once(c.name.as_str()).chain(capture_names(&c.body)).collect(),
        Pat::Seq(ps) | Pat::Alt(ps) => ps.iter().flat_map(capture_names).collect(),
        Pat::Opt(q) | Pat::Rep(q, ..) => capture_names(q),
        Pat::Lit(_) | Pat::Range(..) | Pat::Class(_) | Pat::Ref(_) => Vec::new(),
    }
}

fn binder_names(b: &Binder) -> Vec<&str> {
    b.subs
        .iter()
        .flat_map(|s| match s {
            Sub::Name(n) => vec![n.as_str()],
            Sub::Binder(inner) => binder_names(inner),
            Sub::Skip => Vec::new(),
        })
        .collect()
}
