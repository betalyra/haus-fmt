//! Skipping what one side of `if`, `and` or `or` alone needs, where the
//! other side decides. No operation can fail (spec/rules.md §9.4), so that
//! changes nothing but the time.

use super::{Check, Condition, Op, Operand, Test};

/// Clauses with more operations stay as they are: none loads (§7.4).
const MOST: usize = 128;

/// Fewer operations than this run as fast as they are skipped.
const FEWEST: usize = 2;

/// Operations that run only where the condition of the operation `gate` is `when`.
struct Side {
    gate: usize,
    when: bool,
    /// The side the gate is on itself, if it is on one.
    outer: Option<usize>,
    depth: usize,
}

/// `ops`, each before what reads it, with those that one side alone needs
/// behind an [`Op::Skip`]; the conditions name them by their new places.
pub(super) fn skipping(ops: Vec<Op>, conditions: &mut [Condition]) -> Vec<Op> {
    if ops.len() > MOST {
        return ops;
    }
    let (sides, on) = sides(&ops, conditions);
    // An operation's place: the gates it is behind, each just before the
    // gate itself, then its own.
    let place = |i: usize| {
        let mut at = vec![(i, 2, i)];
        let mut side = on[i];
        while let Some(s) = side {
            at.push((sides[s].gate, u8::from(sides[s].when), s));
            side = sides[s].outer;
        }
        at.reverse();
        at
    };
    let mut places: Vec<_> = (0..ops.len()).map(|i| (place(i), i)).collect();
    places.sort();

    let mut out: Vec<Op> = Vec::with_capacity(ops.len());
    let mut moved = vec![0u32; ops.len()];
    // The sides being written, each with the place of its skip, if it has one.
    let mut open: Vec<(usize, Option<usize>)> = vec![];
    for (n, (place, i)) in places.iter().enumerate() {
        let behind: Vec<usize> = place[..place.len() - 1].iter().map(|&(_, _, s)| s).collect();
        let same = open.iter().zip(&behind).take_while(|((s, _), b)| s == *b).count();
        close(&mut out, &mut open, same);
        for &s in &behind[same..] {
            let many = places[n..].iter().take_while(|(p, _)| p.get(open.len()).is_some_and(|x| x.2 == s && x.1 < 2));
            let skip = (many.count() >= FEWEST).then(|| {
                // Its condition is known: it is on the outer side, before this one.
                out.push(Op::Skip(moved_to(condition(ops[sides[s].gate]), &moved), sides[s].when, 0));
                out.len() - 1
            });
            open.push((s, skip));
        }
        moved[*i] = out.len() as u32;
        out.push(ops[*i].map(|x| moved_to(x, &moved)));
    }
    close(&mut out, &mut open, 0);

    for_each(conditions, &mut |range, result| {
        let ends = |i: u32| if i == 0 { 0 } else { moved[i as usize - 1] + 1 };
        // A condition's operations stay together, its last one last.
        *range = ends(range.start)..ends(range.end);
        *result = moved_to(*result, &moved);
    });
    out
}

/// Ends the sides being written but the first `keep`: their skips lead past what they hold.
fn close(out: &mut [Op], open: &mut Vec<(usize, Option<usize>)>, keep: usize) {
    let end = out.len();
    for (_, skip) in open.drain(keep..) {
        if let Some(at) = skip
            && let Op::Skip(_, _, n) = &mut out[at]
        {
            *n = (end - at - 1) as u32;
        }
    }
}

fn moved_to(x: Operand, moved: &[u32]) -> Operand {
    match x {
        Operand::Op(i) => Operand::Op(moved[i as usize]),
        x => x,
    }
}

/// What decides which side of the operation is needed.
fn condition(gate: Op) -> Operand {
    match gate {
        Op::If(c, _, _) | Op::And(c, _) | Op::Or(c, _) => c,
        _ => Operand::Bool(true),
    }
}

/// The sides there are, and the innermost one each operation is on: the one
/// that all that read it are on. None for one that always runs, as one that
/// another condition reads.
fn sides(ops: &[Op], conditions: &mut [Condition]) -> (Vec<Side>, Vec<Option<usize>>) {
    let mut sides: Vec<Side> = vec![];
    // Which condition each operation is run for.
    let mut home = vec![0; ops.len()];
    // None before a reader is found.
    let mut on: Vec<Option<Option<usize>>> = vec![None; ops.len()];
    let mut n = 0;
    for_each(conditions, &mut |range, result| {
        n += 1;
        home[range.start as usize..range.end as usize].fill(n);
        if let Operand::Op(i) = *result {
            on[i as usize] = Some(None);
        }
    });
    for i in (0..ops.len()).rev() {
        let here = on[i].flatten();
        let mut side = |when: bool| {
            let depth = here.map_or(0, |s: usize| sides[s].depth) + 1;
            sides.push(Side { gate: i, when, outer: here, depth });
            Some(sides.len() - 1)
        };
        let readers: Vec<(Operand, Option<usize>)> = match ops[i] {
            Op::If(c, a, b) => vec![(c, here), (a, side(true)), (b, side(false))],
            Op::And(a, b) => vec![(a, here), (b, side(true))],
            Op::Or(a, b) => vec![(a, here), (b, side(false))],
            op => {
                let mut all = vec![];
                op.all(|x| {
                    all.push((x, here));
                    true
                });
                all
            }
        };
        for (x, reader) in readers {
            if let Operand::Op(j) = x {
                let j = j as usize;
                let reader = if home[i] == home[j] { reader } else { None };
                on[j] = Some(on[j].map_or(reader, |other| common(&sides, other, reader)));
            }
        }
    }
    (sides, on.into_iter().map(Option::flatten).collect())
}

/// The innermost side that both are on.
fn common(sides: &[Side], a: Option<usize>, b: Option<usize>) -> Option<usize> {
    let (mut a, mut b) = (a?, b?);
    while a != b {
        let deeper = if sides[a].depth >= sides[b].depth { &mut a } else { &mut b };
        *deeper = sides[*deeper].outer?;
    }
    Some(a)
}

/// Calls `f` with the operations and the result of each condition, in the
/// order they are checked.
fn for_each(conditions: &mut [Condition], f: &mut impl FnMut(&mut std::ops::Range<u32>, &mut Operand)) {
    for c in conditions {
        match &mut c.test {
            Test::Is { matcher, .. } => {
                for check in &mut matcher.checks {
                    if let Check::Conditions { conditions, .. } = check {
                        conditions.iter_mut().for_each(|c| {
                            if let Test::Holds { ops, result } = &mut c.test {
                                f(ops, result);
                            }
                        });
                    }
                }
            }
            Test::Holds { ops, result } => f(ops, result),
        }
    }
}
