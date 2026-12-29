/**
 * Runs what the judges ask for, one program at a time, with the old fuzzer's `runWatched` (../../../src/measure.ts): CPU
 * time and peak memory as the system counts them, limits on both. An interrupted run is killed, and so is one that
 * nobody could stop any more, as the reader of its memory has died.
 */
import { Effect } from "effect"
import { watchMemory } from "../../../src/measure.ts"
import type { CannotStart } from "../run/errors.ts"
import { memoryReading } from "../run/memory.ts"
import { Processes } from "../run/processes.ts"

/** Does `measure`, which has to end when its signal is aborted. */
export type Guard = <A>(measure: (signal: AbortSignal) => Promise<A>) => Effect.Effect<A, CannotStart>

/** Lasts as long as the scope. */
export const guarding = Effect.fn("guarding")(function* () {
  const { self } = yield* Processes
  const { reader, of } = yield* memoryReading()
  yield* Effect.promise(() => watchMemory(reader))
  // It is asked about this program, which is there: so it fails only when the reader does.
  const alive = Effect.andThen(Effect.sleep("1 second"), of(self)).pipe(Effect.forever)
  return ((measure) => Effect.raceFirst(Effect.promise(measure), alive)) satisfies Guard as Guard
})

/** Gives a judge what it asks for until it has judged. */
export const answering = <Ask, Answer, Judged, E, R>(judge: Generator<Ask, Judged, Answer>, answer: (ask: Ask) => Effect.Effect<Answer, E, R>): Effect.Effect<Judged, E, R> => {
  const after = (step: IteratorResult<Ask, Judged>): Effect.Effect<Judged, E, R> =>
    step.done === true ? Effect.succeed(step.value) : Effect.flatMap(answer(step.value), (a) => after(judge.next(a)))
  return Effect.suspend(() => after(judge.next()))
}
