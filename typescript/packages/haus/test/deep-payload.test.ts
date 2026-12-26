/**
 * Reading, writing and comparing take time linear in the text however deep it is nested (spec §7, §9.8): the same
 * payload takes about as long inside 200 levels as inside one or three. An operation that copies the rest of the value,
 * or of the text, at each level takes many times as long, and only here: a document of ordinary depth hides it, and
 * nesting without a payload has nothing to copy.
 */
import { describe, expect, it } from "vitest"
import {
  canonical, checkText, compare, compileSchemaFile, equals, format, fromHausJson, hash, importJson, parse, parseDocument, parseSchemaFile, parseWithLocations,
  StreamReader, stringify, toHausJson, type FormatStyle,
} from "../src/index.js"
import * as h from "../src/schema.js"
import { cpuSeconds } from "./cpu.js"

/** How many times longer the deep value may take. The levels themselves cost a little; copying the payload in each gives 15 and more. */
const RATIO = 8
/** How many times the two are timed; the best of each counts. */
const TRIES = 8
/** The least time that counts for the shallow value, in seconds: an operation that shares its parts takes a few microseconds. */
const FLOOR = 100e-6

const SCHEMA = `type Nested = < L (Array Nested) | R { a: Nested } | Ones (Array Int) | Lines (Array String) >\ntype Raw = Any\n`

const ones = `[${"1,".repeat(30_000)}1]`
/**
 * Long lines, so that the indentation of 200 levels is little beside them. Copying their text costs more than reading
 * it, as for ones copying the items does.
 */
const lines = `[${`"${"x".repeat(10_000)}",`.repeat(200)}""]`

/** A payload inside levels of records, arrays and variants: `open` is repeated once, or `deep` times. */
interface Nesting {
  readonly open: string
  readonly close: string
  readonly deep: number
  readonly payload: string
  readonly type: "Nested" | "Raw"
}
const nestings: readonly (readonly [string, Nesting])[] = [
  ["ones in arrays", { open: "[", close: "]", deep: 199, payload: ones, type: "Raw" }],
  ["lines in arrays", { open: "[", close: "]", deep: 199, payload: lines, type: "Raw" }],
  ["ones in records", { open: `{"a": `, close: "}", deep: 199, payload: ones, type: "Raw" }],
  ["ones in all kinds", { open: "L([R { a: ", close: " }])", deep: 66, payload: `Ones(${ones})`, type: "Nested" }],
  ["lines in all kinds", { open: "L([R { a: ", close: " }])", deep: 66, payload: `Lines(${lines})`, type: "Nested" }],
]

const textOf = ({ open, close, payload }: Nesting, levels: number) => open.repeat(levels) + payload + close.repeat(levels)
/** The text with a comment at every level and in the payload. */
const commented = ({ open, close, payload }: Nesting, levels: number) =>
  `${open.trimEnd()} // level\n`.repeat(levels) + payload.replace("[", "[ // first\n") + close.repeat(levels)

/** `run` on `make(deep)` takes at most RATIO times what it takes on `make(1)`. */
const expectSameTime = async <T>(deep: number, make: (levels: number) => T, run: (input: T) => unknown) => {
  const [few, many] = [make(1), make(deep)]
  // Neither is timed before its code is compiled.
  await run(few)
  await run(many)
  let [shallow, nested] = [Infinity, Infinity]
  for (let i = 0; i < TRIES; i++) {
    shallow = Math.min(shallow, cpuSeconds(() => void run(few)))
    nested = Math.min(nested, cpuSeconds(() => void run(many)))
    if (i > 0 && nested < RATIO * Math.max(shallow, FLOOR)) break
  }
  expect(nested / Math.max(shallow, FLOOR)).toBeLessThan(RATIO)
}

const file = parseSchemaFile(SCHEMA)
const { schemas } = compileSchemaFile(SCHEMA)

describe.each(nestings)("200 levels around a large payload: %s", (name, n) => {
  const text = (levels: number) => textOf(n, levels)
  const value = (levels: number) => parse(text(levels))
  const type = schemas[n.type]!
  const compiled = h.optimize(compileSchemaFile(SCHEMA).schemas[n.type]!)
  const decoded = (levels: number) => h.parse(type, text(levels))
  const same = <T>(make: (levels: number) => T, run: (input: T) => unknown) => () => expectSameTime(n.deep, make, run)
  // The indentation of 200 levels before each one would be most of the text.
  const styles: readonly FormatStyle[] = name.startsWith("ones") ? ["minimised", "compact"] : ["minimised", "compact", "pretty"]

  it("parse", same(text, (t) => parse(t)))
  it("parse with locations", same(text, (t) => parseWithLocations(t)))
  it("stream", same((levels) => `${text(levels)},`, (t) => {
    const reader = new StreamReader()
    let read = 0
    for (let i = 0; i < t.length; i += 64) for (const _ of reader.push(t.slice(i, i + 64))) read++
    if (read !== 1) throw new Error(`read ${read} values`)
  }))
  for (const style of styles) {
    it(`format, ${style}`, same((levels) => commented(n, levels), (source) => {
      const { values, comments } = parseDocument(source)
      return format(values, { source, comments, style })
    }))
    it(`stringify, ${style}`, same(value, (v) => stringify(v, { style })))
    it(`typed stringify, ${style}`, same(decoded, (x) => h.stringify(type, x, { style })))
    it(`compiled stringify, ${style}`, same(decoded, (x) => h.stringify(compiled, x, { style })))
  }
  it("canonical", same(value, canonical))
  it("hash", same(value, hash))
  // Two values of the same content: one compared with itself may be equal at once.
  it("equals", same((levels) => [value(levels), value(levels)] as const, ([a, b]) => equals(a, b)))
  it("compare", same((levels) => [value(levels), value(levels)] as const, ([a, b]) => compare(a, b)))
  it("self-describing JSON, written", same(value, toHausJson))
  it("self-describing JSON, read", same((levels) => toHausJson(value(levels)), (json) => fromHausJson(json)))
  if (n.type === "Raw") it("JSON import", same(text, (json) => importJson(json)))

  it("typed parse", same(text, (t) => h.parse(type, t)))
  it("compiled parse", same(text, (t) => h.parse(compiled, t)))
  it("decode", same(value, (v) => h.decode(type, v)))
  it("encode", same(decoded, (x) => h.encode(type, x)))
  it("schema-based JSON, written", same(decoded, (x) => h.toJson(type, x)))
  it("schema-based JSON, read", same((levels) => h.toJson(type, decoded(levels)), (json) => h.fromJson(type, json)))
  it("check", same(text, (t) => checkText(file, n.type, t)))
})
