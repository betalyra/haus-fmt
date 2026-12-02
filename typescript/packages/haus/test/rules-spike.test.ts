/**
 * Rule-language spike, stages 2–3: spec-spike/time.rules through the
 * prototype, on every case of std-time.test.ts (accept or reject; the
 * messages are the rules file's fixed texts), and the load checks.
 */
import { readFileSync } from "node:fs"
import { describe, expect, it } from "vitest"
import { checkStdTime, type StdTimeType } from "../src/index.js"
import { checkRule, compileRules, type Rules } from "../src/rules-spike/compile.js"

const source = readFileSync(new URL("../../../../spec-spike/time.rules", import.meta.url), "utf8")
const compiled = compileRules(source)
if (!compiled.ok) throw compiled.error
const rules: Rules = compiled.rules
const check = (type: StdTimeType, text: string) => checkRule(rules, type, text)

// The cases of std-time.test.ts, copied.
const valid: ReadonlyArray<readonly [StdTimeType, string]> = [
  ["Date", "2026-11-09"], ["Date", "2024-02-29"], ["Date", "2000-02-29"], ["Date", "0000-01-01"], ["Date", "9999-12-31"],
  ["Time", "00:00:00"], ["Time", "23:59:59.999999999"],
  ["DateTime", "2026-11-09T14:30:00"], ["DateTime", "2026-11-09T14:30:00.25"],
  ["Instant", "2026-11-09T14:30:00Z"], ["Instant", "2026-11-09T14:30:00+01:00"], ["Instant", "2026-11-09T14:30:00.5-23:59"],
  ["ZonedDateTime", "2027-03-29T10:00:00+01:00[Europe/Lisbon]"], ["ZonedDateTime", "2027-03-29T10:00:00+01:00[Europe/Atlantis]"],
  ["ZonedDateTime", "2027-03-29T10:00:00+05:00[Europe/Lisbon]"], ["ZonedDateTime", "2026-11-09T14:30:00Z[+01:00]"],
  ["ZonedDateTime", "2026-11-09T14:30:00-05:00[America/Port-au-Prince]"],
  ["Duration", "PT30S"], ["Duration", "P1Y2M3W4DT5H6M7.5S"], ["Duration", "-PT1H"], ["Duration", "PT0S"], ["Duration", "PT0.000S"],
  ["Duration", "P1DT0.5S"], ["Duration", "PT0.5S"], ["Duration", "PT0.05S"], ["Duration", "-PT0.001S"], ["Duration", "-P10D"],
  ["YearMonth", "2026-11"],
  ["TimeZone", "Europe/Lisbon"], ["TimeZone", "UTC"], ["TimeZone", "Etc/GMT+1"], ["TimeZone", "-03:30"], ["TimeZone", "Europe/Z"],
  // From the bounds test.
  ["Duration", "P4294967295Y"], ["Duration", "PT9007199254740991S"], ["Duration", "P104249991374D"],
]
const nines = "9".repeat(400)
const invalid: ReadonlyArray<readonly [StdTimeType, string]> = [
  ["Date", "2026-02-30"], ["Date", "2026-02-29"], ["Date", "1900-02-29"], ["Date", "2026-13-01"], ["Date", "2026-00-10"],
  ["Date", "20261109"], ["Date", "+12026-11-09"], ["Date", "2026-W45-1"], ["Date", "2026-313"],
  ["Time", "14:30"], ["Time", "24:00:00"], ["Time", "23:59:60"], ["Time", "12:60:00"], ["Time", "12:00:00.1234567890"],
  ["DateTime", "2026-11-09t14:30:00"], ["DateTime", "2026-11-09 14:30:00"], ["DateTime", "2026-11-09T14:30:00Z"],
  ["Instant", "2026-11-09T14:30:00"], ["Instant", "2026-11-09T14:30:00z"], ["Instant", "2026-11-09T14:30:00-00:00"],
  ["Instant", "2026-11-09T14:30:00+24:00"], ["Instant", "2016-12-31T23:59:60Z"],
  ["ZonedDateTime", "2027-03-29T10:00:00[Europe/Lisbon]"], ["ZonedDateTime", "2027-03-29T10:00:00+01:00"],
  ["ZonedDateTime", "2027-03-29T10:00:00+01:00[!Europe/Lisbon]"], ["ZonedDateTime", "2027-03-29T10:00:00+01:00[Europe/Lisbon][u-ca=iso8601]"],
  ["ZonedDateTime", "2027-03-29T10:00:00+01:00[Europe/../etc]"],
  ["Duration", "P"], ["Duration", "PT"], ["Duration", "P1DT"], ["Duration", "+PT1H"], ["Duration", "PT1.5H"], ["Duration", "p1d"],
  ["Duration", "P4294967296Y"], ["Duration", "P104249991375D"], ["Duration", "P01D"], ["Duration", "PT00S"], ["Duration", "PT01.5S"],
  ["Duration", "-P0D"], ["Duration", "-PT0S"], ["Duration", "-PT0.000S"], ["Duration", "-P0Y0M"], ["Duration", "P0D"],
  ["Duration", "P1DT0S"], ["Duration", "P0Y1D"], ["Duration", "PT1H0M"], ["Duration", "PT1M0.0S"], ["Duration", "P1DT0.00S"],
  ["Duration", "P1Y0W"], ["Duration", "PT0H1S"], ["Duration", "PT0M0S"],
  ["YearMonth", "2026-13"], ["YearMonth", "2026-1"],
  ["TimeZone", "europe lisbon"], ["TimeZone", "/Lisbon"], ["TimeZone", "Z"],
  ["ZonedDateTime", "2024-01-01T00:00:00Z[Z]"], ["ZonedDateTime", "2024-01-01T00:00:00+00:00[Z]"],
  // From the bounds test.
  ["Duration", "PT9007199254740992S"], ["Duration", `P${nines}Y`], ["Duration", `PT${nines}S`],
  ["TimeZone", "a".repeat(256)], ["TimeZone", "Europe//Lisbon"],
]

describe("rule spike: std/time from spec-spike/time.rules", () => {
  it.each(valid)("accepts %s %s", (type, text) => {
    expect(check(type, text)).toBeUndefined()
    expect(checkStdTime(type, text)).toBeUndefined()
  })
  it.each(invalid)("rejects %s %s", (type, text) => {
    expect(check(type, text)).toBeDefined()
    expect(checkStdTime(type, text)).toBeDefined()
  })
  it("gives the rules file's messages", () => {
    expect(check("Date", "2026-02-30")).toContain("the month has no such day")
    expect(check("Date", "2026-13-01")).toContain("month is not in 1..12")
    expect(check("Instant", "2026-11-09T14:30:00-00:00")).toContain("write Z, not -00:00")
    expect(check("Duration", "P1DT")).toContain("T is followed by a time part")
    expect(check("Duration", "P")).toContain("a duration has at least one part")
    expect(check("Duration", "P104249991375D")).toContain("days is not in 1..104249991374")
    expect(check("TimeZone", "Z")).toContain('name != "Z" does not hold')
  })
})

const rejects = (src: string, code: string, text: string | RegExp) => {
  const r = compileRules(src)
  expect(r.ok).toBe(false)
  if (!r.ok) {
    expect(r.error.code).toBe(code)
    expect(r.error.message).toMatch(text)
  }
}
const accepts = (src: string) => {
  const r = compileRules(src)
  if (!r.ok) throw r.error
  return r.rules
}

describe("rule spike: load checks", () => {
  it("scope: names are defined before their use, so nothing recurses", () => {
    rejects(`pattern a = b\npattern b = "x"`, "rule-invalid", "pattern b is not defined before its use")
    rejects(`pattern a = "x" a`, "rule-invalid", "pattern a is not defined before its use")
    rejects(`fn f(x) = f(x)`, "rule-invalid", "function f is not defined before its use")
    rejects(`fn f(x) = y`, "rule-invalid", "y is not defined here")
    rejects(`type T = closed < T String > where T(s): len(t) > 1`, "rule-invalid", "t is not defined here")
  })
  it("kinds", () => {
    rejects(`type T = closed < T String > where T(s): s + 1 > 2`, "rule-invalid", "expected an integer")
    rejects(`type T = closed < T String > where T(s): s is {n: digit*3}, n * n > 2`, "rule-invalid", "literal on one side")
    rejects(`type T = closed < T String > where T(s): s is {n: digit*3}, n mod 0 == 1`, "rule-invalid", "positive literal")
    rejects(`type T = closed < T String > where T(s): s is {n: digit*3}, n == "1"`, "rule-invalid", "compares two integers or two texts")
    rejects(`pattern p = "a".."Z"`, "rule-invalid", "not a range of one kind")
    rejects(`type T = closed < T String > where T(s): s is {n: alpha in 1..2}`, "rule-invalid", "not an integer capture")
  })
  it("captures: not inside a repetition, not twice, absent ones only through has and ??", () => {
    rejects(`pattern p = ({d: digit} "x")*`, "rule-invalid", "capture d stands inside a repetition")
    rejects(`pattern q = {d: digit} where d > 1\npattern p = q*2`, "rule-invalid", "inside a repetition")
    rejects(`pattern p = {d: digit} {d: digit}`, "rule-invalid", "d is bound twice")
    rejects(`type T = closed < T String > where T(s): s is ({d: digit} "x")?, d > 1`, "rule-invalid", "d may be absent")
    rejects(`type T = closed < T String > where T(s): s is {a: "x"} | {d: digit}, d > 1`, "rule-invalid", "d may be absent")
    // No narrowing: `has(d)` doesn't make `d` usable in the rest of the condition.
    rejects(`type T = closed < T String > where T(s): s is ({d: digit} "x")?, not has(d) or d != 4`, "rule-invalid", "d may be absent")
    const r = accepts(`type T = closed < T String > where T(s): s is ({d: digit} "x")?, (d ?? 0) != 3 otherwise "no 3", (d ?? 0) != 4`)
    expect([checkRule(r, "T", ""), checkRule(r, "T", "3x"), checkRule(r, "T", "4x"), checkRule(r, "T", "5x")])
      .toEqual([undefined, '"3x" is not a valid T: no 3', '"4x" is not a valid T: (d ?? 0) != 4 does not hold', undefined])
  })
  it("ambiguity, with a text that has two readings", () => {
    rejects(`type T = closed < T String > where T(s): s is {a: digit*} digit*`, "rule-invalid", 'ambiguous: "0"')
    rejects(`pattern p = {a: digit*1..3} digit*0..2`, "rule-invalid", 'ambiguous: "00"')
    rejects(`pattern p = {a: "x"} | "x"`, "rule-invalid", 'ambiguous: "x"')
  })
  it("64 bits, by intervals", () => {
    rejects(`type T = closed < T String > where T(s): s is {n: digit*18}, n * 10 > 1`, "rule-invalid", "may leave 64 bits")
    accepts(`type T = closed < T String > where T(s): s is {n: digit*18}, n * 9 > 1`)
    const big = accepts(`type T = closed < T String > where T(s): s is {n: digit*18}, n * 9 div 9 == n otherwise "no"`)
    expect(checkRule(big, "T", "999999999999999999")).toBeUndefined()
  })
  it("named patterns: their conditions travel with them, their captures stay inside", () => {
    const r = accepts(`
      pattern two = {n: digit*2} where n <= 12 otherwise "at most 12"
      type T = closed < T String > where T(s): s is two "-" two`)
    expect([checkRule(r, "T", "12-01"), checkRule(r, "T", "12-13")]).toEqual([undefined, '"12-13" is not a valid T: at most 12'])
    rejects(`pattern two = {n: digit*2}\ntype T = closed < T String > where T(s): s is two, n > 1`, "rule-invalid", "n is not defined here")
  })
  it("limits", () => {
    rejects(`pattern p = digit*256`, "rule-too-large", "count above 255")
    rejects(`pattern p = (digit*255) (digit*255) (digit*255) (digit*255) digit*5`, "rule-too-large", "more than 1024 positions")
    accepts(`pattern p = (digit*255) (digit*255) (digit*255) (digit*255) digit*4`)
    const caps = (n: number) => Array.from({ length: n }, (_, i) => `{c${i}: "x"}`).join(" ")
    accepts(`pattern p = ${caps(32)}`)
    rejects(`pattern p = ${caps(33)}`, "rule-too-large", "more than 32 captures")
    rejects(`pattern p = ${"(".repeat(130)}"x"${")".repeat(130)}`, "rule-too-large", "nesting")
    const doubling = Array.from({ length: 13 }, (_, i) => `fn f${i + 1}(x) = f${i}(x) + f${i}(x)`).join("\n")
    rejects(`fn f0(x) = x\n${doubling}\ntype T = closed < T String > where T(s): f13(len(s)) > 1`, "rule-too-large", "4096 nodes")
    accepts(`fn f0(x) = x\n${doubling.split("\n").slice(0, 9).join("\n")}\ntype T = closed < T String > where T(s): f9(len(s) mod 10) > 1`)
  })
})
