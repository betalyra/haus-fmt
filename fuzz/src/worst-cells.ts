/**
 * The cells of worst.ts, the dearest inputs, and how one is measured. The new
 * fuzzer runs them too (../next/src/cost/worst.ts).
 */
import { join } from "node:path"
import { fmtMs, fmtSize, type Run } from "./measure.ts"
import { RULE_RUNNERS } from "./rule-runners.ts"

export const TEXT_LIMIT = 16 << 20

const rep = (n: number, f: (i: number) => string, by = ""): string => Array.from({ length: n }, (_, i) => f(i)).join(by)

/** A value `piece` as often as fits into `chars` characters, in an array. */
export interface Data {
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

export const DATA: Readonly<Record<string, Data>> = {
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
export interface Load {
  readonly about: string
  readonly schema: string
  readonly cost: number
}
const one = (condition: string, ok: string, bad: string, before = ""): string =>
  `${before}type Root = closed < T String >\n  by "worst"\n  where T(s): ${condition}\n  ok T("${ok}")\n  bad T("${bad}")\n`
/** 14 runs of one character each. */
const RUNS = `chars c = ${rep(14, (i) => `"${String.fromCharCode(65 + 2 * i)}"`, " | ")}\n`

export const LOAD: Readonly<Record<string, Load>> = {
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

// ── Measuring a cell ────────────────────────────────────────────────────

export interface WorstSettings {
  readonly limitMs: number
  readonly rssMb: number
  /** A data cell stops growing when a run takes this many ms. */
  readonly enough: number
  /** The characters of its first text and its last. */
  readonly from: number
  readonly most: number
}
export const worstSettingsOf = (quick: boolean, enough = 1500, seconds = 60, rssMb = 2000): WorstSettings => ({
  limitMs: seconds * 1000,
  rssMb,
  enough: quick ? 100 : enough,
  from: quick ? 1 << 16 : 1 << 19,
  most: quick ? 1 << 18 : TEXT_LIMIT,
})
/** For the baseline of a runner. */
export const TINY: Question = { schema: "type Root = Int\n", data: "1" }

/** One schema and at most one value of `Root`. */
export interface Question {
  readonly schema: string
  readonly data?: string
}
/** It runs nothing: it asks for one run after the other and is given it. */
export type Measuring = Generator<Question, Row, Run>

export const problem = (r: Run, { limitMs, rssMb }: WorstSettings): string | undefined => {
  if (r.killed) return r.killed === "time" ? `over ${limitMs / 1000} s` : `over ${rssMb} MB`
  if (r.status !== 0) return `exit ${r.status ?? r.signal}: ${r.stderr.trim().split("\n").at(-1)?.slice(0, 80)}`
  const wrong = r.stdout.split("\n").find((l) => l !== "" && !/^\d{5} (?:load|\d+) ok$/.test(l))
  return wrong === undefined ? undefined : wrong.slice(0, 100)
}

export interface Row {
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
function* dataCell(runner: string, cell: string, base: Run, s: WorstSettings): Measuring {
  const c = DATA[cell]!
  let row: Row | undefined
  for (let size = s.from; size <= s.most; size *= 2) {
    const piece = c.piece(size - 16)
    const pieces = c.whole ? 1 : Math.floor((size - 2) / (piece.length + 1))
    const text = `[${c.whole ? piece : `${piece},`.repeat(pieces)}]`
    const r = yield { schema: c.schema, data: text }
    const note = problem(r, s)
    if (note !== undefined) return { ...(row ?? { runner, cell, size: 0, ms: 0, mb: 0, steps: 0 }), note: `${note} at ${fmtSize(size)}` }
    const counted = c.counted(piece)
    const steps = pieces * (c.values + counted + (c.rule?.operations ?? 0) + (c.rule?.perCharacter ?? 0) * counted)
    row = { runner, cell, size: text.length, ms: Math.max(0, r.ms - base.ms), mb: Math.max(0, (r.peakMb ?? 0) - (base.peakMb ?? 0)), steps }
    if (row.ms >= s.enough) break
  }
  return row!
}

function* loadCell(runner: string, cell: string, base: Run, s: WorstSettings): Measuring {
  const c = LOAD[cell]!
  const r = yield { schema: c.schema }
  const note = problem(r, s)
  return { runner, cell, size: c.schema.length, ms: Math.max(0, r.ms - base.ms), mb: Math.max(0, (r.peakMb ?? 0) - (base.peakMb ?? 0)), steps: c.cost, ...(note ? { note } : {}) }
}

export const measuring = (runner: string, cell: string, base: Run, s: WorstSettings): Measuring => (cell in DATA ? dataCell : loadCell)(runner, cell, base, s)

/** At the text limit; a load cell is at its limit already. */
const atLimit = (r: Row) => (r.cell in LOAD ? 1 : r.size === 0 ? 0 : TEXT_LIMIT / r.size)
export const shown = (r: Row): string[] => [
  r.runner, r.cell, fmtSize(r.size), fmtMs(r.ms), `${Math.round(r.mb)}`,
  r.steps === 0 ? "" : ((r.ms * 1e6) / r.steps).toFixed(2),
  r.size === 0 ? "" : ((r.mb * 1048576) / (r.cell in LOAD ? r.steps : r.size)).toFixed(1),
  fmtMs(r.ms * atLimit(r)), `${Math.round(r.mb * atLimit(r))}`, r.note ?? "",
]
export const HEAD = ["binding", "cell", "size", "time", "MB", "ns/step", "bytes/char", "time at limit", "MB at limit", "note"]

/** Each binding's rule runner, in the checkout at `root`. */
export const worstCommands = (root: string): Readonly<Record<string, readonly string[]>> => ({
  ...Object.fromEntries(Object.entries(RULE_RUNNERS).map(([name, make]) => [name, make(root)])),
  typescript: [process.execPath, join(root, "fuzz/src/rule-runner-ts.ts")],
})
/** A question as the files of a runner's `DIR 1`. */
export const worstFiles = ({ schema, data }: Question): Readonly<Record<"00000.rules" | "00000.cases", string>> => ({
  "00000.rules": schema,
  "00000.cases": data === undefined ? "" : `=Root ${Buffer.from(data).toString("hex")}\n`,
})
/** The faster of two runs, with the larger memory. */
export async function faster(once: () => Promise<Run>): Promise<Run> {
  const first = await once()
  if (first.killed || first.status !== 0 || first.ms > 10_000) return first
  const second = await once()
  return second.ms < first.ms ? { ...second, peakMb: Math.max(first.peakMb ?? 0, second.peakMb ?? 0) } : first
}
