//! The load cost of a schema (spec §14, "The load cost"): its entries, and
//! the pairs of positions of its patterns. Each is added before the work it
//! stands for, which isn't done when it would bring the cost over the budget.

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

/// The cost would be over the budget: `schema-too-large`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct OverBudget;

impl Cost {
    /// The load cost: 32 for each entry, and the pairs.
    pub fn total(self) -> u64 {
        self.entries.saturating_mul(ENTRY).saturating_add(self.pairs)
    }

    /// The cost with `entries` and `pairs` more, if the budget allows it.
    pub(crate) fn add(&mut self, entries: u64, pairs: u64) -> Result<(), OverBudget> {
        let more = Cost { entries: self.entries.saturating_add(entries), pairs: self.pairs.saturating_add(pairs) };
        match more.total() <= MAX_LOAD_COST {
            true => {
                *self = more;
                Ok(())
            }
            false => Err(OverBudget),
        }
    }
}

impl OverBudget {
    pub(crate) fn reason(self) -> String {
        format!("the schema costs more to load than the {MAX_LOAD_COST} a schema may (spec §14, \"The load cost\")")
    }
}

/// The costs of a load: that of the schema, and that of the standard
/// modules it imports, which don't count in it.
#[derive(Debug, Default)]
pub(crate) struct Budget {
    pub schema: Cost,
    standard: Cost,
}

impl Budget {
    /// The cost that a file adds to.
    pub(crate) fn of(&mut self, standard: bool) -> &mut Cost {
        if standard { &mut self.standard } else { &mut self.schema }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn nothing_is_added_over_the_budget() {
        let mut cost = Cost::default();
        assert_eq!(cost.add(MAX_LOAD_COST / 32, 0), Ok(()));
        assert_eq!(cost.add(0, 1), Err(OverBudget));
        assert_eq!(cost.add(u64::MAX, u64::MAX), Err(OverBudget));
        assert_eq!(cost.total(), MAX_LOAD_COST);
    }
}
