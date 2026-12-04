//! A condition, compiled: a flat list of operations on a stack, with every
//! call inlined (spec/rules.md §6.4: "as if the body were written there").
//! Evaluating one is a loop over at most 4096 operations (§7.4, §9.6),
//! however deep the condition nests; nothing in it can fail (§9.4).

use super::automaton::ABSENT;
use std::cmp::Ordering;

/// A comparison operator.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CmpOp {
    Eq,
    Ne,
    Lt,
    Le,
    Gt,
    Ge,
}

/// A literal of a set (`in { … }`) or a default (`x ?? d`): a string, or an
/// integer as its decimal text, of any length (§6.5: a set may hold any
/// integer; one beyond 64 bits matches no value of kind integer).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Literal {
    Text(String),
    Num(Number),
}

/// An integer literal: its decimal text, and its value if it fits in 64 bits.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Number {
    text: String,
    value: Option<i64>,
}

impl Number {
    pub fn new(text: impl Into<String>) -> Number {
        let text = text.into();
        let value = text.parse().ok();
        Number { text, value }
    }

    pub fn text(&self) -> &str {
        &self.text
    }
}

/// One operation: pushes a value, or replaces the values on top by one.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Op {
    /// An integer.
    Int(i64),
    Text(String),
    /// A number literal compared with a compared-only number (§6.6), as its
    /// decimal text: it compares with the number by value.
    Lit(String),
    /// The value a binder name is bound to, by its index.
    Arg(u32),
    /// A capture's value, by its index in the capture table: present (the
    /// load checks say so).
    Cap(u32),
    /// Whether a capture took part in the match.
    Has(u32),
    /// A capture's value, or the literal when it took no part.
    Default(u32, Literal),
    /// The length of a text (code points) or of bytes.
    Len,
    Neg,
    Add,
    Sub,
    Mul,
    /// Division by a positive literal, rounding down.
    Div(i64),
    /// The remainder of division by a positive literal, `0..k−1`.
    Mod(i64),
    Cmp(CmpOp),
    /// `a in lo..hi`: the three on the stack.
    InRange,
    InSet(Vec<Literal>),
    Not,
    And,
    Or,
    /// `if c then a else b`: the three on the stack (both branches are
    /// evaluated: nothing can fail, §9.4).
    Select,
}

/// Where a capture's text is: in the match of the `run`-th `is` of a
/// clause (or of a tag clause), at slot `slot`; an integer capture's value
/// is the number its digits spell.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CapLoc {
    pub run: u32,
    pub slot: u32,
    pub int: bool,
}

/// A value on the stack.
#[derive(Debug, Clone, Copy)]
pub(crate) enum V<'a> {
    Bool(bool),
    Int(i64),
    Text(&'a str),
    Bytes(&'a [u8]),
    /// A number of `Int`, `UInt64` or `Decimal`, as its decoded literal.
    Exact(&'a str),
    /// A number of `Float32` or `Float64`.
    Float(f64),
    /// A number literal compared with a compared-only number.
    Lit(&'a str),
}

/// What conditions read: the values bound by the binder, the matches of
/// the `is` conditions so far, and the capture table.
pub(crate) struct Env<'e, 'a> {
    pub binds: &'e [V<'a>],
    pub runs: &'e Runs,
    pub captures: &'e [CapLoc],
}

impl<'a> Env<'_, 'a> {
    fn capture(&self, i: u32) -> Option<V<'a>> {
        let loc = self.captures[i as usize];
        let s = self.runs.span(self.binds, loc.run as usize, loc.slot)?;
        Some(if loc.int { V::Int(digits(s)) } else { V::Text(s) })
    }
}

/// The matches of a clause's `is` conditions so far, in order: for each,
/// the binder name whose text it matched and where its offsets begin in
/// `offsets` (each slot's start and end, [`ABSENT`] where it took no part).
#[derive(Debug, Default)]
pub(crate) struct Runs {
    matches: Vec<(u32, usize)>,
    offsets: Vec<usize>,
    /// Where a match writes its offsets before it is known to succeed.
    last: Vec<usize>,
}

impl Runs {
    pub fn clear(&mut self) {
        self.matches.clear();
        self.offsets.clear();
    }

    pub fn len(&self) -> usize {
        self.matches.len()
    }

    /// Matches the text of the binder name `bind` with `run`, which writes
    /// the offsets into the buffer it is given: whether it matched, and if
    /// so the match is added.
    pub fn push(&mut self, bind: u32, run: impl FnOnce(&mut Vec<usize>) -> bool) -> bool {
        let matched = run(&mut self.last);
        if matched {
            self.matches.push((bind, self.offsets.len()));
            self.offsets.extend_from_slice(&self.last);
        }
        matched
    }

    /// The text of the slot `slot` in the match `run`, if it took part.
    pub fn span<'a>(&self, binds: &[V<'a>], run: usize, slot: u32) -> Option<&'a str> {
        let (bind, base) = self.matches[run];
        let at = base + 2 * slot as usize;
        let (start, end) = (self.offsets[at], self.offsets[at + 1]);
        match binds[bind as usize] {
            V::Text(text) if start != ABSENT => Some(&text[start..end]),
            _ => None,
        }
    }
}

/// The stack conditions are evaluated on: its first values in place, any
/// beyond them on the heap.
pub(crate) struct Stack<'a> {
    first: [V<'a>; Stack::FIRST],
    len: usize,
    more: Vec<V<'a>>,
}

impl<'a> Stack<'a> {
    const FIRST: usize = 8;

    pub fn new() -> Stack<'a> {
        Stack { first: [V::Bool(false); Stack::FIRST], len: 0, more: Vec::new() }
    }

    fn clear(&mut self) {
        self.len = 0;
        self.more.clear();
    }

    fn push(&mut self, v: V<'a>) {
        match self.first.get_mut(self.len) {
            Some(slot) => *slot = v,
            None => self.more.push(v),
        }
        self.len += 1;
    }

    /// The value on top, taken off; `False` on an empty stack (a program
    /// that loaded never pops one).
    fn pop(&mut self) -> V<'a> {
        let Some(len) = self.len.checked_sub(1) else { return V::Bool(false) };
        self.len = len;
        match self.first.get(len) {
            Some(&v) => v,
            None => self.more.pop().unwrap_or(V::Bool(false)),
        }
    }
}

/// The value of an integer capture: at most 18 digits (§5.4), so it fits.
pub(crate) fn digits(s: &str) -> i64 {
    s.bytes().fold(0, |n, b| n * 10 + i64::from(b - b'0'))
}

/// Evaluates a condition; `stack` is scratch space.
pub(crate) fn eval<'a>(code: &'a [Op], env: &Env<'_, 'a>, stack: &mut Stack<'a>) -> bool {
    stack.clear();
    for op in code {
        let v = match op {
            Op::Int(n) => V::Int(*n),
            Op::Text(s) => V::Text(s),
            Op::Lit(s) => V::Lit(s),
            Op::Arg(i) => env.binds[*i as usize],
            Op::Cap(i) => env.capture(*i).unwrap_or(V::Bool(false)),
            Op::Has(i) => V::Bool(env.capture(*i).is_some()),
            Op::Default(i, d) => env.capture(*i).unwrap_or(match d {
                Literal::Text(t) => V::Text(t),
                Literal::Num(n) => V::Int(n.value.unwrap_or(0)),
            }),
            Op::Len => match stack.pop() {
                V::Text(s) => V::Int(s.chars().count() as i64),
                V::Bytes(b) => V::Int(b.len() as i64),
                _ => V::Int(0),
            },
            Op::Neg => V::Int(-int(stack.pop())),
            Op::Add | Op::Sub | Op::Mul => {
                let (b, a) = (int(stack.pop()), int(stack.pop()));
                // The intervals of §6.5, checked at load, prove these can't overflow.
                V::Int(match op {
                    Op::Add => a + b,
                    Op::Sub => a - b,
                    _ => a * b,
                })
            }
            Op::Div(k) => V::Int(int(stack.pop()).div_euclid(*k)),
            Op::Mod(k) => V::Int(int(stack.pop()).rem_euclid(*k)),
            Op::Cmp(c) => {
                let (b, a) = (stack.pop(), stack.pop());
                V::Bool(holds(*c, order(a, b)))
            }
            Op::InRange => {
                let (hi, lo, a) = (stack.pop(), stack.pop(), stack.pop());
                V::Bool(holds(CmpOp::Le, order(lo, a)) && holds(CmpOp::Le, order(a, hi)))
            }
            Op::InSet(set) => {
                let a = stack.pop();
                V::Bool(set.iter().any(|l| member(a, l)))
            }
            Op::Not => V::Bool(!boolean(stack.pop())),
            Op::And | Op::Or => {
                let (b, a) = (boolean(stack.pop()), boolean(stack.pop()));
                V::Bool(if matches!(op, Op::And) { a && b } else { a || b })
            }
            Op::Select => {
                let (b, a, c) = (stack.pop(), stack.pop(), boolean(stack.pop()));
                if c { a } else { b }
            }
        };
        stack.push(v);
    }
    boolean(stack.pop())
}

fn int(v: V) -> i64 {
    match v {
        V::Int(n) => n,
        _ => 0,
    }
}

fn boolean(v: V) -> bool {
    matches!(v, V::Bool(true))
}

fn holds(c: CmpOp, o: Option<Ordering>) -> bool {
    match (c, o) {
        (_, None) => false,
        (CmpOp::Eq, Some(o)) => o.is_eq(),
        (CmpOp::Ne, Some(o)) => o.is_ne(),
        (CmpOp::Lt, Some(o)) => o.is_lt(),
        (CmpOp::Le, Some(o)) => o.is_le(),
        (CmpOp::Gt, Some(o)) => o.is_gt(),
        (CmpOp::Ge, Some(o)) => o.is_ge(),
    }
}

/// How two values of one kind compare (§6.2, §6.6): integers, texts (by
/// their code points), compared-only numbers by value (a float as its
/// value, a NaN with nothing).
fn order(a: V, b: V) -> Option<Ordering> {
    match (a, b) {
        (V::Int(x), V::Int(y)) => Some(x.cmp(&y)),
        (V::Text(x), V::Text(y)) => Some(x.cmp(y)),
        (V::Exact(x) | V::Lit(x), V::Exact(y) | V::Lit(y)) => Some(decimal_cmp(x, y)),
        (V::Float(x), V::Float(y)) => x.partial_cmp(&y),
        (V::Float(x), V::Lit(y)) => x.partial_cmp(&literal_f64(y)),
        (V::Lit(x), V::Float(y)) => literal_f64(x).partial_cmp(&y),
        _ => None,
    }
}

/// A literal compared with a float: at most 2^53 in magnitude (§6.6), so
/// the float holds it exactly.
fn literal_f64(s: &str) -> f64 {
    s.parse().unwrap_or(f64::NAN)
}

fn member(a: V, l: &Literal) -> bool {
    match (a, l) {
        (V::Text(x), Literal::Text(y)) => x == y,
        (V::Int(x), Literal::Num(y)) => y.value == Some(x),
        (V::Exact(_) | V::Float(_), Literal::Num(y)) => holds(CmpOp::Eq, order(a, V::Lit(&y.text))),
        _ => false,
    }
}

/// A decimal number literal as normalized (`-12.50e-3`): its sign, its
/// significant digits (no leading or trailing zeros; none for zero) and
/// the power of ten of its last digit.
struct Parts {
    neg: bool,
    digits: Vec<u8>,
    exp: i128,
}

fn parts(s: &str) -> Parts {
    let (neg, s) = match s.strip_prefix('-') {
        Some(rest) => (true, rest),
        None => (false, s.strip_prefix('+').unwrap_or(s)),
    };
    let (mantissa, exp) = match s.find(['e', 'E']) {
        Some(at) => (&s[..at], s[at + 1..].parse::<i128>().unwrap_or(0)),
        None => (s, 0),
    };
    let (int, frac) = mantissa.split_once('.').unwrap_or((mantissa, ""));
    let all: Vec<u8> = int.bytes().chain(frac.bytes()).collect();
    let lead = all.iter().take_while(|&&b| b == b'0').count();
    let trail = all[lead..].iter().rev().take_while(|&&b| b == b'0').count();
    let digits = all[lead..all.len() - trail].to_vec();
    Parts { neg, digits, exp: exp - frac.len() as i128 + trail as i128 }
}

/// Two decimal literals compared by value: `19.90` equals `19.9`, `-0` equals `0`.
pub(crate) fn decimal_cmp(a: &str, b: &str) -> Ordering {
    let (x, y) = (parts(a), parts(b));
    let sign = |p: &Parts| match (p.digits.is_empty(), p.neg) {
        (true, _) => 0,
        (false, true) => -1,
        (false, false) => 1,
    };
    let (sx, sy) = (sign(&x), sign(&y));
    if sx != sy || sx == 0 {
        return sx.cmp(&sy);
    }
    let magnitude = magnitude_cmp(&x, &y);
    if sx < 0 { magnitude.reverse() } else { magnitude }
}

/// Two nonzero numbers' magnitudes: first by the place of the leading digit, then digit by digit.
fn magnitude_cmp(x: &Parts, y: &Parts) -> Ordering {
    let lead = |p: &Parts| p.digits.len() as i128 + p.exp;
    // Without trailing zeros, digit by digit, the shorter as if padded with zeros.
    lead(x).cmp(&lead(y)).then_with(|| x.digits.cmp(&y.digits))
}

#[cfg(test)]
mod tests {
    use super::decimal_cmp;
    use std::cmp::Ordering::*;

    #[test]
    fn decimals_compare_by_value() {
        let cases = [
            ("19.90", "19.9", Equal),
            ("-0", "0", Equal),
            ("0.000", "0", Equal),
            ("1e2", "100", Equal),
            ("1.5e1", "15", Equal),
            ("100", "1e3", Less),
            ("-1", "0", Less),
            ("-2", "-1", Less),
            ("0.1", "0.09", Greater),
            ("18446744073709551615", "18446744073709551614", Greater),
            ("99999999999999999999", "9223372036854775807", Greater),
            ("1e-3", "0.001", Equal),
            ("123.456", "123.4561", Less),
            ("1000", "999.9", Greater),
            ("10", "1e1", Equal),
            ("-1e-2", "-0.02", Greater),
        ];
        for (a, b, want) in cases {
            assert_eq!(decimal_cmp(a, b), want, "{a} vs {b}");
            assert_eq!(decimal_cmp(b, a), want.reverse(), "{b} vs {a}");
        }
    }
}
