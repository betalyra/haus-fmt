/**
 * Rule-language spike, stages 2–3: spec-spike/time.rules through the
 * prototype, on every case of std-time.test.ts (accept or reject; the
 * messages are the rules file's fixed texts), and the load checks.
 */
import { readFileSync } from "node:fs"
import { describe, expect, it } from "vitest"
import { checkStdTime, type StdTimeType } from "../src/index.js"
import { checkOwn, checkRule, compileRules, type Rules } from "../src/rules-spike/compile.js"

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
/** A type `T` with one string, the clause `where T(s): …`, and its examples. */
const T = (where: string, ok = "", bad = "") =>
  `type T = closed < T String > by "test" where T(s): ${where} ok T(${JSON.stringify(ok)}) bad T(${JSON.stringify(bad)})`

describe("rule spike: load checks", () => {
  it("scope: names are defined before their use, so nothing recurses", () => {
    rejects(`pattern a = b\npattern b = "x"`, "rule-invalid", "pattern b is not defined before its use")
    rejects(`pattern a = "x" a`, "rule-invalid", "pattern a is not defined before its use")
    rejects(`fn f(x) = f(x)`, "rule-invalid", "function f is not defined before its use")
    rejects(`fn f(x) = y`, "rule-invalid", "y is not defined here")
    rejects(T("len(t) > 1"), "rule-invalid", "t is not defined here")
  })
  it("reserved words and unused functions", () => {
    rejects(`pattern tag = "x"`, "schema-syntax", "a word of the rule language can't be a name")
    rejects(`fn f(len) = 1`, "schema-syntax", "a word of the rule language")
    rejects(T("s is {mod: digit}"), "schema-syntax", "a word of the rule language")
    rejects(`pattern digit = "x"`, "rule-invalid", "built in")
    rejects(`fn f(x) = x + 1`, "rule-invalid", "no rule calls the function f")
    rejects(`fn f(x) = x + 1\nfn g(x) = f(x)`, "rule-invalid", "no rule calls the function f, g")
  })
  it("kinds", () => {
    rejects(T("s + 1 > 2"), "rule-invalid", "expected an integer")
    rejects(T("s is {n: digit*3}, n * n > 2"), "rule-invalid", "literal on one side")
    rejects(T("s is {n: digit*3}, n mod 0 == 1"), "rule-invalid", "positive literal")
    rejects(T('s is {n: digit*3}, n == "1"'), "rule-invalid", "can't be compared")
    rejects(`pattern p = "a".."Z"`, "rule-invalid", "not a range of one kind")
    rejects(T("s is {n: alpha in 1..2}"), "rule-invalid", "not an integer capture")
    // Integer captures are never empty: `digit*0..3` is text.
    rejects(T("s is {n: digit*0..3}, n > 1"), "rule-invalid", "can't be compared")
    accepts(T("s is {n: digit*0..3}, len(n) > 1", "12", "1"))
  })
  it("captures: not inside a repetition, not twice, absent ones only through has and ??", () => {
    rejects(`pattern p = ({d: digit} "x")*`, "rule-invalid", "capture d stands inside a repetition")
    rejects(`pattern q = {d: digit} where d > 1\npattern p = q*2`, "rule-invalid", "inside a repetition")
    rejects(`pattern p = {d: digit} {d: digit}`, "rule-invalid", "d is bound twice")
    rejects(T('s is ({d: digit} "x")?, d > 1'), "rule-invalid", "d may be absent")
    rejects(T('s is {a: "x"} | {d: digit}, d > 1'), "rule-invalid", "d may be absent")
    // No narrowing: `has(d)` doesn't make `d` usable in the rest of the condition.
    rejects(T('s is ({d: digit} "x")?, not has(d) or d != 4'), "rule-invalid", "d may be absent")
    const r = accepts(T('s is ({d: digit} "x")?, (d ?? 0) != 3 otherwise "no 3", (d ?? 0) != 4', "", "3x"))
    expect([checkRule(r, "T", ""), checkRule(r, "T", "3x"), checkRule(r, "T", "4x"), checkRule(r, "T", "5x")])
      .toEqual([undefined, '"3x" is not a valid T: no 3', '"4x" is not a valid T: (d ?? 0) != 4 does not hold', undefined])
  })
  it("ambiguity, with a text that has two readings, for every pattern", () => {
    rejects(T("s is {a: digit*} digit*"), "rule-invalid", 'ambiguous: "0"')
    rejects(`pattern p = {a: digit*1..3} digit*0..2`, "rule-invalid", 'ambiguous: "00"')
    rejects(`pattern p = {a: "x"} | "x"`, "rule-invalid", 'ambiguous: "x"')
    rejects(`pattern p = ("a" | "ab") ("c" | "bc")`, "rule-invalid", 'ambiguous: "abc"')
  })
  it("64 bits, by intervals", () => {
    rejects(T("s is {n: digit*18}, n * 10 > 1"), "rule-invalid", "may leave 64 bits")
    accepts(T("s is {n: digit*18}, n * 9 > 1", "000000000000000001", "000000000000000000"))
    const big = accepts(T('s is {n: digit*18}, n * 9 div 9 == n otherwise "no"', "999999999999999999", "x"))
    expect(checkRule(big, "T", "999999999999999999")).toBeUndefined()
  })
  it("named patterns: their conditions travel with them, their captures stay inside", () => {
    const r = accepts(`pattern two = {n: digit*2} where n <= 12 otherwise "at most 12"\n${T('s is two "-" two', "12-01", "12-13")}`)
    expect([checkRule(r, "T", "12-01"), checkRule(r, "T", "12-13")]).toEqual([undefined, '"12-13" is not a valid T: at most 12'])
    rejects(`pattern two = {n: digit*2}\n${T("s is two, n > 1")}`, "rule-invalid", "n is not defined here")
  })
  it("length first: a len condition on a capture spanning the whole text bounds it before matching", () => {
    const r = accepts(`pattern word = {w: alpha*} where len(w) <= 3\n${T("s is word", "abc", "abcd")}`)
    expect(checkRule(r, "T", "abcd")).toContain(": longer than 3 characters")
    expect(checkRule(r, "T", "abc")).toBeUndefined()
  })
  it("limits", () => {
    rejects(`pattern p = digit*256`, "rule-too-large", "count above 255")
    rejects(`pattern p = (digit*255) (digit*255) (digit*255) (digit*255) digit*5`, "rule-too-large", "more than 1024 positions")
    accepts(`pattern p = (digit*255) (digit*255) (digit*255) (digit*255) digit*4`)
    rejects(`pattern p = {c: digit*255 "x"} digit`, "rule-too-large", "with captures or conditions of more than 256 positions")
    accepts(`pattern p = {c: digit*255 "x"}`)
    const caps = (n: number) => Array.from({ length: n }, (_, i) => `{c${i}: "x"}`).join(" ")
    accepts(`pattern p = ${caps(32)}`)
    rejects(`pattern p = ${caps(33)}`, "rule-too-large", "more than 32 captures")
    rejects(`pattern p = ${"(".repeat(130)}"x"${")".repeat(130)}`, "rule-too-large", "nesting")
    const doubling = Array.from({ length: 13 }, (_, i) => `fn f${i + 1}(x) = f${i}(x) + f${i}(x)`).join("\n")
    rejects(`fn f0(x) = x\n${doubling}\n${T("f13(len(s)) > 1")}`, "rule-too-large", "4096 nodes")
    accepts(`fn f0(x) = x\n${doubling.split("\n").slice(0, 9).join("\n")}\n${T("f9(len(s) mod 10) > 1", "a", "")}`)
  })
})

describe("rule spike: numbers, binders, tag patterns, examples", () => {
  it("compared-only numbers: same type or a literal, NaN rejects, -0 equals 0, float literals exact", () => {
    const geo = `type P = closed < P Float64 Float64 > by "t" where P(a, b): a <= b otherwise "a > b" ok P(1, 2) bad P(2, 1)`
    const r = accepts(geo)
    expect(checkOwn(r, "P", { _tag: "P", values: [-0, 0] })).toBeUndefined()
    expect(checkOwn(r, "P", { _tag: "P", values: [NaN, 1] })).toBe("a > b")
    expect(checkOwn(r, "P", { _tag: "P", values: [-Infinity, Infinity] })).toBeUndefined()
    // NaN is rejected even where the condition would hold: not (a > b).
    const neg = accepts(`type P = closed < P Float64 > by "t" where P(a): not (a > 90) ok P(1) bad P(91)`)
    expect(checkOwn(neg, "P", { _tag: "P", values: [NaN] })).toBeDefined()
    rejects(`type P = closed < P Float64 > by "t" where P(a): a <= 9007199254740993 ok P(1) bad P(2)`, "rule-invalid", "not exactly a Float64")
    rejects(`type P = closed < P Float32 Float64 > by "t" where P(a, b): a <= b`, "rule-invalid", "a Float32 compares with a Float64")
    rejects(`type P = closed < P Float64 > by "t" where P(a): a + 1 > 2`, "rule-invalid", "compared only")
    const dec = accepts(`type M = closed < M Decimal > by "t" where M(a): a >= 0 ok M(19.90) bad M(-0.01)`)
    expect(checkOwn(dec, "M", { _tag: "M", values: ["-0"] })).toBeUndefined()
    expect(checkOwn(dec, "M", { _tag: "M", values: ["-1e-6144"] })).toBeDefined()
    const ints = accepts(`type I = closed < I Int8 Int64 > by "t" where I(a, b): a * 2 > 0 or b > 0 ok I(1, 0) bad I(-128, -5)`)
    expect(checkOwn(ints, "I", { _tag: "I", values: [-128, 9223372036854775807n] })).toBeUndefined()
  })
  it("nested binders take apart a closed variant with one case", () => {
    const src = `type L = closed < L Float64 Float64 >
      type B = closed < B L L > by "t" where B(L(s, _), L(n, _)): s <= n ok B(L(0, 9), L(1, 0)) bad B(L(1, 0), L(0, 0))`
    const r = accepts(src)
    expect(checkOwn(r, "B", { _tag: "B", values: [{ _tag: "L", values: [5, 0] }, { _tag: "L", values: [5, 1] }] })).toBeUndefined()
    rejects(`type L = < L Float64 Float64 >\ntype B = closed < B L > by "t" where B(L(s, _)): s <= 1`, "rule-invalid", "takes apart only a closed variant")
    rejects(`type B = closed < B Bool > by "t" where B(x): x == 1`, "rule-invalid", "can only be skipped")
  })
  it("tag patterns accept only tags, and only bare ones", () => {
    const r = accepts(`type C = < > by "t" where tag is upper*3 ok EUR bad Eur`)
    expect([checkOwn(r, "C", "EUR"), checkOwn(r, "C", "EURO"), checkOwn(r, "C", { _tag: "@unknown", tag: "CHF" })])
      .toEqual([undefined, "EURO is not a tag of C", "not a tag of C: a tag without payload"])
    rejects(`type C = < > by "t" where tag is digit*3 ok EUR bad Eur`, "rule-invalid", "accepts texts that aren't tags")
    rejects(`type C = < > by "t" where tag is upper* ok EUR bad Eur`, "rule-invalid", "aren't tags")
  })
  it("examples: required, decoded by the shape, checked at every compile", () => {
    rejects(`type C = < > by "t" where tag is upper*3 ok EUR`, "rule-example", "at least one ok and one bad")
    rejects(`type C = < > by "t" where tag is upper*3 ok EUR bad EURO ok EURO`, "rule-example", "ok EURO is rejected")
    rejects(`type C = < > by "t" where tag is upper*3 ok EUR bad USD`, "rule-example", "bad USD is accepted")
    rejects(`type C = < > by "t" where tag is upper*3 ok EUR bad "EUR"`, "rule-example", "doesn't have the type's shape")
    rejects(`type C = < > where tag is upper*3 ok EUR bad Eur`, "rule-invalid", 'no by "…"')
  })
})
