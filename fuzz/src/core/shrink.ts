/** Smaller cases to try, for a case that is a list of characters or bytes. */
import { Array, Option, pipe } from "effect"

/** n, n/2, n/4, … 1 */
const halvings = (n: number): ReadonlyArray<number> => Array.unfold(n, (size) => (size === 0 ? Option.none() : Option.some([size, size >> 1] as const)))

/** Every list that is `items` without one slice, the largest slices first. Each is shorter, so shrinking ends. */
export const cuts = <A>(items: ReadonlyArray<A>): ReadonlyArray<ReadonlyArray<A>> =>
  Array.flatMap(halvings(items.length), (size) =>
    Array.makeBy(Math.ceil(items.length / size), (k) => [...Array.take(items, k * size), ...Array.drop(items, (k + 1) * size)]))

export const cutText = (text: string): ReadonlyArray<string> => pipe(cuts(Array.fromIterable(text)), Array.map(Array.join("")), Array.dedupe)
