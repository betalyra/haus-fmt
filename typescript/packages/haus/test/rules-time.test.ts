/**
 * The rule language on one schema file (the batch format's load, rules.md
 * Appendix A): std/time's rules (test-suite/rules/schemas/std-time.schema.haus)
 * on every case of std-time.test.ts, loaded by the batch format's loader,
 * accepting and rejecting as the built-in std/time does (from the live
 * schema), and the load checks of rules.md §8.
 */
import { readFileSync } from "node:fs"
import { describe, expect, it } from "vitest"
import { checkStdTime, parseAll, type StdTimeType } from "../src/index.js"
import { checkOwn, checkRule, checkTag, loadRules, type Rules } from "../src/rules/batch.js"
import * as h from "../src/schema.js"

const source = readFileSync(new URL("../../../../test-suite/rules/schemas/std-time.schema.haus", import.meta.url), "utf8")
const compiled = loadRules(source)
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

describe("rules: std/time from test-suite/rules/schemas/std-time.schema.haus", () => {
  it.each(valid)("accepts %s %s", (type, text) => {
    expect(check(type, text)).toBeUndefined()
    expect(checkStdTime(type, text)).toBeUndefined()
  })
  it.each(invalid)("rejects %s %s", (type, text) => {
    expect(check(type, text)).toBeDefined()
    expect(checkStdTime(type, text)).toBeDefined()
  })
  it("gives the schema's messages", () => {
    expect(check("Date", "2026-02-30")).toContain("the month has no such day")
    expect(check("Date", "2026-13-01")).toContain("not a date YYYY-MM-DD")
    expect(check("Instant", "2026-11-09T14:30:00-00:00")).toContain("the offset zero is Z or +00:00, not -00:00")
    expect(check("Duration", "P1DT")).toContain("T is followed by hours, minutes or seconds")
    expect(check("Duration", "P")).toContain("a duration has at least one component")
    expect(check("Duration", "P104249991375D")).toContain("not a duration in its one spelling")
    expect(check("TimeZone", "Z")).toContain("Z is the offset letter, not a zone name")
  })
})

const rejects = (src: string, code: string, text: string | RegExp, options = {}) => {
  const r = loadRules(src, options)
  expect(r.ok).toBe(false)
  if (!r.ok) {
    expect(r.error.code).toBe(code)
    expect(r.error.message).toMatch(text)
  }
}
const accepts = (src: string) => {
  const r = loadRules(src, { runExamples: true })
  if (!r.ok) throw r.error
  return r.rules
}
/** A type `T` with one string, the clause `where T(s): …`, and its examples. */
const T = (where: string, ok = "", bad = "") =>
  `type T = closed < T String > by "test" where T(s): ${where} ok T(${JSON.stringify(ok)}) bad T(${JSON.stringify(bad)})`
const N18 = "in 0..999999999999999999"

describe("rules: load checks", () => {
  it("scope: names are defined before their use, so nothing recurses", () => {
    rejects(`pattern a = b\npattern b = "x"`, "rule-invalid", "pattern b is not defined before its use")
    rejects(`pattern a = "x" a`, "rule-invalid", "pattern a is not defined before its use")
    rejects(`fn f(x) = f(x)`, "rule-invalid", "function f is not defined before its use")
    rejects(`fn f(x) = y`, "rule-invalid", "y is not defined here")
    rejects(T("len(t) > 1"), "rule-invalid", "t is not defined here")
    rejects(`chars c = h\nchars h = "x"`, "rule-invalid", "no character set h defined before its use")
  })
  it("reserved words, _, one namespace, unused functions", () => {
    rejects(`pattern tag = "x"`, "schema-syntax", "a word of the rule language")
    rejects(`fn f(len) = 1`, "schema-syntax", "a word of the rule language")
    rejects(`chars chars = "x"`, "schema-syntax", "a word of the rule language")
    rejects(`pattern _ = "x"`, "schema-syntax", "or _ can't be a name")
    rejects(T("s is {mod: digit}"), "schema-syntax", "a word of the rule language")
    rejects(`pattern digit = "x"`, "schema-syntax", "a built-in character set")
    rejects(`pattern q = {alnum: "a"}`, "schema-syntax", "a built-in character set")
    rejects(`fn tag() = 1`, "schema-syntax", "a word of the rule language")
    // `chars` is a word, `class` an ordinary name.
    rejects(`pattern q = {chars: "a"}`, "schema-syntax", "a word of the rule language")
    accepts(T('s is {class: digit}, len(class) == 1', "1", "a"))
    rejects(`chars p = "x"\npattern p = "y"`, "rule-invalid", "defined twice")
    rejects(`fn f(x) = x + 1`, "rule-invalid", "no definition calls the function f")
    rejects(`fn f(x) = x + 1\nfn g(x) = f(x)`, "rule-invalid", "no definition calls the function f")
  })
  it("syntax: no blanks inside *n..m and \"a\"..\"f\", examples last, by before clauses", () => {
    rejects(`pattern p = digit *3`, "schema-syntax", "no blank before")
    rejects(`pattern p = "a" .. "f"`, "schema-syntax", "")
    rejects(`pattern p = "a".. "f"`, "schema-syntax", "without blanks")
    rejects(`type T = closed < T String > where T(s): s is "x" ok T("x") bad T("y")`, "schema-syntax", "")
    rejects(`type T = closed < T String > by "t" where T(s): s is "x"`, "schema-syntax", "examples")
    rejects(`type T = closed < T String > by "t" ok T("x") bad T("y")`, "rule-invalid", "no clause")
    // An example that isn't one haus value is a syntax error, before any other check of the file.
    rejects(`${T("s is digit*")}\npattern p = {a: "x"} | "x"`.replace('bad T("")', 'bad }T("x")'), "schema-syntax", "an example must be one haus value")
    rejects(T("s is digit*").replace('ok T("")', 'ok T(""'), "schema-syntax", "")
    rejects(T("s is digit*").replace('bad T("")', 'bad T("a") T("b")'), "schema-syntax", "")
    // Examples follow `( ws example )+`: no comma between them.
    rejects(T("s is digit*").replace(' bad T("")', ' ,bad T("")'), "schema-syntax", "no comma after an example's last value")
    // The shape by the core grammar: a leading bar is fine; after a bar comes a new case, a tag.
    accepts('type T = closed <| T String > by "t" where T(s): s is "x" ok T("x") bad T("y")')
    accepts("type E = closed <| >\ntype F = < >")
    for (const shape of ["< T St|ring >", "< T Str|ing >", "< t String >", "< T String | >", "< T closed >", "< T (String >"]) {
      rejects(`type T = closed ${shape}`, "schema-syntax", "")
    }
    accepts("type A = closed < A (Maybe String) closed { a: Int32 } (Array (Maybe String)) < X | Y > a >")
    // Examples are checked against the shape also when another case has an applied argument type.
    const other = (bad: string) => `type T3 = closed < T3 String | Other (Maybe String) (Array Int32) >\n  by "g"\n  where T3(s): s is "ab" | "b"\n  ok T3("ab")\n  bad ${bad}`
    for (const bad of ['T3("bad")', 'Other(Some("x"), [1, 2])', "Other(None, [])"]) expect(loadRules(other(bad)).ok).toBe(true)
    rejects(other("Other(Some(1), [])"), "rule-invalid", "doesn't have the type's shape")
    rejects(other('Other(None, ["x"])'), "rule-invalid", "doesn't have the type's shape")
    // Words of the language stand only as themselves: `len` and `has` only as calls, built-in character sets never in expressions.
    rejects(T('4 div 5 != len,(s) mod 5 otherwise "m2"'), "schema-syntax", "a word of the rule language")
    rejects(T("len > 1"), "schema-syntax", "a word of the rule language")
    rejects(T("s is {x: digit}?, has"), "schema-syntax", "a word of the rule language")
    rejects(T("digit == 3"), "schema-syntax", "a built-in character set")
    rejects(T("len() > 1"), "rule-invalid", "len takes 1 arguments")
    // A set has at least one literal; an example's payload may end in a comma.
    rejects(T('s is {x: "a"}, x in {}'), "schema-syntax", "")
    expect(loadRules(T('s is "a"', "a", "b").replace('ok T("a")', 'ok T("a",)')).ok).toBe(true)
    // Numbers of the rule language have no leading zero.
    rejects(`pattern p = "a"*01`, "schema-syntax", "leading zero")
    rejects(T("s is {n: digit in 01..5}"), "schema-syntax", "leading zero")
    accepts(T("s is {n: digit*1..2 in 0..1_0}, n > 0", "10", "0"))
    // Character set references are not a nesting level.
    accepts(`chars c0 = "x"\n${Array.from({ length: 140 }, (_, i) => `chars c${i + 1} = c${i}`).join("\n")}\npattern p = ${"(".repeat(127)}c140${")".repeat(127)}`)
    // Example values follow the haus grammar strictly.
    for (const bad of ["007", "1_"]) rejects(`type B = closed < B Int32 > by "t" where B(x): x > 1 ok B(2) bad B(${bad})`, "schema-syntax", "an example must be one haus value")
    // A rule stands only on a variant written directly as the type.
    rejects(`type T = (closed < T String >) by "t" where T(s): s is "x" ok T("x") bad T("y")`, "rule-invalid", "is not a variant written directly")
    accepts('type T = (closed < T String >)\ntype U = closed < U String > by "t" where U(s): s is "x" ok U("x") bad U("y")')
  })
  it("kinds: integer captures are written with their range", () => {
    rejects(T("s + 1 > 2"), "rule-invalid", "expected an integer")
    rejects(T(`s is {n: digit*3 ${N18}}, n * n > 2`), "rule-invalid", "literal on one side")
    rejects(T(`s is {n: digit*3 ${N18}}, n mod 0 == 1`), "rule-invalid", "positive literal")
    rejects(T(`s is {n: digit*3 ${N18}}, n == "1"`), "rule-invalid", "can't be compared")
    rejects(`pattern p = "a".."Z"`, "rule-invalid", "not a range of one kind")
    rejects(T("s is {n: alpha in 1..2}"), "rule-invalid", "accepts more than digits")
    rejects(T("s is {n: digit*0..3 in 0..9}"), "rule-invalid", "can be empty")
    rejects(T("s is {n: digit*19 in 0..9}"), "rule-too-large", "more than 18 digits")
    rejects(T("s is {n: digit in 5..4}"), "rule-invalid", "empty")
    // Without a range a capture is text, digits or not.
    rejects(T("s is {n: digit*3}, n > 1"), "rule-invalid", "can't be compared")
    accepts(T("s is {n: digit*0..3}, len(n) > 1", "12", "1"))
  })
  it("functions: literals of *, div, mod in the body; has and ?? on captures only; no absent capture as an argument", () => {
    rejects(`fn f(x, k) = x * k\n${T(`s is {n: digit ${N18}}, f(n, 3) > 1`)}`, "rule-invalid", "literal on one side")
    rejects(`fn f(x) = has(x)\n${T("s is {n: digit}?, f(n)")}`, "rule-invalid", "has takes a capture")
    rejects(`fn f(x) = (x ?? 0) > 1\n${T("s is {n: digit in 0..9}?, f(n)")}`, "rule-invalid", "?? takes a capture")
    rejects(`fn f(x) = len(x) > 1\n${T("s is {n: digit}?, f(n)")}`, "rule-invalid", "may be absent and is passed to f")
    accepts(`fn f() = 3\nfn g(x) = x > f()\n${T("s is {n: digit in 0..9}?, g(n ?? -1)", "5", "1")}`)
  })
  it("captures: not inside a repetition (*1 included), not twice, absent ones only through has and ??", () => {
    rejects(`pattern p = ({d: digit} "x")*`, "rule-invalid", "capture d stands inside a repetition")
    rejects(`pattern p = {d: digit}*1`, "rule-invalid", "capture d stands inside a repetition")
    rejects(`pattern q = {d: digit in 0..9} where d > 1\npattern p = q*2`, "rule-invalid", "inside a repetition")
    rejects(`pattern p = {d: digit} {d: digit}`, "rule-invalid", "d is bound twice")
    rejects(`pattern p = {x: "a"} | {x: "b"}`, "rule-invalid", "x is bound twice")
    rejects(T('s is ({d: digit in 0..9} "x")?, d > 1'), "rule-invalid", "d may be absent")
    // No narrowing: `has(d)` doesn't make `d` usable in the rest of the condition.
    rejects(T('s is ({d: digit in 0..9} "x")?, not has(d) or d != 4'), "rule-invalid", "d may be absent")
    rejects(T('s is {c: "x"}, c is "x"'), "rule-invalid", "is stands only on a bound String argument")
    rejects(`pattern p = {c: "x"} where c is "x"`, "rule-invalid", "is` stands only in a type's clause")
  })
  it("ambiguity, exactly as v3 defines it, for every pattern", () => {
    rejects(T("s is {a: digit*} digit*"), "rule-invalid", 'ambiguous: "0"')
    rejects(`pattern p = {a: "x"} | "x"`, "rule-invalid", 'ambiguous: "x"')
    rejects(`pattern p = ("a" | "ab") ("c" | "bc")`, "rule-invalid", 'ambiguous: "abc"')
    rejects(`chars hex = digit | "a".."f"\npattern p = hex | digit`, "rule-invalid", 'ambiguous: "0"')
    for (const p of ['({x: ""} | "")', '({a: ""} | {b: ""}) "x"', '"x" ({a: ""} | {b: ""})', "{c: alpha*}?"]) rejects(`pattern p = ${p}`, "rule-invalid", "ambiguous")
    for (const p of ['("" | "")', '"a" ("" | "")', '("a"*)*']) accepts(`pattern p = ${p}`)
  })
  it("64 bits, by intervals, after kinds", () => {
    rejects(T(`s is {n: digit*18 ${N18}}, n * 10 > 1`), "rule-invalid", "may leave 64 bits")
    accepts(T(`s is {n: digit*18 ${N18}}, n * 9 > 1`, "000000000000000001", "000000000000000000"))
    const big = accepts(T(`s is {n: digit*18 ${N18}}, n * 9 div 9 == n otherwise "no"`, "999999999999999999", "x"))
    expect(checkRule(big, "T", "999999999999999999")).toBeUndefined()
    // A kind error comes before an interval error, whatever the order in the clause.
    rejects(T(`s is {n: digit*18 ${N18}}, n * 10 > 1, s > 1`), "rule-invalid", "can't be compared")
  })
  it("named patterns: their conditions travel with them; messages fall back to the is condition's", () => {
    const r = accepts(`pattern two = {n: digit*2 in 0..99} where n <= 12\n${T('s is two "-" two otherwise "not two numbers"', "12-01", "12-13")}`)
    expect([checkRule(r, "T", "12-01"), checkRule(r, "T", "12-13"), checkRule(r, "T", "x")])
      .toEqual([undefined, '"12-13" is not a valid T: not two numbers', '"x" is not a valid T: not two numbers'])
    rejects(`pattern two = {n: digit*2}\n${T("s is two, n > 1")}`, "rule-invalid", "n is not defined here")
  })
  it("length first: len(c) <= n on a capture spanning the whole text, carried through sequence and alternation", () => {
    const r = accepts(`pattern word = {w: alpha*} where len(w) <= 3\n${T('s is word ("-" | "+") word', "abc-d", "abcd")}`)
    expect(checkRule(r, "T", "abcd-abcd")).toContain(": longer than 7 characters")
    const c = accepts(T("s is {c: alpha*}, len(c) <= 2", "ab", "abc"))
    expect(checkRule(c, "T", "abc")).toContain(": longer than 2 characters")
    // p*0 reads only the empty text, whatever p reads: the smallest bound is 0.
    const zero = accepts(T('s is {x: ("a".."c"* | "ab"?)*0} otherwise "m0", len(x) <= 3 otherwise "m1"', "", "a"))
    expect(checkRule(zero, "T", "abcd")).toContain(": longer than 0 characters")
    // A bounded capture or named pattern can't stand in a repetition, so a bound never meets a star around it.
    rejects(`pattern w = {v: alpha*} where len(v) <= 2\npattern p = ("-" w)*`, "rule-invalid", "inside a repetition")
  })
  it("binders: a name binds a String, Bytes or a prelude number; arrays, records, Maybe only _ or a binder", () => {
    for (const t of ["(Array String)", "(Maybe String)", "{ a: Int32 }", "Bool"]) {
      rejects(`type B = closed < B ${t} > by "t" where B(x): len(x) > 1 ok B(1) bad B(2)`, "rule-invalid", "can only be skipped")
    }
  })
  it("limits, and their order: size before intervals before patterns", () => {
    rejects(`pattern p = digit*256`, "rule-too-large", "count above 255")
    rejects(`pattern p = (digit*255) (digit*255) (digit*255) (digit*255) digit*5`, "rule-too-large", "more than 1024 positions")
    accepts(`pattern p = (digit*255) (digit*255) (digit*255) (digit*255) digit*4`)
    rejects(`pattern p = {c: digit*255 "x"} digit`, "rule-too-large", "with captures or conditions of more than 256 positions")
    accepts(`pattern p = {c: digit*255 "x"}`)
    rejects(`pattern p = ((("" "")*255)*255)*255`, "rule-too-large", "65536 nodes")
    const caps = (n: number) => Array.from({ length: n }, (_, i) => `{c${i}: "x"}`).join(" ")
    accepts(`pattern p = ${caps(32)}`)
    rejects(`pattern p = ${caps(33)}`, "rule-too-large", "more than 32 captures")
    rejects(`pattern q = {a: "x"} where len(a) == 1\npattern p = ${caps(31)} q`, "rule-too-large", "more than 32 captures")
    rejects(`pattern p = ${"(".repeat(129)}"x"${")".repeat(129)}`, "rule-too-large", "nesting")
    accepts(`pattern p = ${"(".repeat(128)}"x"${")".repeat(128)}`)
    // Each reference to a named pattern and each call of a function is a level too.
    const chain = (n: number) => ['pattern p0 = "x"', ...Array.from({ length: n }, (_, i) => `pattern p${i + 1} = p${i}`)].join("\n")
    accepts(chain(128))
    rejects(chain(129), "rule-too-large", "nesting")
    // A call is one level with its arguments; an argument stands at its parameter's place: f_n(a) is n levels plus a's.
    const calls = (n: number) => ["fn f1(x) = x", ...Array.from({ length: n - 1 }, (_, i) => `fn f${i + 2}(x) = f${i + 1}(x)`)].join("\n")
    const chained = (n: number, arg: string) => `${calls(n)}\n${T(`s is "a", f${n}(${arg}) > 0`, "a", "b")}`
    accepts(chained(64, "len(s)"))
    accepts(chained(127, "len(s)"))
    accepts(chained(128, "1"))
    rejects(chained(128, "len(s)"), "rule-too-large", "nesting")
    rejects(chained(127, "(len(s))"), "rule-too-large", "nesting")
    rejects(chained(129, "1"), "rule-too-large", "nesting")
    const parens = (n: number) => `${"(".repeat(n)}len(s)${")".repeat(n)}`
    accepts(chained(1, parens(126)))
    rejects(chained(1, parens(127)), "rule-too-large", "nesting")
    // A named pattern's limits are counted as if it were used alone: its marker counts, used or not.
    rejects(`pattern q = ${caps(32)} where len(c0) == 1`, "rule-too-large", "more than 32 captures")
    const doubling = Array.from({ length: 13 }, (_, i) => `fn f${i + 1}(x) = f${i}(x) + f${i}(x)`).join("\n")
    rejects(`fn f0(x) = x\n${doubling}\n${T("f13(len(s)) > 1")}`, "rule-too-large", "4096 nodes")
    accepts(`fn f0(x) = x\n${doubling.split("\n").slice(0, 9).join("\n")}\n${T("f9(len(s) mod 10) > 1", "a", "")}`)
    // A size error comes before an ambiguity in the same definition.
    rejects(`pattern p = {a: digit*} digit* digit*256`, "rule-too-large", "count above 255")
  })
})

describe("rules: the Lean clean room's decisions (phase 1)", () => {
  it("fixed texts without otherwise; a named pattern's condition falls back to the is message, then the fixed text", () => {
    const r = accepts(`pattern two = {n: digit*2 in 0..99} where n <= 12\n${T('s is two "-" {m: digit in 0..5}, len(s) == 4', "12-3", "13-3")}`)
    expect([checkRule(r, "T", "x"), checkRule(r, "T", "12-9"), checkRule(r, "T", "13-3"), checkRule(r, "T", "01-3"), checkRule(r, "T", "12-3")])
      .toEqual(['"x" is not a valid T: does not match', '"12-9" is not a valid T: a capture is out of its range', '"13-3" is not a valid T: a condition does not hold', undefined, undefined])
    const withIs = accepts(`pattern two = {n: digit*2 in 0..99} where n <= 12\n${T('s is two otherwise "m0"', "12", "13")}`)
    expect(checkRule(withIs, "T", "13")).toContain(": m0")
  })
  it("no blank needed before a keyword", () => {
    accepts(T('s is {n: digit in 0..5}otherwise "m1", n in 0..5otherwise "m2", 2in 1..3', "3", "7"))
  })
  it("a named pattern 128 levels deep loads; its use is one level more", () => {
    const deep = `pattern e = ${"(".repeat(128)}"x"${")".repeat(128)}`
    accepts(deep)
    rejects(`${deep}\n${T("s is e")}`, "rule-too-large", "nesting")
  })
  it("names: defined twice, chars items, capture and parameter names, closed < > with a rule", () => {
    rejects(`pattern p = "a"\npattern p = "b"`, "rule-invalid", "defined twice")
    rejects(`type T = closed < T String >\ntype T = closed < T String >`, "rule-invalid", "defined twice")
    rejects(`chars c = "ab"`, "rule-invalid", "one character")
    rejects(`pattern p = "a"\npattern q = {p: "x"}`, "schema-syntax", "can't name a capture, a parameter or a binder")
    rejects(`chars c = "a"\nfn f(c) = c + 1`, "schema-syntax", "can't name a capture, a parameter or a binder")
    // A tag clause may stand on any variant: on `closed < >` no example has its shape.
    rejects(`type C = closed < > by "t" where tag is upper*3 ok EUR bad Eur`, "rule-invalid", "doesn't have the type's shape")
    accepts(`type C = < > by "t" where tag is upper*3 ok EUR bad Eur`)
    accepts(`type C = closed < A | Bb > by "t" where tag is upper ok A bad Bb`)
    rejects(`type C = closed < A | Bb > by "t" where tag is upper ok EUR bad Bb`, "rule-invalid", "doesn't have the type's shape")
    rejects(`type C = closed < > by "t" where C(s): s is "x" ok C bad D`, "rule-invalid", "has no case C")
  })
  it("* by a literal: (3) is not one; mod and len give their fixed intervals", () => {
    rejects(T("s is {n: digit in 0..9}, n * (3) > 1"), "rule-invalid", "literal on one side")
    accepts(T("s is {n: digit in 0..9}, n * -3 < 1", "1", "x"))
    // len is 0..16 Mi whatever the capture: 16 Mi · 10^12 leaves 64 bits.
    rejects(T("s is {c: alpha}, len(c) * 1000000000000 > 1"), "rule-invalid", "may leave 64 bits")
    // mod k is 0..k−1 whatever the operand: still fits.
    accepts(T("s is {n: digit in 0..9}, n mod 5 * 1000000000000000000 >= 0", "1", "x"))
  })
  it("has and ?? on a capture that is always present", () => {
    accepts(T('s is {c: "a"}, has(c), (c ?? "b") == "a"', "a", "b"))
  })
  it("length first only from a whole len(c) <= n", () => {
    for (const cond of ["(len(c) <= 2)", "2 >= len(c)", "len(c) <= 2 and true", "len(c) <= (2)"]) {
      const r = accepts(T(`s is {c: alpha*}, ${cond.replace("true", "len(c) >= 0")} otherwise "m"`, "ab", "abc"))
      expect(checkRule(r, "T", "abcd")).toContain(": m")
    }
  })
  it("a named pattern with conditions in an alternative with an empty branch is ambiguous", () => {
    rejects(`pattern e = "" where 1 == 1\n${T('s is (e | "")')}`, "rule-invalid", "ambiguous")
  })
  it("an argument is checked where it is written, also when the body doesn't use its parameter", () => {
    // The three-way smoke's file: Rust and Lean say rule-invalid.
    rejects(`fn f0(a1) = 0 mod 1 >= 18

type T0 = closed < T0 String >
  by "generated"
  where T0(s):
    s is {x2: digit*1..3 in 8..116}? otherwise "m0",
    f0(15 + x2) otherwise "m1"
  ok T0("208")
  bad T0("bad")
`, "rule-invalid", "x2 may be absent")
    const unused = "fn f(a) = 1 > 0"
    rejects(`${unused}\n${T("s is {x: digit in 0..9}?, f(x)")}`, "rule-invalid", "x may be absent and is passed to f")
    rejects(`${unused}\n${T('f(len(s) + "a")')}`, "rule-invalid", "expected an integer")
    rejects(`${unused}\n${T("f(y)")}`, "rule-invalid", "y is not defined here")
    // Through another function: the argument as substituted, in the caller's scope.
    rejects(`${unused}\nfn g(b) = f(b + 1)\n${T('g("a")')}`, "rule-invalid", "expected an integer")
    // In a capture's range too.
    rejects(`fn c(a) = 9\n${T('s is {n: digit in 0..c("a" + 1)}')}`, "rule-invalid", "expected an integer")
    accepts(`${unused}\n${T("s is {x: digit in 0..9}?, f(len(s) + (x ?? 0))", "1", "a")}`)
  })
})

describe("rules: the Lean clean room's proofs (phase 2)", () => {
  // The body doesn't use its parameter, so inlining drops the argument; it counts once, as written.
  const unused = "fn f(a) = 1 > 0"
  const call = (arg: string) => `${unused}\n${T(`s is "a", f(${arg})`, "a", "b")}`
  it("an unused parameter's argument counts toward the 4096 condition nodes", () => {
    // `1 > 0` is 3 nodes; `0 in {1, …, n}` is n + 2, flat.
    const set = (n: number) => `0 in {${Array.from({ length: n }, (_, i) => i + 1).join(", ")}}`
    accepts(call(set(4091)))
    rejects(call(set(4092)), "rule-too-large", "4096 nodes")
    // Through another function whose body passes it on: still once.
    const through = (n: number) => `${unused}\nfn g(b) = f(b)\n${T(`s is "a", g(${set(n)})`, "a", "b")}`
    accepts(through(4091))
    rejects(through(4092), "rule-too-large", "4096 nodes")
  })
  it("an unused parameter's argument counts at the call toward 128 levels: the call's level and the argument's depth", () => {
    const parens = (n: number) => `${"(".repeat(n)}1${")".repeat(n)}`
    accepts(call(parens(127)))
    rejects(call(parens(128)), "rule-too-large", "nesting")
    // The proofs' example: 300 levels of `-(…)` loaded before.
    rejects(call(`${"-(".repeat(300)}1${")".repeat(300)}`), "rule-too-large", "nesting")
    // `-(` is two levels: 63 of them and one more group is 127, the call 128.
    accepts(call(`${"-(".repeat(63)}(1)${")".repeat(63)}`))
    rejects(call(`${"-(".repeat(63)}((1))${")".repeat(63)}`), "rule-too-large", "nesting")
  })
  it("a negative literal -5 is one node and no level; -x and -(5) are a unary minus, two nodes and a level", () => {
    const rule = (cond: string) => T(`s is "a", ${cond}`, "a", "b")
    // `len(s) + -1 + … + -1 < 0` with n terms: 2 + 2n + 2 nodes.
    const minusOnes = (n: number) => rule(`len(s)${" + -1".repeat(n)} < 0`)
    accepts(minusOnes(2046))
    rejects(minusOnes(2047), "rule-too-large", "4096 nodes")
    // `len(s) + -len(s) + … < 1`: 2 + 4n + 2 nodes; 1023 terms make 4096.
    const minusLens = (n: number) => rule(`len(s)${" + -len(s)".repeat(n)} < 1`)
    accepts(minusLens(1023))
    rejects(minusLens(1024), "rule-too-large", "4096 nodes")
    // `len(s) > ((…(X)…))`: the parentheses, and X's own levels.
    const parens = (n: number, x: string) => rule(`len(s) > ${"(".repeat(n)}${x}${")".repeat(n)}`)
    accepts(parens(128, "-5"))
    rejects(parens(129, "-5"), "rule-too-large", "nesting")
    accepts(parens(126, "-(5)"))
    rejects(parens(127, "-(5)"), "rule-too-large", "nesting")
    rejects(parens(128, "-len(s)"), "rule-too-large", "nesting")
    // In a set, and `has(x)` and `x ?? d`: one node each. `0 in {…}` with n literals is n + 2.
    const set = (n: number) => `0 in {0${Array.from({ length: n - 1 }, (_, i) => `, -${i + 1}`).join("")}}`
    accepts(rule(set(4094)))
    rejects(rule(set(4095)), "rule-too-large", "4096 nodes")
    // The capture range's ends `0` and `9` count as conditions too (§7.4): 2 nodes.
    const optional = (cond: string) => T(`s is {x: digit in 0..9}?, ${cond}`, "1", "a")
    accepts(optional(`has(x) or ${set(4090)}`))
    rejects(optional(`has(x) or ${set(4091)}`), "rule-too-large", "4096 nodes")
    accepts(optional(`(x ?? -5) > -6 or ${set(4088)}`))
    rejects(optional(`(x ?? -5) > -6 or ${set(4089)}`), "rule-too-large", "4096 nodes")
  })
  it("parsing stops beyond 2000 levels; up to 2000, every pass reaches the 128-level check with the default stack", () => {
    // n levels of parentheses, of `-(…)` (two levels each), of `not`, of pattern groups.
    const parens = (n: number) => `${"(".repeat(n)}1${")".repeat(n)}`
    const negs = (n: number) => `${"-(".repeat(Math.floor(n / 2))}${n % 2 === 1 ? "(1)" : "1"}${")".repeat(Math.floor(n / 2))}`
    const nots = (n: number) => `${"not ".repeat(n)}1 > 0`
    const groups = (n: number) => `pattern p = ${"(".repeat(n)}"x"${")".repeat(n)}`
    const rule = (cond: string) => T(`s is "a", ${cond}`, "a", "b")
    for (const [n, text] of [[2000, /nesting deeper than 128/], [2001, /nesting deeper than 2000/], [5000, /nesting deeper than 2000/]] as const) {
      rejects(rule(`len(s) > ${parens(n)}`), "rule-too-large", text)
      rejects(rule(`len(s) > ${negs(n)}`), "rule-too-large", text)
      rejects(rule(nots(n)), "rule-too-large", text)
      rejects(groups(n), "rule-too-large", text)
    }
    // Up to 2000 levels the whole file is parsed first: a later syntax error wins.
    rejects(`${rule(`len(s) > ${negs(2000)}`)}\npattern = "x"`, "schema-syntax", "expected a name")
    // A kind error at 2000 levels comes before the nesting (step 3 before step 4).
    rejects(rule(`len(s) > ${negs(1998)} + "a"`), "rule-invalid", "expected an integer")
  })
  it("every nesting shape up to 2000 levels reaches its error without a RangeError", () => {
    const rule = (cond: string, before = 's is "a"') => T(`${before}, ${cond}`, "a", "b")
    const around = (n: number, open: string, inner: string, close: string) => `${open.repeat(n)}${inner}${close.repeat(n)}`
    // Each shape loads at depth 1 or 2 (it is grammatical), then is nested to 2000 levels and one more.
    // Calls of a function: each a level, and `len(s)` one more; the body just its argument, or more.
    const calls = (body: string, n: number) => `fn f(x) = ${body}\n${rule(`${around(n, "f(", "len(s)", ")")} != 0`)}`
    for (const body of ["x", "x + 1", "1 + x", "-x", "x + x"]) {
      accepts(calls(body, 1))
      rejects(calls(body, 1999), "rule-too-large", /nesting deeper than 128/)
      rejects(calls(body, 2000), "rule-too-large", /nesting deeper than 2000/)
    }
    // A chain of function definitions, 2000 deep: each call a level after inlining.
    const fnChain = ["fn f1(x) = x", ...Array.from({ length: 1999 }, (_, i) => `fn f${i + 2}(x) = f${i + 1}(x)`)].join("\n")
    rejects(`${fnChain}\n${rule("f2000(len(s)) > 0")}`, "rule-too-large", /nesting deeper than 128/)
    // Captures nested 2000 deep (also more than 32 of them).
    const captures = (n: number) => rule("len(s) > 0", `s is ${Array.from({ length: n }, (_, i) => `{c${i}: `).join("")}"a"${"}".repeat(n)}`)
    accepts(captures(1))
    rejects(captures(2000), "rule-too-large", /than 32 captures|nesting deeper than 128/)
    rejects(captures(2001), "rule-too-large", /nesting deeper than 2000/)
    // An `if` is no comparison's operand without parentheses. `(if 1 > 0 then (if …) else 0)`: two levels per `(if`.
    const ifs = (n: number) => `len(s) >= ${around(n / 2, "(if 1 > 0 then ", "1", " else 0)")}`
    accepts(rule(ifs(2)))
    rejects(rule(ifs(2000)), "rule-too-large", /nesting deeper than 128/)
    rejects(rule(ifs(2002)), "rule-too-large", /nesting deeper than 2000/)
    // `(if … else if … else 1)`: the parentheses and one level per `if`.
    const elseIfs = (n: number) => `len(s) >= (${"if 1 > 0 then 0 else ".repeat(n - 1)}1)`
    accepts(rule(elseIfs(2)))
    rejects(rule(elseIfs(2000)), "rule-too-large", /nesting deeper than 128/)
    rejects(rule(elseIfs(2001)), "rule-too-large", /nesting deeper than 2000/)
    // len(len(…)): a kind error, which comes before the nesting; beyond 2000 the parser stops first.
    rejects(rule(`${around(2000, "len(", "s", ")")} > 0`), "rule-invalid", "len takes a text or bytes")
    rejects(rule(`${around(2001, "len(", "s", ")")} > 0`), "rule-too-large", /nesting deeper than 2000/)
    // has and ?? deep inside parentheses: has(…) is a level for the parser, none after it.
    const optional = (cond: string) => T(`s is {x: digit in 0..9}?, ${cond}`, "1", "a")
    accepts(optional("(has(x))"))
    rejects(optional(around(1999, "(", "has(x)", ")")), "rule-too-large", /nesting deeper than 128/)
    rejects(optional(around(2000, "(", "has(x)", ")")), "rule-too-large", /nesting deeper than 2000/)
    accepts(optional("len(s) >= (x ?? 0)"))
    rejects(optional(`len(s) >= ${around(2000, "(", "x ?? 0", ")")}`), "rule-too-large", /nesting deeper than 128/)
    rejects(optional(`len(s) >= ${around(2001, "(", "x ?? 0", ")")}`), "rule-too-large", /nesting deeper than 2000/)
    // A chain of named-pattern references, with or without conditions: too deep at the 129th, wherever the chain ends.
    const refs = (first: string) => [`pattern p0 = ${first}`, ...Array.from({ length: 2000 }, (_, i) => `pattern p${i + 1} = p${i}`)].join("\n")
    rejects(refs('"x"'), "rule-too-large", /nesting deeper than 128/)
    rejects(refs('{c: "x"} where len(c) == 1'), "rule-too-large", /nesting deeper than 128/)
  })
  it("a flat chain of operators at 4096 nodes loads and evaluates with the default stack, for +, and, or", () => {
    // `s is {x: "a"}? "b"?`: "", "a", "b" and "ab". Each chain is 2n + 4 nodes; n = 2046 makes 4096.
    const chained = (cond: string, ok: string, bad: string) => T(`s is {x: "a"}? "b"?, ${cond}`, ok, bad)
    const verdicts = (cond: string, ok: string, bad: string) => {
      const r = accepts(chained(cond, ok, bad))
      return ["", "a", "b", "ab"].map((s) => checkRule(r, "T", s) === undefined)
    }
    // len(s) + 1 + … + 1 == 2047: only a text of one character.
    const sum = (n: number) => `len(s)${" + 1".repeat(n)} == 2047`
    expect(verdicts(sum(2046), "a", "ab")).toEqual([false, true, true, false])
    rejects(chained(sum(2047), "a", "ab"), "rule-too-large", "4096 nodes")
    // has(x) and … and len(s) == 1: the last operand decides "ab".
    const and = (n: number) => `${"has(x) and ".repeat(n)}len(s) == 1`
    expect(verdicts(and(2046), "a", "ab")).toEqual([false, true, false, false])
    rejects(chained(and(2047), "a", "ab"), "rule-too-large", "4096 nodes")
    // has(x) or … or len(s) == 0: the last operand decides "".
    const or = (n: number) => `${"has(x) or ".repeat(n)}len(s) == 0`
    expect(verdicts(or(2046), "", "b")).toEqual([true, true, false, true])
    rejects(chained(or(2047), "", "b"), "rule-too-large", "4096 nodes")
  })
})

describe("rules: numbers, binders, tag patterns, examples", () => {
  it("compared-only numbers: same type or a literal, NaN rejects, -0 equals 0, float literals exact", () => {
    const geo = `type P = closed < P Float64 Float64 > by "t" where P(a, b): a <= b otherwise "a > b" ok P(1, 2) bad P(2, 1)`
    const r = accepts(geo)
    expect(checkOwn(r, "P", { _tag: "P", values: [-0, 0] })).toBeUndefined()
    expect(checkOwn(r, "P", { _tag: "P", values: [NaN, 1] })).toBe("a > b")
    expect(checkOwn(r, "P", { _tag: "P", values: [-Infinity, Infinity] })).toBeUndefined()
    const neg = accepts(`type P = closed < P Float64 > by "t" where P(a): not (a > 90) ok P(1) bad P(91)`)
    expect(checkOwn(neg, "P", { _tag: "P", values: [NaN] })).toBeDefined()
    rejects(`type P = closed < P Float64 > by "t" where P(a): a <= 9007199254740993 ok P(1) bad P(2)`, "rule-invalid", "not exactly a Float64")
    rejects(`type P = closed < P Float32 Float64 > by "t" where P(a, b): a <= b ok P(1, 2) bad P(2, 1)`, "rule-invalid", "a Float32 compares with a Float64")
    rejects(`type P = closed < P Float64 > by "t" where P(a): a + 1 > 2 ok P(1) bad P(2)`, "rule-invalid", "compared only")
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
    rejects(`type L = < L Float64 Float64 >\ntype B = closed < B L > by "t" where B(L(s, _)): s <= 1 ok B(L(0, 0)) bad B(L(2, 0))`, "rule-invalid", "takes apart only a type defined directly as a closed variant")
    rejects(`type B = closed < B Bool > by "t" where B(x): x == 1 ok B(True) bad B(False)`, "rule-invalid", "can only be skipped")
  })
  it("tag patterns accept only tags, and only bare ones", () => {
    const r = accepts(`type C = < > by "t" where tag is upper*3 ok EUR bad Eur`)
    const withPayload = h.decode(h.AnyTag, parseAll("CHF(1)")[0]!)
    expect([checkOwn(r, "C", "EUR"), checkOwn(r, "C", "EURO"), checkOwn(r, "C", withPayload)]).toEqual([undefined, "does not match", "does not match"])
    const told = accepts(`type C = < > by "t" where tag is upper*3 otherwise "a code" ok EUR bad Eur`)
    expect([checkOwn(told, "C", "EURO"), checkOwn(told, "C", withPayload)]).toEqual(["a code", "a code"])
    rejects(`type C = < > by "t" where tag is digit*3 ok EUR bad Eur`, "rule-invalid", "accepts texts that aren't tags")
    rejects(`type C = < > by "t" where tag is upper* ok EUR bad Eur`, "rule-invalid", "aren't tags")
  })
  it("examples: required, shape checked at every compile; run by tools (runExamples)", () => {
    rejects(`type C = < > by "t" where tag is upper*3 ok EUR`, "rule-invalid", "at least one bad example")
    rejects(`type C = < > by "t" where tag is upper*3 ok EUR bad "EUR"`, "rule-invalid", "doesn't have the type's shape")
    expect(loadRules(`type C = < > by "t" where tag is upper*3 ok EUR bad USD`).ok).toBe(true)
    rejects(`type C = < > by "t" where tag is upper*3 ok EUR bad EURO ok EURO`, "rule-example", "ok EURO is rejected", { runExamples: true })
    rejects(`type C = < > by "t" where tag is upper*3 ok EUR bad USD`, "rule-example", "bad USD is accepted", { runExamples: true })
  })
})

describe("rules: import (rules.md §3)", () => {
  it("ends a named pattern, its conditions and a type's examples", () => {
    accepts(`pattern p = "a"\nimport std/time (Date)\n`)
    accepts(`pattern p = "a" | "b" import std/time (Date)\n`)
    rejects(`pattern p = "a" where len(x) > 0\nimport std/time (Date)\n`, "rule-invalid", "x is not defined")
    accepts(`pattern p = {c: lower} where len(c) == 1,\nimport @haus-fmt/money@1 (Currency, Money,)\n${T("s is p", "a", "ab")}`)
    accepts(`${T('s is "a"', "a", "b")}\nimport ./common (Thing)`)
    rejects(`import std/time Date`, "schema-syntax", "expected '('")
    rejects(`import (Date)`, "schema-syntax", "expected a module")
    rejects(`import std/time (date)`, "schema-syntax", "expected a type name")
  })
  it("is no name, and no pattern either", () => {
    rejects(`pattern import = "a"`, "schema-syntax", "import, a built-in character set or _ can't be a name")
    rejects(`chars import = "a"`, "schema-syntax", "can't be a name")
    rejects(`fn import() = 1`, "schema-syntax", "can't be a name")
    rejects(`pattern q = {import: "a"}`, "schema-syntax", "can't be a name")
    rejects(T("len(import) > 0"), "schema-syntax", "can't be a name")
    rejects(T("s is import"), "schema-syntax", "expected a pattern")
    rejects(`chars c = import`, "schema-syntax", "expected a character, a range or a character set")
    // `_` is no character set or named pattern either (`pname`).
    rejects(`pattern p = "a" _`, "schema-syntax", "expected 'type', 'import', 'chars', 'fn' or 'pattern'")
    rejects(`chars c = _`, "schema-syntax", "expected a character, a range or a character set")
  })
})

describe("rules: tag clauses (rules.md §4.3)", () => {
  const C = (defs: string, pattern: string, ok = "EUR", bad = "Eur") => `${defs}\ntype C = < > by "t" where tag is ${pattern} ok ${ok} bad ${bad}`
  it("take named patterns with captures and with conditions", () => {
    const q1 = accepts(C("pattern q1 = {x: lower}", "upper q1", "Ab", "AB"))
    expect(["Ab", "AB"].map((t) => checkTag(q1, "C", t))).toEqual([undefined, "does not match"])
    const q2 = accepts(C('pattern q2 = lower where 1 == 1 otherwise "never"', "upper q2", "Ab", "AB"))
    expect(["Ab", "AB"].map((t) => checkTag(q2, "C", t))).toEqual([undefined, "does not match"])
  })
  it("are checked as an is: the match, then capture ranges and named patterns' conditions, with an is's messages", () => {
    const codes = 'pattern code = {c: upper*3} where c != "XXX" otherwise "not XXX"'
    const told = accepts(C(codes, '(code | "X" {d: digit*2 in 10..20}) otherwise "no code"', "EUR", "XXX"))
    expect(["EUR", "XXX", "Eu", "X15", "X99"].map((t) => checkTag(told, "C", t))).toEqual([undefined, "not XXX", "no code", undefined, "no code"])
    const fixed = accepts(C('pattern code = {c: upper*3} where c != "XXX"', 'code | "X" {d: digit*2 in 10..20}', "EUR", "XXX"))
    expect(["XXX", "X99", "Eu"].map((t) => checkTag(fixed, "C", t))).toEqual(["a condition does not hold", "a capture is out of its range", "does not match"])
    // No length first: a tag longer than the longest the pattern accepts doesn't match.
    expect(checkTag(fixed, "C", "A".repeat(300))).toBe("does not match")
  })
  it("check the tag first, then the clause of the value's case; on any variant", () => {
    const r = accepts(`type C = closed < A | B | Cc String > by "t" where tag is "A" | "B" otherwise "m" where B: 1 > 2 otherwise "n" ok A bad B`)
    expect([checkOwn(r, "C", { _tag: "A" }), checkOwn(r, "C", { _tag: "B" }), checkOwn(r, "C", { _tag: "Cc", values: ["x"] })]).toEqual([undefined, "n", "m"])
    expect(checkTag(r, "C", "Cc")).toBe("m")
    // A type without a tag clause has nothing to say about a tag.
    expect(checkTag(accepts(T('s is "a"', "a", "b")), "T", "anything")).toBeUndefined()
  })
  it("count their named patterns' condition nodes toward 4096", () => {
    const big = `pattern big = {c: upper} where len(c)${" + -1".repeat(2000)} > 0`
    const set = (n: number) => `pattern lits = {d: upper} where 0 in {0${Array.from({ length: n }, (_, i) => `, ${i + 1}`).join("")}}`
    // 4 + 2 · 2000 nodes, and 3 + n.
    expect(loadRules(C(`${big}\n${set(89)}`, "big lits", "AB", "Ab")).ok).toBe(true)
    rejects(C(`${big}\n${set(90)}`, "big lits", "AB", "Ab"), "rule-too-large", "conditions of more than 4096 nodes")
    rejects(C(big, "big big", "AB", "Ab"), "rule-too-large", "conditions of more than 4096 nodes")
  })
})
