/** The load cost of a schema (spec §14, "The compiled schema and its cost"): one budget for all its files, paid before the work. */

/** The budget: a fixed limit, the same in every binding. */
export const LOAD_BUDGET = 2 ** 24
/** What an entry counts. */
const ENTRY = 32

export class LoadCost {
  /** Type nodes, members, the nodes of conditions and patterns, the runs of character sets. */
  entries = 0
  /** `P × (P + R)` of each use of a pattern. */
  pairs = 0

  get total(): number {
    return ENTRY * this.entries + this.pairs
  }

  /** Counts work about to be done; false when it is over the budget, and must not be done. */
  pay(entries: number, pairs = 0): boolean {
    this.entries += entries
    this.pairs += pairs
    return this.total <= LOAD_BUDGET
  }
}

export const overBudget = `the schema costs more than ${LOAD_BUDGET} to load (spec §14)`
