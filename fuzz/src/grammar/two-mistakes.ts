/**
 * Two mistakes in one type's rule, in two clauses: the one of the earlier step is reported, wherever it stands
 * (spec/rules.md §8.1, §8.2). A single mistake can't show the order, and random files have two too seldom.
 */
import { Array, Option, Order, String } from "effect"
import { LOADS, NOTHING_NEW, refusedWith, type RuleCase } from "./rule-case.ts"

interface Mistake {
  /** The number of the step that finds it. */
  readonly step: number
  readonly code: string
  /** The binder's names and the condition of a clause for a case with one `String`. */
  readonly binder?: string
  readonly condition: string
}

const NONE: Mistake = { step: 99, code: "", condition: "len(s) >= 0" }
const MISTAKES: ReadonlyArray<Mistake> = [
  NONE,
  { step: 1, code: "rule-invalid", binder: "s, t", condition: "1 > 0" },
  { step: 2, code: "rule-invalid", condition: "nobody > 0" },
  { step: 3, code: "rule-too-large", condition: `len(s)${String.repeat(95)(" + 1")} > 0` },
  { step: 4, code: "rule-invalid", condition: "len(s) * 549755813888 > 0" },
  { step: 4, code: "rule-invalid", condition: "len(s) in {0, 9223372036854775808}" },
  { step: 5, code: "rule-invalid", condition: 's is "a"* "a"*' },
  { step: 6, code: "rule-too-large", condition: 's is c* "a" c*31' },
]
/** The examples are looked at last. */
const EXAMPLES: ReadonlyArray<{ readonly step: number; readonly code: string; readonly text: string }> = [
  { step: 99, code: "", text: 'ok A("a")\n  bad B("a")' },
  { step: 7, code: "rule-invalid", text: 'ok A("a")\n  bad B(1)' },
]

const byStep = Order.mapInput(Order.Number, (m: { readonly step: number }) => m.step)
const clause = (tag: string, { binder = "s", condition }: Mistake): string => `where ${tag}(${binder}): ${condition}`

export const twoMistakes: ReadonlyArray<RuleCase> = Array.flatMap(MISTAKES, (first) =>
  Array.flatMap(MISTAKES, (second) =>
    Array.map(EXAMPLES, (examples): RuleCase => {
      const { code } = Array.min([first, second, examples], byStep)
      return {
        text: `chars c = "a" | "b"\n\ntype T = closed < A String | B String >\n  by "test"\n  ${clause("A", first)}\n  ${clause("B", second)}\n  ${examples.text}\n`,
        cases: [],
        expect: Option.some(code === "" ? [LOADS] : refusedWith(code)),
        derivation: NOTHING_NEW,
      }
    })))
