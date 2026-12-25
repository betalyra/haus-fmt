/**
 * What messages show of their input (spec §9.2: escaped, at most 40
 * characters of a text), of a type and of a path, and which stack overflows
 * are `nesting-too-deep`.
 */
import { describe, expect, it } from "vitest"
import { compileSchemaFile, errorCode, errorJson, HausDecodeError, importJson, inferSchema, num, parse, parseAll, type HausSyntaxError } from "../src/index.js"
import { guardStack, messagePath } from "../src/errors.js"
import * as h from "../src/schema.js"

const thrown = <E extends Error>(f: () => unknown): E => {
  try {
    f()
  } catch (e) {
    return e as E
  }
  throw new Error("expected an error")
}
const LONG = "x".repeat(100)
const HOSTILE = "a\u001b[2J\u202e\u2028\u009b"
const SHOWN = "a\\u{1B}[2J\\u{202E}\\u{2028}\\u{9B}"

describe("texts in messages", () => {
  it("quotes the keys and tags of a schema in what was expected, and in the hint of a wrong payload", () => {
    const Case = h.Record({ [HOSTILE]: h.Int, [LONG]: h.Int, ok: h.Optional(h.Int) })
    const Shape = h.Variant({ Circle: Case, [`T${LONG}`]: h.Unit })
    const e = thrown<HausDecodeError>(() => h.parse(Shape, "Circle(1)"))
    expect(e.hint).toBe(`Circle takes one argument, a record { "${SHOWN}": Int, ${"x".repeat(39)}…: Int, ok?: Int }: write \`Circle { … }\`.`)
    const unknown = thrown<HausDecodeError>(() => h.parse(Shape, "Nope"))
    expect(unknown.reason).toBe(`unknown tag 'Nope', expected one of Circle | T${"x".repeat(38)}…`)
    expect(thrown<HausDecodeError>(() => h.parse(Shape, `T${LONG}(1)`)).hint).not.toContain("x".repeat(40))
  })

  it("shows at most 200 characters of a type, never cutting inside an escape", () => {
    const Wide = h.Record(Object.fromEntries(Array.from({ length: 5000 }, (_, i) => [`field_number_${i}`, h.Int])))
    expect(Wide.expected).toHaveLength(200)
    expect(h.Array(h.Map(h.Maybe(Wide))).expected).toMatch(/^Array Map Maybe \{ field_number_0: Int, .*…$/)
    const e = thrown<HausDecodeError>(() => h.parse(h.Secret(Wide), "1"))
    expect(e.reason.length).toBeLessThan(260)
    for (let n = 0; n < 12; n++) {
      const { expected } = h.Array(h.Record({ [`${"k".repeat(n)}\u202e`.padEnd(39, "\u202e")]: h.Record({ [`😀${"\u202e".repeat(30)}`]: h.Record({ ["\u202e".repeat(9)]: h.Int }) }), b: h.Record({ ["\u202e".repeat(9)]: h.Int }) }))
      expect(expected.replaceAll("\\u{202E}", "")).not.toContain("\\")
    }
    const args = thrown<HausDecodeError>(() => h.parse(h.Variant({ T: h.Tuple(...Array.from({ length: 500 }, () => h.Int)) }), "T(1)"))
    expect(args.hint).toBe(`T takes 500 arguments (${"Int, ".repeat(10)}…): write \`T(${Array(10).fill("…").join(", ")})\`.`)
  })

  it("cuts a long key in the path a message ends with; the error's path has it whole", () => {
    const e = thrown<HausDecodeError>(() => h.parse(h.Map(h.Map(h.Int)), `{ ${LONG}: { "${LONG}": "a" } }`))
    expect(e.message).toBe(`expected Int, found string "a" at $["${"x".repeat(39)}…"]["${"x".repeat(39)}…"]`)
    expect(e.path).toEqual([LONG, LONG])
    expect(errorJson(e)).toMatchObject({ message: `expected Int, found string "a"`, path: `$.${LONG}.${LONG}` })
    expect(messagePath(["items", 2, "pt-BR", 'a"b', HOSTILE])).toBe(`$.items[2]["pt-BR"]["a\\"b"]["${SHOWN}"]`)
  })

  it("quotes the tags of data without a schema, and an escape in JSON", () => {
    const inferred = inferSchema(parseAll(`T${LONG}, T${LONG}(1)`))
    expect(inferred._tag === "Failure" && inferred.failure.problems[0]!.message).not.toContain("x".repeat(40))
    const mixed = inferSchema(parseAll(`1, ${Array.from({ length: 1000 }, (_, i) => `T${i}`).join(", ")}`))
    expect(mixed._tag === "Failure" && mixed.failure.problems[0]!.message.length).toBeLessThan(300)
    expect(thrown<HausSyntaxError>(() => importJson('"\\\u202e"')).reason).toBe("JSON: invalid escape \\\\u{202E}")
    expect(thrown<HausSyntaxError>(() => importJson('"\\😀"')).reason).toBe("JSON: invalid escape \\😀")
    const payload = thrown<HausSyntaxError>(() => parse(`[T${LONG}\n(1)]`))
    expect([payload.code, payload.hint.includes("x".repeat(40))]).toEqual(["payload-newline", false])
  })

  it("quotes a tag in the errors of schema-based JSON", () => {
    const { schemas } = compileSchemaFile(`type Root = closed < T${LONG} Int Int | E | B { a: Int } >`)
    for (const json of [`{"_tag":"T${LONG}"}`, `{"_tag":"T${LONG}","values":[1]}`, `{"_tag":"U${LONG}"}`]) {
      expect(thrown<HausDecodeError>(() => h.fromJson(schemas.Root!, json)).reason, json).not.toContain("x".repeat(40))
    }
  })
})

describe("stack overflows", () => {
  const overflow = (): never => {
    const deeper = (): number => deeper() + 1
    throw new Error(String(deeper()))
  }
  const tooDeep = (reason: string) => new HausDecodeError(reason, [], "nesting-too-deep")

  it("are nesting-too-deep only where something is nested", () => {
    expect(errorCode(thrown(() => guardStack(overflow, tooDeep, () => true)))).toBe("nesting-too-deep")
    expect(thrown(() => guardStack(overflow, tooDeep, () => false))).toBeInstanceOf(RangeError)
    // A codec that calls itself without end, on a value that holds none.
    const broken = h.transform(h.Int, overflow, (n: bigint) => n)
    expect(thrown(() => h.parse(broken, "1"))).toBeInstanceOf(RangeError)
  })

  it("don't come from a number's length, also one built in code", () => {
    expect(errorCode(thrown(() => num("1" + "_1".repeat(8 * 1024 * 1024))))).toBe("number-too-long")
  })
})
