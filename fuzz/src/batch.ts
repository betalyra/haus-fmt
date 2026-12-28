/**
 * Finding the cases that break a runner. A batch that fails (a crash, a hang, a line too few) is run again in halves,
 * down to the single cases that fail. When every part passes, the failure needs more than one case: then the batch
 * itself is reported, at its first case, so that no failure goes without a word.
 */

/** What a runner gave for some cases: an outcome for each, or why it failed. */
export type Attempt<O> = { readonly outcomes: readonly O[] } | { readonly failed: string }

interface Found<O> {
  readonly outcomes: readonly O[]
  /** Whether one of them stands for a failure of the runner. */
  readonly failed: boolean
}

/** An outcome for each case. `crash` makes the outcome of a case that the runner fails on. */
export function eachOutcome<C, O>(cases: readonly C[], attempt: (cases: readonly C[]) => Attempt<O>, crash: (why: string) => O): O[] {
  const find = (part: readonly C[]): Found<O> => {
    if (part.length === 0) return { outcomes: [], failed: false }
    const got = attempt(part)
    if ("outcomes" in got && got.outcomes.length === part.length) return { outcomes: got.outcomes, failed: false }
    const why = "failed" in got ? got.failed : `${got.outcomes.length} outcomes for ${part.length} cases`
    if (part.length === 1) return { outcomes: [crash(why)], failed: true }
    const middle = part.length >> 1
    const [a, b] = [find(part.slice(0, middle)), find(part.slice(middle))]
    const outcomes = [...a.outcomes, ...b.outcomes]
    if (a.failed || b.failed) return { outcomes, failed: true }
    return { outcomes: [crash(`only in a batch, of ${part.length} cases from this one on: ${why}`), ...outcomes.slice(1)], failed: true }
  }
  return [...find(cases).outcomes]
}
