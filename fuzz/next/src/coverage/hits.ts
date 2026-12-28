/** Which rows of the table a case hits, from what it is and what the judge said about it. */
import { Array, Option, Result, String } from "effect"
import { type Derivation, rowsOf } from "../grammar/derivation.ts"
import { read } from "../grammar/read.ts"
import type { Grammar } from "../grammar/w3c.ts"
import { codeRow } from "./table.ts"

/** A case, as far as the table looks at it. */
export interface Seen {
  /** The definition of the grammar that the whole text is one of. */
  readonly start: "file" | "schema_file"
  readonly text: string
  /** For a case from a complete list: how it was made. Else the text is read with the grammar. */
  readonly derivation?: Option.Option<Derivation>
  readonly aims?: ReadonlyArray<string>
}

export interface Judged {
  /** The code of the judge's error, or all of a file with values; none when it accepted. */
  readonly codes: ReadonlyArray<string>
  /** Whether that is what the case was made to get. What it was made for counts only then. */
  readonly asExpected: boolean
}

/**
 * What is read. Reading takes some 10 µs a character and follows brackets on the call stack, and a larger text has no way
 * through the grammar that a small one can't have.
 */
const LONGEST = 5000
const DEEPEST = 50

const isSmall = (text: string): boolean => {
  if (text.length > LONGEST) return false
  const depths = Array.scan(String.split(text, ""), 0, (open, c) => (/[[({<]/.test(c) ? open + 1 : /[\])}>]/.test(c) ? open - 1 : open))
  return Array.every(depths, (open) => open <= DEEPEST)
}

/** Rows for a run, with the grammar given once. A text that is wrong takes no way through the grammar: it only hits its code. */
export const hitting = (grammar: Grammar) => {
  const readers = { file: read(grammar, "file"), schema_file: read(grammar, "schema_file") }
  const found = ({ start, text }: Seen): ReadonlyArray<string> =>
    isSmall(text) ? Result.match(readers[start](text), { onFailure: () => [], onSuccess: rowsOf }) : []

  return (seen: Seen, { codes, asExpected }: Judged): ReadonlyArray<string> =>
    Array.dedupe([
      ...Option.match(seen.derivation ?? Option.none(), { onNone: () => found(seen), onSome: rowsOf }),
      ...Array.map(codes, codeRow),
      ...(asExpected ? seen.aims ?? [] : []),
    ])
}
