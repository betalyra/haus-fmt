/**
 * Differences between a binding and Lean that are found, not yet repaired, and not counted as findings. An entry says on
 * which inputs, by which runners, and with which two codes. A run with a complete list complains about one that no longer
 * differs, so the list gets shorter by itself.
 */
import { String } from "effect"
import type { Known } from "./core/known.ts"
import type { SchemaText } from "./modes/schema-runners.ts"

const like = (pattern: RegExp) => ({ text }: SchemaText): boolean => pattern.test(new TextDecoder().decode(text))
const word = (words: string): string => `(?:${String.replaceAll(" ", "|")(words)})(?![A-Za-z0-9_])`
/** Words that are no parameter (rules.syntax.words-not-parameters). */
export const NOT_PARAMETERS = "import closed type fn pattern chars where is otherwise in by ok bad tag if then else and or not div mod has len digit upper lower alpha alnum"

export const KNOWN_SCHEMAS: ReadonlyArray<Known<SchemaText>> = [
  {
    example: "type T = _ Int",
    why: "`_` where a type's name goes is one mistake with a code of its own (spec §17), also before an argument",
    runners: ["rust", "go", "swift", "jvm"],
    codes: { judge: "underscore-type", says: "schema-syntax" },
    like: like(/\b_\b/),
  },
  {
    example: "type T = { ...in }",
    why: "a reserved word is no parameter by the grammar, so this isn't a spread of one",
    runners: ["typescript", "effect", "rust", "python", "go", "swift", "jvm", "zig", "ocaml", "blood"],
    codes: { judge: "schema-syntax", says: "row-parameter" },
    like: like(new RegExp(`\\.\\.\\.${word(NOT_PARAMETERS)}`)),
  },
  {
    example: "type T = < @deprecated ... >",
    why: "an attribute before a spread is a mistake whatever follows the three dots",
    runners: ["rust", "go", "swift", "jvm"],
    codes: { judge: "attribute-on-spread", says: "schema-syntax" },
    like: like(/@\w+\s*\.\.\./),
  },
]
