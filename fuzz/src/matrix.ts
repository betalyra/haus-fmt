/**
 * Runs the scaling matrix (scaling.ts; fuzz/README.md, "The scaling matrix"):
 * `node fuzz/src/timing.ts --matrix`. Every cell runs on every binding whose
 * runner has the mode for it, with the measuring and judging of measure.ts,
 * and its verdict is compared with the list of known failures (known.ts).
 */
import { mkdirSync, mkdtempSync, rmdirSync, unlinkSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join, relative } from "node:path"
import { KNOWN } from "./known.ts"
import { calls, fmtMs, measure, report, Target, type Case, type Result, type Run, type Settings } from "./measure.ts"
import { RULE_RUNNERS } from "./rule-runners.ts"
import { CELLS, cellId, LIMITS, type Cell, type Input } from "./scaling.ts"

const root = new URL("../..", import.meta.url).pathname

// ── The runners' modes ──────────────────────────────────────────────────

/** A runner mode of the fuzzers (README), by what it does. */
const TOOLS = ["load", "imports", "whole", "all-errors", "json-write", "json-read", "format", "hash", "plain", "declarations"] as const
type Tool = (typeof TOOLS)[number]

type Command = readonly string[]
/** A mode's command without its input, or why the binding sits those cells out. */
type Tools = Readonly<Record<Tool, Command | { readonly none: string }>>

const none = (why: string) => ({ none: why })
const TS_ONLY = none("only TypeScript has this function")
const NO_CHECKER = none("no data checker with every error")

/** The modes of a binding whose runner is one program, `main MODE …`. */
const standard = (main: Command, rules: Command): Tools => ({
  load: [...main, "--schema-check"],
  imports: [...main, "--imports"],
  whole: rules,
  "all-errors": [...main, "--all-errors"],
  "json-write": [...main, "--json", "write"],
  "json-read": [...main, "--json", "haus-json-read"],
  format: [...main, "--format", "pretty", "--indent", "2", "--width", "80"],
  hash: [...main, "--build"],
  plain: TS_ONLY,
  declarations: TS_ONLY,
})

const rustRunner = (name: string): string => join(root, "fuzz/schema-rust/target/release", name)
const pythonRunner = (name: string): Command => [join(root, "python/.venv/bin/python"), join(root, "python/fuzz", name)]

/** Each binding's modes, given its parser's runner (timing.ts). */
const BINDING_TOOLS: Readonly<Record<string, (main: Command) => Tools>> = {
  rust: (main) => ({
    ...standard(main, RULE_RUNNERS.rust!(root)),
    load: [rustRunner("schema_check_runner")],
    imports: [rustRunner("import_runner")],
    "all-errors": [rustRunner("check_runner"), "--all-errors"],
    "json-write": none("the runner's types are generated when it is built"),
    "json-read": [rustRunner("json_runner"), "haus-json-read"],
    hash: [rustRunner("build_runner")],
  }),
  typescript: (main) => ({ ...standard(main, [process.execPath, join(root, "fuzz/src/rule-runner-ts.ts")]), plain: [...main, "--plain"], declarations: [...main, "--declarations"] }),
  python: (main) => ({
    ...standard(main, RULE_RUNNERS.python!(root)),
    load: pythonRunner("schema_check_runner.py"),
    imports: [...pythonRunner("api_runner.py"), "--imports"],
    "all-errors": NO_CHECKER,
    "json-write": none("the runner takes only the fuzzers' schema files"),
    "json-read": [...pythonRunner("json_runner.py"), "haus-json-read"],
    hash: [...pythonRunner("api_runner.py"), "--build"],
  }),
  go: (main) => standard(main, RULE_RUNNERS.go!(root)),
  zig: (main) => standard(main, RULE_RUNNERS.zig!(root)),
  jvm: (main) => ({ ...standard(main, RULE_RUNNERS.jvm!(root)), "all-errors": NO_CHECKER }),
  swift: (main) => ({ ...standard(main, RULE_RUNNERS.swift!(root)), "all-errors": NO_CHECKER }),
  ocaml: (main) => ({
    ...standard(main, RULE_RUNNERS.ocaml!(root)),
    imports: none("the runner has no --imports"),
    "json-write": none("the runner has no --json"),
    "json-read": none("the runner has no --json"),
    hash: none("the runner has no --build"),
  }),
  // Blood reads no files: a program gives it the texts (`compile_from_mem`).
  blood: (main) => ({ ...standard(main, RULE_RUNNERS.blood!(root)), imports: none("the binding reads no files") }),
  roc: (main) => ({
    ...standard(main, RULE_RUNNERS.roc!(root)),
    load: none("haus-gen reads the schema files"),
    imports: none("haus-gen reads the schema files"),
    "all-errors": NO_CHECKER,
    "json-write": none("the runner's types are generated when it is built"),
    "json-read": [join(root, "fuzz/.build/roc-json-runner"), "haus-json-read"],
    format: none("no formatter"),
  }),
  lean: (main) => ({
    ...standard(main, RULE_RUNNERS.lean!(root)),
    load: [...main, "--schema-check-batch"],
    imports: none("the runner reads the package suite's format"),
    "all-errors": NO_CHECKER,
    "json-write": none("the runner takes types that TypeScript resolved"),
    "json-read": [...main, "--haus-json-read-batch"],
    format: [...main, "--format-batch", "pretty", "2", "80"],
    hash: none("no constructors"),
  }),
}

/** Bindings whose runtime gives a thread a stack of its own: a limit on the program's says nothing. */
const OWN_STACK: ReadonlySet<string> = new Set(["typescript", "go", "jvm"])

/** A command whose main thread gets a stack of `kb` KiB. */
const withStack = (command: Command, kb: number): Command => ["/bin/sh", "-c", 'ulimit -s "$0" && exec "$@"', String(kb), ...command]

const toolOf = (c: Cell, binding: string): Tool => {
  switch (c.op) {
    case "schema-load": return c.construct === "import" ? "imports" : "load"
    // Lean's schema checker takes no rules: its rule runner loads the file.
    case "rule-load": return binding === "lean" ? "whole" : "load"
    case "decode": case "check": return "whole"
    case "json": return c.construct === "literal" ? "json-read" : "json-write"
    default: return c.op
  }
}

// ── Inputs as files ─────────────────────────────────────────────────────

/** One directory for the whole run; every case gets one of its own in it. */
const DIR = mkdtempSync(join(tmpdir(), "haus-matrix-"))
let made = 0

const hex = (s: string): string => Buffer.from(s, "utf8").toString("hex")
const size = (s: string | undefined): number => (s === undefined ? 0 : Buffer.byteLength(s))

/** The files a mode reads for an input, by name, and its arguments after the command. */
function files(tool: Tool, input: Input, dir: string): { readonly files: Readonly<Record<string, string>>; readonly args: readonly string[] } {
  const { schema = "", type = "Root", data = "" } = input
  // The schema by the name of its suite: a path from test-suite/schema (README, "The line formats").
  const suite = join(relative(join(root, "test-suite/schema"), dir), "input")
  const lines = (line: string, more: Record<string, string> = {}) => ({ files: { ...more, lines: `${line}\n` }, args: [join(dir, "lines")] })
  switch (tool) {
    case "load": case "declarations": return lines(hex(schema))
    case "imports": return lines(`${hex(join(dir, input.tree!.entry))} -`, input.tree!.files)
    case "whole":
      return { files: { "00000.rules": schema, "00000.cases": input.data === undefined ? "" : `${input.argument ? "" : "="}${type} ${hex(data)}\n` }, args: [dir, "1"] }
    case "all-errors": return lines(`${suite} ${type} all ${hex(data)}`, { "input.schema.haus": schema })
    case "json-write": return lines(`${suite} ${type} ${hex(data)}`, { "input.schema.haus": schema })
    case "json-read": return lines(hex(data))
    case "hash": return lines(data)
    case "format": case "plain": return { files: { "00000.haus": data }, args: [dir, "1"] }
  }
}

/** An input for a mode, written when it is first run. */
function prepare(command: Command, tool: Tool, input: Input, cost?: number): Case {
  const dir = join(DIR, String(made++))
  const f = files(tool, input, dir)
  let written = false
  return {
    bytes: input.tree ? Object.entries(input.tree.files).reduce((sum, [name, text], i) => sum + name.length + (i < 256 ? size(text) : 0), 0) : size(input.schema) + size(input.data),
    cost,
    write: () => {
      if (!written) {
        mkdirSync(dir)
        written = true
        for (const [name, text] of Object.entries(f.files)) writeFileSync(join(dir, name), text)
      }
      return [...command.slice(1), ...f.args]
    },
    dispose: () => {
      if (!written) return
      for (const name of Object.keys(f.files)) unlinkSync(join(dir, name))
      rmdirSync(dir)
      written = false
    },
  }
}

/** A tiny input of a mode, for its baseline. */
const tiny = (tool: Tool): Input => {
  const schema = "type Root = Int\n"
  switch (tool) {
    case "load": case "declarations": return { schema }
    case "imports": return { tree: { entry: "entry.schema.haus", files: { "entry.schema.haus": schema } } }
    case "whole": case "all-errors": case "json-write": return { schema, data: "1" }
    case "json-read": return { data: '{"_haus": 1, "_value": {"_num": "1"}}' }
    case "hash": return { data: "n:31" }
    case "format": case "plain": return { data: "1" }
  }
}

/** What a mode's output says: `ok`, `no` (a rule), `error` (all-errors), or an error's code. */
const outcome = (tool: Tool) => (r: Run): string | undefined => {
  const lines = r.stdout.split("\n").filter((l) => l !== "")
  const last = lines.at(-1) ?? ""
  if (tool === "whole") {
    const m = /^\d{5} (?:load err|\d+ err) ([a-z0-9-]+)(?: |$)/.exec(last)
    if (m) return m[1]
    if (/^\d{5} \d+ (?:no|at) /.test(last)) return "no"
    return /^\d{5} (?:load|\d+) ok$/.test(last) ? "ok" : undefined
  }
  if (r.lines !== 1) return undefined
  if (tool === "all-errors" && /^ok .*"kind":\s*"(?:error|syntax)"/.test(last)) return "error"
  if (/^ok(?: |$)/.test(last)) return "ok"
  // `err LINE COLUMN CODE …`, `err PLACE CODE …` or `err CODE`.
  return /^err (?:\d+ \d+ |\$\S* )?([a-z0-9-]+)/.exec(last)?.[1]
}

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

export const selected = (only?: readonly string[]): readonly Cell[] => {
  for (const o of only ?? []) if (!CELLS.some((c) => cellId(c).startsWith(o))) throw new Error(`no cell starts with ${o} (--matrix --list names them)`)
  return only ? CELLS.filter((c) => only.some((o) => cellId(c).startsWith(o))) : CELLS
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
    const make = BINDING_TOOLS[b.name]
    if (make === undefined) throw new Error(`no matrix modes for ${b.name}`)
    const tools = make([b.program, ...(b.prefix ?? [])])
    const targets = new Map<string, Target | undefined>()
    const [t0, calls0] = [Date.now(), calls]
    for (const c of cells) {
      const id = cellId(c), tool = toolOf(c, b.name), plain = tools[tool]
      const sitsOut = "none" in plain ? plain.none : c.stackKb !== undefined && OWN_STACK.has(b.name) ? "the runtime gives a thread a stack of its own" : undefined
      if ("none" in plain || sitsOut !== undefined) {
        const why = `${b.name}: ${sitsOut}`
        skipped.set(why, [...(skipped.get(why) ?? []), id])
        continue
      }
      const command = c.stackKb === undefined ? plain : withStack(plain, c.stackKb)
      const key = c.stackKb === undefined ? tool : `${tool}, ${c.stackKb} KiB of stack`
      if (!targets.has(key)) {
        // A JVM's heap grows a good while before it is collected: small peaks say nothing.
        const target = new Target(command[0]!, b.name === "jvm" ? { ...o.settings, memFloorMb: 1024 } : o.settings)
        const start = prepare(command, tool, tiny(tool))
        const bad = await target.measureBaseline(start)
        start.dispose!()
        if (bad) fresh.push(`${b.name} ${key}: the baseline run failed (${bad.killed ?? bad.signal ?? `exit ${bad.status}`}): ${bad.stderr.trim().slice(0, 300)}`)
        targets.set(key, bad ? undefined : target)
      }
      const target = targets.get(key)
      if (target === undefined) continue
      const [from, quick, full] = c.sizes
      const at = (n: number) => ({ label: String(n), x: n, make: () => prepare(command, tool, c.gen(n), c.cost?.(n)) })
      const inputs = []
      for (let n = from; n <= (o.quick ? quick : full); n = Math.round(n * (c.factor ?? 2))) inputs.push(at(n))
      const t1 = Date.now()
      const result = await measure(target, { inputs, at, outcome: outcome(tool), expected: c.expect ?? ["ok"], strict: c.refusable ? { limits: LIMITS } : {} })
      const most = c.mostMb?.(o.quick ? quick : full)
      if (most !== undefined && result.verdict.kind === "pass" && result.peakMb > most) {
        result.verdict = { kind: "fail", why: `${result.peakMb.toFixed(0)} MB of memory, at most ${most.toFixed(0)} MB for this input` }
      }
      const row: Row = { ...result, names: [b.name, id, fmtMs(Date.now() - t1)] }
      rows.push(row)
      const entry = KNOWN.find((k) => k.bindings.includes(b.name) && k.cells.includes(id))
      const text = `${b.name} ${id}`
      if (row.verdict.kind === "fail" || row.verdict.kind === "crash") {
        if (entry) {
          known.push(`${text} (${entry.finding})`)
          row.notes.push(`known: ${entry.finding}`)
        } else fresh.push(`${text}: ${row.verdict.why}`)
      } else if (row.verdict.kind === "pass" && !row.stopped && entry && !entry.unsteady && !(o.quick && entry.fullOnly)) stale.push(`${text} (${entry.finding}${entry.until ? `, until ${entry.until}` : ""})`)
      console.error(report(COLUMNS, [row]).split("\n")[1])
    }
    console.error(`${b.name}: ${((Date.now() - t0) / 1000).toFixed(0)} s, ${calls - calls0} runner calls`)
  }
  rmdirSync(DIR)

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
