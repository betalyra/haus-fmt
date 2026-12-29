/**
 * Runs the scaling matrix (scaling.ts; fuzz/README.md, "The scaling matrix"):
 * `node fuzz/src/timing.ts --matrix`. Every cell runs on every binding whose
 * runner has the mode for it, with the measuring and judging of measure.ts,
 * and its verdict is compared with the list of known failures (known.ts).
 */
import { mkdtempSync, rmdirSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { calls, fmtMs, measure, report, Target, type Result, type Settings } from "./measure.ts"
import { isStale, knownFor, prepare, selected, seriesOf, settingsFor, tiny, wayOf, withinMost, type Place } from "./matrix-tools.ts"
import { cellId } from "./scaling.ts"

/** One directory for the whole run; every case gets one of its own in it. */
const PLACE: Place = { root: new URL("../..", import.meta.url).pathname, dir: mkdtempSync(join(tmpdir(), "haus-matrix-")), made: 0 }

// ── The run ─────────────────────────────────────────────────────────────

export interface MatrixOptions {
  /** The bindings, each with its parser's runner. */
  readonly bindings: readonly { readonly name: string; readonly program: string; readonly prefix?: readonly string[] }[]
  readonly quick: boolean
  readonly settings: Settings
  /** Only the cells whose name starts with one of these. */
  readonly only?: readonly string[]
  /** An entry of known.ts that passes is a failure too. */
  readonly strict: boolean
}

type Row = Result & { readonly names: readonly [binding: string, cell: string, took: string] }

/** Runs the matrix; whether it passed. */
export async function runMatrix(o: MatrixOptions): Promise<boolean> {
  const cells = selected(o.only)
  // A JVM takes a quarter of the machine's memory before it collects much. With a heap of its own size it runs out of it instead.
  process.env.JAVA_TOOL_OPTIONS = `${process.env.JAVA_TOOL_OPTIONS ?? ""} -Xmx2g`.trim()
  const rows: Row[] = []
  const fresh: string[] = [], stale: string[] = [], known: string[] = [], skipped = new Map<string, string[]>()
  const started = Date.now()
  for (const b of o.bindings) {
    const targets = new Map<string, Target | undefined>()
    const [t0, calls0] = [Date.now(), calls]
    for (const c of cells) {
      const id = cellId(c), way = wayOf(c, b, PLACE.root)
      if ("none" in way) {
        const why = `${b.name}: ${way.none}`
        skipped.set(why, [...(skipped.get(why) ?? []), id])
        continue
      }
      const { tool, command, key } = way
      if (!targets.has(key)) {
        const target = new Target(command[0]!, settingsFor(b.name, o.settings))
        const start = prepare(PLACE, command, tool, tiny(tool))
        const bad = await target.measureBaseline(start)
        start.dispose!()
        if (bad) fresh.push(`${b.name} ${key}: the baseline run failed (${bad.killed ?? bad.signal ?? `exit ${bad.status}`}): ${bad.stderr.trim().slice(0, 300)}`)
        targets.set(key, bad ? undefined : target)
      }
      const target = targets.get(key)
      if (target === undefined) continue
      const t1 = Date.now()
      const result = withinMost(c, o.quick, await measure(target, seriesOf(PLACE, c, command, tool, o.quick)))
      const row: Row = { ...result, names: [b.name, id, fmtMs(Date.now() - t1)] }
      rows.push(row)
      const entry = knownFor(b.name, id)
      const text = `${b.name} ${id}`
      if (row.verdict.kind === "fail" || row.verdict.kind === "crash") {
        if (entry) {
          known.push(`${text} (${entry.finding})`)
          row.notes.push(`known: ${entry.finding}`)
        } else fresh.push(`${text}: ${row.verdict.why}`)
      } else if (entry && isStale(entry, row, o.quick)) stale.push(`${text} (${entry.finding}${entry.until ? `, until ${entry.until}` : ""})`)
      console.error(report(COLUMNS, [row]).split("\n")[1])
    }
    console.error(`${b.name}: ${((Date.now() - t0) / 1000).toFixed(0)} s, ${calls - calls0} runner calls`)
  }
  rmdirSync(PLACE.dir)

  console.log(report(COLUMNS, rows))
  const list = (head: string, items: readonly string[]) => items.length > 0 && console.log(`\n${head}\n${items.map((x) => `  ${x}`).join("\n")}`)
  list("Not run, the runner has no mode for it:", [...skipped].map(([why, ids]) => `${why}: ${ids.join(", ")}`))
  list("Now passing: take these out of fuzz/src/known.ts:", stale)
  list("New failures:", fresh)
  const undecided = rows.filter((r) => r.verdict.kind === "pass" && r.stopped).length
  console.log(`\n${rows.length} cells in ${fmtMs(Date.now() - started)}: ${fresh.length} new failures, ${known.length} known, ${stale.length} known but now passing${undecided ? `, ${undecided} without a failure so far but stopped by the time limit` : ""}`)
  return fresh.length === 0 && (!o.strict || stale.length === 0)
}

const COLUMNS = ["binding", "cell", "took"]
