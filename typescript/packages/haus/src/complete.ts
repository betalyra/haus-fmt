/**
 * Completion in data files: from their schema (field names inside records,
 * tags and values where a value goes) and from the file itself (what stands
 * at similar places), so it helps without a schema too.
 *
 * While you type, the text is rarely valid haus (`{ id: 1, qua|`), so this
 * doesn't parse it. `tokens` cuts any text into tokens, and `Nesting` tracks
 * which records, arrays and variant payloads a place is in (and the key in
 * each). The editor's other features on half-typed text use them too. Linear
 * in the text.
 */
import { BARE_KEY } from "./chars.js"
import { describeType } from "./check.js"
import { HausSyntaxError } from "./errors.js"
import { escaped } from "./format.js"
import { DEFAULT_LIMITS, Parser } from "./parser.js"
import type { Field, RecordType, SchemaFile, StdType, Type } from "./schema-file.js"

export interface Completion {
  readonly label: string
  readonly kind: "field" | "tag" | "value" | "snippet"
  /** Text to insert, as a snippet ($1, $0 for the cursor; `$`, `}` and `\` of the text itself escaped). */
  readonly insertText: string
  /** The type, or where the suggestion comes from, for the completion list. */
  readonly detail: string
  /** Sorts required fields before optional ones, each in the schema's order, and the file's own suggestions after the schema's. */
  readonly sortText: string
  /** What the text typed so far is compared with. */
  readonly filterText: string
  /** Where the text it replaces starts (it ends at the cursor): the word being typed, or inside the quotes of a string. */
  readonly start: number
}

// ── tokens ───────────────────────────────────────────────────

export interface Token {
  /** `single`: a `'…'` string, which haus doesn't have; `punct`: any other character. */
  readonly kind: "comment" | "string" | "block" | "bytes" | "single" | "word" | "number" | "punct"
  readonly start: number
  readonly end: number
  /** A comment, string or bytes that ends: false where the text (or for a string on one line, the line) ends first. */
  readonly closed: boolean
}

const isBlank = (c: string | undefined): boolean => c === " " || c === "\t" || c === "\n" || c === "\r"
const WORD = /[A-Za-z_][A-Za-z0-9_]*/y
const NUMBER = /[-0-9.][0-9A-Za-z_.+-]*/y

/** Where the text from `i` matched by the sticky `pattern` ends, at most at `to`; `i` if it doesn't match. */
const endOf = (pattern: RegExp, text: string, i: number, to: number): number => {
  pattern.lastIndex = i
  return pattern.test(text) ? Math.min(pattern.lastIndex, to) : i
}

/** The end of the quoted text whose content starts at `i`, or undefined if it isn't closed before `to` (or, on one line, before the line ends). */
const closing = (text: string, i: number, to: number, quote: string): number | undefined => {
  for (; i < to; i++) {
    const c = text[i]
    // An escaped line break doesn't carry a string on one line over to the next.
    if (c === "\\" && (quote.length === 3 || text[i + 1] !== "\n")) i++
    else if (quote.length === 3 ? text.startsWith(quote, i) : c === quote) return i + quote.length <= to ? i + quote.length : undefined
    else if (c === "\n" && quote.length === 1) return undefined
  }
  return undefined
}

/** The end of a block comment that starts at `i` (they nest), or undefined. */
const commentEnd = (text: string, i: number, to: number): number | undefined => {
  let depth = 0
  while (i + 1 < to) {
    if (text[i] === "/" && text[i + 1] === "*") depth++, (i += 2)
    else if (text[i] === "*" && text[i + 1] === "/") {
      i += 2
      if (--depth === 0) return i
    } else i++
  }
  return undefined
}

/** The end of the line at `i`, without its line break. */
const lineEnd = (text: string, i: number, to: number): number => {
  const nl = text.indexOf("\n", i)
  if (nl < 0 || nl >= to) return to
  return nl > i && text[nl - 1] === "\r" ? nl - 1 : nl
}

/** The tokens of any text between `from` and `to`, data or schema, valid or not: never fails. */
export function* tokens(text: string, from = 0, to: number = text.length): Generator<Token, void, undefined> {
  let i = from
  /** A `'` before this has no other one on its line. */
  let lone = from
  while (i < to) {
    const c = text[i]!
    if (isBlank(c)) {
      i++
      continue
    }
    const start = i
    const next = i + 1 < to ? text[i + 1] : undefined
    let kind: Token["kind"] = "punct"
    let end: number | undefined = i + 1
    // Where it ends if it isn't closed: for a string on one line, with the line (looked for only then).
    let open = to
    if (c === "/" && next === "/") {
      kind = "comment"
      const line = lineEnd(text, i, to)
      end = line === to ? undefined : line
    } else if (c === "/" && next === "*") {
      kind = "comment"
      end = commentEnd(text, i, to)
    } else if (c === '"' && i + 3 <= to && text.startsWith('"""', i)) {
      kind = "block"
      end = closing(text, i + 3, to, '"""')
    } else if (c === '"' || (c === "x" && next === '"')) {
      kind = c === "x" ? "bytes" : "string"
      end = closing(text, c === "x" ? i + 2 : i + 1, to, '"')
      if (end === undefined) open = lineEnd(text, i, to)
    } else if (c === "'" && i >= lone) {
      // Only a pair on one line is meant as a string.
      const close = closing(text, i + 1, to, "'")
      if (close !== undefined) (kind = "single"), (end = close)
      else lone = lineEnd(text, i, to)
    } else if (/[A-Za-z_]/.test(c)) (kind = "word"), (end = endOf(WORD, text, i, to))
    else if (/[-0-9.]/.test(c)) (kind = "number"), (end = endOf(NUMBER, text, i, to))
    i = end ?? open
    yield { kind, start, end: i, closed: end !== undefined }
  }
}

// ── where a place is ─────────────────────────────────────────

/** A record, array or argument list that is open at a place, or the file itself. */
export interface Frame {
  readonly kind: "file" | "record" | "array" | "args"
  /** The tag whose payload it is. */
  readonly tag: string | undefined
  /** Where it starts: at its bracket. */
  readonly start: number
  /** What comes next: an entry, its `:`, its value, or (the entry is complete) a comma. */
  state: "entry" | "colon" | "value" | "done"
  /** A record's keys that have a value (or a `:`). */
  readonly keys: Set<string>
  /** The key of the record's entry. */
  key: string | undefined
  /** How many entries of a list are before this one. */
  index: number
  /** The tag just read, whose payload may follow. */
  payloadOf: string | undefined
  /** The entry has read as haus so far: nothing missing or out of place. */
  clean: boolean
}

/** What a token is where it stands. */
export type Role = "key" | "value" | "payload" | "colon" | "comma" | "close" | "comment" | "stray"

/** More open brackets than this are not followed. */
const MAX_OPEN = 10_000

const isUpperWord = (text: string, t: Token): boolean => t.kind === "word" && /[A-Z]/.test(text[t.start]!)

/** The key a token writes: a bare word, or a quoted key. */
const keyOf = (text: string, t: Token): string => {
  if (t.kind === "word") return text.slice(t.start, t.end)
  const written = text.slice(t.start, t.end)
  if (!written.includes("\\")) return written.slice(1, t.closed ? -1 : undefined)
  try {
    return new Parser(written).basicStringAt(0).value
  } catch (e) {
    if (e instanceof HausSyntaxError) return written.slice(1, -1)
    throw e
  }
}

/** Follows the tokens of a data file: which records, arrays and payloads are open, and what comes next. Forgiving: it reads on after any mistake. */
export class Nesting {
  readonly frames: Frame[] = [{ kind: "file", tag: undefined, start: 0, state: "entry", keys: new Set(), key: undefined, index: 0, payloadOf: undefined, clean: true }]
  private readonly open = { file: 1, record: 0, array: 0, args: 0 }

  constructor(readonly text: string) {}

  get top(): Frame {
    return this.frames[this.frames.length - 1]!
  }

  /** Too deep to follow. */
  get lost(): boolean {
    return this.frames.length > MAX_OPEN
  }

  /** The next token: what it is there. */
  step(t: Token): Role {
    if (t.kind === "comment") return "comment"
    const f = this.top
    const tag = f.payloadOf
    f.payloadOf = undefined
    const c = t.kind === "punct" ? this.text[t.start]! : ""
    switch (c) {
      case "{":
      case "(":
        if (tag !== undefined) return this.push(c === "{" ? "record" : "args", tag, t, "payload")
        if (c === "{") return this.value(f, t, "record")
        f.clean = false
        return this.push("args", undefined, t, "stray")
      case "[":
        return this.value(f, t, "array")
      case "}":
        return this.pop("record")
      case "]":
        return this.pop("array")
      case ")":
        return this.pop("args")
      case ",":
        if (f.state !== "done") f.clean = false
        Object.assign(f, { state: "entry", key: undefined, index: f.index + 1, clean: true })
        return "comma"
      case ":":
      case "=":
        if (f.kind !== "record" || f.key === undefined || f.state === "entry" || f.state === "value") break
        if (c === "=" || f.state !== "colon") f.clean = false
        f.keys.add(f.key)
        f.state = "value"
        return "colon"
    }
    if (t.kind === "punct") {
      f.clean = false
      return "stray"
    }
    if (f.kind === "record" && f.state !== "value") {
      // A key: after a forgotten comma too, and in place of one that got no value.
      if (t.kind === "block" || t.kind === "bytes" || t.kind === "number" || isUpperWord(this.text, t)) {
        f.clean = false
        return "stray"
      }
      f.clean &&= f.state === "entry" && t.kind !== "single" && t.closed
      f.key = keyOf(this.text, t)
      f.state = "colon"
      return "key"
    }
    return this.value(f, t, undefined)
  }

  /** A value starts: one more entry of a list whose comma is missing too. */
  private value(f: Frame, t: Token, opens: "record" | "array" | undefined): Role {
    if (f.kind === "record") {
      if (f.state !== "value") f.clean = false
    } else if (f.state === "done") (f.index++, (f.clean = false))
    f.state = "done"
    if (opens !== undefined) return this.push(opens, undefined, t, "value")
    if (isUpperWord(this.text, t)) f.payloadOf = this.text.slice(t.start, t.end)
    else {
      // A lowercase word is no value: the next key, if a `:` follows it.
      if (t.kind === "word" || t.kind === "single" || !t.closed) f.clean = false
      if (f.kind === "record" && t.kind === "word") f.key = this.text.slice(t.start, t.end)
    }
    return "value"
  }

  private push(kind: "record" | "array" | "args", tag: string | undefined, t: Token, role: Role): Role {
    this.open[kind]++
    this.frames.push({ kind, tag, start: t.start, state: "entry", keys: new Set(), key: undefined, index: 0, payloadOf: undefined, clean: true })
    return role
  }

  /** A closing bracket closes the innermost one of its kind, with what is open inside it. */
  private pop(kind: "record" | "array" | "args"): Role {
    if (this.open[kind] === 0) {
      this.top.clean = false
      return "stray"
    }
    let clean = true
    for (;;) {
      const f = this.frames.pop()!
      this.open[f.kind]--
      if (f.kind === kind) break
      clean = false
    }
    if (!clean) this.top.clean = false
    return "close"
  }
}

/** The place of a cursor: what is open there and what comes next. */
export interface Place {
  /** From the file to the innermost open bracket. */
  readonly frames: readonly Frame[]
  /** Whether a key or a value goes here; undefined where neither does (after a value on its line). */
  readonly expects: "key" | "value" | undefined
  /** Whether the entry starts on the cursor's line only because one is due there (a new line). */
  readonly newLine: boolean
  /** Where the word before the cursor starts, or the content of the string the cursor is in. */
  readonly start: number
  /** The cursor is inside a `"…"` string. */
  readonly inString: boolean
}

/** The place at `offset` of a data text; undefined inside comments, block strings and bytes, and where too much is open. */
export function placeAt(text: string, offset: number): Place | undefined {
  // The word being typed is replaced by the completion; read up to its start.
  let start = offset
  while (start > 0 && /[A-Za-z0-9_]/.test(text[start - 1]!)) start--
  const nesting = new Nesting(text)
  let last = 0
  let inString = false
  for (const t of tokens(text, 0, offset)) {
    if (!t.closed && t.end === offset) {
      if (t.kind !== "string") return undefined
      inString = true
      start = t.start + 1
      break
    }
    if (t.start >= start) break
    nesting.step(t)
    if (nesting.lost) return undefined
    if (t.kind !== "comment") last = t.end
  }
  const f = nesting.top
  const newLine = text.slice(last, start).includes("\n")
  const due = f.state === "entry" || (f.state === "done" && newLine)
  const expects = f.kind === "record" ? (f.state === "value" ? "value" : due ? "key" : undefined) : due ? "value" : undefined
  return { frames: nesting.frames, expects, newLine, start, inString }
}

// ── from the schema ──────────────────────────────────────────

const MAX_CHAIN = 10_000

/** The type a value is written as: through references, and through `Secret` (the same data as its type). */
const resolve = (t: Type): Type => {
  for (let i = 0; (t.kind === "ref" || t.kind === "secret") && i < MAX_CHAIN; i++) t = t.kind === "ref" ? t.instance.body : t.item
  return t
}

/** Whether a value of the type is a secret: `Secret` stands before it, through names. */
const isSecret = (t: Type): boolean => {
  for (let i = 0; t.kind === "ref" && i < MAX_CHAIN; i++) t = t.instance.body
  return t.kind === "secret"
}

/** The record type inside a frame: a record, or the record payload of tag `tag`. */
function recordIn(type: Type, tag: string | undefined): RecordType | { kind: "map"; value: Type } | undefined {
  const t = resolve(type)
  if (tag === undefined) return t.kind === "record" ? t : t.kind === "map" ? t : undefined
  if (t.kind !== "variant") return undefined
  const c = t.cases.find((x) => x.tag === tag)
  return c?.payload.kind === "record" ? c.payload.record : undefined
}

/** The type of positional argument `index` of `tag`. */
function argIn(type: Type, tag: string, index: number): Type | undefined {
  const t = resolve(type)
  if (t.kind === "maybe") return tag === "Some" && index === 0 ? t.item : undefined
  if (t.kind === "std" && t.name === tag) return index === 0 ? { kind: "builtin", name: "String" } : undefined
  if (t.kind !== "variant") return undefined
  const c = t.cases.find((x) => x.tag === tag)
  return c?.payload.kind === "positional" ? c.payload.items[index] : undefined
}

const fieldType = (r: RecordType | { kind: "map"; value: Type }, key: string | undefined): Type | undefined =>
  r.kind === "map" ? r.value : r.fields.find((f) => f.key === key)?.type

/** A key as the data writes it. */
const writeKey = (k: string): string => (BARE_KEY.test(k) ? k : escaped(k))

/** Text of the file or the schema inside a snippet. */
export const snippetText = (s: string): string => s.replace(/[\\$}]/g, "\\$&")

const pad = (n: number): string => String(n).padStart(4, "0")

/** The moment the suggestions for time values offer. */
interface Now {
  readonly Date: string
  readonly Time: string
  readonly DateTime: string
  readonly Instant: string
  readonly YearMonth: string
}

/** `now` as time values write it: an instant in UTC, the others in local time. */
const nowTexts = (now: Date): Now => {
  const two = (n: number) => String(n).padStart(2, "0")
  const YearMonth = `${String(now.getFullYear()).padStart(4, "0")}-${two(now.getMonth() + 1)}`
  const date = `${YearMonth}-${two(now.getDate())}`
  const time = `${two(now.getHours())}:${two(now.getMinutes())}:00`
  return { Date: date, Time: time, DateTime: `${date}T${time}`, Instant: `${now.toISOString().slice(0, 17)}00Z`, YearMonth }
}

/** The string each time value offers. */
const stdTexts = (now: Now): Readonly<Record<string, string>> => ({
  ...now,
  ZonedDateTime: "2026-01-31T09:00:00+00:00[Europe/Lisbon]",
  Duration: "PT30M",
  TimeZone: "Europe/Lisbon",
})

/** The string of a time value of this moment (`Date`), or an example (`Duration`). */
export const timeText = (name: StdType, now: Date): string => stdTexts(nowTexts(now))[name]!

/** A snippet for a record with its required fields. */
const recordSnippet = (fields: readonly Field[]): string => {
  const required = fields.filter((f) => !f.optional)
  return required.length === 0 ? "{ $0 }" : `{ ${required.map((f, i) => `${snippetText(writeKey(f.key))}: $${i + 1}`).join(", ")} }`
}

/** The name in a label: what is typed to get it. */
const bareName = (label: string): string => label.replace(/[ ({].*$/, "") || label

/** A `"""` text block: its lines and its closing quotes are indented one step more than the line it starts on. */
const TEXT_BLOCK = '"""\n  $0\n  """'

/** What can be written where a value of `type` goes. */
function values(type: Type, start: number, now: Now): Completion[] {
  const t = resolve(type)
  const detail = describeType(type)
  const value = (label: string, insertText: string, kind: Completion["kind"] = "value", sortText = `0${label}`): Completion =>
    ({ label, kind, insertText, detail, sortText, filterText: bareName(label), start })
  switch (t.kind) {
    case "builtin":
      switch (t.name) {
        case "Bool":
          return [value("True", "True", "tag"), value("False", "False", "tag")]
        case "String":
          return [value('"…"', '"$1"')]
        case "Bytes":
          return [value('x"…"', 'x"$1"')]
        default:
          return []
      }
    case "std": {
      const example = stdTexts(now)[t.name]
      return example === undefined ? [] : [value(`${t.name}(…)`, `${t.name}("\${1:${example}}")`, "tag")]
    }
    case "maybe":
      return [value("None", "None", "tag"), value("Some(…)", "Some($1)", "tag")]
    case "array":
      return [value("[…]", "[$0]")]
    case "record":
      return [value("{…}", recordSnippet(t.fields))]
    case "map":
      return [value("{…}", "{ $0 }")]
    case "variant":
      return t.cases.map((c, i): Completion => {
        const insertText =
          c.payload.kind === "none" ? c.tag
          : c.payload.kind === "record" ? `${c.tag} ${recordSnippet(c.payload.record.fields)}`
          : `${c.tag}(${c.payload.items.map((_, j) => `$${j + 1}`).join(", ")})`
        const label = c.payload.kind === "none" ? c.tag : c.payload.kind === "record" ? `${c.tag} {…}` : `${c.tag}(…)`
        return value(label, insertText, "tag", `0${pad(i)}`)
      })
    default:
      return []
  }
}

/** At most this many of a rule's examples are offered, and only short ones on one line. */
const MAX_EXAMPLES = 5
const MAX_EXAMPLE = 80

/** The `ok` examples of the rule of the type at a place, as values to take; `given` are suggested already. */
function examplesOf(type: Type, start: number, given: readonly Completion[]): Completion[] {
  const examples = type.kind === "ref" ? type.instance.named.definition.examples ?? [] : []
  const have = new Set(given.map((c) => c.label))
  return [...new Set(examples)].filter((x) => x.length <= MAX_EXAMPLE && !/[\r\n]/.test(x) && !have.has(x)).slice(0, MAX_EXAMPLES).map((x, i) => ({
    label: x,
    kind: "value",
    insertText: snippetText(x),
    detail: "an example from the schema",
    sortText: `1${pad(i)}`,
    filterText: x,
    start,
  }))
}

type Known = { readonly type: Type } | { readonly record: RecordType | { kind: "map"; value: Type } }

/** What the schema says is at a place: the type of the value, or the record a key goes in; undefined where it says nothing. */
function knownAt(root: Type, place: Place): (Known & { readonly secret: boolean }) | undefined {
  let type: Type | undefined = root // a Stream's elements, or the whole file's value
  let secret = false
  for (const [i, f] of place.frames.entries()) {
    if (type === undefined) return undefined
    secret ||= isSecret(type)
    switch (f.kind) {
      case "file":
        break
      case "record": {
        const record = recordIn(type, f.tag)
        if (!record) return undefined
        if (i === place.frames.length - 1 && place.expects === "key") return { record, secret }
        type = fieldType(record, f.key)
        break
      }
      case "array": {
        const t = resolve(type)
        type = t.kind === "array" ? t.item : undefined
        break
      }
      case "args":
        type = f.tag === undefined ? undefined : argIn(type, f.tag, f.index)
        break
    }
  }
  return type === undefined ? undefined : { type, secret: secret || isSecret(type) }
}

/** The keys the record at the cursor has, those after the cursor too. */
function keysAround(text: string, offset: number, place: Place): ReadonlySet<string> {
  const { keys: before, start } = place.frames[place.frames.length - 1]!
  const rest = new Nesting(text)
  // Its opening bracket, then what is after the cursor.
  rest.step({ kind: "punct", start, end: start + 1, closed: true })
  const frame = rest.top
  if (frame.kind !== "record") return before
  // Past the string the cursor is in.
  const from = place.inString ? closing(text, offset, text.length, '"') ?? offset : offset
  for (const t of tokens(text, from)) {
    rest.step(t)
    if (rest.lost || rest.frames[1] !== frame) break
  }
  return new Set([...before, ...frame.keys])
}

/** The suggestions of the schema at a place. */
function fromSchema(known: Known | undefined, text: string, offset: number, place: Place, now: Now): Completion[] {
  if (known === undefined || place.inString) return []
  if ("type" in known) return values(known.type, place.start, now)
  if (known.record.kind === "map") return []
  const has = keysAround(text, offset, place)
  const colon = colonAfter(text, offset)
  return known.record.fields.flatMap((x, i) => has.has(x.key) ? [] : [{
    label: x.optional ? `${x.key}?` : x.key,
    kind: "field" as const,
    insertText: `${snippetText(writeKey(x.key))}${colon}`,
    detail: describeType(x.type),
    sortText: `${x.optional ? 1 : 0}${pad(i)}`,
    filterText: x.key,
    start: place.start,
  }])
}

/** The `: ` after a key, unless the text has one already. */
const colonAfter = (text: string, offset: number): string => (/^[A-Za-z0-9_]*[ \t]*:/.test(text.slice(offset, offset + 100)) ? "" : ": ")

/** The type of a file's value: `typeName` of the schema; undefined for a type that can't describe a whole file. */
const rootType = (file: SchemaFile, typeName: string): Type | undefined => {
  const definition = file.definition(typeName)
  return definition === undefined || definition.params.length > 0 ? undefined : definition.template.body
}

/**
 * The type the schema gives the value that goes at `offset` of a data text;
 * undefined where no value goes, or where the schema doesn't say.
 */
export function typeAt(schema: { readonly file: SchemaFile; readonly type: string }, text: string, offset: number): Type | undefined {
  const root = rootType(schema.file, schema.type)
  const place = root && placeAt(text, offset)
  const known = place?.expects === "value" && !place.inString ? knownAt(root!, place) : undefined
  return known !== undefined && "type" in known ? known.type : undefined
}

/**
 * Completions at `offset` in a data file described by type `typeName` of a
 * schema file. Empty where the schema has nothing to offer.
 */
export function completeAt(file: SchemaFile, typeName: string, text: string, offset: number, options: { readonly now?: Date } = {}): Completion[] {
  const root = rootType(file, typeName)
  const place = root && placeAt(text, offset)
  if (!root || place?.expects === undefined) return []
  return fromSchema(knownAt(root, place), text, offset, place, nowTexts(options.now ?? new Date()))
}

// ── from the file itself ─────────────────────────────────────

/** A longer value is not offered: it is text, not a name. */
const MAX_VALUE = 40
/** At most this many values are offered, the most frequent first. */
const MAX_VALUES = 20
/** At most this many different keys or values are remembered. */
const MAX_SEEN = 1000
/** A skeleton with more fields has each on its own line. */
const MAX_INLINE = 4
const MAX_SKELETON = 40

/** What the values at similar places look like: one for each tag, one for the records. */
interface Shape {
  count: number
  /** The fields of its record, how often each was there, and what to write for its value. */
  readonly fields: Map<string, { count: number; hole: string }>
  /** What to write for each positional argument. */
  readonly args: string[]
  form: "bare" | "record" | "args"
}

interface Seen {
  /** Keys of similar records. */
  readonly keys: Map<string, number>
  readonly tags: Map<string, Shape>
  records: Shape | undefined
  /** Short strings and numbers, as written. */
  readonly scalars: Map<string, { count: number; readonly kind: "string" | "number" }>
}

const count = (map: Map<string, number>, key: string): void => {
  const n = map.get(key)
  if (n !== undefined || map.size < MAX_SEEN) map.set(key, (n ?? 0) + 1)
}

/** What to write in place of a value like the one that starts with `t`: `#` is the cursor. */
const holeFor = (text: string, t: Token): string => {
  switch (t.kind) {
    case "string": case "block": case "single": return '"#"'
    case "bytes": return 'x"#"'
    case "punct": return text[t.start] === "[" ? "[#]" : text[t.start] === "{" ? "{ # }" : "#"
    case "word": {
      const word = text.slice(t.start, t.end)
      return word in STD_TAGS ? `${word}("#")` : "#"
    }
    default: return "#"
  }
}
const STD_TAGS: Readonly<Record<string, true>> = Object.assign(Object.create(null), { Date: true, Time: true, DateTime: true, Instant: true, ZonedDateTime: true, Duration: true, YearMonth: true, TimeZone: true })

/**
 * What stands at the places like `place`, everywhere in the text. A place is
 * like another when it is reached the same way: by the same keys, tags and
 * arguments, from any item of a list. With `exact` from the start of the
 * file (then the schema gives both the same type); otherwise from the
 * innermost tag around it, so a tag's payloads are alike wherever they are.
 * And with `exact`, only what reads as haus counts: after a bracket or quote
 * left open, a value can stand at another path than its own, a `Secret` too.
 */
function seenAt(text: string, offset: number, place: Place, exact: boolean): Seen {
  const seen: Seen = { keys: new Map(), tags: new Map(), records: undefined, scalars: new Map() }
  const target = place.frames
  const n = target.length - 1
  const base = exact ? 0 : Math.max(0, target.map((f) => f.tag !== undefined).lastIndexOf(true))
  const at = target[n]!
  /** Each open frame that is like one of the target's: which. */
  const like = new Map<Frame, number>()
  /** The open frames whose entries describe a value seen. */
  const shapes = new Map<Frame, Shape>()
  const nesting = new Nesting(text)
  if (base === 0) like.set(nesting.top, 0)
  /** Whether an entry of `f`, which is like `g`, is like the one the target goes through. */
  const sameStep = (f: Frame, g: Frame): boolean => (f.kind === "record" ? f.key === g.key : f.kind !== "args" || f.index === g.index)
  let shapeOfTag: Shape | undefined
  /** Whether a token after the cursor was read. */
  let passed = false

  for (const t of tokens(text)) {
    const parent = nesting.top
    const depth = nesting.frames.length
    const role = nesting.step(t)
    if (nesting.lost) break
    if (role === "comment") continue
    const level = like.get(parent)
    const typed = t.start < offset && t.end >= place.start
    // What stands right after the cursor is not at a similar place, but at this one.
    const following: boolean = !passed && t.start >= offset
    passed ||= following
    const tagShape = shapeOfTag
    shapeOfTag = undefined
    if (role === "close") {
      // The frames closed are never met again.
      if (nesting.frames.length < depth) (like.delete(parent), shapes.delete(parent))
      continue
    }
    if (role === "colon" && level === n && at.kind === "record" && place.expects === "key" && (parent.clean || !exact) && !(parent.start === at.start && parent.kind === at.kind)) count(seen.keys, parent.key!)
    if (role !== "value" && role !== "payload") continue
    if (exact && !parent.clean) continue

    // What a skeleton of a value seen has here.
    const shape = shapes.get(parent)
    if (shape !== undefined && role === "value") {
      const hole = holeFor(text, t)
      if (parent.kind === "record") {
        const { key } = parent
        const f = key === undefined ? undefined : shape.fields.get(key)
        if (f !== undefined) (f.count++, f.hole !== hole && (f.hole = "#"))
        else if (key !== undefined && shape.fields.size < MAX_SEEN) shape.fields.set(key, { count: 1, hole })
      } else if (parent.index < MAX_SKELETON) shape.args[parent.index] = (shape.args[parent.index] ?? hole) === hole ? hole : "#"
    }

    const opened = nesting.frames.length > depth ? nesting.top : undefined
    const here = level === n && role === "value" && place.expects === "value" && !typed && sameStep(parent, at)
    if (opened !== undefined) {
      const next = opened.tag !== undefined && base > 0 && opened.tag === target[base]!.tag && opened.kind === target[base]!.kind ? base
        : level !== undefined && level < n && sameStep(parent, target[level]!) && target[level + 1]!.kind === opened.kind && target[level + 1]!.tag === opened.tag ? level + 1
        : undefined
      if (next !== undefined) like.set(opened, next)
      if (tagShape !== undefined && role === "payload") {
        tagShape.form = opened.kind === "record" ? "record" : "args"
        shapes.set(opened, tagShape)
      }
      if (here && opened.kind === "record") {
        seen.records ??= { count: 0, fields: new Map(), args: [], form: "record" }
        seen.records.count++
        shapes.set(opened, seen.records)
      }
      continue
    }
    if (!here) continue
    if (isUpperWord(text, t)) {
      const tag = text.slice(t.start, t.end)
      let s = seen.tags.get(tag)
      if (s === undefined) {
        if (seen.tags.size >= MAX_SEEN) continue
        seen.tags.set(tag, (s = { count: 0, fields: new Map(), args: [], form: "bare" }))
      }
      s.count++
      shapeOfTag = s
    } else if ((t.kind === "string" || t.kind === "number") && t.closed && !following && t.end - t.start <= MAX_VALUE + (t.kind === "string" ? 2 : 0)) {
      const written = text.slice(t.start, t.end)
      const s = seen.scalars.get(written)
      if (s !== undefined) s.count++
      else if (seen.scalars.size < MAX_SEEN) seen.scalars.set(written, { count: 1, kind: t.kind })
    }
  }
  return seen
}

const times = (n: number): string => (n === 1 ? "once in this file" : `${n} times in this file`)

/** The payload of a value of the shape, as a snippet: the fields that every one seen has, or its arguments. */
const skeleton = (shape: Shape): string => {
  let hole = 0
  const fill = (h: string) => h.replace("#", () => `$${++hole}`)
  if (shape.form === "args") return `(${shape.args.map((h) => fill(h ?? "#")).join(", ")})`
  const always = [...shape.fields].filter(([, f]) => f.count >= shape.count).slice(0, MAX_SKELETON)
  if (always.length === 0) return "{ $0 }"
  const fields = always.map(([k, f]) => `${snippetText(writeKey(k))}: ${fill(f.hole)}`)
  return fields.length <= MAX_INLINE ? `{ ${fields.join(", ")} }` : `{\n${fields.map((f) => `  ${f},\n`).join("")}}`
}

const byCount = <A extends { readonly count: number }>(entries: Iterable<readonly [string, A]>): (readonly [string, A])[] =>
  [...entries].sort((a, b) => b[1].count - a[1].count)

/** The suggestions of the file itself; `scalars`: which of the short values may be offered. */
function fromFile(text: string, offset: number, place: Place, seen: Seen, shapes: boolean, scalars: (kind: "string" | "number") => boolean): Completion[] {
  const { start, inString } = place
  if (place.expects === "key") {
    const has = keysAround(text, offset, place)
    const colon = inString ? "" : colonAfter(text, offset)
    return [...seen.keys].filter(([k]) => !has.has(k)).sort((a, b) => b[1] - a[1]).slice(0, MAX_VALUES * 5).map(([k, n], i) => ({
      label: k,
      kind: "field",
      insertText: snippetText(inString ? escaped(k).slice(1, -1) : writeKey(k)) + colon,
      detail: times(n),
      sortText: `2${pad(i)}`,
      filterText: k,
      start,
    }))
  }
  const out: Completion[] = []
  const add = (label: string, kind: Completion["kind"], insertText: string, detail: string, filterText = bareName(label)) =>
    out.push({ label, kind, insertText, detail, sortText: `2${pad(out.length)}`, filterText, start })
  if (shapes && !inString) {
    if (seen.records !== undefined) {
      const names = [...seen.records.fields].filter(([, f]) => f.count >= seen.records!.count).map(([k]) => k)
      const shown = names.slice(0, 5).join(", ")
      add(`{ ${shown}${names.length > 5 ? ", …" : ""} }`, "value", skeleton(seen.records), `like ${seen.records.count} in this file`, `{ ${shown}`)
    }
    for (const [tag, s] of byCount(seen.tags).slice(0, MAX_VALUES)) {
      add(s.form === "bare" ? tag : s.form === "record" ? `${tag} {…}` : `${tag}(…)`, "tag", s.form === "bare" ? tag : `${tag}${s.form === "record" ? " " : ""}${skeleton(s)}`, times(s.count))
    }
  }
  const short = byCount(seen.scalars).filter(([, s]) => scalars(s.kind) && (!inString || s.kind === "string")).slice(0, MAX_VALUES)
  for (const [written, s] of short) {
    const content = s.kind === "string" ? written.slice(1, -1) : written
    if (content !== "") add(inString ? content : written, "value", snippetText(inString ? content : written), times(s.count), content)
  }
  return out
}

/** Values to start from where nothing says what goes there: times with today's date, money, a text block, and the tags for `true`, `false` and `null`. */
function snippets(start: number, now: Now): Completion[] {
  const std = stdTexts(now)
  const time = (["Date", "Time", "Instant", "Duration"] as const).map((name) => [`${name}(…)`, `${name}("\${1:${std[name]}}")`, name === "Duration" ? "a length of time" : "now"] as const)
  const all = [["True", "True", "yes"], ["False", "False", "no"], ["None", "None", "no value"], ...time, ["Money(…)", "Money(${1:0.00}, ${2:EUR})", "an amount and its currency"], ["text block", TEXT_BLOCK, "a string over several lines"]] as const
  return all.map(([label, insertText, detail], i) => ({ label, kind: "snippet", insertText, detail, sortText: `3${pad(i)}`, filterText: bareName(label), start }))
}

/** The suggestions of `more` that aren't in `given` already, by the name typed to get them. */
const without = (given: readonly Completion[], more: readonly Completion[]): Completion[] => {
  const have = new Set(given.map((c) => c.filterText))
  return more.filter((c) => !have.has(c.filterText))
}

/** Whether a short value of the file fits the schema's type, by its kind. */
const fits = (type: Type, kind: "string" | "number"): boolean => {
  const t = resolve(type)
  if (t.kind !== "builtin") return false
  if (t.name === "Any") return true
  return kind === "string" ? t.name === "String" : t.name !== "String" && t.name !== "Bytes" && t.name !== "Bool"
}

/**
 * Completions at `offset` in a data text, for an editor: what the schema says
 * goes there, then what the file has at similar places (keys, tags, short
 * values, the next item as a skeleton), then values to start from. With a
 * schema, the file adds only what the schema leaves open (a String, a number,
 * a Map's keys) and the schema the examples of a type's rule, and nothing of
 * either at or inside a `Secret`.
 */
export function suggestAt(text: string, offset: number, options: { readonly schema?: { readonly file: SchemaFile; readonly type: string } | undefined; readonly now?: Date } = {}): Completion[] {
  const place = placeAt(text, offset)
  if (place?.expects === undefined) return []
  const now = nowTexts(options.now ?? new Date())
  const f = place.frames[place.frames.length - 1]!
  const { schema } = options
  // Inside the string of a time value: now, or an example.
  const example = place.inString && f.kind === "args" && f.index === 0 && f.tag !== undefined && f.tag in STD_TAGS ? stdTexts(now)[f.tag] : undefined
  const times: Completion[] = example === undefined ? [] : [{ label: example, kind: "value", insertText: snippetText(example), detail: f.tag! in now ? "now" : "an example", sortText: "00000", filterText: example, start: place.start }]
  if (schema === undefined) {
    const own = without(times, fromFile(text, offset, place, seenAt(text, offset, place, false), true, () => true))
    const started = place.expects === "value" && !place.inString && place.frames.length > 1 ? snippets(place.start, now) : []
    return [...times, ...own, ...without(own, started)]
  }
  const root = rootType(schema.file, schema.type)
  const known = root && knownAt(root, place)
  // Nothing of the file where the schema doesn't say what stands there: it can't say either that it is no secret.
  if (known === undefined) return []
  const given = fromSchema(known, text, offset, place, now)
  if (known.secret) return given
  if ("record" in known) return known.record.kind === "map" ? fromFile(text, offset, place, seenAt(text, offset, place, true), false, () => false) : given
  const { type } = known
  const own = fits(type, "string") || fits(type, "number") ? fromFile(text, offset, place, seenAt(text, offset, place, true), false, (kind) => fits(type, kind)) : []
  const t = resolve(type)
  const block = !place.inString && t.kind === "builtin" && t.name === "String" ? snippets(place.start, now).filter((c) => c.insertText === TEXT_BLOCK) : []
  const examples = place.inString ? [] : examplesOf(type, place.start, given)
  return [...times, ...given, ...examples, ...without(times, own), ...block]
}
