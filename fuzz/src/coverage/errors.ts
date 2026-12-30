/** The rows that the value modes fill: the codes of the errors that decoding, encoding and the JSON forms can give. */
import { Array, Option, pipe, Record } from "effect"
import { said, Said } from "../core/answer.ts"
import type { Answers } from "../core/judge.ts"
import type { Coverage } from "../run/fuzz.ts"
import { EXCEPTIONS } from "./exceptions.ts"
import { codeRow, type Table } from "./table.ts"
import { type Exception, gaps, gapText } from "./tally.ts"

/** The row of Lean's error, if the table has it: `-` is no code. */
export const codeRows = ({ judge }: Answers): ReadonlyArray<string> =>
  pipe(
    Option.flatMap(said(judge), Said.$match({ Accepted: () => Option.none(), Rejected: (r) => r.error })),
    Option.filter(({ code }) => code !== "-"),
    Option.match({ onNone: () => [], onSome: ({ code }) => [codeRow(code)] }),
  )

/**
 * What a mode's run must reach of a part of the table: all but the exceptions, and what `elsewhere` leaves to another
 * mode.
 */
export const coveringCodes = <Case>(table: Table, part: keyof Table, elsewhere: ReadonlyArray<Exception>, rows: Coverage<Case>["rows"]): Coverage<Case> => {
  const mine = Array.difference(table[part], Array.map(elsewhere, (e) => e.row))
  const whole = Array.flatten(Record.values(table))
  return {
    rows,
    gaps: (hits) => Array.map(gaps(whole, mine, EXCEPTIONS)(hits), gapText),
  }
}
