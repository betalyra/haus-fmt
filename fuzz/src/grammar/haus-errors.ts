/**
 * The code of the first mistake in a list of tokens, from what the grammar would have taken there (spec/errors.haus says
 * which mistake each code names). It holds for tokens that are right by themselves: a wrong word has its own code.
 */
import { Array, Option, Result, String } from "effect"
import { Expected } from "./expected.ts"
import { read } from "./read.ts"
import { around, joined, LINE_BREAK, type Tokens } from "./tokens.ts"
import type { Grammar } from "./w3c.ts"

const isCloser = (token: string): boolean => /^[)\]}]$/.test(token)

/** What stands in the wrong place ("" is the end of the text), the token before it, and what could have stood there. */
const code = (found: string, before: string, wanted: ReadonlyArray<string>): string => {
  const wants = (what: string): boolean => Array.contains(wanted, what)
  const afterColon = before === ":"
  if (String.isEmpty(found)) return afterColon ? "expected-value" : wants(":") ? "missing-colon" : "unclosed-bracket"
  if (wants("number")) {
    if (found === "null") return "null-literal"
    if (/^(?:true|false)$/.test(found)) return "boolean-literal"
    if (/^[a-z_]/.test(found) && !/^x"/.test(found)) return "bare-identifier"
    return before === "(" && found === ")" ? "empty-payload" : "expected-value"
  }
  if (wants("ident")) return /^[A-Z]/.test(found) ? "uppercase-key" : /^"""/.test(found) ? "block-string-key" : "expected-key"
  if (wants(":")) return "missing-colon"
  if (isCloser(found)) return "unexpected-closer"
  // On the tag's own line it would have been its payload.
  return /^[A-Z]/.test(before) && /^[({]$/.test(found) ? "payload-newline" : "missing-comma"
}

interface Scan {
  /** The open brackets, the innermost first, each with the keys seen in it. */
  readonly open: ReadonlyArray<{ readonly bracket: string; readonly keys: ReadonlyArray<string> }>
  readonly before: string
  readonly doubled: Option.Option<number>
}

/** The first key that its record has already (syntax.duplicate-key): its number among the tokens. No key here has an escape. */
const doubledKey = (tokens: Tokens): Option.Option<number> =>
  Array.reduce(tokens, { open: [], before: "", doubled: Option.none() } as Scan, (scan, { text: token }, i): Scan => {
    if (token === LINE_BREAK || Option.isSome(scan.doubled)) return scan
    if (/^[([{]$/.test(token)) return { ...scan, before: token, open: Array.prepend(scan.open, { bracket: token, keys: [] }) }
    if (isCloser(token)) return { ...scan, before: token, open: Array.drop(scan.open, 1) }
    const [inner, ...outer] = scan.open
    const isKey = inner?.bracket === "{" && /^[{,]$/.test(scan.before) && /^(?:[a-z_]|"(?!""))/.test(token) && !/^x"/.test(token)
    if (!isKey) return { ...scan, before: token }
    const key = String.replace(/"/g, "")(token)
    return Array.contains(inner.keys, key)
      ? { ...scan, doubled: Option.some(i) }
      : { ...scan, before: token, open: [{ ...inner, keys: Array.append(inner.keys, key) }, ...outer] }
  }).doubled

/** What a reader must say to these tokens with a blank between each two. */
export const expecting = (grammar: Grammar) => {
  const reading = read(grammar, "file")
  return (tokens: Tokens): Expected => {
    const doubled = doubledKey(tokens)
    return Result.match(reading(joined(tokens)), {
      onSuccess: () => (Option.isSome(doubled) ? Expected.Wrong({ codes: ["duplicate-key"] }) : Expected.Right()),
      onFailure: ({ at, wanted }) => {
        const { number, found, before } = around(tokens, at)
        return Expected.Wrong({ codes: [Option.exists(doubled, (i) => i < number) ? "duplicate-key" : code(found.text, before, wanted)] })
      },
    })
  }
}
