/**
 * How each binding runs a cell of the scaling matrix (scaling.ts): the mode of
 * its runner, the input as files, and what the output says. matrix.ts runs
 * them, and so does the new fuzzer (../next/src/cost/scaling.ts).
 */
import { mkdirSync, rmdirSync, unlinkSync, writeFileSync } from "node:fs"
import { join, relative } from "node:path"
import { KNOWN, type Known } from "./known.ts"
import type { Case, Result, Run, Series, Settings } from "./measure.ts"
import { RULE_RUNNERS } from "./rule-runners.ts"
import { CELLS, cellId, LIMITS, type Cell, type Input } from "./scaling.ts"

// ── The runners' modes ──────────────────────────────────────────────────

/** A runner mode of the fuzzers (README), by what it does. */
const TOOLS = ["load", "imports", "whole", "all-errors", "json-write", "json-read", "format", "hash", "plain", "declarations"] as const
export type Tool = (typeof TOOLS)[number]

export type Command = readonly string[]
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

const rustRunner = (root: string, name: string): string => join(root, "fuzz/schema-rust/target/release", name)
const pythonRunner = (root: string, name: string): Command => [join(root, "python/.venv/bin/python"), join(root, "python/fuzz", name)]

/** Each binding's modes, given its parser's runner (timing-runners.ts) and its checkout. */
const BINDING_TOOLS: Readonly<Record<string, (main: Command, root: string) => Tools>> = {
  rust: (main, root) => ({
    ...standard(main, RULE_RUNNERS.rust!(root)),
    load: [rustRunner(root, "schema_check_runner")],
    imports: [rustRunner(root, "import_runner")],
    "all-errors": [rustRunner(root, "check_runner"), "--all-errors"],
    "json-write": none("the runner's types are generated when it is built"),
    "json-read": [rustRunner(root, "json_runner"), "haus-json-read"],
    hash: [rustRunner(root, "build_runner")],
  }),
  typescript: (main, root) => ({ ...standard(main, [process.execPath, join(root, "fuzz/src/rule-runner-ts.ts")]), plain: [...main, "--plain"], declarations: [...main, "--declarations"] }),
  python: (main, root) => ({
    ...standard(main, RULE_RUNNERS.python!(root)),
    load: pythonRunner(root, "schema_check_runner.py"),
    imports: [...pythonRunner(root, "api_runner.py"), "--imports"],
    "all-errors": NO_CHECKER,
    "json-write": none("the runner takes only the fuzzers' schema files"),
    "json-read": [...pythonRunner(root, "json_runner.py"), "haus-json-read"],
    hash: [...pythonRunner(root, "api_runner.py"), "--build"],
  }),
  go: (main, root) => standard(main, RULE_RUNNERS.go!(root)),
  zig: (main, root) => standard(main, RULE_RUNNERS.zig!(root)),
  jvm: (main, root) => ({ ...standard(main, RULE_RUNNERS.jvm!(root)), "all-errors": NO_CHECKER }),
  swift: (main, root) => ({ ...standard(main, RULE_RUNNERS.swift!(root)), "all-errors": NO_CHECKER }),
  ocaml: (main, root) => ({
    ...standard(main, RULE_RUNNERS.ocaml!(root)),
    imports: none("the runner has no --imports"),
    "json-write": none("the runner has no --json"),
    "json-read": none("the runner has no --json"),
    hash: none("the runner has no --build"),
  }),
  // Blood reads no files: a program gives it the texts (`compile_from_mem`).
  blood: (main, root) => ({ ...standard(main, RULE_RUNNERS.blood!(root)), imports: none("the binding reads no files") }),
  roc: (main, root) => ({
    ...standard(main, RULE_RUNNERS.roc!(root)),
    load: none("haus-gen reads the schema files"),
    imports: none("haus-gen reads the schema files"),
    "all-errors": NO_CHECKER,
    "json-write": none("the runner's types are generated when it is built"),
    "json-read": [join(root, "fuzz/.build/roc-json-runner"), "haus-json-read"],
    format: none("no formatter"),
  }),
  lean: (main, root) => ({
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

const hex = (s: string): string => Buffer.from(s, "utf8").toString("hex")
const size = (s: string | undefined): number => (s === undefined ? 0 : Buffer.byteLength(s))

/** The files a mode reads for an input, by name, and its arguments after the command. */
function files(tool: Tool, input: Input, dir: string, root: string): { readonly files: Readonly<Record<string, string>>; readonly args: readonly string[] } {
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

/** Where the inputs of a run are written, each in a directory of its own, and the checkout of its runners. */
export interface Place {
  readonly root: string
  readonly dir: string
  made: number
}

/** An input for a mode, written when it is first run. */
export function prepare(place: Place, command: Command, tool: Tool, input: Input, cost?: number): Case {
  const dir = join(place.dir, String(place.made++))
  const f = files(tool, input, dir, place.root)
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
export const tiny = (tool: Tool): Input => {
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

// ── The cells of a run ──────────────────────────────────────────────────

/** The cells whose name starts with one of these; all without. */
export const selected = (only?: readonly string[]): readonly Cell[] => {
  for (const o of only ?? []) if (!CELLS.some((c) => cellId(c).startsWith(o))) throw new Error(`no cell starts with ${o} (--matrix --list names them)`)
  return only ? CELLS.filter((c) => only.some((o) => cellId(c).startsWith(o))) : CELLS
}

/** How a binding runs a cell, or why it sits it out. Cells with the same `key` have the same baseline. */
export function wayOf(c: Cell, binding: { readonly name: string; readonly program: string; readonly prefix?: readonly string[] }, root: string): { readonly tool: Tool; readonly command: Command; readonly key: string } | { readonly none: string } {
  const make = BINDING_TOOLS[binding.name]
  if (make === undefined) throw new Error(`no matrix modes for ${binding.name}`)
  const tool = toolOf(c, binding.name), plain = make([binding.program, ...(binding.prefix ?? [])], root)[tool]
  if ("none" in plain) return plain
  if (c.stackKb === undefined) return { tool, command: plain, key: tool }
  if (OWN_STACK.has(binding.name)) return { none: "the runtime gives a thread a stack of its own" }
  return { tool, command: withStack(plain, c.stackKb), key: `${tool}, ${c.stackKb} KiB of stack` }
}

/** A JVM's heap grows a good while before it is collected: small peaks say nothing. */
export const settingsFor = (binding: string, s: Settings): Settings => (binding === "jvm" ? { ...s, memFloorMb: 1024 } : s)

/** A cell's inputs at growing sizes. */
export function seriesOf(place: Place, c: Cell, command: Command, tool: Tool, quickly: boolean): Series {
  const [from, quick, full] = c.sizes
  const at = (n: number) => ({ label: String(n), x: n, make: () => prepare(place, command, tool, c.gen(n), c.cost?.(n)) })
  const inputs = []
  for (let n = from; n <= (quickly ? quick : full); n = Math.round(n * (c.factor ?? 2))) inputs.push(at(n))
  return { inputs, at, outcome: outcome(tool), expected: c.expect ?? ["ok"], strict: c.refusable ? { limits: LIMITS } : {} }
}

/** A series that passes fails when it took more than its cell's most memory. */
export function withinMost(c: Cell, quickly: boolean, result: Result): Result {
  const most = c.mostMb?.(quickly ? c.sizes[1] : c.sizes[2])
  if (most !== undefined && result.verdict.kind === "pass" && result.peakMb > most) {
    result.verdict = { kind: "fail", why: `${result.peakMb.toFixed(0)} MB of memory, at most ${most.toFixed(0)} MB for this input` }
  }
  return result
}

/** The entry of known.ts for a cell, by its whole name. */
export const knownFor = (binding: string, id: string): Known | undefined => KNOWN.find((k) => k.bindings.includes(binding) && k.cells.includes(id))

/** Whether an entry has to go: its cell passes, at sizes where it should fail. */
export const isStale = (entry: Known, r: Pick<Result, "verdict" | "stopped">, quickly: boolean): boolean =>
  r.verdict.kind === "pass" && !r.stopped && !entry.unsteady && !(quickly && entry.fullOnly)
