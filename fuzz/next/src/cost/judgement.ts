/**
 * The judgement of a cost: from what the old judges say of their measurements (../../../src/measure.ts, flat.ts,
 * worst-cells.ts) to one of four words. They let some runs pass that never gave an answer; here none does.
 */
import { Array, Data, Option } from "effect"
import type { FlatRow } from "../../../src/flat.ts"
import { ending, type Result, type Run } from "../../../src/measure.ts"
import type { Row as WorstRow } from "../../../src/worst-cells.ts"

export type Judgement = Data.TaggedEnum<{
  /** Judged, and no more than it may be. */
  Fine: {}
  /** Measured, but the work was too small to say how it grows. */
  TooLittle: {}
  /** The last step grew too fast, and no larger one says whether that was chance. */
  Unconfirmed: { readonly why: string }
  /** It grows too fast, is too much, or a run gave no answer. */
  Bad: { readonly why: string }
}>
export const Judgement = Data.taggedEnum<Judgement>()

export const isBad = Judgement.$is("Bad")

/** A run that gave no answer, in a few words. */
const noAnswer = (r: Run): string => (r.killed === "time" ? "no answer within the time limit" : r.killed === "rss" ? "killed for its memory" : ending(r))

/** `failed`: every run that failed on the way, also those that the old judge measures again and then forgets. */
export const ofGrowth = (r: Result, failed: ReadonlyArray<Run>): Judgement => {
  const { verdict } = r
  if (verdict.kind === "fail" || verdict.kind === "crash") return Judgement.Bad({ why: verdict.why })
  const [first] = failed
  if (first !== undefined) return Judgement.Bad({ why: `a run failed: ${noAnswer(first)}` })
  if (Array.isReadonlyArrayEmpty(r.steps)) return Judgement.Bad({ why: "nothing was measured" })
  if (verdict.kind === "warn") return Judgement.Unconfirmed({ why: verdict.why })
  return Array.some(r.steps, (s) => s.judged === true || s.memJudged === true) ? Judgement.Fine() : Judgement.TooLittle()
}

/** A reader whose longest stream wasn't measured isn't known to be flat. */
export const ofFlat = ({ verdict, notes }: FlatRow): Judgement =>
  verdict.kind === "pass" ? Judgement.Fine() : Judgement.Bad({ why: Array.join([verdict.why, ...notes], "; ") })

export const ofWorst = ({ note }: WorstRow): Judgement => Option.match(Option.fromUndefinedOr(note), { onNone: () => Judgement.Fine(), onSome: (why) => Judgement.Bad({ why }) })

export const judgementText: (j: Judgement) => string = Judgement.$match({
  Fine: () => "ok",
  TooLittle: () => "ok (too little work to judge)",
  Unconfirmed: ({ why }) => `UNCONFIRMED ${why}`,
  Bad: ({ why }) => `BAD ${why}`,
})
