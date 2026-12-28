/**
 * What spec §11 says about a layout's text, whoever wrote it. The rules are checked by the old fuzzer's functions
 * (../../../src/format-rules.ts, `layoutFailures` and `layoutRules`), which read the text with the TypeScript binding.
 */
import { Array, Formatter, Option, pipe, Record, Schema, String } from "effect"
import { layoutFailures, layoutRules, valuesOf, withoutBlankLines } from "../../../src/format-rules.ts"
import { format, parseDocument } from "../../../../typescript/packages/haus/dist/index.js"
import type { Result } from "../core/answer.ts"
import type { Layout } from "./format.ts"

const rules = (text: string, layout: Layout): ReadonlyArray<string> => Array.map(layoutRules(layout.style, text, layout), ([rule]) => rule)

export const brokenByFormatting = (input: string, output: string, layout: Layout): ReadonlyArray<string> =>
  Array.dedupe(Array.map(layoutFailures(layout.style, input, output, layout), ({ check }) => check))

const strings = Schema.decodeUnknownOption(Schema.fromJsonString(Schema.Array(Schema.String)))
/** The canonical forms of a text's values; none when it isn't haus. */
const canonical = (text: string): Option.Option<ReadonlyArray<string>> => Option.flatMap(Option.fromUndefinedOr(valuesOf(text)), strings)

const unless = (holds: boolean, rule: string): ReadonlyArray<string> => (holds ? [] : [rule])

/** Written values must read as the document's, keep the layout's rules, and stand on one line each but in pretty. */
export const brokenByWriting = (input: string, result: Result, layout: Layout): ReadonlyArray<string> => {
  const alone = Option.getOrElse(Option.flatMap(Record.get(result, "values"), strings), () => [])
  const file = Option.getOrElse(Record.get(result, "file"), () => "")
  const want = Option.map(canonical(input), (all) => Formatter.formatJson(all))
  const reads = (texts: Option.Option<ReadonlyArray<string>>) => Option.exists(texts, (all) => Option.contains(want, Formatter.formatJson(all)))
  const each = pipe(alone, Array.map((text) => Option.filter(canonical(text), (one) => one.length === 1)), Option.all, Option.map(Array.flatten))
  return Array.dedupe([
    ...unless(reads(each), "each written value reads as it was"),
    ...unless(reads(canonical(file)), "the written file reads as it was"),
    ...unless(layout.style === "pretty" || !Array.some(alone, (text) => Option.isSome(String.match(/[\n\r\u2028\u2029]/)(text))), "a value is on one line"),
    // A value alone is never followed by a comma, also when the file is a stream.
    ...Array.flatMap(alone, (text) => rules(text, { ...layout, stream: false })),
    ...rules(file, layout),
  ])
}

/** Formatting a layout without comments as pretty gives the pretty file without its comments, but for blank lines. */
export const isPrettyWithoutComments = (input: string, output: string, layout: Layout): boolean => {
  const { values } = parseDocument(input)
  const bare = format(values, { style: "pretty", indent: layout.indent, width: layout.width, stream: layout.stream, source: input, comments: [] })
  return withoutBlankLines(output) === withoutBlankLines(bare)
}
