/**
 * Rule-language spike, round 3: third-party candidate types written as rules
 * files (spec-spike/candidates/), checked on hand-picked cases from their
 * specifications and fuzzed against a reference: `node:net` for IPv4 and
 * IPv6, `Intl.getCanonicalLocales` for BCP 47 (Unicode locale identifiers:
 * the differences are classified), a regular expression or a direct
 * computation for the others.
 *
 *   CANDIDATE_FUZZ_N=100000 pnpm vitest run test/rules-spike-candidates.test.ts
 */
import { readFileSync } from "node:fs"
import { isIPv4, isIPv6 } from "node:net"
import { describe, expect, it } from "vitest"
import { checkRule, compileRules, type Rules } from "../src/rules-spike/compile.js"

const N = Number(process.env.CANDIDATE_FUZZ_N ?? 20000)
const load = (file: string): Rules => {
  const t = performance.now()
  const r = compileRules(readFileSync(new URL(`../../../../spec-spike/candidates/${file}`, import.meta.url), "utf8"))
  if (!r.ok) throw r.error
  console.log(`${file}: compiled in ${(performance.now() - t).toFixed(1)} ms; ${[...r.rules.stats].map(([t, s]) => `${t} ${s.map((p) => `${p.positions} positions, ${p.captures} captures`).join("; ")}`).join("; ")}`)
  return r.rules
}
const checker = (rules: Rules, type: string) => (s: string) => checkRule(rules, type, s) === undefined

// ── generating ───────────────────────────────────────────────

/** xorshift32, scaled from the high bits (an LCG's low bits repeat with a short period). */
let seed = Number(process.env.CANDIDATE_FUZZ_SEED ?? 12345)
const rnd = (n: number) => ((seed ^= seed << 13), (seed ^= seed >>> 17), (seed ^= seed << 5), Math.floor(((seed >>> 0) / 2 ** 32) * n))
const pick = <T>(xs: readonly T[]): T => xs[rnd(xs.length)]!
const chance = (p: number) => rnd(1_000_000) < p * 1_000_000
const times = <T>(n: number, f: () => T) => Array.from({ length: n }, f)
/** Small edits: a character removed, inserted, replaced or doubled, the end cut off. */
const mutate = (s: string, noise: string): string => {
  const cs = [...s]
  for (let k = 1 + rnd(2); k > 0; k--) {
    const at = rnd(cs.length + 1)
    switch (rnd(5)) {
      case 0: cs.splice(at, 1); break
      case 1: cs.splice(at, 0, pick([...noise])); break
      case 2: cs.splice(at, 1, pick([...noise])); break
      case 3: cs.splice(at, 0, ...cs.slice(at, at + 1 + rnd(3))); break
      case 4: cs.length = at; break
    }
  }
  return cs.join("")
}
const nearly = (gen: () => string, noise: string) => () => (chance(0.4) ? mutate(gen(), noise) : gen())

const HEX = "0123456789abcdefABCDEF"
const hexes = (n: number) => times(n, () => pick([...HEX])).join("")
const octet = () => (chance(0.85) ? String(rnd(256)) : pick(["256", "300", "999", "01", "00", "007", "1000", ""]))
const ipv4 = () => times(chance(0.9) ? 4 : pick([3, 5]), octet).join(".")
function ipv6(): string {
  const n = chance(0.8) ? rnd(9) : pick([9, 10])
  const groups = times(n, () => hexes(chance(0.95) ? 1 + rnd(4) : 5))
  if (chance(0.3)) groups.splice(Math.max(0, groups.length - 2), 2, ipv4())
  let s = groups.join(":")
  for (let k = chance(0.6) ? 1 : chance(0.3) ? 2 : 0; k > 0; k--) {
    const at = rnd(s.length + 1)
    s = s.slice(0, at) + "::" + s.slice(at)
  }
  return s + (chance(0.03) ? pick(["%eth0", "%1", "%"]) : "")
}
const alphas = (n: number) => times(n, () => pick([..."abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"])).join("")
const alnums = (n: number) => times(n, () => pick([..."abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"])).join("")
const digits = (n: number) => times(n, () => String(rnd(10))).join("")
function bcp47(): string {
  if (chance(0.03)) return pick(["x-", "X-"]) + times(1 + rnd(2), () => alnums(1 + rnd(8))).join("-")
  if (chance(0.03)) return pick(["i-klingon", "en-GB-oed", "art-lojban", "zh-min-nan", "sgn-BE-FR", "i-default", "root", "und"])
  const parts = [chance(0.9) ? alphas(2 + rnd(2)) : alphas(pick([1, 4, 5, 8, 9]))]
  if (chance(0.1)) parts.push(...times(1 + rnd(3), () => alphas(3)))
  if (chance(0.3)) parts.push(alphas(4))
  if (chance(0.4)) parts.push(chance(0.7) ? alphas(2) : digits(3))
  if (chance(0.2)) parts.push(...times(1 + rnd(2), () => (chance(0.6) ? alnums(5 + rnd(4)) : digits(1) + alnums(3))))
  if (chance(0.15)) parts.push(...times(1 + rnd(2), () => [pick([..."abtuz0123456789"]), ...times(1 + rnd(2), () => alnums(2 + rnd(7)))].join("-")))
  if (chance(0.1)) parts.push("x", ...times(1 + rnd(2), () => alnums(1 + rnd(8))))
  return parts.join("-")
}
const CROCKFORD = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"
const ulid = () => pick([..."01234567"]) + times(25, () => pick([...CROCKFORD])).join("")
const e164 = () => "+" + String(1 + rnd(9)) + digits(rnd(16))
const colour = () => "#" + hexes(pick([3, 4, 6, 8, 5, 2]))
const isbnSum = (s: string) => [...s].reduce((sum, c, i) => sum + Number(c) * (i % 2 === 0 ? 1 : 3), 0)
function isbn(): string {
  const body = pick(["978", "979", "977"]) + digits(9)
  const check = (10 - (isbnSum(body) % 10)) % 10
  return body + String(chance(0.7) ? check : rnd(10))
}

/** Rules against a reference on n generated strings: the number of agreements and the disagreements. */
function fuzz(gen: () => string, rule: (s: string) => boolean, reference: (s: string) => boolean, n = N) {
  const disagreements: { s: string; rule: boolean }[] = []
  let accepted = 0
  for (let i = 0; i < n; i++) {
    const s = gen()
    const [a, b] = [rule(s), reference(s)]
    if (b) accepted++
    if (a !== b) disagreements.push({ s, rule: a })
  }
  return { n, accepted, disagreements }
}

// ── the candidates ───────────────────────────────────────────

describe("rule spike: candidate types", () => {
  it("ULID", () => {
    const ok = checker(load("ulid.rules"), "Ulid")
    for (const s of ["00000000000000000000000000", "01BX5ZZKBKACTAV9WEVGEMMVRZ", "7ZZZZZZZZZZZZZZZZZZZZZZZZZ"]) expect(ok(s)).toBe(true)
    for (const s of ["", "01BX5ZZKBKACTAV9WEVGEMMVR", "01BX5ZZKBKACTAV9WEVGEMMVRZ0", "01BX5ZZKBKACTAV9WEVGEMMVRL", "01BX5ZZKBKACTAV9WEVGEMMVRO", "01BX5ZZKBKACTAV9WEVGEMMVRU", "01bx5zzkbkactav9wevgemmvrz", "8ZZZZZZZZZZZZZZZZZZZZZZZZZ"]) expect(ok(s)).toBe(false)
    const r = fuzz(nearly(ulid, "0189AZILOUaz -"), ok, (s) => /^[0-7][0-9A-HJKMNP-TV-Z]{25}$/.test(s))
    console.log(`ULID: ${r.n} cases, ${r.accepted} accepted, ${r.disagreements.length} disagreements with a regular expression`)
    expect(r.disagreements).toEqual([])
  })

  it("IPv4", () => {
    const ok = checker(load("ipv4.rules"), "IPv4")
    for (const s of ["1.2.3.4", "10.0.0.255", "249.250.251.252", "0.0.0.0"]) expect(ok(s)).toBe(true)
    for (const s of ["1.2.3.4.5", "1.2.3.", "256.1.1.1", "300.1.1.1", " 1.2.3.4", "1.2.3.04", "1..2.3", "a.b.c.d", "1.2.3.4\n", "0x1.2.3.4", "1e1.2.3.4"]) expect(ok(s)).toBe(false)
    const r = fuzz(nearly(ipv4, "0123456789.:a x"), ok, isIPv4)
    console.log(`IPv4: ${r.n} cases, ${r.accepted} accepted, ${r.disagreements.length} disagreements with node:net isIPv4`)
    expect(r.disagreements).toEqual([])
  })

  it("IPv6", () => {
    const ok = checker(load("ipv6.rules"), "IPv6")
    const rfc4291 = [
      "ABCD:EF01:2345:6789:ABCD:EF01:2345:6789", "2001:DB8:0:0:8:800:200C:417A", "2001:DB8::8:800:200C:417A", "FF01::101", "::1", "::",
      "0:0:0:0:0:0:13.1.68.3", "0:0:0:0:0:FFFF:129.144.52.38", "::13.1.68.3", "::FFFF:129.144.52.38",
      "1:2:3:4:5:6:7::", "::2:3:4:5:6:7:8", "1::8", "1:2:3:4:5:6::8", "1::5:6:7:8", "1:2:3:4:5:6:1.2.3.4", "1::1.2.3.4", "ffff::",
    ]
    for (const s of rfc4291) expect([s, ok(s)]).toEqual([s, true])
    const bad = [
      ":", ":::", "1:2:3:4:5:6:7", "1::2::3", "12345::", "1:2:3:4:5:6:7:8:9", "::1.2.3", "1:2:3:4:5:6:7:1.2.3.4", "::ffff:01.2.3.4", "g::1",
      "1:2:3:4:5::6:7:8", "fe80::1%eth0", "[::1]", ":1:2:3:4:5:6:7", "1:2:3:4:5:6:7:", "1.2.3.4::", "::1.2.3.4:1", " ::1",
    ]
    for (const s of bad) expect([s, ok(s)]).toEqual([s, false])
    const r = fuzz(nearly(ipv6, "0123456789abcdefgABCDEF:.% "), ok, isIPv6)
    const zone = r.disagreements.filter((d) => d.s.includes("%"))
    console.log(`IPv6: ${r.n} cases, ${r.accepted} accepted by node, ${r.disagreements.length} disagreements with node:net isIPv6, ${zone.length} of them zone ids (node accepts, the rule rejects by decision)`)
    expect(r.disagreements.filter((d) => !d.s.includes("%") || d.rule)).toEqual([])
  })

  it("BCP 47", () => {
    const ok = checker(load("bcp47.rules"), "LanguageTag")
    // RFC 5646 appendix A, the well-formed examples (i-enochian is irregular grandfathered: left out).
    const appendixA = [
      "de", "fr", "ja", "zh-Hant", "zh-Hans", "sr-Cyrl", "sr-Latn", "zh-cmn-Hans-CN", "cmn-Hans-CN", "zh-yue-HK", "yue-HK", "zh-Hans-CN",
      "sr-Latn-RS", "sl-rozaj", "sl-rozaj-biske", "sl-nedis", "de-CH-1901", "sl-IT-nedis", "hy-Latn-IT-arevela", "de-DE", "en-US", "es-419",
      "de-CH-x-phonebk", "az-Arab-x-AZE-derbend", "x-whatever", "qaa-Qaaa-QM-x-southern", "de-Qaaa", "sr-Latn-QM", "sr-Qaaa-RS",
      "en-US-u-islamcal", "zh-CN-a-myext-x-private", "en-a-myext-b-another", "EN-us", "art-lojban", "zh-min-nan",
    ]
    for (const s of appendixA) expect([s, ok(s)]).toEqual([s, true])
    // Ill-formed: two regions, a one-letter language, an empty or overlong subtag, an extension without subtags, `_`.
    for (const s of ["de-419-DE", "a-DE", "en--US", "en-US-", "en-abcdefghi", "en-a", "en-x", "en_US", "i-enochian", "e", ""]) expect([s, ok(s)]).toEqual([s, false])
    // Duplicate singletons and variants are invalid (RFC 5646 2.2.9) but well-formed: accepted.
    for (const s of ["ar-a-aaa-b-bbb-a-ccc", "de-1901-1901"]) expect(ok(s)).toBe(true)
    const intl = (s: string) => {
      try {
        Intl.getCanonicalLocales(s)
        return true
      } catch {
        return false
      }
    }
    // A second, exact reference: RFC 5646's langtag and privateuse as one regular expression.
    const RFC5646 = /^(?:(?:[a-z]{2,3}(?:-[a-z]{3}){0,3}|[a-z]{4}|[a-z]{5,8})(?:-[a-z]{4})?(?:-(?:[a-z]{2}|\d{3}))?(?:-(?:[\da-z]{5,8}|\d[\da-z]{3}))*(?:-[\da-wyz](?:-[\da-z]{2,8})+)*(?:-x(?:-[\da-z]{1,8})+)?|x(?:-[\da-z]{1,8})+)$/i
    const exact = fuzz(nearly(bcp47, "aZ09-_x "), ok, (s) => RFC5646.test(s))
    console.log(`BCP 47: ${exact.n} cases, ${exact.accepted} accepted, ${exact.disagreements.length} disagreements with RFC 5646's ABNF as a regular expression`)
    expect(exact.disagreements).toEqual([])
    const r = fuzz(nearly(bcp47, "aZ09-_x "), ok, intl)
    const subtags = (s: string) => s.toLowerCase().split("-")
    const classes: Record<string, (s: string) => boolean> = {
      "privateuse alone (Unicode needs a language)": (s) => /^x-/i.test(s),
      "4-letter language (Unicode: 2-3 or 5-8)": (s) => /^[a-z]{4}(-|$)/i.test(s),
      "extlang (Unicode has none)": (s) => /^[a-z]{2,3}-[a-z]{3}(-|$)/i.test(s),
      "duplicate variant (Unicode rejects)": (s) => {
        const vs = subtags(s).filter((p, i) => i > 0 && /^([a-z0-9]{5,8}|[0-9][a-z0-9]{3})$/.test(p))
        return new Set(vs).size < vs.length
      },
      "duplicate singleton (Unicode rejects)": (s) => {
        const xs = subtags(s).slice(0, subtags(s).indexOf("x") < 0 ? undefined : subtags(s).indexOf("x")).filter((p) => p.length === 1)
        return new Set(xs).size < xs.length
      },
      "u or t extension (Unicode defines their subtags)": (s) => /-[ut]-/i.test(s),
    }
    const tally = new Map<string, number>()
    const unclassified: string[] = []
    for (const d of r.disagreements) {
      const c = d.rule ? Object.entries(classes).find(([, f]) => f(d.s))?.[0] : undefined
      if (c === undefined) unclassified.push(`${JSON.stringify(d.s)} rule ${d.rule ? "accepts" : "rejects"}`)
      else tally.set(c, (tally.get(c) ?? 0) + 1)
    }
    console.log(`BCP 47: ${r.n} cases, ${r.accepted} accepted by Intl, ${r.disagreements.length} disagreements with Intl.getCanonicalLocales:`)
    for (const [c, k] of tally) console.log(`  ${k} ${c}`)
    console.log(`  ${unclassified.length} unclassified${unclassified.length > 0 ? `: ${unclassified.slice(0, 10).join(", ")}` : ""}`)
    expect(unclassified).toEqual([])
  })

  it("E.164 and the CSS hex colour", () => {
    const phone = checker(load("e164.rules"), "E164")
    const p = fuzz(nearly(e164, "+0123456789 -()"), phone, (s) => /^\+[1-9][0-9]{0,14}$/.test(s))
    const colourOk = checker(load("hex-colour.rules"), "HexColour")
    const c = fuzz(nearly(colour, "#0fFgG "), colourOk, (s) => /^#([0-9a-fA-F]{3}|[0-9a-fA-F]{4}|[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$/.test(s))
    console.log(`E.164: ${p.n} cases, ${p.accepted} accepted, ${p.disagreements.length} disagreements; hex colour: ${c.n} cases, ${c.accepted} accepted, ${c.disagreements.length} disagreements (with regular expressions)`)
    expect([p.disagreements, c.disagreements]).toEqual([[], []])
  })

  it("ISBN-13 with its check digit; IBAN by shape only", () => {
    const rules = load("checksums.rules")
    const ok = checker(rules, "Isbn13")
    for (const s of ["9780306406157", "9783161484100", "9791090636071"]) expect([s, ok(s)]).toEqual([s, true])
    for (const s of ["9780306406158", "978030640615", "9770306406157", "978-0-306-40615-7"]) expect([s, ok(s)]).toEqual([s, false])
    const r = fuzz(nearly(isbn, "0123456789-X"), ok, (s) => /^97[89][0-9]{10}$/.test(s) && isbnSum(s) % 10 === 0)
    console.log(`ISBN-13: ${r.n} cases, ${r.accepted} accepted, ${r.disagreements.length} disagreements with a direct computation`)
    expect(r.disagreements).toEqual([])
    expect(checkRule(rules, "IbanShape", "GB82WEST12345698765432")).toBeUndefined()
  })
})
