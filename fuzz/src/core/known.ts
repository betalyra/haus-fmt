/** Differences from the judge that are known and wait for their repair (../known.ts, ../values/known.ts): counted by name, so that they can't hide a new one. */
import { Array, Option, Record } from "effect"
import { Said } from "./answer.ts"
import type { Counts } from "./report.ts"

/** The runners differ from the judge on cases like the example. */
export interface Known<in Case> {
  /** The smallest input. It is in the mode's list, so every run with the list sees whether it still differs. */
  readonly example: string
  readonly why: string
  readonly runners: ReadonlyArray<string>
  /** Only where the judge's error has the one code and the runner's the other. */
  readonly codes?: { readonly judge: string; readonly says: string }
  readonly like: (c: Case) => boolean
}

const hasCode = (what: Said, code: string): boolean => Said.$match(what, { Accepted: () => false, Rejected: ({ error }) => Option.exists(error, (e) => e.code === code) })

const rowOf = (example: string, runner: string): string => `${example}: ${runner}`

const isOf = <Case>(c: Case, runner: string, judge: Said, got: Said) => ({ runners, codes, like }: Known<Case>): boolean =>
  Array.contains(runners, runner) && (codes === undefined || (hasCode(judge, codes.judge) && hasCode(got, codes.says))) && like(c)

/** The row of the entry that a difference belongs to, if it is known. */
export const knownAs = <Case>(known: ReadonlyArray<Known<Case>>) => (c: Case, runner: string, judge: Said, got: Said): Option.Option<string> =>
  Option.map(Array.findFirst(known, isOf<Case>(c, runner, judge, got)), ({ example }) => rowOf(example, runner))

/** What a run that has all the examples says of the entries that it didn't see, out of those of its runners. */
export const repaired = <Case>(known: ReadonlyArray<Known<Case>>, runners: ReadonlyArray<string>, seen: Counts): ReadonlyArray<string> => {
  const rows = Array.flatMap(known, (k) => Array.map(Array.intersection(k.runners, runners), (runner) => rowOf(k.example, runner)))
  return Array.map(Array.filter(rows, (row) => !Record.has(seen, row)), (row) => `no longer a difference, so take it out of the known ones: ${row}`)
}
