/**
 * A runner broken on purpose, to test the fuzzers themselves: it runs a real
 * runner and spoils what it gives, in one way (`FAULTS`). A fuzzer that stays
 * green with it isn't testing what we think. broken-table.ts tries every
 * fault against every mode; spawn.ts puts this program in front of a runner
 * when HAUS_FUZZ_BROKEN is set, and nothing else uses it.
 *
 *   node fuzz/src/broken.ts FAULT PROGRAM [ARG…]
 *
 * Which cases a fault hits depends only on the case, so the same case is
 * spoilt again when the fuzzer runs it alone.
 */
import { spawnSync } from "node:child_process"
import { appendFileSync, existsSync, readFileSync, statSync } from "node:fs"
import { join } from "node:path"

/** A line without what says which case it is (the rule runners' `FILE CASE `). */
const KEY = /^(?:\d{5} (?:load|\d+) )?/
const split = (line: string): readonly [string, string] => {
  const key = KEY.exec(line)![0]
  return [key, line.slice(key.length)]
}

const hash = (s: string): number => [...Buffer.from(s)].reduce((h, b) => Math.imul(h ^ b, 16777619) >>> 0, 2166136261)
const oneIn = (n: number, s: string): boolean => (hash(s) >>> 8) % n === 0

const lines = (text: string): string[] => text.split("\n").filter((l) => l !== "")

/** For each line the runner gave, the case it is about: the runners get `DIR N` or a file with a line for each case. */
function casesOf(args: readonly string[], got: readonly string[]): readonly string[] {
  const last = args.at(-1)!, dir = args.at(-2)
  if (/^\d+$/.test(last) && dir !== undefined && existsSync(dir)) {
    const read = (file: string) => (existsSync(file) ? readFileSync(file, "latin1") : "")
    if (!existsSync(join(dir, "00000.rules"))) return got.map((_, i) => read(join(dir, `${String(i).padStart(5, "0")}.haus`)))
    const files = new Map<string, { readonly rules: string; readonly cases: readonly string[] }>()
    return got.map((l) => {
      const [file, n] = l.split(" ") as [string, string]
      if (!files.has(file)) files.set(file, { rules: read(join(dir, `${file}.rules`)), cases: lines(read(join(dir, `${file}.cases`))) })
      return n === "load" ? files.get(file)!.rules : files.get(file)!.cases[Number(n)] ?? ""
    })
  }
  const all = existsSync(last) && statSync(last).isFile() ? lines(readFileSync(last, "utf8")) : []
  return got.map((l, i) => all[i] ?? l)
}

type Fault = (lines: readonly string[], cases: readonly string[]) => readonly string[]

/** `change` for one case in `n` of those it applies to; it gives undefined for the others. */
const some = (n: number, change: (tail: string, tails: readonly string[]) => string | undefined): Fault => (lines, cases) => {
  const tails = lines.map((l) => split(l)[1])
  return lines.map((l, i) => {
    const [key, tail] = split(l)
    const changed = change(tail, tails)
    return changed !== undefined && changed !== tail && oneIn(n, cases[i]!) ? key + changed : l
  })
}

const isOk = (tail: string) => /^ok\b/.test(tail)
const isRules = (tail: string) => /^(?:no|at) /.test(tail)
const other = (code: string) => (code === "expected-value" ? "invalid-number" : "expected-value")

/** An answer that lists issues (all-errors), not a value. */
const isIssues = (tail: string) => tail.startsWith('ok [{"kind":"')
const wrongDigit = some(16, (t) => (isOk(t) && !isIssues(t) && /[0-9a-z]/i.test(t.slice(3)) ? t.slice(0, 3) + t.slice(3).replace(/\d(?=\D*$)/, (d) => String((Number(d) + 1) % 10)) : undefined))
/** Only a syntax error has a column that is compared, and not that of invalid UTF-8 (spec §8): the others' is a 0 that nobody reads. */
const wrongColumn = some(4, (t) => (isIssues(t) ? t.replace(/("kind":"syntax","code":"(?!invalid-utf8")[^}]*"column":)(\d+)/, (_, head: string, n: string) => head + (Number(n) + 1)) : undefined))

/** What a fault makes of a runner's lines. */
const OUTPUT: Readonly<Record<string, Fault>> = {
  // Wrong answers.
  "rejects-valid": some(16, (t, all) => (isOk(t) ? all.find((x) => !isOk(x)) ?? "err 1 1 expected-value broken" : undefined)),
  "accepts-invalid": some(16, (t, all) => (isOk(t) ? undefined : all.find(isOk) ?? "ok")),
  "wrong-code": some(16, (t) =>
    t.startsWith("err ") ? t.replace(/(?<= )[a-z]+(?:-[a-z0-9]+)+/, other) : /"code":"/.test(t) ? t.replace(/(?<="code":")[a-z0-9-]+/, other) : undefined),
  "wrong-place": some(16, (t) =>
    /^err \d+ \d+ /.test(t) ? t.replace(/^(err \d+ )(\d+)/, (_, head: string, n: string) => head + (Number(n) + 1))
    : /^err \S+ [a-z]+-/.test(t) ? t.replace(/^err \S+/, (x) => `${x}.broken`)
    : /^at \S+ /.test(t) ? t.replace(/^at \S+/, (x) => `${x}.broken`)
    : /"place":"/.test(t) ? t.replace(/(?<="place":")[^"]*/, (x) => `${x}.broken`)
    : undefined),
  "wrong-value": (ls, cases) => wrongColumn(wrongDigit(ls, cases), cases),
  "wrong-message": some(16, (t) => (isRules(t) ? t.replace(/.$/, (d) => (d === "1" ? "2" : "1")) : undefined)),
  "drops-an-error": some(4, (t) => {
    if (!t.startsWith("ok [")) return undefined
    const list = JSON.parse(t.slice(3)) as readonly unknown[]
    return list.length > 1 && t.includes('"code":') ? `ok ${JSON.stringify(list.slice(1))}` : undefined
  }),
  "says-na": some(1, () => "na"),
  // Output that isn't the protocol's.
  "error-text": some(16, () => "error: cannot open file"),
  "half-a-line": some(16, (t) => t.slice(0, t.length >> 1) || undefined),
  "line-missing": (lines) => lines.slice(0, -1),
  "line-extra": (lines) => [...lines, ...lines.slice(-1)],
  "debug-line": (lines) => ["debug: 1", ...lines],
  "lines-swapped": (lines) => {
    const tails = lines.map((l) => split(l)[1])
    const at = tails.findIndex((t, i) => i + 1 < tails.length && t !== tails[i + 1] && !lines[i]!.includes(" load ") && !lines[i + 1]!.includes(" load "))
    return at < 0 ? lines : lines.map((l, i) => (i === at ? split(l)[0] + tails[at + 1] : i === at + 1 ? split(l)[0] + tails[at] : l))
  },
}

/** Ends of the process, when a case for it is among the cases. */
const RARE = 64
const hit = (cases: readonly string[]) => cases.some((c) => oneIn(RARE, c))
const MANY = 40
const ENDS: Readonly<Record<string, { readonly when: (cases: readonly string[]) => boolean; readonly end: () => void }>> = {
  "exits-1": { when: hit, end: () => process.exit(1) },
  killed: { when: hit, end: () => process.kill(process.pid, "SIGKILL") },
  hangs: { when: hit, end: () => void setInterval(() => {}, 1 << 30) },
  "exits-1-in-a-batch": { when: (l) => l.length > MANY, end: () => process.exit(1) },
}
/** Everything printed, and then an exit that says it failed. */
const LATE = "exits-1-after-its-answers"

export const FAULTS: readonly string[] = [...Object.keys(OUTPUT), ...Object.keys(ENDS), LATE]

function main([fault, program, ...args]: readonly string[]): void {
  if (!FAULTS.includes(fault!)) throw new Error(`unknown fault ${fault} (${FAULTS.join(", ")})`)
  const p = spawnSync(program!, args, { encoding: "utf8", maxBuffer: 1 << 30, stdio: ["inherit", "pipe", "inherit"] })
  if (p.status !== 0) throw new Error(`the real runner failed: ${p.error ?? p.signal ?? p.status}`)
  const got = lines(p.stdout), cases = casesOf(args, got)
  /** Says that the fault was made, for a table that tells "missed" from "never made". */
  const made = () => process.env.HAUS_FUZZ_BROKEN_LOG && appendFileSync(process.env.HAUS_FUZZ_BROKEN_LOG, "1")
  const end = ENDS[fault!]
  if (end?.when(cases)) {
    made()
    return end.end()
  }
  const out = OUTPUT[fault!]?.(got, cases) ?? got
  if (out.length !== got.length || out.some((l, i) => l !== got[i])) made()
  process.stdout.write(out.map((l) => l + "\n").join(""), () => {
    if (fault !== LATE) return
    made()
    process.exit(1)
  })
}

if (import.meta.main) main(process.argv.slice(2))
