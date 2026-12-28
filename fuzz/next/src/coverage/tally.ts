/** Counting the rows that a run hits, and what is wrong with the count at its end. */
import { Array, Data, identity, Number, Option, Record } from "effect"

/** How many cases hit each row. A row that isn't there was hit by none. */
export type Hits = Record.ReadonlyRecord<string, number>
export const NO_HITS: Hits = {}

export const tally = (cases: ReadonlyArray<ReadonlyArray<string>>): Hits => Record.map(Array.groupBy(Array.flatten(cases), identity), Array.length)
export const add = (a: Hits, b: Hits): Hits => Record.union(a, b, Number.sum)

/** A row that nothing hits, and why that is right, or bearable for now. */
export interface Exception {
  readonly row: string
  readonly why: string
}

export type Gap = Data.TaggedEnum<{
  /** No case hit the row. */
  NeverHit: { readonly row: string }
  /** The row is an exception, and was hit: take it off the list. */
  HitAfterAll: { readonly row: string; readonly cases: number }
  /** An exception for a row that the table doesn't have (any more). */
  NoSuchRow: { readonly row: string }
  /** A case hit a row that the table doesn't have: one of the two has a wrong name for it. */
  NotInTable: { readonly row: string }
}>
export const Gap = Data.taggedEnum<Gap>()

export const gapText: (gap: Gap) => string = Gap.$match({
  NeverHit: (g) => `never reached: ${g.row}`,
  HitAfterAll: (g) => `reached by ${g.cases} cases, so it is no exception: ${g.row}`,
  NoSuchRow: (g) => `an exception for no row of the table: ${g.row}`,
  NotInTable: (g) => `reached, but not in the table: ${g.row}`,
})

/** Everything wrong with a run's hits. `table` is the whole table; `rows` are those that this run must reach. */
export const gaps = (table: ReadonlyArray<string>, rows: ReadonlyArray<string>, exceptions: ReadonlyArray<Exception>) => (hits: Hits): ReadonlyArray<Gap> => {
  const known = Record.fromIterableWith(table, (row) => [row, true])
  const excepted = Record.fromIterableWith(exceptions, (e) => [e.row, true])
  return [
    ...Array.map(Array.filter(rows, (row) => !Record.has(hits, row) && !Record.has(excepted, row)), (row) => Gap.NeverHit({ row })),
    ...Array.getSomes(Array.map(exceptions, ({ row }) => Option.map(Record.get(hits, row), (cases) => Gap.HitAfterAll({ row, cases })))),
    ...Array.map(Array.filter(exceptions, ({ row }) => !Record.has(known, row)), ({ row }) => Gap.NoSuchRow({ row })),
    ...Array.map(Array.filter(Record.keys(hits), (row) => !Record.has(known, row)), (row) => Gap.NotInTable({ row })),
  ]
}
