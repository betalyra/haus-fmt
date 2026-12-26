//! The load cost of a schema (spec §14, "The load cost"): its entries, and
//! the pairs of positions of its patterns. Each is added before the work it
//! stands for, which isn't done when it would bring the cost over the budget.
//! And a meter of that work (§14, "A meter for loading"), which no schema
//! exceeds unless the loader does work that nothing counts.

use haus::ErrorCode as Code;
use std::cell::Cell;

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

    pub(crate) fn reason(self) -> String {
        match self {
            Over::Budget => format!(
                "the schema costs more to load than the {MAX_LOAD_COST} a schema may (spec §14, \"The load cost\")"
            ),
            Over::Steps => {
                "loading takes more steps than any schema needs: a mistake in the binding, please report it \
                            (spec §14, \"A meter for loading\")"
                    .to_owned()
            }
        }
    }
}

impl Cost {
    /// The load cost: 32 for each entry, and the pairs.
    pub fn total(self) -> u64 {
        self.entries.saturating_mul(ENTRY).saturating_add(self.pairs)
    }

    /// The cost with `entries` and `pairs` more, if the budget allows it.
    fn with(self, entries: u64, pairs: u64) -> Result<Cost, Over> {
        let more = Cost { entries: self.entries.saturating_add(entries), pairs: self.pairs.saturating_add(pairs) };
        if more.total() <= MAX_LOAD_COST { Ok(more) } else { Err(Over::Budget) }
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
    standard: Cell<Cost>,
    steps_left: Cell<u64>,
    /// The steps for each byte and each unit of the cost: [`STEPS`], but for tests.
    steps: u64,
}

impl Budget {
    /// For files of `text` bytes.
    pub(crate) fn new(text: usize, steps: u64) -> Budget {
        let left = steps.saturating_mul(text as u64).saturating_add(MORE_STEPS);
        Budget { schema: Cell::default(), standard: Cell::default(), steps_left: Cell::new(left), steps }
    }

    /// Pays for work before it is done, from the budget of the schema or of its standard modules.
    pub(crate) fn pay(&self, standard: bool, entries: u64, pairs: u64) -> Result<(), Over> {
        let cost = if standard { &self.standard } else { &self.schema };
        let (before, after) = (cost.get(), cost.get().with(entries, pairs)?);
        cost.set(after);
        self.steps_left.update(|left| left.saturating_add(self.steps * (after.total() - before.total())));
        Ok(())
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
