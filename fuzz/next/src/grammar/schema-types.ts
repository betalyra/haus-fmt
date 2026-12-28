/** Complete lists of small schema files: one type, with names in scope that it can use, spread and lead back to. */
import { Array, Option, Record, Result, String } from "effect"
import { type Derivation, write } from "./derivation.ts"
import { Expected, isRight, type TextCase, wrongIfAny } from "./expected.ts"
import { type Complete, derivations, keep, map } from "./list.ts"
import { withOneMistake } from "./mistakes.ts"
import { read } from "./read.ts"
import { around, joined, signs, type Tokens } from "./tokens.ts"
import { paramsIn, type Scope, typeErrors } from "./type-errors.ts"
import type { Grammar } from "./w3c.ts"
import { type Words, withWords } from "./words.ts"

const NAMES = {
  Int: { arity: 0 },
  Maybe: { arity: 1 },
  R: { arity: 0, fields: ["a"] },
  V: { arity: 0, tags: ["A"] },
}
const SELF = "T"
const BEFORE = "type R = { a: Int }\ntype V = < A >\n"

export const TYPE_WORDS = withWords({
  type_name: ["Int", "Maybe", "R", "V", SELF],
  param: ["a"],
  ident: ["a", "b"],
  // Quoted keys are in the haus texts.
  basic_string: [],
  tag: ["A", "B"],
})

/** The definition of `T`: with the parameter `a` when the type names one. */
const fileOf = (type: string, params: ReadonlyArray<string>): string => `${BEFORE}type ${Array.join([SELF, ...params], " ")} = ${type}\n`

/** What the checks of §14 say about a file that follows the grammar. */
const checked = (params: ReadonlyArray<string>, derivation: Derivation): Expected => {
  const scope: Scope = { names: NAMES, self: SELF, params }
  return wrongIfAny(typeErrors(scope)(derivation))
}

/** A file with one import, or one definition with its attributes and parameters. Lean says what they are worth. */
const alone = (grammar: Grammar, start: string, words: Words): Complete<TextCase> =>
  map(derivations(grammar, words)(start), (derivation) => ({ text: `${write(" ")(derivation)}\n`, expected: Expected.Open(), derivation: Option.none() }))
export const imports = (grammar: Grammar): Complete<TextCase> =>
  alone(grammar, "import", withWords({ module: ["std/time", "std/none", "./x", "../y/x", "@A/b", "@a/b@01", ".../a"], type_name: ["Date", "Time", "Int", "None"] }))
export const typeDefinitions = (grammar: Grammar): Complete<TextCase> => {
  const words = withWords({ type_name: ["T"], param: ["a", "b"], type: ["Int", "< >"], rule: [], ident: ["deprecated", "since"], value: ['"x"', "1"] })
  return alone(grammar, "typedef", Record.remove(words, "attribute"))
}

const types = (grammar: Grammar): Complete<Derivation> => derivations(grammar, TYPE_WORDS)("type")

const inFile = (gap: string) => (derivation: Derivation): TextCase => {
  const params = paramsIn(derivation)
  return { text: fileOf(write(gap)(derivation), params), expected: checked(params, derivation), derivation: Option.some(derivation) }
}
const loading = (grammar: Grammar): Complete<Derivation> => keep(types(grammar), (d) => isRight(inFile("")(d)))

/** A whole file with each type of the grammar. Most break a rule of §14, and are expected to: `loadingTypes` has only the others. */
export const schemaTypes = (grammar: Grammar, gap = " "): Complete<TextCase> => map(types(grammar), inFile(gap))
export const loadingTypes = (grammar: Grammar, gap = " "): Complete<TextCase> => map(loading(grammar), inFile(gap))

/** The codes of a type that stops following the grammar at a place: one, but for an attribute twice with nothing after it. */
const syntaxErrors = (tokens: Tokens, at: number, wanted: ReadonlyArray<string>): ReadonlyArray<string> => {
  const { found: { text: found, glued }, before } = around(tokens, at)
  const isAttribute = String.startsWith("@")
  if (glued && before === "..." && /^[a-z_]/.test(found) && found !== "closed") return ["row-parameter"]
  if (isAttribute(before) && found === "...") return ["attribute-on-spread"]
  if (isAttribute(before) && found === "(") return ["attribute-space"]
  if (Array.countBy(tokens, (t) => isAttribute(t.text)) > 1) return ["schema-syntax", "attribute-twice"]
  return found === "_" && Array.contains(wanted, "type_name") ? ["underscore-type"] : ["schema-syntax"]
}

/** Types that load, with exactly one mistake: also a type and a parameter that nothing defines, and `_`. */
export const brokenTypes = (grammar: Grammar): Complete<TextCase> => {
  const reading = read(grammar, "type")
  const letters = [...signs(grammar, "type"), ...Array.flatMap(["type_name", "param", "ident", "tag", "attribute"], (of) => TYPE_WORDS[of] ?? []), "Q", "_"]
  return withOneMistake(loading(grammar), letters, (tokens, original) => {
    const params = paramsIn(original)
    return {
      text: fileOf(joined(tokens), params),
      derivation: Option.none(),
      expected: Result.match(reading(joined(tokens)), {
        onSuccess: (derivation) => checked(params, derivation),
        onFailure: ({ at, wanted }) => Expected.Wrong({ codes: syntaxErrors(tokens, at, wanted) }),
      }),
    }
  })
}

/** Whole files that load, or whose import can't be had, with what the lists of single types leave out. */
export const moreFiles: ReadonlyArray<TextCase> = Array.map([
  // Not "": the runners' format has a line of hex for each file, and skips an empty one.
  " ",
  "// only a comment",
  "import ../../x_y.z/a-b (T_1, T_2,)",
  "import @a/b@12 (T)",
  "import @a (T)",
  "type Pair a1 b_2 = { first?: a1, \"second\" ?: b_2, @deprecated(\"why\", ) @since(1, 2) @x third: Array (a1), }",
  "type T_1 = closed < | A | @deprecated B { a: Int, } | C Int (Maybe T_1) >",
], (text) => ({ text, expected: Expected.Open(), derivation: Option.none() }))

/** What needs more than one definition, or something before them. */
export const wrongFiles: ReadonlyArray<TextCase> = Array.map([
  ["duplicate-type", "type T = Int type T = Int"],
  ["duplicate-field", "type T = { a: Int, a: Int }"],
  ["growing-recursion", "type T a = { a: T (Maybe a) }"],
  ["redefine-prelude", "type Maybe = Int"],
  ["misplaced-stream", "type T = { a: Stream Int }"],
  ["misplaced-stream", "type S = Stream Int type T = { a: S }"],
  ["version-directive", "#haus 2\ntype T = Int"],
  ["schema-syntax", "# type T = Int"],
  ["spread-cycle", "type T = < ...U > type U = < ...T >"],
  ["unguarded-recursion", "type T = U type U = T"],
  ["attribute-arguments", "@deprecated(1) type T = Int"],
] as const, ([code, text]) => ({ text, expected: Expected.Wrong({ codes: [code] }), derivation: Option.none() }))
