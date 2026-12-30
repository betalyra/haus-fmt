/**
 * Regression tests for historical peer-parser CVE patterns from OSV:
 * - CVE-2026-33349 (fast-xml-parser): 0 limits must not be treated as falsy/unset
 * - CVE-2026-18401 / 68494 (jackson-core): 1-byte chunked streaming numbers respect limits
 * - CVE-2026-89425 / CVE-2025-49128 (jackson-core): huge invalid tokens stay bounded & redacted in Secret
 */
import { describe, expect, it } from "vitest"
import { compileSchemaFile, errorCode, fromHausJson, importJson, parse, parseAll, StreamReader } from "../src/index.js"
import * as h from "../src/schema.js"

const thrownCode = (f: () => unknown): string | undefined => {
  try {
    f()
    return undefined
  } catch (e) {
    return errorCode(e)
  }
}

describe("OSV peer-parser CVE regression patterns", () => {
  it("CVE-2026-33349: treats 0 limits literally across all four limit fields", () => {
    expect(parse("1", { maxDepth: 0 }).kind).toBe("number")
    expect(thrownCode(() => parse("[]", { maxDepth: 0 }))).toBe("nesting-too-deep")
    expect(thrownCode(() => parse("{}", { maxDepth: 0 }))).toBe("nesting-too-deep")
    expect(thrownCode(() => importJson("[]", { maxDepth: 0 }))).toBe("nesting-too-deep")
    expect(thrownCode(() => fromHausJson('{"_haus":1,"_value":[]}', { maxDepth: 0 }))).toBe("nesting-too-deep")

    expect(parse('"ok"', { maxNumberLength: 0 }).kind).toBe("string")
    expect(thrownCode(() => parse("0", { maxNumberLength: 0 }))).toBe("number-too-long")
    expect(thrownCode(() => importJson("0", { maxNumberLength: 0 }))).toBe("number-too-long")

    expect(parse("1e0", { maxExponent: 0 }).kind).toBe("number")
    expect(thrownCode(() => parse("1e1", { maxExponent: 0 }))).toBe("exponent-too-large")
    expect(thrownCode(() => importJson("1e1", { maxExponent: 0 }))).toBe("exponent-too-large")

    expect(parseAll("", { maxTextLength: 0 })).toEqual([])
    expect(thrownCode(() => parse("1", { maxTextLength: 0 }))).toBe("text-too-long")
    expect(thrownCode(() => importJson("1", { maxTextLength: 0 }))).toBe("text-too-long")
  })

  it("CVE-2026-18401 / 68494: 1-byte chunked streaming numbers respect maxTextLength and maxNumberLength", () => {
    // Unterminated digits fed 1 byte at a time fail immediately at maxTextLength + 1.
    const textLimited = new StreamReader({ limits: { maxTextLength: 32, maxNumberLength: 10 } })
    let fed = 0
    let code: string | undefined
    for (let i = 0; i < 500; i++) {
      fed++
      try {
        textLimited.push("9")
      } catch (e) {
        code = errorCode(e)
        break
      }
    }
    expect(code).toBe("text-too-long")
    expect(fed).toBe(33)

    // Within maxTextLength, 1-byte chunked decimal and hex numbers exceeding maxNumberLength fail with number-too-long.
    for (const input of ["9".repeat(11) + ",", "9".repeat(11), "0x" + "f".repeat(11) + ","]) {
      const r = new StreamReader({ limits: { maxTextLength: 1000, maxNumberLength: 10 } })
      const err = thrownCode(() => {
        for (const ch of input) r.push(ch)
        r.end()
      })
      expect(err, input).toBe("number-too-long")
    }
  })

  it("CVE-2026-89425 / CVE-2025-49128: huge invalid tokens keep error messages bounded and leak nothing inside Secret", () => {
    const huge = "a".repeat(1_000_000)
    const t0 = performance.now()
    let dupMsg = ""
    try {
      parse(`{ ${huge}: 1, ${huge}: 2 }`)
    } catch (e) {
      dupMsg = (e as Error).message
    }
    expect(performance.now() - t0).toBeLessThan(500)
    expect(dupMsg.length).toBeLessThan(512)

    const { schemas } = compileSchemaFile("type R = { s: Secret Int }")
    const secretTag = `SecretToken${"x".repeat(100_000)}`
    let secretMsg = ""
    try {
      h.decode(schemas.R!, parse(`{ s: ${secretTag} }`))
    } catch (e) {
      secretMsg = (e as Error).message
    }
    expect(secretMsg).not.toContain("SecretToken")
    expect(secretMsg.length).toBeLessThan(512)
  })
})
