//! The compiled rules of a schema file in the form that the Roc package's
//! rule engine reads (`haus.Rules`, `Rules.load`): version 1 of the wire
//! format of [`haus::rules::Program`]. In it a condition is an expression
//! that is written out for a stack, not a list of operations that refer to
//! each other: an operation used twice is there twice.

use crate::{Error, Result};
use haus::ErrorCode as Code;
use haus::rules::{
    ArgKind, Automaton, CaseClause, Check, Clause, CmpOp, Condition, Matcher, Op, Operand, Program, Tag, Test,
};

const VERSION: u8 = 1;

/// The most bytes of a file's rules. An edge of a pattern's automaton is
/// written with the captures it crosses, which many edges share in the
/// program: a pattern within the load budget can be a gigabyte so.
const MAX_BYTES: usize = 1 << 24;
const TOO_LARGE: &str = "it is too large for the Roc rule engine";

/// The place of a binder name that is left out.
const LEFT_OUT: u32 = u32::MAX;

/// The most operations of a condition written out. A condition has at most
/// 64 operations, but one that uses each result twice would be 2⁶⁴ of them.
const MAX_OPERATIONS: usize = 4096;

/// `program` as bytes for `Rules.load`. An error for a rule that the engine
/// can't check, never one left out: `name` gives the type of each index.
pub(super) fn bytes(program: &Program, name: impl Fn(usize) -> String) -> Result<Vec<u8>> {
    let literals = program.literals();
    let (texts, numbers) = (literals.texts().collect(), literals.numbers().collect());
    let mut out = Writer { texts, numbers, sets: literals.sets().collect(), patterns: vec![], written: 0 };
    let mut types = vec![];
    number(program.types().len() as u64, &mut types);
    for (i, rule) in program.types().iter().enumerate() {
        let fail = |why: &str| {
            Error::new(Code::RuleTooLarge, format!("haus-gen roc can't generate the rule of {}: {why}", name(i)))
        };
        types.push(rule.tag.is_some().into());
        if let Some(clause) = &rule.tag {
            let Some(Condition { test: Test::Is { matcher, .. }, otherwise, .. }) = clause.conditions.first() else {
                return Err(fail("its tag clause has no pattern"));
            };
            out.matcher(matcher, clause, &[0], &mut types).map_err(fail)?;
            message(otherwise.as_deref(), &mut types);
            out.room(&types).map_err(fail)?;
        }
        number(rule.cases.len() as u64, &mut types);
        for case in &rule.cases {
            out.case(case, &mut types).map_err(fail)?;
        }
    }
    let mut bytes = vec![VERSION];
    bytes.append(&mut types);
    number(out.patterns.len() as u64, &mut bytes);
    bytes.extend(out.patterns.concat());
    Ok(bytes)
}

struct Writer<'a> {
    texts: Vec<&'a str>,
    numbers: Vec<&'a str>,
    sets: Vec<Vec<Operand>>,
    /// The conditions of each use of a named pattern, which `Check` names by index.
    patterns: Vec<Vec<u8>>,
    /// How many bytes those are.
    written: usize,
}

type Written = std::result::Result<(), &'static str>;

impl Writer<'_> {
    /// Whether there is room for more after `out` and the patterns.
    fn room(&self, out: &[u8]) -> Written {
        match out.len() + self.written > MAX_BYTES {
            true => Err(TOO_LARGE),
            false => Ok(()),
        }
    }

    fn case(&mut self, case: &CaseClause, out: &mut Vec<u8>) -> Written {
        text(&case.tag, out);
        // The engine has no arrays and maps: a name bound to one is left
        // out, and a condition that reads it is refused.
        let mut kept = 0;
        let places: Vec<u32> = (case.binds.iter())
            .map(|b| match b.kind {
                ArgKind::Collection => LEFT_OUT,
                _ => {
                    kept += 1;
                    kept - 1
                }
            })
            .collect();
        number(kept.into(), out);
        for bind in &case.binds {
            let kind = match bind.kind {
                ArgKind::Text => 0,
                ArgKind::Bytes => 1,
                ArgKind::Int => 2,
                ArgKind::Exact | ArgKind::UInt64 => 3,
                ArgKind::Float => 4,
                ArgKind::Collection => continue,
            };
            // The way to it from the case's payload, written from its end.
            let (mut way, mut of) = (vec![bind.index], bind.of);
            while let Some(i) = (of as usize).checked_sub(1) {
                way.push(case.nested[i].index);
                of = case.nested[i].of;
            }
            number(way.len() as u64, out);
            way.iter().rev().for_each(|&i| number(i.into(), out));
            out.push(kind);
        }
        number(case.clause.conditions.len() as u64, out);
        for c in &case.clause.conditions {
            match &c.test {
                Test::Is { bind, matcher } => {
                    out.push(0);
                    number(places[*bind as usize].into(), out);
                    self.matcher(matcher, &case.clause, &places, out)?;
                }
                Test::Holds { result, .. } => self.expression(*result, &case.clause, &places, out)?,
            }
            condition_end(c, &places, out);
            self.room(out)?;
        }
        captures(&case.clause, out);
        Ok(())
    }

    fn matcher(&mut self, m: &Matcher, clause: &Clause, places: &[u32], out: &mut Vec<u8>) -> Written {
        automaton(&m.automaton, MAX_BYTES.saturating_sub(out.len() + self.written), out)?;
        number(m.checks.len() as u64, out);
        for check in &m.checks {
            match check {
                Check::Range { slot, lo, hi } => {
                    out.push(0);
                    number((*slot).into(), out);
                    signed(*lo, out);
                    signed(*hi, out);
                }
                Check::Conditions { slot, conditions } => {
                    let mut pattern = vec![];
                    number(conditions.len() as u64, &mut pattern);
                    for c in conditions {
                        let Test::Holds { result, .. } = &c.test else { return Err("a named pattern with an `is`") };
                        self.expression(*result, clause, places, &mut pattern)?;
                        condition_end(c, places, &mut pattern);
                        self.room(&pattern)?;
                    }
                    out.push(1);
                    number((*slot).into(), out);
                    number(self.patterns.len() as u64, out);
                    captures(clause, out);
                    self.written += pattern.len();
                    self.patterns.push(pattern);
                    self.room(out)?;
                }
            }
        }
        out.push(m.bound.is_some().into());
        if let Some(n) = m.bound {
            number(n, out);
        }
        Ok(())
    }

    /// The condition whose result is `result`, as an expression for a stack:
    /// the operands of each operation before it.
    fn expression(&self, result: Operand, clause: &Clause, places: &[u32], out: &mut Vec<u8>) -> Written {
        /// What to write next: an operand, or an operation whose operands are written.
        enum Next {
            Operand(Operand),
            Operation(Op),
        }
        // The operations written, and how many they are.
        let (mut code, mut count) = (vec![], 0);
        let mut todo = vec![Next::Operand(result)];
        while let Some(next) = todo.pop() {
            if count > MAX_OPERATIONS {
                return Err("a condition uses the results of its functions so often that it is too large written out");
            }
            let mut push = |code: &mut Vec<u8>, op: u8| {
                code.push(op);
                count += 1;
            };
            match next {
                Next::Operand(Operand::Op(i)) => {
                    let op = clause.ops[i as usize];
                    todo.push(Next::Operation(op));
                    let operands = match op {
                        Op::Neg(a) | Op::Div(a, _) | Op::Mod(a, _) | Op::Len(a) | Op::InSet(a, _) | Op::Not(a) => {
                            vec![a]
                        }
                        Op::Add(a, b) | Op::Sub(a, b) | Op::Mul(a, b) | Op::And(a, b) | Op::Or(a, b) => vec![a, b],
                        Op::Compare(_, a, b) => vec![a, b],
                        Op::InRange(a, b, c) | Op::If(a, b, c) => vec![a, b, c],
                        Op::Has(_) | Op::Default(..) | Op::Skip(..) => vec![],
                    };
                    todo.extend(operands.into_iter().rev().map(Next::Operand));
                }
                Next::Operand(operand) => match operand {
                    // `0 == 0` or `0 != 0`: the engine has no literal for a condition.
                    Operand::Bool(b) => {
                        for _ in 0..2 {
                            push(&mut code, 0);
                            signed(0, &mut code);
                        }
                        push(&mut code, 14);
                        code.push(u8::from(!b));
                    }
                    Operand::Int(n) => {
                        push(&mut code, 0);
                        signed(n, &mut code);
                    }
                    Operand::Text(i) => {
                        push(&mut code, 1);
                        text(self.texts[i as usize], &mut code);
                    }
                    Operand::Number(i) => {
                        push(&mut code, 2);
                        text(self.numbers[i as usize], &mut code);
                    }
                    Operand::Arg(i) => {
                        let place = places.get(i as usize).filter(|&&p| p != LEFT_OUT);
                        let place = place.ok_or("the Roc binding can't measure an array or a map yet")?;
                        push(&mut code, 3);
                        number((*place).into(), &mut code);
                    }
                    Operand::Capture(i) => {
                        push(&mut code, 4);
                        number(i.into(), &mut code);
                    }
                    Operand::Op(_) => unreachable!("matched above"),
                },
                Next::Operation(op) => match op {
                    Op::Has(c) => {
                        push(&mut code, 5);
                        number(c.into(), &mut code);
                    }
                    Op::Default(c, literal) => {
                        push(&mut code, 6);
                        number(c.into(), &mut code);
                        self.literal(literal, &mut code)?;
                    }
                    Op::Len(_) => push(&mut code, 7),
                    Op::Neg(_) => push(&mut code, 8),
                    Op::Add(..) => push(&mut code, 9),
                    Op::Sub(..) => push(&mut code, 10),
                    Op::Mul(..) => push(&mut code, 11),
                    Op::Div(_, k) => {
                        push(&mut code, 12);
                        signed(k, &mut code);
                    }
                    Op::Mod(_, k) => {
                        push(&mut code, 13);
                        signed(k, &mut code);
                    }
                    Op::Compare(c, ..) => {
                        push(&mut code, 14);
                        code.push(match c {
                            CmpOp::Eq => 0,
                            CmpOp::Ne => 1,
                            CmpOp::Lt => 2,
                            CmpOp::Le => 3,
                            CmpOp::Gt => 4,
                            CmpOp::Ge => 5,
                        });
                    }
                    Op::InRange(..) => push(&mut code, 15),
                    Op::InSet(_, set) => {
                        push(&mut code, 16);
                        let elements = &self.sets[set as usize];
                        number(elements.len() as u64, &mut code);
                        elements.iter().try_for_each(|&x| self.literal(x, &mut code))?;
                    }
                    Op::Not(_) => push(&mut code, 17),
                    Op::And(..) => push(&mut code, 18),
                    Op::Or(..) => push(&mut code, 19),
                    Op::If(..) => push(&mut code, 20),
                    Op::Skip(..) => return Err("a skip has no result"),
                },
            }
        }
        out.push(1);
        number(count as u64, out);
        out.extend(code);
        Ok(())
    }

    /// An element of a set, or a default: a string, or a number as its text.
    fn literal(&self, x: Operand, out: &mut Vec<u8>) -> Written {
        let (is_number, value) = match x {
            Operand::Text(i) => (false, self.texts[i as usize].to_owned()),
            Operand::Number(i) => (true, self.numbers[i as usize].to_owned()),
            Operand::Int(n) => (true, n.to_string()),
            _ => return Err("a literal that is neither a string nor a number"),
        };
        out.push(is_number.into());
        text(&value, out);
        Ok(())
    }
}

/// The message of a condition, and the names of floats written in it.
fn condition_end(c: &Condition, places: &[u32], out: &mut Vec<u8>) {
    message(c.otherwise.as_deref(), out);
    number(c.nan.len() as u64, out);
    c.nan.iter().for_each(|&i| number(places[i as usize].into(), out));
}

fn message(otherwise: Option<&str>, out: &mut Vec<u8>) {
    out.push(otherwise.is_some().into());
    if let Some(m) = otherwise {
        text(m, out);
    }
}

/// Where the captures that the clause's conditions read are: the `is` whose
/// match has each, by its place among them, and the slot there.
fn captures(clause: &Clause, out: &mut Vec<u8>) {
    let slots = clause.conditions.iter().filter_map(|c| match &c.test {
        Test::Is { matcher, .. } => Some(matcher.automaton.slots as u32),
        Test::Holds { .. } => None,
    });
    let slots: Vec<u32> = slots.collect();
    number(clause.captures.len() as u64, out);
    for c in &clause.captures {
        let (mut run, mut slot) = (0, c.slot);
        while let Some(n) = slots.get(run).filter(|&&n| slot >= n) {
            slot -= n;
            run += 1;
        }
        number(run as u64, out);
        number(slot.into(), out);
        out.push(c.int.into());
    }
}

/// Per state, the characters it reads, its edges, each with the captures it
/// opens and closes, and those of the text's end there.
fn automaton(a: &Automaton, most: usize, out: &mut Vec<u8>) -> Written {
    let start = out.len();
    number(a.follow.len() as u64, out);
    // The start reads nothing.
    number(0, out);
    for &class in &a.reads {
        let runs = a.classes[class as usize].runs();
        number(runs.len() as u64, out);
        runs.iter().for_each(|&(lo, hi)| [lo, hi].into_iter().for_each(|c| number(c.into(), out)));
    }
    number(a.follow.len() as u64, out);
    for &f in &a.follow {
        let follow = &a.follows[f as usize];
        number(follow.targets.len() as u64, out);
        let mut crossing = follow.crossing.iter().peekable();
        if out.len() - start > most {
            return Err(TOO_LARGE);
        }
        for &target in &follow.targets {
            number(target.into(), out);
            // Both are in order.
            match crossing.next_if(|(t, _)| *t == target) {
                Some(&(_, i)) => tags(&a.tags[i as usize], out),
                None => number(0, out),
            }
        }
    }
    number(a.finals.len() as u64, out);
    for end in &a.finals {
        out.push(end.is_some().into());
        if let Some(crossed) = end {
            tags(crossed, out);
        }
    }
    number(a.slots as u64, out);
    Ok(())
}

fn tags(crossed: &[Tag], out: &mut Vec<u8>) {
    number(crossed.len() as u64, out);
    for tag in crossed {
        let (closes, slot) = match *tag {
            Tag::Open(slot) => (false, slot),
            Tag::Close(slot) => (true, slot),
        };
        out.push(closes.into());
        number(slot.into(), out);
    }
}

/// LEB128.
fn number(mut n: u64, out: &mut Vec<u8>) {
    while n >= 0x80 {
        out.push(n as u8 | 0x80);
        n >>= 7;
    }
    out.push(n as u8);
}

/// Zigzagged.
fn signed(n: i64, out: &mut Vec<u8>) {
    number(((n << 1) ^ (n >> 63)) as u64, out);
}

fn text(s: &str, out: &mut Vec<u8>) {
    number(s.len() as u64, out);
    out.extend_from_slice(s.as_bytes());
}
