/** The report of a cost mode, and what keeps it from being green. */
import { Array, Option, pipe, Record } from "effect"
import { isStale } from "../../../src/matrix-tools.ts"
import type { Known } from "../../../src/known.ts"
import { table } from "../../../src/measure.ts"
import { isBad, type Judgement, judgementText } from "./judgement.ts"

/** One cell on one runner. */
export interface Row {
  readonly runner: string
  readonly cell: string
  readonly judgement: Judgement
  /** What the table shows of it. */
  readonly columns: ReadonlyArray<string>
  /** The time limit ended it before its largest input. */
  readonly stopped: boolean
  readonly known: Option.Option<Known>
}

/** A cell that a runner has no mode for. */
export interface SatOut {
  readonly runner: string
  readonly cell: string
  readonly why: string
}

export interface Report {
  readonly head: ReadonlyArray<string>
  readonly runners: ReadonlyArray<string>
  /** How many cells were to be measured. */
  readonly planned: number
  readonly rows: ReadonlyArray<Row>
  readonly satOut: ReadonlyArray<SatOut>
  /** Everything that was found, with what isn't about a cell. */
  readonly findings: number
  readonly quick: boolean
  readonly strict: boolean
}

/** A cell that is bad, and isn't in the list of known ones. */
export const isNew = (row: Row): boolean => isBad(row.judgement) && Option.isNone(row.known)

const isRepaired = (quick: boolean) => ({ judgement, stopped, known }: Row): boolean =>
  (judgement._tag === "Fine" || judgement._tag === "TooLittle") && Option.exists(known, (entry) => isStale(entry, { verdict: { kind: "pass" }, ...(stopped ? { stopped } : {}) }, quick))

const nameOf = ({ runner, cell }: Row): string => `${runner} ${cell}`

/** None: the run is green. */
export const complaints = ({ runners, planned, rows, findings, quick, strict }: Report): ReadonlyArray<string> => {
  const fresh = Array.countBy(rows, isNew)
  const repaired = Array.filter(rows, isRepaired(quick))
  return [
    ...(planned < 1 ? ["no cells"] : []),
    ...(rows.length < planned ? [`${rows.length} of ${planned} cells measured`] : []),
    ...Array.flatMap(runners, (runner) => {
      const own = Array.filter(rows, (r) => r.runner === runner)
      if (Array.isReadonlyArrayEmpty(own)) return [`${runner}: no cell was measured`]
      return Array.every(own, (r) => r.judgement._tag === "TooLittle") ? [`${runner}: no cell had enough work to judge`] : []
    }),
    ...(fresh > 0 ? [`${fresh} bad cells`] : []),
    ...(findings > fresh ? [`${findings - fresh} other findings`] : []),
    ...(strict ? Array.map(repaired, (r) => `no longer bad, so take it out of the known ones (fuzz/src/known.ts): ${nameOf(r)}`) : []),
  ]
}

const list = (head: string, lines: ReadonlyArray<string>): ReadonlyArray<string> => (Array.isReadonlyArrayEmpty(lines) ? [] : [head, ...Array.map(lines, (l) => `  ${l}`)])

export const line = (row: Row): ReadonlyArray<string> => [row.runner, ...row.columns, judgementText(row.judgement)]

export const reportText = (report: Report): string => {
  const { head, rows, satOut, planned, quick } = report
  const count = (is: (r: Row) => boolean) => Array.countBy(rows, is)
  const sitting = pipe(
    Record.toEntries(Array.groupBy(satOut, (s) => `${s.runner}: ${s.why}`)),
    Array.map(([why, cells]) => `${why}: ${Array.join(Array.map(cells, (c) => c.cell), ", ")}`),
  )
  return Array.join([
    table(["runner", ...head, "judgement"], Array.map(rows, line)),
    ...list("sat out, the runner has no mode for it:", sitting),
    ...list("known, not counted:", Array.flatMap(rows, (r) => (isBad(r.judgement) ? Option.toArray(Option.map(r.known, (k) => `${nameOf(r)} (${k.finding})`)) : []))),
    ...list("known, but no longer bad:", Array.map(Array.filter(rows, isRepaired(quick)), nameOf)),
    `${rows.length} of ${planned} cells: ${count((r) => r.judgement._tag === "Fine")} fine, ${count((r) => r.judgement._tag === "TooLittle")} with too little work to judge, ${count((r) => r.judgement._tag === "Unconfirmed")} unconfirmed, ${count((r) => isBad(r.judgement))} bad (${count(isNew)} new); ${count((r) => r.stopped)} ended by the time limit before their largest input`,
    Array.match(complaints(report), { onEmpty: () => "nothing costs too much", onNonEmpty: (all) => `NOT GREEN: ${Array.join(all, "; ")}` }),
  ], "\n")
}
