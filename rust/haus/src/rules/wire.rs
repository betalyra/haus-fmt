//! A [`Program`] as bytes, for generated code to carry: written by
//! haus-fmt-build, read where the program is first used. Integers are
//! LEB128 (signed ones zigzagged), strings and lists their length first.
//! The messages come first, each once: the conditions name them by number.

use super::{
    ArgKind, Automaton, Bind, CaseClause, Check, Class, Clause, CmpOp, Condition, Follow, Literals, Located, Matcher,
    Nested, Op, Operand, Program, Sequences, Tag, Test, TypeRule,
};
use std::collections::HashMap;
use std::ops::Range;
use std::sync::Arc;

/// The format's version, the first byte: a program written by another version isn't read.
const VERSION: u8 = 3;

impl Program {
    /// The program as bytes, which [`Program::from_bytes`] reads back.
    pub fn to_bytes(&self) -> Vec<u8> {
        let mut out = Writer::default();
        self.put(&mut out);
        let mut first = Writer { bytes: vec![VERSION], ..Writer::default() };
        first.count(out.messages.len());
        out.messages.iter().for_each(|m| first.text(m));
        [first.bytes, out.bytes].concat()
    }

    /// The program [`Program::to_bytes`] wrote; None for anything else.
    pub fn from_bytes(bytes: &[u8]) -> Option<Program> {
        let (&version, rest) = bytes.split_first()?;
        let mut r = Reader { bytes: rest, messages: vec![] };
        if version != VERSION {
            return None;
        }
        r.messages = Vec::<String>::get(&mut r)?.into_iter().map(Arc::from).collect();
        let p = Program::get(&mut r)?;
        (r.bytes.is_empty() && p.is_whole()).then_some(p)
    }
}

impl Program {
    /// Whether everything it names is there: each literal, argument, capture
    /// and slot, and of the operations those before the one that reads them.
    fn is_whole(&self) -> bool {
        self.types.iter().all(|t| {
            t.tag.iter().all(|clause| self.is_whole_clause(clause, 1))
                && t.cases.iter().all(|case| {
                    // Each in the case's payload, or that of a nested binder before it.
                    case.nested.iter().enumerate().all(|(i, n)| n.of as usize <= i)
                        && case.binds.iter().all(|b| b.of as usize <= case.nested.len())
                        && self.is_whole_clause(&case.clause, case.binds.len())
                })
        })
    }

    fn is_whole_clause(&self, clause: &Clause, args: usize) -> bool {
        let slots = clause.conditions.iter().map(|c| match &c.test {
            Test::Is { matcher, .. } => matcher.automaton.slots,
            Test::Holds { .. } => 0,
        });
        let slots: usize = slots.sum();
        let below = |i: u32, n: usize| (i as usize) < n;
        let known = |x: Operand, ops: usize| match x {
            Operand::Arg(i) => below(i, args),
            Operand::Capture(i) => below(i, clause.captures.len()),
            Operand::Op(i) => below(i, ops),
            x => self.literals.has(x),
        };
        let named = |op: Op| match op {
            Op::Has(c) | Op::Default(c, _) => below(c, clause.captures.len()),
            Op::InSet(_, set) => self.literals.has_set(set),
            _ => true,
        };
        let holds = |c: &Condition| match &c.test {
            Test::Holds { ops, result } => {
                ops.start <= ops.end && ops.end as usize <= clause.ops.len() && known(*result, ops.end as usize)
            }
            Test::Is { .. } => false,
        };
        let is_whole = |c: &Condition| match &c.test {
            Test::Is { bind, matcher } => {
                let slot = |s: u32| below(s, matcher.automaton.slots);
                below(*bind, args)
                    && matcher.checks.iter().all(|check| match check {
                        Check::Range { slot: s, .. } => slot(*s),
                        Check::Conditions { slot: s, conditions } => slot(*s) && conditions.iter().all(holds),
                    })
            }
            Test::Holds { .. } => holds(c),
        };
        clause.ops.iter().enumerate().all(|(i, op)| named(*op) && op.all(|x| known(x, i)))
            && clause.captures.iter().all(|c| below(c.slot, slots) && below(c.bind, args))
            && clause.conditions.iter().all(|c| c.nan.iter().all(|&i| below(i, args)) && is_whole(c))
    }
}

/// The bytes of a program, and the messages of its conditions, in the order
/// they are first met.
#[derive(Default)]
struct Writer {
    bytes: Vec<u8>,
    messages: Vec<Arc<str>>,
    /// The number of each message, by where it is: one that conditions share is one.
    numbers: HashMap<*const u8, usize>,
}

impl Writer {
    fn push(&mut self, b: u8) {
        self.bytes.push(b);
    }

    fn count(&mut self, n: usize) {
        n.put(self);
    }

    fn text(&mut self, s: &str) {
        self.count(s.len());
        self.bytes.extend_from_slice(s.as_bytes());
    }
}

struct Reader<'a> {
    bytes: &'a [u8],
    messages: Vec<Arc<str>>,
}

impl Reader<'_> {
    fn byte(&mut self) -> Option<u8> {
        let (&b, rest) = self.bytes.split_first()?;
        self.bytes = rest;
        Some(b)
    }

    fn take(&mut self, n: usize) -> Option<&[u8]> {
        (n <= self.bytes.len()).then(|| {
            let (head, rest) = self.bytes.split_at(n);
            self.bytes = rest;
            head
        })
    }
}

trait Wire: Sized {
    fn put(&self, out: &mut Writer);
    fn get(r: &mut Reader) -> Option<Self>;
}

impl Wire for u64 {
    fn put(&self, out: &mut Writer) {
        let mut n = *self;
        loop {
            let low = (n & 0x7f) as u8;
            n >>= 7;
            if n == 0 {
                out.push(low);
                return;
            }
            out.push(low | 0x80);
        }
    }
    fn get(r: &mut Reader) -> Option<u64> {
        let mut n = 0u64;
        for shift in (0..64).step_by(7) {
            let b = r.byte()?;
            n |= u64::from(b & 0x7f).checked_shl(shift)?;
            if b & 0x80 == 0 {
                return Some(n);
            }
        }
        None
    }
}

impl Wire for i64 {
    fn put(&self, out: &mut Writer) {
        (((*self << 1) ^ (*self >> 63)) as u64).put(out);
    }
    fn get(r: &mut Reader) -> Option<i64> {
        let n = u64::get(r)?;
        Some((n >> 1) as i64 ^ -((n & 1) as i64))
    }
}

impl Wire for u32 {
    fn put(&self, out: &mut Writer) {
        u64::from(*self).put(out);
    }
    fn get(r: &mut Reader) -> Option<u32> {
        u32::try_from(u64::get(r)?).ok()
    }
}

impl Wire for usize {
    fn put(&self, out: &mut Writer) {
        (*self as u64).put(out);
    }
    fn get(r: &mut Reader) -> Option<usize> {
        usize::try_from(u64::get(r)?).ok()
    }
}

impl Wire for bool {
    fn put(&self, out: &mut Writer) {
        out.push(u8::from(*self));
    }
    fn get(r: &mut Reader) -> Option<bool> {
        match r.byte()? {
            0 => Some(false),
            1 => Some(true),
            _ => None,
        }
    }
}

impl Wire for String {
    fn put(&self, out: &mut Writer) {
        out.text(self);
    }
    fn get(r: &mut Reader) -> Option<String> {
        let n = usize::get(r)?;
        String::from_utf8(r.take(n)?.to_vec()).ok()
    }
}

/// The message of a condition: its number.
impl Wire for Arc<str> {
    fn put(&self, out: &mut Writer) {
        let next = out.messages.len();
        let i = *out.numbers.entry(self.as_ptr()).or_insert(next);
        if i == next {
            out.messages.push(self.clone());
        }
        out.count(i);
    }
    fn get(r: &mut Reader) -> Option<Arc<str>> {
        let i = usize::get(r)?;
        r.messages.get(i).cloned()
    }
}

/// A list: its length, then each element.
fn put_all<T: Wire>(xs: &[T], out: &mut Writer) {
    xs.len().put(out);
    xs.iter().for_each(|x| x.put(out));
}

impl<T: Wire> Wire for Vec<T> {
    fn put(&self, out: &mut Writer) {
        put_all(self, out);
    }
    fn get(r: &mut Reader) -> Option<Vec<T>> {
        let n = usize::get(r)?;
        // Each element takes a byte at least: a length beyond the input is no program.
        (n <= r.bytes.len()).then(|| (0..n).map(|_| T::get(r)).collect()).flatten()
    }
}

impl<T: Wire> Wire for Option<T> {
    fn put(&self, out: &mut Writer) {
        self.is_some().put(out);
        if let Some(x) = self {
            x.put(out);
        }
    }
    fn get(r: &mut Reader) -> Option<Option<T>> {
        match bool::get(r)? {
            true => T::get(r).map(Some),
            false => Some(None),
        }
    }
}

impl<A: Wire, B: Wire> Wire for (A, B) {
    fn put(&self, out: &mut Writer) {
        self.0.put(out);
        self.1.put(out);
    }
    fn get(r: &mut Reader) -> Option<(A, B)> {
        Some((A::get(r)?, B::get(r)?))
    }
}

/// The fields of a struct, in order.
macro_rules! record {
    ($t:ident { $($f:ident),* }) => {
        impl Wire for $t {
            fn put(&self, out: &mut Writer) {
                $(self.$f.put(out);)*
            }
            fn get(r: &mut Reader) -> Option<$t> {
                Some($t { $($f: Wire::get(r)?),* })
            }
        }
    };
}

record!(Program { literals, types });
record!(TypeRule { tag, cases });
record!(CaseClause { tag, nested, binds, clause });
record!(Clause { conditions, ops, captures, operations });
record!(Nested { of, index });
record!(Bind { of, index, kind });
record!(Condition { test, otherwise, nan });
record!(Matcher { automaton, checks, bound });
record!(Located { bind, slot, int });
record!(Follow { targets, crossing });

/// Its strings, its numbers and its sets.
impl Wire for Literals {
    fn put(&self, out: &mut Writer) {
        self.texts().map(str::to_owned).collect::<Vec<_>>().put(out);
        self.numbers().map(str::to_owned).collect::<Vec<_>>().put(out);
        self.sets().collect::<Vec<_>>().put(out);
    }
    fn get(r: &mut Reader) -> Option<Literals> {
        Literals::new(Wire::get(r)?, Wire::get(r)?, &Vec::get(r)?)
    }
}

/// The sequences of tags that its edges cross are a list, each written out,
/// which the edges name by its place; those at the ends stand where they are crossed.
impl Wire for Automaton {
    fn put(&self, out: &mut Writer) {
        let written = |sequence: u32| self.tags(sequence).collect::<Vec<Tag>>();
        self.classes.put(out);
        self.reads.put(out);
        let (mut places, mut tags) = (HashMap::new(), vec![]);
        self.follows.len().put(out);
        for Follow { targets, crossing } in &self.follows {
            targets.put(out);
            crossing.len().put(out);
            for &(target, sequence) in crossing {
                let place = *places.entry(sequence).or_insert_with(|| {
                    tags.push(sequence);
                    tags.len() - 1
                });
                target.put(out);
                place.put(out);
            }
        }
        self.follow.put(out);
        tags.len().put(out);
        tags.into_iter().for_each(|sequence| written(sequence).put(out));
        self.finals.len().put(out);
        self.finals.iter().for_each(|end| end.map(written).put(out));
        self.slots.put(out);
    }
    fn get(r: &mut Reader) -> Option<Automaton> {
        let (classes, reads, mut follows, follow) =
            (Wire::get(r)?, Wire::get(r)?, Vec::<Follow>::get(r)?, Wire::get(r)?);
        let mut sequences = Sequences::default();
        let tags: Vec<u32> = Vec::<Vec<Tag>>::get(r)?.iter().map(|t| sequences.of(t)).collect();
        for (_, place) in follows.iter_mut().flat_map(|f| &mut f.crossing) {
            *place = *tags.get(*place as usize)?;
        }
        let finals = Vec::<Option<Vec<Tag>>>::get(r)?.iter().map(|end| end.as_ref().map(|t| sequences.of(t))).collect();
        Automaton::new(classes, reads, follows, follow, &sequences, finals, Wire::get(r)?)
    }
}

impl Wire for Class {
    fn put(&self, out: &mut Writer) {
        put_all(self.runs(), out);
    }
    fn get(r: &mut Reader) -> Option<Class> {
        Vec::<(u32, u32)>::get(r).map(Class::new)
    }
}

impl Wire for Range<u32> {
    fn put(&self, out: &mut Writer) {
        (self.start, self.end).put(out);
    }
    fn get(r: &mut Reader) -> Option<Range<u32>> {
        <(u32, u32)>::get(r).map(|(start, end)| start..end)
    }
}

impl Wire for Tag {
    fn put(&self, out: &mut Writer) {
        match self {
            Tag::Open(s) => (false, *s).put(out),
            Tag::Close(s) => (true, *s).put(out),
        }
    }
    fn get(r: &mut Reader) -> Option<Tag> {
        let (close, s) = <(bool, u32)>::get(r)?;
        Some(if close { Tag::Close(s) } else { Tag::Open(s) })
    }
}

impl Wire for ArgKind {
    fn put(&self, out: &mut Writer) {
        out.push(match self {
            ArgKind::Text => 0,
            ArgKind::Bytes => 1,
            ArgKind::Int => 2,
            ArgKind::Exact => 3,
            ArgKind::Float => 4,
            ArgKind::Collection => 5,
            ArgKind::UInt64 => 6,
        });
    }
    fn get(r: &mut Reader) -> Option<ArgKind> {
        Some(match r.byte()? {
            0 => ArgKind::Text,
            1 => ArgKind::Bytes,
            2 => ArgKind::Int,
            3 => ArgKind::Exact,
            4 => ArgKind::Float,
            5 => ArgKind::Collection,
            6 => ArgKind::UInt64,
            _ => return None,
        })
    }
}

impl Wire for Test {
    fn put(&self, out: &mut Writer) {
        match self {
            Test::Is { bind, matcher } => {
                out.push(0);
                bind.put(out);
                matcher.put(out);
            }
            Test::Holds { ops, result } => {
                out.push(1);
                ops.put(out);
                result.put(out);
            }
        }
    }
    fn get(r: &mut Reader) -> Option<Test> {
        Some(match r.byte()? {
            0 => Test::Is { bind: Wire::get(r)?, matcher: Wire::get(r)? },
            1 => Test::Holds { ops: Wire::get(r)?, result: Wire::get(r)? },
            _ => return None,
        })
    }
}

impl Wire for Check {
    fn put(&self, out: &mut Writer) {
        match self {
            Check::Range { slot, lo, hi } => {
                out.push(0);
                slot.put(out);
                lo.put(out);
                hi.put(out);
            }
            Check::Conditions { slot, conditions } => {
                out.push(1);
                slot.put(out);
                conditions.put(out);
            }
        }
    }
    fn get(r: &mut Reader) -> Option<Check> {
        Some(match r.byte()? {
            0 => Check::Range { slot: Wire::get(r)?, lo: Wire::get(r)?, hi: Wire::get(r)? },
            1 => Check::Conditions { slot: Wire::get(r)?, conditions: Wire::get(r)? },
            _ => return None,
        })
    }
}

/// An enum by the index of its variant, then its fields.
macro_rules! variants {
    ($t:ident { $($code:literal => $v:ident($($f:ident),*)),* $(,)? }) => {
        impl Wire for $t {
            fn put(&self, out: &mut Writer) {
                match self {
                    $($t::$v($($f),*) => {
                        out.push($code);
                        $($f.put(out);)*
                    })*
                }
            }
            fn get(r: &mut Reader) -> Option<$t> {
                Some(match r.byte()? {
                    $($code => {
                        $(let $f = Wire::get(r)?;)*
                        $t::$v($($f),*)
                    })*
                    _ => return None,
                })
            }
        }
    };
}

variants!(Operand {
    0 => Bool(b),
    1 => Int(n),
    2 => Text(i),
    3 => Number(i),
    4 => Arg(i),
    5 => Capture(i),
    6 => Op(i),
});

variants!(Op {
    0 => Neg(a),
    1 => Add(a, b),
    2 => Sub(a, b),
    3 => Mul(a, b),
    4 => Div(a, k),
    5 => Mod(a, k),
    6 => Len(a),
    7 => Has(c),
    8 => Default(c, d),
    9 => Compare(c, a, b),
    10 => InRange(a, lo, hi),
    11 => InSet(a, set),
    12 => Not(a),
    13 => And(a, b),
    14 => Or(a, b),
    15 => If(c, a, b),
    16 => Skip(c, when, n),
});

const COMPARISONS: [CmpOp; 6] = [CmpOp::Eq, CmpOp::Ne, CmpOp::Lt, CmpOp::Le, CmpOp::Gt, CmpOp::Ge];

impl Wire for CmpOp {
    fn put(&self, out: &mut Writer) {
        out.push(COMPARISONS.iter().position(|x| x == self).unwrap_or(0) as u8);
    }
    fn get(r: &mut Reader) -> Option<CmpOp> {
        COMPARISONS.get(usize::from(r.byte()?)).copied()
    }
}
