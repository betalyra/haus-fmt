//! The operations of a clause's conditions (spec/rules.md §7.2), and running
//! them: a list, each on literals, arguments, captures and the results of
//! operations before it, run once each and in order. So a check is a loop
//! over at most 96 operations (§7.4), however deep a condition nests, and
//! nothing in it can fail (§9.4).

use super::literals::{Literals, Parts, Set};
use super::wide::Wide;
use std::cmp::Ordering;

/// A comparison operator.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum CmpOp {
    Eq,
    Ne,
    Lt,
    Le,
    Gt,
    Ge,
}

impl CmpOp {
    #[inline]
    fn holds(self, o: Ordering) -> bool {
        match self {
            CmpOp::Eq => o.is_eq(),
            CmpOp::Ne => o.is_ne(),
            CmpOp::Lt => o.is_lt(),
            CmpOp::Le => o.is_le(),
            CmpOp::Gt => o.is_gt(),
            CmpOp::Ge => o.is_ge(),
        }
    }
}

/// What an operation works on.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Operand {
    /// A condition whose value is known when the schema is loaded.
    Bool(bool),
    /// An integer literal.
    Int(i64),
    /// A string literal, by its index in the [`Literals`].
    Text(u32),
    /// A number literal compared with a compared-only number (§6.6), by its
    /// index in the [`Literals`].
    Number(u32),
    /// The value a binder name is bound to, by its index.
    Arg(u32),
    /// A capture, by its index in the clause's captures: present where an
    /// operation reads it (the load checks say so).
    Capture(u32),
    /// The result of an operation of the clause, by its index.
    Op(u32),
}

/// One operation (§7.4).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Op {
    Neg(Operand),
    Add(Operand, Operand),
    Sub(Operand, Operand),
    Mul(Operand, Operand),
    /// Division by a positive literal, rounding down.
    Div(Operand, i64),
    /// The remainder of division by a positive literal, `0..k−1`.
    Mod(Operand, i64),
    /// The code points of a text, the bytes of a byte string, the parts of an array or a map.
    Len(Operand),
    /// Whether a capture took part in the match.
    Has(u32),
    /// `x ?? d`: a capture, or the literal where it took no part.
    Default(u32, Operand),
    Compare(CmpOp, Operand, Operand),
    /// `a in lo..hi`.
    InRange(Operand, Operand, Operand),
    /// `a in { … }`, the set by its index in the [`Literals`].
    InSet(Operand, u32),
    Not(Operand),
    And(Operand, Operand),
    Or(Operand, Operand),
    /// `if c then a else b`.
    If(Operand, Operand, Operand),
    /// Skips the operations after it, so many, unless its condition is the
    /// value given: only one side of `if`, `and` or `or` needs them.
    /// [`super::Builder::clause`] adds these; they have no result.
    Skip(Operand, bool, u32),
}

impl Op {
    /// The operation on `f` of its operands.
    pub(super) fn map(self, mut f: impl FnMut(Operand) -> Operand) -> Op {
        match self {
            Op::Neg(a) => Op::Neg(f(a)),
            Op::Add(a, b) => Op::Add(f(a), f(b)),
            Op::Sub(a, b) => Op::Sub(f(a), f(b)),
            Op::Mul(a, b) => Op::Mul(f(a), f(b)),
            Op::Div(a, k) => Op::Div(f(a), k),
            Op::Mod(a, k) => Op::Mod(f(a), k),
            Op::Len(a) => Op::Len(f(a)),
            Op::Has(c) => Op::Has(c),
            Op::Default(c, d) => Op::Default(c, f(d)),
            Op::Compare(c, a, b) => Op::Compare(c, f(a), f(b)),
            Op::InRange(a, lo, hi) => Op::InRange(f(a), f(lo), f(hi)),
            Op::InSet(a, set) => Op::InSet(f(a), set),
            Op::Not(a) => Op::Not(f(a)),
            Op::And(a, b) => Op::And(f(a), f(b)),
            Op::Or(a, b) => Op::Or(f(a), f(b)),
            Op::If(c, a, b) => Op::If(f(c), f(a), f(b)),
            Op::Skip(c, when, n) => Op::Skip(f(c), when, n),
        }
    }

    /// Whether `test` holds for each of its operands.
    pub(super) fn all(self, mut test: impl FnMut(Operand) -> bool) -> bool {
        let mut holds = true;
        self.map(|x| {
            holds &= test(x);
            x
        });
        holds
    }
}

/// A capture, as the load checks name it: in the match of the `run`-th
/// `is` of a clause, at slot `slot` of its automaton; an integer capture's
/// value is the number its digits spell, read when its range is checked.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Capture {
    pub run: u32,
    pub slot: u32,
    pub int: bool,
}

/// Where a check finds a capture: in the text of the binder name `bind`, its
/// slot counted over those of all matches of the clause, which are there
/// whenever a condition reads it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Located {
    pub bind: u32,
    pub slot: u32,
    pub int: bool,
}

/// The value a binder name is bound to.
#[derive(Debug, Clone, Copy)]
pub(crate) enum Arg<'a> {
    Int(i64),
    Text(&'a str),
    /// Of a byte string its bytes, of an array or a map its parts: how many.
    Count(usize),
    /// A number of `Int`, `UInt64` or `Decimal`.
    Exact(Exact<'a>),
    /// A number of `Float32` or `Float64`.
    Float(f64),
}

/// A number compared by value only, taken apart once for all operations on it.
#[derive(Debug, Clone, Copy)]
pub(crate) struct Exact<'a> {
    parts: Parts<'a>,
    /// The characters of its decoded literal.
    characters: u64,
    /// The steps that a comparison of it takes (§7.5): each character, but
    /// none of a `UInt64`, which has 20 at most.
    steps: u64,
}

impl<'a> Exact<'a> {
    pub fn new(literal: &'a str, counted: bool) -> Exact<'a> {
        let characters = literal.len() as u64;
        Exact { parts: Parts::of(literal), characters, steps: if counted { characters } else { 0 } }
    }
}

/// The result of an operation. An integer is within 64 bits for every text
/// within the default limits (§6.5); a longer one, decoded with a larger
/// limit, can take a sum of its lengths past them, by any number of bits.
#[derive(Debug, Clone, Copy)]
pub(super) enum Done {
    Bool(bool),
    Int(i64),
    /// An integer beyond 64 bits, by its index in the state.
    Wide(u32),
    Text(u32),
    Capture(u32),
}

/// Where a match opened or closed a slot: the byte offset, and the
/// characters before it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Place {
    pub byte: usize,
    pub chars: usize,
}

impl Place {
    /// The place of a slot that took no part in the match.
    pub const ABSENT: Place = Place { byte: usize::MAX, chars: usize::MAX };
}

/// The slots of a clause's matches so far, in order, and the results of its
/// operations. Kept between checks for its buffers.
#[derive(Debug, Default)]
pub(super) struct State {
    /// Each slot's start and end.
    places: Vec<[Place; 2]>,
    /// Each integer capture's value, by slot.
    ints: Vec<i64>,
    /// Where the slots of the last match begin.
    last: usize,
    pub done: Vec<Done>,
    /// The results beyond 64 bits.
    wide: Vec<Wide>,
}

impl State {
    pub fn clear(&mut self, ops: usize) {
        self.places.clear();
        self.ints.clear();
        self.wide.clear();
        // What an earlier check left is never read: each operation runs before what reads it.
        if self.done.len() < ops {
            self.done.resize(ops, Done::Bool(false));
        }
    }

    /// Adds a match, whose `slots` slots `run` fills if the text is accepted: whether it is.
    pub fn matched(&mut self, slots: usize, run: impl FnOnce(&mut [[Place; 2]]) -> bool) -> bool {
        self.last = self.places.len();
        self.places.resize(self.last + slots, [Place::ABSENT; 2]);
        self.ints.resize(self.last + slots, 0);
        run(&mut self.places[self.last..])
    }

    /// Where the slot `slot` of the last match is, if it took part.
    pub fn last(&self, slot: u32) -> Option<[Place; 2]> {
        present(self.places[self.last + slot as usize])
    }

    /// Keeps the value of the integer capture at the slot `slot` of the last match.
    pub fn keep(&mut self, slot: u32, n: i64) {
        self.ints[self.last + slot as usize] = n;
    }
}

fn present(place: [Place; 2]) -> Option<[Place; 2]> {
    (place[0] != Place::ABSENT).then_some(place)
}

/// The value of an integer capture: at most 18 digits (§5.4), so it fits.
pub(super) fn digits(s: &str) -> i64 {
    s.bytes().fold(0, |n, b| n * 10 + i64::from(b - b'0'))
}

/// What operations read.
#[derive(Clone, Copy)]
pub(super) struct Env<'e, 'a> {
    pub literals: &'a Literals,
    pub args: &'e [Arg<'a>],
    pub captures: &'e [Located],
}

/// An operand's value.
#[derive(Debug, Clone, Copy)]
enum V<'e, 'a> {
    Bool,
    Int(i64),
    /// An integer beyond 64 bits.
    Wide(&'e Wide),
    Text(&'a str),
    /// A string literal, by its index: two are compared by it.
    Literal(u32),
    Count(usize),
    Exact(&'e Exact<'a>),
    Float(f64),
    Number(u32),
}

impl<'e, 'a> Env<'e, 'a> {
    /// Runs the operations `range` of `ops`, each result put in the state.
    /// The characters read by comparisons are added to `steps` (§7.5).
    pub fn run(&self, ops: &[Op], range: std::ops::Range<usize>, state: &mut State, steps: &mut u64) {
        let mut i = range.start;
        while i < range.end {
            match ops[i] {
                Op::Skip(c, when, n) => i += if self.holds(c, state) == when { 0 } else { n as usize },
                op => state.done[i] = self.apply(op, state, steps),
            }
            i += 1;
        }
    }

    /// Whether the condition `x` holds.
    pub fn holds(&self, x: Operand, state: &State) -> bool {
        match x {
            Operand::Bool(b) => b,
            Operand::Op(i) => matches!(state.done[i as usize], Done::Bool(true)),
            _ => false,
        }
    }

    /// The result of `op`; that of one on literals alone doesn't read the state.
    #[inline]
    pub fn apply(&self, op: Op, state: &mut State, steps: &mut u64) -> Done {
        let holds = |x| self.holds(x, state);
        match op {
            Op::Neg(a) => self.integer(Operand::Int(0), a, i64::checked_sub, Wide::minus, state),
            Op::Add(a, b) => self.integer(a, b, i64::checked_add, Wide::plus, state),
            Op::Sub(a, b) => self.integer(a, b, i64::checked_sub, Wide::minus, state),
            Op::Mul(a, b) => self.integer(a, b, i64::checked_mul, Wide::times, state),
            Op::Div(a, k) => self.integer(a, Operand::Int(k), i64::checked_div_euclid, |a, _| a.divided(k).0, state),
            Op::Mod(a, k) => self.integer(a, Operand::Int(k), i64::checked_rem_euclid, |a, _| a.divided(k).1, state),
            Op::Len(a) => Done::Int(self.len(a, state, steps) as i64),
            Op::Has(c) => Done::Bool(self.place(c, state).is_some()),
            Op::Default(c, d) => self.done(if self.place(c, state).is_some() { Operand::Capture(c) } else { d }, state),
            Op::Compare(c, a, b) => Done::Bool(match (self.int(a, state), self.int(b, state)) {
                (Some(a), Some(b)) => c.holds(a.cmp(&b)),
                _ => self.compare(c, self.value(a, state), self.value(b, state), steps),
            }),
            Op::InRange(a, lo, hi) => {
                Done::Bool(match (self.int(a, state), self.int(lo, state), self.int(hi, state)) {
                    (Some(a), Some(lo), Some(hi)) => lo <= a && a <= hi,
                    _ => {
                        let [a, lo, hi] = [a, lo, hi].map(|x| self.value(x, state));
                        // `a` is counted once, though both comparisons read it (§7.5).
                        let once = if let V::Exact(a) = a { a.steps } else { 0 };
                        let holds = self.compare(CmpOp::Le, lo, a, steps);
                        holds && {
                            *steps -= once;
                            self.compare(CmpOp::Le, a, hi, steps)
                        }
                    }
                })
            }
            Op::InSet(a, set) => Done::Bool(match (self.int(a, state), self.literals.set(set)) {
                (Some(n), Set::Ints(ints)) => ints.binary_search(&n).is_ok(),
                (_, set) => self.member(self.value(a, state), set, steps),
            }),
            Op::Not(a) => Done::Bool(!holds(a)),
            Op::And(a, b) => Done::Bool(holds(a) && holds(b)),
            Op::Or(a, b) => Done::Bool(holds(a) || holds(b)),
            Op::If(c, a, b) => self.done(if holds(c) { a } else { b }, state),
            Op::Skip(..) => Done::Bool(false),
        }
    }

    /// The operand `x`, if it is an integer within 64 bits.
    #[inline]
    fn int(&self, x: Operand, state: &State) -> Option<i64> {
        match x {
            Operand::Int(n) => Some(n),
            Operand::Op(i) => match state.done[i as usize] {
                Done::Int(n) => Some(n),
                _ => None,
            },
            Operand::Capture(c) => {
                let Located { slot, int, .. } = self.captures[c as usize];
                int.then(|| state.ints[slot as usize])
            }
            Operand::Arg(i) => match self.args[i as usize] {
                Arg::Int(n) => Some(n),
                _ => None,
            },
            _ => None,
        }
    }

    /// Two integers combined, in 64 bits where they and the result fit.
    #[inline]
    fn integer(
        &self,
        a: Operand,
        b: Operand,
        narrow: impl Fn(i64, i64) -> Option<i64>,
        wide: impl Fn(&Wide, &Wide) -> Wide,
        state: &mut State,
    ) -> Done {
        if let (Some(a), Some(b)) = (self.int(a, state), self.int(b, state))
            && let Some(n) = narrow(a, b)
        {
            return Done::Int(n);
        }
        self.beyond(a, b, wide, state)
    }

    /// Two integers combined, where they or the result may be beyond 64 bits.
    #[cold]
    #[inline(never)]
    fn beyond(&self, a: Operand, b: Operand, wide: impl Fn(&Wide, &Wide) -> Wide, state: &mut State) -> Done {
        let whole = |x| match self.value(x, state) {
            V::Int(n) => n.into(),
            V::Wide(n) => n.clone(),
            _ => 0.into(),
        };
        let n = wide(&whole(a), &whole(b));
        n.narrow().map_or_else(
            || {
                state.wide.push(n);
                Done::Wide(state.wide.len() as u32 - 1)
            },
            Done::Int,
        )
    }

    /// The operand `x` as a result.
    #[inline]
    fn done(&self, x: Operand, state: &State) -> Done {
        match (self.int(x, state), x) {
            (Some(n), _) => Done::Int(n),
            (_, Operand::Op(i)) => state.done[i as usize],
            (_, Operand::Capture(c)) => Done::Capture(c),
            (_, Operand::Text(i)) => Done::Text(i),
            (_, x) => Done::Bool(self.holds(x, state)),
        }
    }

    fn value<'s>(&self, x: Operand, state: &'s State) -> V<'s, 'a>
    where
        'e: 's,
    {
        match x {
            Operand::Bool(_) => V::Bool,
            Operand::Int(n) => V::Int(n),
            Operand::Text(i) => V::Literal(i),
            Operand::Number(i) => V::Number(i),
            Operand::Arg(i) => match &self.args[i as usize] {
                &Arg::Int(n) => V::Int(n),
                &Arg::Text(s) => V::Text(s),
                &Arg::Count(n) => V::Count(n),
                Arg::Exact(x) => V::Exact(x),
                &Arg::Float(x) => V::Float(x),
            },
            Operand::Capture(c) => self.capture(c, state),
            Operand::Op(i) => match state.done[i as usize] {
                Done::Bool(_) => V::Bool,
                Done::Int(n) => V::Int(n),
                Done::Wide(i) => V::Wide(&state.wide[i as usize]),
                Done::Text(i) => V::Literal(i),
                Done::Capture(c) => self.capture(c, state),
            },
        }
    }

    /// Where a capture is, if it took part in the match.
    fn place(&self, c: u32, state: &State) -> Option<[Place; 2]> {
        present(state.places[self.captures[c as usize].slot as usize])
    }

    #[inline]
    fn capture(&self, c: u32, state: &State) -> V<'e, 'a> {
        let Located { bind, slot, int } = self.captures[c as usize];
        // Read only where it took part.
        match int {
            true => V::Int(state.ints[slot as usize]),
            false => self.text(bind, present(state.places[slot as usize])),
        }
    }

    fn text(&self, bind: u32, place: Option<[Place; 2]>) -> V<'e, 'a> {
        match (place, self.args[bind as usize]) {
            (Some([start, end]), Arg::Text(text)) => V::Text(&text[start.byte..end.byte]),
            _ => V::Bool,
        }
    }

    /// The length of the operand `x`: known for a literal and for a capture,
    /// whose place says it; the characters of a text are counted (§7.5).
    fn len(&self, x: Operand, state: &State, steps: &mut u64) -> usize {
        let capture = |c| self.place(c, state).map_or(0, |[start, end]| end.chars - start.chars);
        match x {
            Operand::Capture(c) => capture(c),
            Operand::Op(i) => match state.done[i as usize] {
                Done::Capture(c) => capture(c),
                Done::Text(t) => self.literals.text(t).chars,
                _ => 0,
            },
            x => match self.value(x, state) {
                V::Text(s) => {
                    *steps += s.len() as u64;
                    s.chars().count()
                }
                V::Literal(t) => self.literals.text(t).chars,
                V::Count(n) => n,
                _ => 0,
            },
        }
    }

    /// Whether `a c b` holds, where one isn't an integer within 64 bits. A text is compared by its length first, and
    /// reads at most its own bytes; so does a number, by its digits.
    #[inline(never)]
    fn compare(&self, c: CmpOp, a: V, b: V, steps: &mut u64) -> bool {
        let read = |steps: &mut u64, s: &str| *steps += s.len() as u64;
        let text = |i: u32| self.literals.text(i).text.as_str();
        let number = |i: u32| self.literals.number(i);
        let order = match (a, b) {
            (V::Int(x), V::Int(y)) => Some(x.cmp(&y)),
            (V::Wide(x), V::Wide(y)) => Some(x.cmp(y)),
            (V::Wide(x), V::Int(y)) => Some(x.cmp(&y.into())),
            (V::Int(x), V::Wide(y)) => Some(Wide::from(x).cmp(y)),
            (V::Literal(x), V::Literal(y)) => return equal(c, x == y),
            (V::Text(x), V::Text(y)) => {
                read(steps, x);
                return equal(c, x == y);
            }
            (V::Text(x), V::Literal(y)) | (V::Literal(y), V::Text(x)) => {
                read(steps, x);
                return equal(c, x == text(y));
            }
            (V::Exact(x), V::Exact(y)) => {
                // An argument compared with itself is read once (§7.5).
                *steps += if std::ptr::eq(x, y) { x.steps } else { x.steps + y.steps };
                Some(x.parts.cmp(&y.parts))
            }
            (V::Exact(x), V::Number(y)) => {
                *steps += x.steps;
                Some(x.parts.cmp(&number(y).parts()))
            }
            (V::Number(x), V::Exact(y)) => {
                *steps += y.steps;
                Some(number(x).parts().cmp(&y.parts))
            }
            (V::Float(x), V::Float(y)) => x.partial_cmp(&y),
            (V::Float(x), V::Number(y)) => x.partial_cmp(&number(y).float),
            (V::Number(x), V::Float(y)) => number(x).float.partial_cmp(&y),
            _ => None,
        };
        order.is_some_and(|o| c.holds(o))
    }

    /// Whether `a`, no integer within 64 bits, is an element of `set`: a search in its sorted elements (§7.4).
    fn member(&self, a: V, set: &Set, steps: &mut u64) -> bool {
        let literals = self.literals;
        let find = |ids: &[u32], order: &dyn Fn(u32) -> Ordering| ids.binary_search_by(|&i| order(i)).is_ok();
        match (a, set) {
            (V::Literal(i), Set::Texts { by_index, .. }) => by_index.binary_search(&i).is_ok(),
            (V::Text(s), Set::Texts { by_text, .. }) => {
                *steps += s.len() as u64 * set.operations();
                find(by_text, &|i| literals.text(i).order(s))
            }
            (V::Exact(x), Set::Numbers(ids)) => {
                *steps += x.characters * set.operations();
                find(ids, &|i| literals.number(i).parts().cmp(&x.parts))
            }
            // Never a NaN: it fails the condition first (§6.6).
            (V::Float(x), Set::Numbers(ids)) => {
                find(ids, &|i| literals.number(i).float.partial_cmp(&x).unwrap_or(Ordering::Less))
            }
            _ => false,
        }
    }
}

fn equal(c: CmpOp, same: bool) -> bool {
    match c {
        CmpOp::Eq => same,
        CmpOp::Ne => !same,
        // Texts have no order (§6.2).
        _ => false,
    }
}
