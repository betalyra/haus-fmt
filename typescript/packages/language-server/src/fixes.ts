/**
 * Quick fixes in data files. `habits` finds what JSON (or a slip) writes that
 * haus doesn't have: none of it can stand in a valid file, so a valid file
 * has none. `spelling` corrects a field or tag to the one the schema meant.
 */
import {
  HausSyntaxError, Nesting, parseAll, tokens,
  type CheckIssue, type CheckReport, type Role, type Token,
} from "@haus-fmt/haus/internal"
import { applyEdits, insert, moved, withoutOverlaps, type Edit } from "./edits.js"

export interface Fix {
  readonly title: string
  readonly edits: readonly Edit[]
  /** What it is about. */
  readonly start: number
  readonly end: number
  /** The one to take, where there are several. */
  readonly preferred: boolean
}

const WORDS: Readonly<Record<string, string>> = { true: "True", false: "False", null: "None" }

const errorOf = (text: string): HausSyntaxError | undefined => {
  try {
    parseAll(text)
    return undefined
  } catch (e) {
    if (e instanceof HausSyntaxError) return e
    throw e
  }
}

/** `'…'` as haus writes it, or undefined if its text can't be read. */
function doubleQuoted(written: string, key: boolean): string | undefined {
  const content = written.slice(1, -1).replace(/\\u([0-9a-fA-F]{4})|\\([^])|"/g, (m, hex: string | undefined, c: string | undefined) =>
    hex !== undefined ? `\\u{${hex}}` : c === "'" ? "'" : m === '"' ? '\\"' : m)
  const text = `"${content}"`
  if (errorOf(text) !== undefined) return undefined
  return key && /^"[a-z_][A-Za-z0-9_]*"$/.test(text) ? content : text
}

/** `null` in a record: its whole entry, with its comma, and its lines when nothing else is on them. */
function entryRemoval(text: string, key: Token, value: Token, next: Token | undefined): Edit | undefined {
  const comma = next !== undefined && text[next.start] === "," ? next : undefined
  let end = (comma ?? value).end
  // A comment in the entry would be lost with it.
  for (const t of tokens(text, key.start, end)) if (t.kind === "comment") return undefined
  let start = key.start
  while (/[ \t]/.test(text[start - 1] ?? "")) start--
  const blank = /^[ \t]*(?:\r?\n|$)/.exec(text.slice(end, end + 200))
  if (blank !== null && (start === 0 || text[start - 1] === "\n")) end += blank[0].length
  else (start = key.start), (end += /^[ \t]*/.exec(text.slice(end, end + 200))![0].length)
  return { start, end, newText: "" }
}

/** Whether a token can start an entry after one that is complete, so that only the comma between them is missing. */
const startsEntry = (text: string, frame: string, t: Token, next: Token | undefined): boolean => {
  if (frame === "record") return (t.kind === "word" && /[a-z_]/.test(text[t.start]!) || t.kind === "string" || t.kind === "single") && next !== undefined && (text[next.start] === ":" || text[next.start] === "=")
  return t.kind !== "punct" || text[t.start] === "{" || text[t.start] === "["
}

/** Each place where the text has `true`, `false`, `null`, a `'…'` string, `=` for `:`, a missing comma, or a payload on the line after its tag. */
export function habits(text: string): Fix[] {
  const fixes: Fix[] = []
  const nesting = new Nesting(text)
  const significant = tokens(text)
  const read = (): Token | undefined => {
    for (let r = significant.next(); !r.done; r = significant.next()) if (r.value.kind !== "comment") return r.value
    return undefined
  }
  let key: Token | undefined
  let previous: Token | undefined
  let next: Token | undefined
  for (let t = read(); t !== undefined; previous = t, t = next) {
    next = read()
    const f = nesting.top
    const { state, kind, payloadOf } = f
    const written = (): string => text.slice(t!.start, t!.end)
    const missing = previous !== undefined && state === "done"
    const role: Role = nesting.step(t)
    if (nesting.lost) break
    if (role === "key") key = t
    if (missing && payloadOf !== undefined && role === "payload") {
      const between = text.slice(previous!.end, t.start)
      if (between.includes("\n") && between.trim() === "") {
        fixes.push({ title: `Put the payload on the line of ${payloadOf}`, edits: [{ start: previous!.end, end: t.start, newText: text[t.start] === "(" ? "" : " " }], start: t.start, end: t.end, preferred: false })
        if (text[t.start] === "{" && kind !== "record") fixes.push({ title: "Add the missing comma", edits: [insert(previous!.end, ",")], start: t.start, end: t.end, preferred: false })
      }
      continue
    }
    if (missing && role !== "payload" && startsEntry(text, kind, t, next)) {
      fixes.push({ title: "Add the missing comma", edits: [insert(previous!.end, ",")], start: previous!.end - 1, end: t.end, preferred: true })
    }
    if (t.kind === "single" && (role === "key" || role === "value")) {
      // A value's text is not in the title: it can be a secret.
      const newText = doubleQuoted(written(), role === "key")
      if (newText !== undefined) fixes.push({ title: role === "key" && newText.length <= 40 ? `Write ${newText}` : 'Write it in "double quotes"', edits: [{ start: t.start, end: t.end, newText }], start: t.start, end: t.end, preferred: true })
    }
    if (role === "colon" && written() === "=" && state === "colon") {
      const from = text.slice(previous!.end, t.start).trim() === "" ? previous!.end : t.start
      fixes.push({ title: "Write : after the key", edits: [{ start: from, end: t.end, newText: ":" }], start: t.start, end: t.end, preferred: true })
    }
    const word = t.kind === "word" && role === "value" && Object.hasOwn(WORDS, written()) ? WORDS[written()] : undefined
    // Before a `:` it is a key, whose record misses a value.
    if (word !== undefined && !(next !== undefined && text[next.start] === ":")) {
      fixes.push({ title: `Write ${word}`, edits: [{ start: t.start, end: t.end, newText: word }], start: t.start, end: t.end, preferred: true })
      const removal = word === "None" && kind === "record" && state === "value" && key !== undefined ? entryRemoval(text, key, t, next) : undefined
      if (removal !== undefined) fixes.push({ title: "Leave the field out", edits: [removal], start: t.start, end: t.end, preferred: false })
    }
  }
  return fixes
}

/** All preferred fixes at once, if the text reads further with them than without. */
export function fixAll(text: string, fixes: readonly Fix[]): Fix | undefined {
  const preferred = fixes.filter((f) => f.preferred)
  if (preferred.length < 2) return undefined
  const error = errorOf(text)
  if (error === undefined) return undefined
  const edits = withoutOverlaps(preferred.flatMap((f) => f.edits))
  const left = errorOf(applyEdits(text, edits))
  if (left !== undefined && left.offset <= moved(error.offset, edits)) return undefined
  return { title: `Fix all JSON habits in this file (${preferred.length} places)`, edits, start: 0, end: text.length, preferred: false }
}

/** The end of a message about a field or tag that isn't in the schema (check.ts). */
const MEANT = " Did you mean "

/** The name the schema's message offers for a misspelled field or tag, as the data writes it. */
function meant(message: string): string | undefined {
  const at = message.lastIndexOf(MEANT)
  if (at < 0 || !message.endsWith("?")) return undefined
  const name = message.slice(at + MEANT.length, -1)
  if (/^[A-Za-z_][A-Za-z0-9_]*$/.test(name)) return name
  // A quoted key, shown whole.
  return /^".*"$/.test(name) && !name.includes("…") && errorOf(name) === undefined ? name : undefined
}

/**
 * The fix for an issue of the schema's check that says "Did you mean …?". An
 * unknown name can be meant (a hint, in an open type), so the fix is offered
 * only if the file has no more errors with it than without: `check` checks a
 * text with the schema.
 */
export function spelling(text: string, issue: CheckIssue, errors: number, check: (text: string) => CheckReport): Fix | undefined {
  if (!["unknown-field", "unlisted-field", "unknown-tag", "unlisted-tag"].includes(issue.code)) return undefined
  const name = meant(issue.message)
  if (name === undefined) return undefined
  const { start, end } = issue
  const edits = [{ start, end, newText: name }]
  const after = check(applyEdits(text, edits)).issues.filter((i) => i.severity === "error").length
  return after > errors ? undefined : { title: `Change to ${name}`, edits, start, end, preferred: true }
}

/** Whether `a` and `b` touch. */
export const touches = (a: { readonly start: number; readonly end: number }, b: { readonly start: number; readonly end: number }): boolean => a.start <= b.end && b.start <= a.end
