/**
 * Differential testing of the official schemas' rules (spec/packages.md §6,
 * spec/rules.md): generated values and near misses of @haus-fmt/money,
 * @haus-fmt/geo, @haus-fmt/net and std/uuid, decoded as whole values (test-suite/rules/formats.md, Appendix A,
 * `=TYPE HEX`) with their schemas (test-suite/rules/schemas/, byte for byte
 * the live files), and of fuzz/rules/costly.schema.haus, by every rule-language runner, compared line by line:
 * verdict, place and message, or the error code. The first runner is the one
 * the others are compared with (Lean's model, when it is given). See
 * ../README.md, "Rules".
 *
 *   node fuzz/src/rules.ts [--count N] [--seed S] [--schemas money,geo,net,std-uuid,costly] [--runners lean,rust,…] [--out DIR]
 *
 * `--count` is the number of cases for each schema. The runners are those of
 * rule-diff.ts (rule-runners.ts), with TypeScript's always.
 */
import { mkdirSync, readFileSync, writeFileSync } from "node:fs"
import { join } from "node:path"
import { parseArgs } from "node:util"
import { claimFolder } from "./folder.ts"
import { Rng } from "./generate.ts"
import { RULE_RUNNERS, strayLine } from "./rule-runners.ts"
import { type Case, generate, type Suite, SUITES } from "./rules-gen.ts"
import { runProgram, timeoutFor } from "./spawn.ts"
import { saysStepBudget } from "./step-budget.ts"

const { values: args } = parseArgs({
  options: {
    count: { type: "string", default: "5000" },
    seed: { type: "string", default: String(Date.now() % 1_000_000) },
    schemas: { type: "string" },
    runners: { type: "string" },
    out: { type: "string", default: "fuzz/.out/rules" },
  },
})
const count = Number(args.count)
const seed = Number(args.seed)
const out = args.out!
const root = new URL("../..", import.meta.url).pathname

// ── running ──────────────────────────────────────────────────

const runners = [
  { name: "ts", command: ["node", join(root, "fuzz/src/rule-runner-ts.ts")] },
  ...(args.runners?.split(",") ?? []).map((name) => {
    const command = RULE_RUNNERS[name]
    if (command === undefined) throw new Error(`unknown runner ${name}; --runners knows ${Object.keys(RULE_RUNNERS).join(", ")}`)
    return { name, command: command(root) }
  }),
]
// Lean's model first, when given: the others are compared with it.
runners.sort((a, b) => Number(b.name === "lean") - Number(a.name === "lean"))

const hex = (s: string) => Buffer.from(s, "utf8").toString("hex")
/** Cases per batch file: each file of a batch is the schema again with its share of the cases. */
const PER_FILE = 1000

/**
 * Each runner's verdict for each case (test-suite/rules/formats.md, Appendix A: `ok`, `no HEX`, `at PATH HEX`, `err CODE`), the
 * schema in every file of the batch. A runner that leaves a case without a line (it crashed) has `crash` there.
 */
function runAll(s: Suite, schema: string, cases: readonly Case[]): string[][] {
  const dir = join(out, `batch-${s.name}`)
  mkdirSync(dir, { recursive: true })
  const files = Math.ceil(cases.length / PER_FILE)
  const key = (n: number) => String(n).padStart(5, "0")
  for (let n = 0; n < files; n++) {
    writeFileSync(join(dir, `${key(n)}.rules`), schema)
    writeFileSync(join(dir, `${key(n)}.cases`), cases.slice(n * PER_FILE, (n + 1) * PER_FILE).map((c) => `=${c.type} ${hex(c.text)}\n`).join(""))
  }
  const byRunner = runners.map((r) => {
    const p = runProgram(r.name, r.command[0]!, [...r.command.slice(1), dir, String(files)], timeoutFor(cases.length))
    const printed = (p.stdout ?? "").split("\n").filter((l) => l !== "")
    const stray = p.status === 0 ? strayLine(printed) : undefined
    if (stray !== undefined) throw new Error(`${r.name} on ${s.name}: ${stray}`)
    const verdicts = new Map<string, string>()
    for (const line of printed) {
      const m = /^(\d{5}) (\d+) (.*)$/.exec(line)
      if (m) verdicts.set(`${Number(m[1]) * PER_FILE + Number(m[2])}`, saysStepBudget(line) ? "crash (step-budget)" : m[3]!)
      else if (/^\d{5} load err /.test(line)) throw new Error(`${r.name}: the schema ${s.name} doesn't load: ${line}`)
    }
    if (p.status !== 0 && verdicts.size === cases.length) throw new Error(`${r.name} on ${s.name}: every case answered, but ${p.signal ?? `exit ${p.status}`}`)
    return cases.map((_, i) => verdicts.get(String(i)) ?? `crash${p.signal ? ` (${p.signal})` : p.status ? ` (exit ${p.status})` : ""}`)
  })
  return cases.map((_, i) => byRunner.map((vs) => vs[i]!))
}

// ── comparing ────────────────────────────────────────────────

/** The pattern of a case's disagreements with the first runner: which runners, and what they said. Empty when all agree, and none crashed. */
const pattern = (vs: readonly string[]) =>
  vs[0]!.startsWith("crash") ? `${runners[0]!.name}: ${vs[0]}` : vs.slice(1).flatMap((v, i) => (v === vs[0] ? [] : [`${runners[i + 1]!.name}: ${v.split(" ").slice(0, 2).join(" ")}`])).join("; ")

/** A verdict for people: the message as text. */
const show = (v: string) => v.replace(/^(no|at \S+) ([0-9a-f]+)$/, (_, head: string, h: string) => `${head} ${JSON.stringify(Buffer.from(h, "hex").toString("utf8"))}`)

// ── run ──────────────────────────────────────────────────────

const BATCH = 50_000
claimFolder(out)
const KEPT_PER_PATTERN = 3
const suites = SUITES.filter((s) => !args.schemas || args.schemas.split(",").includes(s.name))
console.log(`seed ${seed}: ${count} cases per schema (${suites.map((s) => s.name).join(", ")}) through ${runners.map((r) => r.name).join(", ")}`)
const found: { readonly suite: Suite; readonly case: Case; readonly pattern: string; readonly verdicts: readonly string[] }[] = []
const keptPerPattern = new Map<string, number>()
for (const s of suites) {
  const schema = readFileSync(join(root, s.folder, `${s.name}.schema.haus`), "utf8")
  const rng = new Rng(seed * 31 + s.name.length)
  const stats = new Map(s.types.map((t) => [t, { ok: 0, no: 0, at: 0, err: 0 }]))
  for (let done = 0; done < count; done += BATCH) {
    const cases = Array.from({ length: Math.min(BATCH, count - done) }, () => generate(rng, s))
    runAll(s, schema, cases).forEach((vs, i) => {
      const c = cases[i]!
      const kind = vs[0]!.split(" ")[0] as "ok" | "no" | "at" | "err"
      const st = stats.get(c.type)!
      if (kind in st) st[kind]++
      const want = pattern(vs)
      if (want === "") return
      const n = keptPerPattern.get(want) ?? 0
      if (n >= KEPT_PER_PATTERN) return
      keptPerPattern.set(want, n + 1)
      found.push({ suite: s, case: c, pattern: want, verdicts: vs })
    })
  }
  console.log(`${s.name}:`)
  for (const [t, st] of stats) console.log(`  ${t.padEnd(9)} ${st.ok} accepted, ${st.no} rejected by its rule, ${st.at} by a part's, ${st.err} by the schema or the syntax (by ${runners[0]!.name})`)
}

const report = found.map((f) => `${f.suite.name} =${f.case.type} ${JSON.stringify(f.case.text)}\n  ${f.pattern}\n${f.verdicts.map((v, i) => `  ${runners[i]!.name.padEnd(8)} ${show(v)}`).join("\n")}\n`)
console.log(found.length === 0 ? "no disagreements" : `\n${report.join("\n")}`)
writeFileSync(join(out, "failures.txt"), report.join("\n"))
process.exitCode = found.length ? 1 : 0
