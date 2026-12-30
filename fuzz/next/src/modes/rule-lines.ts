/** The lines of the rule runners (test-suite/rules/formats.md, Appendix A): for each file `FILE load ok` or `FILE load err CODE`, and for each of its values `FILE VALUE VERDICT`. */
import { Array, Option, pipe, Record, Result, String } from "effect"
import { Hex } from "effect/encoding"
import { STEP_BUDGET } from "../../../src/step-budget.ts"
import { Answer, type HausError } from "../core/answer.ts"
import type { Arrange, ReadLine } from "../core/lines.ts"
import { LOADS } from "../grammar/rule-case.ts"

/** A file's name without its extension, and its number in the lines. */
export const fileKey = (k: number): string => String.padStart(5, "0")(`${k}`)
const VERDICT = /^(?:ok|no (?:[0-9a-f]{2})*|at \S+ (?:[0-9a-f]{2})*|err ([a-z][a-z0-9-]*))$/

/** `step-budget` is a mistake of the binding, whoever else says it (spec §15): no answer. */
const isVerdict = (text: string): boolean => Option.exists(String.match(VERDICT)(text), ([, code]) => code !== STEP_BUDGET)

/** One line for each file: what its lines say without its number, joined by line breaks. A file that is left out leaves a line too few. */
export const byFile: Arrange = (lines) =>
  pipe(
    lines,
    Array.map((line) => [String.slice(0, 5)(line), String.slice(6)(line)] as const),
    Array.match({ onEmpty: () => [], onNonEmpty: Array.groupWith(([a], [b]) => a === b) }),
    Array.map((group, k) => Array.join(Array.map(group, ([key, rest]) => (key === fileKey(k) ? rest : `${key} ${rest}`)), "\n")),
  )

const error = (code: string, details: HausError["details"] = {}): Answer => Answer.Rejected({ error: Option.some({ code, line: 0, column: 0, details }) })

/** The rule runners leave out core §14, and answer a file with an error of it "somehow" (Appendix A). Some name this one, others don't. */
const compared = (code: string): string => (code === "type-too-deep" ? "schema-syntax" : code)

/** A file as one answer: refused with a code, or loaded, with a verdict for each value. */
export const fileLine: ReadLine = (text) => {
  const [load = "", ...verdicts] = String.split(text, "\n")
  const refused = String.match(/^load err ([a-z][a-z0-9-]*)$/)(load)
  if (Option.isSome(refused)) {
    const [, code = ""] = refused.value
    return code === STEP_BUDGET || Array.isReadonlyArrayNonEmpty(verdicts) ? Option.none() : Option.some(error(compared(code)))
  }
  const areNumbered = Array.every(verdicts, (v, i) => String.startsWith(`${i} `)(v) && isVerdict(String.slice(`${i} `.length)(v)))
  return load === LOADS && areNumbered ? Option.some(Answer.Accepted({ result: { verdicts: Array.join(verdicts, "\n") } })) : Option.none()
}

/** The lines that an answer was read from. */
export const linesOf: (answer: Answer) => ReadonlyArray<string> = Answer.$match({
  Accepted: ({ result }) => [LOADS, ...Array.filter(String.split(Option.getOrElse(Record.get(result, "verdicts"), () => ""), "\n"), String.isNonEmpty)],
  Rejected: (r) => Array.map(Option.toArray(r.error), (e) => `load err ${e.code}`),
  BadOutput: () => [],
  Contradiction: () => [],
  NoAnswer: () => [],
  NotAsked: () => [],
  SitsOut: () => [],
})

/** A file must have a verdict for each value: too few from every runner alike would be agreement. */
export const wantsAll = (values: number, answer: Answer): Answer => {
  const verdicts = linesOf(answer).length - 1
  return Answer.$is("Accepted")(answer) && verdicts !== values ? Answer.BadOutput({ line: `${verdicts} verdicts for ${values} values` }) : answer
}

/** One line for each value, where all are of one schema that is there again in each file. A line out of place stays whole, and isn't a verdict. */
export const byValue: Arrange = (lines) =>
  Array.flatten(Array.mapAccum(lines, { file: -1, value: 0 }, ({ file, value }, line): readonly [{ readonly file: number; readonly value: number }, ReadonlyArray<string>] => {
    if (line === `${fileKey(file + 1)} ${LOADS}`) return [{ file: file + 1, value: 0 }, []]
    const key = `${fileKey(file)} ${value} `
    return [{ file, value: value + 1 }, [String.startsWith(key)(line) ? String.slice(key.length)(line) : line]]
  })[1])

const message = (hex: string): Option.Option<string> => Result.getSuccess(Hex.decodeString(hex))

/** The verdict on one value. The type's own rule and a part's rule are told apart, also when both are at `$`. */
export const valueLine: ReadLine = (text) => {
  if (!isVerdict(text)) return Option.none()
  const [kind, ...rest] = String.split(text, " ")
  const rejected = (path: string, hex: string) => Option.map(message(hex), (m) => error("rule-rejected", { path, message: m }))
  switch (kind) {
    case "ok": return Option.some(Answer.Accepted({ result: {} }))
    case "no": return rejected("of the type", rest[0] ?? "")
    case "at": return rejected(rest[0] ?? "", rest[1] ?? "")
    default: return Option.some(error(rest[0] ?? ""))
  }
}
