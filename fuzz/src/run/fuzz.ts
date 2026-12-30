/** The four steps, for any mode: cases → answers → verdicts → report. */
import { Array, Console, type Duration, Effect, Option, Path, Record, Semaphore, Stream } from "effect"
import { Answer, said, type Said } from "../core/answer.ts"
import { type Answers, compared, Comparison, JUDGE, verdict, Verdict } from "../core/judge.ts"
import { type Known, knownAs, repaired } from "../core/known.ts"
import { add, complaints, complaintText, type Counts, type Judged, NOTHING, type Report, reportText, tally, type Tally } from "../core/report.ts"
import { NotGreen } from "./errors.ts"
import { reporting } from "./example.ts"
import { Findings } from "./findings.ts"
import { type Batch, type Input, writeCases } from "./input.ts"
import { asking, type Runner } from "./runner.ts"
import { watch } from "./unchanged.ts"

/** One kind of input. All of it is plain functions and data. */
export interface Mode<Case> {
  readonly name: string
  /** A complete list that comes first in every run, whatever the seed. */
  readonly listed: ReadonlyArray<Case>
  /** What is left out of the list, when this run has only a part of it. */
  readonly leftOut?: string
  /** The same seed gives the same cases, at least as many as are asked for. `batch`: how many are asked at once. */
  readonly random: (seed: number, batch: number) => Iterable<Case>
  /** The case as a person reads it. */
  readonly show: (c: Case) => string
  /** What the report counts the case under. */
  readonly kind: (c: Case) => string
  /** The case by itself, in every way in which its place in a batch matters. */
  readonly again: (c: Case) => Batch<Case>
  /** Smaller cases to try in its place, the smallest first. Each must be smaller, so that shrinking ends. */
  readonly smaller: (c: Case) => ReadonlyArray<Case>
  /** What the spec says about what Lean said, whoever else says it: the names of the rules it breaks. */
  readonly laws: (c: Case, judge: Said) => ReadonlyArray<string>
  /** More questions that follow from Lean's answers to a batch. */
  readonly follow: (asked: Batch<readonly [Case, Answer]>) => ReadonlyArray<Batch<Case>>
  /** More questions that follow from what the runners answered: whether something odd in an answer is what it seems. */
  readonly askAgain?: (asked: Batch<readonly [Case, Answers]>) => ReadonlyArray<Batch<Case>>
  /** Cases with another one of these are never in one batch: the runners are asked in another way, or not all of them. Default: all are asked together. */
  readonly apart?: (c: Case) => string
  /** For answers that aren't simply compared part by part (../core/judge.ts, `compared`). */
  readonly compare?: (c: Case, judge: Said, runner: string, got: Said) => Comparison
  /** Whether the case may have several mistakes, so that codes and places aren't compared. */
  readonly open?: (c: Case) => boolean
  /** Differences that don't count. A run with the complete list says when one is gone. */
  readonly known?: ReadonlyArray<Known<Case>>
  /** For a mode whose run must reach rows of the coverage table (../coverage). */
  readonly coverage?: Coverage<Case>
}

export interface Coverage<Case> {
  readonly rows: (c: Case, answers: Answers) => ReadonlyArray<string>
  /** What is wrong with a whole run's hits, with these runners in it. */
  readonly gaps: (hits: Counts, runners: ReadonlyArray<string>) => ReadonlyArray<string>
}

/** Random cases that can't be made by a plain function: a runner has to help. */
export interface Made<Case, E, R> {
  readonly count: number
  readonly cases: Stream.Stream<Case, E, R>
}

/** For a mode of single questions, on which only Lean has a say. */
export const NO_MORE = { laws: () => [], follow: () => [] }

export interface Settings {
  readonly seed: number
  /** How many random cases, after those listed. */
  readonly count: number
  readonly batch: number
  /** How many runners run at once. */
  readonly jobs: number
  /** The time for making wrong cases smaller. */
  readonly shrinking: Duration.Duration
}

/** Lean, asked in one way or more, and how its answers make one. */
export interface Judge<Case> {
  readonly runners: Batch<Runner<Case>>
  readonly truth: (answers: Batch<Answer>, c: Case) => Answer
}

/** Lean, and at least one runner to compare with it. */
export interface Runners<Case> {
  readonly judge: Judge<Case>
  readonly others: Batch<Runner<Case>>
}

/** An answer that got lost counts as not asked, and so the case as not compared. */
const at = (answers: ReadonlyArray<Answer>, i: number): Answer => Option.getOrElse(Array.get(answers, i), () => Answer.NotAsked())

/** How a runner's answer compares with the judge's in this mode. A difference that is known is told as such. */
const comparing = <Case>({ compare, open, known = [] }: Mode<Case>) => {
  const knownRow = knownAs(known)
  return (c: Case, runner: string, right: Said, got: Said): Comparison => {
    const comparison = compare?.(c, right, runner, got) ?? compared(right, got, open?.(c))
    return Comparison.$is("Wrong")(comparison) ? Option.match(knownRow(c, runner, right, got), { onNone: () => comparison, onSome: (row) => Comparison.Known({ row }) }) : comparison
  }
}

/** Every runner's answer to every case: a row for each case. */
const answering = Effect.fn("answering")(function* <Case>(mode: Mode<Case>, { judge, others }: Runners<Case>, jobs: number) {
  const { join } = yield* Path.Path
  const { folder } = yield* Findings
  const slots = yield* Semaphore.make(jobs)
  const shared = Array.map(
    Array.dedupeWith(Array.map(Array.appendAll(judge.runners, others), (r) => r.asks.input), (a, b) => a === b),
    (input, i) => ({ input, path: join(folder, `cases-${i}`) }),
  )
  const pathOf = (input: Input<Case>): string => Option.match(Array.findFirst(shared, (s) => s.input === input), { onNone: () => join(folder, "cases"), onSome: (s) => s.path })
  const open = (runners: Batch<Runner<Case>>) =>
    Effect.forEach(runners, (r) => Effect.map(asking(r, mode.show), (ask) => ({ name: r.name, ask, path: pathOf(r.asks.input) })), { concurrency: 1 })
  const against = comparing(mode)
  const judges = yield* open(judge.runners)
  const tested = yield* open(others)

  return Effect.fn("answer")(function* (cases: Batch<Case>) {
    yield* Effect.forEach(shared, ({ input, path }) => writeCases(input, cases, path), { concurrency: 1, discard: true })
    const askAll = (runners: typeof tested) =>
      Effect.forEach(runners, ({ name, ask, path }) => Effect.map(Semaphore.withPermit(slots, ask(cases, path)), (answers) => ({ name, answers })), { concurrency: "unbounded" })
    const got = yield* Effect.all({ judges: askAll(judges), tested: askAll(tested) }, { concurrency: "unbounded" })
    const truths = Array.map(cases, (c, i) => judge.truth(Array.map(got.judges, ({ answers }) => at(answers, i)), c))
    return Array.map(Array.zip(cases, truths), ([c, truth], i): Answers => ({
      judge: truth,
      broken: Option.match(said(truth), { onNone: () => [], onSome: (what) => mode.laws(c, what) }),
      others: Array.map(got.tested, ({ name, answers }) => {
        const answer = at(answers, i)
        return { runner: name, answer, ...Option.match(Option.all([said(truth), said(answer)]), { onNone: () => ({}), onSome: ([right, what]) => ({ against: against(c, name, right, what) }) }) }
      }),
    }))
  }, Effect.scoped)
})

/** The parts of a batch that are asked apart, each in its order. */
const parted = <Case>({ apart }: Mode<Case>, cases: Batch<Case>): ReadonlyArray<Batch<Case>> => (apart === undefined ? [cases] : Record.values(Array.groupBy(cases, apart)))

/** `made`: the random cases in the place of the mode's. */
export const fuzz = Effect.fn("fuzz")(function* <Case, E = never, R = never>(mode: Mode<Case>, runners: Runners<Case>, settings: Settings, made?: Made<Case, E, R>) {
  const findings = yield* Findings
  const files = yield* watch(Array.appendAll(runners.judge.runners, runners.others))
  const answer = yield* answering(mode, runners, settings.jobs)
  const report = yield* reporting({ answer, show: mode.show, again: mode.again, smaller: mode.smaller, time: settings.shrinking })
  const names = Array.map(runners.others, (r) => r.name)

  /** One batch, and all that follows from it. */
  const batch: (cases: Batch<Case>) => Effect.Effect<Tally, Effect.Error<ReturnType<typeof report>>, Effect.Services<ReturnType<typeof report>>> = Effect.fn("batch")(function* (cases: Batch<Case>) {
    const rows = yield* answer(cases)
    const judged = Array.zipWith(cases, rows, (c, answers): Judged & { readonly case: Case } => ({
      case: c,
      kind: mode.kind(c),
      answers,
      wrong: Verdict.$is("Wrong")(verdict(answers)),
      rows: mode.coverage?.rows(c, answers) ?? [],
    }))
    yield* Effect.forEach(Array.filter(judged, (j) => j.wrong), (j) => report(j.case, j.answers), { discard: true, concurrency: 1 })
    const next = mode.follow(Array.zip(cases, Array.map(rows, (row) => row.judge)))
    const again = mode.askAgain?.(Array.zip(cases, rows)) ?? []
    const more = yield* Effect.forEach(Array.flatMap([...next, ...again], (some) => parted(mode, some)), batch, { concurrency: 1 })
    return Array.reduce(more, tally(judged), add)
  })

  const count = made?.count ?? settings.count
  yield* Console.log(`seed ${settings.seed}: ${count} ${mode.name} cases${mode.listed.length > 0 ? `, after ${mode.leftOut === undefined ? "a complete list" : "a PART of the complete list"} of ${mode.listed.length},` : ""} through ${Array.join([JUDGE, ...names], ", ")}`)
  // Drawn a batch at a time: by itself a stream draws 4096 at once, and a case may have 16 MB.
  const random = (made?.cases ?? Stream.fromIterable(mode.random(settings.seed, settings.batch), { chunkSize: settings.batch })).pipe(Stream.take(count), Stream.grouped(settings.batch))
  const total = yield* Stream.fromIterable(mode.listed).pipe(
    Stream.grouped(settings.batch),
    Stream.concat(random),
    Stream.runFoldEffect(() => ({ made: 0, sum: NOTHING }), (before, cases) =>
      Effect.map(Effect.forEach(parted(mode, cases), batch, { concurrency: 1 }), (now) => ({ made: before.made + cases.length, sum: Array.reduce(now, before.sum, add) }))),
  )
  yield* files.lookAgain
  const found = yield* findings.count
  const { sum } = total
  const gaps = [
    ...(mode.coverage?.gaps(sum.rows, names) ?? []),
    ...(Array.isReadonlyArrayNonEmpty(mode.listed) ? repaired(mode.known ?? [], names, sum.known) : []),
  ]
  const result: Report = { planned: mode.listed.length + count, made: total.made, runners: names, tally: sum, findings: found, gaps }
  yield* Console.log(reportText(result))
  if (mode.leftOut !== undefined) yield* Console.log(`left out of the complete list in this run: ${mode.leftOut}`)
  const why = Array.map(complaints(result), complaintText)
  if (Array.isArrayNonEmpty(why)) return yield* NotGreen.make({ complaints: why })
})
