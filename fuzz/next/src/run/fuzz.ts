/** The four steps, for any mode: cases → answers → verdicts → report. */
import { Array, Console, type Duration, Effect, Option, Semaphore, Stream } from "effect"
import { Answer } from "../core/answer.ts"
import { type Answers, verdict, Verdict } from "../core/judge.ts"
import { add, complaints, complaintText, type Judged, NOTHING, type Report, reportText, tally } from "../core/report.ts"
import { NotGreen } from "./errors.ts"
import { reporting } from "./example.ts"
import { Findings } from "./findings.ts"
import { asking, type Batch, type Protocol, type Runner } from "./runner.ts"
import { watch } from "./unchanged.ts"

/** One kind of input. All of it is plain functions. */
export interface Mode<Case> extends Protocol<Case> {
  readonly name: string
  /** The same seed gives the same cases, at least as many as are asked for. */
  readonly cases: (seed: number) => Iterable<Case>
  /** What the report counts the case under. */
  readonly kind: (c: Case) => string
  /** Smaller cases to try in its place, the smallest first. Each must be smaller, so that shrinking ends. */
  readonly smaller: (c: Case) => ReadonlyArray<Case>
}

export interface Settings {
  readonly seed: number
  readonly count: number
  readonly batch: number
  /** How many runners run at once. */
  readonly jobs: number
  /** The time for making wrong cases smaller. */
  readonly shrinking: Duration.Duration
}

/** Lean, and at least one runner to compare with it. */
export interface Runners {
  readonly judge: Runner
  readonly others: Array.NonEmptyReadonlyArray<Runner>
}

/** An answer that got lost counts as not asked, and so the case as not compared. */
const at = (answers: ReadonlyArray<Answer>, i: number): Answer => Option.getOrElse(Array.get(answers, i), () => Answer.NotAsked())

export const fuzz = Effect.fn("fuzz")(function* <Case>(mode: Mode<Case>, { judge, others }: Runners, settings: Settings) {
  const findings = yield* Findings
  const files = yield* watch([judge, ...others])
  const jobs = yield* Semaphore.make(settings.jobs)
  const askJudge = yield* asking(judge, mode)
  const askOthers = yield* Effect.forEach(others, (other) => Effect.map(asking(other, mode), (ask) => ({ name: other.name, ask })), { concurrency: 1 })

  const answer = Effect.fn("answer")(function* (cases: Batch<Case>) {
    const got = yield* Effect.all({
      judge: Semaphore.withPermit(jobs, askJudge(cases)),
      others: Effect.forEach(askOthers, ({ name, ask }) => Effect.map(Semaphore.withPermit(jobs, ask(cases)), (answers) => ({ name, answers })), { concurrency: "unbounded" }),
    }, { concurrency: "unbounded" })
    return Array.map(cases, (_, i): Answers => ({
      judge: at(got.judge, i),
      others: Array.map(got.others, ({ name, answers }) => ({ runner: name, answer: at(answers, i) })),
    }))
  })

  const report = yield* reporting({ answer, show: mode.show, smaller: mode.smaller, time: settings.shrinking })

  const batch = Effect.fn("batch")(function* (cases: Batch<Case>) {
    const rows = yield* answer(cases)
    const judged = Array.zipWith(cases, rows, (c, answers): Judged & { readonly case: Case } => ({
      case: c,
      kind: mode.kind(c),
      answers,
      wrong: Verdict.$is("Wrong")(verdict(answers)),
    }))
    yield* Effect.forEach(Array.filter(judged, (j) => j.wrong), (j) => report(j.case, j.answers), { discard: true, concurrency: 1 })
    return tally(judged)
  })

  yield* Console.log(`seed ${settings.seed}: ${settings.count} ${mode.name} cases through ${Array.join(Array.map([judge, ...others], (r) => r.name), ", ")}`)
  const sum = yield* Stream.fromIterable(mode.cases(settings.seed)).pipe(
    Stream.take(settings.count),
    Stream.grouped(settings.batch),
    Stream.runFoldEffect(() => NOTHING, (before, cases) => Effect.map(batch(cases), (now) => add(before, now))),
  )
  yield* files.lookAgain
  const found = yield* findings.count
  const result: Report = { planned: settings.count, runners: Array.map(others, (r) => r.name), tally: sum, findings: found }
  yield* Console.log(reportText(result))
  const why = Array.map(complaints(result), complaintText)
  if (Array.isArrayNonEmpty(why)) return yield* NotGreen.make({ complaints: why })
})
