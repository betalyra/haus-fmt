/**
 * Complete lists: everything the grammar allows, by its number of tokens. A list is never held: it knows how many
 * entries it has of each size, and makes the i-th when asked. So the same list can be taken in parts, on several nights.
 */
import { Array, Iterable, Option, Record, Result } from "effect"
import { type Derivation, Part, rowsOf } from "./derivation.ts"
import { read } from "./read.ts"
import { remember } from "./remember.ts"
import { Expr, type Grammar, isBlank } from "./w3c.ts"
import { BLANKS, NEEDED_BLANKS, type Words } from "./words.ts"

export interface Complete<A> {
  /** How many entries of exactly so many tokens there are. */
  readonly size: (tokens: number) => number
  /** The entry with this number, from 0 on. */
  readonly at: (tokens: number, index: number) => A
}

export const map = <A, B>(list: Complete<A>, f: (a: A) => B): Complete<B> => ({ size: list.size, at: (tokens, index) => f(list.at(tokens, index)) })

/** Only the entries that hold, found when a size is first asked for, and then kept in memory: for short lists. */
export const keep = <A>(list: Complete<A>, holds: (a: A) => boolean): Complete<A> => {
  const kept = remember((of: Complete<A>, tokens: number) => Array.filter(Array.fromIterable(ofSize(of, tokens)), holds))
  return { size: (tokens) => kept(list, tokens).length, at: (tokens, index) => Array.getUnsafe(kept(list, tokens), index) }
}

/** All entries of exactly so many tokens. */
export const ofSize = <A>(list: Complete<A>, tokens: number): Iterable<A> =>
  list.size(tokens) === 0 ? [] : Iterable.map(Iterable.range(0, list.size(tokens) - 1), (i) => list.at(tokens, i))

/** All entries of up to so many tokens, the small ones first. */
export const upTo = <A>(list: Complete<A>, tokens: number): Iterable<A> => Iterable.flatMap(Iterable.range(0, tokens), (n) => ofSize(list, n))

/** Every `of`-th entry, from number `first` on: a long list in as many parts, each a mix of all of it. */
export const share = (of: number, first: number) => <A>(entries: Iterable<A>): Iterable<A> =>
  Iterable.map(Iterable.filter(Iterable.map(entries, (entry, i) => ({ entry, i })), ({ i }) => i % of === first % of), ({ entry }) => entry)

export const sizeUpTo = <A>(list: Complete<A>, tokens: number): number => Array.reduce(Array.range(0, tokens), 0, (sum, n) => sum + list.size(n))

/** Some entries of a list, one after the other: `size` of them, made by `at`. */
interface Slot {
  readonly size: number
  readonly at: (index: number) => Derivation
}
const one = (part: Derivation): Slot => ({ size: 1, at: () => part })
const total = (slots: ReadonlyArray<Slot>): number => Array.reduce(slots, 0, (sum, s) => sum + s.size)

/** The entry with this number: in the first slot, or further on. */
const pick = (slots: ReadonlyArray<Slot>, index: number, from = 0): Derivation => {
  const slot = slots[from]
  if (slot === undefined) return []
  return index < slot.size ? slot.at(index) : pick(slots, index - slot.size, from + 1)
}

/** Every derivation of a definition, with `words` in the place of the definitions that are one token. */
export const derivations = (grammar: Grammar, words: Words) => (start: string): Complete<Derivation> => {
  const tokens = Record.map(words, (texts, of) =>
    Array.map(texts, (text) => one([Part.Token({ of, text, rows: Result.match(read(grammar, of)(text), { onFailure: () => [], onSuccess: rowsOf }) })])))
  const gap = (sameLine: boolean, needed = false): Slot => one([Part.Gap({ sameLine, needed, text: "", rows: [] })])
  const only = (condition: boolean, slot: Slot): ReadonlyArray<Slot> => (condition ? [slot] : [])

  /** A first part of k tokens with a rest of n - k: every one with every one. A rest is asked for only after a first part, or `( type )` would ask for itself without end. */
  const both = (first: Expr, rest: Expr, n: number, least: number, join: (a: Derivation, b: Derivation) => Derivation): ReadonlyArray<Slot> =>
    Array.flatMap(Array.fromIterable(Iterable.takeWhile(Iterable.range(least), (k) => k <= n)), (k) => {
      const a = size(first, k)
      const b = a === 0 ? 0 : size(rest, n - k)
      return only(a * b > 0, { size: a * b, at: (i) => join(at(first, k, Math.floor(i / b)), at(rest, n - k, i % b)) })
    })

  const slots = remember((expr: Expr, n: number): ReadonlyArray<Slot> =>
    Expr.$match(expr, {
      Nothing: () => only(n === 0, one([])),
      Text: ({ text }) => only(n === 1, one([Part.Token({ of: "", text, rows: [] })])),
      // A character by itself is never a token: ./words.ts has a word for whatever is made of them.
      Chars: () => [],
      Ref: ({ name }) => {
        if (Array.contains(BLANKS, name)) return only(n === 0, gap(false, name === NEEDED_BLANKS))
        const word = Record.get(tokens, name)
        if (Option.isSome(word)) return n === 1 ? word.value : []
        const body = grammar[name] ?? Expr.Nothing()
        const count = size(body, n)
        return only(count > 0, { size: count, at: (i) => [Part.Inside({ of: name, parts: at(body, n, i) })] })
      },
      Then: ({ first, rest }) => both(first, rest, n, 0, (a, b) => [...a, ...b]),
      Choice: ({ options }) =>
        Array.flatMap(options, ({ row, expr: way }) => {
          const count = size(way, n)
          return only(count > 0, { size: count, at: (i) => [Part.Took({ row }), ...at(way, n, i)] })
        }),
      Many: (e) => {
        if (isBlank(e.of)) return only(n === 0, gap(true))
        return [
          ...only(n === 0, one([Part.Took({ row: e.none })])),
          // One, and then none or some more: the row of what comes after the first says nothing new.
          ...both(e.of, expr, n, 1, (one, more) => [Part.Took({ row: e.some }), ...one, ...Array.drop(more, 1)]),
        ]
      },
    }))
  const sums = remember((expr: Expr, n: number): number => total(slots(expr, n)))
  const size = (expr: Expr, n: number): number => sums(expr, n)
  const at = (expr: Expr, n: number, index: number): Derivation => pick(slots(expr, n), index)

  const root = Expr.Ref({ name: start })
  return { size: (n) => size(root, n), at: (n, i) => at(root, n, i) }
}
