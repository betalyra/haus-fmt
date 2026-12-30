/** Reporting a wrong case: at once as it is, then as small as it gets. */
import { Array, Clock, Duration, Effect, Equal, HashMap, Option, Ref, Stream } from "effect"
import { Finding } from "../core/finding.ts"
import { type Answers, type Mistake, mistakesIn, verdict } from "../core/judge.ts"
import { Findings } from "./findings.ts"
import type { Batch } from "./input.ts"

type Mistakes = ReadonlyArray<Mistake>

/** Of the cases that fail in the same way, this many are reported one by one; the others are counted. */
const EXAMPLES = 2

/** Smaller cases that are asked about at once. */
const TRIES = 1000

interface Shrinking<Case, E, R> {
  /** Every runner's answer to every case: a row for each case. */
  readonly answer: (cases: Batch<Case>) => Effect.Effect<Array.NonEmptyReadonlyArray<Answers>, E, R>
  readonly show: (c: Case) => string
  /** What to ask to see the case again by itself. */
  readonly again: (c: Case) => Batch<Case>
  /** Smaller cases to try, the smallest first. */
  readonly smaller: (c: Case) => ReadonlyArray<Case>
  /** For all shrinking of the run together. */
  readonly time: Duration.Duration
}

const failsLike = (how: Mistakes) => (row: Answers): boolean => Equal.equals(mistakesIn(verdict(row)), how)

export const reporting = Effect.fn("reporting")(function* <Case, E, R>({ answer, show, again, smaller, time }: Shrinking<Case, E, R>) {
  const findings = yield* Findings
  const seen = yield* Ref.make(HashMap.empty<Mistakes, number>())
  const spent = yield* Ref.make(Duration.zero)

  /** How often these mistakes were seen, this time included. */
  const see = (how: Mistakes): Effect.Effect<number> =>
    Ref.modify(seen, (counts) => {
      const times = Option.getOrElse(HashMap.get(counts, how), () => 0) + 1
      return [times, HashMap.set(counts, how, times)]
    })

  /** The first of the smaller cases that fails in the same way. */
  const nextSmaller = (c: Case, how: Mistakes): Effect.Effect<Option.Option<Case>, E, R> =>
    Stream.fromIterable(smaller(c)).pipe(
      Stream.grouped(TRIES),
      Stream.mapEffect((tries) => Effect.map(answer(tries), (rows) => Array.findFirst(Array.zip(tries, rows), ([, row]) => failsLike(how)(row)))),
      Stream.filter(Option.isSome),
      Stream.runHead,
      Effect.map(Option.flatMap(Option.map(([found]) => found))),
    )

  /** Makes the case smaller until nothing smaller fails in the same way, or it is `until`. */
  const shrink = (c: Case, how: Mistakes, until: number): Effect.Effect<Case, E, R> =>
    Effect.gen(function* () {
      const now = yield* Clock.currentTimeMillis
      if (now >= until) return c
      const next = yield* nextSmaller(c, how)
      return yield* Option.match(next, { onNone: () => Effect.succeed(c), onSome: (found) => shrink(found, how, until) })
    })

  return Effect.fn("report")(function* (c: Case, row: Answers) {
    const how = mistakesIn(verdict(row))
    const times = yield* see(how)
    if (times > EXAMPLES) return
    yield* findings.note(Finding.Wrong({ case: show(c), mistakes: how, answers: row }))
    const rows = yield* answer(again(c))
    const alone = mistakesIn(verdict(Array.headNonEmpty(rows)))
    if (!Array.some(rows, failsLike(how))) return yield* findings.note(Finding.NotAlone({ case: show(c), mistakes: how, alone }))
    const now = yield* Clock.currentTimeMillis
    const before = yield* Ref.get(spent)
    const [took, small] = yield* Effect.timed(shrink(c, how, now + Duration.toMillis(Duration.subtract(time, before))))
    yield* Ref.update(spent, Duration.sum(took))
    if (small !== c) yield* findings.note(Finding.Smaller({ case: show(small), mistakes: how }))
  })
})
