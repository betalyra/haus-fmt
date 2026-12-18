// Runs the rules conformance suite against a batch runner (spec/rules.md,
// Appendix A) and compares its output with the expected output, line by line.
//
//   node test-suite/rules/check.ts [--keep] [NAME…] -- RUNNER-COMMAND…
//
// NAME picks files of cases/ (std-time, or cases/std-time.batch); without one,
// every file runs. --keep keeps the batch directories and prints where they
// are. Each file runs as one batch: RUNNER-COMMAND… DIR N. The format of the
// files is in README.md. Plain Node, no dependencies; exits 1 on any failure.
//
// Before the cases, it checks that the copies in schemas/ are byte for byte
// the live schemas they copy (README.md, "The official schemas").

import { mkdtempSync, readFileSync, readdirSync, rmdirSync, unlinkSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { basename, dirname, join } from "node:path"
import { spawnSync } from "node:child_process"
import { fileURLToPath } from "node:url"

const suite = dirname(fileURLToPath(import.meta.url))
const casesDir = join(suite, "cases")
const maxShown = 20

/** The copies in schemas/ and the live files they copy, relative to the repository. */
const copies: [string, string][] = [
  ["schemas/std-time.schema.haus", "spec/std/time.schema.haus"],
  ["schemas/std-uuid.schema.haus", "spec/std/uuid.schema.haus"],
  ["schemas/money.schema.haus", "extensions/money/schema.haus"],
  ["schemas/geo.schema.haus", "extensions/geo/schema.haus"],
  ["schemas/net.schema.haus", "extensions/net/schema.haus"],
]

/** The copies that differ from their live files, each with a message. */
function staleCopies(): string[] {
  const repo = join(suite, "../..")
  return copies.flatMap(([copy, live]) =>
    readFileSync(join(suite, copy)).equals(readFileSync(join(repo, live)))
      ? []
      : [`test-suite/rules/${copy} differs from ${live}: copy the live file over it`],
  )
}

type Part = "rules" | "cases" | "expected"

type Section = {
  kind: string // rules, rules-file or rules-hex
  arg: string // the title, or the path of a rules-file
  line: number // the marker's line in the file
  rules: string[]
  cases: string[]
  expected: string[]
  seen: Part[]
}

/** A broken suite file or command line: stops the run (exit status 2). */
class SuiteError extends Error {}

function fail(message: string): never {
  throw new SuiteError(message)
}

function key(k: number): string {
  return String(k).padStart(5, "0")
}

/** The sections of a .batch file; text before the first marker is a comment. */
function parse(file: string): Section[] {
  const lines = readFileSync(file, "utf8").split(/\r?\n/)
  const sections: Section[] = []
  let part: Part = "rules"
  lines.forEach((text, i) => {
    const where = `${basename(file)}:${i + 1}`
    if (text.startsWith("=== ")) {
      const words = text.slice(4).split(" ")
      const kind = words[0]
      if (kind === "rules" || kind === "rules-file" || kind === "rules-hex") {
        sections.push({ kind, arg: words.slice(1).join(" "), line: i + 1, rules: [], cases: [], expected: [], seen: ["rules"] })
        part = "rules"
      } else if (kind === "cases" || kind === "expected") {
        const s = sections[sections.length - 1]
        if (s === undefined) fail(`${where}: ${text} before any rules`)
        if (s.seen.includes(kind) || s.seen.includes("expected")) fail(`${where}: ${text} out of place`)
        s.seen.push(kind)
        part = kind
      } else {
        fail(`${where}: unknown marker: ${text}`)
      }
    } else if (sections.length > 0) {
      sections[sections.length - 1][part].push(text)
    }
  })
  sections.forEach((s, k) => {
    const where = `${basename(file)}:${s.line}`
    if (s.expected.filter((l) => l.trim() !== "").length === 0) fail(`${where}: no expected output`)
    for (const l of s.expected) {
      if (l.trim() !== "" && l.split(" ")[0] !== key(k)) fail(`${where}: expected line of another batch: ${l}`)
    }
  })
  return sections
}

/** Lines joined with line breaks, trailing blank lines left out. */
function body(lines: string[]): string {
  let end = lines.length
  while (end > 0 && lines[end - 1].trim() === "") end--
  return lines.slice(0, end).map((l) => l + "\n").join("")
}

function rulesBytes(file: string, s: Section): Buffer {
  if (s.kind === "rules") return Buffer.from(body(s.rules), "utf8")
  if (s.kind === "rules-file") return readFileSync(join(suite, s.arg))
  const hex = s.rules.join("").replace(/\s+/g, "")
  if (!/^([0-9a-f]{2})*$/.test(hex)) fail(`${basename(file)}:${s.line}: bad hex in rules-hex`)
  return Buffer.from(hex, "hex")
}

/** `00003 1 no 6d…` and `00003 1 at $[1] 6d…` with the message decoded, for people. */
function show(line: string | undefined): string {
  if (line === undefined) return "(nothing)"
  const w = line.split(" ")
  const message = (w.length === 4 && w[2] === "no") || (w.length === 5 && w[2] === "at") ? w[w.length - 1] : undefined
  if (message !== undefined && /^([0-9a-f]{2})*$/.test(message)) {
    return `${line}   "${Buffer.from(message, "hex").toString("utf8")}"`
  }
  return line.length > 200 ? line.slice(0, 200) + "…" : line
}

type Result = { sections: number; failed: number; lines: number; badLines: number; problems: number }

function runFile(file: string, runner: string[], keep: boolean): Result {
  const name = basename(file)
  const sections = parse(file)
  const dir = mkdtempSync(join(tmpdir(), "haus-rules-"))
  const written: string[] = []
  sections.forEach((s, k) => {
    const rules = join(dir, `${key(k)}.rules`)
    const cases = join(dir, `${key(k)}.cases`)
    writeFileSync(rules, rulesBytes(file, s))
    writeFileSync(cases, body(s.cases), "utf8")
    written.push(rules, cases)
  })

  const run = spawnSync(runner[0], [...runner.slice(1), dir, String(sections.length)], {
    encoding: "utf8",
    maxBuffer: 1 << 30,
    timeout: 600_000,
  })
  if (keep) console.log(`${name}: batch directory ${dir}`)
  else {
    written.forEach((f) => unlinkSync(f))
    rmdirSync(dir)
  }

  let problems = 0
  if (run.error !== undefined) {
    console.log(`${name}: the runner did not run: ${run.error.message}`)
    problems++
  } else if (run.status !== 0) {
    console.log(`${name}: the runner exited with status ${run.status ?? run.signal}`)
    if (run.stderr.trim() !== "") console.log(run.stderr.trim().split("\n").slice(0, 5).map((l) => "  " + l).join("\n"))
    problems++
  }

  // The runner's lines, by batch number.
  const got = new Map<string, string[]>()
  for (const line of (run.stdout ?? "").split(/\r?\n/)) {
    if (line === "") continue
    const k = line.split(" ")[0]
    if (!got.has(k)) got.set(k, [])
    got.get(k)!.push(line)
  }
  for (const k of got.keys()) {
    if (!/^\d{5}$/.test(k) || Number(k) >= sections.length) {
      console.log(`${name}: output of no batch: ${show(got.get(k)![0])}`)
      problems++
    }
  }

  let failed = 0
  let lines = 0
  let badLines = 0
  sections.forEach((s, k) => {
    const want = s.expected.filter((l) => l.trim() !== "")
    const have = got.get(key(k)) ?? []
    lines += want.length
    const n = Math.max(want.length, have.length)
    const diffs: number[] = []
    for (let i = 0; i < n; i++) if (want[i] !== have[i]) diffs.push(i)
    if (diffs.length === 0) return
    failed++
    badLines += diffs.filter((i) => i < want.length).length
    console.log(`FAIL ${name} [${k}] ${s.arg} (line ${s.line})`)
    for (const i of diffs.slice(0, maxShown)) {
      console.log(`  want ${show(want[i])}`)
      console.log(`  got  ${show(have[i])}`)
    }
    if (diffs.length > maxShown) console.log(`  … and ${diffs.length - maxShown} more lines`)
  })
  const status = failed === 0 && problems === 0 ? "ok" : `${failed} of ${sections.length} sections failed`
  console.log(`${name}: ${sections.length} sections, ${status}`)
  return { sections: sections.length, failed, lines, badLines, problems }
}

function main(): void {
  const args = process.argv.slice(2)
  const dash = args.indexOf("--")
  if (dash < 0 || dash === args.length - 1) fail("usage: node test-suite/rules/check.ts [--keep] [NAME…] -- RUNNER-COMMAND…")
  const runner = args.slice(dash + 1)
  const options = args.slice(0, dash)
  const keep = options.includes("--keep")
  const names = options.filter((a) => a !== "--keep")

  const all = readdirSync(casesDir).filter((f) => f.endsWith(".batch")).sort()
  const files = names.length === 0 ? all : names.map((n) => {
    const f = basename(n).replace(/\.batch$/, "") + ".batch"
    if (!all.includes(f)) fail(`no file cases/${f}`)
    return f
  })

  const stale = staleCopies()
  stale.forEach((m) => console.log(m))
  const total: Result = { sections: 0, failed: 0, lines: 0, badLines: 0, problems: 0 }
  for (const f of files) {
    const r = runFile(join(casesDir, f), runner, keep)
    total.sections += r.sections
    total.failed += r.failed
    total.lines += r.lines
    total.badLines += r.badLines
    total.problems += r.problems
  }
  console.log(
    `\n${files.length} files, ${total.sections} sections: ${total.failed} failed` +
      ` (${total.badLines} of ${total.lines} expected lines differ)` +
      (total.problems > 0 ? `, ${total.problems} runner problems` : "") +
      (stale.length > 0 ? `, ${stale.length} stale copies in schemas/` : ""),
  )
  // exitCode, not exit(): exit() can cut off output still going to a pipe.
  process.exitCode = total.failed === 0 && total.problems === 0 && stale.length === 0 ? 0 : 1
}

try {
  main()
} catch (e) {
  if (!(e instanceof SuiteError)) throw e
  console.error(e.message)
  process.exitCode = 2
}
