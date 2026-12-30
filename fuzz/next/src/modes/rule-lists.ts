/**
 * Complete lists of the rule language: every small pattern, condition and definition that the grammar allows, each also
 * with one mistake; every operator with every edge number; every limit, one below, at it and one above. A run has the
 * short lists whole, which reach all of the coverage table, and a part of the long ones.
 */
import { Array, Effect, Iterable, Option } from "effect"
import { ruleList } from "../../../src/rule-list.ts"
import { covering, spec, type Spec } from "../coverage/spec.ts"
import { clauseFiles } from "../grammar/clauses.ts"
import { ruleLimits } from "../grammar/limits.ts"
import { type Complete, upTo } from "../grammar/list.ts"
import { operatorFile, operatorFiles, operatorPairs } from "../grammar/operators.ts"
import { between, firstOfEach, inTurn, type Long, longMap } from "../grammar/parts.ts"
import { codesIn, type RuleCase } from "../grammar/rule-case.ts"
import { brokenConditions, brokenPatterns, conditions, definitions, moreRules, patterns } from "../grammar/rule-lists.ts"
import { comparisons, scalarFile, scalarFiles } from "../grammar/scalars.ts"
import { twoMistakes } from "../grammar/two-mistakes.ts"
import type { Grammar } from "../grammar/w3c.ts"
import type { Mode } from "../run/fuzz.ts"
import { ofOld, type RuleFile, shorten, showFile, smallerFiles } from "./rule-files.ts"
import { linesOf } from "./rule-lines.ts"

/** Of the complete list, which alone fills the coverage table. */
interface Listed extends RuleFile {
  readonly isListed: boolean
}

const as = (kind: string, isListed: boolean) => (c: RuleCase): Listed => ({ ...c, kind, isListed })

/** The letters of a text for a pattern: every text of up to four. */
const LETTERS = 4

/** Lists by the number of tokens: how far each is whole, and how far runs take parts of it. */
const byTokens = (grammar: Grammar): ReadonlyArray<{ readonly kind: string; readonly list: Complete<RuleCase>; readonly whole: number; readonly parts: number }> => {
  const { rule, function: fn, pattern, chars } = definitions(grammar)
  return [
    { kind: "patterns", list: patterns(grammar, LETTERS), whole: 4, parts: 7 },
    { kind: "patterns, one mistake", list: brokenPatterns(grammar), whole: 2, parts: 5 },
    { kind: "conditions", list: conditions(grammar), whole: 4, parts: 7 },
    { kind: "conditions, one mistake", list: brokenConditions(grammar), whole: 2, parts: 5 },
    { kind: "rules", list: rule, whole: 12, parts: 15 },
    { kind: "functions", list: fn, whole: 10, parts: 15 },
    { kind: "named patterns", list: pattern, whole: 11, parts: 15 },
    { kind: "character sets", list: chars, whole: 9, parts: 12 },
  ]
}

const whole = (grammar: Grammar): ReadonlyArray<Listed> => [
  ...Array.flatMap(byTokens(grammar), ({ kind, list, whole: tokens }) => Array.map(Array.fromIterable(upTo(list, tokens)), as(kind, true))),
  ...Array.map(moreRules, as("rules", true)),
  ...Array.map(clauseFiles, as("clauses", true)),
  ...Array.map(twoMistakes, as("two mistakes", true)),
  ...Array.map(ruleLimits, as("limits", true)),
  ...Array.map(firstOfEach(operatorFiles, (f) => f.aims ?? []), as("operators", true)),
  ...Array.map(firstOfEach(scalarFiles, (f) => f.aims ?? []), as("comparisons", true)),
  // The old fuzzer's list: many conditions to a type, and many types to a file.
  ...Array.map(ruleList().files, (f) => as("edge values", true)(ofOld("edge values", f))),
]

const parts = (grammar: Grammar): ReadonlyArray<Long<ReadonlyArray<Listed>>> => {
  const [pairs, compared] = [Array.fromIterable(operatorPairs), Array.fromIterable(comparisons)]
  return [
    ...Array.map(byTokens(grammar), ({ kind, list, whole: tokens, parts: to }) => longMap(between(list, tokens + 1, to), (c) => [as(kind, false)(c)])),
    { size: pairs.length, at: (i) => Array.map(Array.flatMap(Array.fromOption(Array.get(pairs, i)), operatorFile), as("operators", false)) },
    { size: compared.length, at: (i) => Array.map(Array.map(Array.fromOption(Array.get(compared, i)), scalarFile), as("comparisons", false)) },
  ]
}

const isAsExpected = ({ expect }: RuleCase, lines: ReadonlyArray<string>): boolean =>
  Option.match(expect, { onNone: () => true, onSome: (want) => Array.join(want, "\n") === Array.join(lines, "\n") })

const mode = (known: Spec, list: boolean): Mode<Listed> => ({
  name: "rule file",
  listed: list ? whole(known.grammar) : [],
  random: (seed) => Iterable.flatten(inTurn(parts(known.grammar))(seed)),
  show: (f) => `${showFile(f)}${Option.match(f.expect, { onNone: () => "", onSome: (lines) => `, must give ${shorten(Array.join(lines, ", "))}` })}`,
  kind: (f) => f.kind,
  again: Array.of,
  smaller: (f) => Array.map(smallerFiles(f), (part) => ({ ...part, isListed: false })),
  laws: (f, said) => (isAsExpected(f, linesOf(said)) ? [] : ["what was worked out"]),
  follow: () => [],
  ...(list
    ? {
      coverage: covering<Listed>(known, "rules", (f, said) => {
        const lines = linesOf(said)
        return Option.liftPredicate({ seen: { start: "schema_file" as const, ...f }, codes: codesIn(lines), asExpected: isAsExpected(f, lines) }, () => f.isListed)
      }),
    }
    : {}),
})

/** `list`: with the short lists. */
export const ruleLists = (list: boolean) => Effect.map(spec, (known) => mode(known, list))
