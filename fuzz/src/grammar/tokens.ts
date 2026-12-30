/** Texts as rows of tokens: for lists that take tokens away or put wrong ones in. A blank stands between each two. */
import { Array, Option, Record } from "effect"
import { type Derivation, leaves } from "./derivation.ts"
import { type Grammar, partsOf, reached } from "./w3c.ts"
import { BLANKS, WORDS } from "./words.ts"

/** A token, and whether it follows the one before it without a blank, as the name in `...Name` must. */
export interface Token {
  readonly text: string
  readonly glued: boolean
}
export type Tokens = ReadonlyArray<Token>

export const LINE_BREAK = "\n"

/** Tokens with a blank before each. */
export const apart = (texts: ReadonlyArray<string>): Tokens => Array.map(texts, (text) => ({ text, glued: false }))

export const joined = (tokens: Tokens): string => Array.join(Array.map(tokens, (t, i) => (t.glued || i === 0 ? t.text : ` ${t.text}`)), "")

/** The tokens of a derivation. */
export const tokensOf = (derivation: Derivation): Tokens => {
  const all = leaves(derivation)
  return Array.flatMap(all, (leaf, i) => (leaf._tag === "Token" ? [{ text: leaf.text, glued: i > 0 && all[i - 1]?._tag === "Token" }] : []))
}

/** The signs and keywords that a definition leads to, without those inside words. */
export const signs = (grammar: Grammar, start: string): ReadonlyArray<string> => {
  const words = [...Record.keys(WORDS), ...BLANKS]
  return Array.dedupe(Array.flatMap(Array.difference(reached(grammar, words)(start), words), (name: string) =>
    Array.flatMap(partsOf(grammar, name), (e) => (e._tag === "Text" ? [e.text] : []))))
}

/** The token at a place of the joined text, "" at its end, with its number and the token before it. Line breaks don't count as one. */
export const around = (tokens: Tokens, at: number): { readonly number: number; readonly found: Token; readonly before: string } => {
  const [, starts] = Array.mapAccum(tokens, 0, (from, { text, glued }, i) => {
    const start = glued || i === 0 ? from : from + 1
    return [start + text.length, start] as const
  })
  const number = Option.getOrElse(Array.findFirstIndex(starts, (s) => s >= at), () => tokens.length)
  const before = Array.findLast(Array.take(tokens, number), (t) => t.text !== LINE_BREAK)
  return { number, found: tokens[number] ?? { text: "", glued: false }, before: Option.match(before, { onNone: () => "", onSome: (t) => t.text }) }
}
