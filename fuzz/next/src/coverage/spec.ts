/** The grammar and the table of the specification in this checkout, for a mode that must reach a part of the table. */
import { Array, Effect, FileSystem, Option, Record, Result, Schema } from "effect"
import { type Grammar, readGrammar } from "../grammar/w3c.ts"
import { said, type Said } from "../core/answer.ts"
import type { Coverage } from "../run/fuzz.ts"
import { EXCEPTIONS } from "./exceptions.ts"
import { hitting, type Seen } from "./hits.ts"
import { type Table, tableOf } from "./table.ts"
import { gaps, gapText } from "./tally.ts"

const SPEC = `${import.meta.dirname}/../../../../spec`

/** spec/grammar.ebnf isn't in the notation that ../grammar/w3c.ts reads. */
export class UnreadableGrammar extends Schema.TaggedError<UnreadableGrammar, { readonly brand: unique symbol }>()("UnreadableGrammar", { message: Schema.String }) {}

export interface Spec {
  readonly grammar: Grammar
  /** The text of spec/errors.haus. */
  readonly catalogue: string
  readonly table: Table
}

export const spec = Effect.gen(function* () {
  const fs = yield* FileSystem.FileSystem
  const text = yield* fs.readFileString(`${SPEC}/grammar.ebnf`)
  const catalogue = yield* fs.readFileString(`${SPEC}/errors.haus`)
  const grammar = yield* Effect.fromResult(Result.mapError(readGrammar(text), ({ near }) => UnreadableGrammar.make({ message: `grammar.ebnf isn't in the W3C's notation near ${near}` })))
  return { grammar, catalogue, table: tableOf(grammar, catalogue) } satisfies Spec
})

/** What of a case the table looks at, and the judge's codes; none for a case that isn't of the complete list, so that the table is filled by the same cases in every run. */
export type Look<Case> = (c: Case, judge: Said) => Option.Option<{ readonly seen: Seen; readonly codes: ReadonlyArray<string>; readonly asExpected: boolean }>

/** The complete list must reach this part of the table, but for the exceptions. */
export const covering = <Case>({ grammar, table }: Spec, part: keyof Table, look: Look<Case>): Coverage<Case> => {
  const hit = hitting(grammar)
  const whole = Array.flatten(Record.values(table))
  return {
    rows: (c, { judge }) => Option.match(Option.flatMap(said(judge), (what) => look(c, what)), { onNone: () => [], onSome: ({ seen, codes, asExpected }) => hit(seen, { codes, asExpected }) }),
    gaps: (hits) => Array.map(gaps(whole, table[part], EXCEPTIONS)(hits), gapText),
  }
}
