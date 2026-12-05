//! A condition, compiled: a flat list of operations on a stack, with every
//! call inlined (spec/rules.md §6.4: "as if the body were written there").
//! It is evaluated in a form derived from that list when it is made
//! ([`Code`]): a loop over at most 4096 operations (§7.4, §9.6), however
//! deep the condition nests; nothing in it can fail (§9.4).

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
    /// `if c then a else b`: the three on the stack (nothing can fail,
    /// §9.4, so evaluating the branch taken alone is the same).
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
    binds: &'e [V<'a>],
    runs: &'e Runs,
    captures: &'e [CapLoc],
    /// The last match, by its index, found once.
    last: Option<(usize, Match<'a, 'e>)>,
}

impl<'e, 'a> Env<'e, 'a> {
    pub fn new(binds: &'e [V<'a>], runs: &'e Runs, captures: &'e [CapLoc]) -> Env<'e, 'a> {
        let last = runs.len().checked_sub(1).and_then(|i| Some((i, runs.get(binds, i)?)));
        Env { binds, runs, captures, last }
    }

    /// [`Env::new`], with the last match already found: `last`, the match at `index`.
    pub fn at(
        binds: &'e [V<'a>],
        runs: &'e Runs,
        captures: &'e [CapLoc],
        index: usize,
        last: Match<'a, 'e>,
    ) -> Env<'e, 'a> {
        Env { binds, runs, captures, last: Some((index, last)) }
    }

    /// The match a capture is in.
    #[inline]
    fn matched(&self, run: u32) -> Option<Match<'a, 'e>> {
        match self.last {
            Some((i, m)) if i == run as usize => Some(m),
            _ => self.runs.get(self.binds, run as usize),
        }
    }

    #[inline]
    fn capture(&self, i: u32) -> Option<V<'a>> {
        let loc = self.captures[i as usize];
        let m = self.matched(loc.run)?;
        match loc.int {
            true => m.int(loc.slot).map(V::Int),
            false => m.span(loc.slot).map(V::Text),
        }
    }

    /// A capture's value as an operation reads it: present (the load
    /// checks say so), else `False`.
    #[inline]
    fn value(&self, i: u32) -> V<'a> {
        self.capture(i).unwrap_or(V::Bool(false))
    }

    /// Whether a capture took part in the match.
    fn has(&self, i: u32) -> bool {
        let loc = self.captures[i as usize];
        self.matched(loc.run).is_some_and(|m| m.bounds(loc.slot).is_some())
    }
}

/// The matches of a clause's `is` conditions so far, in order: for each,
/// the binder name whose text it matched and where its offsets begin in
/// `offsets` (each slot's start and end, [`ABSENT`] where it took no part).
#[derive(Debug, Default)]
pub(crate) struct Runs {
    matches: Vec<(u32, usize)>,
    offsets: Vec<usize>,
}

impl Runs {
    pub fn clear(&mut self) {
        self.matches.clear();
        self.offsets.clear();
    }

    pub fn len(&self) -> usize {
        self.matches.len()
    }

    /// Matches the text of the binder name `bind` with `run`, which adds
    /// the offsets to the end of the buffer it is given if it matches
    /// ([`super::Automaton::run_append`]): whether it matched, and if so the
    /// match is added.
    pub fn push(&mut self, bind: u32, run: impl FnOnce(&mut Vec<usize>) -> bool) -> bool {
        let base = self.offsets.len();
        let matched = run(&mut self.offsets);
        if matched {
            self.matches.push((bind, base));
        }
        matched
    }

    /// The match `run`, if the binder name it read is bound to a text.
    pub fn get<'a>(&self, binds: &[V<'a>], run: usize) -> Option<Match<'a, '_>> {
        let &(bind, base) = self.matches.get(run)?;
        let end = self.matches.get(run + 1).map_or(self.offsets.len(), |&(_, next)| next);
        match binds.get(bind as usize)? {
            V::Text(text) => Some(Match { text, offsets: self.offsets.get(base..end)? }),
            _ => None,
        }
    }
}

/// A match of an `is` condition: the text it read, and each slot's start
/// and end in it.
#[derive(Debug, Clone, Copy)]
pub(crate) struct Match<'a, 'r> {
    text: &'a str,
    offsets: &'r [usize],
}

impl<'a> Match<'a, '_> {
    /// Where the slot `slot` is, if it took part.
    pub fn bounds(&self, slot: u32) -> Option<(usize, usize)> {
        let at = 2 * slot as usize;
        match self.offsets.get(at..at + 2)? {
            &[start, end] if start != ABSENT => Some((start, end)),
            _ => None,
        }
    }

    /// The text of the slot `slot`, if it took part.
    pub fn span(&self, slot: u32) -> Option<&'a str> {
        let (start, end) = self.bounds(slot)?;
        self.text.get(start..end)
    }

    /// The value of the integer capture at the slot `slot`, if it took part.
    pub fn int(&self, slot: u32) -> Option<i64> {
        let (start, end) = self.bounds(slot)?;
        self.text.as_bytes().get(start..end).map(digits)
    }
}

/// Room for the values conditions put on their stack, made once per
/// check: enough for most conditions.
pub(crate) struct Room<'a>([V<'a>; 8]);

impl<'a> Room<'a> {
    pub fn new() -> Room<'a> {
        Room([V::Bool(false); 8])
    }
}

/// The stack conditions are evaluated on, with room for the most values
/// the code has on it at once.
struct Stack<'s, 'a> {
    slots: &'s mut [V<'a>],
    len: usize,
}

impl<'a> Stack<'_, 'a> {
    fn push(&mut self, v: V<'a>) {
        if let Some(slot) = self.slots.get_mut(self.len) {
            *slot = v;
            self.len += 1;
        }
    }

    /// The value on top, taken off; `False` on an empty stack (a program
    /// that loaded never pops one).
    fn pop(&mut self) -> V<'a> {
        let Some(len) = self.len.checked_sub(1) else { return V::Bool(false) };
        self.len = len;
        self.slots[len]
    }
}

/// The value of an integer capture: at most 18 digits (§5.4), so it fits.
fn digits(s: &[u8]) -> i64 {
    s.iter().fold(0, |n, &b| n * 10 + i64::from(b - b'0'))
}

/// A condition: its operations, as a program's bytes carry them, and the
/// form it is evaluated in, derived from them when it is made. That form
/// folds constants, compares with a literal in one step, and jumps over
/// what can't change the result: the other side of `and` and `or` once
/// one side decides, the branch of `if` not taken. Nothing in a condition
/// can fail (§9.4), so skipping it changes nothing but the time.
#[derive(Clone)]
pub struct Code {
    ops: Vec<Op>,
    run: Vec<Ins>,
    /// The most values on the stack at once.
    depth: usize,
}

impl Code {
    pub fn new(ops: Vec<Op>) -> Code {
        let run = lower(&ops);
        let depth = depth(&run);
        Code { ops, run, depth }
    }

    /// The operations it was made of.
    pub fn ops(&self) -> &[Op] {
        &self.ops
    }
}

impl PartialEq for Code {
    fn eq(&self, other: &Code) -> bool {
        self.ops == other.ops
    }
}

impl Eq for Code {}

impl std::fmt::Debug for Code {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        self.ops.fmt(f)
    }
}

/// An operation of the evaluated form: an [`Op`], a fused one, or a jump
/// (to an index in the code).
#[derive(Debug, Clone, PartialEq)]
enum Ins {
    Bool(bool),
    Int(i64),
    Text(Box<str>),
    Lit(Box<str>),
    Arg(u32),
    Cap(u32),
    Has(u32),
    DefaultInt(u32, i64),
    DefaultText(u32, Box<str>),
    Len,
    Neg,
    Add,
    Sub,
    Mul,
    Div(i64),
    Mod(i64),
    Cmp(CmpOp),
    /// `a op k`.
    CmpInt(CmpOp, i64),
    /// `a op "t"`.
    CmpText(CmpOp, Box<str>),
    InRange,
    /// `a in lo..hi`, `hi` on the stack.
    InRangeFrom(i64),
    /// `a in lo..hi`.
    InRangeInt(i64, i64),
    InSet(Box<[Literal]>),
    /// `a mod k op j`.
    ModCmp(i64, CmpOp, i64),
    /// The operations above on a capture, which they read themselves.
    CapLen(u32),
    CapMod(u32, i64),
    CapModCmp(u32, i64, CmpOp, i64),
    CapCmpInt(u32, CmpOp, i64),
    CapCmpText(u32, CmpOp, Box<str>),
    CapInSet(u32, Box<[Literal]>),
    Not,
    And,
    Or,
    Select,
    /// The left side of `and`, taken off: if false, `False` and a jump past the right side.
    AndThen(u32),
    /// The left side of `or`: if true, kept and a jump past the right side; else taken off.
    OrElse(u32),
    /// The condition of `if`, taken off: if false, a jump to the `else` branch.
    Unless(u32),
    /// A condition, taken off: if true, a jump.
    When(u32),
    Jump(u32),
}

impl Ins {
    fn of(op: &Op) -> Ins {
        match op {
            Op::Int(n) => Ins::Int(*n),
            Op::Text(s) => Ins::Text(s.as_str().into()),
            Op::Lit(s) => Ins::Lit(s.as_str().into()),
            Op::Arg(i) => Ins::Arg(*i),
            Op::Cap(i) => Ins::Cap(*i),
            Op::Has(i) => Ins::Has(*i),
            Op::Default(i, Literal::Text(t)) => Ins::DefaultText(*i, t.as_str().into()),
            Op::Default(i, Literal::Num(n)) => Ins::DefaultInt(*i, n.value.unwrap_or(0)),
            Op::Len => Ins::Len,
            Op::Neg => Ins::Neg,
            Op::Add => Ins::Add,
            Op::Sub => Ins::Sub,
            Op::Mul => Ins::Mul,
            Op::Div(k) => Ins::Div(*k),
            Op::Mod(k) => Ins::Mod(*k),
            Op::Cmp(c) => Ins::Cmp(*c),
            Op::InRange => Ins::InRange,
            Op::InSet(set) => Ins::InSet(set.as_slice().into()),
            Op::Not => Ins::Not,
            Op::And => Ins::And,
            Op::Or => Ins::Or,
            Op::Select => Ins::Select,
        }
    }

    /// How many values it takes off the stack (it puts one back), outside jumps.
    fn arity(&self) -> usize {
        match self {
            Ins::Bool(_)
            | Ins::Int(_)
            | Ins::Text(_)
            | Ins::Lit(_)
            | Ins::Arg(_)
            | Ins::Cap(_)
            | Ins::Has(_)
            | Ins::DefaultInt(..)
            | Ins::DefaultText(..)
            | Ins::CapLen(_)
            | Ins::CapMod(..)
            | Ins::CapModCmp(..)
            | Ins::CapCmpInt(..)
            | Ins::CapCmpText(..)
            | Ins::CapInSet(..) => 0,
            Ins::Len
            | Ins::Neg
            | Ins::Div(_)
            | Ins::Mod(_)
            | Ins::CmpInt(..)
            | Ins::CmpText(..)
            | Ins::ModCmp(..)
            | Ins::InRangeInt(..)
            | Ins::InSet(_)
            | Ins::Not => 1,
            Ins::Add | Ins::Sub | Ins::Mul | Ins::Cmp(_) | Ins::InRangeFrom(_) | Ins::And | Ins::Or => 2,
            Ins::InRange | Ins::Select => 3,
            Ins::AndThen(_) | Ins::OrElse(_) | Ins::Unless(_) | Ins::When(_) | Ins::Jump(_) => 0,
        }
    }

    /// The value of a constant: a literal pushed, not read from the value.
    fn constant(&self) -> Option<V<'_>> {
        match self {
            Ins::Bool(b) => Some(V::Bool(*b)),
            Ins::Int(n) => Some(V::Int(*n)),
            Ins::Text(s) => Some(V::Text(s)),
            Ins::Lit(s) => Some(V::Lit(s)),
            _ => None,
        }
    }
}

/// The evaluated form of `ops`: folded, then with jumps. Operations that
/// don't form one value (no loaded program has them) are kept as they are,
/// evaluated as they always were.
fn lower(ops: &[Op]) -> Vec<Ins> {
    fold(ops).map(jumps).unwrap_or_else(|| ops.iter().map(Ins::of).collect())
}

/// The most values evaluated code has on the stack at once: at most as
/// many as when every operation runs, jumps or not.
fn depth(code: &[Ins]) -> usize {
    let (mut len, mut most) = (0usize, 0);
    for ins in code {
        len = match ins {
            Ins::AndThen(_) | Ins::OrElse(_) | Ins::Unless(_) | Ins::When(_) => len.saturating_sub(1),
            Ins::Jump(_) => len,
            _ => len.saturating_sub(ins.arity()) + 1,
        };
        most = most.max(len);
    }
    // Code that takes off what it doesn't have ends on one value, `False`.
    most.max(1)
}

/// Where the operands of the operation at the end of `starts` begin, taken
/// off `starts`; None if there are fewer values.
fn operands(starts: &mut Vec<usize>, n: usize) -> Option<Vec<usize>> {
    let at = starts.len().checked_sub(n)?;
    Some(starts.split_off(at))
}

/// `ops` with constants folded and comparisons with a literal fused, still
/// in postfix order; None unless they form exactly one value.
fn fold(ops: &[Op]) -> Option<Vec<Ins>> {
    let mut out: Vec<Ins> = Vec::with_capacity(ops.len());
    // Where each value on the stack begins in `out`.
    let mut starts: Vec<usize> = Vec::new();
    for op in ops {
        let ins = Ins::of(op);
        let args = operands(&mut starts, ins.arity())?;
        let start = args.first().copied().unwrap_or(out.len());
        // The operand that is one constant, by its place.
        let single = |j: usize| {
            let end = args.get(j + 1).copied().unwrap_or(out.len());
            (end == args[j] + 1).then(|| out[args[j]].constant()).flatten()
        };
        let consts: Option<Vec<V>> = (0..args.len()).map(single).collect();
        let folded = match (&ins, consts) {
            (_, Some(vs)) if !vs.is_empty() => constant(&ins, &vs),
            _ => None,
        };
        let int = |j: usize| match single(j) {
            Some(V::Int(n)) => Some(n),
            _ => None,
        };
        let text = |j: usize| match single(j) {
            Some(V::Text(t)) => Some(Box::<str>::from(t)),
            _ => None,
        };
        match (folded, &ins) {
            (Some(c), _) => {
                out.truncate(start);
                out.push(c);
            }
            (None, Ins::Select) if single(0).is_some() => {
                let taken = match single(0) {
                    Some(V::Bool(true)) => args[1]..args[2],
                    _ => args[2]..out.len(),
                };
                let branch: Vec<Ins> = out.drain(taken).collect();
                out.truncate(start);
                out.extend(branch);
            }
            (None, Ins::Cmp(c)) if int(1).is_some() => {
                let k = int(1).unwrap_or(0);
                out.truncate(args[1]);
                unary(&mut out, Ins::CmpInt(*c, k));
            }
            (None, Ins::Cmp(c)) if int(0).is_some() => {
                let k = int(0).unwrap_or(0);
                out.remove(args[0]);
                unary(&mut out, Ins::CmpInt(flip(*c), k));
            }
            (None, Ins::Cmp(c)) if text(1).is_some() => {
                let t = text(1).unwrap_or_default();
                out.truncate(args[1]);
                unary(&mut out, Ins::CmpText(*c, t));
            }
            (None, Ins::Cmp(c)) if text(0).is_some() => {
                let t = text(0).unwrap_or_default();
                out.remove(args[0]);
                unary(&mut out, Ins::CmpText(flip(*c), t));
            }
            (None, Ins::InRange) if int(1).is_some() && int(2).is_some() => {
                let (lo, hi) = (int(1).unwrap_or(0), int(2).unwrap_or(0));
                out.truncate(args[1]);
                out.push(Ins::InRangeInt(lo, hi));
            }
            (None, Ins::InRange) if int(1).is_some() => {
                let lo = int(1).unwrap_or(0);
                out.remove(args[1]);
                out.push(Ins::InRangeFrom(lo));
            }
            (None, _) if args.len() == 1 => unary(&mut out, ins),
            (None, _) => out.push(ins),
        }
        starts.push(start);
    }
    (starts.len() == 1).then_some(out)
}

/// Adds the operation `ins` on one value, the last in `out`: where that is
/// a capture and `ins` reads it itself, in its place.
fn unary(out: &mut Vec<Ins>, ins: Ins) {
    let fused = match (out.last(), ins) {
        (Some(&Ins::Cap(i)), Ins::Len) => Ok(Ins::CapLen(i)),
        (Some(&Ins::Cap(i)), Ins::Mod(k)) => Ok(Ins::CapMod(i, k)),
        (Some(&Ins::Mod(k)), Ins::CmpInt(c, j)) => Ok(Ins::ModCmp(k, c, j)),
        (Some(&Ins::CapMod(i, k)), Ins::CmpInt(c, j)) => Ok(Ins::CapModCmp(i, k, c, j)),
        (Some(&Ins::Cap(i)), Ins::CmpInt(c, k)) => Ok(Ins::CapCmpInt(i, c, k)),
        (Some(&Ins::Cap(i)), Ins::CmpText(c, t)) => Ok(Ins::CapCmpText(i, c, t)),
        (Some(&Ins::Cap(i)), Ins::InSet(set)) => Ok(Ins::CapInSet(i, set)),
        (_, ins) => Err(ins),
    };
    match fused {
        Ok(ins) => {
            out.pop();
            out.push(ins);
        }
        Err(ins) => out.push(ins),
    }
}

/// The value of `ins` on constants, if it is a boolean or an integer.
fn constant(ins: &Ins, args: &[V]) -> Option<Ins> {
    if matches!(ins, Ins::Div(k) | Ins::Mod(k) if *k <= 0) {
        return None;
    }
    let code: Vec<Ins> = args
        .iter()
        .map(|&v| match v {
            V::Int(n) => Ins::Int(n),
            V::Text(s) => Ins::Text(s.into()),
            V::Lit(s) => Ins::Lit(s.into()),
            // Constants are of these kinds.
            _ => Ins::Bool(matches!(v, V::Bool(true))),
        })
        .chain([ins.clone()])
        .collect();
    let runs = Runs::default();
    let env = Env::new(&[], &runs, &[]);
    match run(&code, code.len(), &env, &mut Room::new()) {
        V::Bool(b) => Some(Ins::Bool(b)),
        V::Int(n) => Some(Ins::Int(n)),
        _ => None,
    }
}

/// The comparison with its operands swapped.
fn flip(c: CmpOp) -> CmpOp {
    match c {
        CmpOp::Lt => CmpOp::Gt,
        CmpOp::Le => CmpOp::Ge,
        CmpOp::Gt => CmpOp::Lt,
        CmpOp::Ge => CmpOp::Le,
        same => same,
    }
}

/// Postfix code, one value, with `and`, `or` and `if` turned into jumps:
/// `a b and` is `a AndThen(→end) b`, `a b or` is `a OrElse(→end) b`, and
/// `c a b if` is `c Unless(→b) a Jump(→end) b`.
fn jumps(post: Vec<Ins>) -> Vec<Ins> {
    /// Where a jump goes: on after the operation at a position, or to the
    /// operation at a position.
    #[derive(Clone, Copy)]
    enum To {
        After(usize),
        At(usize),
    }
    /// A jump to put before an operation: which one, and where it goes.
    #[derive(Clone, Copy)]
    struct Jump {
        make: fn(u32) -> Ins,
        to: To,
    }
    let n = post.len();
    // The jump to put before each position: at most one, as an operand
    // that isn't first begins no other operand that isn't first.
    let mut before: Vec<Option<Jump>> = vec![None; n];
    let mut starts: Vec<usize> = Vec::new();
    for (i, ins) in post.iter().enumerate() {
        let args = operands(&mut starts, ins.arity()).unwrap_or_default();
        match (ins, args.as_slice()) {
            (Ins::And, &[_, b]) => before[b] = Some(Jump { make: Ins::AndThen, to: To::After(i) }),
            (Ins::Or, &[_, b]) => before[b] = Some(Jump { make: Ins::OrElse, to: To::After(i) }),
            (Ins::Select, &[_, a, b]) => {
                before[a] = Some(Jump { make: Ins::Unless, to: To::At(b) });
                before[b] = Some(Jump { make: Ins::Jump, to: To::After(i) });
            }
            _ => {}
        }
        starts.push(args.first().copied().unwrap_or(i));
    }
    let dropped = |ins: &Ins| matches!(ins, Ins::And | Ins::Or | Ins::Select);
    // Each position's new index: of the jump before it, and of its operation.
    let mut jump_at = vec![0; n + 1];
    let mut op_at = vec![0; n + 1];
    let mut next = 0;
    for p in 0..=n {
        jump_at[p] = next;
        next += usize::from(before.get(p).is_some_and(Option::is_some));
        op_at[p] = next;
        next += usize::from(post.get(p).is_some_and(|ins| !dropped(ins)));
    }
    let index = |to: To| match to {
        // Past the operation: to the jump before the next position, if any.
        To::After(i) => jump_at[i + 1] as u32,
        To::At(p) => op_at[p] as u32,
    };
    let mut out = Vec::with_capacity(next);
    for (ins, jump) in post.into_iter().zip(before) {
        if let Some(Jump { make, to }) = jump {
            out.push(make(index(to)));
        }
        if !dropped(&ins) {
            out.push(ins);
        }
    }
    let threaded: Vec<Ins> = out.iter().map(|ins| thread(&out, ins)).collect();
    threaded
}

/// A jump that goes where the jumps it lands on would take it (all go
/// forward): past a `Jump`; from `and` to the `if` or `and` that reads its
/// `False`; from `or` past the `if` that reads its `True`, or to the `or`
/// that reads it.
fn thread(code: &[Ins], ins: &Ins) -> Ins {
    let land = |mut to: u32| {
        while let Some(Ins::Jump(next)) = code.get(to as usize) {
            to = *next;
        }
        to
    };
    match *ins {
        Ins::Jump(to) => Ins::Jump(land(to)),
        Ins::Unless(to) => Ins::Unless(land(to)),
        Ins::When(to) => Ins::When(land(to)),
        Ins::AndThen(to) => {
            let mut to = land(to);
            loop {
                match code.get(to as usize) {
                    Some(&Ins::AndThen(next)) => to = land(next),
                    Some(&Ins::Unless(next)) => return Ins::Unless(land(next)),
                    _ => return Ins::AndThen(to),
                }
            }
        }
        Ins::OrElse(to) => {
            let mut to = land(to);
            loop {
                match code.get(to as usize) {
                    Some(&Ins::OrElse(next)) => to = land(next),
                    Some(&Ins::Unless(_)) => return Ins::When(land(to + 1)),
                    _ => return Ins::OrElse(to),
                }
            }
        }
        ref other => other.clone(),
    }
}

/// Evaluates a condition.
#[inline]
pub(crate) fn eval<'a>(code: &'a Code, env: &Env<'_, 'a>, room: &mut Room<'a>) -> bool {
    boolean(run(&code.run, code.depth, env, room))
}

/// The value of evaluated code: the value on top of the stack at the end;
/// `depth` values at most are on it at once, in `room` if they fit.
#[inline]
fn run<'a>(code: &'a [Ins], depth: usize, env: &Env<'_, 'a>, room: &mut Room<'a>) -> V<'a> {
    let mut heap = Vec::new();
    let slots = match depth <= room.0.len() {
        true => &mut room.0[..],
        false => {
            heap.resize(depth, V::Bool(false));
            &mut heap[..]
        }
    };
    let mut stack = Stack { slots, len: 0 };
    let mut pc = 0;
    while let Some(ins) = code.get(pc) {
        pc += 1;
        let v = match ins {
            Ins::Bool(b) => V::Bool(*b),
            Ins::Int(n) => V::Int(*n),
            Ins::Text(s) => V::Text(s),
            Ins::Lit(s) => V::Lit(s),
            Ins::Arg(i) => env.binds[*i as usize],
            Ins::Cap(i) => env.value(*i),
            Ins::Has(i) => V::Bool(env.has(*i)),
            Ins::DefaultInt(i, d) => env.capture(*i).unwrap_or(V::Int(*d)),
            Ins::DefaultText(i, d) => env.capture(*i).unwrap_or(V::Text(d)),
            Ins::Len => len(stack.pop()),
            Ins::CapLen(i) => len(env.value(*i)),
            Ins::Neg => V::Int(-int(stack.pop())),
            Ins::Add | Ins::Sub | Ins::Mul => {
                let (b, a) = (int(stack.pop()), int(stack.pop()));
                // The intervals of §6.5, checked at load, prove these can't overflow.
                V::Int(match ins {
                    Ins::Add => a + b,
                    Ins::Sub => a - b,
                    _ => a * b,
                })
            }
            Ins::Div(k) => V::Int(int(stack.pop()).div_euclid(*k)),
            Ins::Mod(k) => V::Int(int(stack.pop()).rem_euclid(*k)),
            Ins::CapMod(i, k) => V::Int(int(env.value(*i)).rem_euclid(*k)),
            Ins::ModCmp(k, c, j) => V::Bool(cmp_int(V::Int(int(stack.pop()).rem_euclid(*k)), *c, *j)),
            Ins::CapModCmp(i, k, c, j) => V::Bool(cmp_int(V::Int(int(env.value(*i)).rem_euclid(*k)), *c, *j)),
            Ins::Cmp(c) => {
                let (b, a) = (stack.pop(), stack.pop());
                V::Bool(holds(*c, order(a, b)))
            }
            Ins::CmpInt(c, k) => V::Bool(cmp_int(stack.pop(), *c, *k)),
            Ins::CapCmpInt(i, c, k) => V::Bool(cmp_int(env.value(*i), *c, *k)),
            Ins::CmpText(c, t) => V::Bool(cmp_text(stack.pop(), *c, t)),
            Ins::CapCmpText(i, c, t) => V::Bool(cmp_text(env.value(*i), *c, t)),
            Ins::InRange => {
                let (hi, lo, a) = (stack.pop(), stack.pop(), stack.pop());
                V::Bool(within(a, lo, hi))
            }
            Ins::InRangeFrom(lo) => {
                let (hi, a) = (stack.pop(), stack.pop());
                V::Bool(within(a, V::Int(*lo), hi))
            }
            Ins::InRangeInt(lo, hi) => V::Bool(within(stack.pop(), V::Int(*lo), V::Int(*hi))),
            Ins::InSet(set) => V::Bool(in_set(stack.pop(), set)),
            Ins::CapInSet(i, set) => V::Bool(in_set(env.value(*i), set)),
            Ins::Not => V::Bool(!boolean(stack.pop())),
            Ins::And | Ins::Or => {
                let (b, a) = (boolean(stack.pop()), boolean(stack.pop()));
                V::Bool(if matches!(ins, Ins::And) { a && b } else { a || b })
            }
            Ins::Select => {
                let (b, a, c) = (stack.pop(), stack.pop(), boolean(stack.pop()));
                if c { a } else { b }
            }
            Ins::AndThen(to) => match boolean(stack.pop()) {
                true => continue,
                false => {
                    pc = *to as usize;
                    V::Bool(false)
                }
            },
            Ins::OrElse(to) => match boolean(stack.pop()) {
                true => {
                    pc = *to as usize;
                    V::Bool(true)
                }
                false => continue,
            },
            Ins::Unless(to) => {
                if !boolean(stack.pop()) {
                    pc = *to as usize;
                }
                continue;
            }
            Ins::When(to) => {
                if boolean(stack.pop()) {
                    pc = *to as usize;
                }
                continue;
            }
            Ins::Jump(to) => {
                pc = *to as usize;
                continue;
            }
        };
        stack.push(v);
    }
    stack.pop()
}

/// The length of a text (code points) or of bytes.
fn len(v: V) -> V {
    V::Int(match v {
        V::Text(s) => s.chars().count() as i64,
        V::Bytes(b) => b.len() as i64,
        _ => 0,
    })
}

/// `a op k`.
#[inline]
fn cmp_int(a: V, c: CmpOp, k: i64) -> bool {
    match a {
        V::Int(a) => holds(c, Some(a.cmp(&k))),
        a => holds(c, order(a, V::Int(k))),
    }
}

/// `a op "t"`.
#[inline]
fn cmp_text(a: V, c: CmpOp, t: &str) -> bool {
    match a {
        V::Text(a) => holds(c, Some(a.cmp(t))),
        a => holds(c, order(a, V::Text(t))),
    }
}

/// `a in { … }`.
#[inline]
fn in_set(a: V, set: &[Literal]) -> bool {
    set.iter().any(|l| member(a, l))
}

/// `a in lo..hi`: both ends included.
fn within(a: V, lo: V, hi: V) -> bool {
    match (a, lo, hi) {
        (V::Int(a), V::Int(lo), V::Int(hi)) => lo <= a && a <= hi,
        _ => holds(CmpOp::Le, order(lo, a)) && holds(CmpOp::Le, order(a, hi)),
    }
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

#[cfg(test)]
mod lowering {
    use super::{CmpOp, Code, Env, Ins, Literal, Number, Op, Room, Runs, V, boolean, run};

    /// The value of `ops` as it always was, every operation run.
    fn plain(ops: &[Op], binds: &[V]) -> bool {
        let code: Vec<Ins> = ops.iter().map(Ins::of).collect();
        let runs = Runs::default();
        boolean(run(&code, code.len(), &Env::new(binds, &runs, &[]), &mut Room::new()))
    }

    /// The value of `ops` in their evaluated form.
    fn lowered(ops: &[Op], binds: &[V]) -> bool {
        let code = Code::new(ops.to_vec());
        let runs = Runs::default();
        boolean(run(&code.run, code.depth, &Env::new(binds, &runs, &[]), &mut Room::new()))
    }

    /// `y mod 4 == 0 and (y mod 100 != 0 or y mod 400 == 0)`, `y` the bind at `at`.
    fn leap(y: u32) -> Vec<Op> {
        let divides = |k: i64, c: CmpOp| [Op::Arg(y), Op::Mod(k), Op::Int(0), Op::Cmp(c)];
        [divides(4, CmpOp::Eq), divides(100, CmpOp::Ne), divides(400, CmpOp::Eq)]
            .concat()
            .into_iter()
            .chain([Op::Or, Op::And])
            .collect()
    }

    /// `d in 1..(if m == 2 then (if leap(y) then 29 else 28) else if m in { 4, 6, 9, 11 } then 30 else 31)`,
    /// with `y`, `m` and `d` the binds 0, 1 and 2, as std/time writes it.
    fn day_in_month() -> Vec<Op> {
        let set = [4, 6, 9, 11].map(|n| Literal::Num(Number::new(n.to_string()))).to_vec();
        [vec![Op::Arg(2), Op::Int(1), Op::Arg(1), Op::Int(2), Op::Cmp(CmpOp::Eq)], leap(0)]
            .concat()
            .into_iter()
            .chain([Op::Int(29), Op::Int(28), Op::Select, Op::Arg(1), Op::InSet(set), Op::Int(30), Op::Int(31)])
            .chain([Op::Select, Op::Select, Op::InRange])
            .collect()
    }

    #[test]
    fn jumps_keep_the_value() {
        let ops = day_in_month();
        let code = Code::new(ops.clone());
        assert!(!code.run.iter().any(|i| matches!(i, Ins::Select | Ins::And | Ins::Or)), "{:?}", code.run);
        for y in [0, 1, 4, 100, 200, 400, 1900, 2000, 2023, 2024] {
            for m in 0..=13 {
                for d in [0, 1, 28, 29, 30, 31, 32] {
                    let binds = [V::Int(y), V::Int(m), V::Int(d)];
                    assert_eq!(lowered(&ops, &binds), plain(&ops, &binds), "{y}-{m}-{d}");
                }
            }
        }
    }

    #[test]
    fn short_circuits_keep_the_value() {
        let b = |i: u32| vec![Op::Arg(i), Op::Int(1), Op::Cmp(CmpOp::Eq)];
        let cases: Vec<Vec<Op>> = vec![
            [b(0), b(1), vec![Op::And], b(2), vec![Op::Or]].concat(),
            [b(0), b(1), b(2), vec![Op::Or, Op::And]].concat(),
            [b(0), b(1), vec![Op::And], b(2), vec![Op::And, Op::Not]].concat(),
            [b(0), b(1), vec![Op::Or], b(2), b(0), vec![Op::Select]].concat(),
            [b(0), b(1), b(2), vec![Op::Select], b(1), vec![Op::Or]].concat(),
            [b(0), b(1), vec![Op::And], b(2), b(1), vec![Op::Or, Op::Select]].concat(),
            [b(0), b(1), vec![Op::And], b(2), vec![Op::Or], b(1), b(2), vec![Op::Select]].concat(),
        ];
        for ops in cases {
            for bits in 0..8 {
                let binds = [0, 1, 2].map(|i| V::Int(bits >> i & 1));
                assert_eq!(lowered(&ops, &binds), plain(&ops, &binds), "{ops:?} {bits}");
            }
        }
    }

    #[test]
    fn constants_fold() {
        let ops =
            vec![Op::Int(7), Op::Int(2), Op::Mul, Op::Int(14), Op::Cmp(CmpOp::Eq), Op::Arg(0), Op::Int(3), Op::Select];
        let code = Code::new(ops.clone());
        assert_eq!(code.run, [Ins::Arg(0)]);
        let ops = vec![Op::Int(1), Op::Arg(0), Op::Cmp(CmpOp::Lt)];
        assert_eq!(Code::new(ops.clone()).run, [Ins::Arg(0), Ins::CmpInt(CmpOp::Gt, 1)]);
        for n in -1..3 {
            assert_eq!(lowered(&ops, &[V::Int(n)]), plain(&ops, &[V::Int(n)]));
        }
    }

    #[test]
    fn malformed_code_runs_as_it_always_did() {
        // Takes off more than it has: kept as it is, with `False` for what's missing.
        let ops = vec![Op::Int(1), Op::And, Op::Not];
        assert_eq!(lowered(&ops, &[]), plain(&ops, &[]));
        let ops = vec![Op::Int(1), Op::Int(2)];
        assert_eq!(lowered(&ops, &[]), plain(&ops, &[]));
    }
}
