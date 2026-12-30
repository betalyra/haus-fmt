/**
 * The rows of the coverage table: what the cases of a run must reach, each at least once. They are read from the
 * specification (its grammar and its error codes) and from the lists' own limits and pairs, not from what a run did.
 */
import { Array, pipe, Record, String } from "effect"
import { CLAUSE_ROWS } from "../grammar/clauses.ts"
import { LIMIT_ROWS } from "../grammar/limits.ts"
import { PAIR_ROWS } from "../grammar/pair-rows.ts"
import { type Grammar, reached, rowsIn } from "../grammar/w3c.ts"
import { IN_COMMENTS } from "../grammar/words.ts"

/** The parts of the table. A mode fills one or more of them, and a run checks those of its modes. */
export type Table = Record.ReadonlyRecord<"haus" | "schema" | "rules" | "values" | "json" | "built" | "files", ReadonlyArray<string>>

export const codeRow = (code: string): string => `code: ${code}`

/** What the catalogue (spec/errors.haus) says of each code: only its name and its category are needed. */
const codesOf = (catalogue: string): ReadonlyArray<{ readonly code: string; readonly category: string }> =>
  Array.map(Array.fromIterable(String.matchAll(/^ {2}code: "([^"]+)",\n {2}category: (\w+),$/gm)(catalogue)), ([, code = "", category = ""]) => ({ code, category }))

/** Codes of other categories that only the check of a value with a schema gives: that it is one value, and the hints about it. */
const OF_VALUES = ["not-one-value", "deprecated", "unlisted-field", "unlisted-tag"]
/**
 * Codes that no text can have, so no mode that reads texts answers for them: they come from a value built in code or an
 * application's codec (spec §11, §13.4; ../api/built.ts). `step-budget` is always a mistake of the binding (§15), so a
 * runner that gives it has failed (../values/lines.ts).
 */
const OF_BUILT = ["codec-rejected", "cannot-encode", "cyclic-value", "value-changed", "codec-unreachable", "unused-codec", "step-budget"]

/** Codes that only a tree of files or packages has, and no schema's text alone (../api/imports.ts). */
const OF_FILES = ["import-not-found", "import-outside-root", "import-cycle", "duplicate-package", "package-manifest", "package-path", "too-many-files", "file-too-large"]

/** Where the definitions of the rule language are entered from the rest of the schema language. */
const RULE_LANGUAGE = ["rule", "fndef", "patdef", "charsdef"]

export const tableOf = (grammar: Grammar, catalogue: string): Table => {
  const haus = reached(grammar, [])("file")
  const schema = Array.difference([...reached(grammar, RULE_LANGUAGE)("schema_file"), ...Array.flatMap(IN_COMMENTS, reached(grammar, []))], [...haus, ...RULE_LANGUAGE])
  const rules = Array.difference(Record.keys(grammar), [...haus, ...schema])
  const grammarRows = (names: ReadonlyArray<string>): ReadonlyArray<string> =>
    Array.flatMap(names, (name) => pipe(Record.get(grammar, name), Array.fromOption, Array.flatMap((expr) => rowsIn(name, expr))))

  const codes = codesOf(catalogue)
  const isRule = String.startsWith("rule-")
  const elsewhere = [...OF_VALUES, ...OF_BUILT, ...OF_FILES]
  const codeRows = (...categories: ReadonlyArray<string>): ReadonlyArray<string> =>
    Array.map(Array.filter(codes, (c) => Array.contains(categories, c.category) && !isRule(c.code) && !Array.contains(elsewhere, c.code)), (c) => codeRow(c.code))
  return {
    haus: [...grammarRows(haus), ...codeRows("Syntax", "Limits", "Streams"), ...LIMIT_ROWS.haus],
    schema: [...grammarRows(schema), ...codeRows("SchemaFiles", "Imports", "Hints"), ...LIMIT_ROWS.schema],
    rules: [...grammarRows(rules), ...Array.map(Array.filter(codes, (c) => isRule(c.code)), (c) => codeRow(c.code)), ...LIMIT_ROWS.rules, ...CLAUSE_ROWS, ...PAIR_ROWS],
    values: [...codeRows("Decoding"), ...Array.map(OF_VALUES, codeRow)],
    json: codeRows("Json"),
    built: Array.map(OF_BUILT, codeRow),
    files: Array.map(OF_FILES, codeRow),
  }
}
