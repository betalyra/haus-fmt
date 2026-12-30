/**
 * What the dearest inputs cost: the time for a step and the memory for a
 * character in each binding, at the limits of the spec (core §14, §15;
 * rules.md §7). It judges nothing: its numbers are what the limits, the
 * ceilings of the tests and the guide in docs/trust.md are chosen from
 * (bench/worst.sh runs it on a quiet server).
 *
 *   node fuzz/src/plain/worst.ts                          every binding that is built
 *   node fuzz/src/plain/worst.ts --runners rust,go --cells ints,load-pattern
 *   node fuzz/src/plain/worst.ts --quick                  small inputs: checks the script
 *   node fuzz/src/plain/worst.ts --out results.json       the numbers as JSON too
 *
 * A data cell grows its text until a run takes `--enough` ms or it has the
 * text limit's 16 Mi characters; a load cell is one schema near its budget.
 * Every run has a time and a memory limit (measure.ts). Time and memory are
 * those of the whole program less a run on a tiny input. Memory is resident
 * memory: for a runtime with a garbage collector more than what is in use.
 */
import { existsSync, mkdirSync, mkdtempSync, rmdirSync, unlinkSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join, resolve } from "node:path"
import { parseArgs } from "node:util"
import { runWatched, stopWatching, table, watchMemory, type Run } from "./measure.ts"
import { DATA, faster, HEAD, LOAD, measuring, problem, shown, TINY, worstCommands, worstFiles, worstSettingsOf, type Row } from "./worst-cells.ts"

const root = resolve(import.meta.dirname, "../../..")

// ── Running ─────────────────────────────────────────────────────────────

const { values: a } = parseArgs({
  options: {
    runners: { type: "string" }, cells: { type: "string" }, out: { type: "string" }, quick: { type: "boolean", default: false },
    enough: { type: "string", default: "1500" }, timeout: { type: "string", default: "60" }, rss: { type: "string", default: "2000" },
  },
})
const settings = worstSettingsOf(a.quick, Number(a.enough), Number(a.timeout), Number(a.rss))
const { limitMs, rssMb, enough } = settings
const cells = a.cells?.split(",") ?? [...Object.keys(DATA), ...Object.keys(LOAD)]
for (const c of cells) if (!(c in DATA) && !(c in LOAD)) throw new Error(`no cell ${c}: ${[...Object.keys(DATA), ...Object.keys(LOAD)].join(", ")}`)

const commands = worstCommands(root)
const built = (command: readonly string[]) => command.every((x) => !x.startsWith("/") || existsSync(x))
const runners = a.runners?.split(",") ?? Object.keys(commands).filter((r) => built(commands[r]!))

const dir = mkdtempSync(join(tmpdir(), "haus-worst-"))
const files = [join(dir, "00000.rules"), join(dir, "00000.cases")] as const

/** One schema and at most one value of `Root`, twice: the faster run. */
async function run(runner: string, schema: string, data?: string): Promise<Run> {
  const [program, ...args] = commands[runner]!
  for (const [name, text] of Object.entries(worstFiles({ schema, ...(data === undefined ? {} : { data }) }))) writeFileSync(join(dir, name), text)
  return faster(() => runWatched(program!, [...args, dir, "1"], limitMs, rssMb))
}
async function cell(runner: string, name: string, base: Run): Promise<Row> {
  const judge = measuring(runner, name, base, settings)
  let step = judge.next()
  while (!step.done) step = judge.next(await run(runner, step.value.schema, step.value.data))
  return step.value
}

const rows: Row[] = []

if (!(await watchMemory())) {
  console.error("worst: can't read the runners' memory here")
  process.exit(2)
}
mkdirSync(dir, { recursive: true })
try {
  for (const runner of runners) {
    const base = await run(runner, TINY.schema, TINY.data)
    const bad = problem(base, settings)
    if (bad !== undefined) {
      console.log(`${runner}: the baseline failed: ${bad}`)
      process.exitCode = 1
      continue
    }
    for (const name of cells) {
      const row = await cell(runner, name, base)
      rows.push(row)
      console.log(shown(row).join("  "))
    }
  }
} finally {
  for (const f of files) if (existsSync(f)) unlinkSync(f)
  rmdirSync(dir)
  stopWatching()
}
console.log(`\n${table(HEAD, rows.map(shown))}`)
console.log("\nns/step and bytes/char: for a load cell, for each point of load cost. At the limit: a text of 16 Mi characters.")
if (a.out) writeFileSync(a.out, `${JSON.stringify({ limits: { limitMs, rssMb, enough }, cells: Object.fromEntries(cells.map((c) => [c, (DATA[c] ?? LOAD[c])!.about])), rows }, null, 1)}\n`)
