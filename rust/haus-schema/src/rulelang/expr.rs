//! Expressions of the rule language (spec/rules.md §6): their names, their
//! kinds, and the program they compile to (§7.2).
//!
//! Three passes, each a loop over the nodes of an expression, inner first;
//! a call's body is taken with a list of its own, not on the call stack, so
//! that a chain of functions may be as long as it likes (§7.6):
//!
//! - [`Exprs::resolve`]: what each name stands for, a number; and how many
//!   nodes the expression has as it is written, which is what it costs.
//! - [`Exprs::kind`]: the kinds of §6.1. A function's body is looked at
//!   once, at its first call, whose arguments fix its parameters' kinds.
//! - [`Exprs::value`]: the operations. A call is its body, compiled once for
//!   each distinct call, and equal operations on equal operands are one.

use super::syntax::{Ast, BinOp, Chain, E, Expr, Lit, Name, Num};
use super::{R, invalid};
use crate::cost::{Budget, Over};
use crate::quote;
use haus::rules::{Builder, CmpOp, Op, Operand, Operations, set_operations};
use std::borrow::Cow;
use std::collections::HashMap;

/// The type of a compared-only number (§6.6).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Number {
    Int,
    UInt64,
    Decimal,
    Float32,
    Float64,
}

impl Number {
    /// Whether `n` may be compared with one: a float must hold it exactly,
    /// and only a `Decimal` is compared with a fraction.
    fn takes(self, n: &Num) -> bool {
        match self {
            Number::Decimal => true,
            Number::Int | Number::UInt64 => n.fraction.is_none(),
            Number::Float64 => n.at_most(1 << 53),
            Number::Float32 => n.at_most(1 << 24),
        }
    }
}

/// The kinds of §6.1.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    Int,
    Compared(Number),
    Text,
    Bytes,
    Collection,
    /// A number literal with a fraction.
    Fraction,
    Condition,
}

impl Kind {
    pub fn name(self) -> &'static str {
        match self {
            Kind::Int => "an integer",
            Kind::Text => "a text",
            Kind::Bytes => "bytes",
            Kind::Collection => "a collection",
            Kind::Fraction => "a number with a fraction",
            Kind::Condition => "a condition",
            Kind::Compared(Number::Int) => "an Int",
            Kind::Compared(Number::UInt64) => "a UInt64",
            Kind::Compared(Number::Decimal) => "a Decimal",
            Kind::Compared(Number::Float32) => "a Float32",
            Kind::Compared(Number::Float64) => "a Float64",
        }
    }
}

/// What a name of a condition is: an argument, a capture or a parameter.
#[derive(Debug, Clone, Copy)]
pub struct Slot {
    pub kind: Kind,
    pub capture: bool,
    /// A capture that may be absent (§5.4).
    pub absent: bool,
}

/// The names in scope: the place of each among the slots.
pub type Scope<'a> = HashMap<&'a str, u32>;

/// The ends of an integer's interval (§6.5), wide enough for any one step past 64 bits.
pub type Interval = (i128, i128);

/// The interval of `len`: up to the default text limit (core §7.2).
const LENGTH: Interval = (0, 16 * 1024 * 1024);

fn fits((lo, hi): Interval) -> bool {
    i128::from(i64::MIN) <= lo && hi <= i128::from(i64::MAX)
}

/// A value a program computes with, and what is known of it at load.
#[derive(Debug, Clone, Copy)]
pub struct Value {
    pub operand: Operand,
    /// An integer's interval.
    pub interval: Option<Interval>,
    /// The argument whose characters it is (§7.5).
    pub reads: Option<Reads>,
}

/// An argument that operations on a value read the characters of.
#[derive(Debug, Clone, Copy)]
pub struct Reads {
    pub arg: u32,
    pub source: Source,
}

/// What of an argument a value is.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Source {
    /// A `String`, whole.
    Text,
    /// A text capture of it, whose length the match gives.
    Capture,
    /// An `Int` or a `Decimal`, whose literal is kept.
    Number,
    /// A `UInt64`: at most 20 digits, so comparing it is one operation.
    UInt64,
}

impl Source {
    /// The steps that `op`, of `operations` operations, takes for each of its characters.
    fn steps(self, op: Op, operations: u64) -> u64 {
        match op {
            Op::InSet(..) => operations,
            Op::Compare(..) | Op::InRange(..) => u64::from(self != Source::UInt64),
            Op::Len(_) => u64::from(self == Source::Text),
            _ => 0,
        }
    }
}

impl Value {
    fn of(operand: Operand) -> Value {
        Value { operand, interval: None, reads: None }
    }
}

/// An operation of a program, as its certificate counts it.
struct Step {
    operands: [Option<Operand>; 3],
    /// How many operations it counts as (§7.4).
    operations: u64,
    /// The arguments whose characters it reads, each once, and the steps it
    /// takes for each character (§7.5).
    reads: [Option<(u32, u64)>; 3],
}

/// The operations of a clause, or of the end of a capture's range, while they are found.
#[derive(Default)]
pub struct Code {
    pub ops: Operations,
    steps: Vec<Step>,
    /// Whether a condition needs the operation.
    needed: Vec<bool>,
    /// The first integer that may not fit 64 bits, with its condition's
    /// place: an error of a later step (§8.2).
    pub unfit: Option<(usize, String)>,
}

impl Code {
    /// The operation `op`, on the values `on`.
    fn op(&mut self, op: Op, on: &[Value], interval: Option<Interval>) -> Operand {
        self.count(op, on, 1, interval)
    }

    /// The operation `op`, which counts as `operations` of them.
    fn count(&mut self, op: Op, on: &[Value], operations: u64, interval: Option<Interval>) -> Operand {
        let result = self.ops.add(op);
        if self.ops.len() > self.steps.len() {
            let mut step = Step { operands: [None; 3], operations, reads: [None; 3] };
            for (i, v) in on.iter().enumerate() {
                step.operands[i] = Some(v.operand);
                let read = v.reads.map(|r| (r.arg, r.source.steps(op, operations)));
                if !step.reads.contains(&read) {
                    step.reads[i] = read;
                }
            }
            self.steps.push(step);
            self.needed.push(false);
            if let Some(range) = interval.filter(|&i| !fits(i)) {
                self.unfit(format!("an integer expression may leave 64 bits: {}..{}", range.0, range.1));
            }
        }
        result
    }

    fn unfit(&mut self, reason: String) {
        // The place is the condition's, which the caller knows.
        self.unfit.get_or_insert((usize::MAX, reason));
    }

    /// The operations that `result` needs and nothing before it did (§7.2):
    /// how many, each argument read in one of them added to `reads`.
    pub fn need(&mut self, result: Operand, reads: &mut HashMap<u32, u64>) -> u64 {
        let mut found = 0;
        let mut pending = vec![result];
        while let Some(x) = pending.pop() {
            let Operand::Op(i) = x else { continue };
            if std::mem::replace(&mut self.needed[i as usize], true) {
                continue;
            }
            let step = &self.steps[i as usize];
            found += step.operations;
            for &(arg, steps) in step.reads.iter().flatten().filter(|(_, steps)| *steps > 0) {
                *reads.entry(arg).or_default() += steps;
            }
            pending.extend(step.operands.iter().flatten());
        }
        found
    }
}

/// A function (§6.4).
struct Function<'a> {
    name: &'a Name,
    params: usize,
    body: E,
    pos: usize,
    /// The nodes of its body, as written.
    nodes: u64,
    called: bool,
    /// The kinds of its parameters and of its body, once it was called.
    kinds: Option<(Box<[Kind]>, Kind)>,
}

/// A distinct call (§7.2): the function, and the operands of its arguments.
type Call = (u32, Box<[Operand]>);
/// The values of the calls of one set of conditions.
pub type Calls = HashMap<Call, Value>;

/// The expressions of a file, and what is known of them so far.
pub struct Exprs<'a> {
    ast: &'a Ast,
    /// Counts the steps.
    budget: &'a Budget,
    pub builder: Builder,
    functions: Vec<Function<'a>>,
    /// Per node: the slot a name stands for, or the function a call calls.
    refers: Vec<u32>,
    /// Per node: the operand a literal is, or the default of `x ?? d`.
    literals: Vec<Option<Operand>>,
    /// Per node: the set of `a in { … }`.
    sets: Vec<u32>,
}

/// The first call of a function, and the kinds of its arguments.
type FirstCall = (u32, Box<[Kind]>);

/// An expression whose kinds are being found, or a function's body.
struct Kinds {
    function: Option<u32>,
    params: Box<[Kind]>,
    at: E,
    root: E,
    found: Vec<Kind>,
}

/// An expression being compiled, or the body of a call.
struct Values<'a> {
    call: Option<Call>,
    /// The values of its names: those of the clause, which its conditions
    /// share, or the arguments of the call.
    slots: Cow<'a, [Value]>,
    at: E,
    root: E,
    found: Vec<Value>,
}

impl<'a> Exprs<'a> {
    pub fn new(ast: &'a Ast, budget: &'a Budget) -> Exprs<'a> {
        let nodes = ast.exprs.len();
        Exprs {
            ast,
            budget,
            builder: Builder::default(),
            functions: vec![],
            refers: vec![0; nodes],
            literals: vec![None; nodes],
            sets: vec![0; nodes],
        }
    }

    fn step(&self, n: usize, pos: usize) -> R<()> {
        self.budget.step(n).map_err(|over| over.at(pos, self.budget))
    }

    /// The parts of a node that a pass over it goes through.
    fn parts(&self, e: E) -> usize {
        match self.ast.expr(e) {
            Expr::Call(_, args) => args.len(),
            Expr::Chain(_, xs, _) => xs.len(),
            Expr::InSet(_, set) => set.len(),
            _ => 0,
        }
    }

    // ── functions ───────────────────────────────────────────────

    /// A function's definition: its number.
    pub fn define(&mut self, name: &'a Name, params: &'a [Name], body: E, pos: usize, names: &Functions<'a>) -> R<u32> {
        self.step(params.len(), pos)?;
        let mut scope = Scope::new();
        for (p, i) in params.iter().zip(0..) {
            if scope.insert(&p.text, i).is_some() {
                return invalid(p.pos, format!("the parameter {} is named twice", quote(&p.text)));
            }
        }
        let nodes = self.resolve(body, &scope, true, names, pos)?;
        self.functions.push(Function { name, params: params.len(), body, pos, nodes, called: false, kinds: None });
        Ok(self.functions.len() as u32 - 1)
    }

    /// The first function that no definition calls (§8.1).
    pub fn uncalled(&self) -> R<()> {
        match self.functions.iter().find(|f| !f.called) {
            Some(f) => invalid(f.pos, format!("no definition calls the function {}", quote(&f.name.text))),
            None => Ok(()),
        }
    }

    // ── names ───────────────────────────────────────────────────

    /// Scope on an expression as it is written: every name is in scope,
    /// every call to a function defined before with as many arguments, `has`
    /// and `??` not in a function's body, the literals of `*`, `div` and
    /// `mod`. How many nodes it has (§7.2).
    pub fn resolve(&mut self, e: E, scope: &Scope, body: bool, names: &Functions<'a>, pos: usize) -> R<u64> {
        let ast = self.ast;
        let find = |n: &Name| match scope.get(n.text.as_str()) {
            Some(&slot) => Ok(slot),
            None => invalid(n.pos, format!("{} is not defined here", quote(&n.text))),
        };
        let captures_only = |n: &Name| match body {
            true => invalid(n.pos, format!("has and ?? take a capture, not {}", quote(&n.text))),
            false => Ok(()),
        };
        let mut nodes = 0u64;
        for id in ast.expr_tree(e) {
            self.step(1 + self.parts(id), pos)?;
            let i = id as usize;
            nodes += match ast.expr(id) {
                Expr::Num(_) => 1,
                Expr::Str(s) => {
                    self.literals[i] = Some(self.builder.text(s));
                    1
                }
                Expr::Var(n) => {
                    self.refers[i] = find(n)?;
                    1
                }
                Expr::Has(n) => {
                    captures_only(n)?;
                    self.refers[i] = find(n)?;
                    1
                }
                Expr::Default(n, d) => {
                    captures_only(n)?;
                    self.refers[i] = find(n)?;
                    if let Lit::Str(s) = d {
                        self.literals[i] = Some(self.builder.text(s));
                    }
                    1
                }
                Expr::Call(f, args) if f.text == "len" => match args.len() {
                    1 => 1,
                    _ => return invalid(f.pos, "len takes 1 argument"),
                },
                Expr::Call(f, _) if f.text == "has" => return invalid(f.pos, "has takes one capture"),
                Expr::Call(f, args) => {
                    let Some(&function) = names.get(f.text.as_str()) else {
                        return invalid(f.pos, format!("no function {} is defined before", quote(&f.text)));
                    };
                    let callee = &mut self.functions[function as usize];
                    if args.len() != callee.params {
                        return invalid(f.pos, format!("{} takes {} arguments", quote(&f.text), callee.params));
                    }
                    callee.called = true;
                    self.refers[i] = function;
                    1
                }
                Expr::Group(_) => 0,
                Expr::Neg(_) | Expr::Not(_) | Expr::Cmp(..) | Expr::InRange(..) | Expr::If(..) => 1,
                Expr::InSet(_, set) => 1 + set.len() as u64,
                Expr::Chain(chain, xs, ops) => {
                    if *chain == Chain::Term {
                        self.factors(xs, ops, pos)?;
                    }
                    xs.len() as u64 - 1
                }
            };
        }
        Ok(nodes)
    }

    /// `*` has a number literal on one side, `div` and `mod` a positive one on the right (§6.2).
    fn factors(&self, xs: &[E], ops: &[BinOp], pos: usize) -> R<()> {
        let whole = |x: E| self.number(x).filter(|n| n.fraction.is_none());
        for (i, op) in ops.iter().enumerate() {
            let ok = match op {
                // To the left of all but the first stands a product, which is no literal.
                BinOp::Mul => whole(xs[i + 1]).is_some() || (i == 0 && whole(xs[0]).is_some()),
                _ => whole(xs[i + 1]).is_some_and(|n| !n.neg && n.digits != "0"),
            };
            if !ok {
                return invalid(pos, "* takes a number literal on one side, div and mod a positive literal");
            }
        }
        Ok(())
    }

    /// The number literal that `e` is as it is written, optionally negated (`(3)` is none).
    fn number(&self, e: E) -> Option<&'a Num> {
        match self.ast.expr(e) {
            Expr::Num(n) => Some(n),
            _ => None,
        }
    }

    // ── kinds ───────────────────────────────────────────────────

    /// The kind of an expression, whose names are `slots`.
    pub fn kind(&mut self, e: E, slots: &[Slot], pos: usize) -> R<Kind> {
        let first = |e: E| *self.ast.expr_tree(e).start();
        let mut stack = vec![Kinds { function: None, params: Box::default(), at: first(e), root: e, found: vec![] }];
        loop {
            let Some(top) = stack.last_mut() else { unreachable!("the expression is the last to end") };
            if top.at <= top.root {
                self.step(1 + self.parts(top.at), pos)?;
                match self.kind_at(top, slots, pos)? {
                    Ok(kind) => {
                        top.found.push(kind);
                        top.at += 1;
                    }
                    // Its first call: its body, then the call again.
                    Err((function, params)) => {
                        let body = self.functions[function as usize].body;
                        let at = *self.ast.expr_tree(body).start();
                        stack.push(Kinds { function: Some(function), params, at, root: body, found: vec![] });
                    }
                }
                continue;
            }
            let kind = *top.found.last().expect("an expression has a node");
            let Some(Kinds { function: Some(f), params, .. }) = stack.pop() else { return Ok(kind) };
            self.functions[f as usize].kinds = Some((params, kind));
        }
    }

    /// The kind of the node `of.at`, or its first call to a function, whose
    /// parameters' kinds that call fixes. A literal compared with a
    /// compared-only number is kept as one.
    fn kind_at(&mut self, of: &Kinds, slots: &[Slot], pos: usize) -> R<Result<Kind, FirstCall>> {
        let i = of.at as usize;
        let first = *self.ast.expr_tree(of.root).start();
        let k = |x: E| of.found[(x - first) as usize];
        let want = |x: E, want: Kind, what: &str| match k(x) == want {
            true => Ok(()),
            false => invalid(pos, format!("{what} takes {}, not {}", want.name(), k(x).name())),
        };
        let slot = self.refers[i] as usize;
        Ok(Ok(match self.ast.expr(of.at) {
            Expr::Num(n) if n.fraction.is_some() => Kind::Fraction,
            Expr::Num(_) => Kind::Int,
            Expr::Str(_) => Kind::Text,
            Expr::Var(_) if of.function.is_some() => of.params[slot],
            Expr::Var(n) if slots[slot].absent => {
                let name = quote(&n.text);
                return invalid(n.pos, format!("{name} may be absent: write has({name}) or {name} ?? …"));
            }
            Expr::Var(_) => slots[slot].kind,
            Expr::Has(n) | Expr::Default(n, _) if !slots[slot].capture => {
                return invalid(n.pos, format!("has and ?? take a capture, not {}", quote(&n.text)));
            }
            Expr::Has(_) => Kind::Condition,
            Expr::Default(n, d) => match (slots[slot].kind, d) {
                (Kind::Int, Lit::Num(Num { fraction: None, .. })) => Kind::Int,
                (Kind::Text, Lit::Str(_)) => Kind::Text,
                _ => return invalid(n.pos, format!("the default of {} is of another kind", quote(&n.text))),
            },
            Expr::Call(f, args) if f.text == "len" => match k(args[0]) {
                Kind::Text | Kind::Bytes | Kind::Collection => Kind::Int,
                other => {
                    return invalid(f.pos, format!("len takes a text, bytes or a collection, not {}", other.name()));
                }
            },
            Expr::Call(f, args) => {
                let kinds: Box<[Kind]> = args.iter().map(|&a| k(a)).collect();
                // Whether the body uses the parameter or not (§6.4, §6.6).
                if kinds.contains(&Kind::Fraction) {
                    let reason = format!("{} takes no {}", quote(&f.text), Kind::Fraction.name());
                    return invalid(f.pos, reason);
                }
                match &self.functions[slot].kinds {
                    Some((fixed, kind)) if *fixed == kinds => *kind,
                    Some((fixed, _)) => {
                        let differs = fixed.iter().zip(&kinds).position(|(a, b)| a != b).unwrap_or(0);
                        let (was, now) = (fixed[differs].name(), kinds[differs].name());
                        let reason = format!(
                            "the argument {} of {} is {was} since its first call, not {now}",
                            differs + 1,
                            quote(&f.text)
                        );
                        return invalid(f.pos, reason);
                    }
                    None => return Ok(Err((slot as u32, kinds))),
                }
            }
            Expr::Group(a) => k(*a),
            Expr::Neg(a) => {
                want(*a, Kind::Int, "-")?;
                Kind::Int
            }
            Expr::Not(a) => {
                want(*a, Kind::Condition, "not")?;
                Kind::Condition
            }
            Expr::Chain(chain, xs, _) => {
                let kind = match chain {
                    Chain::Or | Chain::And => Kind::Condition,
                    Chain::Sum | Chain::Term => Kind::Int,
                };
                xs.iter().try_for_each(|&x| want(x, kind, "an operator"))?;
                kind
            }
            Expr::Cmp(op, a, b) => {
                let ordered = !matches!(op, CmpOp::Eq | CmpOp::Ne);
                self.compared(*a, k(*a), *b, k(*b), ordered, pos)?;
                Kind::Condition
            }
            Expr::InRange(a, lo, hi) => {
                for end in [*lo, *hi] {
                    let literal = !matches!(k(*a), Kind::Compared(_)) || self.number(end).is_some();
                    if !literal {
                        return invalid(pos, format!("a range on {} has number literals as ends", k(*a).name()));
                    }
                    self.compared(*a, k(*a), end, k(end), true, pos)?;
                }
                Kind::Condition
            }
            Expr::InSet(a, set) => {
                let elements = set.iter().map(|l| match (k(*a), l) {
                    // One beyond 64 bits is an error of a later step (`value_at`).
                    (Kind::Int, Lit::Num(n)) if n.fraction.is_none() => {
                        Some(Operand::Int(n.as_element().unwrap_or_default()))
                    }
                    (Kind::Text, Lit::Str(s)) => Some(self.builder.text(s)),
                    (Kind::Compared(t), Lit::Num(n)) if t.takes(n) => Some(self.builder.number(&n.text())),
                    _ => None,
                });
                let elements: Option<Vec<Operand>> = elements.collect();
                match elements.and_then(|e| self.builder.set(&e)) {
                    Some(set) => self.sets[i] = set,
                    None => return invalid(pos, "in { … } takes literals of the kind on its left"),
                }
                Kind::Condition
            }
            Expr::If(c, a, b) => {
                want(*c, Kind::Condition, "if")?;
                match (k(*a), k(*b)) {
                    (Kind::Int, Kind::Int) => Kind::Int,
                    (Kind::Condition, Kind::Condition) => Kind::Condition,
                    _ => return invalid(pos, "if chooses between two integers or two conditions"),
                }
            }
        }))
    }

    /// A comparison's operands (§6.2): two integers, two texts (by == and !=
    /// only), two compared-only numbers of one type, or one and a number
    /// literal, optionally negated, that its type takes (§6.6).
    fn compared(&mut self, a: E, ka: Kind, b: E, kb: Kind, ordered: bool, pos: usize) -> R<()> {
        let literal = |e: E, t: Number| self.number(e).filter(|n| t.takes(n)).map(|n| (e, n));
        let literal = match (ka, kb) {
            (Kind::Int, Kind::Int) => return Ok(()),
            (Kind::Text, Kind::Text) if !ordered => return Ok(()),
            (Kind::Compared(x), Kind::Compared(y)) if x == y => return Ok(()),
            (Kind::Compared(t), _) => literal(b, t),
            (_, Kind::Compared(t)) => literal(a, t),
            _ => None,
        };
        match literal {
            Some((e, n)) => {
                self.literals[e as usize] = Some(self.builder.number(&n.text()));
                Ok(())
            }
            None => invalid(pos, format!("{} and {} can't be compared like this", ka.name(), kb.name())),
        }
    }

    // ── values ──────────────────────────────────────────────────

    /// The value of an expression, its operations added to `code`, `slots`
    /// the values of its names. A call that isn't among `calls` is compiled,
    /// the nodes of its body paid with `pay` first.
    pub fn value(
        &self,
        code: &mut Code,
        calls: &mut Calls,
        e: E,
        slots: &[Value],
        pos: usize,
        pay: impl Fn(u64) -> Result<(), Over>,
    ) -> R<Value> {
        let first = |e: E| *self.ast.expr_tree(e).start();
        let mut stack = vec![Values { call: None, slots: slots.into(), at: first(e), root: e, found: vec![] }];
        let clean = code.unfit.is_none();
        let value = loop {
            let Some(top) = stack.last_mut() else { unreachable!("the expression is the last to end") };
            if top.at <= top.root {
                self.step(1 + self.parts(top.at), pos)?;
                match self.value_at(code, calls, top) {
                    Ok(value) => {
                        top.found.push(value);
                        top.at += 1;
                    }
                    // Its body, then the call again.
                    Err((function, slots)) => {
                        let f = &self.functions[function as usize];
                        pay(f.nodes).map_err(|over| over.at(pos, self.budget))?;
                        let operands = slots.iter().map(|v| v.operand).collect();
                        let call = Some((function, operands));
                        stack.push(Values {
                            call,
                            slots: slots.into(),
                            at: first(f.body),
                            root: f.body,
                            found: vec![],
                        });
                    }
                }
                continue;
            }
            let value = *top.found.last().expect("an expression has a node");
            match stack.pop().and_then(|v| v.call) {
                Some(call) => calls.insert(call, value),
                None => break value,
            };
        };
        if let Some((at, _)) = &mut code.unfit
            && clean
        {
            *at = pos;
        }
        Ok(value)
    }

    /// The value of the node `of.at`, or the call it is, if that is a new one.
    fn value_at(&self, code: &mut Code, calls: &Calls, of: &Values) -> Result<Value, (u32, Vec<Value>)> {
        let i = of.at as usize;
        let first = *self.ast.expr_tree(of.root).start();
        let v = |x: &E| of.found[(*x - first) as usize];
        let interval = |x: &E| v(x).interval.unwrap_or((0, 0));
        let condition = Value::of;
        let integer = |operand, interval| Value { operand, interval: Some(interval), reads: None };
        let refers = self.refers[i];
        Ok(match self.ast.expr(of.at) {
            Expr::Num(n) => match self.literals[i] {
                // Compared with a compared-only number: of any size.
                Some(literal) => Value::of(literal),
                None => {
                    let value = n.as_i64().unwrap_or_else(|| {
                        code.unfit(format!("the literal {} doesn't fit 64 bits", quote(&n.text())));
                        0
                    });
                    integer(Operand::Int(value), (value.into(), value.into()))
                }
            },
            Expr::Str(_) => Value::of(self.literals[i].expect("resolved")),
            Expr::Var(_) => of.slots[refers as usize],
            Expr::Has(_) => {
                let c = of.slots[refers as usize];
                condition(code.op(Op::Has(capture(c)), &[c], None))
            }
            Expr::Default(_, d) => {
                let c = of.slots[refers as usize];
                let default = match d {
                    Lit::Str(_) => Value::of(self.literals[i].expect("resolved")),
                    Lit::Num(n) => {
                        let value = n.as_i64().unwrap_or_else(|| {
                            code.unfit(format!("the default {} doesn't fit 64 bits", quote(&n.text())));
                            0
                        });
                        integer(Operand::Int(value), (value.into(), value.into()))
                    }
                };
                let interval = c.interval.zip(default.interval).map(|(a, b)| hull(a, b));
                let operand = code.op(Op::Default(capture(c), default.operand), &[c, default], interval);
                Value { operand, interval, reads: c.reads }
            }
            Expr::Call(f, args) if f.text == "len" => {
                let a = v(&args[0]);
                integer(code.op(Op::Len(a.operand), &[a], Some(LENGTH)), LENGTH)
            }
            Expr::Call(_, args) => {
                let given: Vec<Value> = args.iter().map(v).collect();
                let call = (refers, given.iter().map(|v| v.operand).collect());
                match calls.get(&call) {
                    Some(value) => *value,
                    None => return Err((refers, given)),
                }
            }
            Expr::Group(a) => v(a),
            Expr::Neg(a) => {
                let (lo, hi) = interval(a);
                let range = (hi.saturating_neg(), lo.saturating_neg());
                integer(code.op(Op::Neg(v(a).operand), &[v(a)], Some(range)), range)
            }
            Expr::Not(a) => condition(code.op(Op::Not(v(a).operand), &[v(a)], None)),
            Expr::Chain(chain, xs, ops) => {
                let mut left = v(&xs[0]);
                for (k, x) in xs[1..].iter().enumerate() {
                    let right = v(x);
                    let (a, b) = (left.operand, right.operand);
                    let op = match (chain, ops.get(k)) {
                        (Chain::Or, _) => Op::Or(a, b),
                        (Chain::And, _) => Op::And(a, b),
                        (_, Some(BinOp::Add)) => Op::Add(a, b),
                        (_, Some(BinOp::Sub)) => Op::Sub(a, b),
                        (_, Some(BinOp::Div)) => Op::Div(a, literal(right)),
                        (_, Some(BinOp::Mod)) => Op::Mod(a, literal(right)),
                        _ => Op::Mul(a, b),
                    };
                    // The literal of a product is on the right, or else on the left (§6.2).
                    let on_right = self.number(*x).is_some();
                    let range = left.interval.zip(right.interval).map(|(a, b)| combine(op, a, b, on_right));
                    left = Value { operand: code.op(op, &[left, right], range), interval: range, reads: None };
                }
                left
            }
            Expr::Cmp(op, a, b) => {
                let (a, b) = (v(a), v(b));
                condition(code.op(Op::Compare(*op, a.operand, b.operand), &[a, b], None))
            }
            Expr::InRange(a, lo, hi) => {
                let on = [v(a), v(lo), v(hi)];
                condition(code.op(Op::InRange(on[0].operand, on[1].operand, on[2].operand), &on, None))
            }
            Expr::InSet(a, set) => {
                if v(a).interval.is_some() {
                    let beyond = |l: &&Lit| matches!(l, Lit::Num(n) if n.as_element().is_none());
                    if let Some(Lit::Num(n)) = set.iter().find(beyond) {
                        code.unfit(format!("the literal {} of a set doesn't fit 64 bits", quote(&n.text())));
                    }
                }
                let op = Op::InSet(v(a).operand, self.sets[i]);
                condition(code.count(op, &[v(a)], set_operations(set.len()), None))
            }
            Expr::If(c, a, b) => {
                let on = [v(c), v(a), v(b)];
                let range = on[1].interval.zip(on[2].interval).map(|(a, b)| hull(a, b));
                let operand = code.op(Op::If(on[0].operand, on[1].operand, on[2].operand), &on, range);
                Value { operand, interval: range, reads: None }
            }
        })
    }

    /// The names written in an expression, those in the arguments of its calls included.
    pub fn names(&self, e: E) -> impl Iterator<Item = u32> {
        let named = |id: &E| matches!(self.ast.expr(*id), Expr::Var(_) | Expr::Has(_) | Expr::Default(..));
        self.ast.expr_tree(e).filter(named).map(|id| self.refers[id as usize])
    }
}

/// The functions defined so far, by name.
pub type Functions<'a> = HashMap<&'a str, u32>;

/// The index of the capture that `c` is, as the kinds step checked.
fn capture(c: Value) -> u32 {
    match c.operand {
        Operand::Capture(i) => i,
        _ => unreachable!("has and ?? are checked to take a capture"),
    }
}

/// The literal `k` of `x div k` and `x mod k`; 1 for one beyond 64 bits, which is an error of its own.
fn literal(k: Value) -> i64 {
    match k.operand {
        Operand::Int(k) if k > 0 => k,
        _ => 1,
    }
}

fn hull(a: Interval, b: Interval) -> Interval {
    (a.0.min(b.0), a.1.max(b.1))
}

/// The interval of `a op b` (§6.5). For a product, one of the two is a
/// literal, `b` if `on_right`.
fn combine(op: Op, a: Interval, b: Interval, on_right: bool) -> Interval {
    let scale = |(lo, hi): Interval, k: i128| {
        let (x, y) = (lo.saturating_mul(k), hi.saturating_mul(k));
        (x.min(y), x.max(y))
    };
    match op {
        Op::Add(..) => (a.0.saturating_add(b.0), a.1.saturating_add(b.1)),
        Op::Sub(..) => (a.0.saturating_sub(b.1), a.1.saturating_sub(b.0)),
        Op::Div(_, k) => (a.0.div_euclid(k.into()), a.1.div_euclid(k.into())),
        Op::Mod(_, k) => (0, i128::from(k) - 1),
        _ if on_right => scale(a, b.0),
        _ => scale(b, a.0),
    }
}
