/** Right texts with exactly one mistake: a token left out, doubled, exchanged with its neighbour or with any other token. */
import { Array, Formatter } from "effect"
import type { Derivation } from "./derivation.ts"
import type { Complete } from "./list.ts"
import { type Tokens, tokensOf } from "./tokens.ts"

interface Edit {
  readonly what: string
  readonly tokens: Tokens
}

/** What can be done at token `i`: as many things for every token, so that a list of them can be counted. */
const PER_TOKEN = 3
const edit = (tokens: Tokens, i: number, how: number, letters: ReadonlyArray<string>): Edit => {
  const token = Formatter.formatJson(tokens[i]?.text)
  const [before, after] = Array.splitAt(tokens, i)
  const rest = Array.drop(after, 1)
  switch (how) {
    case 0: return { what: `${token} left out`, tokens: [...before, ...rest] }
    case 1: return { what: `${token} doubled`, tokens: [...before, ...Array.take(after, 1), ...after] }
    case 2: return { what: `${token} after its neighbour`, tokens: [...before, ...Array.take(rest, 1), ...Array.take(after, 1), ...Array.drop(rest, 1)] }
    default: {
      const other = letters[how - PER_TOKEN] ?? ""
      return { what: `${token} exchanged for ${Formatter.formatJson(other)}`, tokens: [...before, { text: other, glued: tokens[i]?.glued ?? false }, ...rest] }
    }
  }
}

/**
 * Each text of `list` with each edit. Some edits change nothing, or give another right text: `make` says what to expect
 * of the tokens. The size is that of the text before the edit.
 */
export const withOneMistake = <A>(
  list: Complete<Derivation>,
  letters: ReadonlyArray<string>,
  make: (tokens: Tokens, original: Derivation) => A,
): Complete<A & { readonly mistake: string }> => {
  const ways = letters.length + PER_TOKEN
  return {
    size: (n) => list.size(n) * n * ways,
    at: (n, index) => {
      const original = list.at(n, Math.floor(index / (n * ways)))
      const { what, tokens } = edit(tokensOf(original), Math.floor(index / ways) % n, index % ways, letters)
      return { ...make(tokens, original), mistake: what }
    },
  }
}
