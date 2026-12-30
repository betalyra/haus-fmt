/** What the lists of the rule language expect, by examples that can be checked by hand. */
import { assert, describe, it } from "@effect/vitest"
import { Array, Iterable, Option, String } from "effect"
import { clauseFiles } from "../src/grammar/clauses.ts"
import { EDGES, edgeOf, MAX, MIN, PLACES } from "../src/grammar/edges.ts"
import { hausLimits, ruleLimits, schemaLimits } from "../src/grammar/limits.ts"
import { operatorFiles } from "../src/grammar/operators.ts"
import { codesIn, type RuleCase, textsOf } from "../src/grammar/rule-case.ts"
import { scalarFiles } from "../src/grammar/scalars.ts"

/** The expected lines of the first file with this condition, and this value. */
const expected = (files: Iterable<RuleCase>, condition: string, value: string) =>
  Iterable.findFirst(files, (f) => String.includes(`: ${condition} otherwise`)(f.text) && f.cases[0]?.s === value).pipe(
    Option.flatMap((f) => f.expect),
    Option.getOrElse(() => ["no such file"]),
  )

describe("operators", () => {
  const refused = ["load err rule-invalid"]
  it("round down, and stay exact beyond 2^53", () => {
    assert.deepStrictEqual(expected(operatorFiles, "(n mod 9007199254740993) == r", "T(-1, 9007199254740992)"), ["load ok", "0 ok", "1 no 6d"])
    assert.deepStrictEqual(expected(operatorFiles, "(n div 2) == r", "T(-1, -1)"), ["load ok", "0 ok", "1 no 6d"])
    assert.deepStrictEqual(expected(operatorFiles, "n > 9007199254740992", "T(9007199254740993, 0)"), ["load ok", "0 ok"])
    assert.deepStrictEqual(expected(operatorFiles, "n == 9007199254740992", "T(9007199254740993, 0)"), ["load ok", "0 no 6d"])
  })
  it("refuse what could leave 64 bits, a divisor below 1, and a literal that can't be written", () => {
    assert.deepStrictEqual(expected(operatorFiles, `(${MAX} + 1) == r`, 'T("", 0)'), refused)
    assert.deepStrictEqual(expected(operatorFiles, "(n mod 0) == r", "T(1, 0)"), refused)
    assert.deepStrictEqual(expected(operatorFiles, `n < ${MIN}`, "T(1, 0)"), refused)
    assert.deepStrictEqual(expected(operatorFiles, `n in {${MIN}}`, "T(1, 0)"), ["load ok", "0 no 6d"])
  })
})

describe("numbers that are only compared", () => {
  const of = (type: string) => Iterable.filter(scalarFiles, (f) => String.includes(type)(f.text))
  it("compare by value, floats after rounding, and NaN with nothing", () => {
    assert.deepStrictEqual(expected(of("Decimal"), "p == 0.1", "T(0.10000000000000001)"), ["load ok", "0 no 6d"])
    assert.deepStrictEqual(expected(of("Decimal"), "p == 1.0", "T(1)"), ["load ok", "0 ok"])
    assert.deepStrictEqual(expected(of("Float32"), "p != 1", "T(NaN)"), ["load ok", "0 no 6d"])
    assert.deepStrictEqual(expected(of("Float64"), "p == 9007199254740992", "T(9007199254740993)"), ["load ok", "0 ok"])
  })
})

describe("edges", () => {
  it("these places, with both signs: one less here is a row less in the table, and nothing else would say so", () =>
    assert.deepStrictEqual(Array.filter(Array.map(PLACES, (p) => p.name), (name) => !/^-/.test(name)), ["0", "small", "2^24", "2^31", "2^32", "2^53", "10^18", "2^62", "2^63"]))
  it("each number once, and near a place that the table has", () => {
    assert.strictEqual(Array.dedupe(EDGES).length, EDGES.length)
    assert.deepStrictEqual(Array.difference(Array.map(EDGES, edgeOf), Array.map(PLACES, (p) => p.name)), [])
    assert.deepStrictEqual(Array.map([0n, 7n, -1n, 2n ** 53n - 49n, -(2n ** 63n)], edgeOf), ["0", "small", "-small", "2^53", "-2^63"])
  })
})

it("limits have one text below, one at and one above", () => {
  const steps = (cases: ReadonlyArray<{ readonly aims?: ReadonlyArray<string> }>) => Array.map(cases, (c) => String.replace(/.*, /, "")(c.aims?.[0] ?? ""))
  Array.forEach([hausLimits, schemaLimits, ruleLimits], (cases) => assert.deepStrictEqual(Array.dedupe(steps(cases)), ["-1", "0", "+1"]))
  assert.deepStrictEqual(Array.map(Array.filter(hausLimits, (c) => /^7+$/.test(c.text)), (c) => c.text.length), [999, 1000, 1001])
})

it("a tag clause takes no value with a payload, and no clause for a case that has one", () =>
  assert.deepStrictEqual(Array.dedupe(Array.map(Array.filter(clauseFiles, (f) => String.includes("where tag")(f.text) && /\(/.test(f.cases[0]?.s ?? "")), (f) => Array.join(Option.getOrThrow(f.expect), ", "))), ["load ok, 0 no 746167", "load err rule-invalid"]))

it("all texts of up to n letters", () => assert.deepStrictEqual(textsOf(["a", "1"], 2), ["", "a", "1", "aa", "a1", "1a", "11"]))

it("codes in a runner's lines", () => {
  assert.deepStrictEqual(codesIn(["load err rule-invalid"]), ["rule-invalid"])
  assert.deepStrictEqual(codesIn(["load ok", "0 ok", "1 no 6d", "2 at $[0] 6d", "3 err out-of-range"]), ["rule-rejected", "out-of-range"])
})
