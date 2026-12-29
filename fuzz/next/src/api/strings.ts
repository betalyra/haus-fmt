/**
 * Text given as the language's own string, in the bindings whose strings can hold half a character: an unpaired surrogate
 * (spec §4 "Host strings", §11, §12). Each text goes to one API: P the parser, F the formatter, S the reader of schema
 * files, J the import of JSON, W the constructors, as a string, a key and a tag. The random cases are the old fuzzer's:
 * its generator, unchanged. Before them comes a complete list of short texts.
 *
 * Lean judges every text that is one. A text with half a character has no form that Lean could be given, so spec §4 says
 * what is right: `invalid-utf8` at the first of them, whatever else is wrong with the text. This is counted apart.
 */
import { Array, Formatter, Iterable, Option, pipe, String } from "effect"
import { Hex } from "effect/encoding"
import { Rng } from "../../../src/generate.ts"
import { utf16Hex } from "../../../src/host-hex.ts"
import { lone, stringCase, type StringCase as OldCase } from "../../../src/strings-gen.ts"
import { type Result, Said } from "../core/answer.ts"
import { compared, Comparison } from "../core/judge.ts"
import { cuts } from "../core/shrink.ts"
import { type Mode, NO_MORE } from "../run/fuzz.ts"
import { errorOf } from "../values/places.ts"
import { UNITS } from "./built-lists.ts"
import { KNOWN_STRINGS } from "./known.ts"

export type Kind = OldCase["kind"]
export interface StringCase extends OldCase {
  readonly isListed: boolean
}

export const stringLine = ({ kind, text }: StringCase): string => `${kind} ${utf16Hex(text)}`

// ── the list ─────────────────────────────────────────────────

/** Where a short text stands: alone, in a string, a comment or a key, or between two values. */
const HAUS: ReadonlyArray<(text: string) => string> = [(t) => t, (t) => `"${t}"`, (t) => `// ${t}\n1`, (t) => `/*${t}*/1`, (t) => `{ "${t}": 1 }`, (t) => `"""\n${t}\n"""`, (t) => `1,${t}2`, (t) => `x"${t}"`]
const SCHEMA: ReadonlyArray<(text: string) => string> = [(t) => t, (t) => `// ${t}\ntype A = Int`, (t) => `/// ${t}\ntype A = Int`, (t) => `type A = { "${t}": Int }`, (t) => `type A = Int ${t}`]
const JSON: ReadonlyArray<(text: string) => string> = [(t) => t, (t) => `"${t}"`, (t) => `{"${t}": 1}`, (t) => `[1,${t}2]`]

const short: ReadonlyArray<string> = pipe(["", ...UNITS], (one) => Array.flatMap(one, (a) => Array.map(one, (b) => a + b)), Array.dedupe)
const three: ReadonlyArray<string> = Array.flatMap(UNITS, (a) => Array.flatMap(UNITS, (b) => Array.map(UNITS, (c) => a + b + c)))
const listed = (kind: Kind, texts: ReadonlyArray<string>, around: ReadonlyArray<(text: string) => string> = [(t) => t]): ReadonlyArray<StringCase> =>
  Array.map(Array.dedupe(Array.flatMap(around, (put) => Array.map(texts, put))), (text) => ({ kind, text, isListed: true }))

export const stringLists: ReadonlyArray<StringCase> = [
  ...listed("P", short, HAUS),
  ...listed("P", three, Array.take(HAUS, 2)),
  ...listed("F", short, HAUS),
  ...listed("S", short, SCHEMA),
  ...listed("J", short, JSON),
  ...listed("W", [...short, ...three, ...Array.map(short, (t) => `A${t}`)]),
]

// ── what is right ────────────────────────────────────────────

const HALF = /[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?<![\uD800-\uDBFF])[\uDC00-\uDFFF]/
export const hasHalf = ({ text }: StringCase): boolean => lone(text)

/** The line and column (spec §8) of the first half character: a line ends with a line feed, a pair is one column, and a byte order mark at the start counts. */
const placeOfHalf = (text: string): { readonly line: number; readonly column: number } => {
  const before = String.takeLeft(text, Option.getOrElse(String.search(HALF)(text), () => 0))
  const lines = String.split(before, "\n")
  return { line: lines.length, column: Array.fromIterable(Array.lastNonEmpty(lines)).length + 1 }
}

const outcomes = (string: string, key: string, tag: string): Result => ({ "as a string": string, "as a key": key, "as a tag": tag })
const FINE = "ok/ok/ok"

/** What spec §4 and §11 say of a text with half a character; none for one without. */
export const wanted = (c: StringCase): Option.Option<Said> => {
  if (!hasHalf(c)) return Option.none()
  return Option.some(c.kind === "W" ? Said.Accepted({ result: outcomes("!cannot-encode", "!cannot-encode", "!invalid-tag") }) : Said.Rejected({ error: Option.some({ code: "invalid-utf8", ...placeOfHalf(c.text) }) }))
}

// ── what Lean is asked ───────────────────────────────────────

const hex = (text: string): string => Hex.encode(new TextEncoder().encode(text))
const SKIP = "0 0 0 0 parse "
/** A line of `--limits-batch` with the default limits. As a file of any number of values, a text is what a stream reader reads. */
export const leanLine = (c: StringCase): string => {
  if (hasHalf(c)) return SKIP
  if (c.kind === "P") return `256 1000 6144 16777216 stream ${hex(c.text)}`
  if (c.kind === "J") return `256 1000 6144 16777216 json-import ${hex(c.text)}`
  // A string and a key are always fine, so only the tag is asked about.
  return c.kind === "W" ? `256 1000 6144 16777216 json-read ${hex(`{"_haus":1,"_value":{"_tag":${escaped(c.text)}}}`)}` : SKIP
}
const escaped = (text: string): string =>
  pipe(String.split(Formatter.formatJson(text), ""), Array.map((unit) => (/[ -~]/.test(unit) ? unit : `\\u${utf16Hex(unit)}`)), Array.join(""))

export const tagOutcome = (code: Option.Option<string>): Result => outcomes(FINE, FINE, Option.match(code, { onNone: () => FINE, onSome: (c) => `!${c}` }))

// ── comparing ────────────────────────────────────────────────

const BY_SPEC = "a text with half a character, which Lean can't be given: spec §4 and §11 say what is right"
const SEVERAL = "another code than lean's for a schema file that may have several mistakes: any of them may be named (spec §17), and nobody says whether it has that one"

const withoutPlace = (said: Said): Said => Said.$match(said, { Accepted: (a) => a, Rejected: ({ error }) => Said.Rejected({ error: Option.map(error, ({ code }) => ({ code, line: 0, column: 0 })) }) })
/** A binding may give no place for `invalid-utf8`, and Python's and the JVM's programs print none for JSON. */
const hasPlace = (said: Said): boolean => Option.exists(errorOf(said), (e) => e.line > 0)

/** The place of `invalid-utf8` is informative (spec §8), so `compared` leaves it out. But one that is given should be the half character's (§4), and the old mode compares it, so this does too. */
const isAtHalf = (judge: Said, got: Said): boolean =>
  Option.match(Option.all([errorOf(judge), errorOf(got)]), { onNone: () => true, onSome: ([right, error]) => right.line === error.line && right.column === error.column })

const compare = (c: StringCase, judge: Said, got: Said): Comparison => {
  if (hasHalf(c)) {
    const comparison = compared(judge, got)
    if (!Comparison.$is("Right")(comparison)) return comparison
    return isAtHalf(judge, got) || !hasPlace(got) ? Comparison.Beyond({ why: BY_SPEC }) : Comparison.Wrong({ kind: "another place" })
  }
  // The places in schema files are informative (spec §8).
  const isPlaced = c.kind !== "S" && (c.kind !== "J" || hasPlace(got))
  const comparison = isPlaced ? compared(judge, got) : compared(withoutPlace(judge), withoutPlace(got))
  return c.kind === "S" && Comparison.$is("Wrong")(comparison) && comparison.kind === "another code" ? Comparison.Beyond({ why: SEVERAL }) : comparison
}

const KINDS = { P: "the parser", F: "the formatter", S: "schema files", J: "JSON", W: "constructors" } as const

export const stringMode = (list: boolean): Mode<StringCase> => ({
  name: "host string",
  listed: list ? stringLists : [],
  random: (seed) => {
    const rng = new Rng(seed)
    return Iterable.makeBy(() => ({ ...stringCase(rng), isListed: false }))
  },
  show: (c) => `${KINDS[c.kind]}: ${Formatter.formatJson(c.text)}`,
  kind: (c) => `${KINDS[c.kind]}${hasHalf(c) ? ", half a character" : ""}`,
  again: Array.of,
  ...NO_MORE,
  smaller: (c) => Array.map(cuts(String.split(c.text, "")), (units) => ({ kind: c.kind, text: Array.join(units, ""), isListed: false })),
  // Lean is asked in another way for each kind, and no runner but TypeScript's has all.
  apart: (c) => c.kind,
  compare: (c, judge, _, got) => compare(c, judge, got),
  known: KNOWN_STRINGS,
})
