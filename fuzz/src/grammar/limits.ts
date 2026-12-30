/** Every limit that a text can reach, one below, at it and one above (spec/README.md §7, §14, spec/rules.md §7.1). */
import { Array, Option, String } from "effect"
import { Expected, type TextCase } from "./expected.ts"
import { LOADS, refusedWith, type RuleCase, typeWith } from "./rule-case.ts"

interface Limit {
  readonly name: string
  readonly at: number
  /** What a text beyond the limit is rejected with. */
  readonly code: string
  /** A text that reaches exactly `n`. */
  readonly make: (n: number) => string
}

const nested = (open: string, middle: string, close: string) => (n: number): string => `${String.repeat(n)(open)}${middle}${String.repeat(n)(close)}`
const times = (n: number, part: string, between: string): string => Array.join(Array.replicate(part, n), between)

const HAUS: ReadonlyArray<Limit> = [
  { name: "depth of arrays", at: 256, code: "nesting-too-deep", make: nested("[", "1", "]") },
  { name: "depth of records", at: 256, code: "nesting-too-deep", make: nested("{a:", "1", "}") },
  { name: "depth of payloads", at: 256, code: "nesting-too-deep", make: nested("A(", "1", ")") },
  { name: "depth of record payloads", at: 256, code: "nesting-too-deep", make: nested("A{a:", "1", "}") },
  { name: "depth, an empty array inside", at: 256, code: "nesting-too-deep", make: (n) => nested("[", "[]", "]")(n - 1) },
  { name: "depth, an empty record payload inside", at: 256, code: "nesting-too-deep", make: (n) => nested("[", "A{}", "]")(n - 1) },
  { name: "characters of a number", at: 1000, code: "number-too-long", make: (n) => String.repeat(n)("7") },
  { name: "characters of a number, its sign and _ counted", at: 1000, code: "number-too-long", make: (n) => `-1_${String.repeat(n - 3)("7")}` },
  { name: "characters of a binary number", at: 1000, code: "number-too-long", make: (n) => `0b${String.repeat(n - 2)("1")}` },
  { name: "hex digits", at: 829, code: "number-too-long", make: (n) => `0x${String.repeat(n)("f")}` },
  { name: "exponent", at: 6144, code: "exponent-too-large", make: (n) => `1e${n}` },
  { name: "negative exponent", at: 6144, code: "exponent-too-large", make: (n) => `1e-${n}` },
]

const SCHEMA: ReadonlyArray<Limit> = [
  { name: "depth of a type, in parentheses", at: 128, code: "type-too-deep", make: (n) => `type T = ${nested("(", "Int", ")")(n)}` },
  { name: "depth of a type, in records", at: 128, code: "type-too-deep", make: (n) => `type T = ${nested("{a: ", "Int", "}")(n)}` },
  { name: "depth of a type, in variants", at: 128, code: "type-too-deep", make: (n) => `type T = ${nested("<A ", "Int", ">")(n)}` },
  { name: "Secrets around each other", at: 4, code: "type-too-deep", make: (n) => `type T = ${nested("Secret (", "Int", ")")(n)}` },
  { name: "characters of an attribute's text", at: 512, code: "attribute-arguments", make: (n) => `@deprecated("${String.repeat(n)("x")}") type T = Int` },
  // §14 has this chain: with 1020 types that copy the one before the cost is just below 2^24.
  { name: "load cost, by spreads", at: 1020, code: "schema-too-large", make: (n) => `type R0 = { f0: Int }\n${Array.join(Array.makeBy(n, (i) => `type R${i + 1} = { ...R${i}, f${i + 1}: Int }`), "\n")}` },
]

const onText = (...conditions: ReadonlyArray<string>): string => typeWith("String", "s", conditions, '""')
const onTag = (pattern: string): string => `type T = < >\n  by "test"\n  where tag is ${pattern}\n  ok A\n  bad A\n`

const RULES: ReadonlyArray<Limit> = [
  // The `is` is one operation, each capture another.
  { name: "operations of a tag clause", at: 32, code: "rule-too-large", make: (n) => onTag(Array.join(Array.makeBy(n - 1, (i) => `{c${i}: "A"}`), " ")) },
  // `len`, n - 2 sums and the comparison.
  { name: "operations of a case clause", at: 96, code: "rule-too-large", make: (n) => onText(`len(s) + ${times(n - 2, "1", " + ")} > 0`) },
  // Twice the width of the pattern, which is two more than the count, and one for `len` where the number is odd.
  { name: "steps for a character", at: 64, code: "rule-too-large", make: (n) => `chars c = "a" | "b"\n\n${onText(`s is c* "a" c*${Math.floor(n / 2) - 2}`, ...(n % 2 === 1 ? ["len(s) > 0"] : []))}` },
  { name: "depth of a pattern", at: 128, code: "rule-too-large", make: (n) => onText(`s is ${nested("(", '"a"', ")")(n)}`) },
  { name: "depth of an expression", at: 128, code: "rule-too-large", make: (n) => onText(`len(s) > ${nested("(", "5", ")")(n)}`) },
  { name: "digits of a capture", at: 18, code: "rule-too-large", make: (n) => onText(`s is {d: digit*${n} in 0..9}`) },
  { name: "characters of a message", at: 512, code: "rule-too-large", make: (n) => onText(`len(s) > 0 otherwise "${String.repeat(n)("x")}"`) },
  { name: "characters of a rule's number", at: 1000, code: "number-too-long", make: (n) => typeWith("Int", "i", [`i in {${String.repeat(n)("7")}}`], "1") },
]

const STEPS = [-1, 0, 1] as const
export const limitRow = (name: string, step: number): string => `limit: ${name}, ${step > 0 ? "+" : ""}${step}`
export const LIMIT_ROWS = {
  haus: Array.flatMap(HAUS, (l) => Array.map(STEPS, (step) => limitRow(l.name, step))),
  schema: Array.flatMap(SCHEMA, (l) => Array.map(STEPS, (step) => limitRow(l.name, step))),
  rules: Array.flatMap(RULES, (l) => Array.map(STEPS, (step) => limitRow(l.name, step))),
}

const texts = (limits: ReadonlyArray<Limit>): ReadonlyArray<TextCase> =>
  Array.flatMap(limits, ({ name, at, code, make }) =>
    Array.map(STEPS, (step) => ({
      text: make(at + step),
      expected: step > 0 ? Expected.Wrong({ codes: [code] }) : Expected.Right(),
      derivation: Option.none(),
      aims: [limitRow(name, step)],
    })))

export const hausLimits: ReadonlyArray<TextCase> = texts(HAUS)
export const schemaLimits: ReadonlyArray<TextCase> = texts(SCHEMA)
/** Only loaded, with no values. */
export const ruleLimits: ReadonlyArray<RuleCase> = Array.flatMap(RULES, ({ name, at, code, make }) =>
  Array.map(STEPS, (step) => ({ text: make(at + step), cases: [], expect: Option.some(step > 0 ? refusedWith(code) : [LOADS]), derivation: Option.none(), aims: [limitRow(name, step)] })))
