/**
 * Does the fuzzer work? Every mode with a runner broken on purpose, in every
 * way of broken.ts: a table of the faults it caught, and those it missed.
 * A mode with the same runner unbroken must find nothing.
 *
 *   node fuzz/src/broken-table.ts [--modes A,B] [--faults A,B] [--count N] [--seed S] [--jobs N] [--out DIR]
 *
 * Exits 1 when a fault is missed that isn't in OPEN, or when one in OPEN is
 * caught (then take it out). Needs Lean, and the Go runners (Python's for `strings`).
 */
import { spawn } from "node:child_process"
import { existsSync, mkdirSync, rmSync, writeFileSync } from "node:fs"
import { join } from "node:path"
import { parseArgs } from "node:util"
import { FAULTS } from "./broken.ts"

interface Mode {
  readonly args: readonly string[]
  /** What the command line of the runner to break has in it. */
  readonly victim: string
  /** How a finding names that runner. */
  readonly name: string
  readonly count?: number
}

const main = (flag: string, runners: string): Mode => ({ args: ["main.ts", ...(flag ? [`--${flag}`] : []), "--runners", runners], victim: "go-runner", name: "go" })
const next = (mode: string, ...flags: readonly string[]): Mode => ({ args: ["../next/src/main.ts", mode, ...flags, "--runners", "go"], victim: "go-runner", name: "go" })
const brokenLean = (mode: Mode): Mode => ({ ...mode, victim: "haus-ref", name: "lean" })
/** The modes of rules have runners of their own. */
const rules = (mode: string, ...flags: readonly string[]): Mode => ({ ...next(mode, ...flags), victim: "go-rule-runner" })
const brokenRulesLean = (mode: Mode): Mode => ({ ...mode, victim: "haus-rulelang", name: "lean" })
const MODES: Readonly<Record<string, Mode>> = {
  // Without its list of short texts: a runner that crashes on some of them is run again for each.
  parser: { args: ["main.ts", "--no-list", "--runners", "lean,go"], victim: "go-runner", name: "go" },
  canonical: main("canonical", "lean,go"),
  schema: main("schema", "lean,go"),
  json: main("json", "lean,go"),
  "schema-check": main("schema-check", "lean,go"),
  "all-errors": main("all-errors", "typescript,go"),
  format: { ...main("format", "go"), count: 100 },
  build: main("build", "lean,typescript,go"),
  imports: main("imports", "typescript,go"),
  strings: { args: ["main.ts", "--strings", "--runners", "typescript,python"], victim: "api_runner.py", name: "python" },
  time: { args: ["time.ts", "--runners", "lean,go"], victim: "go-runner", name: "go" },
  // The new fuzzer (../next), with Go's runner broken, and then with Lean, which must be caught too.
  "next-time": next("time"),
  "next-parser": next("parser", "--no-list"),
  "next-streams": next("streams", "--no-list"),
  "next-canonical": next("canonical"),
  "next-format": { ...next("format"), count: 100 },
  "next-format-lean": { ...brokenLean(next("format")), count: 100 },
  "next-schema-files": next("schema-files"),
  "next-schema-files-lean": brokenLean(next("schema-files")),
  "next-schema-lists": next("schema-lists"),
  "next-schema-lists-lean": brokenLean(next("schema-lists")),
  "next-rules": rules("rules", "--batch", "60"),
  "next-rules-lean": brokenRulesLean(rules("rules", "--batch", "60")),
  "next-rule-files": { ...rules("rule-files"), count: 60 },
  "next-rule-files-lean": { ...brokenRulesLean(rules("rule-files")), count: 60 },
  // Small batches: a spoilt runner has 5 s for each.
  "next-rule-lists": { ...rules("rule-lists", "--batch", "100"), count: 60 },
  "next-rule-lists-lean": { ...brokenRulesLean(rules("rule-lists", "--batch", "100")), count: 60 },
  "next-hostile": { ...rules("hostile", "--batch", "1"), count: 25 },
  "next-hostile-lean": { ...brokenRulesLean(rules("hostile", "--batch", "1")), count: 25 },
  "next-limits": next("limits", "--no-list"),
  "next-limits-lean": brokenLean(next("limits", "--no-list")),
  "next-parser-lean": brokenLean(next("parser", "--no-list")),
  "next-streams-lean": brokenLean(next("streams", "--no-list")),
  "next-canonical-lean": brokenLean(next("canonical")),
  // Without their complete lists, as above; the old modes of the same names say what is caught without them.
  "next-schema": next("schema", "--no-list"),
  "next-json": next("json", "--no-list"),
  "next-all-errors": next("all-errors", "--no-list"),
  "next-schema-lean": brokenLean(next("schema", "--no-list")),
  "next-json-lean": brokenLean(next("json", "--no-list")),
  "next-all-errors-lean": brokenLean(next("all-errors", "--no-list")),
  rules: { args: ["rules.ts", "--runners", "lean,go"], victim: "go-rule-runner", name: "go" },
  "rule-diff": { args: ["rule-diff.ts", "--runners", "go", "--no-ref", "--no-list", "--hostile-share", "0"], victim: "go-rule-runner", name: "go", count: 60 },
  // The complete lists by themselves: no random files.
  "rule-list": { args: ["rule-diff.ts", "--runners", "go", "--no-ref"], victim: "go-rule-runner", name: "go", count: 0 },
  limits: { args: ["limits.ts", "--runners", "lean,go"], victim: "go-runner", name: "go" },
}

/** Faults a mode misses today, and why: `MODE FAULT`. */
const OPEN: ReadonlySet<string> = new Set([
  // The place of an error in a schema file is informative (spec §8).
  "schema-check wrong-place", "next-schema-files wrong-place", "next-schema-lists wrong-place",
  // It isn't asked for values: Lean's decoder prints one after `ok`, which the mode doesn't use.
  "next-all-errors-lean wrong-value",
])

const { values: args } = parseArgs({
  options: {
    modes: { type: "string", default: Object.keys(MODES).join(",") },
    faults: { type: "string", default: ["none", ...FAULTS].join(",") },
    count: { type: "string", default: "300" },
    seed: { type: "string", default: "7" },
    jobs: { type: "string", default: "4" },
    out: { type: "string", default: "fuzz/.out/broken" },
  },
})
const here = new URL(".", import.meta.url).pathname

type Verdict = "caught" | "missed" | "not made" | "unnamed" | "clean" | "FALSE ALARM"

/** One run of a mode with a fault. "unnamed": it failed without a word about the broken runner. */
function attempt(mode: string, fault: string): Promise<Verdict> {
  const m = MODES[mode]!
  const dir = join(args.out!, `${mode}-${fault}`), log = join(args.out!, `${mode}-${fault}.made`)
  mkdirSync(args.out!, { recursive: true })
  rmSync(log, { force: true })
  // Python without its native core, which may be missing or old here.
  const env = { ...process.env, HAUS_PURE: "1", HAUS_FUZZ_SHRINK_SECONDS: "2", ...(fault === "none" ? {} : { HAUS_FUZZ_BROKEN: `${fault} ${m.victim}`, HAUS_FUZZ_BROKEN_LOG: log }) }
  const [file, ...rest] = m.args
  const p = spawn(process.execPath, [join(here, file!), ...rest, "--count", String(m.count ?? args.count), "--seed", args.seed!, "--out", dir], { env, stdio: ["ignore", "pipe", "pipe"] })
  let said = ""
  for (const s of [p.stdout, p.stderr]) s.setEncoding("utf8").on("data", (x: string) => (said += x))
  return new Promise((done) =>
    p.on("close", (status) => {
      writeFileSync(`${dir}.log`, said)
      if (fault === "none") return done(status === 0 ? "clean" : "FALSE ALARM")
      if (!existsSync(log)) return done("not made")
      // The first line lists the runners, and the new fuzzer's report says what each was compared on.
      const named = said.split("\n").some((l) => !/^(?:seed \d+|compared: |\d+ accepted)/.test(l) && new RegExp(`\\b${m.name}(?:-|\\b)`).test(l))
      done(status === 0 ? "missed" : named ? "caught" : "unnamed")
    }))
}

const [modes, faults] = [args.modes!.split(","), args.faults!.split(",")]
for (const m of modes) if (!(m in MODES)) throw new Error(`unknown mode ${m} (${Object.keys(MODES).join(", ")})`)
const todo = faults.flatMap((fault) => modes.map((mode) => ({ mode, fault })))
const verdicts = new Map<string, Verdict>()
await Promise.all(Array.from({ length: Number(args.jobs) }, async () => {
  for (let next = todo.shift(); next; next = todo.shift()) verdicts.set(`${next.mode} ${next.fault}`, await attempt(next.mode, next.fault))
}))

const SHORT: Readonly<Record<Verdict, string>> = { caught: "yes", missed: "MISSED", "not made": "-", unnamed: "UNNAMED", clean: "clean", "FALSE ALARM": "ALARM" }
const rows = [["", ...modes], ...faults.map((f) => [f, ...modes.map((m) => SHORT[verdicts.get(`${m} ${f}`)!] + (OPEN.has(`${m} ${f}`) ? " (open)" : ""))])]
const widths = rows[0]!.map((_, i) => Math.max(...rows.map((r) => r[i]!.length)))
console.log(rows.map((r) => r.map((c, i) => c.padEnd(widths[i]!)).join("  ").trimEnd()).join("\n"))
const bad = [...verdicts].filter(([k, v]) => (OPEN.has(k) ? v === "caught" : v === "missed" || v === "unnamed" || v === "FALSE ALARM"))
console.log(bad.length === 0 ? "\nevery fault that was made was caught" : `\n${bad.length} to look at (the logs are in ${args.out}): ${bad.map(([k, v]) => `${k}: ${v}`).join("; ")}`)
process.exitCode = bad.length === 0 ? 0 : 1
