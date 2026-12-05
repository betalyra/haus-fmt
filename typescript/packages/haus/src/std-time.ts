/**
 * std/time (core §13.2): which strings each of its types accepts, as the
 * rules of its schema say (`spec/std/time.schema.haus`, built in as
 * `STD_TIME_SCHEMA`), checked by the rule engine like the rules of any
 * schema. The types themselves are built in (core §15): a value that isn't
 * the type's tag with one string is `type-mismatch`, and a string its rule
 * rejects is `invalid-time` at the string, not `rule-rejected`.
 *
 * The schema is loaded once, when a std/time string is first checked.
 */
import { quoteText } from "./chars.js"
import { STD_TIME_SCHEMA } from "./official-texts.js"
import type { RuleCheck } from "./rules/compile.js"
import { parseSchemaFile } from "./schema-file.js"

export const STD_TIME_TYPES = ["Date", "Time", "DateTime", "Instant", "ZonedDateTime", "Duration", "YearMonth", "TimeZone"] as const
export type StdTimeType = (typeof STD_TIME_TYPES)[number]

let loaded: ReadonlyMap<string, RuleCheck> | undefined

/** The rules of std/time's types, by name, from its schema. */
const rules = (): ReadonlyMap<string, RuleCheck> =>
  (loaded ??= new Map(parseSchemaFile(STD_TIME_SCHEMA, { id: "std/time" }).definitions.flatMap((d) => (d.rule === undefined ? [] : [[d.name, d.rule] as const]))))

/** Why `text` is not a valid value of the std/time type `type` (its rule's message), or undefined if it is. */
export function checkStdTime(type: StdTimeType, text: string): string | undefined {
  const why = rules().get(type)!({ _tag: type, values: [text] })
  return why === undefined ? undefined : `"${quoteText(text)}" is not a valid ${type}: ${why}`
}

export const isStdTimeType = (name: string): name is StdTimeType => (STD_TIME_TYPES as readonly string[]).includes(name)
