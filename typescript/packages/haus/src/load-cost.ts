/**
 * The load cost of a schema (spec §14, "The compiled schema and its cost"): one budget for all its files, paid before
 * the work; and the meter of that work (spec §14, "A meter for loading").
 */
import { RuleError } from "./rules/syntax.js"

/** The budget: a fixed limit, the same in every binding. */
export const LOAD_BUDGET = 2 ** 24
/** What an entry counts. */
const ENTRY = 32
/** The most steps for each character of the schema's files and each unit of its load cost; at most 3.9 are measured (a set of 9000 runs that many patterns use). */
const STEPS = 8
/** Steps that any schema may take besides. */
const FREE_STEPS = 65_536

/** A definition, where an error of loading is reported. */
export interface Place {
  readonly unit: { readonly fail: (code: "step-budget", reason: string, pos: number) => never }
  readonly pos: number
}

export class LoadCost {
  /** Type nodes, members, the nodes of conditions and patterns, the runs of character sets. */
  entries = 0
  /** `P × (P + R)` of each use of a pattern. */
  pairs = 0
  steps = 0
  /** Where the types are being loaded. */
  at: Place | undefined
  /** The steps allowed when `allowed` was last asked. */
  private most = 0

  /** `characters`: the length of the schema's files. */
  constructor(readonly characters: number) {}

  get total(): number {
    return ENTRY * this.entries + this.pairs
  }

  /** Counts work about to be done; false when it is over the budget, and must not be done. */
  pay(entries: number, pairs = 0): boolean {
    this.entries += entries
    this.pairs += pairs
    return this.total <= LOAD_BUDGET
  }

  /** The most steps that loading may have taken by now. */
  allowed(): number {
    return STEPS * (this.characters + this.total) + FREE_STEPS
  }

  /** Counts turns of the loops that load, before they are made. No schema takes more than `allowed`: it is a mistake in this package. */
  step(turns: number): void {
    this.steps += turns
    if (this.steps <= this.most) return
    this.most = this.allowed()
    if (this.steps > this.most) throw new RuleError("step-budget", `loading took more than ${this.most} steps, the most that this schema may take: a mistake in the binding, please report it`)
  }

  /** The meter of building more from a schema that is loaded, as long as loading it was. */
  again(): LoadCost {
    const cost = new LoadCost(this.characters)
    cost.pay(this.entries, this.pairs)
    return cost
  }

  /** Runs `f`, which loads types: too many steps are an error at the definition it came to. */
  metered<T>(f: () => T): T {
    try {
      return f()
    } catch (e) {
      if (e instanceof RuleError && e.code === "step-budget" && this.at !== undefined) return this.at.unit.fail(e.code, e.message, this.at.pos)
      throw e
    }
  }
}

export const overBudget = `the schema costs more than ${LOAD_BUDGET} to load (spec §14)`
