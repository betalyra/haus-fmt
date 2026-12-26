//! The load cost of a schema (spec §14, "The load cost"): its entries, and
//! the pairs of positions of its patterns. Each is added before the work it
//! stands for, which isn't done when it would bring the cost over the budget.
//! And a meter of that work (§14, "A meter for loading"), which no schema
//! exceeds unless the loader does work that nothing counts.

use crate::{grouped, quote};
use haus::ErrorCode as Code;
use std::cell::{Cell, RefCell};
use std::sync::Arc;

/// The most a schema may cost to load.
pub const MAX_LOAD_COST: u64 = 1 << 24;
/// What one entry costs.
const ENTRY: u64 = 32;

/// What a schema costs to load.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct Cost {
    /// The entries of its types and of its rules.
    pub entries: u64,
    /// The sum of `P × (P + R)` over the uses of patterns (spec/rules.md §7.3).
    pub pairs: u64,
}

/// Why loading stops.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Over {
    /// The cost would be over the budget.
    Budget,
    /// The steps are more than the text and the cost allow.
    Steps,
}

impl Over {
    pub(crate) fn code(self) -> Code {
        match self {
            Over::Budget => Code::SchemaTooLarge,
            Over::Steps => Code::StepBudget,
        }
    }
}

impl Cost {
    /// The load cost: 32 for each entry, and the pairs.
    pub fn total(self) -> u64 {
        self.entries.saturating_mul(ENTRY).saturating_add(self.pairs)
    }

    /// The cost with `entries` and `pairs` more.
    fn with(self, entries: u64, pairs: u64) -> Cost {
        Cost { entries: self.entries.saturating_add(entries), pairs: self.pairs.saturating_add(pairs) }
    }
}

/// A type, named pattern or character set of a file, and what was paid for it.
#[derive(Debug)]
struct Paid {
    unit: usize,
    name: Arc<str>,
    cost: u64,
}

impl Paid {
    fn is(&self, o: &Paid) -> bool {
        self.unit == o.unit && self.name == o.name
    }
}

/// So many of the dearest definitions a message names.
const SHOWN: usize = 3;

/// The definition that is loaded, and the dearest before it: one more than a
/// message names, as the one that is loaded can be among them.
#[derive(Debug, Default)]
struct Dearest {
    now: Option<Paid>,
    /// Dearest first; of equal ones, the one loaded first.
    before: Vec<Paid>,
}

impl Dearest {
    /// `next` is loaded from here on.
    fn turn(&mut self, next: Paid) {
        if self.now.as_ref().is_some_and(|now| now.is(&next)) {
            return;
        }
        let Some(done) = self.now.replace(next).filter(|done| done.cost > 0) else { return };
        // Most definitions are no dearer than those.
        if self.before.get(SHOWN).is_some_and(|least| done.cost <= least.cost) {
            return;
        }
        self.before.retain(|p| !p.is(&done));
        let place = self.before.partition_point(|p| p.cost >= done.cost);
        self.before.insert(place, done);
        self.before.truncate(SHOWN + 1);
    }
}

/// The steps that loading may take for each byte of the schema's files and
/// each unit of its cost: over twice the most measured, 5.8, of patterns of
/// one position that reads a set of 9,000 runs.
pub(crate) const STEPS: u64 = 16;
/// The steps it may take beyond those.
const MORE_STEPS: u64 = 1 << 16;

/// What a load has paid so far: the cost of the schema, and that of the
/// standard modules it imports, which doesn't count in it; and the steps it
/// may still take.
#[derive(Debug)]
pub(crate) struct Budget {
    schema: Cell<Cost>,
    /// The cost that was over the budget, if one was.
    over: Cell<u64>,
    dearest: RefCell<Dearest>,
    standard: Cell<Cost>,
    steps_left: Cell<u64>,
    /// The steps for each byte and each unit of the cost: [`STEPS`], but for tests.
    steps: u64,
}

impl Budget {
    /// For files of `text` bytes.
    pub(crate) fn new(text: usize, steps: u64) -> Budget {
        let left = steps.saturating_mul(text as u64).saturating_add(MORE_STEPS);
        Budget {
            schema: Cell::default(),
            over: Cell::default(),
            dearest: RefCell::default(),
            standard: Cell::default(),
            steps_left: Cell::new(left),
            steps,
        }
    }

    /// What is paid from here on is for the definition `name` of the file
    /// `unit`, for which `entries` are paid already.
    pub(crate) fn turn(&self, unit: usize, name: Arc<str>, entries: u64) {
        self.dearest.borrow_mut().turn(Paid { unit, name, cost: entries.saturating_mul(ENTRY) });
    }

    /// Pays for work before it is done, from the budget of the schema or of its standard modules.
    pub(crate) fn pay(&self, standard: bool, entries: u64, pairs: u64) -> Result<(), Over> {
        let cost = if standard { &self.standard } else { &self.schema };
        let after = cost.get().with(entries, pairs);
        if after.total() > MAX_LOAD_COST {
            self.over.set(after.total());
            return Err(Over::Budget);
        }
        let paid = after.total() - cost.replace(after).total();
        if !standard && let Some(now) = &mut self.dearest.borrow_mut().now {
            now.cost += paid;
        }
        self.steps_left.update(|left| left.saturating_add(self.steps * paid));
        Ok(())
    }

    /// Why loading stops, for a message.
    pub(crate) fn reason(&self, over: Over) -> String {
        if over == Over::Steps {
            return "loading takes more steps than any schema needs: a mistake in the binding, please report it \
                    (spec §14, \"A meter for loading\")"
                .to_owned();
        }
        let Dearest { now, before } = &*self.dearest.borrow();
        let with = now.as_ref().map(|now| format!(" with {}", quote(&now.name))).unwrap_or_default();
        let (cost, most) = (grouped(self.over.get()), grouped(MAX_LOAD_COST));
        let reason = format!("the schema costs too much to load: {cost}{with}, at most {most} (spec §14)");
        let others = before.iter().filter(|p| now.as_ref().is_none_or(|now| !now.is(p)));
        let others: Vec<String> =
            others.take(SHOWN).map(|p| format!("{} ({})", quote(&p.name), grouped(p.cost))).collect();
        match others.is_empty() {
            true => reason,
            false => format!("{reason}. The dearest so far: {}", others.join(", ")),
        }
    }

    /// What was paid from the budget of the schema, or of its standard modules.
    pub(crate) fn paid(&self, standard: bool) -> Cost {
        if standard { self.standard.get() } else { self.schema.get() }
    }

    /// Counts `n` steps, before they are taken: a turn of a loop each, or an
    /// operation on a row of a pattern's states (spec/rules.md §9.6).
    pub(crate) fn step(&self, n: usize) -> Result<(), Over> {
        let left = self.steps_left.get().checked_sub(n as u64).ok_or(Over::Steps)?;
        self.steps_left.set(left);
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn nothing_is_added_over_the_budget() {
        let budget = Budget::new(0, STEPS);
        assert_eq!(budget.pay(false, MAX_LOAD_COST / 32, 0), Ok(()));
        assert_eq!(budget.pay(false, 0, 1), Err(Over::Budget));
        assert_eq!(budget.pay(false, u64::MAX, u64::MAX), Err(Over::Budget));
        assert_eq!(budget.paid(false).total(), MAX_LOAD_COST);
    }

    #[test]
    fn steps_are_allowed_for_the_text_and_the_cost() {
        let budget = Budget::new(10, 3);
        assert_eq!(budget.step((1 << 16) + 30), Ok(()));
        assert_eq!(budget.step(1), Err(Over::Steps));
        assert_eq!(budget.pay(true, 1, 0), Ok(()));
        assert_eq!(budget.step(96), Ok(()));
        assert_eq!(budget.step(1), Err(Over::Steps));
    }
}
