/** Lists that are too long for one run. Each run takes a part of them, which the seed decides, so that many runs come to all. */
import { Array, Iterable } from "effect"
import { type Complete, sizeUpTo } from "./list.ts"

export interface Long<A> {
  readonly size: number
  readonly at: (index: number) => A
}

/** The entries of `from` up to `to` tokens. */
export const between = <A>(list: Complete<A>, from: number, to: number): Long<A> => {
  const before = sizeUpTo(list, from - 1)
  const at = (tokens: number, index: number): A => (index < list.size(tokens) || tokens === to ? list.at(tokens, index) : at(tokens + 1, index - list.size(tokens)))
  return { size: sizeUpTo(list, to) - before, at: (index) => at(from, index) }
}

export const longMap = <A, B>(list: Long<A>, f: (a: A) => B): Long<B> => ({ size: list.size, at: (index) => f(list.at(index)) })

/** A prime that divides no list's size, so that steps of it come to every entry before one comes again; and neighbours, which are alike, are far apart. */
const STEP = 1_000_003

/** An entry of each list in turn, without end. Runs with neighbouring seeds start far from each other. */
export const inTurn = <A>(lists: ReadonlyArray<Long<A>>) => (seed: number): Iterable<A> =>
  Iterable.flatMap(Iterable.makeBy((k) => k), (k) => Array.map(lists, ({ size, at }) => at(((seed * 7919 + k) * STEP) % size)))

/** The first entries that reach what none before them did: each row of theirs once, whatever the length of the list. */
export const firstOfEach = <A>(entries: Iterable<A>, rowsOf: (a: A) => ReadonlyArray<string>): ReadonlyArray<A> => {
  const seen = new Set<string>()
  return Array.fromIterable(Iterable.filter(entries, (entry) => {
    const fresh = Array.filter(rowsOf(entry), (row) => !seen.has(row))
    Array.forEach(fresh, (row) => seen.add(row))
    return fresh.length > 0
  }))
}
