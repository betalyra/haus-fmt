/**
 * Characters as the reader and the writers see them: the UTF-16 codes of the
 * format's punctuation, the classes of characters that are never written raw
 * (spec §4), and the patterns of keys and tags. One place, so that what the
 * reader accepts and what the writers escape can't drift apart.
 */

// ── character codes (`charCodeAt`) ───────────────────────────
// Past the end of a string, `charCodeAt` is NaN, which equals none of them.

export const TAB = 0x09
export const LF = 0x0a
export const CR = 0x0d
export const SPACE = 0x20
export const QUOTE = 0x22 // "
export const OPEN_PAREN = 0x28 // (
export const CLOSE_PAREN = 0x29 // )
export const STAR = 0x2a // *
export const COMMA = 0x2c // ,
export const MINUS = 0x2d // -
export const DOT = 0x2e // .
export const SLASH = 0x2f // /
export const DIGIT_0 = 0x30
export const DIGIT_1 = 0x31
export const DIGIT_9 = 0x39
export const COLON = 0x3a // :
export const UPPER_A = 0x41
export const UPPER_F = 0x46
export const UPPER_Z = 0x5a
export const OPEN_BRACKET = 0x5b // [
export const BACKSLASH = 0x5c // \
export const CLOSE_BRACKET = 0x5d // ]
export const UNDERSCORE = 0x5f // _
export const LOWER_A = 0x61
export const LOWER_F = 0x66
export const LOWER_X = 0x78 // x, of a byte string x"…"
export const LOWER_Z = 0x7a
export const OPEN_BRACE = 0x7b // {
export const CLOSE_BRACE = 0x7d // }
export const BYTE_ORDER_MARK = 0xfeff

// ── classes ──────────────────────────────────────────────────

export const isDigit = (c: number): boolean => c >= DIGIT_0 && c <= DIGIT_9
export const isUpper = (c: number): boolean => c >= UPPER_A && c <= UPPER_Z
/** What a record key or a lowercase word starts with: `[a-z_]`. */
export const isLowerStart = (c: number): boolean => (c >= LOWER_A && c <= LOWER_Z) || c === UNDERSCORE
/** What an identifier (key, tag) continues with: `[A-Za-z0-9_]`. */
export const isIdentChar = (c: number): boolean => isDigit(c) || isUpper(c) || isLowerStart(c)

/** A character code as error messages write it after `U+`: four or more uppercase hex digits. */
export const hex4 = (c: number): string => c.toString(16).toUpperCase().padStart(4, "0")

/** The value of a hex digit, or -1. */
export const hexValue = (c: number): number =>
  isDigit(c) ? c - DIGIT_0
  : c >= LOWER_A && c <= LOWER_F ? c - LOWER_A + 10
  : c >= UPPER_A && c <= UPPER_F ? c - UPPER_A + 10
  : -1

/** Control characters (C0, DEL, C1): raw only as tab and line breaks, where the grammar allows them (spec §4). */
export const isControl = (c: number): boolean => c < 0x20 || (c >= 0x7f && c <= 0x9f)

/** Bidirectional controls (U+202A–U+202E, U+2066–U+2069): never raw, only escaped ("Trojan Source"). */
export const isBidiControl = (c: number): boolean => (c >= 0x202a && c <= 0x202e) || (c >= 0x2066 && c <= 0x2069)

/** The line and paragraph separators U+2028, U+2029: some software splits lines at them, so haus text has them only as escapes (spec §4, §11). JSON may have them raw. */
export const isLineSeparator = (c: number): boolean => c === 0x2028 || c === 0x2029

const isHighSurrogate = (c: number): boolean => c >= 0xd800 && c <= 0xdbff

/** The high surrogates in `s` from `from` on: each starts a code point of two UTF-16 units. */
export const highSurrogates = (s: string, from = 0): number => {
  let n = 0
  for (let i = from; i < s.length; i++) if (isHighSurrogate(s.charCodeAt(i))) n++
  return n
}

/** Whether `s` has more than `max` bytes in UTF-8. */
export const overBytes = (s: string, max: number): boolean => s.length > max || (s.length * 3 > max && new TextEncoder().encode(s).length > max)

/** The number of code points (characters, as the limits and widths count them): a surrogate pair counts once. */
export const codePoints = (s: string): number => s.length - highSurrogates(s)

// ── strings as haus writes them ──────────────────────────────

/** A character that a `"…"` string escapes: `"`, `\`, control characters (C0, DEL, C1), separators, bidirectional controls. */
export const NEEDS_ESCAPE = /["\\\x00-\x1f\x7f-\x9f\u2028\u2029\u202a-\u202e\u2066-\u2069]/

/** The characters of `s` as a `"…"` string with the minimal escapes (format.ts `escaped`). */
export const quotedLength = (s: string): number => {
  let n = codePoints(s) + 2
  if (!NEEDS_ESCAPE.test(s)) return n
  for (let i = 0; i < s.length; i++) {
    const c = s.charCodeAt(i)
    if (c === QUOTE || c === BACKSLASH || c === LF || c === CR || c === TAB) n++
    else if (isControl(c) || isBidiControl(c) || isLineSeparator(c)) n += 3 + c.toString(16).length // \u{…} for one
  }
  return n
}

// ── unpaired surrogates ──────────────────────────────────────

/** An unpaired surrogate: a high one without a low one after it, or a low one without a high one before it. */
const UNPAIRED = /[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?<![\uD800-\uDBFF])[\uDC00-\uDFFF]/

/** `String.prototype.isWellFormed` (ES2024), where the runtime has it. */
const isWellFormed: ((this: string) => boolean) | undefined = (String.prototype as { isWellFormed?: (this: string) => boolean }).isWellFormed

/**
 * The index of the first unpaired surrogate in `text`, or -1. A JavaScript
 * string can hold one; it has no UTF-8 form (spec §4).
 */
export function unpairedSurrogate(text: string): number {
  if (isWellFormed !== undefined && isWellFormed.call(text)) return -1
  return text.search(UNPAIRED)
}

// ── quoting in messages ──────────────────────────────────────

/** Bidirectional controls and marks, shown escaped in messages. */
const isBidiMark = (c: number): boolean => isBidiControl(c) || c === 0x061c || c === 0x200e || c === 0x200f

/**
 * A character as a message shows it (spec §9.2): control, bidi and
 * line-separator characters (and a lone surrogate) as `\u{…}`, in uppercase
 * hex as the canonical form writes them (§12).
 */
const shownChar = (cp: number): string =>
  isControl(cp) || isBidiMark(cp) || isLineSeparator(cp) || (cp >= 0xd800 && cp <= 0xdfff) ? `\\u{${cp.toString(16).toUpperCase()}}` : String.fromCodePoint(cp)

/** A character that a message may show another way (`shownChar`), or half of one. */
const MAYBE_ESCAPED = /[\x00-\x1f\x7f-\x9f\u061c\u200e\u200f\u2028\u2029\u202a-\u202e\u2066-\u2069\ud800-\udfff]/

/**
 * Text from the input, for a message (spec §9.2): control and bidirectional
 * characters escaped as `\u{…}`, then at most `max` characters (default 40)
 * as shown, after escaping. A longer text is cut to whole characters in
 * `max - 1` and marked with `…`, within the `max`; a cut never falls inside
 * an escape. Reads only as much of `text` as it shows.
 */
export function quoteText(text: string, max = 40): string {
  // Hot: loading a schema quotes every name in its types' descriptions, and nearly all are shown as they are.
  if (text.length <= max && !MAYBE_ESCAPED.test(text)) return text
  const pieces: string[] = []
  let shown = 0
  // The shown length of the pieces that fit in max - 1, should the text need a cut.
  let kept = -1
  for (const ch of text) {
    const piece = shownChar(ch.codePointAt(0)!)
    const width = piece === ch ? 1 : piece.length
    if (shown + width > max - 1 && kept < 0) kept = pieces.length
    shown += width
    if (shown > max) return `${pieces.slice(0, kept).join("")}…`
    pieces.push(piece)
  }
  return pieces.join("")
}

/** How much of a file's path a message shows, in characters (spec §9.2). */
export const SHOWN_PATH = 256

/** The path of a file in a message: escaped, at most `SHOWN_PATH` characters. */
export const quotePath = (path: string): string => quoteText(path, SHOWN_PATH)

/** Names from the input as a message lists them: each quoted, at most `max` of them, the rest as `…`. */
export const quoteNames = (names: readonly string[], separator = ", ", max = 10): string =>
  [...names.slice(0, max).map((n) => quoteText(n)), ...(names.length > max ? ["…"] : [])].join(separator)

/** How much of a type a message shows, in characters: a type can be written far longer than its schema (`P a a` inside `P a a` …). */
export const MAX_TYPE_SHOWN = 200

/** An escape cut off at the end of a text, or half a character. */
const CUT_OFF = /(?:\\(?:u(?:\{[0-9A-F]*)?)?|[\uD800-\uDBFF])$/

/** The description of a type (its names quoted already), at most `max` characters: a longer one is cut, never inside an escape, and marked with `…`. */
export const cutType = (text: string, max = MAX_TYPE_SHOWN): string =>
  text.length <= max ? text : `${text.slice(0, max - 1).replace(CUT_OFF, "")}…`

// ── names ────────────────────────────────────────────────────

/** A record key written bare (spec §3): an identifier starting with a lowercase letter or `_`. Any other key is quoted. */
export const BARE_KEY = /^[a-z_][A-Za-z0-9_]*$/

/** A key in a message (spec §9.2: escaped, at most 40 characters), as the data would write it: bare, or quoted. */
export const quoteKey = (key: string): string => (BARE_KEY.test(key.length > 40 ? key.slice(0, 40) : key) ? quoteText(key) : `"${quoteText(key)}"`)

/** A tag: an identifier starting with an uppercase letter. */
export const TAG = /^[A-Z][A-Za-z0-9_]*$/
