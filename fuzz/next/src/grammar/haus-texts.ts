/** Complete lists of haus texts: the right ones, any tokens in any order, and right ones with exactly one mistake. */
import { Array, Option, Record } from "effect"
import { write } from "./derivation.ts"
import { Expected, type TextCase } from "./expected.ts"
import { expecting } from "./haus-errors.ts"
import { type Complete, derivations, keep, map } from "./list.ts"
import { withOneMistake } from "./mistakes.ts"
import { GAPS, KEYS, RIGHT_WORDS } from "./right-words.ts"
import { apart, joined, LINE_BREAK, signs, type Tokens, tokensOf } from "./tokens.ts"
import { type Grammar, reached } from "./w3c.ts"
import { withWords, WORDS } from "./words.ts"
import { WRONG_WORDS } from "./wrong-words.ts"

/**
 * Everything that the grammar calls a file. A key can stand twice in a record: no grammar sees that, so those are
 * expected to be wrong. `gap` is written where blanks may stand.
 */
export const hausTexts = (grammar: Grammar, gap = " "): Complete<TextCase> => {
  const expected = expecting(grammar)
  return map(derivations(grammar, WORDS)("file"), (derivation) => ({
    text: write(gap)(derivation),
    expected: expected(tokensOf(derivation)),
    derivation: Option.some(derivation),
  }))
}

/** Every token of a haus text, and a line break. */
export const alphabet = (grammar: Grammar): ReadonlyArray<string> => {
  const words = Array.filter(reached(grammar, Record.keys(WORDS))("file"), (name) => Record.has(WORDS, name))
  return Array.dedupe([...signs(grammar, "file"), ...Array.flatMap(words, (name) => WORDS[name] ?? []), LINE_BREAK])
}

/** Any tokens in any order, right or wrong: the numbers of `tokens` digits in base `alphabet`. */
export const anyTokens = (grammar: Grammar): Complete<TextCase> => {
  const letters = alphabet(grammar)
  const expected = expecting(grammar)
  const digits = (count: number, index: number): Tokens =>
    apart(Array.makeBy(count, (i) => letters[Math.floor(index / letters.length ** (count - 1 - i)) % letters.length] ?? ""))
  return {
    size: (tokens) => letters.length ** tokens,
    at: (tokens, index) => {
      const some = tokens === 0 ? [] : digits(tokens, index)
      return { text: joined(some), expected: expected(some), derivation: Option.none() }
    },
  }
}

/** Right texts with exactly one mistake in their tokens. */
export const brokenTexts = (grammar: Grammar): Complete<TextCase> => {
  const expected = expecting(grammar)
  return withOneMistake(derivations(grammar, WORDS)("file"), alphabet(grammar), (tokens) => ({ text: joined(tokens), expected: expected(tokens), derivation: Option.none() }))
}

/** Right texts in which one value is a wrong word. */
export const wrongWords = (grammar: Grammar): Complete<TextCase> => {
  // One word for all values, so that each place of a value is there once.
  const HERE = "0"
  const texts = derivations(grammar, withWords({ number: [HERE, "1"], basic_string: [], block_string: [], bytes: [], ident: ["a"] }))("file")
  const once = keep(texts, (d) => Array.countBy(tokensOf(d), (t) => t.text === HERE) === 1)
  return {
    size: (n) => once.size(n) * WRONG_WORDS.length,
    at: (n, index) => {
      const tokens = tokensOf(once.at(n, Math.floor(index / WRONG_WORDS.length)))
      const { text, code, toTheEnd } = Array.getUnsafe(WRONG_WORDS, index % WRONG_WORDS.length)
      const here = Option.getOrElse(Array.findFirstIndex(tokens, (t) => t.text === HERE), () => 0)
      const after = toTheEnd === true ? [] : Array.drop(tokens, here + 1)
      return { text: joined([...Array.take(tokens, here), ...apart([text]), ...after]), expected: Expected.Wrong({ codes: [code] }), derivation: Option.none(), mistake: `a value that is ${code}` }
    },
  }
}

/** Every right word, and every spelling of blanks, around and inside a small text. */
export const rightWords: ReadonlyArray<TextCase> = Array.map(
  [...Array.map(RIGHT_WORDS, (word) => `[${word}, { a: ${word} }]`), ...Array.map(KEYS, (key) => `{ ${key}: 1, b: 2 }`), ...Array.map(GAPS, (gap) => `${gap}A(${gap}1${gap},${gap}{${gap}a${gap}:${gap}[${gap}]${gap}}${gap})${gap},${gap}`)],
  (text) => ({ text, expected: Expected.Right(), derivation: Option.none() }),
)
