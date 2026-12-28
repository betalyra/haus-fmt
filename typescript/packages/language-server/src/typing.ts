/**
 * What the editor does while you type: the punctuation. Each function gets
 * the text just after the typed character and the cursor's offset, and gives
 * the changes to make, or undefined. A change is made only where it is
 * certain: none in strings, and none in an entry that doesn't read as haus.
 */
import { HausSyntaxError, Nesting, parseAll, placeAt, tokens, type Token } from "@haus-fmt/haus/internal"
import { insert, type Edit } from "./edits.js"

export interface Typed {
  readonly edits: readonly Edit[]
  /** Where the cursor goes, in the text after the edits; without it, it stays where it is in the text. */
  readonly cursor?: number
}

const lineStart = (text: string, offset: number): number => (offset === 0 ? 0 : text.lastIndexOf("\n", offset - 1) + 1)
const lineEnd = (text: string, offset: number): number => {
  const nl = text.indexOf("\n", offset)
  return nl < 0 ? text.length : nl > offset && text[nl - 1] === "\r" ? nl - 1 : nl
}
const leading = (line: string): string => /^[ \t]*/.exec(line)![0]
const lineBreak = (text: string): string => (/\r?\n/.exec(text)?.[0] ?? "\n")

/** The first token from `offset` that is no comment. */
const nextToken = (text: string, offset: number): Token | undefined => {
  for (const t of tokens(text, offset)) if (t.kind !== "comment") return t
  return undefined
}

/** After Enter: a block comment goes on with ` * `, and a finished entry gets the comma it lacks. */
export function afterEnter(text: string, offset: number, language: "haus" | "haus-schema" = "haus"): Typed | undefined {
  const start = lineStart(text, offset)
  if (start === 0 || text.slice(start, offset).trim() !== "") return undefined
  const before = lineEnd(text, lineStart(text, start - 1))
  const nesting = new Nesting(text)
  let last: Token | undefined
  let comment: Token | undefined
  for (const t of tokens(text, 0, before)) {
    // The line ended inside it: a comment goes on; in a string, nothing is certain.
    if (!t.closed && t.end === before && !text.startsWith("//", t.start)) {
      if (t.kind !== "comment") return undefined
      comment = t
      break
    }
    if (language === "haus") nesting.step(t)
    if (nesting.lost) return undefined
    if (t.kind !== "comment") last = t
  }
  if (comment !== undefined) return commentLine(text, offset, start, comment)
  return language === "haus" && last !== undefined ? comma(text, offset, before, nesting, last) : undefined
}

/** The next line of a block comment written with a `*` at the start of each line. */
function commentLine(text: string, offset: number, start: number, comment: Token): Typed | undefined {
  const above = lineStart(text, start - 1)
  const line = text.slice(above, start)
  const indent = leading(line)
  const opening = comment.start >= above
  const rest = offset + leading(text.slice(offset, lineEnd(text, offset))).length
  const closes = text.startsWith("*/", rest)
  if (opening) {
    // Only a comment that begins its line, and that is new or has the stars already.
    if (comment.start !== above + indent.length) return undefined
    const following = text.slice(lineEnd(text, offset)).trimStart()
    if (!closes && text.indexOf("*/", rest) >= 0 && !following.startsWith("*")) return undefined
  } else if (!/^[ \t]*\*(?!\/)/.test(line)) return undefined
  const stars = opening ? `${indent} ` : indent
  // Before the closing `*/`: a new line for the text, unless the comment has lines already.
  const written = closes && !opening ? stars : `${stars}* `
  return {
    edits: [{ start, end: rest, newText: written + (closes && opening ? `${lineBreak(text)}${stars}` : "") }],
    cursor: start + written.length,
  }
}

/** A comma after the entry that ends the line above, if one is surely missing. */
function comma(text: string, offset: number, before: number, nesting: Nesting, last: Token): Typed | undefined {
  const f = nesting.top
  // A file's own values: only its author knows whether another one follows.
  if (f.kind === "file" || f.state !== "done" || !f.clean) return undefined
  if (text.slice(last.end, before).includes("\n")) return undefined
  // Enter at the end of the entry, not in the middle of the line.
  if (!/^[ \t]*(?:$|[}\])]|\/[/*])/.test(text.slice(offset, lineEnd(text, offset)))) return undefined
  if (last.kind !== "punct" && last.kind !== "word" && !isValue(text.slice(last.start, last.end))) return undefined
  const next = nextToken(text, offset)
  if (next?.kind === "punct") {
    // A bracket after a tag can be its payload, moved to the next line.
    const follows = f.payloadOf === undefined && f.kind !== "record" ? "}])[{" : "}])"
    if (!follows.includes(text[next.start]!)) return undefined
  }
  return { edits: [insert(last.end, ",")] }
}

const isValue = (text: string): boolean => {
  try {
    return parseAll(text).length === 1
  } catch (e) {
    if (e instanceof HausSyntaxError) return false
    throw e
  }
}

/** The first `"""` from `offset`, which closes a block string that is open there, stands alone on its line. */
const closesBelow = (text: string, offset: number): boolean => {
  const close = text.indexOf('"""', offset)
  return close >= 0 && lineStart(text, close) > offset && text.slice(lineStart(text, close), close).trim() === ""
}

/**
 * After the third `"` where a value goes: the block string's closing `"""` on
 * a line of its own, and the cursor on the line between, both indented by
 * `indent` more than the line it starts on (the closing quotes' indent is
 * taken off every line, spec §4).
 */
export function afterQuote(text: string, offset: number, indent = "  "): Typed | undefined {
  if (text.slice(offset - 3, offset) !== '"""' || text[offset - 4] === '"') return undefined
  const place = placeAt(text, offset - 3)
  if (place?.expects !== "value" || place.inString) return undefined
  // Quotes the editor has closed already.
  const end = offset + /^"{0,3}/.exec(text.slice(offset, offset + 3))![0].length
  const rest = text.slice(end, lineEnd(text, end))
  if (!/^[ \t]*(?:$|[,}\])]|\/[/*])/.test(rest)) return undefined
  // The quotes of a block string that is there already, typed again.
  if (closesBelow(text, end)) return undefined
  const line = lineStart(text, offset)
  const margin = lineBreak(text) + leading(text.slice(line, offset)) + indent
  const next = nextToken(text, end)
  const listed = place.frames.length > 1
  const comma = listed && rest.trim() === "" && !(next !== undefined && text[next.start] === ",") ? "," : ""
  return { edits: [{ start: offset, end, newText: `${margin}${margin}"""${comma}` }], cursor: offset + margin.length }
}
