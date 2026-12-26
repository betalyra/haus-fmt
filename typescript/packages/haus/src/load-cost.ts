/**
 * The load cost of a schema (spec §14, "The compiled schema and its cost"): one budget for all its files, paid before
 * the work; and the meter of that work (spec §14, "A meter for loading").
 */
import { quoteText } from "./chars.js"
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

/** A type, named pattern or character set, and what was paid for it. `of` tells it from others: a type's id, else its syntax. */
interface Paid {
  readonly of: unknown
  readonly name: string
  cost: number
}
/** So many of the dearest definitions a message names. */
const SHOWN = 3

/** A number for a message, a `,` between its thousands: exact, or the most that a number is exactly. */
const grouped = (n: number): string => String(Math.min(n, Number.MAX_SAFE_INTEGER)).replace(/\B(?=(\d{3})+$)/g, ",")

export class LoadCost {
  /** Type nodes, members, the nodes of conditions and patterns, the runs of character sets. */
  entries = 0
  /** `P × (P + R)` of each use of a pattern. */
  pairs = 0
  steps = 0
  /** Where the types are being loaded. */
  at: Place | undefined
  /** The definition that is being paid for. */
  private now: Paid | undefined
  /** The dearest before it, dearest first: one more than a message names, as the one paid for now can be among them. */
  private dearest: Paid[] = []
  /** The steps allowed when `allowed` was last asked. */
  private most = 0

  /** `characters`: the length of the schema's files. */
  constructor(readonly characters: number) {}

  get total(): number {
    return ENTRY * this.entries + this.pairs
  }

  /** What is paid from here on is for the definition `name`, for which `entries` are paid already. */
  turn(of: unknown, name: string, entries = 0): void {
    const done = this.now
    if (done?.of === of) return
    this.now = { of, name, cost: ENTRY * entries }
    // Most definitions are no dearer than those.
    if (done === undefined || done.cost === 0 || (this.dearest.length > SHOWN && done.cost <= this.dearest[SHOWN]!.cost)) return
    const known = this.dearest.findIndex((p) => p.of === done.of)
    if (known >= 0) this.dearest.splice(known, 1)
    const cheaper = this.dearest.findIndex((p) => p.cost < done.cost)
    this.dearest.splice(cheaper < 0 ? this.dearest.length : cheaper, 0, done)
    if (this.dearest.length > SHOWN + 1) this.dearest.pop()
  }

  /** Counts work about to be done; false when it is over the budget, and must not be done. */
  pay(entries: number, pairs = 0): boolean {
    this.entries += entries
    this.pairs += pairs
    if (this.now !== undefined) this.now.cost += ENTRY * entries + pairs
    return this.total <= LOAD_BUDGET
  }

  /** Why a schema whose cost is over the budget doesn't load. */
  over(): string {
    const others = this.dearest.filter((p) => p.of !== this.now?.of).slice(0, SHOWN).map((p) => `${quoteText(p.name)} (${grouped(p.cost)})`)
    return `the schema costs too much to load: ${grouped(this.total)}${this.now === undefined ? "" : ` with ${quoteText(this.now.name)}`}, at most ${grouped(LOAD_BUDGET)} (spec §14)${others.length === 0 ? "" : `. The dearest so far: ${others.join(", ")}`}`
  }

  /** Forgets the definitions, which would keep the files' syntax. */
  loaded(): void {
    this.at = this.now = undefined
    this.dearest = []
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
