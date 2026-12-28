/**
 * The limits of spec §7, each case with limits of its own: a complete list, short texts as streams and as JSON, and
 * random values with a limit at their size or one below. What is right is known from how a case was made, so Lean is held
 * to it too. The cases are the old fuzzer's, unchanged (../../../src/limits-gen.ts says what they are).
 */
import { Array, Formatter, Iterable, Number, Option, pipe, Record, String } from "effect"
import { Rng } from "../../../src/generate.ts"
import { bigCases, type Case, completeList, DEEPEST, deepestCases, DEFAULTS, jsonTextCases, type Kind, randomCase, shortStreamCases, type Want } from "../../../src/limits-gen.ts"
import { said, Said } from "../core/answer.ts"
import { cuts } from "../core/shrink.ts"
import { codeRow } from "../coverage/table.ts"
import { gaps, gapText } from "../coverage/tally.ts"
import type { Coverage, Mode } from "../run/fuzz.ts"
import { showText } from "./text.ts"

export interface LimitCase extends Case {
  /** Nested so deep, or so long, that Lean isn't asked, whose parser takes a call for each level and 24 bytes for each character: `want` is right. */
  readonly withoutLean?: true
}

const isJson = (kind: Kind): boolean => kind !== "parse" && kind !== "stream" && kind !== "write"

/** Places that the spec leaves open: of a byte that isn't UTF-8 (§8), of a depth that isn't supported, and in JSON and in a value that is built, of what is nested too deep (§16). */
export const isPlaceOpen = (kind: Kind, code: string): boolean =>
  code === "invalid-utf8" || code === "unsupported-depth" || kind === "write" || (code === "nesting-too-deep" && isJson(kind))

const defaults: Record.ReadonlyRecord<string, number> = { ...DEFAULTS }
const limitsText = ({ limits }: Case): string =>
  pipe(Record.toEntries({ ...limits }), Array.filter(([name, value]) => value !== defaults[name]), Array.map(([name, value]) => `${name} ${value}`), Array.join(", "))

/** Of a longer text the start is shown, and it isn't made smaller: some have 700,000 characters. */
const LONGEST = 2000
const show = (c: LimitCase): string =>
  `${c.kind} ${c.bytes.length > LONGEST ? `${showText(c.bytes.subarray(0, LONGEST))}… (${c.bytes.length} bytes)` : showText(c.bytes)}, ${limitsText(c) || "the default limits"}${c.want === undefined ? "" : `, must give ${Formatter.formatJson(c.want)}`}`

/** Whether an answer is the one that the case was made to get. */
const fits = ({ kind, want }: Case, said: Said): boolean => {
  if (want === undefined) return true
  return Said.$match(said, {
    Accepted: () => want === "ok",
    Rejected: ({ error }) => want !== "ok" && Option.exists(error, (e) => e.code === want.code && (want.at === undefined || isPlaceOpen(kind, e.code) || want.at === `${e.line}:${e.column}`)),
  })
}

/** What the case wants, as an answer: it has no canonical form, and a place only where one is known. */
export const wanted = (want: Want): Said => {
  if (want === "ok") return Said.Accepted({ result: {} })
  const [line = 0, column = 0] = Array.getSomes(Array.map(String.split(want.at ?? "0:0", ":"), Number.parse))
  return Said.Rejected({ error: Option.some({ code: want.code, line, column }) })
}

/** What the texts of other modes can't get, as it needs a limit of its own, or bytes that are no text. */
const CODES = ["invalid-utf8", "text-too-long", "unsupported-depth", "nesting-too-deep", "number-too-long", "exponent-too-large"]
const ROWS = Array.map(CODES, codeRow)
const least = Math.min(...Record.values(DEEPEST))
const coverage: Coverage<LimitCase> = {
  rows: ({ limits }, { judge }) => [
    ...Array.map(Option.toArray(Option.flatMap(said(judge), Said.$match({ Accepted: () => Option.none(), Rejected: ({ error }) => error }))), (e) => codeRow(e.code)),
    // No answer of Lean's, which supports every depth: each binding that doesn't must say so (./limits-runners.ts).
    ...(limits.depth > least ? [codeRow("unsupported-depth")] : []),
  ],
  gaps: (hits) => Array.map(gaps(ROWS, ROWS, [])(Record.filter(hits, (_, row) => Array.contains(ROWS, row))), gapText),
}

const deepest = (): ReadonlyArray<LimitCase> => Array.map(deepestCases(), (c) => ({ ...c, withoutLean: true }))

export const limits = (list: boolean): Mode<LimitCase> => ({
  name: "limit",
  listed: list ? [...completeList(), ...shortStreamCases(), ...jsonTextCases(), ...deepest()] : [],
  random: (seed) => {
    const rng = new Rng(seed)
    // Each value that it draws makes a case for every way to read or write it.
    return Iterable.flatten(Iterable.makeBy(() => randomCase(rng)))
  },
  show,
  kind: (c) => c.kind,
  again: Array.of,
  smaller: (c) => c.bytes.length > LONGEST ? [] : Array.map(cuts(Array.fromIterable(c.bytes)), (some) => ({ kind: c.kind, limits: c.limits, bytes: Uint8Array.from(some) })),
  laws: (c, said) => (fits(c, said) ? [] : ["what the limits say of it"]),
  follow: () => [],
  ...(list ? { coverage } : {}),
})

const big = Array.map(bigCases(), ([, make]) => (): LimitCase => ({ ...make(), withoutLean: true }))
/** Texts around the default limit of 16 Mi characters, each made when it is its turn. */
export const bigLimits: Mode<LimitCase> = { ...limits(false), name: "big limit", random: () => Iterable.map(Iterable.forever(big), (make) => make()) }
