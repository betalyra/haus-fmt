/**
 * What to show when hovering a place in a data file: the value or record
 * key there, the type the schema expects (when the file has one) and the
 * type inferred from the file. Editors (the VS Code extension) and the
 * website use it.
 *
 *   const ctx = hoverContext(text, { file, type: "Root" })   // schema optional
 *   const info = hoverAt(ctx, offset)
 *   hoverMarkdown(info)   // for editors
 *   hoverText(info)       // plain text, for tooltips
 *
 * The markdown never lets the data or the schema write markdown: their text
 * is in code blocks and spans nothing in it can close, or escaped.
 *
 * Values of a `Secret` type, and everything inside them, are masked (spec
 * §15): the hover shows the schema's type, never the value.
 */
import { quoteText } from "./chars.js"
import { checkData, describeType } from "./check.js"
import { DEFAULT_LIMITS, Parser } from "./parser.js"
import { printShape, resolve, type Inference } from "./infer.js"
import { infer } from "./infer-schema.js"
import type { Definition, SchemaFile, Type } from "./schema-file.js"
import type { Value } from "./value.js"

export interface HoverContext {
  readonly values: readonly Value[]
  readonly inference: Inference
  /** The schema's type at each value, when the file has a schema. */
  readonly schemaTypes?: ReadonlyMap<Value, Type>
  /** Values of a `Secret` type (with a schema): they and what they contain are not shown. */
  readonly secrets?: ReadonlySet<Value>
}

/** Parse a data file (with locations) for hovering; with a schema, also find the schema's type at every value. */
export function hoverContext(text: string, schema?: { readonly file: SchemaFile; readonly type: string }): HoverContext {
  const values = new Parser(text, undefined, DEFAULT_LIMITS, true).parseSequence()
  return contextOf(values, schema)
}

/** Like `hoverContext`, for values already parsed with locations. */
export function contextOf(values: readonly Value[], schema?: { readonly file: SchemaFile; readonly type: string }): HoverContext {
  if (!schema) return { values, inference: infer(values) }
  const schemaTypes = new Map<Value, Type>()
  const secrets = new Set<Value>()
  checkData(schema.file, schema.type, values, {
    onValue: (v, t, secret) => {
      // The first type is the one written in the schema (`Secret String` before the `String` inside it).
      if (!schemaTypes.has(v)) schemaTypes.set(v, t)
      if (secret) secrets.add(v)
    },
  })
  // Never feed secret values into inference: an unlisted sibling could otherwise merge with them and reveal their tags.
  return { values, inference: infer(values, { exclude: secrets }), schemaTypes, secrets }
}

export interface HoverInfo {
  /** The hovered span: the record key, the variant's tag, or the whole value. UTF-16 offsets, `end` exclusive. */
  readonly start: number
  readonly end: number
  /** Set when a record key is hovered; `value` is then the field's value. */
  readonly key?: string
  readonly value: Value
  /** The type the schema expects here, and its definition when it is a named type. */
  readonly schema?: { readonly type: string; readonly definition?: Definition }
  /** The type inferred from every value at this position in the file. */
  readonly inferred?: { readonly type: string; readonly occurrences: number }
  /** A note on the value: the prelude or std/time type of a tag, or a number a float can't hold exactly. */
  readonly note?: string
  /** The value is (inside) a `Secret`: show nothing about it but its schema type. */
  readonly secret?: true
}

interface Hit {
  readonly value: Value
  readonly key?: string
  readonly span: readonly [number, number]
  /** Inside a value of a `Secret` type. */
  readonly secret: boolean
}

/** The innermost value (or record key) at `offset`. */
function find(v: Value, offset: number, secrets: ReadonlySet<Value> | undefined, inSecret = false): Hit | undefined {
  if (v.start === undefined || v.end === undefined || offset < v.start || offset >= v.end) return undefined
  const secret = inSecret || (secrets?.has(v) ?? false)
  const inner = (items: Iterable<Value>) => {
    for (const x of items) {
      const hit = find(x, offset, secrets, secret)
      if (hit) return hit
    }
    return undefined
  }
  switch (v.kind) {
    case "record":
      for (const [key, span] of v.keySpans ?? []) {
        if (offset >= span[0] && offset < span[1]) {
          const value = v.fields.get(key)!
          return { value, key, span, secret: secret || (secrets?.has(value) ?? false) }
        }
      }
      return inner(v.fields.values()) ?? { value: v, span: [v.start, v.end], secret }
    case "array":
      return inner(v.items) ?? { value: v, span: [v.start, v.end], secret }
    case "variant": {
      const tagEnd = v.start + v.tag.length
      if (offset < tagEnd) return { value: v, span: [v.start, tagEnd], secret }
      return inner(v.args) ?? { value: v, span: [v.start, v.end], secret }
    }
    default:
      return { value: v, span: [v.start, v.end], secret }
  }
}

/** Prelude and std/time tags. */
export const TAG_NOTES: Readonly<Record<string, string>> = {
  True: "Bool (prelude)",
  False: "Bool (prelude)",
  None: "Maybe a (prelude): no value",
  Some: "Maybe a (prelude): a value",
  Ok: "Result e a (prelude): success",
  Err: "Result e a (prelude): failure",
  Date: "Date (std/time): RFC 3339 full-date",
  Time: "Time (std/time): RFC 3339 partial-time",
  DateTime: "DateTime (std/time): date and time, no zone",
  Instant: "Instant (std/time): an exact point in time (RFC 3339)",
  ZonedDateTime: "ZonedDateTime (std/time): instant + IANA zone (RFC 9557)",
  Duration: "Duration (std/time): ISO 8601 duration",
  YearMonth: "YearMonth (std/time): 2026-11",
  TimeZone: "TimeZone (std/time): IANA zone, Europe/Lisbon",
  NaN: "Float64 (prelude): not a number",
  Infinity: "Float64 (prelude): +∞",
  NegInfinity: "Float64 (prelude): −∞",
}

function note(v: Value): string | undefined {
  if (v.kind === "variant") return TAG_NOTES[v.tag]
  if (v.kind === "number") {
    const text = v.text.replaceAll("_", "")
    if (!/^-?\d+(\.\d+)?$/.test(text)) return undefined // hex, binary and exponents: no note
    const asFloat = Number(text)
    // Trailing zeros don't count: 30.30 is the float 30.3 exactly.
    const canonical = (t: string) => (t.includes(".") ? t.replace(/\.?0+$/, "") : t)
    const exact = text.includes(".") ? canonical(text) === canonical(String(asFloat)) : Number.isSafeInteger(asFloat)
    return exact ? undefined : `As a Float64 this would be ${asFloat} (not exact; use Decimal or Int).`
  }
  return undefined
}

/** What to show for `offset`, if there is a value there. */
export function hoverAt(ctx: HoverContext, offset: number, options: { readonly width?: number } = {}): HoverInfo | undefined {
  for (const top of ctx.values) {
    const hit = find(top, offset, ctx.secrets)
    if (!hit) continue
    // A secret shows only its schema type: no inferred type (it may list tags of the data) and no note on the value.
    // When a schema type exists, omit inferred type so nothing outside the schema is exposed.
    const type = ctx.schemaTypes?.get(hit.value)
    const rawShape = hit.secret || type !== undefined ? undefined : ctx.inference.shapeOf.get(hit.value)
    const shape = rawShape ? resolve(rawShape) : undefined
    const n = hit.secret ? undefined : note(hit.value)
    return {
      start: hit.span[0],
      end: hit.span[1],
      ...(hit.key === undefined ? {} : { key: hit.key }),
      value: hit.value,
      ...(type ? { schema: { type: describeType(type), ...(type.kind === "ref" ? { definition: type.instance.definition } : {}) } } : {}),
      ...(shape ? { inferred: { type: printShape(shape, { width: options.width ?? 80, context: ctx.inference.root }), occurrences: shape.occurrences } } : {}),
      ...(n ? { note: n } : {}),
      ...(hit.secret ? { secret: true as const } : {}),
    }
  }
  return undefined
}

const plural = (n: number, word: string) => `${n} ${word}${n === 1 ? "" : "s"}`

// ── markdown ─────────────────────────────────────────────────
// Data and schema text in a hover is never read as markdown: a key like
// `[x](https://…)` or one with backticks shows as written.

/** The longest run of backticks in `s`. */
const longestBackticks = (s: string): number => {
  let longest = 0
  for (const run of s.matchAll(/`+/g)) longest = Math.max(longest, run[0].length)
  return longest
}

/** `s` as a fenced code block whose fence is longer than any backtick run in it, so nothing in it closes the block. */
export function codeBlock(s: string, language = "haus-schema"): string {
  const fence = "`".repeat(Math.max(3, longestBackticks(s) + 1))
  return `${fence}${language}\n${s}\n${fence}\n\n`
}

/**
 * `s` as an inline code span: on one line (control, bidi and line-separator
 * characters escaped, spec §9.2), between backtick runs longer than any in it.
 */
export function codeSpan(s: string): string {
  const text = quoteText(s, Infinity)
  const ticks = "`".repeat(longestBackticks(text) + 1)
  // A span starting or ending with a backtick (or with a space at both ends) is padded with a space each side; the reader strips them.
  const pad = /^`|`$/.test(text) || (/^ [^]* $/.test(text) && /[^ ]/.test(text)) ? " " : ""
  return `${ticks}${pad}${text}${pad}${ticks}`
}

/** Plain text in markdown: every ASCII punctuation character backslash-escaped, control and bidi characters as `\u{…}`. */
const escapeMarkdown = (s: string): string => quoteText(s, Infinity).replace(/[!-/:-@[-`{-~]/g, "\\$&")

/** How a description shows the data's text: record keys, and the rest (a number's text, a tag). */
interface Show {
  readonly key: (key: string) => string
  readonly text: (text: string) => string
}

const PLAIN: Show = { key: (k) => quoteText(k, Infinity), text: (t) => t }
const MARKDOWN: Show = { key: codeSpan, text: escapeMarkdown }

/** What the value itself is: `record, 3 fields: a, b, c`. Keys are shown with control and bidi characters escaped. */
export function describeValue(v: Value): string {
  return describe(v, PLAIN)
}

function describe(v: Value, show: Show): string {
  switch (v.kind) {
    case "number": return `number ${show.text(v.text)}, an exact decimal`
    case "string": return `string, ${plural([...v.value].length, "character")}`
    case "bytes": return `bytes, ${plural(v.bytes.length, "byte")}`
    case "array": return `array, ${plural(v.items.length, "item")}`
    case "record": return `record, ${plural(v.fields.size, "field")}: ${[...v.fields.keys()].map(show.key).join(", ")}`
    case "variant": {
      const [first] = v.args
      const payload = v.args.length === 0 ? "no payload"
        : v.args.length === 1 && first?.kind === "record" ? `record payload (${plural(first.fields.size, "field")})`
        : plural(v.args.length, "positional argument")
      return `variant ${show.text(v.tag)}, ${payload}`
    }
  }
}

/**
 * Markdown for an editor hover: the types first (long hovers scroll), then
 * the value. Data and schema text is in code blocks and spans no text in it
 * can close, or escaped: it is never read as markdown (links, images, HTML).
 */
export function hoverMarkdown(info: HoverInfo): string {
  const parts: string[] = []
  if (info.schema) {
    parts.push(codeBlock(info.schema.definition ? info.schema.definition.source : info.schema.type))
    parts.push("_From the schema._\n\n---\n\n")
  } else if (info.inferred) {
    const seen = info.inferred.occurrences === 1 ? "1 value" : `${info.inferred.occurrences} values`
    parts.push(codeBlock(info.inferred.type), `_Inferred from this file (${seen} at this position)._\n\n---\n\n`)
  }
  const head = info.key === undefined ? "" : `**field** ${codeSpan(info.key)}\n\n`
  const [kind, rest] = info.secret ? ["secret", "(the value is not shown)"] : splitKind(describe(info.value, MARKDOWN))
  parts.push(`${head}**${kind}** ${rest}`)
  if (info.note) parts.push(`\n\n${escapeMarkdown(info.note)}`)
  return parts.join("")
}

/** `record, 2 fields: …` as `record` and the rest. */
const splitKind = (description: string): [string, string] => {
  const space = description.indexOf(" ")
  return [description.slice(0, space), description.slice(space + 1)]
}

/** Lines of a definition a tooltip shows; a longer one ends in `…`. */
const DEFINITION_LINES = 12

/**
 * Plain text for a tooltip: `status: Status`, a line of detail, and for a
 * named type its definition (without its comment, which gave the detail).
 */
export function hoverText(info: HoverInfo): string {
  const type = info.schema?.type ?? info.inferred?.type ?? (info.secret ? "secret" : describeValue(info.value))
  const lines = [info.key === undefined ? type : `${quoteText(info.key, Infinity)}: ${type}`]
  const definition = info.schema?.definition
  const doc = definition?.doc.trim()
  if (doc) lines.push(doc.split("\n")[0]!)
  // "Instant (std/time): an exact point…" → "std/time: an exact point…": the type is on the first line already.
  else if (info.note) lines.push(info.note.replace(/^[^(]+\((prelude|std\/time)\)/, "$1"))
  if (definition) {
    const source = definition.source.split("\n")
    const start = source.findIndex((l) => !l.trim().startsWith("//"))
    // Indented as the definition's first line is (in the file, after its comment).
    const indent = start === -1 ? 0 : /^ */.exec(source[start]!)![0].length
    const body = start === -1 ? [] : source.slice(start).map((l) => l.replace(new RegExp(`^ {0,${indent}}`), ""))
    lines.push(...(body.length > DEFINITION_LINES ? [...body.slice(0, DEFINITION_LINES - 1), "…"] : body))
  }
  return lines.join("\n")
}
