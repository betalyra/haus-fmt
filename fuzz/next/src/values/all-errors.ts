/**
 * Every error and hint of a document or a stream (spec §14, "Every error"). The random cases are the old fuzzer's: its
 * generator, unchanged. Each is asked for in both of the check's modes: all errors, and then the first alone.
 *
 * Lean names one error of a case. A binding must find errors exactly where Lean does, and Lean's must be one of them.
 * The others, and the hints, have only TypeScript's check to compare with, as in the old fuzzer: counted apart.
 */
import { Array, Formatter, HashMap, Iterable, Option, Schema, String } from "effect"
import { Hex } from "effect/encoding"
import { allAgrees, type AllErrorsCase as OldCase, firstConsistent, isError, type Issue, multiset } from "../../../src/all-errors-cases.ts"
import { Rng } from "../../../src/generate.ts"
import { type HausError, Said } from "../core/answer.ts"
import { Comparison } from "../core/judge.ts"
import { comparedPlace } from "../core/place.ts"
import { cuts } from "../core/shrink.ts"
import type { Coverage, Mode } from "../run/fuzz.ts"
import { AS_THE_CATALOGUE, byName, isAsKnown, showSuite } from "./schema.ts"
import type { Check } from "./second-opinion.ts"
import { smallerHaus } from "./shrink.ts"
import { isByPath, type Suite } from "./suites.ts"

export interface AllErrorsCase {
  readonly suite: string
  readonly type: string
  readonly text: Uint8Array
  readonly mode: "all" | "first"
  /** The type is a stream of values. */
  readonly stream: boolean
  /** The types of its schema file are Lean's own reading only (./suites.ts, `env`). */
  readonly untyped: boolean
  /** The code that the catalogue of errors gives for it. */
  readonly code?: string
}

const Issues = Schema.fromJsonString(Schema.Array(Schema.Struct({
  kind: Schema.Literals(["error", "hint", "syntax"]),
  code: Schema.String,
  place: Schema.String,
  line: Schema.Int,
  column: Schema.Int,
})))
/** The issues of a runner's line. */
export const issuesOf = Schema.decodeUnknownOption(Issues)
const given: (got: Said) => ReadonlyArray<Issue> = Said.$match({
  Accepted: ({ result }) => Option.getOrElse(issuesOf(result["issues"]), () => []),
  Rejected: () => [],
})

/** The number of errors after which a check may stop (spec §14). */
const CAP = 100

const isLeans = (error: HausError) => (i: Issue): boolean => {
  if (i.kind === "hint" || i.code !== error.code) return false
  if (i.kind === "syntax") return Option.match(comparedPlace(error), { onNone: () => true, onSome: () => i.line === error.line && i.column === error.column })
  // Lean doesn't always say where. A long key is cut in an issue's place.
  return error.path === undefined || i.place === error.path || String.includes("…")(i.place)
}

const MORE = "more errors than lean's one, or hints: only TypeScript's check says that they are right"
const OTHER_FIRST = "another first error than lean's: only TypeScript's check says that it is one of the case's"

/** `whole`: what TypeScript's check finds. */
export const compareIssues = (mode: AllErrorsCase["mode"], judge: Said, whole: ReadonlyArray<Issue>, got: ReadonlyArray<Issue>): Comparison => {
  const errors = Array.filter(got, isError)
  const wrong = (kind: `another ${string}` | "accepts" | "rejects") => Comparison.Wrong({ kind })
  const second = (outcome: ReadonlyArray<Issue>) => ({ kind: "ok", issues: outcome }) as const
  const agrees = mode === "all" ? allAgrees(second(whole), second(got)) : firstConsistent(second(whole), second(got)) === undefined
  return Said.$match(judge, {
    Accepted: () => {
      if (errors.length > 0) return wrong("rejects")
      if (!agrees) return wrong("another list of hints")
      return got.length === 0 ? Comparison.Right() : Comparison.Beyond({ why: MORE })
    },
    Rejected: ({ error }) => {
      if (errors.length === 0) return wrong("accepts")
      const hasLeans = Option.match(error, { onNone: () => true, onSome: (e) => Array.some(errors, isLeans(e)) })
      if (mode === "all" && !hasLeans && errors.length < CAP) return wrong("another error")
      if (!agrees) return wrong(mode === "all" ? "another list of errors" : "another first error")
      if (hasLeans && got.length === 1) return Comparison.Right()
      return Comparison.Beyond({ why: mode === "all" || hasLeans ? MORE : OTHER_FIRST })
    },
  })
}

/** An issue as the report shows it: as it is compared. */
export const issuesText = (issues: ReadonlyArray<Issue>): string => Array.join(multiset(issues), ", ")

/** The codes of the hints that a runner gave, when nothing was wrong with them. */
export const hintsIn = (against: Comparison | undefined, got: Option.Option<Said>): ReadonlyArray<string> =>
  against === undefined || against._tag === "Wrong" ? [] : Array.flatMap(Option.match(got, { onNone: () => [], onSome: given }), (i) => (i.kind === "hint" ? [i.code] : []))

export const allErrorsMode = (
  suites: ReadonlyArray<Suite>,
  generate: (rng: Rng) => OldCase,
  hasNoTypes: (suite: string) => boolean,
  isStream: (suite: string, type: string) => boolean,
  listed: ReadonlyArray<AllErrorsCase>,
  check: Check,
  coverage: Option.Option<Coverage<AllErrorsCase>>,
): Mode<AllErrorsCase> => {
  const named = byName(suites)
  const decode = Option.liftThrowable((bytes: Uint8Array) => new TextDecoder("utf-8", { fatal: true, ignoreBOM: true }).decode(bytes))
  return {
    name: "all-errors",
    listed,
    random: (seed) => {
      const rng = new Rng(seed)
      return Iterable.map(Iterable.makeBy(() => generate(rng)), ({ suite, type, bytes }): AllErrorsCase => ({ suite, type, text: bytes, mode: "all", stream: isStream(suite, type), untyped: hasNoTypes(suite) }))
    },
    show: (c) => `${c.mode} ${showSuite(named, c.suite)} ${c.type} ${Option.match(decode(c.text), { onNone: () => `x"${Hex.encode(c.text)}"`, onSome: (t) => Formatter.formatJson(t) })}`,
    kind: (c) => `${isByPath(c.suite) ? "small types, examples" : c.stream ? "streams" : "documents"}: ${c.mode}`,
    again: Array.of,
    smaller: (c) =>
      Array.map(
        Option.match(decode(c.text), {
          onNone: () => Array.map(cuts(Array.fromIterable(c.text)), (some) => Uint8Array.from(some)),
          onSome: (text) => Array.map(smallerHaus(text), (t) => new TextEncoder().encode(t)),
        }),
        (text) => ({ suite: c.suite, type: c.type, mode: c.mode, stream: c.stream, untyped: c.untyped, text }),
      ),
    laws: (c, judge) => (isAsKnown(c.code, judge) ? [] : [AS_THE_CATALOGUE]),
    follow: (asked) => Array.match(Array.flatMap(asked, ([c]): ReadonlyArray<AllErrorsCase> => (c.mode === "all" ? [{ ...c, mode: "first" }] : [])), { onEmpty: () => [], onNonEmpty: (first) => [first] }),
    apart: (c) => `${c.untyped}`,
    compare: (c, judge, _, got) => compareIssues(c.mode, judge, check(c.suite, c.type, c.text).issues, given(got)),
    ...Option.match(coverage, { onNone: () => ({}), onSome: (table) => ({ coverage: table }) }),
  }
}

export const isStreamIn = (suites: ReadonlyArray<Suite>, streamsOf: (text: string) => ReadonlyArray<string>) => {
  const streams = HashMap.fromIterable(Array.map(suites, (s) => [s.name, streamsOf(s.text)] as const))
  return (suite: string, type: string): boolean => Option.exists(HashMap.get(streams, suite), Array.contains(type))
}
