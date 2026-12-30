/**
 * What spec/grammar.ebnf doesn't say as data: which definitions are one word, with a few words to stand for all of them,
 * and the conditions that stand in its comments. Everything here belongs to one definition of the grammar, by its name.
 */
import { Array, Record } from "effect"
import { type Grammar, isBlank, partsOf, reached } from "./w3c.ts"

/** The words that stand for a definition in a list. A definition with none is left out of that list. */
export type Words = Record.ReadonlyRecord<string, ReadonlyArray<string>>

/** Definitions that are one token of a text, whatever they are made of. The lists use a few of these, each its own. */
export const WORDS: Words = {
  number: ["1", "-2.5e1"],
  basic_string: ['"a"'],
  block_string: ['"""\n"""'],
  bytes: ['x"0a"'],
  ident: ["a", "b"],
  tag: ["A"],
  module: ["std/time"],
  attribute: ["@deprecated"],
  type_name: ["Int"],
  param: ["a"],
  name: ["x"],
  pname: ["digit"],
  nat: ["0", "2"],
  decnum: ["1"],
}

/** Where at least one blank stands, between two parts of a pattern. */
export const NEEDED_BLANKS = "ws1"
/** Where blanks may stand: no token. `[ \t]*` between a tag and its payload is the other place. */
export const BLANKS: ReadonlyArray<string> = ["ws", NEEDED_BLANKS]

/** Definitions that only a comment of the grammar uses: a package's name is read as a `module`, then checked against them. */
export const IN_COMMENTS = ["package_module"]

/** A condition on the text at a definition, for the definition inside another one, or anywhere. */
export interface Condition {
  readonly of: string
  readonly inside?: string
  /** What may not start where the definition starts. */
  readonly not?: RegExp
  /** What may not follow it. */
  readonly before?: RegExp
  readonly rule: string
}

const RULE_WORDS = "type|fn|pattern|chars|where|is|otherwise|in|by|ok|bad|tag|if|then|else|and|or|not|div|mod|has|len"
const SETS = "digit|upper|lower|alpha|alnum"
const word = (words: string): RegExp => new RegExp(`^(?:${words})(?![A-Za-z0-9_])`)
const WHOLE = /^[A-Za-z0-9_]/

export const CONDITIONS: ReadonlyArray<Condition> = [
  { of: "ident", before: WHOLE, rule: "grammar.lexical.ident-tag" },
  { of: "tag", before: WHOLE, rule: "grammar.lexical.ident-tag" },
  { of: "number", before: /^[A-Za-z0-9_.]/, rule: "grammar.lexical.number" },
  // In a rule `"""a"` starts with an empty string; in data three quotes always open a block string.
  { of: "basic_string", inside: "string", not: /^"""/, rule: "grammar.lexical.block-string" },
  { of: "basic_string", inside: "key", not: /^"""/, rule: "grammar.lexical.block-string" },
  // Half a surrogate pair, or above 10FFFF.
  { of: "escape", not: /^\\u\{(?:0{0,2}d[89a-f][0-9a-f]{2}|(?:1[1-9a-f]|[2-9a-f][0-9a-f])[0-9a-f]{4})\}/i, rule: "strings.escapes.scalar-value" },
  { of: "block_char", not: /^"""/, rule: "strings.block.triple-quote-escaped" },
  { of: "text_char", inside: "block_comment", not: /^(?:\/\*|\*\/)/, rule: "grammar.lexical.comments" },
  { of: "line_comment", before: /^[^\r\n]/, rule: "grammar.lexical.comments" },
  { of: "type_name", before: WHOLE, rule: "rules.syntax.word-boundary" },
  { of: "param", not: word(`import|closed|open|${RULE_WORDS}|${SETS}`), before: WHOLE, rule: "rules.syntax.words-not-parameters" },
  { of: "name", not: word(`_|import|${RULE_WORDS}|${SETS}`), before: WHOLE, rule: "rules.syntax.names" },
  { of: "pname", not: word(`_|import|${RULE_WORDS}`), before: WHOLE, rule: "rules.syntax.names" },
  { of: "decnum", before: /^(?:[A-Za-z0-9_]|\.(?!\.))/, rule: "rules.syntax.numbers" },
  { of: "nat", inside: "prep", before: /^(?:[A-Za-z0-9_]|\.(?!\.))/, rule: "rules.syntax.numbers" },
]

/** A keyword is a whole run of letters: `index` isn't `in` (rules.syntax.word-boundary). One letter alone is an escape's. */
export const isKeyword = (text: string): boolean => /^[a-z]{2,}$/.test(text)

/** Words of a list in the place of the usual ones. */
export const withWords = (words: Words): Words => ({ ...WORDS, ...words })

/** Whether a definition has characters of its own, besides blanks: then it must be a word, or stand inside one. */
const hasCharacters = (grammar: Grammar) => (name: string): boolean =>
  Array.some(partsOf(grammar, name), (e) => e._tag === "Chars" && !isBlank(e))

/** The definitions that this file says nothing about, though it must: a character outside words, or a name nothing uses. */
export const unexplained = (grammar: Grammar): ReadonlyArray<string> => {
  const words = [...Record.keys(WORDS), ...BLANKS]
  const tokens = Array.flatMap(["file", "schema_file"], reached(grammar, words))
  const inWords = Array.flatMap([...words, ...IN_COMMENTS], reached(grammar, []))
  return [
    ...Array.filter(Array.difference(tokens, words), hasCharacters(grammar)),
    ...Array.difference(Record.keys(grammar), [...tokens, ...inWords]),
  ]
}
