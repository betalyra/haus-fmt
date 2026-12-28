/** What the limits fuzzer takes for right, on the examples of spec §7, and what it calls a difference: `node --test fuzz/src/`. */
import assert from "node:assert/strict"
import test from "node:test"
import { Rng } from "./generate.ts"
import { breaksOff, canonicalText, completeList, counted, DEFAULTS, depthOf, hexDigits, line, normalized, place, randomCase, type Tree, wanted, type Case } from "./limits-gen.ts"
import { readOutcome, wrong } from "./limits.ts"

const one: Tree = { k: "number", literal: "1" }
const record: Tree = { k: "record", fields: [["a", one]] }
const some = (x: Tree, braces = false): Tree => ({ k: "tag", tag: "Some", args: [x], braces })
const bytes = (s: string) => new Uint8Array(Buffer.from(s))
const lines = { kind: "json-lines", limits: { ...DEFAULTS, depth: 257 }, bytes: bytes(""), want: "ok" } as const satisfies Case

test("characters, places and the hex digit limit, as in spec §7 and §8", () => {
  assert.equal(counted("\uFEFF😀1"), 2)
  assert.equal(place("\uFEFFx", 1), "1:2")
  assert.equal(place('😀\r\n😀"', 6), "2:2")
  assert.deepEqual([0, 1, 2, 3, 1000].map(hexDigits), [0, 0, 0, 1, 829])
  assert.deepEqual(["-0xF_F", "1.50E+007", "1_000", "1e-0"].map(normalized), ["-255", "1.50e7", "1000", "1e0"])
})

test("depth: Some({ a: 1 }) needs 2 as a text and 1 as a value, Some { a: 1 } needs 1", () => {
  const depth1 = { ...DEFAULTS, depth: 1 }
  assert.deepEqual([some(record), some(record, true), some(one), some({ k: "array", items: [] }), some(some(one))].map(depthOf), [1, 1, 1, 2, 2])
  assert.deepEqual(wanted("parse", some(record), "Some({ a: 1 })", depth1), { code: "nesting-too-deep", at: "1:6" })
  assert.equal(wanted("parse", some(record, true), "Some { a: 1 }", depth1), "ok")
  assert.equal(wanted("write", some(record), "Some({ a: 1 })", depth1), "ok")
})

test("numbers: a reader counts the literal as written, an encoder the normalized one", () => {
  const million: Tree = { k: "number", literal: "1_000_000" }
  const l = { ...DEFAULTS, number: 8 }
  assert.deepEqual(wanted("parse", million, "1_000_000", l), { code: "number-too-long", at: "1:1" })
  assert.equal(wanted("write", million, "1_000_000", l), "ok")
})

test("a value built has two characters more than its canonical form: [1,2] has length 7", () => {
  const pair: Tree = { k: "array", items: [one, { k: "number", literal: "2" }] }
  assert.equal(canonicalText(pair), "[1,2]")
  assert.equal(wanted("write", pair, "[1, 2]", { ...DEFAULTS, text: 7 }), "ok")
  assert.deepEqual(wanted("write", pair, "[1, 2]", { ...DEFAULTS, text: 6 }), { code: "text-too-long" })
})

test("a depth that a binding doesn't support is refused, whatever the input", () => {
  const [ok, refused] = [readOutcome("ok "), readOutcome("err $ unsupported-depth depth limit 257")]
  assert.equal(wrong({ deepest: 256 }, lines, ok, undefined), "ok, not unsupported-depth")
  assert.equal(wrong({ deepest: 256 }, lines, refused, undefined), undefined)
  assert.equal(wrong({ deepest: 512 }, lines, refused, undefined), "unsupported-depth, not ok")
})

test("codes, places and values are compared, open places aren't", () => {
  const r = { deepest: 256 }
  const deep: Case = { kind: "parse", limits: { ...DEFAULTS, depth: 0 }, bytes: bytes(" []"), want: { code: "nesting-too-deep", at: "1:2" } }
  assert.equal(wrong(r, deep, readOutcome("err 1:2 nesting-too-deep x"), undefined), undefined)
  assert.match(wrong(r, deep, readOutcome("err 1:1 nesting-too-deep x"), undefined)!, /at 1:1, not at 1:2/)
  assert.equal(wrong(r, { ...deep, kind: "json-read" }, readOutcome("err $._value nesting-too-deep x"), readOutcome("err $ nesting-too-deep x")), undefined)
  const one: Case = { kind: "parse", limits: DEFAULTS, bytes: bytes("1.0") }
  assert.match(wrong(r, one, readOutcome("ok 1"), readOutcome("ok 1.0"))!, /Lean/)
  assert.match(wrong(r, one, readOutcome("ok 1"), readOutcome("err 1:1 number-too-long x"))!, /Lean/)
  assert.equal(wrong(r, one, readOutcome("nonsense"), undefined), "nonsense")
  assert.equal(wrong(r, one, readOutcome("skip"), undefined), undefined)
})

test("the complete list has every kind at every kind of limit, each case once, and an empty text with a depth no binding has", () => {
  const list = completeList()
  assert.equal(new Set(list.map(line)).size, list.length)
  assert.ok(list.some((c) => line(c) === line(lines)))
  for (const kind of ["parse", "stream", "json-read", "json-import", "json-lines", "write"]) {
    for (const code of ["ok", "nesting-too-deep", "number-too-long", "exponent-too-large", "text-too-long"]) {
      assert.ok(list.some((c) => c.kind === kind && c.want !== undefined && (c.want === "ok" ? "ok" : c.want.code) === code), `${kind} ${code}`)
    }
  }
})

test("random cases come from the seed, and some are over their limit", () => {
  const cases = (seed: number) => ((rng) => Array.from({ length: 200 }, () => randomCase(rng)).flat())(new Rng(seed))
  assert.deepEqual(cases(1).map(line), cases(1).map(line))
  assert.ok(cases(1).filter((c) => c.want !== undefined && c.want !== "ok").length > 50)
})

test("a JSON number that breaks off and is over a limit has either code, at its place; any other number has one", () => {
  const c = (text: string): Case => ({ kind: "json-import", limits: { ...DEFAULTS, number: 3 }, bytes: bytes(text) })
  const go = { deepest: 256 }
  const err = (code: string, at: string) => readOutcome(`err $:${at} ${code} why`)
  for (const t of ["[1234.]", "[-]", "[1.51e]", "[1e+]", "[1234.5E-x]"]) assert.ok(breaksOff(c(t), "1:2"), t)
  for (const t of ["[1234]", "[1.5]", "[1e+5]", "[-1]", "[1.5.5]", "[x]", "[-1.5e-7]"]) assert.ok(!breaksOff(c(t), "1:2"), t)
  assert.equal(wrong(go, c("[1234.]"), err("json-syntax", "1:2"), err("number-too-long", "1:2")), undefined)
  assert.match(wrong(go, c("[1234.]"), err("json-syntax", "1:3"), err("number-too-long", "1:2")) ?? "", /Lean/)
  assert.match(wrong(go, c("[1234]"), err("json-syntax", "1:2"), err("number-too-long", "1:2")) ?? "", /Lean/)
})

test("a place in JSON text that differs from Lean's is a difference", () => {
  const c: Case = { kind: "json-import", limits: DEFAULTS, bytes: bytes("[1.]") }
  assert.equal(wrong({ deepest: 256 }, c, readOutcome("err $:1:2 json-syntax x"), readOutcome("err $:1:2 json-syntax y")), undefined)
  assert.match(wrong({ deepest: 256 }, c, readOutcome("err $:1:4 json-syntax x"), readOutcome("err $:1:2 json-syntax y")) ?? "", /1:4.*1:2/)
})
