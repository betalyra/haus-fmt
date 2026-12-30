/** Which clause speaks for a value: tag clause or not, a clause for its case or for the other, payload or not (spec/rules.md §9.1). */
import { Array, Option } from "effect"
import { accepted, LOADS, refusedWith, rejected, type RuleCase } from "./rule-case.ts"

const TAG = 'where tag is "A" | "B" otherwise "tag"'
const OF_A = 'where A: 1 > 2 otherwise "case"'
const OF_B = 'where B(n): n > 0 otherwise "case"'

const VALUES = [{ s: "A", payload: false }, { s: "B(1)", payload: true }, { s: "B(0)", payload: true }, { s: "C", payload: false }, { s: "C(1)", payload: true }]
const CASES = [{ name: "no case clause", clauses: [] }, { name: "clause of the bare case", clauses: [OF_A] }, { name: "clause of the other case", clauses: [OF_B] }]

export const clauseRow = (tag: boolean, cases: string, payload: boolean): string =>
  `clauses: ${tag ? "tag clause" : "no tag clause"}, ${cases}, ${payload ? "payload" : "no payload"}`
export const CLAUSE_ROWS: ReadonlyArray<string> = Array.flatMap([true, false], (tag) => Array.flatMap(CASES, ({ name }) => Array.map([true, false], (payload) => clauseRow(tag, name, payload))))

/** The message of the first clause that rejects a value: the tag clause takes no payload, whatever the tag. */
const message = (tag: boolean, clauses: ReadonlyArray<string>, s: string, payload: boolean): Option.Option<string> => {
  if (tag && (payload || s === "C")) return Option.some("tag")
  return (s === "A" && Array.contains(clauses, OF_A)) || (s === "B(0)" && Array.contains(clauses, OF_B)) ? Option.some("case") : Option.none()
}

/** One value a file, so that a row counts the values of its own. Beside a tag clause, one for a case with a payload is never reached: refused (§4.3). */
export const clauseFiles: ReadonlyArray<RuleCase> = Array.flatMap([true, false], (tag) =>
  Array.flatMap(CASES, ({ name, clauses }) =>
    Array.map(VALUES, ({ s, payload }): RuleCase => {
      const all = [...(tag ? [TAG] : []), ...clauses]
      const rule = Array.isReadonlyArrayEmpty(all) ? "" : `\n  by "test"\n  ${Array.join(all, "\n  ")}\n  ok A\n  bad A`
      return {
        text: `type T = < A | B Int32 >${rule}\n`,
        cases: [{ type: "=T", s }],
        expect: Option.some(tag && Array.contains(clauses, OF_B)
          ? refusedWith("rule-invalid")
          : [LOADS, Option.match(message(tag, clauses, s, payload), { onNone: () => accepted(0), onSome: (m) => rejected(0, m) })]),
        derivation: Option.none(),
        aims: [clauseRow(tag, name, payload)],
      }
    })))
