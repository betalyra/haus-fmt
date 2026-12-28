/** Long work in slices, so that the server answers other requests in between. */
import { setImmediate } from "node:timers/promises"

/** A slice, in ms: below what a person notices while typing. */
const SLICE = 15

/** Runs `work` to its end, with a pause after each slice; undefined once `stop` says that nobody waits for it any more. */
export async function inPauses<A>(work: Generator<void, A, void>, stop: () => boolean = () => false): Promise<A | undefined> {
  for (let from = performance.now(); ;) {
    const step = work.next()
    if (step.done === true) return step.value
    if (performance.now() - from < SLICE) continue
    await setImmediate()
    if (stop()) return undefined
    from = performance.now()
  }
}
