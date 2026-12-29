/**
 * Differential testing of relative imports on real file trees (spec §13.3,
 * "Resolution", "The root", "Files read"): generated trees of schema files
 * that import each other with `.` and `..`, through nested directories,
 * names spelled in another case or Unicode normalization, symbolic links to
 * files and directories, packages' directories and a `root` option, written
 * into a fresh directory under $TMPDIR. Each binding builds the schema of an
 * entry file; they must agree with each other and with the Lean reference
 * (its resolver on a model of the same tree, `haus-ref --packages-batch`)
 * on the outcome: built, or the error code. Unix only: links need it.
 * See ../README.md, "Relative imports".
 *
 *   node fuzz/src/main.ts --imports [--count N] [--seed S] [--runners lean,typescript,rust,…]
 *
 * A runner reads lines `ENTRY ROOT`, the entry file's absolute path and the
 * build's `root` option (`-` for none), each as hex of its UTF-8, and prints
 * `ok OWN IMPORTED` (the entry file's own type names and those it imports,
 * sorted and joined by `,`, `-` for none) or `err CODE` (spec §17).
 */
import { mkdirSync, mkdtempSync, rmSync, symlinkSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { dirname, join } from "node:path"
import { pathToFileURL } from "node:url"
import { parseArgs } from "node:util"
import { mayShrink, noteFinding } from "./shrink-time.ts"
import { parseSchemaFile, schemaFileAt } from "../../typescript/packages/haus/dist/index.js"
import { nodeFiles } from "../../typescript/packages/haus/dist/node.js"
import { claimFolder } from "./folder.ts"
import { Rng } from "./generate.ts"
import { importCase, type ImportCase, leanCase, smallerImports } from "./imports-gen.ts"
import { external, inProcess, type LineRunner } from "./lines.ts"
import { runProgram, timeoutFor } from "./spawn.ts"
import { saysStepBudget } from "./step-budget.ts"

const root = new URL("../..", import.meta.url).pathname

// ── writing the trees ────────────────────────────────────────

function write(dir: string, c: ImportCase): void {
  mkdirSync(dir, { recursive: true })
  const file = (path: string, text: string) => {
    mkdirSync(dirname(join(dir, path)), { recursive: true })
    writeFileSync(join(dir, path), text)
  }
  for (const e of c.files) {
    if (e.kind === "File") file(e.path, e.text)
    else if (e.kind === "Package") {
      file(`${e.dir}/package.haus`, '{ name: "@acme/p", version: "1.0.0" }')
      file(`${e.dir}/schema.haus`, e.schema)
    }
  }
  for (const e of c.files) {
    if (e.kind !== "Link") continue
    mkdirSync(dirname(join(dir, e.path)), { recursive: true })
    symlinkSync(e.target, join(dir, e.path))
  }
  // The root option may name a directory nothing else made.
  if (c.rootDir !== undefined) mkdirSync(join(dir, c.rootDir), { recursive: true })
}

// ── the runners ──────────────────────────────────────────────

const hex = (s: string) => Buffer.from(s, "utf8").toString("hex")
const unhex = (h: string) => Buffer.from(h, "hex").toString("utf8")

const names = (xs: Iterable<string>) => [...xs].sort().join(",") || "-"

/** The schema file at `path`, read from disk with its imports (`nodeFiles`). */
const readSchemaFile = (path: string, options: Parameters<typeof schemaFileAt>[2]) => schemaFileAt(path, nodeFiles, options)

type Compile = (text: string, options: ReturnType<typeof readSchemaFile>["options"]) => { definitions: readonly { name: string }[]; imported: ReadonlyMap<string, unknown> }

/** The Node resolver's entry file (`readSchemaFile`), and its schema compiled by `compile`. */
const inThisProcess = (name: string, compile: Compile): LineRunner =>
  inProcess(name, (l) => {
    const [entry, rootOpt] = l.split(" ") as [string, string]
    try {
      const { text, options } = readSchemaFile(unhex(entry), { packages: [], folders: [], ...(rootOpt === "-" ? {} : { root: unhex(rootOpt) }) })
      const f = compile(text, options)
      return `ok ${names(f.definitions.map((d) => d.name))} ${names(f.imported.keys())}`
    } catch (e) {
      const code = (e as { code?: unknown }).code
      if (typeof code === "string") return `err ${code}`
      throw e
    }
  })

/** @haus-fmt/effect's schema builder (`compileSchemaFile`, the module behind `Haus.compile`), with the options of TypeScript's Node resolver. */
async function effectRunner(): Promise<LineRunner> {
  const SchemaFile = await import(pathToFileURL(join(root, "typescript/packages/effect/dist/schema-file.js")).href)
  return inThisProcess("effect", (text, options) => SchemaFile.compileSchemaFile(text, options).file)
}

const ALL = ["lean", "typescript", "effect", "rust", "python", "go", "jvm", "zig", "swift"]

async function runner(name: string): Promise<LineRunner> {
  switch (name) {
    case "typescript": return inThisProcess("typescript", parseSchemaFile)
    case "effect": return effectRunner()
    case "rust": return external("rust", join(root, "fuzz/schema-rust/target/release/import_runner"), [])
    case "python": return external("python", join(root, "python/.venv/bin/python"), [join(root, "python/fuzz/api_runner.py"), "--imports"])
    case "go": return external("go", join(root, "fuzz/.build/go-runner"), ["--imports"])
    case "jvm": return external("jvm", join(root, "fuzz/.build/jvm-runner/bin/jvm-runner"), ["--imports"])
    case "zig": return external("zig", join(root, "zig/zig-out/bin/zig-runner"), ["--imports"])
    case "swift": return external("swift", join(root, "fuzz/.build/swift-runner"), ["--imports"])
  }
  // Roc has no schema loader of its own (its types are generated by haus-gen).
  throw new Error(`unknown runner ${name} (${ALL.join(", ")})`)
}

function lean(file: string, cases: readonly ImportCase[]): string[] {
  writeFileSync(file, cases.map(leanCase).join(""))
  const p = runProgram("lean", join(root, "spec/lean/.lake/build/bin/haus-ref"), ["--packages-batch", file], timeoutFor(cases.length))
  const out = (p.stdout ?? "").split("\n").filter((l) => l !== "")
  if (p.status !== 0 || out.length !== cases.length) throw new Error(`lean: exit ${p.status}, ${out.length} lines for ${cases.length}: ${(p.stderr ?? "").slice(0, 300)}`)
  // Lean reports the packages reached; here, where none are, only whether it built.
  return out.map((l) => (l.startsWith("ok ") ? "ok" : l))
}

// ── comparing ────────────────────────────────────────────────

const verdict = (o: string) => (o.startsWith("ok") ? "ok" : o.startsWith("err ") ? o : o.startsWith("crash") ? "crash" : `bad output`)

/** Who disagrees, by verdict (codes only where compared), and the type names of those that built it: empty if none. */
function pattern(names: readonly string[], outs: readonly string[], codes: boolean): string {
  const kinds = new Map<string, string[]>()
  outs.forEach((o, i) => {
    const v = verdict(o)
    const k = !codes && v.startsWith("err ") ? "err" : v
    kinds.set(k, [...(kinds.get(k) ?? []), names[i]!])
  })
  if (kinds.size > 1 || kinds.has("crash")) return [...kinds].map(([k, ns]) => `${ns.join(",")}=${k}`).join(" vs ")
  // The same types, among those that report them (not Lean).
  const types = new Map<string, string[]>()
  outs.forEach((o, i) => {
    if (o.startsWith("ok ")) types.set(o, [...(types.get(o) ?? []), names[i]!])
  })
  return types.size > 1 ? `types differ: ${[...types.values()].map((ns) => ns.join(",")).join(" vs ")}` : ""
}

export async function run(argv: readonly string[]): Promise<number> {
  const { values: args } = parseArgs({
    args: [...argv],
    options: {
      count: { type: "string", default: "2000" },
      seed: { type: "string", default: String(Date.now() % 1_000_000) },
      out: { type: "string", default: "fuzz/.out/imports" },
      runners: { type: "string", default: ALL.join(",") },
      batch: { type: "string", default: "1000" },
      imports: { type: "boolean", default: false }, // from main.ts
    },
  })
  if (process.platform === "win32") {
    console.log("relative imports: skipped on Windows (the trees have symbolic links)")
    return 0
  }
  const count = Number(args.count)
  const seed = Number(args.seed)
  const out = args.out!
  claimFolder(out)
  const wanted = args.runners!.split(",")
  const useLean = wanted.includes("lean")
  const runners: LineRunner[] = []
  for (const n of wanted.filter((n) => n !== "lean")) runners.push(await runner(n))
  const allNames = [...(useLean ? ["lean"] : []), ...runners.map((r) => r.name)]
  // Each run's trees in a directory of their own, deleted when it ends.
  const trees = mkdtempSync(join(process.env.TMPDIR ?? tmpdir(), "haus-imports-"))
  process.on("exit", () => rmSync(trees, { recursive: true, force: true }))
  const file = join(out, "cases.txt")
  let written = 0

  const runAll = (cases: readonly ImportCase[]): string[][] => {
    const lines = cases.map((c) => {
      const dir = join(trees, String(written++))
      write(dir, c)
      return `${hex(join(dir, c.entry))} ${c.rootDir === undefined ? "-" : hex(join(dir, c.rootDir))}`
    })
    const byRunner = [...(useLean ? [lean(join(out, "lean.cases.haus"), cases)] : []), ...runners.map((r) => r.run(file, lines))].map((outs) => outs.map((o) => (saysStepBudget(o) ? `crash ${o}` : o)))
    return cases.map((_, i) => byRunner.map((rs) => rs[i]!))
  }
  const patternOf = (c: ImportCase, rs: readonly string[]) => pattern(allNames, rs, c.suspects <= 1)

  const shrink = (c: ImportCase, want: string): ImportCase => {
    let best = c
    for (let round = 0; round < 40 && mayShrink(); round++) {
      const cands = smallerImports(best)
      if (cands.length === 0) break
      const rs = runAll(cands)
      const i = rs.findIndex((x, k) => patternOf(cands[k]!, x) === want)
      if (i < 0) break
      best = cands[i]!
    }
    return best
  }

  const rng = new Rng(seed)
  const batch = Number(args.batch)
  const MAX_SHRUNK = 10
  const found = new Map<string, { c: ImportCase; count: number }>()
  const outcomes = new Map<string, number>()
  console.log(`seed ${seed}: ${count} file trees (in ${trees}) through ${allNames.join(", ")}`)
  for (let done = 0; done < count; done += batch) {
    const cases = Array.from({ length: Math.min(batch, count - done) }, () => importCase(rng))
    const results = runAll(cases)
    results.forEach((rs, i) => {
      const v = verdict(rs[0]!)
      outcomes.set(v, (outcomes.get(v) ?? 0) + 1)
      const p = patternOf(cases[i]!, rs)
      if (p === "") return
      const f = found.get(p)
      if (f) return void f.count++
      if (found.size >= MAX_SHRUNK) return void found.set(p, { c: cases[i]!, count: 1 })
      console.error(`disagreement: ${p}; shrinking`)
      noteFinding(p)
      found.set(p, { c: shrink(cases[i]!, p), count: 1 })
    })
  }
  console.log(`outcomes (${allNames[0]}): ${[...outcomes].sort((a, b) => b[1] - a[1]).map(([k, n]) => `${k} ${n}`).join(", ")}`)
  mkdirSync(join(out, "failures"), { recursive: true })
  const reports = [...found].map(([p, f], n) => {
    const rs = runAll([f.c])[0]!
    writeFileSync(join(out, "failures", `${n}.cases.haus`), leanCase(f.c, n))
    return `DISAGREEMENT ${p} (${f.count} cases; saved to ${join(out, "failures", `${n}.cases.haus`)}):\n  ${leanCase(f.c, n).trim()}\n${rs.map((o, i) => `  ${allNames[i]!.padEnd(10)} ${o.slice(0, 300)}`).join("\n")}`
  })
  writeFileSync(join(out, "failures.txt"), reports.join("\n\n") + "\n")
  if (reports.length === 0) console.log("no disagreements")
  for (const r of reports) console.log(`\n${r}`)
  return reports.length ? 1 : 0
}
