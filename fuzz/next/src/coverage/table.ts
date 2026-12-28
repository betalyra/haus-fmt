/**
 * The rows of the coverage table: what the cases of a run must reach, each at least once. They are read from the
 * specification (its grammar and its error codes) and from the lists' own limits and pairs, not from what a run did.
 */
import { Array, pipe, Record, String } from "effect"
import { CLAUSE_ROWS } from "../grammar/clauses.ts"
import { LIMIT_ROWS } from "../grammar/limits.ts"
import { PAIR_ROWS } from "../grammar/pair-rows.ts"
import { type Grammar, reached, rowsIn } from "../grammar/w3c.ts"

/** The parts of the table. A mode fills one or more of them, and a run checks those of its modes. */
export type Table = Record.ReadonlyRecord<"haus" | "schema" | "rules" | "values" | "json", ReadonlyArray<string>>

export const codeRow = (code: string): string => `code: ${code}`

/** What the catalogue (spec/errors.haus) says of each code: only its name and its category are needed. */
const codesOf = (catalogue: string): ReadonlyArray<{ readonly code: string; readonly category: string }> =>
  Array.map(Array.fromIterable(String.matchAll(/^ {2}code: "([^"]+)",\n {2}category: (\w+),$/gm)(catalogue)), ([, code = "", category = ""]) => ({ code, category }))

/** Where the definitions of the rule language are entered from the rest of the schema language. */
const RULE_LANGUAGE = ["rule", "fndef", "patdef", "charsdef"]

export const tableOf = (grammar: Grammar, catalogue: string): Table => {
  const haus = reached(grammar, [])("file")
  const schema = Array.difference(reached(grammar, RULE_LANGUAGE)("schema_file"), [...haus, ...RULE_LANGUAGE])
  const rules = Array.difference(Record.keys(grammar), [...haus, ...schema])
  const grammarRows = (names: ReadonlyArray<string>): ReadonlyArray<string> =>
    Array.flatMap(names, (name) => pipe(Record.get(grammar, name), Array.fromOption, Array.flatMap((expr) => rowsIn(name, expr))))

  const codes = codesOf(catalogue)
  const isRule = String.startsWith("rule-")
  const codeRows = (...categories: ReadonlyArray<string>): ReadonlyArray<string> =>
    Array.map(Array.filter(codes, (c) => Array.contains(categories, c.category) && !isRule(c.code)), (c) => codeRow(c.code))
  return {
    haus: [...grammarRows(haus), ...codeRows("Syntax", "Limits", "Streams"), ...LIMIT_ROWS.haus],
    schema: [...grammarRows(schema), ...codeRows("SchemaFiles", "Imports", "Hints"), ...LIMIT_ROWS.schema],
    rules: [...grammarRows(rules), ...Array.map(Array.filter(codes, (c) => isRule(c.code)), (c) => codeRow(c.code)), ...LIMIT_ROWS.rules, ...CLAUSE_ROWS, ...PAIR_ROWS],
    values: codeRows("Decoding"),
    json: codeRows("Json"),
  }
}
