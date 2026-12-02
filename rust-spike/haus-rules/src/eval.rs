//! Resolved expressions and their evaluation over a matched value.

use crate::ast::{BinOp, CmpOp, Lit};
use crate::compile::FnInfo;
use crate::pattern::NONE;

/// An expression with its names resolved.
#[derive(Clone, Debug)]
pub enum RExpr {
    Int(i64),
    Str(String),
    /// A bound `String` argument of the clause.
    Arg(usize),
    /// A capture, by its index in the scope's capture table.
    Cap(usize),
    Param(usize),
    Has(usize),
    Default(usize, Lit),
    Len(Box<RExpr>),
    Neg(Box<RExpr>),
    Bin(BinOp, Box<RExpr>, Box<RExpr>),
    Cmp(CmpOp, Box<RExpr>, Box<RExpr>),
    InRange(Box<RExpr>, Box<RExpr>, Box<RExpr>),
    InSet(Box<RExpr>, Vec<Lit>),
    Not(Box<RExpr>),
    And(Box<RExpr>, Box<RExpr>),
    Or(Box<RExpr>, Box<RExpr>),
    If(Box<RExpr>, Box<RExpr>, Box<RExpr>),
    Call(usize, Vec<RExpr>),
}

/// Where a capture's offsets are: the run of the `m`-th `is` of the clause, slot `slot`.
#[derive(Clone, Copy, Debug)]
pub struct CapLoc {
    pub m: usize,
    pub slot: usize,
    pub int: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Val<'a> {
    Int(i64),
    Text(&'a str),
    Bool(bool),
}

pub struct Env<'a, 'p> {
    pub fns: &'a [FnInfo],
    pub args: &'a [&'a str],
    /// Per `is` condition run so far: the text and its capture offsets.
    pub runs: &'a [(&'a str, Vec<usize>)],
    pub table: &'a [CapLoc],
    pub params: &'p [Val<'a>],
}

/// The value of an integer capture: at most 18 digits, so it fits.
pub fn digits(s: &str) -> i64 {
    s.bytes().fold(0, |n, b| n * 10 + i64::from(b - b'0'))
}

pub fn cap<'a>(env: &Env<'a, '_>, i: usize) -> Option<Val<'a>> {
    let loc = env.table[i];
    let (text, offsets) = &env.runs[loc.m];
    let (start, end) = (offsets[2 * loc.slot], offsets[2 * loc.slot + 1]);
    (start != NONE).then(|| {
        let s = &text[start..end];
        if loc.int { Val::Int(digits(s)) } else { Val::Text(s) }
    })
}

fn lit(l: &Lit) -> Val<'_> {
    match l {
        Lit::Num(n) => Val::Int(*n),
        Lit::Str(s) => Val::Text(s),
    }
}

fn int(v: Val) -> i64 {
    match v {
        Val::Int(n) => n,
        _ => unreachable!("kinds are checked at load"),
    }
}

fn boolean(v: Val) -> bool {
    match v {
        Val::Bool(b) => b,
        _ => unreachable!("kinds are checked at load"),
    }
}

fn text(v: Val<'_>) -> &str {
    match v {
        Val::Text(s) => s,
        _ => unreachable!("kinds are checked at load"),
    }
}

/// Evaluates `e`. Integer arithmetic is native: the interval check at load
/// proved it can't overflow (a debug build panics if it does).
pub fn eval<'a>(e: &'a RExpr, env: &Env<'a, '_>) -> Val<'a> {
    let ev = |e: &'a RExpr| eval(e, env);
    match e {
        RExpr::Int(n) => Val::Int(*n),
        RExpr::Str(s) => Val::Text(s),
        RExpr::Arg(i) => Val::Text(env.args[*i]),
        RExpr::Cap(i) => cap(env, *i).expect("a capture that may be absent is used only with has or ??"),
        RExpr::Param(i) => env.params[*i],
        RExpr::Has(i) => Val::Bool(cap(env, *i).is_some()),
        RExpr::Default(i, d) => cap(env, *i).unwrap_or_else(|| lit(d)),
        RExpr::Len(a) => Val::Int(text(ev(a)).chars().count() as i64),
        RExpr::Neg(a) => Val::Int(-int(ev(a))),
        RExpr::Bin(op, a, b) => {
            let (x, y) = (int(ev(a)), int(ev(b)));
            Val::Int(match op {
                BinOp::Add => x + y,
                BinOp::Sub => x - y,
                BinOp::Mul => x * y,
                BinOp::Div => x.div_euclid(y),
                BinOp::Mod => x.rem_euclid(y),
            })
        }
        RExpr::Cmp(op, a, b) => Val::Bool(compare(*op, ev(a), ev(b))),
        RExpr::InRange(a, lo, hi) => {
            let x = int(ev(a));
            Val::Bool(int(ev(lo)) <= x && x <= int(ev(hi)))
        }
        RExpr::InSet(a, lits) => {
            let x = ev(a);
            Val::Bool(lits.iter().any(|l| lit(l) == x))
        }
        RExpr::Not(a) => Val::Bool(!boolean(ev(a))),
        RExpr::And(a, b) => Val::Bool(boolean(ev(a)) && boolean(ev(b))),
        RExpr::Or(a, b) => Val::Bool(boolean(ev(a)) || boolean(ev(b))),
        RExpr::If(c, a, b) => {
            if boolean(ev(c)) {
                ev(a)
            } else {
                ev(b)
            }
        }
        RExpr::Call(f, args) if args.len() <= 4 => {
            let mut params = [Val::Bool(false); 4];
            args.iter().zip(&mut params).for_each(|(a, p)| *p = ev(a));
            eval(&env.fns[*f].body, &Env { params: &params[..args.len()], ..*env })
        }
        RExpr::Call(f, args) => {
            let params: Vec<Val<'a>> = args.iter().map(ev).collect();
            eval(&env.fns[*f].body, &Env { params: &params, ..*env })
        }
    }
}

fn compare(op: CmpOp, a: Val, b: Val) -> bool {
    match (op, a, b) {
        (CmpOp::Eq, a, b) => a == b,
        (CmpOp::Ne, a, b) => a != b,
        (CmpOp::Lt, a, b) => int(a) < int(b),
        (CmpOp::Le, a, b) => int(a) <= int(b),
        (CmpOp::Gt, a, b) => int(a) > int(b),
        (CmpOp::Ge, a, b) => int(a) >= int(b),
    }
}
