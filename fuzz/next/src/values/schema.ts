/**
 * Values decoded with a type of a schema file and encoded again (spec §15). The random cases are the old fuzzer's: its
 * generator, unchanged. Before them come the complete list of small types and values, and the catalogue's examples.
 */
import { Array, Formatter, HashMap, Iterable, Option, Record } from "effect"
import { Rng } from "../../../src/generate.ts"
import { schemaCase } from "../../../src/schema-cases.ts"
import { Generator } from "../../../src/schema-gen.ts"
import type { HausError, Said } from "../core/answer.ts"
import { Comparison } from "../core/judge.ts"
import type { Coverage, Mode } from "../run/fuzz.ts"
import { knownIn } from "./known.ts"
import { comparedBut, errorOf } from "./places.ts"
import { type Check, hasMistake } from "./second-opinion.ts"
import { isLeak, RULE, type Shown, suspects } from "./secrets.ts"
import { smallerHaus } from "./shrink.ts"
import { entriesOf, isByPath, type Suite } from "./suites.ts"

export interface SchemaCase {
  readonly suite: string
  readonly type: string
  readonly text: string
  /** The code that the catalogue of errors gives for it. */
  readonly code?: string
  /** Asked again, because a message seemed to show this. */
  readonly shown?: Shown
}

/** The rule that Lean's own answer breaks when it isn't what the catalogue says. */
export const AS_THE_CATALOGUE = "an example of spec/errors.haus has its code"
export const isAsKnown = (code: string | undefined, judge: Said): boolean => code === undefined || Option.exists(errorOf(judge), (e) => e.code === code)

const ELSEWHERE = "another of the case's mistakes than lean's, which TypeScript's check finds too"

/** A schema file as a person reads it: its name, or for one of the run's own its text. */
export const showSuite = (suites: HashMap.HashMap<string, Suite>, name: string): string =>
  isByPath(name) ? Option.match(HashMap.get(suites, name), { onNone: () => name, onSome: (s) => Formatter.formatJson(s.text) }) : name

export const byName = (suites: ReadonlyArray<Suite>): HashMap.HashMap<string, Suite> => HashMap.fromIterable(Array.map(suites, (s) => [s.name, s] as const))

/** Runners know the checkout's files by name; not every one can read another. Roc's is built without some of them. */
export const kindOfSuite = (without: ReadonlyArray<string>) => (suite: string): string => (isByPath(suite) ? "own files" : Array.contains(without, suite) ? suite : "the checkout's files")

export const schemaMode = (suites: ReadonlyArray<Suite>, listed: ReadonlyArray<SchemaCase>, check: Check, apart: (suite: string) => string, coverage: Option.Option<Coverage<SchemaCase>>): Mode<SchemaCase> => {
  const named = byName(suites)
  const schemaText = (suite: string): string => Option.match(HashMap.get(named, suite), { onNone: () => "", onSome: (s) => s.text })
  const random = Array.filter(suites, (s) => !isByPath(s.name))
  const entries = entriesOf(random)
  const generators = new Map(Array.map(random, (s) => [s.name, new Generator(s.env)] as const))
  const has = (c: SchemaCase, { code, path = "$" }: HausError): boolean => hasMistake(check(c.suite, c.type, new TextEncoder().encode(c.text)), code, path)
  const isMistake = (c: SchemaCase, judge: Said): boolean => Option.match(errorOf(judge), { onNone: () => true, onSome: (e) => e.code === "-" || has(c, e) })
  const compare = (c: SchemaCase) =>
    comparedBut((judge, got) => (has(c, got) ? Comparison.Beyond({ why: ELSEWHERE }) : Comparison.Wrong({ kind: got.code === judge.code ? "another place" : "another code" })))
  return {
    name: "schema",
    listed,
    random: (seed) => {
      const rng = new Rng(seed)
      return Iterable.makeBy(() => schemaCase(rng, entries, generators))
    },
    show: (c) => `${showSuite(named, c.suite)} ${c.type} ${Formatter.formatJson(c.text)}`,
    kind: (c) => (c.shown !== undefined ? "a secret in disguise" : isByPath(c.suite) ? "small types, examples" : c.suite),
    again: Array.of,
    smaller: (c) => (c.shown !== undefined ? [] : Array.map(smallerHaus(c.text), (text) => ({ suite: c.suite, type: c.type, text }))),
    laws: (c, judge) => [
      ...(isAsKnown(c.code, judge) ? [] : [AS_THE_CATALOGUE]),
      ...(c.shown !== undefined && isLeak(c.shown, "lean", judge) ? [RULE] : []),
      // Else a wrong place of Lean's would only make every binding's error "another of the case's mistakes".
      ...(isMistake(c, judge) ? [] : ["its error is one of the case's mistakes, as TypeScript's check finds them"]),
    ],
    follow: () => [],
    askAgain: (asked) => {
      const next = Array.flatMap(asked, ([c, row]) =>
        c.shown !== undefined ? [] : Option.match(HashMap.get(named, c.suite), { onNone: () => [], onSome: (suite) => Array.map(suspects(suite, c, row), (s): SchemaCase => ({ ...s, suite: c.suite })) }))
      return Record.values(Array.groupBy(next, (c) => apart(c.suite)))
    },
    apart: (c) => apart(c.suite),
    // A secret that is shown is never a known mistake.
    known: knownIn("schema", (c) => ({ schema: c.shown === undefined ? schemaText(c.suite) : "", type: c.type })),
    compare: (c, judge, runner, got) => (c.shown !== undefined && isLeak(c.shown, runner, got) ? Comparison.Wrong({ kind: `breaks ${RULE}` }) : compare(c)(judge, got)),
    ...Option.match(coverage, { onNone: () => ({}), onSome: (table) => ({ coverage: table }) }),
  }
}
