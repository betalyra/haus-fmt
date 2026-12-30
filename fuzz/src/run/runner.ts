/**
 * Asking one runner for its answers to a batch. When the run fails, the batch is halved to find the case that breaks
 * it. The failure stays a finding in any case: also when all its parts pass, and when the budget ends the search.
 */
import { Array, Duration, Effect, type FileSystem, Option, Path, type PlatformError, Ref, Result } from "effect"
import { Answer, Failure } from "../core/answer.ts"
import { Finding } from "../core/finding.ts"
import { type Arrange, readAnswers, type ReadLine } from "../core/lines.ts"
import { type CannotStart, RunFailed } from "./errors.ts"
import { Findings } from "./findings.ts"
import { type Batch, type Input, writeCases } from "./input.ts"
import { type Command, type MemoryLimit, run, type Spawner } from "./process.ts"

export interface Runner<Case> {
  readonly name: string
  readonly program: Command
  /** What it is made of: these must be there, and stay the same during a run. */
  readonly files: Array.NonEmptyReadonlyArray<string>
  readonly asks: Asks<Case>
  readonly limits: Limits
}

/** How a runner gets its cases, and what it is asked about them. */
export interface Asks<Case> {
  readonly input: Input<Case>
  /** For a batch that has cases like this one (a mode's batches have one kind only). None: its binding has nothing for them. */
  readonly question: (like: Case) => Option.Option<Question<Case>>
}

export interface Question<in Case = unknown> {
  /** Arguments after the program's own, for so many cases written to `path`. */
  readonly args: (path: string, cases: number) => ReadonlyArray<string>
  readonly read: ReadLine
  /** Where a case has more lines than one, or a file of cases a line of its own. */
  readonly arrange?: Arrange
  /** What the answer says about this case, where the line alone doesn't tell. */
  readonly about?: (c: Case, answer: Answer) => Answer
}

export interface Limits {
  /** For one run on so many cases. */
  readonly time: (cases: number) => Duration.Duration
  readonly outputBytes: number
  /** For runs on hostile cases. */
  readonly memory?: MemoryLimit
  /** After so many failed runs, or so much time in hangs, the runner is stopped: it is broken as a whole, not on one case. */
  readonly failedRuns: number
  readonly hanging: Duration.Duration
}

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

/** The runner's `ask` for cases that are written to `path`, with a budget of its own that lasts for the whole fuzzer run. */
export const asking = Effect.fn("asking")(function* <Case>(runner: Runner<Case>, show: (c: Case) => string) {
  const { program, args } = runner.program
  const { input, question } = runner.asks
  const { join } = yield* Path.Path
  const findings = yield* Findings
  /** Parts of a batch are this runner's alone. */
  const own = join(findings.folder, `part-${runner.name}`)
  const budget = yield* Ref.make<Spent>({ failedRuns: 0, hanging: Duration.zero })

  const once = Effect.fn("once")(function* (asked: Question<Case>, cases: Batch<Case>, path: string) {
    const command: Command = { program, args: Array.appendAll(args, asked.args(path, cases.length)) }
    const output = yield* run(command, { ...runner.limits, time: runner.limits.time(cases.length) })
    const answers = yield* Effect.fromResult(Result.mapError(readAnswers(output, cases.length, asked.read, asked.arrange), (failure) => RunFailed.make({ failure })))
    const { about } = asked
    return about === undefined ? answers : Array.zipWith(cases, answers, about)
  })

  /** Counts a failed run, and says so when it was the last one allowed. */
  const charge = Effect.fn("charge")(function* (failure: Failure) {
    const spent = yield* Ref.updateAndGet(budget, (before) => spend(before, failure))
    if (!isOver(spent, runner.limits)) return
    yield* findings.note(Finding.Stopped({ runner: runner.name, failedRuns: spent.failedRuns, hangingSeconds: Duration.toSeconds(spent.hanging), last: failure }))
  })

  const search = (asked: Question<Case>, cases: Batch<Case>, path: string): Effect.Effect<Asked, CannotStart | PlatformError.PlatformError, Spawner | FileSystem.FileSystem | Path.Path> =>
    Effect.flatMap(Ref.get(budget), (spent) =>
      isOver(spent, runner.limits)
        ? Effect.succeed({ answers: Array.map(cases, () => Answer.NotAsked()), explained: false })
        : once(asked, cases, path).pipe(
          Effect.map((answers): Asked => ({ answers, explained: false })),
          Effect.catchTag("RunFailed", ({ failure }) => explain(asked, cases, failure)),
        ))

  const searchPart = (asked: Question<Case>, cases: Batch<Case>) => Effect.scoped(Effect.andThen(writeCases(input, cases, own), Effect.suspend(() => search(asked, cases, own))))

  /** Looks for the smallest part of `cases` that fails, and notes it: a part, or else `cases` themselves. */
  const explain = Effect.fn("explain")(function* (asked: Question<Case>, cases: Batch<Case>, failure: Failure) {
    yield* charge(failure)
    const [left, right] = Array.splitAt(cases, cases.length >> 1)
    const parts: Asked = Array.isArrayNonEmpty(left) && Array.isArrayNonEmpty(right)
      ? yield* Effect.zipWith(searchPart(asked, left), searchPart(asked, right), (a, b) => ({ answers: Array.appendAll(a.answers, b.answers), explained: a.explained || b.explained }))
      : { answers: [Answer.NoAnswer({ failure })], explained: false }
    if (!parts.explained) yield* findings.note(Finding.RunFailed({ runner: runner.name, failure, cases: cases.length, first: show(Array.headNonEmpty(cases)) }))
    return { answers: parts.answers, explained: true }
  })

  return (cases: Batch<Case>, path: string) =>
    Option.match(question(Array.headNonEmpty(cases)), {
      onNone: () => Effect.succeed(Array.map(cases, () => Answer.SitsOut())),
      onSome: (asked) => Effect.map(search(asked, cases, path), ({ answers }) => answers),
    })
})
