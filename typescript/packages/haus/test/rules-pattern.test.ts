/** The rule language's pattern engine (spec/rules.md §5) on hand-built patterns. */
import { describe, expect, it } from "vitest"
import {
  alt, ambiguity, automaton, cap, CLASSES, chars, match, opt, positions, rep, seq, star, text, type Pat,
} from "../src/rules/pattern.js"

const cls = (name: string) => chars(...CLASSES[name]!)
const digit = cls("digit")
const range = (a: string, b: string) => chars([a.codePointAt(0)!, b.codePointAt(0)!])

// Duration, as in an early form of std/time: slots name the captures.
const S = { years: 0, months: 1, weeks: 2, days: 3, t: 4, hours: 5, minutes: 6, seconds: 7, fraction: 8, digits: 9 }
const count = seq(range("1", "9"), rep(digit, 0, 15))
const unit = (slot: number, u: string) => opt(seq(cap(slot, count), text(u)))
const partOfASecond = seq(text("0."), cap(S.digits, seq(star(text("0")), range("1", "9"), star(digit))))
const duration: Pat = alt(
  seq(text("PT0"), opt(seq(text("."), rep(text("0"), 1, 9))), text("S")),
  seq(
    opt(text("-")), text("P"),
    unit(S.years, "Y"), unit(S.months, "M"), unit(S.weeks, "W"), unit(S.days, "D"),
    opt(seq(
      cap(S.t, text("T")),
      unit(S.hours, "H"), unit(S.minutes, "M"),
      opt(seq(alt(seq(cap(S.seconds, count), opt(seq(text("."), rep(digit, 1, 9)))), cap(S.fraction, partOfASecond)), text("S"))),
    )),
  ),
)

// zone: a name (one capture, for its conditions) or a numeric offset.
const zoneChar = alt(cls("alnum"), text("."), text("_"), text("+"), text("-"))
const noDot = alt(cls("alnum"), text("_"), text("+"), text("-"))
const zonePart = alt(seq(noDot, star(zoneChar)), seq(text("."), alt(seq(noDot, star(zoneChar)), seq(text("."), zoneChar, star(zoneChar)))))
const two = rep(digit, 2, 2)
const numOffset = seq(cap(1, alt(text("+"), text("-"))), cap(2, two), text(":"), cap(3, two))
const zone: Pat = alt(cap(0, seq(cls("alpha"), star(zoneChar), star(seq(text("/"), zonePart)))), numOffset)

const capText = (s: string, caps: readonly number[], slot: number) =>
  caps[2 * slot]! < 0 ? undefined : s.slice(caps[2 * slot]!, caps[2 * slot + 1]!)

describe("rules: pattern engine", () => {
  it("compiles Duration and finds it unambiguous, quickly", () => {
    const t0 = performance.now()
    const a = automaton(duration, 10)
    const w = ambiguity(a)
    const ms = performance.now() - t0
    expect(w).toBeUndefined()
    console.log(`Duration: ${positions(duration)} positions, automaton + ambiguity check ${ms.toFixed(2)} ms`)
    expect(ms).toBeLessThan(250) // about 3 ms alone; generous for a loaded machine
  })

  it("matches Duration with captures", () => {
    const a = automaton(duration, 10)
    const s = "-P1Y2M3W4DT5H6M7.5S"
    const caps = match(a, s)!
    expect(["years", "months", "weeks", "days", "hours", "minutes", "seconds"].map((k) => capText(s, caps, S[k as keyof typeof S])))
      .toEqual(["1", "2", "3", "4", "5", "6", "7"])
    const f = "PT0.050S"
    const fc = match(a, f)!
    expect([capText(f, fc, S.fraction), capText(f, fc, S.digits), capText(f, fc, S.seconds), capText(f, fc, S.t)]).toEqual(["0.050", "050", undefined, "T"])
    for (const ok of ["PT0S", "PT0.000S", "P1D", "PT1M", "P1M", "P"]) expect(match(a, ok)).toBeDefined()
    for (const no of ["PT00S", "P01D", "PT1.5H", "p1d", "+PT1H", "P1DT0.000S"]) expect(match(a, no)).toBeUndefined()
  })

  it("compiles zone, unambiguous, and matches it with captures", () => {
    const a = automaton(zone, 4)
    expect(ambiguity(a)).toBeUndefined()
    const s = "Europe/Lisbon"
    expect(capText(s, match(a, s)!, 0)).toBe(s)
    const o = "+01:30"
    const oc = match(a, o)!
    expect([capText(o, oc, 0), capText(o, oc, 1), capText(o, oc, 2), capText(o, oc, 3)]).toEqual([undefined, "+", "01", "30"])
    for (const no of ["Europe//Lisbon", "Europe/../x", "Europe/.", "/x", "1abc", "+0100"]) expect(match(a, no)).toBeUndefined()
    for (const ok of ["Europe/...", "a/.x", "Etc/GMT+1", "Z"]) expect(match(a, ok)).toBeDefined()
  })

  it("reports ambiguity with a witness", () => {
    const amb = (p: Pat, slots = 1) => ambiguity(automaton(p, slots))
    expect(amb(seq(cap(0, star(digit)), star(digit)))).toBe("0")
    expect(amb(seq(opt(cap(0, star(digit))), text("a")))).toBe("a")
    expect(amb(alt(cap(0, text("a")), text("a")))).toBe("a")
    expect(amb(seq(cap(0, rep(digit, 0, 3)), rep(digit, 0, 2)))).toBe("0")
    // Not deterministic, still unambiguous: the unit letters differ.
    expect(amb(seq(opt(seq(cap(0, star(digit)), text("Y"))), opt(seq(star(digit), text("M")))))).toBeUndefined()
  })
})
