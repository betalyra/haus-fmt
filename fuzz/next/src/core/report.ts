/** Counting what was compared, and deciding whether the run is green. */
import { Array, Data, identity, Number, Option, Order, pipe, Record, String } from "effect"
import { Answer, said } from "./answer.ts"
import type { Answers } from "./judge.ts"

export type Counts = Record.ReadonlyRecord<string, number>

export interface Tally {
  readonly cases: number
  /** Cases of each kind (std/time: its types), and how many of them the judge accepted. */
  readonly kinds: Counts
  readonly accepted: Counts
  /** For each runner, the cases where both it and the judge said something. */
  readonly compared: Counts
  /** For each runner, the cases that its binding has nothing for. */
  readonly satOut: Counts
  /** Cases with a mistake. */
  readonly wrong: number
}

export const NOTHING: Tally = { cases: 0, kinds: {}, accepted: {}, compared: {}, satOut: {}, wrong: 0 }

/** One case of a batch, as the tally sees it. */
export interface Judged {
  readonly kind: string
  readonly answers: Answers
  readonly wrong: boolean
}

const count = (names: ReadonlyArray<string>): Counts => Record.map(Array.groupBy(names, identity), Array.length)
const countIn = (counts: Counts, name: string): number => Option.getOrElse(Record.get(counts, name), () => 0)
const total = (counts: Counts): number => Number.sumAll(Record.values(counts))

const isAccepted = Answer.$is("Accepted")
const isSittingOut = Answer.$is("SitsOut")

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
  satOut: count(Array.flatMap(batch, (c) => Array.map(Array.filter(c.answers.others, (o) => isSittingOut(o.answer)), (o) => o.runner))),
  wrong: Array.countBy(batch, (c) => c.wrong),
})

export const add = (a: Tally, b: Tally): Tally => ({
  cases: a.cases + b.cases,
  kinds: Record.union(a.kinds, b.kinds, Number.sum),
  accepted: Record.union(a.accepted, b.accepted, Number.sum),
  compared: Record.union(a.compared, b.compared, Number.sum),
  satOut: Record.union(a.satOut, b.satOut, Number.sum),
  wrong: a.wrong + b.wrong,
})

export interface Report {
  /** How many cases were asked for, and how many were made. The tally has more: those that follow from them, too. */
  readonly planned: number
  readonly made: number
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
  PartlyCompared: { readonly runner: string; readonly compared: number; readonly due: number }
  WrongAnswers: { readonly cases: number }
  Findings: { readonly count: number }
}>
export const Complaint = Data.taggedEnum<Complaint>()

export const complaintText: (c: Complaint) => string = Complaint.$match({
  NoCases: () => "no cases",
  NoRunners: () => "no runner but the judge",
  CasesLost: (c) => `${c.cases} cases instead of ${c.planned}`,
  NeverCompared: (c) => `${c.runner} was never compared`,
  PartlyCompared: (c) => `${c.runner} was compared on ${c.compared} of ${c.due} cases only`,
  WrongAnswers: (c) => `${c.cases} cases with a wrong answer`,
  Findings: (c) => `${c.count} findings`,
})

const when = (condition: boolean, complaint: Complaint): ReadonlyArray<Complaint> => (condition ? [complaint] : [])

/** None: the run is green. Every runner must have been compared on every case that it doesn't sit out, and on some, so a way to lose answers that nobody thought of ends here too. */
export const complaints = ({ planned, made, runners, tally, findings }: Report): ReadonlyArray<Complaint> =>
  Array.flatten([
    when(planned < 1, Complaint.NoCases()),
    when(Array.isReadonlyArrayEmpty(runners), Complaint.NoRunners()),
    when(made !== planned, Complaint.CasesLost({ cases: made, planned })),
    Array.flatMap(runners, (runner) => {
      const compared = countIn(tally.compared, runner)
      const due = tally.cases - countIn(tally.satOut, runner)
      return when(compared !== due || compared === 0, compared === 0 ? Complaint.NeverCompared({ runner }) : Complaint.PartlyCompared({ runner, compared, due }))
    }),
    when(tally.wrong > 0, Complaint.WrongAnswers({ cases: tally.wrong })),
    when(findings > 0, Complaint.Findings({ count: findings })),
  ])

const satOutText = (cases: number): string => (cases === 0 ? "" : ` (sat out ${cases})`)

export const reportText = (report: Report): string => {
  const { tally, runners } = report
  const accepted = total(tally.accepted)
  return Array.join([
    `${accepted} accepted, ${tally.cases - accepted} not (by lean)`,
    ...pipe(Record.keys(tally.kinds), Array.sort(Order.String), Array.map((kind) => `  ${String.padEnd(22)(kind)} ${countIn(tally.accepted, kind)} accepted of ${countIn(tally.kinds, kind)}`)),
    `compared: ${Array.join(Array.map(runners, (r) => `${r} ${countIn(tally.compared, r)}${satOutText(countIn(tally.satOut, r))}`), ", ")}`,
    Array.match(complaints(report), {
      onEmpty: () => "no disagreements",
      onNonEmpty: (all) => `NOT GREEN: ${Array.join(Array.map(all, complaintText), "; ")}`,
    }),
  ], "\n")
}
