/**
 * Asking one runner for its answers to a batch. When the run fails, the batch is halved to find the case that breaks
 * it. The failure stays a finding in any case: also when all its parts pass, and when the budget ends the search.
 */
import { Array, Duration, Effect, FileSystem, Path, type PlatformError, Ref, Result } from "effect"
import { Answer, Failure } from "../core/answer.ts"
import { Finding } from "../core/finding.ts"
import { readAnswers, type ReadLine } from "../core/lines.ts"
import { type CannotStart, RunFailed } from "./errors.ts"
import { Findings } from "./findings.ts"
import { type Command, run, type Spawner } from "./process.ts"

export interface Runner {
  readonly name: string
  /** What to run for the cases in `file`. */
  readonly command: (file: string) => Command
  /** What it is made of: these must be there, and stay the same during a run. */
  readonly files: Array.NonEmptyReadonlyArray<string>
  readonly limits: Limits
}

export interface Limits {
  /** For one run on so many cases. */
  readonly time: (cases: number) => Duration.Duration
  readonly outputBytes: number
  /** After so many failed runs, or so much time in hangs, the runner is stopped: it is broken as a whole, not on one case. */
  readonly failedRuns: number
  readonly hanging: Duration.Duration
}

/** How a mode's cases are written for its runners, read back, and shown to people. */
export interface Protocol<Case> {
  /** One line, without its end. */
  readonly write: (c: Case) => string
  readonly read: ReadLine
  readonly show: (c: Case) => string
}

export type Batch<Case> = Array.NonEmptyReadonlyArray<Case>

/** An answer for each case, and whether a finding says why some are missing. */
interface Asked {
  readonly answers: ReadonlyArray<Answer>
  readonly explained: boolean
}

interface Spent {
  readonly failedRuns: number
  readonly hanging: Duration.Duration
}

const spend = (spent: Spent, failure: Failure): Spent => ({
  failedRuns: spent.failedRuns + 1,
  hanging: Failure.guards.Hung(failure) ? Duration.sum(spent.hanging, Duration.seconds(failure.seconds)) : spent.hanging,
})

const isOver = (spent: Spent, limits: Limits): boolean =>
  spent.failedRuns >= limits.failedRuns || Duration.isGreaterThanOrEqualTo(spent.hanging, limits.hanging)

/** The runner's `ask`, with a budget of its own that lasts for the whole fuzzer run. */
export const asking = Effect.fn("asking")(function* <Case>(runner: Runner, protocol: Protocol<Case>) {
  const fs = yield* FileSystem.FileSystem
  const path = yield* Path.Path
  const findings = yield* Findings
  const file = path.join(findings.folder, `${runner.name}.cases`)
  const budget = yield* Ref.make<Spent>({ failedRuns: 0, hanging: Duration.zero })

  const once = Effect.fn("once")(function* (cases: Batch<Case>) {
    yield* fs.writeFileString(file, Array.join(Array.map(cases, (c) => `${protocol.write(c)}\n`), ""))
    const output = yield* run(runner.command(file), { time: runner.limits.time(cases.length), outputBytes: runner.limits.outputBytes })
    return yield* Effect.fromResult(Result.mapError(readAnswers(output, cases.length, protocol.read), (failure) => RunFailed.make({ failure })))
  })

  /** Counts a failed run, and says so when it was the last one allowed. */
  const charge = Effect.fn("charge")(function* (failure: Failure) {
    const spent = yield* Ref.updateAndGet(budget, (before) => spend(before, failure))
    if (!isOver(spent, runner.limits)) return
    yield* findings.note(Finding.Stopped({ runner: runner.name, failedRuns: spent.failedRuns, hangingSeconds: Duration.toSeconds(spent.hanging), last: failure }))
  })

  const search = (cases: Batch<Case>): Effect.Effect<Asked, CannotStart | PlatformError.PlatformError, Spawner> =>
    Effect.flatMap(Ref.get(budget), (spent) =>
      isOver(spent, runner.limits)
        ? Effect.succeed({ answers: Array.map(cases, () => Answer.NotAsked()), explained: false })
        : once(cases).pipe(
          Effect.map((answers): Asked => ({ answers, explained: false })),
          Effect.catchTag("RunFailed", ({ failure }) => explain(cases, failure)),
        ))

  /** Looks for the smallest part of `cases` that fails, and notes it: a part, or else `cases` themselves. */
  const explain = Effect.fn("explain")(function* (cases: Batch<Case>, failure: Failure) {
    yield* charge(failure)
    const [left, right] = Array.splitAt(cases, cases.length >> 1)
    const parts: Asked = Array.isArrayNonEmpty(left) && Array.isArrayNonEmpty(right)
      ? yield* Effect.zipWith(search(left), search(right), (a, b) => ({ answers: Array.appendAll(a.answers, b.answers), explained: a.explained || b.explained }))
      : { answers: [Answer.NoAnswer({ failure })], explained: false }
    if (!parts.explained) yield* findings.note(Finding.RunFailed({ runner: runner.name, failure, cases: cases.length, first: protocol.show(Array.headNonEmpty(cases)) }))
    return { answers: parts.answers, explained: true }
  })

  return (cases: Batch<Case>) => Effect.map(search(cases), (asked) => asked.answers)
})
