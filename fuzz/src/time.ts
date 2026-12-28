/**
 * Differential testing of the std/time checkers: generated strings through
 * the Lean model (spec/lean/Haus/Time) and the TypeScript, Rust, Roc,
 * Python, Go, Swift and JVM checkers, reporting where they disagree. See ../README.md.
 *
 *   node fuzz/src/time.ts [--count N] [--seed S] [--out DIR] [--runners lean,go,…] [--lean PATH]
 *
 * `--lean PATH`: the haus-ref binary (default spec/lean/.lake/build/bin/haus-ref), e.g. the
 * main checkout's from a worktree without a Lean build.
 * `rules-rust` is haus-fmt-schema's rule language checking the suite's std/time schema
 * (test-suite/rules/schemas/std-time.schema.haus).
 */
import { writeFileSync } from "node:fs"
import { join } from "node:path"
import { parseArgs } from "node:util"
import { checkStdTime, STD_TIME_TYPES } from "../../typescript/packages/haus/dist/index.js"
import { claimFolder } from "./folder.ts"
import { Rng } from "./generate.ts"
import { runProgram, timeoutFor } from "./spawn.ts"
import { mayShrink, noteFinding } from "./shrink-time.ts"
import { type Case, generate } from "./time-gen.ts"

const { values: args } = parseArgs({
  options: {
    count: { type: "string", default: "20000" },
    seed: { type: "string", default: String(Date.now() % 1_000_000) },
    out: { type: "string", default: "fuzz/.out/time" },
    runners: { type: "string" }, // a subset, lean first; default: all
    lean: { type: "string" }, // the haus-ref binary, if not this checkout's
  },
})
const count = Number(args.count)
const seed = Number(args.seed)
const out = args.out!
const root = new URL("../..", import.meta.url).pathname

// ── running ──────────────────────────────────────────────────

type Outcome = "ok" | "no" | string

const hex = (s: string) => Buffer.from(s, "utf8").toString("hex")

/** A runner that is a separate program: `program [...args] FILE`, one line per case. */
function external(program: string, args: readonly string[] = []): (file: string, cases: readonly Case[]) => Outcome[] {
  return (file, cases) => {
    const p = runProgram(program, program, [...args, file], timeoutFor(cases.length))
    if (p.status !== 0) return cases.map(() => `CRASH: ${(p.stderr || String(p.signal)).trim().split("\n")[0]}`)
    const lines = p.stdout.split("\n").filter((l) => l !== "")
    if (lines.length !== cases.length) throw new Error(`${program}: ${lines.length} results for ${cases.length} cases`)
    return lines
  }
}

const ALL_RUNNERS: ReadonlyArray<{ readonly name: string; run(file: string, cases: readonly Case[]): Outcome[] }> = [
  { name: "lean", run: external(args.lean ?? join(root, "spec/lean/.lake/build/bin/haus-ref"), ["--time-batch"]) },
  { name: "typescript", run: (_f, cases) => cases.map((c) => (checkStdTime(c.type, c.text) === undefined ? "ok" : "no")) },
  { name: "rust", run: external(join(root, "rust/target/release/examples/time_runner")) },
  { name: "roc", run: external(join(root, "fuzz/.build/roc-time-runner")) },
  { name: "python", run: external(join(root, "python/.venv/bin/python"), [join(root, "python/fuzz/time_runner.py")]) },
  { name: "go", run: external(join(root, "fuzz/.build/go-runner"), ["--time"]) },
  { name: "swift", run: external(join(root, "fuzz/.build/swift-runner"), ["--time"]) },
  { name: "jvm", run: external(join(root, "fuzz/.build/jvm-runner/bin/jvm-runner"), ["--time"]) },
  { name: "zig", run: external(join(root, "zig/zig-out/bin/zig-runner"), ["--time"]) },
  // haus-fmt-schema's rule language with the suite's std/time schema:
  // cargo build --release --manifest-path rust/Cargo.toml -p haus-fmt-schema --example rule_runner
  {
    name: "rules-rust",
    run: external(join(root, "rust/target/release/examples/rule_runner"), ["--time", join(root, "test-suite/rules/schemas/std-time.schema.haus")]),
  },
]
const wanted = args.runners?.split(",") ?? ALL_RUNNERS.map((r) => r.name)
if (wanted[0] !== "lean") throw new Error("--runners must start with lean, the reference")
const runners = wanted.map((name) => {
  const r = ALL_RUNNERS.find((r) => r.name === name)
  if (!r) throw new Error(`unknown runner ${name} (${ALL_RUNNERS.map((r) => r.name).join(", ")})`)
  return r
})

/** results[case][runner] */
function runAll(cases: readonly Case[]): Outcome[][] {
  claimFolder(out)
  const file = join(out, "cases.txt")
  writeFileSync(file, cases.map((c) => `${c.type} ${hex(c.text)}\n`).join(""))
  const byRunner = runners.map((r) => r.run(file, cases))
  return cases.map((_, i) => byRunner.map((rs) => rs[i]!))
}

const disagrees = (rs: readonly Outcome[]) => new Set(rs).size > 1

/** The shortest text that still disagrees, by removing ever smaller slices. */
function shrink(c: Case): Case {
  let best = [...c.text]
  let size = Math.max(1, best.length >> 1)
  while (best.length > 0 && mayShrink()) {
    const candidates: Case[] = []
    for (let at = 0; at < best.length; at += size) {
      candidates.push({ type: c.type, text: [...best.slice(0, at), ...best.slice(at + size)].join("") })
    }
    const i = runAll(candidates).findIndex(disagrees)
    if (i >= 0) best = [...candidates[i]!.text]
    else if (size > 1) size >>= 1
    else break
  }
  return { type: c.type, text: best.join("") }
}

// ── run ──────────────────────────────────────────────────────

const BATCH = 500_000
const rng = new Rng(seed)
console.log(`seed ${seed}: ${count} std/time cases through ${runners.map((r) => r.name).join(", ")}`)
const accepted = new Map(STD_TIME_TYPES.map((t) => [t, 0]))
const total = new Map(STD_TIME_TYPES.map((t) => [t, 0]))
const found = new Map<string, Outcome[]>()
const MAX_SHRUNK = 10
let shrunk = 0
let unshrunk = 0
for (let done = 0; done < count; done += BATCH) {
  const cases = Array.from({ length: Math.min(BATCH, count - done) }, () => generate(rng))
  runAll(cases).forEach((rs, i) => {
    const c = cases[i]!
    total.set(c.type, total.get(c.type)! + 1)
    if (rs[0] === "ok") accepted.set(c.type, accepted.get(c.type)! + 1)
    if (!disagrees(rs)) return
    // A few shrunk examples are enough; the rest are counted (a binding wrong
    // on a common input would otherwise keep the run busy for hours).
    if (shrunk >= MAX_SHRUNK) return void unshrunk++
    shrunk++
    console.error(`disagreement on ${c.type}(${JSON.stringify(c.text)}); shrinking`)
    noteFinding(`${c.type} ${c.text}`)
    const small = shrink(c)
    const key = `${small.type}(${JSON.stringify(small.text)})`
    if (!found.has(key)) found.set(key, runAll([small])[0]!)
  })
}
const sum = (m: Map<string, number>) => [...m.values()].reduce((a, b) => a + b, 0)
console.log(`${sum(accepted)} accepted, ${count - sum(accepted)} rejected (by lean)`)
for (const type of STD_TIME_TYPES) console.log(`  ${type.padEnd(14)} ${accepted.get(type)} accepted of ${total.get(type)}`)

if (found.size === 0) console.log("no disagreements")
if (unshrunk > 0) console.log(`${unshrunk} more disagreements, not shrunk (only the first ${MAX_SHRUNK} are)`)
for (const [key, rs] of found) {
  console.log(`\nDISAGREEMENT (shrunk): ${key}\n${rs.map((o, i) => `  ${runners[i]!.name.padEnd(10)} ${o}`).join("\n")}`)
}
writeFileSync(join(out, "failures.txt"), [...found.keys()].join("\n") + "\n")
process.exitCode = found.size ? 1 : 0
