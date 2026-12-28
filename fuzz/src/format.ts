/**
 * Differential testing of the formatters (spec §11): generated documents
 * (format-gen.ts) through Lean's model of the formatter (`haus-ref
 * --format-batch`, spec/lean/Haus/Layout/Format.lean), the reference, and the
 * TypeScript, Rust, Go, Swift, JVM, Python and Zig formatters in the pretty,
 * compact and minimised layouts, which must write the same bytes as Lean and
 * keep the properties of §11; and generated values through the
 * value writers of TypeScript, Rust, Roc, Go, Swift, the JVM and Python, which
 * must write what Lean's layout writers write (compact, minimised and pretty),
 * byte for byte. Every fourth batch is formatted and written as streams
 * (`--stream`, spec §11), by the runners that take the flag. See ../README.md.
 *
 *   node fuzz/src/main.ts --format [--count N] [--seed S] [--out DIR]
 */
import { claimFolder } from "./folder.ts"
import { mkdirSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs"
import { join } from "node:path"
import { parseArgs } from "node:util"
import { canonical, format, HausSyntaxError, parseAll, parseDocument, stringify, type Value } from "../../typescript/packages/haus/dist/index.js"
import { formatInput } from "./format-gen.ts"
import { Rng } from "./generate.ts"
import { runProgram, timeoutFor } from "./spawn.ts"
import { mayShrink, noteFinding } from "./shrink-time.ts"

export const STYLES = ["pretty", "compact", "minimised"] as const
export type Style = (typeof STYLES)[number]

/**
 * Indentation and width, the same for every case of a batch, and whether
 * the files are formatted as streams (spec §11: a comma after a single item
 * too; `--stream`, run only by the formatters and writers that take it).
 */
export interface Options {
  readonly indent: number
  readonly width: number
  readonly stream?: boolean
}

/** `--stream` for a batch formatted as streams, else nothing: put after a mode's other arguments, before DIR N. */
const streamFlag = (o: Options): readonly string[] => (o.stream === true ? ["--stream"] : [])

/** A formatter's output, or the input rejected (a crash is a finding). */
export type Out = { readonly ok: true; readonly text: string; readonly crash?: undefined } | { readonly ok: false; readonly crash: string } | { readonly ok: false; readonly error: string; readonly crash?: undefined }

/** A property that doesn't hold for an input: which one, and what was seen. */
export interface Failure {
  readonly check: string
  readonly detail: string
}

const root = new URL("../..", import.meta.url).pathname
const RUST = join(root, "rust/target/release/examples/fuzz_runner")
const ROC = join(root, "fuzz/.build/roc-runner")
const GO = join(root, "fuzz/.build/go-runner")
const SWIFT = join(root, "fuzz/.build/swift-runner")
const JVM = join(root, "fuzz/.build/jvm-runner/bin/jvm-runner")
const LEAN = join(root, "spec/lean/.lake/build/bin/haus-ref")
const PYTHON = join(root, "python/.venv/bin/python")
const PYTHON_RUNNER = join(root, "python/fuzz/runner.py")
const ZIG = join(root, "zig/zig-out/bin/zig-runner")
const BLOOD = join(root, "fuzz/.build/blood-runner")
const OCAML = join(root, "ocaml/_build/default/fuzz/runner.exe")

const utf8 = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true })
const enc = new TextEncoder()

// ── properties ───────────────────────────────────────────────

/** The values of a text, as their canonical forms (spec §12); undefined if it isn't haus. */
export function valuesOf(text: string): string | undefined {
  try {
    return JSON.stringify(parseAll(text).map(canonical))
  } catch {
    return undefined
  }
}

/** The texts of a document's comments in order, CR LF as LF: what pretty must keep. */
export function commentTexts(text: string): string[] {
  const { comments } = parseDocument(text)
  return comments.map(([s, e]) => text.slice(s, e).replaceAll("\r", ""))
}

/** What an editor that trims trailing whitespace makes of a text. */
export const trimLines = (text: string) => text.replace(/[ \t]+$/gm, "")

/** The offsets of the lines' last characters that are a space or tab outside a comment. */
export function trailingBlanks(text: string): number[] {
  const { comments } = parseDocument(text)
  const inComment = (i: number) => comments.some(([s, e]) => s <= i && i < e)
  return [...text.matchAll(/[ \t](?=\r?\n|$)/g)].map((m) => m.index).filter((i) => !inComment(i))
}

export const withoutBlankLines = (text: string) => text.split("\n").filter((l) => l !== "").join("\n")

const show = (s: string) => JSON.stringify(s)

/** The number of code points: the width of text (spec §8, §11). */
export const codePoints = (s: string) => [...s].length

/** `text` with the spans replaced by `fill`, one per UTF-16 unit (line breaks too). */
export function mask(text: string, spans: readonly (readonly [number, number])[], fill: string): string {
  let out = ""
  let at = 0
  for (const [s, e] of [...spans].sort((a, b) => a[0] - b[0])) {
    if (s < at) continue
    out += text.slice(at, s) + fill.repeat(e - s)
    at = e
  }
  return out + text.slice(at)
}

const BARE_KEY = /^[a-z_][A-Za-z0-9_]*$/

/** Whether `v` can be an element of an inline array (spec §11): a scalar or a positional variant of scalars. */
const isScalar = (v: Value): boolean => {
  switch (v.kind) {
    case "number": return true
    case "string": return !v.value.includes("\n")
    case "bytes": return true
    case "array": return false
    case "record": return false
    case "variant": return v.args.every(isScalar)
  }
}

/** Whether `v` can stay on one line inside a positional payload (spec §11): no non-empty record, non-scalar array, or multi-line string. */
const isFlat = (v: Value): boolean => {
  switch (v.kind) {
    case "number": return true
    case "string": return !v.value.includes("\n")
    case "bytes": return true
    case "array": return v.items.every(isScalar)
    case "record": return v.fields.size === 0
    case "variant": return v.args.every(isFlat)
  }
}

/** A variant with a positional payload, `Tag(…)` (not `Tag { … }`). */
const positional = (v: Extract<Value, { kind: "variant" }>) => v.args.length > 0 && !(v.args.length === 1 && v.args[0]!.kind === "record")

/**
 * The rules of spec §11 that a layout's text shows, checked without either
 * formatter. Returns [check, detail] pairs.
 *
 * Every layout: keys are bare when they can be; raw U+2028 and U+2029 only
 * in comments. Pretty and compact: one space after `:` and `,`, one between
 * a tag and its `{`, none between a tag and its `(`; minimised: no space or
 * tab outside strings and byte strings. Pretty: every non-empty record and
 * array broken over lines, each entry one level deeper than its brackets and
 * block strings one level deeper than their entry; a positional payload
 * inline exactly when it fits the width (in code points, with the comma
 * after the entry) and can be (no comment, block string or non-empty
 * container in it); at most one blank line in a row; in a stream, a comma
 * after every item and a blank line after each multi-line item that another
 * item follows, and a single item without a comma, unless the text is
 * formatted as a stream (`options.stream`), where it has one too.
 */
export function layoutRules(style: Style, out: string, options: Options): [string, string][] {
  const problems: [string, string][] = []
  const problem = (check: string, detail: string) => problems.push([check, detail])
  const { values, comments } = parseDocument(out)
  const pretty = style === "pretty"
  const lineOf = (at: number) => out.lastIndexOf("\n", at - 1) + 1
  const indentOf = (at: number) => out.slice(lineOf(at), at)
  const spaces = (level: number) => " ".repeat(level * options.indent)
  const hasComment = (start: number, end: number) => comments.some(([s]) => s >= start && s < end)
  const context = (at: number) => show(out.slice(Math.max(0, at - 30), at + 30))
  /** Strings, byte strings and quoted keys: masked, so that only the layout's own characters are left. */
  const literals: [number, number][] = []

  /** `v`, an entry at indentation `level`; `inline` if it is inside a payload written on one line. */
  const walk = (v: Value, level: number, inline: boolean) => {
    const start = v.start!
    const end = v.end!
    const text = out.slice(start, end)
    const broken = text.includes("\n")
    /** The entries of a broken container one level deeper, its closing bracket at `level`. */
    const entries = (starts: readonly number[]) => {
      if (!pretty || !broken) return
      for (const at of starts) if (indentOf(at) !== spaces(level + 1)) problem("indentation", `an entry at ${show(indentOf(at))}, not ${level + 1} levels: ${context(at)}`)
      if (indentOf(end - 1) !== spaces(level)) problem("indentation", `a closing bracket at ${show(indentOf(end - 1))}, not ${level} levels: ${context(end - 1)}`)
    }
    const record = (r: Extract<Value, { kind: "record" }>) => {
      if (pretty && r.fields.size > 0 && !broken) problem("containers", `a record on one line: ${show(text)}`)
      const keys: number[] = []
      for (const [k, x] of r.fields) {
        const [ks, ke] = r.keySpans?.get(k) ?? [x.start!, x.start!]
        keys.push(ks)
        const spelling = out.slice(ks, ke)
        if (BARE_KEY.test(k) === spelling.startsWith('"')) problem("keys", `key ${show(k)} written ${spelling}`)
        if (spelling.startsWith('"')) literals.push([ks, ke])
        walk(x, level + 1, inline)
      }
      entries(keys)
    }
    const checkInlineable = (canInline: boolean) => {
      if (!pretty || inline) return
      const before = codePoints(out.slice(lineOf(start), start))
      const comma = out[end] === "," ? 1 : 0
      if (!broken) {
        if (!canInline) problem("containers", `non-inlineable container on one line: ${show(text)}`)
        // The whole line, without the comments after the entry.
        const lineEnd = out.indexOf("\n", end) < 0 ? out.length : out.indexOf("\n", end)
        const after = comments.find(([s]) => s >= end && s < lineEnd)
        const line = out.slice(lineOf(start), after ? after[0] : lineEnd).trimEnd()
        if (codePoints(line) > options.width) problem("width", `${codePoints(line)} code points, wider than ${options.width}: ${show(line)}`)
      } else if (!hasComment(start, end) && canInline) {
        const flat = format(parseDocument(text).values, { style: "compact", source: text }).replace(/\n$/, "")
        const used = before + codePoints(flat) + comma
        if (used <= options.width) problem("width", `broken, but ${show(flat)} fits in ${used} code points of ${options.width}: ${show(text)}`)
      }
    }
    switch (v.kind) {
      case "string":
        literals.push([start, end])
        if (pretty && !inline && text.startsWith('"""') && indentOf(end - 3) !== spaces(level + 1)) {
          problem("indentation", `a block string closed at ${show(indentOf(end - 3))}, not ${level + 1} levels: ${context(end - 3)}`)
        }
        return
      case "bytes":
        literals.push([start, end])
        return
      case "number":
        return
      case "array":
        if (v.items.length > 0) checkInlineable(v.items.every(isScalar))
        v.items.forEach((x) => walk(x, level + 1, inline || !broken))
        return entries(v.items.map((x) => x.start!))
      case "record":
        return record(v)
      case "variant": {
        if (!positional(v)) return v.args.forEach((x) => (x.kind === "record" ? record(x) : walk(x, level + 1, inline)))
        checkInlineable(v.args.every(isFlat))
        v.args.forEach((x) => walk(x, level + 1, inline || !broken))
        return entries(v.args.map((x) => x.start!))
      }
    }
  }
  values.forEach((v) => walk(v, 0, false))

  // What the layout itself writes: literals as `s`, comments as `c`.
  const skeleton = mask(mask(out, literals, "s"), comments, "c")
  if (/[\u2028\u2029]/.test(mask(out, comments, "c"))) problem("separators", "a raw U+2028 or U+2029 outside a comment")
  const spacing: [RegExp, string][] =
    style === "minimised"
      ? [[/[ \t]/, "a space or tab"]]
      : [
          [/[A-Za-z0-9_][ \t]+\(/, "a blank between a tag and its ("],
          [/[A-Za-z0-9_](?:\{|[ \t]{2,}\{)/, "not one space between a tag and its {"],
          [/:(?! [^ \t])/, "not one space after :"],
          [/,(?! [^ \t\n]|\n)/, "not one space or a line break after ,"],
          [/[ \t][,:]/, "a blank before , or :"],
          [/[\[(] |\S {2,}|\S [\])]|\t/, "blanks out of place"],
          ...(pretty ? [] : ([[/\{(?! [^ ]|\})|[^ {]\}/, "not one space inside { … }"]] as [RegExp, string][])),
        ]
  for (const [re, what] of spacing) {
    const m = re.exec(skeleton)
    if (m) problem("spacing", `${what}: ${context(m.index)}`)
  }
  if (!pretty) return problems

  const blank = /\n[ \t]*\n[ \t]*\n/.exec(skeleton)
  if (blank) problem("blank lines", `two blank lines in a row: ${context(blank.index)}`)
  const asStream = options.stream === true
  values.forEach((v, i) => {
    const comma = out[v.end!] === ","
    if ((values.length > 1 || asStream) && !comma) problem("stream", `item ${i + 1} of a stream without a comma: ${context(v.end!)}`)
    if (values.length === 1 && !asStream && comma) problem("stream", "a single item with a comma")
    const next = values[i + 1]
    if (next && out.slice(v.start!, v.end!).includes("\n") && !/\n[ \t]*\n/.test(skeleton.slice(v.end!, next.start!))) {
      problem("stream", `no blank line after multi-line item ${i + 1}: ${context(v.end!)}`)
    }
  })
  return problems
}

/** The properties of one layout's output for `input` (spec §11). */
export function layoutFailures(style: Style, input: string, out: string, options: Options): Failure[] {
  const failures: Failure[] = []
  const fail = (check: string, detail: string) => failures.push({ check: `${check}: ${style}`, detail })
  const values = valuesOf(input)
  const outValues = valuesOf(out)
  if (outValues !== values) {
    fail("values", `input ${values}\noutput ${outValues ?? "is not haus"}`)
    return failures
  }
  if (out.includes("\r")) fail("line endings", "a carriage return in the output")
  const count = parseAll(input).length
  if (out !== "" && !out.endsWith("\n")) fail("last line", `no line break at the end: ${show(out.slice(-20))}`)
  if (count === 0 && out !== "" && (style !== "pretty" || commentTexts(input).length === 0)) fail("empty", `output ${show(out)}`)
  for (const [check, detail] of layoutRules(style, out, options)) fail(check, detail)
  if (style === "pretty") {
    const kept = commentTexts(out)
    const had = commentTexts(input)
    if (JSON.stringify(kept) !== JSON.stringify(had)) fail("comments", `input ${show(had.join(" | "))}\noutput ${show(kept.join(" | "))}`)
    const blanks = trailingBlanks(out)
    if (blanks.length > 0) fail("trailing blanks", `at offsets ${blanks.join(", ")}: ${show(out.slice(Math.max(0, blanks[0]! - 30), blanks[0]! + 1))}`)
    if (valuesOf(trimLines(out)) !== values) fail("trimmed", `trimming the lines changes the values: ${valuesOf(trimLines(out)) ?? "not haus"}`)
    return failures
  }
  // Compact and minimised: no comments, one top-level item per line, each a value on its own.
  if (commentTexts(out).length > 0) fail("comments", "a comment in the output")
  const lines = out === "" ? [] : out.slice(0, -1).split("\n")
  if (lines.length !== count) fail("lines", `${count} items on ${lines.length} lines`)
  lines.forEach((line, i) => {
    const one = valuesOf(line)
    if (one === undefined || JSON.parse(one).length !== 1) fail("lines", `line ${i + 1} is not one item: ${show(line)}`)
    if ((count > 1 || options.stream === true) && !line.endsWith(",")) fail("lines", `line ${i + 1} of a stream has no comma`)
    if (count === 1 && options.stream !== true && line.endsWith(",")) fail("lines", "a single item with a comma")
  })
  return failures
}

// ── formatters ───────────────────────────────────────────────

/** The TypeScript formatter: parse the document, format it keeping comments where the layout does. */
export function tsFormat(bytes: Uint8Array, style: Style, options: Options): Out {
  let text: string
  let doc: ReturnType<typeof parseDocument>
  try {
    text = utf8.decode(bytes)
  } catch {
    return { ok: false, error: "invalid-utf8" }
  }
  try {
    doc = parseDocument(text)
  } catch (e) {
    return e instanceof HausSyntaxError ? { ok: false, error: `${e.line} ${e.column} ${e.code}` } : { ok: false, crash: String(e) }
  }
  try {
    return { ok: true, text: format(doc.values, { style, indent: options.indent, width: options.width, stream: options.stream === true, source: text, comments: doc.comments }) }
  } catch (e) {
    return { ok: false, crash: String(e) }
  }
}

function writeCases(dir: string, cases: readonly Uint8Array[]) {
  rmSync(dir, { recursive: true, force: true })
  mkdirSync(dir, { recursive: true })
  cases.forEach((c, i) => writeFileSync(join(dir, `${String(i).padStart(5, "0")}.haus`), c))
}

/** The cases last written to each directory: the runners of one batch share them. */
const written = new Map<string, readonly Uint8Array[]>()

/** A runner's line: `ok <JSON>` or `err LINE COLUMN CODE REASON`; anything else is a crash. */
function parseOut<T>(line: string): { readonly ok: true; readonly json: T } | { readonly ok: false; readonly crash: string } | { readonly ok: false; readonly error: string } {
  const error = /^err (\d+ \d+ [a-z][a-z0-9-]*)(?: |$)/.exec(line)
  // The place of invalid UTF-8 is informative (spec §8).
  if (error) return { ok: false, error: error[1]!.endsWith(" invalid-utf8") ? "invalid-utf8" : error[1]! }
  if (!line.startsWith("ok ")) return { ok: false, crash: line.startsWith("crash ") ? line : `unexpected output: ${line.slice(0, 200)}` }
  try {
    return { ok: true, json: JSON.parse(line.slice(3)) as T }
  } catch {
    return { ok: false, crash: `not JSON: ${line.slice(0, 200)}` }
  }
}

/**
 * `program [...args] DIR N` over the cases, one line each; if it crashes,
 * case by case, so that the crash is reported for the case that has it.
 */
function external(program: string, args: readonly string[], dir: string, cases: readonly Uint8Array[]): string[] {
  if (written.get(dir) !== cases) {
    writeCases(dir, cases)
    written.set(dir, cases)
  }
  // A hang counts as a crash: a batch gets up to 5 minutes (20 s and 100 ms per case), one case 20 seconds.
  const timeout = cases.length === 1 ? 20_000 : timeoutFor(cases.length, 300_000)
  const p = runProgram(program, program, [...args, dir, String(cases.length)], timeout)
  const hung = p.hung
  if (p.error && !hung) throw new Error(`${program}: ${p.error.message} (run sh fuzz/build.sh)`)
  if (hung && cases.length > 1) console.error(`${program}: no answer for ${cases.length} cases within ${timeout / 1000} s; running them one by one`)
  if (p.status === 0) {
    const lines = p.stdout.split("\n").filter((l) => l !== "")
    if (lines.length !== cases.length) throw new Error(`${program}: ${lines.length} results for ${cases.length} cases`)
    return lines
  }
  if (cases.length === 1) return [hung ? `crash hang: no answer within ${timeout / 1000} s` : `crash ${(p.stderr || String(p.signal)).trim().split("\n").slice(0, 3).join(" ")}`]
  const alone = cases.map((c) => external(program, args, `${dir}-single`, [c])[0]!)
  // Each passes alone: the failure needs the batch, and is reported at its first case.
  return alone.some((l) => l.startsWith("crash")) ? alone : [`crash only in a batch of ${cases.length} cases: ${hung ? "a hang" : (p.stderr || String(p.signal)).trim().slice(0, 200)}`, ...alone.slice(1)]
}

/**
 * A formatter that is a separate program: `program --format STYLE --indent N
 * --width N [--stream] DIR N`.
 */
interface Formatter {
  readonly name: string
  readonly program: string
  /** Arguments before the mode's: the script, for a program that runs one. */
  readonly script?: readonly string[]
  /** The mode's arguments, when they aren't `--format STYLE --indent N --width N`. */
  readonly args?: (style: Style, options: Options) => readonly string[]
  /**
   * Whether it takes `--stream` after the mode's arguments (the file is a
   * stream, spec §11). A batch formatted as streams runs only the formatters
   * that do; set it here when a runner learns the flag.
   */
  readonly stream?: boolean
}

/**
 * The reference: Lean's model of the formatter (`haus-ref --format-batch
 * STYLE INDENT WIDTH [--stream]`, `Format.format`), which every other
 * formatter must agree with, TypeScript's included.
 */
const LEAN_FORMATTER: Formatter = {
  name: "lean",
  program: LEAN,
  args: (style, o) => ["--format-batch", style, String(o.indent), String(o.width)],
  stream: true,
}

/**
 * The formatters compared with Lean's, besides TypeScript's: Rust's (`fuzz_runner --format`),
 * Go's (`go-runner --format`, `haus.Format`), Swift's (`swift-runner
 * --format`, `format`), the JVM's (`jvm-runner --format`, `Haus.format`) and
 * Python's (`python/fuzz/runner.py --format`, `haus.format`). Every one
 * takes every option, an indent or width of 0 included (spec §11: taken
 * literally, not as the default). Those with `stream: true` take `--stream`
 * too (the TypeScript formatter always does).
 */
let FORMATTERS: readonly Formatter[] = [
  { name: "rust", program: RUST, stream: true },
  { name: "go", program: GO, stream: true },
  { name: "swift", program: SWIFT, stream: true },
  { name: "jvm", program: JVM, stream: true },
  { name: "python", program: PYTHON, script: [PYTHON_RUNNER], stream: true },
  { name: "zig", program: ZIG, stream: true },
  { name: "ocaml", program: OCAML, stream: true },
  { name: "blood", program: BLOOD, stream: true },
]

/** The external formatters for a batch: those that take `--stream`, if it is formatted as streams. */
const formattersFor = (options: Options): readonly Formatter[] => (options.stream === true ? FORMATTERS.filter((f) => f.stream === true) : FORMATTERS)

/** An external formatter's outputs. */
function externalFormat(f: Formatter, dir: string, cases: readonly Uint8Array[], style: Style, options: Options): Out[] {
  if (cases.length === 0) return []
  const args = f.args?.(style, options) ?? ["--format", style, "--indent", String(options.indent), "--width", String(options.width)]
  return external(f.program, [...(f.script ?? []), ...args, ...streamFlag(options)], dir, cases).map((line) => {
    const r = parseOut<string>(line)
    return r.ok ? { ok: true, text: r.json } : r
  })
}

const describeOut = (o: Out | undefined) => (o === undefined ? "-" : o.ok ? show(o.text) : o.crash !== undefined ? `CRASH ${o.crash}` : `err ${o.error}`)
/** The same text, or the same error at the same place (spec §8). */
const same = (a: Out, b: Out) => (a.ok ? b.ok && a.text === b.text : !b.ok && a.crash === undefined && b.crash === undefined && a.error === b.error)

/**
 * Every property of §11 for each case, in each layout: TypeScript's
 * formatter and the external ones agree with Lean's model byte for byte,
 * the output keeps the values (and in pretty every comment, in order),
 * formatting it again changes nothing, minimised formatted as pretty is
 * compact formatted as pretty and the pretty file without its comments and
 * blank lines, and the layouts' own rules hold (`layoutFailures`, on Lean's
 * output). Returns the failures of each case.
 */
export function checkFormat(dir: string, cases: readonly Uint8Array[], options: Options): Failure[][] {
  const failures: Failure[][] = cases.map(() => [])
  const formatters = formattersFor(options)
  /** The formatters compared with Lean's: TypeScript's, then the external ones. */
  const names = ["typescript", ...formatters.map((f) => f.name)]
  /** A failure for each formatter whose output differs from Lean's. */
  const compare = (i: number, what: string, lean: Out, others: readonly Out[]) =>
    names.forEach((name, k) => {
      const o = others[k]!
      if (!same(lean, o)) failures[i]!.push({ check: `${name} ≠ lean: ${what}`, detail: `lean       ${describeOut(lean)}\n${name.padEnd(10)} ${describeOut(o)}` })
    })
  /** Lean's outputs, and those of the formatters in `names`. */
  const formatAll = (d: string, inputs: readonly Uint8Array[], style: Style): [Out[], Out[][]] => [
    externalFormat(LEAN_FORMATTER, d, inputs, style, options),
    [inputs.map((c) => tsFormat(c, style, options)), ...formatters.map((f) => externalFormat(f, d, inputs, style, options))],
  ]
  const outs = new Map<Style, Out[]>()
  for (const style of STYLES) {
    const [lean, others] = formatAll(join(dir, "input"), cases, style)
    outs.set(style, lean)
    lean.forEach((t, i) => {
      if (t.crash) failures[i]!.push({ check: `crash: lean ${style}`, detail: t.crash })
      names.forEach((name, k) => {
        const crash = others[k]![i]!.crash
        if (crash) failures[i]!.push({ check: `crash: ${name} ${style}`, detail: crash })
      })
      compare(i, style, t, others.map((o) => o[i]!))
      if (t.ok) failures[i]!.push(...layoutFailures(style, utf8.decode(cases[i]!), t.text, options))
    })
  }

  // Round two, on Lean's outputs: each layout again (idempotence), and compact and minimised as pretty.
  const accepted = cases.flatMap((_, i) => (STYLES.every((s) => outs.get(s)![i]!.ok) ? [i] : []))
  const text = (s: Style, i: number) => (outs.get(s)![i] as { text: string }).text
  const inputsOf = new Map<Style, Uint8Array[]>()
  /** Every formatter's output, Lean's first, for each accepted case. */
  const again = (input: Style, style: Style): (readonly Out[])[] => {
    const inputs = inputsOf.get(input) ?? accepted.map((i) => enc.encode(text(input, i)))
    inputsOf.set(input, inputs)
    const [lean, others] = formatAll(join(dir, input), inputs, style)
    return accepted.map((i, k) => {
      const all = [lean[k]!, ...others.map((o) => o[k]!)]
      compare(i, `${input} → ${style}`, all[0]!, all.slice(1))
      return all
    })
  }
  const allNames = ["lean", ...names]
  for (const style of STYLES) {
    again(style, style).forEach((all, k) => {
      const i = accepted[k]!
      const out = text(style, i)
      all.forEach((o, n) => {
        if (!o.ok || o.text !== out) failures[i]!.push({ check: `idempotence: ${style} (${allNames[n]})`, detail: `once  ${show(out)}\ntwice ${describeOut(o)}` })
      })
    })
  }
  const fromCompact = again("compact", "pretty")
  again("minimised", "pretty").forEach((all, k) => {
    const i = accepted[k]!
    all.forEach((m, n) => {
      const c = fromCompact[k]![n]!
      if (!same(m, c)) failures[i]!.push({ check: `minimised → pretty (${allNames[n]})`, detail: `pretty(minimised) ${describeOut(m)}\npretty(compact)   ${describeOut(c)}` })
    })
    // The pretty file without its comments and blank lines (spec §11; F15: the input formatted without its comments).
    const t = all[0]!
    if (t.ok) {
      const input = utf8.decode(cases[i]!)
      const { values } = parseDocument(input)
      const bare = format(values, { style: "pretty", indent: options.indent, width: options.width, stream: options.stream === true, source: input, comments: [] })
      if (withoutBlankLines(t.text) !== withoutBlankLines(bare)) {
        failures[i]!.push({ check: "minimised → pretty = pretty without comments", detail: `pretty(minimised)  ${show(t.text)}\npretty, no comments ${show(bare)}` })
      }
    }
  })
  return failures
}

// ── value writers ────────────────────────────────────────────

/**
 * What a value writer wrote for a case: each value alone (no line break
 * after it), and, where the binding has a writer for them, the whole file
 * (one value alone, more each followed by a comma; spec §6, §11) or a stream
 * (every value followed by a comma); or why it couldn't. With `--stream`
 * (spec §11), the file is written as a stream: a single value is followed
 * by a comma too.
 */
type Written =
  | { readonly ok: true; readonly values: readonly string[]; readonly file?: string | null; readonly stream?: string | null }
  | { readonly ok: false; readonly reason: string }

function externalWritten(program: string, args: readonly string[], dir: string, cases: readonly Uint8Array[]): Written[] {
  return external(program, args, dir, cases).map((line) => {
    const r = parseOut<{ values: string[]; file?: string | null; stream?: string | null }>(line)
    return r.ok ? { ok: true, ...r.json } : { ok: false, reason: "crash" in r ? r.crash : r.error }
  })
}

const describeValues = (w: Written) => (w.ok ? JSON.stringify(w.values) : `err ${w.reason}`)

/**
 * A value writer that is a separate program, and its arguments for a layout
 * and options (undefined: it can't be given them); `--stream` goes after
 * them in a batch written as streams.
 */
interface Writer {
  readonly name: string
  readonly program: string
  readonly args: (style: Style, options: Options) => readonly string[] | undefined
  /** What it writes in a layout besides the single values: the whole file, the values as a stream. It must, or it isn't compared. */
  readonly gives: (style: Style) => readonly ("file" | "stream")[]
  /**
   * Whether it takes `--stream` (spec §11: its `"file"` is then the values
   * written as a stream, a comma after a single one too). A batch written as
   * streams runs only the writers that do; set it here when a runner learns
   * the flag.
   */
  readonly stream?: boolean
}

/**
 * The value writers compared with Lean's: Rust's `to_string`,
 * `to_string_minimised` and `to_string_all` (`fuzz_runner --write`), Roc's
 * `Encode.to_str`, `Encode.minimised`, `Encode.stream` and
 * `Encode.stream_minimised` (`runner.roc --write`), neither with a pretty
 * writer from values; and Go's `FormatValue` and `FormatValues` in every
 * layout, with every option (`go-runner --write`); Swift's `stringify` and
 * `stringifyAll` in every layout (`swift-runner --write`); and the JVM's
 * `Haus.write` and `Haus.writeAll` in every layout, with every option
 * (`jvm-runner --write`); and Python's `haus.stringify` and
 * `haus.stringify_all`, the same (`python/fuzz/runner.py --write`).
 * TypeScript's `stringify` and `format` run in this process.
 */
let WRITERS: readonly Writer[] = [
  { name: "rust", program: RUST, args: (s) => (s === "pretty" ? undefined : ["--write", s]), gives: (s) => (s === "compact" ? ["file", "stream"] : []), stream: true },
  // Its stream writers put a comma after every value already: `--stream` changes nothing, and `"stream"` stays the key.
  { name: "roc", program: ROC, args: (s) => (s === "pretty" ? undefined : ["--write", s]), gives: () => ["stream"], stream: true },
  { name: "go", program: GO, args: (s, o) => ["--write", s, "--indent", String(o.indent), "--width", String(o.width)], gives: () => ["file"], stream: true },
  { name: "swift", program: SWIFT, args: (s, o) => ["--write", s, "--indent", String(o.indent), "--width", String(o.width)], gives: () => ["file"], stream: true },
  { name: "jvm", program: JVM, args: (s, o) => ["--write", s, "--indent", String(o.indent), "--width", String(o.width)], gives: () => ["file"], stream: true },
  { name: "python", program: PYTHON, args: (s, o) => [PYTHON_RUNNER, "--write", s, "--indent", String(o.indent), "--width", String(o.width)], gives: () => ["file"], stream: true },
  { name: "zig", program: ZIG, args: (s, o) => ["--write", s, "--indent", String(o.indent), "--width", String(o.width)], gives: () => ["file"], stream: true },
  { name: "ocaml", program: OCAML, args: (s, o) => ["--write", s, "--indent", String(o.indent), "--width", String(o.width)], gives: () => ["file"], stream: true },
  { name: "blood", program: BLOOD, args: (s, o) => ["--write", s, "--indent", String(o.indent), "--width", String(o.width)], gives: () => ["file"], stream: true },
]

/** Lean's layout argument: pretty with the options. */
const leanLayout = (style: Style, o: Options) => (style === "pretty" ? ["pretty", String(o.indent), String(o.width)] : [style])

/**
 * The value writers on the values of the cases that parse (no source text,
 * so numbers are normalized and byte strings lowercase), in each layout and
 * with the batch's options, against Lean's layout writers (`haus-ref
 * --write-batch`: spec/lean/Haus/Layout, proven to parse back): TypeScript's
 * `stringify` and `format` and the writers of `WRITERS` must write each
 * value, and the file or stream where they have a writer for it, byte for
 * byte as Lean does. Lean's text is also read back without any writer: it
 * must hold the values and keep the layout's rules (`layoutRules`), which
 * checks the checks. A batch written as streams (`options.stream`) passes
 * `--stream` to Lean and to the writers that take it (the others don't
 * run): `"file"` is then the values written as a stream (a comma after a
 * single value too), compared with Lean's; `"stream"` stays what a writer
 * that always writes a stream writes.
 */
export function checkWriters(dir: string, cases: readonly Uint8Array[], options: Options): Failure[][] {
  const failures: Failure[][] = cases.map(() => [])
  const parsed = cases.map((c) => {
    try {
      return parseAll(utf8.decode(c))
    } catch {
      return undefined
    }
  })
  const input = join(dir, "input")
  const asStream = options.stream === true
  // A single value written alone is never followed by a comma, also in a batch written as streams.
  const alone = { ...options, stream: false }
  for (const style of STYLES) {
    const lean = externalWritten(LEAN, ["--write-batch", ...leanLayout(style, options), ...streamFlag(options)], input, cases)
    const writers = WRITERS.flatMap((w) => {
      const args = w.args(style, options)
      return args && (!asStream || w.stream === true) ? [{ name: w.name, gives: w.gives(style), out: externalWritten(w.program, [...args, ...streamFlag(options)], input, cases) }] : []
    })
    const opts = { style, indent: options.indent, width: options.width }
    parsed.forEach((values, i) => {
      if (!values) return
      const fail = (check: string, detail: string) => failures[i]!.push({ check: `${check} (${style})`, detail })
      const reference = lean[i]!
      if (!reference.ok) return fail("writer: lean rejects", `err ${reference.reason}`)
      let ts: Written
      try {
        ts = { ok: true, values: values.map((v) => stringify(v, opts)), file: format(values, { ...opts, stream: asStream }) }
      } catch (e) {
        ts = { ok: false, reason: String(e) }
      }
      // What the writers that always write a stream write (Rust's `to_string_all`, Roc's `Encode.stream`; compact and minimised).
      const stream = reference.values.map((v) => v + ",\n").join("")
      for (const { name, gives, out } of [{ name: "typescript", gives: ["file"], out: ts } as const, ...writers.map((w) => ({ name: w.name, gives: w.gives, out: w.out[i]! }))]) {
        if (describeValues(out) !== describeValues(reference)) {
          fail(`writer: ${name} ≠ lean`, `lean       ${describeValues(reference)}\n${name.padEnd(10)} ${describeValues(out)}`)
        }
        if (!out.ok) continue
        for (const part of gives) if (out[part] == null) fail(`writer ${part}: ${name} gives none`, "")
        if (out.file != null && out.file !== reference.file) fail(`writer file: ${name} ≠ lean`, `lean       ${show(reference.file!)}\n${name.padEnd(10)} ${show(out.file)}`)
        if (out.stream != null && out.stream !== stream) fail(`writer stream: ${name} ≠ lean`, `lean       ${show(stream)}\n${name.padEnd(10)} ${show(out.stream)}`)
      }
      // Lean's text, read back without any writer.
      reference.values.forEach((text, j) => {
        const one = valuesOf(text)
        if (one !== JSON.stringify([canonical(values[j]!)])) fail("writer values", `${show(text)} reads as ${one ?? "not haus"}, not ${canonical(values[j]!)}`)
        if (style !== "pretty" && /[\n\r\u2028\u2029]/.test(text)) fail("writer lines", show(text))
        for (const [check, detail] of layoutRules(style, text, alone)) fail(`writer ${check}`, detail)
      })
      const file = reference.file!
      if (valuesOf(file) !== JSON.stringify(values.map(canonical))) fail("writer file values", `${show(file)} reads as ${valuesOf(file) ?? "not haus"}`)
      for (const [check, detail] of layoutRules(style, file, options)) fail(`writer file ${check}`, detail)
    })
  }
  return failures
}

// ── run ──────────────────────────────────────────────────────

type Checker = (dir: string, cases: readonly Uint8Array[]) => Failure[][]

/**
 * The smallest input that still fails `check`, found by removing ever
 * smaller slices (delta debugging), each round checked as one batch.
 */
function shrink(bytes: Uint8Array, check: string, run: Checker): Uint8Array {
  let best = bytes
  let size = Math.max(1, best.length >> 1)
  for (let round = 0; round < 300 && best.length > 1 && mayShrink(); round++) {
    const candidates: Uint8Array[] = []
    for (let at = 0; at < best.length; at += size) candidates.push(Uint8Array.from([...best.subarray(0, at), ...best.subarray(at + size)]))
    const results = run(dir("shrink"), candidates)
    const i = results.findIndex((fs) => fs.some((f) => f.check === check))
    if (i >= 0) best = candidates[i]!
    else if (size > 1) size >>= 1
    else break
  }
  return best
}

let outDir = "fuzz/.out"
const dir = (name: string) => join(outDir, "format", name)

/** Every layout's output of every formatter, Lean's first, for a report. */
function outputs(bytes: Uint8Array, options: Options): string {
  return STYLES.flatMap((style) => {
    const lean = describeOut(externalFormat(LEAN_FORMATTER, dir("report"), [bytes], style, options)[0])
    const ts = `  ${"".padEnd(9)} ${"typescript".padEnd(10)} ${describeOut(tsFormat(bytes, style, options))}`
    const others = formattersFor(options).map((f) => `  ${"".padEnd(9)} ${f.name.padEnd(10)} ${describeOut(externalFormat(f, dir("report"), [bytes], style, options)[0])}`)
    return [`  ${style.padEnd(9)} ${"lean".padEnd(10)} ${lean}`, ts, ...others]
  }).join("\n")
}

const OPTIONS: readonly Options[] = [{ indent: 4, width: 40 }, { indent: 1, width: 100 }, { indent: 2, width: 20 }, { indent: 8, width: 60 }, { indent: 0, width: 0 }]

export async function run(argv: readonly string[]): Promise<number> {
  const { values: args } = parseArgs({
    args: [...argv],
    strict: false,
    options: {
      count: { type: "string", default: "2000" },
      seed: { type: "string", default: String(Date.now() % 1_000_000) },
      out: { type: "string", default: "fuzz/.out" },
      batch: { type: "string", default: "1000" },
      runners: { type: "string" },
    },
  })
  const count = Number(args.count)
  const seed = Number(args.seed)
  const batch = Number(args.batch)
  outDir = String(args.out)
  claimFolder(outDir)
  // `--runners rust,go,zig`: only these external formatters and writers. Lean and TypeScript always run, named or not.
  if (typeof args.runners === "string") {
    const names = args.runners.split(",")
    const all = new Set(["lean", "typescript", ...[...FORMATTERS, ...WRITERS].map((x) => x.name)])
    const unknown = names.filter((n) => !all.has(n))
    if (unknown.length > 0) throw new Error(`unknown runner ${unknown.join(", ")} (${[...all].join(", ")})`)
    FORMATTERS = FORMATTERS.filter((f) => names.includes(f.name))
    WRITERS = WRITERS.filter((w) => names.includes(w.name))
  }
  const suite = join(root, "test-suite")
  const seeds = [join(suite, "valid"), join(suite, "format/cases"), join(suite, "format/examples")].flatMap((d) =>
    readdirSync(d).filter((f) => f.endsWith(".haus")).map((f) => new Uint8Array(readFileSync(join(d, f)))))

  const rng = new Rng(seed)
  const started = Date.now()
  /** Per check: how many cases failed it, and the shrunk inputs (at most a few per check). */
  const found = new Map<string, { count: number; inputs: Map<string, { bytes: Uint8Array; options: Options; formatter: boolean; failure: Failure }> }>()
  let accepted = 0
  let comments = 0
  let streams = 0
  let streamBatches = 0
  const MAX_SHRUNK = 3

  console.log(
    `seed ${seed}: ${count} documents through the lean (reference), typescript${FORMATTERS.map((f) => `, ${f.name}`).join("")} formatters (pretty, compact, minimised), their values through the lean, typescript${WRITERS.map((w) => `, ${w.name}`).join("")} writers`,
  )
  for (let done = 0; done < count; done += batch) {
    // Most batches use the default options; some another indentation and width.
    // A batch formatted as streams runs only the formatters and writers with `stream: true`: to
    // add a runner, make it take `--stream` after its mode's arguments and set it in FORMATTERS / WRITERS.
    // Every fourth batch, the second first, is formatted and written as streams
    // (`--stream`, spec §11), by Lean, TypeScript and the runners that take it.
    const asStream = Math.floor(done / batch) % 4 === 1
    if (asStream) streamBatches++
    const options: Options = { ...(rng.chance(0.7) ? { indent: 2, width: 80 } : rng.pick(OPTIONS)), stream: asStream }
    const cases = Array.from({ length: Math.min(batch, count - done) }, () => formatInput(rng, seeds))
    const formatRun: Checker = (d, cs) => checkFormat(d, cs, options)
    const writeRun: Checker = (d, cs) => checkWriters(d, cs, options)
    const results = [formatRun(dir("cases"), cases), writeRun(dir("cases"), cases)]
    cases.forEach((c, i) => {
      try {
        const doc = parseDocument(utf8.decode(c))
        accepted++
        if (doc.comments.length > 0) comments++
        if (doc.values.length > 1) streams++
      } catch {}
      results.forEach((rs, kind) => {
        for (const f of rs[i]!) {
          const entry = found.get(f.check) ?? { count: 0, inputs: new Map() }
          found.set(f.check, entry)
          entry.count++
          if (entry.inputs.size >= MAX_SHRUNK) continue
          noteFinding(f.check)
          const small = shrink(c, f.check, kind === 0 ? formatRun : writeRun)
          const key = show(Buffer.from(small).toString("latin1"))
          if (entry.inputs.has(key)) continue
          const failure = (kind === 0 ? formatRun : writeRun)(dir("shrink"), [small])[0]!.find((x) => x.check === f.check) ?? f
          entry.inputs.set(key, { bytes: small, options, formatter: kind === 0, failure })
        }
      })
    })
  }
  const seconds = (Date.now() - started) / 1000
  console.log(
    `${accepted} accepted (${comments} with comments, ${streams} streams), ${count - accepted} rejected; ` +
      `${streamBatches} of ${Math.ceil(count / batch)} batches formatted as streams (lean, typescript${FORMATTERS.filter((f) => f.stream).map((f) => `, ${f.name}`).join("")}); ${seconds.toFixed(1)} s`,
  )

  rmSync(join(outDir, "format", "failures"), { recursive: true, force: true })
  mkdirSync(join(outDir, "format", "failures"), { recursive: true })
  if (found.size === 0) {
    console.log("no disagreements")
    return 0
  }
  let n = 0
  for (const [check, { count: times, inputs }] of found) {
    console.log(`\nFAILED ${check}: ${times} cases`)
    for (const { bytes, options, formatter, failure } of inputs.values()) {
      const name = join(outDir, "format", "failures", String(n++))
      const report = [
        `check: ${check}`,
        `input: ${show(Buffer.from(bytes).toString("utf8"))}`,
        `options: indent ${options.indent}, width ${options.width}${options.stream === true ? ", stream" : ""}`,
        failure.detail,
        ...(formatter ? ["outputs:", outputs(bytes, options)] : []),
      ].join("\n")
      writeFileSync(`${name}.haus`, bytes)
      writeFileSync(`${name}.txt`, report + "\n")
      console.log(`(shrunk, saved to ${name}.haus)\n${report}`)
    }
  }
  return 1
}
