/**
 * What Lean doesn't say: every mistake of a value, where Lean's decoder names one, and the hints. The old fuzzer takes
 * TypeScript's check for it, and so does this file, in this process. It is a second opinion, never the judge: what rests
 * on it is counted apart (`Beyond`, ../core/judge.ts).
 */
import { Array, HashMap, String } from "effect"
import { hostText, toIssue, type Issue } from "../../../src/all-errors-cases.ts"
import { checkText, parseSchemaFile, type SchemaFile } from "../../../../typescript/packages/haus/dist/index.js"
import type { Suite } from "./suites.ts"

interface Checked {
  readonly issues: ReadonlyArray<Issue>
  /** There are more: the check stops at a number of them. */
  readonly stopped: boolean
}

/** Checks a text with a type of one of the suites. */
export type Check = (suite: string, type: string, text: Uint8Array) => Checked

export const checking = (suites: ReadonlyArray<Suite>): Check => {
  const files = HashMap.fromIterable(Array.map(suites, (s): readonly [string, SchemaFile] => [s.name, parseSchemaFile(s.text)]))
  return (suite, type, text) => {
    const { issues, stopped } = checkText(HashMap.getUnsafe(files, suite), type, hostText(text))
    return { issues: Array.map(issues, toIssue), stopped: stopped === true }
  }
}

/** Whether the text has a mistake with this code at this place. A long key is cut in an issue's place, so it can't be told from another. */
export const hasMistake = ({ issues, stopped }: Checked, code: string, place: string): boolean =>
  stopped || Array.some(issues, (i) => i.kind !== "hint" && i.code === code && ((i.kind === "syntax" ? "$" : i.place) === place || String.includes("…")(i.place)))
