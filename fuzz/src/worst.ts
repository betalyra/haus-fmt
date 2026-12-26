/**
 * What the dearest inputs cost: the time for a step and the memory for a
 * character in each binding, at the limits of the spec (core §14, §15;
 * rules.md §7). It judges nothing: its numbers are what the limits, the
 * ceilings of the tests and the guide in docs/trust.md are chosen from
 * (bench/worst.sh runs it on a quiet server).
 *
 *   node fuzz/src/worst.ts                          every binding that is built
 *   node fuzz/src/worst.ts --runners rust,go --cells ints,load-pattern
 *   node fuzz/src/worst.ts --quick                  small inputs: checks the script
 *   node fuzz/src/worst.ts --out results.json       the numbers as JSON too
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
import { fmtMs, fmtSize, runWatched, stopWatching, table, watchMemory, type Run } from "./measure.ts"
import { RULE_RUNNERS } from "./rule-runners.ts"

const root = resolve(import.meta.dirname, "../..")
const TEXT_LIMIT = 16 << 20

const rep = (n: number, f: (i: number) => string, by = ""): string => Array.from({ length: n }, (_, i) => f(i)).join(by)

/** A value `piece` as often as fits into `chars` characters, in an array. */
interface Data {
  readonly about: string
  readonly schema: string
  readonly piece: (chars: number) => string
  /** The values in one piece, and the characters that a decoder counts (core §15). */
  readonly values: number
  readonly counted: (piece: string) => number
  /** Steps of the rule for each value with one, and for each of its characters. */
  readonly rule?: { readonly operations: number; readonly perCharacter: number }
  /** One piece as long as the text, not many. */
  readonly whole?: true
}

const rule = (args: string, binder: string, conditions: string, ok: string, bad: string, before = ""): string =>
  `${before}type T = closed < T ${args} >\n  by "worst"\n  where T(${binder}): ${conditions}\n  ok ${ok}\n  bad ${bad}\ntype Root = Array T\n`

const LETTERS = 'chars c = "a".."z"\n'
const long = (last: number): string => `1.${"0".repeat(985)}${String(last).padStart(5, "0")}`
const all = (p: string) => p.length

const DATA: Readonly<Record<string, Data>> = {
  ints: { about: "numbers of one digit", schema: "type Root = Array Int\n", piece: () => "1", values: 1, counted: all },
  exponents: { about: "decimals with a large exponent", schema: "type Root = Array Decimal\n", piece: () => "1e-400", values: 1, counted: all },
  maybes: { about: "None", schema: "type Root = Array (Maybe Int)\n", piece: () => "None", values: 1, counted: all },
  absent: { about: "records without any of their 1000 optional fields", schema: `type Root = Array { ${rep(1000, (i) => `f${i}?: Int`, ", ")} }\n`, piece: () => "{}", values: 1, counted: () => 0 },
  any: { about: "numbers of one digit, without a type", schema: "type Root = Array Any\n", piece: () => "1", values: 1, counted: all },
  arrays: { about: "empty arrays", schema: "type Root = Array (Array Int)\n", piece: () => "[]", values: 1, counted: () => 0 },
  records: { about: "records of one field", schema: "type Root = Array { a: Int }\n", piece: () => "{a:1}", values: 2, counted: () => 2 },
  variants: { about: "tags without payload", schema: "type Root = Array < A | B >\n", piece: () => "A", values: 1, counted: all },
  strings: { about: "strings of one character", schema: "type Root = Array String\n", piece: () => '"a"', values: 1, counted: () => 1 },
  string: { about: "one long string", schema: "type Root = Array String\n", piece: (n) => `"${"a".repeat(n)}"`, values: 1, counted: (p) => p.length - 2, whole: true },
  secrets: { about: "numbers in 4 secrets each, the most", schema: "type S = Secret (Secret (Secret (Secret Int)))\ntype Root = Array S\n", piece: () => "1", values: 1, counted: () => 5 },
  operations: {
    about: "96 operations on a number of one digit",
    schema: rule("Int32", "a", rep(48, (i) => `a + ${i} < 1000`, ", "), "T(1)", "T(2000)"),
    piece: () => "T(1)", values: 2, counted: () => 2, rule: { operations: 96, perCharacter: 0 },
  },
  decimals: {
    about: "64 comparisons of a number of 992 characters with ones that differ from it at the end",
    schema: rule("Decimal", "d", rep(64, (i) => `d < ${long(100 + i)}`, ", "), "T(1)", "T(2)"),
    piece: () => `T(${long(1)})`, values: 2, counted: (p) => p.length - 2, rule: { operations: 64, perCharacter: 64 },
  },
  width: {
    about: "a pattern with 32 positions live",
    schema: rule("String", "s", 's is c* "a" c*30', `T("${"a".repeat(31)}")`, 'T("a")', LETTERS),
    piece: (n) => `T("${"a".repeat(n)}")`, values: 2, counted: (p) => p.length - 4, rule: { operations: 1, perCharacter: 64 }, whole: true,
  },
  sets: {
    about: "9 lookups of a text of 1000 characters in sets of 64 that share its start",
    schema: rule("String", "s", rep(9, (k) => `not (s in { ${rep(64, (i) => `"${"a".repeat(990)}${String(k * 100 + i).padStart(10, "0")}"`, ", ")} })`, ", "), 'T("a")', `T("${"a".repeat(990)}${"0".repeat(10)}")`),
    piece: () => `T("${"a".repeat(990)}9999999999")`, values: 2, counted: (p) => p.length - 4, rule: { operations: 72, perCharacter: 63 },
  },
}

/** Schemas near the load budget: 2^24. */
interface Load {
  readonly about: string
  readonly schema: string
  readonly cost: number
}
const one = (condition: string, ok: string, bad: string, before = ""): string =>
  `${before}type Root = closed < T String >\n  by "worst"\n  where T(s): ${condition}\n  ok T("${ok}")\n  bad T("${bad}")\n`
/** 14 runs of one character each. */
const RUNS = `chars c = ${rep(14, (i) => `"${String.fromCharCode(65 + 2 * i)}"`, " | ")}\n`

const LOAD: Readonly<Record<string, Load>> = {
  "load-spreads": { about: "1020 records that each spread the one before", schema: `type R0 = { f0: Int }\n${rep(1019, (i) => `type R${i + 1} = { ...R${i}, f${i + 1}: Int }\n`)}type Root = R1019\n`, cost: 32 * 522_750 },
  "load-instances": {
    about: "250 instances of a record of 1000 fields",
    schema: `type G a = { ${rep(1000, (i) => `f${i}: a`, ", ")} }\n${rep(250, (i) => `type A${i} = { x${i}: Int }\ntype U${i} = G A${i}\n`)}type Root = { ${rep(250, (i) => `u${i}: U${i}`, ", ")} }\n`,
    cost: 32 * 503_500,
  },
  "load-pattern": { about: "a pattern of 1024 positions with 14 runs each", schema: one("s is c*255 c*255 c*255 c*255 c*4", "A".repeat(1024), "x", RUNS), cost: 15_761_600 },
  "load-ranges": {
    about: "58 patterns of 30 wide ranges and a set of 9000 runs in all of them",
    schema: `chars c = ${rep(9000, (i) => `"${String.fromCharCode(0x4e00 + 2 * i)}"`, " | ")}\n${rep(58, (k) => `pattern p${k} = ${rep(30, (i) => `"${String.fromCharCode(0x3000 + i)}".."${String.fromCodePoint(0x9fff0 + i)}"`, " ")} c\n`)}type Root = Int\n`,
    cost: 16_639_102,
  },
  "load-literal": { about: "a pattern of 2800 letters", schema: one(`s is ${rep(10, () => '"a"*255', " ")} "a"*250`, "a".repeat(2800), "x"), cost: 15_860_000 },
  "load-calls": {
    about: "4000 calls of a function of 101 nodes, in an argument that isn't used",
    schema: one(`pick(len(s), ${rep(4000, (i) => `f(${i})`, " + ")}) < 9`, "a", "a".repeat(20), `fn f(x) = x${" + 1".repeat(50)}\nfn pick(a, b) = a\n`),
    cost: 32 * 416_000,
  },
}

// ── Running ─────────────────────────────────────────────────────────────

const { values: a } = parseArgs({
  options: {
    runners: { type: "string" }, cells: { type: "string" }, out: { type: "string" }, quick: { type: "boolean", default: false },
    enough: { type: "string", default: "1500" }, timeout: { type: "string", default: "60" }, rss: { type: "string", default: "2000" },
  },
})
const limitMs = Number(a.timeout) * 1000, rssMb = Number(a.rss), enough = a.quick ? 100 : Number(a.enough)
const most = a.quick ? 1 << 18 : TEXT_LIMIT
const cells = a.cells?.split(",") ?? [...Object.keys(DATA), ...Object.keys(LOAD)]
for (const c of cells) if (!(c in DATA) && !(c in LOAD)) throw new Error(`no cell ${c}: ${[...Object.keys(DATA), ...Object.keys(LOAD)].join(", ")}`)

const commands: Readonly<Record<string, readonly string[]>> = {
  ...Object.fromEntries(Object.entries(RULE_RUNNERS).map(([name, make]) => [name, make(root)])),
  typescript: [process.execPath, join(root, "fuzz/src/rule-runner-ts.ts")],
}
const built = (command: readonly string[]) => command.every((x) => !x.startsWith("/") || existsSync(x))
const runners = a.runners?.split(",") ?? Object.keys(commands).filter((r) => built(commands[r]!))

const dir = mkdtempSync(join(tmpdir(), "haus-worst-"))
const files = [join(dir, "00000.rules"), join(dir, "00000.cases")] as const

/** One schema and at most one value of `Root`, twice: the faster run. */
async function run(runner: string, schema: string, data?: string): Promise<Run> {
  const [program, ...args] = commands[runner]!
  writeFileSync(files[0], schema)
  writeFileSync(files[1], data === undefined ? "" : `=Root ${Buffer.from(data).toString("hex")}\n`)
  const first = await runWatched(program!, [...args, dir, "1"], limitMs, rssMb)
  if (first.killed || first.status !== 0 || first.ms > 10_000) return first
  const second = await runWatched(program!, [...args, dir, "1"], limitMs, rssMb)
  return second.ms < first.ms ? { ...second, peakMb: Math.max(first.peakMb ?? 0, second.peakMb ?? 0) } : first
}
const problem = (r: Run): string | undefined => {
  if (r.killed) return r.killed === "time" ? `over ${limitMs / 1000} s` : `over ${rssMb} MB`
  if (r.status !== 0) return `exit ${r.status ?? r.signal}: ${r.stderr.trim().split("\n").at(-1)?.slice(0, 80)}`
  const wrong = r.stdout.split("\n").find((l) => l !== "" && !/^\d{5} (?:load|\d+) ok$/.test(l))
  return wrong === undefined ? undefined : wrong.slice(0, 100)
}

interface Row {
  readonly runner: string
  readonly cell: string
  /** Characters of the text, or points of load cost. */
  readonly size: number
  readonly ms: number
  readonly mb: number
  /** Steps of core §15, or points of load cost. */
  readonly steps: number
  readonly note?: string
}
const rows: Row[] = []

async function dataCell(runner: string, cell: string, base: Run): Promise<Row> {
  const c = DATA[cell]!
  let row: Row | undefined
  for (let size = a.quick ? 1 << 16 : 1 << 19; size <= most; size *= 2) {
    const piece = c.piece(size - 16)
    const pieces = c.whole ? 1 : Math.floor((size - 2) / (piece.length + 1))
    const text = `[${c.whole ? piece : `${piece},`.repeat(pieces)}]`
    const r = await run(runner, c.schema, text)
    const note = problem(r)
    if (note !== undefined) return { ...(row ?? { runner, cell, size: 0, ms: 0, mb: 0, steps: 0 }), note: `${note} at ${fmtSize(size)}` }
    const counted = c.counted(piece)
    const steps = pieces * (c.values + counted + (c.rule?.operations ?? 0) + (c.rule?.perCharacter ?? 0) * counted)
    row = { runner, cell, size: text.length, ms: Math.max(0, r.ms - base.ms), mb: Math.max(0, (r.peakMb ?? 0) - (base.peakMb ?? 0)), steps }
    if (row.ms >= enough) break
  }
  return row!
}

async function loadCell(runner: string, cell: string, base: Run): Promise<Row> {
  const c = LOAD[cell]!
  const r = await run(runner, c.schema)
  const note = problem(r)
  return { runner, cell, size: c.schema.length, ms: Math.max(0, r.ms - base.ms), mb: Math.max(0, (r.peakMb ?? 0) - (base.peakMb ?? 0)), steps: c.cost, ...(note ? { note } : {}) }
}

/** At the text limit; a load cell is at its limit already. */
const atLimit = (r: Row) => (r.cell in LOAD ? 1 : r.size === 0 ? 0 : TEXT_LIMIT / r.size)
const shown = (r: Row): string[] => [
  r.runner, r.cell, fmtSize(r.size), fmtMs(r.ms), `${Math.round(r.mb)}`,
  r.steps === 0 ? "" : ((r.ms * 1e6) / r.steps).toFixed(2),
  r.size === 0 ? "" : ((r.mb * 1048576) / (r.cell in LOAD ? r.steps : r.size)).toFixed(1),
  fmtMs(r.ms * atLimit(r)), `${Math.round(r.mb * atLimit(r))}`, r.note ?? "",
]
const HEAD = ["binding", "cell", "size", "time", "MB", "ns/step", "bytes/char", "time at limit", "MB at limit", "note"]

if (!(await watchMemory())) {
  console.error("worst: can't read the runners' memory here")
  process.exit(2)
}
mkdirSync(dir, { recursive: true })
try {
  for (const runner of runners) {
    const base = await run(runner, "type Root = Int\n", "1")
    const bad = problem(base)
    if (bad !== undefined) {
      console.log(`${runner}: the baseline failed: ${bad}`)
      process.exitCode = 1
      continue
    }
    for (const cell of cells) {
      const row = await (cell in DATA ? dataCell(runner, cell, base) : loadCell(runner, cell, base))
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
