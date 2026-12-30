/**
 * Complete lists of schema files: every small type, import and definition that the grammar allows, types with one
 * mistake, and every limit, one below, at it and one above. A run has the short lists whole, which reach all of the
 * coverage table, and a part of the long ones.
 */
import { Array, Effect, Option, String } from "effect"
import { covering, spec, type Spec } from "../coverage/spec.ts"
import { Said } from "../core/answer.ts"
import { Expected, fits, type TextCase } from "../grammar/expected.ts"
import { schemaLimits } from "../grammar/limits.ts"
import { type Complete, upTo } from "../grammar/list.ts"
import { between, inTurn, type Long, longMap } from "../grammar/parts.ts"
import { brokenTypes, imports, loadingTypes, moreFiles, packages, schemaTypes, typeDefinitions, wrongFiles } from "../grammar/schema-types.ts"
import type { Grammar } from "../grammar/w3c.ts"
import { KNOWN_SCHEMAS } from "../known.ts"
import type { Mode } from "../run/fuzz.ts"
import type { SchemaText } from "./schema-runners.ts"
import { showText } from "./text.ts"

export interface ListedSchema extends SchemaText {
  readonly kind: string
  readonly made: TextCase
  /** Of the complete list, which alone fills the coverage table. */
  readonly isListed: boolean
}

const as = (kind: string, isListed: boolean) => (made: TextCase): ListedSchema => ({ kind, made, isListed, text: new TextEncoder().encode(made.text) })

const byTokens = (grammar: Grammar): ReadonlyArray<{ readonly kind: string; readonly list: Complete<TextCase>; readonly whole: number; readonly parts: number }> => [
  { kind: "types", list: schemaTypes(grammar), whole: 5, parts: 8 },
  { kind: "types, one mistake", list: brokenTypes(grammar), whole: 4, parts: 6 },
  { kind: "imports", list: imports(grammar), whole: 9, parts: 12 },
  { kind: "definitions", list: typeDefinitions(grammar), whole: 11, parts: 14 },
]

const one = (code: string) => (text: string): TextCase => ({ text, expected: Expected.Wrong({ codes: [code] }), derivation: Option.none() })
/** Words that are no parameter (rules.syntax.words-not-parameters). */
const NOT_PARAMETERS = "import closed open type fn pattern chars where is otherwise in by ok bad tag if then else and or not div mod has len digit upper lower alpha alnum"
/** Words that are no name, where a name goes. */
const reserved: ReadonlyArray<TextCase> = [
  one("underscore-type")("type T = _ Int"),
  one("attribute-on-spread")("type T = < @deprecated ... >"),
  ...Array.flatMap(String.split(NOT_PARAMETERS, " "), (word) => [
    ...Array.map([`type T = { ...${word} }`, `type T = < ...${word} >`], one("row-parameter")),
    ...Array.map([`type T ${word} = Int`, `type T = Array ${word}`], one("schema-syntax")),
  ]),
]

const whole = (grammar: Grammar): ReadonlyArray<ListedSchema> => [
  ...Array.flatMap(byTokens(grammar), ({ kind, list, whole: tokens }) => Array.map(Array.fromIterable(upTo(list, tokens)), as(kind, true))),
  // One in some hundred of the types: finding those of seven tokens as well takes 7 s.
  ...Array.map(Array.fromIterable(upTo(loadingTypes(grammar), 6)), as("types that load", true)),
  ...Array.map(moreFiles, as("files", true)),
  ...Array.map(packages(grammar), as("packages", true)),
  ...Array.map(wrongFiles, as("files, one mistake", true)),
  ...Array.map(reserved, as("reserved words", true)),
  ...Array.map(schemaLimits, as("limits", true)),
]

const parts = (grammar: Grammar): ReadonlyArray<Long<ListedSchema>> =>
  Array.map(byTokens(grammar), ({ kind, list, whole: tokens, parts: to }) => longMap(between(list, tokens + 1, to), as(kind, false)))

const codeOf = (said: Said): Option.Option<string> => Said.$match(said, { Accepted: () => Option.none(), Rejected: ({ error }) => Option.map(error, (e) => e.code) })

/** Of several mistakes any may be reported (spec §17). */
const mayBeOneOfSeveral = Expected.$match({ Right: () => false, Wrong: ({ codes }) => codes.length !== 1, Open: () => false })

const mode = (known: Spec, list: boolean): Mode<ListedSchema> => ({
  name: "schema file",
  listed: list ? whole(known.grammar) : [],
  random: inTurn(parts(known.grammar)),
  show: (c) => `${c.kind}${c.made.mistake === undefined ? "" : ` (${c.made.mistake})`} ${showText(c.text)}`,
  kind: (c) => c.kind,
  again: Array.of,
  // They are small already.
  smaller: () => [],
  laws: (c, said) => (fits(c.made.expected, codeOf(said)) ? [] : ["what the grammar and spec §14 say of it"]),
  follow: () => [],
  open: (c) => mayBeOneOfSeveral(c.made.expected),
  known: KNOWN_SCHEMAS,
  ...(list
    ? {
      coverage: covering<ListedSchema>(known, "schema", ({ isListed, made }, said) =>
        Option.liftPredicate({ seen: { start: "schema_file" as const, ...made }, codes: Option.toArray(codeOf(said)), asExpected: fits(made.expected, codeOf(said)) }, () => isListed)),
    }
    : {}),
})

/** `list`: with the short lists. */
export const schemaLists = (list: boolean) => Effect.map(spec, (known) => mode(known, list))
