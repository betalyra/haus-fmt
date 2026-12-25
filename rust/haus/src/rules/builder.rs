//! Building a [`Program`] from what the load checks of a schema file find
//! (spec/rules.md §7.2): its literals, and the operations of each clause.

use super::code::{Done, Env, Located, State};
use super::literals::{Literals, Numeral};
use super::{Capture, Check, Clause, Condition, Op, Operand, Program, Test, TypeRule, set_operations, skip};
use std::collections::HashMap;
use std::collections::hash_map::Entry;

/// Builds the program of one schema file, and keeps its literals: each
/// distinct one once.
#[derive(Debug, Clone, Default)]
pub struct Builder {
    literals: Literals,
    texts: HashMap<String, u32>,
    numbers: HashMap<(bool, Vec<u8>, i128), u32>,
    sets: HashMap<Vec<Operand>, u32>,
    /// The elements of each set, as they are written.
    sizes: Vec<usize>,
}

impl Builder {
    /// A string literal.
    pub fn text(&mut self, text: &str) -> Operand {
        Operand::Text(match self.texts.get(text) {
            Some(&i) => i,
            None => {
                let i = self.literals.add_text(text);
                self.texts.insert(text.to_owned(), i);
                i
            }
        })
    }

    /// A number literal compared with a compared-only number (§6.6), as a
    /// decimal text of any size: `-273.15`. Two of one value are the same.
    pub fn number(&mut self, text: &str) -> Operand {
        let number = Numeral::new(text.to_owned());
        Operand::Number(match self.numbers.entry(number.key()) {
            Entry::Occupied(i) => *i.get(),
            Entry::Vacant(entry) => *entry.insert(self.literals.add_number(number)),
        })
    }

    /// The set of these literals, all [`Operand::Int`], all
    /// [`Operand::Text`] or all [`Operand::Number`]: the same for the same
    /// ones in the same order (§7.2). None if they are of several kinds. An
    /// integer beyond 64 bits among [`Operand::Int`]s is an
    /// [`Operand::Number`]: it tells two sets apart, and equals no integer.
    pub fn set(&mut self, elements: &[Operand]) -> Option<u32> {
        if let Some(&i) = self.sets.get(elements) {
            return Some(i);
        }
        let ints: Vec<Operand> = elements.iter().copied().filter(|x| matches!(x, Operand::Int(_))).collect();
        let beyond = |x: &Operand| matches!(x, Operand::Int(_) | Operand::Number(_));
        let i = match !ints.is_empty() && elements.iter().all(beyond) {
            true => self.literals.add_set(&ints)?,
            false => self.literals.add_set(elements)?,
        };
        self.sets.insert(elements.to_vec(), i);
        self.sizes.push(elements.len());
        Some(i)
    }

    /// The value of `x`, a literal or the result of one of `ops`, if it is
    /// made of literals alone (the end of a capture's range, §5.4): a literal.
    pub fn constant(&self, ops: Operations, x: Operand) -> Option<Operand> {
        let results = vec![None; ops.ops.len()];
        let (literals, sizes) = (&self.literals, &self.sizes);
        let mut lowering = Lowering { literals, sizes, results, ops: ops.ops, out: vec![], operations: 0 };
        let value = lowering.needed(x);
        matches!(value, Operand::Bool(_) | Operand::Int(_) | Operand::Text(_) | Operand::Number(_)).then_some(value)
    }

    /// The clause with these conditions, whose operations are in `ops`;
    /// `binders` is how many nested binders it has (§7.4). Operations that no
    /// condition needs are left out, and those on literals alone are computed.
    ///
    /// # Panics
    ///
    /// If an operand or a capture names an operation, a literal or an `is` that isn't there.
    pub fn clause(
        &self,
        ops: Operations,
        captures: Vec<Capture>,
        mut conditions: Vec<Condition>,
        binders: u32,
    ) -> Clause {
        let mut lowering = Lowering {
            literals: &self.literals,
            sizes: &self.sizes,
            results: vec![None; ops.ops.len()],
            ops: ops.ops,
            out: vec![],
            operations: u64::from(binders),
        };
        conditions.iter_mut().for_each(|c| lowering.condition(c));
        let ops = skip::skipping(lowering.out, &mut conditions);
        let operations = u32::try_from(lowering.operations).unwrap_or(u32::MAX);
        // Of each match, the binder name it reads and where its slots begin.
        let matches = conditions.iter().filter_map(|c| match &c.test {
            Test::Is { bind, matcher } => Some((*bind, matcher.automaton.slots as u32)),
            Test::Holds { .. } => None,
        });
        let matches: Vec<(u32, u32)> = matches
            .scan(0, |next, (bind, slots)| {
                let first = *next;
                *next += slots;
                Some((bind, first))
            })
            .collect();
        let located = |Capture { run, slot, int }| {
            let (bind, first) = matches[run as usize];
            Located { bind, slot: first + slot, int }
        };
        Clause { ops, captures: captures.into_iter().map(located).collect(), conditions, operations }
    }

    /// The program of the file, `types` the rule of each type by its index.
    pub fn finish(self, mut types: Vec<TypeRule>) -> Program {
        types.iter_mut().for_each(|t| t.cases.sort_by(|a, b| a.tag.cmp(&b.tag)));
        Program { literals: self.literals, types }
    }
}

/// The operations of one clause: equal ones once (§7.2).
#[derive(Debug, Clone, Default)]
pub struct Operations {
    pub(super) ops: Vec<Op>,
    index: HashMap<Op, u32>,
}

impl Operations {
    /// The result of `op`, whose operands were added before.
    pub fn add(&mut self, op: Op) -> Operand {
        let next = self.ops.len() as u32;
        let i = *self.index.entry(op).or_insert(next);
        if i == next {
            self.ops.push(op);
        }
        Operand::Op(i)
    }

    /// How many there are, those included that no condition needs.
    pub fn len(&self) -> usize {
        self.ops.len()
    }

    pub fn is_empty(&self) -> bool {
        self.ops.is_empty()
    }
}

/// Turns a clause's operations into those that run, condition by condition
/// in the order they are checked, so that each is there once a condition reads it.
struct Lowering<'a> {
    literals: &'a Literals,
    sizes: &'a [usize],
    ops: Vec<Op>,
    /// What stands for each operation, once a condition needed it.
    results: Vec<Option<Operand>>,
    out: Vec<Op>,
    operations: u64,
}

impl Lowering<'_> {
    fn condition(&mut self, c: &mut Condition) {
        self.operations += c.nan.len() as u64;
        match &mut c.test {
            Test::Is { matcher, .. } => {
                let ranges = matcher.checks.iter().filter(|c| matches!(c, Check::Range { .. })).count();
                self.operations += (1 + matcher.automaton.slots + ranges) as u64;
                for check in &mut matcher.checks {
                    if let Check::Conditions { conditions, .. } = check {
                        conditions.iter_mut().for_each(|c| self.condition(c));
                    }
                }
            }
            Test::Holds { ops, result } => {
                let start = self.out.len() as u32;
                *result = self.needed(*result);
                *ops = start..self.out.len() as u32;
            }
        }
    }

    /// What stands for `x`, the operations it needs that no condition
    /// needed before it lowered.
    fn needed(&mut self, x: Operand) -> Operand {
        let mut found = vec![];
        let mut pending = vec![x];
        while let Some(x) = pending.pop() {
            if let Operand::Op(i) = x
                && self.results[i as usize].is_none()
            {
                // Marked, so that it is found once; lowered below.
                self.results[i as usize] = Some(x);
                found.push(i as usize);
                self.ops[i as usize].all(|x| {
                    pending.push(x);
                    true
                });
            }
        }
        let counted = |&i: &usize| match self.ops[i] {
            Op::InSet(_, set) => set_operations(self.sizes[set as usize]),
            _ => 1,
        };
        self.operations += found.iter().map(counted).sum::<u64>();
        // An operation's operands were added before it.
        found.sort_unstable();
        for i in found {
            self.results[i] = Some(self.lowered(self.ops[i]));
        }
        self.resolved(x)
    }

    fn resolved(&self, x: Operand) -> Operand {
        match x {
            Operand::Op(i) => self.results[i as usize].unwrap_or(x),
            x => x,
        }
    }

    fn lowered(&mut self, op: Op) -> Operand {
        let op = op.map(|x| self.resolved(x));
        let literal = |x| matches!(x, Operand::Bool(_) | Operand::Int(_) | Operand::Text(_) | Operand::Number(_));
        let computed = match op {
            Op::Has(_) | Op::Default(..) => None,
            Op::If(Operand::Bool(c), a, b) => Some(if c { a } else { b }),
            op if op.all(literal) => {
                let env = Env { literals: self.literals, args: &[], captures: &[] };
                match env.apply(op, &mut State::default(), &mut 0) {
                    Done::Bool(b) => Some(Operand::Bool(b)),
                    Done::Int(n) => Some(Operand::Int(n)),
                    Done::Text(i) => Some(Operand::Text(i)),
                    Done::Wide(_) | Done::Capture(_) => None,
                }
            }
            _ => None,
        };
        computed.unwrap_or_else(|| {
            self.out.push(op);
            Operand::Op(self.out.len() as u32 - 1)
        })
    }
}
