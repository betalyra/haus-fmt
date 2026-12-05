//! A [`Program`] as bytes, for generated code to carry: written by
//! haus-fmt-build, read where the program is first used. Integers are
//! LEB128 (signed ones zigzagged), strings and lists their length first.

use super::{
    ArgKind, Automaton, Bind, CapLoc, CaseClause, Check, Class, CmpOp, Code, Condition, Literal, Matcher, Number, Op,
    Program, Tag, TagClause, Test, TypeRule,
};

/// The format's version, the first byte: a program written by another version isn't read.
const VERSION: u8 = 1;

impl Program {
    /// The program as bytes, which [`Program::from_bytes`] reads back.
    pub fn to_bytes(&self) -> Vec<u8> {
        let mut out = vec![VERSION];
        self.put(&mut out);
        out
    }

    /// The program [`Program::to_bytes`] wrote; None for anything else.
    pub fn from_bytes(bytes: &[u8]) -> Option<Program> {
        let (&version, rest) = bytes.split_first()?;
        let mut r = Reader(rest);
        let p = (version == VERSION).then(|| Program::get(&mut r)).flatten()?;
        r.0.is_empty().then_some(p)
    }
}

struct Reader<'a>(&'a [u8]);

impl Reader<'_> {
    fn byte(&mut self) -> Option<u8> {
        let (&b, rest) = self.0.split_first()?;
        self.0 = rest;
        Some(b)
    }

    fn take(&mut self, n: usize) -> Option<&[u8]> {
        (n <= self.0.len()).then(|| {
            let (head, rest) = self.0.split_at(n);
            self.0 = rest;
            head
        })
    }
}

trait Wire: Sized {
    fn put(&self, out: &mut Vec<u8>);
    fn get(r: &mut Reader) -> Option<Self>;
}

impl Wire for u64 {
    fn put(&self, out: &mut Vec<u8>) {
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
    fn put(&self, out: &mut Vec<u8>) {
        (((*self << 1) ^ (*self >> 63)) as u64).put(out);
    }
    fn get(r: &mut Reader) -> Option<i64> {
        let n = u64::get(r)?;
        Some((n >> 1) as i64 ^ -((n & 1) as i64))
    }
}

impl Wire for u32 {
    fn put(&self, out: &mut Vec<u8>) {
        u64::from(*self).put(out);
    }
    fn get(r: &mut Reader) -> Option<u32> {
        u32::try_from(u64::get(r)?).ok()
    }
}

impl Wire for u16 {
    fn put(&self, out: &mut Vec<u8>) {
        u64::from(*self).put(out);
    }
    fn get(r: &mut Reader) -> Option<u16> {
        u16::try_from(u64::get(r)?).ok()
    }
}

impl Wire for usize {
    fn put(&self, out: &mut Vec<u8>) {
        (*self as u64).put(out);
    }
    fn get(r: &mut Reader) -> Option<usize> {
        usize::try_from(u64::get(r)?).ok()
    }
}

impl Wire for bool {
    fn put(&self, out: &mut Vec<u8>) {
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
    fn put(&self, out: &mut Vec<u8>) {
        self.len().put(out);
        out.extend_from_slice(self.as_bytes());
    }
    fn get(r: &mut Reader) -> Option<String> {
        let n = usize::get(r)?;
        String::from_utf8(r.take(n)?.to_vec()).ok()
    }
}

/// A list: its length, then each element.
fn put_all<T: Wire>(xs: &[T], out: &mut Vec<u8>) {
    xs.len().put(out);
    xs.iter().for_each(|x| x.put(out));
}

impl<T: Wire> Wire for Vec<T> {
    fn put(&self, out: &mut Vec<u8>) {
        put_all(self, out);
    }
    fn get(r: &mut Reader) -> Option<Vec<T>> {
        let n = usize::get(r)?;
        // Each element takes a byte at least: a length beyond the input is no program.
        (n <= r.0.len()).then(|| (0..n).map(|_| T::get(r)).collect()).flatten()
    }
}

impl<T: Wire> Wire for Option<T> {
    fn put(&self, out: &mut Vec<u8>) {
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
    fn put(&self, out: &mut Vec<u8>) {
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
            fn put(&self, out: &mut Vec<u8>) {
                $(self.$f.put(out);)*
            }
            fn get(r: &mut Reader) -> Option<$t> {
                Some($t { $($f: Wire::get(r)?),* })
            }
        }
    };
}

record!(Program { types, patterns });
record!(TypeRule { tag, clauses });
record!(TagClause { matcher, otherwise });
record!(CaseClause { tag, binds, conditions, captures });
record!(Bind { path, kind });
record!(Condition { test, otherwise, nan });
record!(Matcher { automaton, checks, bound });
record!(CapLoc { run, slot, int });
impl Wire for Automaton {
    fn put(&self, out: &mut Vec<u8>) {
        self.classes.put(out);
        self.edges.put(out);
        self.finals.put(out);
        self.slots.put(out);
    }
    fn get(r: &mut Reader) -> Option<Automaton> {
        Some(Automaton::new(Wire::get(r)?, Wire::get(r)?, Wire::get(r)?, Wire::get(r)?))
    }
}

impl Wire for Class {
    fn put(&self, out: &mut Vec<u8>) {
        self.ranges().to_vec().put(out);
    }
    fn get(r: &mut Reader) -> Option<Class> {
        Vec::<(u32, u32)>::get(r).map(Class::new)
    }
}

impl Wire for Tag {
    fn put(&self, out: &mut Vec<u8>) {
        match self {
            Tag::Open(s) => (false, *s).put(out),
            Tag::Close(s) => (true, *s).put(out),
        }
    }
    fn get(r: &mut Reader) -> Option<Tag> {
        let (close, s) = <(bool, u16)>::get(r)?;
        Some(if close { Tag::Close(s) } else { Tag::Open(s) })
    }
}

impl Wire for ArgKind {
    fn put(&self, out: &mut Vec<u8>) {
        out.push(match self {
            ArgKind::Text => 0,
            ArgKind::Bytes => 1,
            ArgKind::Int => 2,
            ArgKind::Exact => 3,
            ArgKind::Float => 4,
        });
    }
    fn get(r: &mut Reader) -> Option<ArgKind> {
        Some(match r.byte()? {
            0 => ArgKind::Text,
            1 => ArgKind::Bytes,
            2 => ArgKind::Int,
            3 => ArgKind::Exact,
            4 => ArgKind::Float,
            _ => return None,
        })
    }
}

/// A condition as its operations: the form it is evaluated in is derived from them.
impl Wire for Code {
    fn put(&self, out: &mut Vec<u8>) {
        put_all(self.ops(), out);
    }
    fn get(r: &mut Reader) -> Option<Code> {
        Vec::get(r).map(Code::new)
    }
}

impl Wire for Test {
    fn put(&self, out: &mut Vec<u8>) {
        match self {
            Test::Is { bind, matcher } => {
                out.push(0);
                bind.put(out);
                matcher.put(out);
            }
            Test::Expr(code) => {
                out.push(1);
                code.put(out);
            }
        }
    }
    fn get(r: &mut Reader) -> Option<Test> {
        Some(match r.byte()? {
            0 => Test::Is { bind: Wire::get(r)?, matcher: Wire::get(r)? },
            1 => Test::Expr(Wire::get(r)?),
            _ => return None,
        })
    }
}

impl Wire for Check {
    fn put(&self, out: &mut Vec<u8>) {
        match self {
            Check::Range { slot, lo, hi } => {
                out.push(0);
                slot.put(out);
                lo.put(out);
                hi.put(out);
            }
            Check::Conditions { slot, pattern, captures } => {
                out.push(1);
                slot.put(out);
                pattern.put(out);
                captures.put(out);
            }
        }
    }
    fn get(r: &mut Reader) -> Option<Check> {
        Some(match r.byte()? {
            0 => Check::Range { slot: Wire::get(r)?, lo: Wire::get(r)?, hi: Wire::get(r)? },
            1 => Check::Conditions { slot: Wire::get(r)?, pattern: Wire::get(r)?, captures: Wire::get(r)? },
            _ => return None,
        })
    }
}

impl Wire for Literal {
    fn put(&self, out: &mut Vec<u8>) {
        match self {
            Literal::Text(s) => (false, s.clone()).put(out),
            Literal::Num(n) => (true, n.text().to_owned()).put(out),
        }
    }
    fn get(r: &mut Reader) -> Option<Literal> {
        let (num, s) = <(bool, String)>::get(r)?;
        Some(if num { Literal::Num(Number::new(s)) } else { Literal::Text(s) })
    }
}

const CMP: [CmpOp; 6] = [CmpOp::Eq, CmpOp::Ne, CmpOp::Lt, CmpOp::Le, CmpOp::Gt, CmpOp::Ge];

impl Wire for Op {
    fn put(&self, out: &mut Vec<u8>) {
        let simple = |out: &mut Vec<u8>, code: u8| out.push(code);
        match self {
            Op::Int(n) => {
                out.push(0);
                n.put(out);
            }
            Op::Text(s) => {
                out.push(1);
                s.put(out);
            }
            Op::Lit(s) => {
                out.push(2);
                s.put(out);
            }
            Op::Arg(i) => {
                out.push(3);
                i.put(out);
            }
            Op::Cap(i) => {
                out.push(4);
                i.put(out);
            }
            Op::Has(i) => {
                out.push(5);
                i.put(out);
            }
            Op::Default(i, d) => {
                out.push(6);
                i.put(out);
                d.put(out);
            }
            Op::Len => simple(out, 7),
            Op::Neg => simple(out, 8),
            Op::Add => simple(out, 9),
            Op::Sub => simple(out, 10),
            Op::Mul => simple(out, 11),
            Op::Div(k) => {
                out.push(12);
                k.put(out);
            }
            Op::Mod(k) => {
                out.push(13);
                k.put(out);
            }
            Op::Cmp(c) => {
                out.push(14);
                out.push(CMP.iter().position(|x| x == c).unwrap_or(0) as u8);
            }
            Op::InRange => simple(out, 15),
            Op::InSet(set) => {
                out.push(16);
                set.put(out);
            }
            Op::Not => simple(out, 17),
            Op::And => simple(out, 18),
            Op::Or => simple(out, 19),
            Op::Select => simple(out, 20),
        }
    }
    fn get(r: &mut Reader) -> Option<Op> {
        Some(match r.byte()? {
            0 => Op::Int(Wire::get(r)?),
            1 => Op::Text(Wire::get(r)?),
            2 => Op::Lit(Wire::get(r)?),
            3 => Op::Arg(Wire::get(r)?),
            4 => Op::Cap(Wire::get(r)?),
            5 => Op::Has(Wire::get(r)?),
            6 => Op::Default(Wire::get(r)?, Wire::get(r)?),
            7 => Op::Len,
            8 => Op::Neg,
            9 => Op::Add,
            10 => Op::Sub,
            11 => Op::Mul,
            12 => Op::Div(Wire::get(r)?),
            13 => Op::Mod(Wire::get(r)?),
            14 => Op::Cmp(*CMP.get(usize::from(r.byte()?))?),
            15 => Op::InRange,
            16 => Op::InSet(Wire::get(r)?),
            17 => Op::Not,
            18 => Op::And,
            19 => Op::Or,
            20 => Op::Select,
            _ => return None,
        })
    }
}
