/** Smaller texts to try, for a case that is one text. */
import { Array, Option, pipe } from "effect"

/** n, n/2, n/4, … 1 */
const halvings = (n: number): ReadonlyArray<number> => Array.unfold(n, (size) => (size === 0 ? Option.none() : Option.some([size, size >> 1] as const)))

/** Every text that is `text` without one slice, the largest slices first. Each is shorter, so shrinking ends. */
export const cuts = (text: string): ReadonlyArray<string> => {
  const chars = Array.fromIterable(text)
  const without = (size: number) => (k: number) => Array.join([...Array.take(chars, k * size), ...Array.drop(chars, (k + 1) * size)], "")
  return pipe(halvings(chars.length), Array.flatMap((size) => Array.makeBy(Math.ceil(chars.length / size), without(size))), Array.dedupe)
}
