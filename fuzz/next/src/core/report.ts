/** Counting what was compared, and deciding whether the run is green. */
import { Array, Data, identity, Number, Option, Order, pipe, Record, String } from "effect"
import { type Answer, said } from "./answer.ts"
import type { Answers } from "./judge.ts"

export type Counts = Record.ReadonlyRecord<string, number>

export interface Tally {
  readonly cases: number
  /** Cases of each kind (std/time: its types), and how many of them the judge accepted. */
  readonly kinds: Counts
  readonly accepted: Counts
  /** For each runner, the cases where both it and the judge said something. */
  readonly compared: Counts
  /** Cases with a mistake. */
  readonly wrong: number
}

export const NOTHING: Tally = { cases: 0, kinds: {}, accepted: {}, compared: {}, wrong: 0 }

/** One case of a batch, as the tally sees it. */
export interface Judged {
  readonly kind: string
  readonly answers: Answers
  readonly wrong: boolean
}

const count = (names: ReadonlyArray<string>): Counts => Record.map(Array.groupBy(names, identity), Array.length)
const countIn = (counts: Counts, name: string): number => Option.getOrElse(Record.get(counts, name), () => 0)
const total = (counts: Counts): number => Number.sumAll(Record.values(counts))

const isAccepted = (a: Answer): boolean => a._tag === "Accepted"

const comparedIn = ({ judge, others }: Answers): ReadonlyArray<string> =>
  Option.match(said(judge), {
    onNone: () => [],
    onSome: () => Array.getSomes(Array.map(others, (o) => Option.as(said(o.answer), o.runner))),
  })

export const tally = (batch: ReadonlyArray<Judged>): Tally => ({
  cases: batch.length,
  kinds: count(Array.map(batch, (c) => c.kind)),
  accepted: count(Array.map(Array.filter(batch, (c) => isAccepted(c.answers.judge)), (c) => c.kind)),
  compared: count(Array.flatMap(batch, (c) => comparedIn(c.answers))),
  wrong: Array.countBy(batch, (c) => c.wrong),
})

export const add = (a: Tally, b: Tally): Tally => ({
  cases: a.cases + b.cases,
  kinds: Record.union(a.kinds, b.kinds, Number.sum),
  accepted: Record.union(a.accepted, b.accepted, Number.sum),
  compared: Record.union(a.compared, b.compared, Number.sum),
  wrong: a.wrong + b.wrong,
})

export interface Report {
  /** How many cases were asked for. */
  readonly planned: number
  /** The runners under test, without the judge. */
  readonly runners: ReadonlyArray<string>
  readonly tally: Tally
  readonly findings: number
}

/** Why a run isn't green. */
export type Complaint = Data.TaggedEnum<{
  NoCases: {}
  NoRunners: {}
  CasesLost: { readonly cases: number; readonly planned: number }
  NeverCompared: { readonly runner: string }
  PartlyCompared: { readonly runner: string; readonly compared: number; readonly planned: number }
  WrongAnswers: { readonly cases: number }
  Findings: { readonly count: number }
}>
export const Complaint = Data.taggedEnum<Complaint>()

export const complaintText: (c: Complaint) => string = Complaint.$match({
  NoCases: () => "no cases",
  NoRunners: () => "no runner but the judge",
  CasesLost: (c) => `${c.cases} cases instead of ${c.planned}`,
  NeverCompared: (c) => `${c.runner} was never compared`,
  PartlyCompared: (c) => `${c.runner} was compared on ${c.compared} of ${c.planned} cases only`,
  WrongAnswers: (c) => `${c.cases} cases with a wrong answer`,
  Findings: (c) => `${c.count} findings`,
})

const when = (condition: boolean, complaint: Complaint): ReadonlyArray<Complaint> => (condition ? [complaint] : [])

/** None: the run is green. Every runner must have been compared on every case, so a way to lose answers that nobody thought of ends here too. */
export const complaints = ({ planned, runners, tally, findings }: Report): ReadonlyArray<Complaint> =>
  Array.flatten([
    when(planned < 1, Complaint.NoCases()),
    when(Array.isReadonlyArrayEmpty(runners), Complaint.NoRunners()),
    when(tally.cases !== planned, Complaint.CasesLost({ cases: tally.cases, planned })),
    Array.flatMap(runners, (runner) => {
      const compared = countIn(tally.compared, runner)
      return when(compared !== planned, compared === 0 ? Complaint.NeverCompared({ runner }) : Complaint.PartlyCompared({ runner, compared, planned }))
    }),
    when(tally.wrong > 0, Complaint.WrongAnswers({ cases: tally.wrong })),
    when(findings > 0, Complaint.Findings({ count: findings })),
  ])

export const reportText = (report: Report): string => {
  const { tally, runners } = report
  const accepted = total(tally.accepted)
  return Array.join([
    `${accepted} accepted, ${tally.cases - accepted} not (by lean)`,
    ...pipe(Record.keys(tally.kinds), Array.sort(Order.String), Array.map((kind) => `  ${String.padEnd(14)(kind)} ${countIn(tally.accepted, kind)} accepted of ${countIn(tally.kinds, kind)}`)),
    `compared: ${Array.join(Array.map(runners, (r) => `${r} ${countIn(tally.compared, r)}`), ", ")}`,
    Array.match(complaints(report), {
      onEmpty: () => "no disagreements",
      onNonEmpty: (all) => `NOT GREEN: ${Array.join(Array.map(all, complaintText), "; ")}`,
    }),
  ], "\n")
}
