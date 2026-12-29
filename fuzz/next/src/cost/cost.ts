/**
 * The steps of a cost mode: cells → measurements → judgements → report. Beside the four steps of the other modes
 * (../run/fuzz.ts), as nobody else's answer says whether the time and the memory of a runner grow too fast.
 */
import { Array, Console, Duration, Effect, Option, Ref, Schema } from "effect"
import type { Known } from "../../../src/known.ts"
import { fmtMs } from "../../../src/measure.ts"
import { Finding } from "../core/finding.ts"
import { type CannotStart, NotGreen } from "../run/errors.ts"
import { Findings } from "../run/findings.ts"
import { watch } from "../run/unchanged.ts"
import type { Judgement } from "./judgement.ts"
import { complaints, isNew, line, type Report, reportText, type Row, type SatOut } from "./report.ts"

/** What was measured of a cell, and what it means. */
export interface Judged {
  readonly judgement: Judgement
  readonly columns: ReadonlyArray<string>
  readonly stopped?: boolean
}

/** A runner in one way of calling it, with the cells that it is measured on. */
export interface Program {
  readonly runner: string
  readonly cells: ReadonlyArray<string>
  /** Gets ready, with the baseline of the cells; or says why it can't. */
  readonly open: Effect.Effect<Measure, CannotStart | NoBaseline>
}
export type Measure = (cell: string) => Effect.Effect<Judged, CannotStart>

/** The runner failed on a tiny input. */
export class NoBaseline extends Schema.TaggedError<NoBaseline, { readonly brand: unique symbol }>()("NoBaseline", {
  message: Schema.String,
}) {}

export interface CostMode {
  readonly name: string
  /** What runs, in a line. */
  readonly about: string
  readonly head: ReadonlyArray<string>
  readonly runners: ReadonlyArray<{ readonly name: string; readonly files: ReadonlyArray<string> }>
  readonly programs: ReadonlyArray<Program>
  readonly satOut: ReadonlyArray<SatOut>
  readonly known: (runner: string, cell: string) => Option.Option<Known>
}

export interface CostSettings {
  readonly quick: boolean
  /** Whether an entry of the known ones that is no longer bad makes the run red. */
  readonly strict: boolean
}

/** A runner with so many new bad cells is broken as a whole: the rest of them would only take time. */
const MOST_BAD = 20

export const cost = Effect.fn("cost")(function* (mode: CostMode, { quick, strict }: CostSettings) {
  const findings = yield* Findings
  const files = yield* watch(mode.runners)
  const bad = yield* Ref.make<ReadonlyArray<string>>([])
  const isBroken = (runner: string) => Effect.map(Ref.get(bad), (all) => Array.countBy(all, (r) => r === runner) >= MOST_BAD)

  const note = Effect.fn("note")(function* (runner: string, cell: string, why: string) {
    yield* Ref.update(bad, Array.append(runner))
    yield* findings.note(Finding.Costly({ runner, cell, why }))
  })

  const measured = Effect.fn("measured")(function* (runner: string, cell: string, measure: Measure) {
    const [took, { judgement, columns, stopped = false }] = yield* Effect.timed(measure(cell))
    const row: Row = { runner, cell, judgement, columns: [cell, fmtMs(Duration.toMillis(took)), ...columns], stopped, known: mode.known(runner, cell) }
    yield* Console.error(Array.join(line(row), "  "))
    if (isNew(row) && judgement._tag === "Bad") yield* note(runner, cell, judgement.why)
    return row
  })

  /** The rows of one program: fewer than its cells when it is broken. */
  const all = Effect.fn("all")(function* ({ runner, cells, open }: Program) {
    const broken = yield* isBroken(runner)
    if (broken || Array.isReadonlyArrayEmpty(cells)) return []
    const measure = yield* Effect.asSome(open).pipe(Effect.catchTag("NoBaseline", ({ message }) => Effect.as(note(runner, `${cells[0]} and ${cells.length - 1} more`, `no baseline: ${message}`), Option.none<Measure>())))
    if (Option.isNone(measure)) return []
    const rows = yield* Effect.forEach(cells, (cell) => Effect.flatMap(isBroken(runner), (over) => (over ? Effect.succeed(Option.none<Row>()) : Effect.asSome(measured(runner, cell, measure.value)))), { concurrency: 1 })
    return Array.getSomes(rows)
  })

  const planned = Array.reduce(mode.programs, 0, (sum, p) => sum + p.cells.length)
  yield* Console.log(`${mode.name}: ${planned} cells on ${Array.join(Array.map(mode.runners, (r) => r.name), ", ")}; ${mode.about}`)
  const rows = yield* Effect.forEach(mode.programs, all, { concurrency: 1 })
  yield* files.lookAgain
  const found = yield* findings.count
  const report: Report = { head: ["cell", "took", ...mode.head], runners: Array.map(mode.runners, (r) => r.name), planned, rows: Array.flatten(rows), satOut: mode.satOut, findings: found, quick, strict }
  yield* Console.log(reportText(report))
  const why = complaints(report)
  if (Array.isReadonlyArrayNonEmpty(why)) return yield* NotGreen.make({ complaints: why })
})
