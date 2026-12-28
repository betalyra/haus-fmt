/**
 * The rules of spec §11 that a formatted text must keep, checked without any formatter's word for it. For format.ts, and
 * for the new fuzzer's format mode (../next).
 */
import { canonical, format, parseAll, parseDocument, type Value } from "../../typescript/packages/haus/dist/index.js"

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

/** A property that doesn't hold for an input: which one, and what was seen. */
export interface Failure {
  readonly check: string
  readonly detail: string
}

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

export const show = (s: string) => JSON.stringify(s)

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
