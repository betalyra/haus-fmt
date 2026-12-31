/**
 * `@haus-fmt/net`'s rules (extensions/net/schema.haus) against references
 * written from the standards, on hand-picked and generated cases: RFC 3986
 * Appendix A transcribed as a regular expression for `Url`, `node:net` for
 * `Ipv4`, `Ipv6` and `Ip` (zone ids aside: node takes them, the rules don't),
 * and WHATWG HTML's regular expression for a valid email address, with the
 * local part a dot-atom and RFC 5321's lengths, for `Email`. Each verdict
 * and each message must agree. The rules suite has the package's fixed
 * cases (test-suite/rules/cases/net.batch); this is the fuzz.
 *
 *   NET_FUZZ_N=200000 pnpm vitest run test/net.test.ts
 */
import { readFileSync } from "node:fs"
import { isIPv4, isIPv6 } from "node:net"
import { describe, expect, it } from "vitest"
import { checkOwn, loadRules } from "../src/rules/batch.js"

const N = Number(process.env.NET_FUZZ_N ?? 20000)
const loaded = loadRules(readFileSync(new URL("../../../../extensions/net/schema.haus", import.meta.url), "utf8"), { runExamples: true })
if (!loaded.ok) throw new Error(loaded.error.message)
const rules = loaded.rules
/** The rule's message for `s` as a value of `type`, or undefined when it accepts it. */
const rule = (type: string) => (s: string) => checkOwn(rules, type, { _tag: type, values: [s] })

// ── the references ───────────────────────────────────────────

// RFC 3986 Appendix A, rule by rule.
const ALPHA = "[A-Za-z]", DIGIT = "[0-9]", HEXDIG = "[0-9A-Fa-f]"
const unreserved = "[A-Za-z0-9\\-._~]"
const pctEncoded = `%${HEXDIG}${HEXDIG}`
const subDelims = "[!$&'()*+,;=]"
const pchar = `(?:${unreserved}|${pctEncoded}|${subDelims}|[:@])`
const scheme = `${ALPHA}(?:${ALPHA}|${DIGIT}|[+\\-.])*`
const userinfo = `(?:${unreserved}|${pctEncoded}|${subDelims}|:)*`
const h16 = `${HEXDIG}{1,4}`
const decOctet = `(?:25[0-5]|2[0-4]${DIGIT}|1${DIGIT}{2}|[1-9]${DIGIT}|${DIGIT})`
const IPv4address = `${decOctet}\\.${decOctet}\\.${decOctet}\\.${decOctet}`
const ls32 = `(?:${h16}:${h16}|${IPv4address})`
const IPv6address = "(?:" + [
  `(?:${h16}:){6}${ls32}`,
  `::(?:${h16}:){5}${ls32}`,
  `(?:${h16})?::(?:${h16}:){4}${ls32}`,
  `(?:(?:${h16}:){0,1}${h16})?::(?:${h16}:){3}${ls32}`,
  `(?:(?:${h16}:){0,2}${h16})?::(?:${h16}:){2}${ls32}`,
  `(?:(?:${h16}:){0,3}${h16})?::${h16}:${ls32}`,
  `(?:(?:${h16}:){0,4}${h16})?::${ls32}`,
  `(?:(?:${h16}:){0,5}${h16})?::${h16}`,
  `(?:(?:${h16}:){0,6}${h16})?::`,
].join("|") + ")"
const IPvFuture = `[vV]${HEXDIG}+\\.(?:${unreserved}|${subDelims}|:)+`
const IPliteral = `\\[(?:${IPv6address}|${IPvFuture})\\]`
const regName = `(?:${unreserved}|${pctEncoded}|${subDelims})*`
const host = `(?:${IPliteral}|${IPv4address}|${regName})`
const authority = `(?:${userinfo}@)?${host}(?::${DIGIT}*)?`
const segment = `${pchar}*`
const segmentNz = `${pchar}+`
const pathAbempty = `(?:/${segment})*`
const pathAbsolute = `/(?:${segmentNz}(?:/${segment})*)?`
const pathRootless = `${segmentNz}(?:/${segment})*`
const hierPart = `(?://${authority}${pathAbempty}|${pathAbsolute}|${pathRootless}|)`
const query = `(?:${pchar}|[/?])*`
const URI = new RegExp(`^${scheme}:${hierPart}(?:\\?${query})?(?:#${query})?$`)
// RFC 9110 section 4.2 (with optional fragment): http or https (any case), "://", non-empty host, no userinfo (section 4.2.4).
const httpHost = `(?:${IPliteral}|(?:${unreserved}|${pctEncoded}|${subDelims})+)`
const HTTP_URL = new RegExp(`^[hH][tT][tT][pP][sS]?://${httpHost}(?::${DIGIT}*)?${pathAbempty}(?:\\?${query})?(?:#${query})?$`)

// WHATWG HTML, "valid email address", as its regular expression; and with the local part a dot-atom.
const WHATWG = /^[a-zA-Z0-9.!#$%&'*+/=?^_`{|}~-]+@[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?(?:\.[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?)*$/
const atext = "[A-Za-z0-9!#$%&'*+/=?^_`{|}~-]"
const label = "[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?"
const DOT_ATOM_EMAIL = new RegExp(`^(${atext}+(?:\\.${atext}+)*)@(${label}(?:\\.${label})*)$`)

const length = (s: string) => [...s].length
const ipv6 = (s: string) => isIPv6(s) && !s.includes("%")
/** The message each rule gives, as the standards and rules.md §9 say: undefined when it accepts. */
const reference: Record<string, (s: string) => string | undefined> = {
  // Length first (rules.md §9.2): Ipv4's pattern has the bound 15, Ipv6's and Ip's 45.
  Ipv4: (s) => (length(s) > 15 ? "longer than 15 characters" : isIPv4(s) ? undefined : "not an IPv4 address: four numbers 0-255 without leading zeros, separated by dots"),
  Ipv6: (s) => (length(s) > 45 ? "longer than 45 characters" : ipv6(s) ? undefined : "not an IPv6 address: eight groups of 1-4 hex digits, \"::\" at most once, no zone id"),
  Ip: (s) => (length(s) > 45 ? "longer than 45 characters" : isIPv4(s) || ipv6(s) ? undefined : "not an IPv4 or IPv6 address"),
  Url: (s) => (URI.test(s) ? undefined : "not an absolute URI (RFC 3986): a scheme, \":\", then only URI characters, with \"%\" and two hex digits for any other"),
  HttpUrl: (s) => (HTTP_URL.test(s) ? undefined : "not an http or https URL (RFC 9110): \"http://\" or \"https://\", a host (no userinfo), then only URI characters"),
  Email: (s) => {
    if (length(s) > 254) return "the address has more than 254 characters"
    const m = DOT_ATOM_EMAIL.exec(s)
    if (m === null) return "not an email address: a local part, \"@\" and a domain name"
    if (length(m[1]!) > 64) return "the local part has more than 64 characters"
    if (length(m[2]!) > 253) return "the domain has more than 253 characters"
    return undefined
  },
}

// ── generating ───────────────────────────────────────────────

/** xorshift32, scaled from the high bits. */
let seed = Number(process.env.NET_FUZZ_SEED ?? 4242)
const rnd = (n: number) => ((seed ^= seed << 13), (seed ^= seed >>> 17), (seed ^= seed << 5), Math.floor(((seed >>> 0) / 2 ** 32) * n))
const pick = <T>(xs: readonly T[]): T => xs[rnd(xs.length)]!
const chance = (p: number) => rnd(1_000_000) < p * 1_000_000
const times = <T>(n: number, f: () => T) => Array.from({ length: n }, f)
const from = (chars: string, n: number) => times(n, () => pick([...chars])).join("")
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
const ALNUM = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
const octet = () => (chance(0.85) ? String(rnd(256)) : pick(["256", "300", "999", "01", "00", "007", "1000", ""]))
const genIpv4 = () => times(chance(0.9) ? 4 : pick([3, 5]), octet).join(".")
function genIpv6(): string {
  const n = chance(0.8) ? rnd(9) : pick([9, 10])
  const groups = times(n, () => from(HEX, chance(0.95) ? 1 + rnd(4) : 5))
  if (chance(0.3)) groups.splice(Math.max(0, groups.length - 2), 2, genIpv4())
  let s = groups.join(":")
  for (let k = chance(0.6) ? 1 : chance(0.3) ? 2 : 0; k > 0; k--) {
    const at = rnd(s.length + 1)
    s = s.slice(0, at) + "::" + s.slice(at)
  }
  return s + (chance(0.03) ? pick(["%eth0", "%1", "%"]) : "")
}
const genIp = () => (chance(0.5) ? genIpv4() : genIpv6())

const URL_CHARS = ALNUM + "-._~!$&'()*+,;=:@"
const pct = () => "%" + from(HEX, 2)
const part = (chars: string, max: number) => times(rnd(max + 1), () => (chance(0.1) ? pct() : pick([...chars]))).join("")
function genUrl(): string {
  const scheme = pick(["http", "https", "Http", "Https", "HTTP", "HTTPS", "hTTp", "httpx", "mailto", "urn", "file", "ftp", "tel", "a", "git+ssh", "x-y.z", "H2"])
  let s = scheme + ":"
  switch (rnd(4)) {
    case 0: {
      s += "//"
      if (chance(0.2)) s += part(ALNUM + "-._~!$&'()*+,;=:", 8) + "@"
      s += pick([
        () => part(ALNUM + "-._~!$&'()*+,;=", 12),
        () => from(ALNUM, 1 + rnd(8)) + "." + pick(["org", "com", "de"]),
        () => genIpv4(),
        () => "[" + genIpv6() + "]",
        () => "[" + pick(["v", "V"]) + from(HEX, 1 + rnd(3)) + "." + part(ALNUM + ":", 6) + "]",
      ])()
      if (chance(0.3)) s += ":" + (chance(0.9) ? String(rnd(70000)) : "")
      s += times(rnd(4), () => "/" + part(URL_CHARS, 8)).join("")
      break
    }
    case 1: s += "/" + (chance(0.7) ? part(URL_CHARS, 8) + times(rnd(3), () => "/" + part(URL_CHARS, 6)).join("") : ""); break
    case 2: s += part(URL_CHARS, 10) + times(rnd(3), () => "/" + part(URL_CHARS, 6)).join(""); break
    case 3: break
  }
  if (chance(0.3)) s += "?" + part(URL_CHARS + "/?", 12)
  if (chance(0.2)) s += "#" + part(URL_CHARS + "/?", 8)
  return s
}

const ATEXT = ALNUM + "!#$%&'*+-/=?^_`{|}~"
const genLabel = () => (chance(0.95) ? from(ALNUM, 1) + (chance(0.6) ? from(ALNUM + "-", rnd(chance(0.97) ? 10 : 64)) + from(ALNUM, 1) : "") : pick(["-a", "a-", "", "a".repeat(64)]))
function genEmail(): string {
  const local = chance(0.97) ? times(1 + rnd(3), () => from(ATEXT, 1 + rnd(chance(0.95) ? 8 : 40))).join(".") : pick(["", ".a", "a.", "a..b", "\"a b\""])
  const domain = times(1 + rnd(chance(0.97) ? 3 : 8), genLabel).join(".")
  return local + "@" + (chance(0.02) ? "a".repeat(63) + ".a" + "a".repeat(62).repeat(4).slice(0, 190) : domain)
}

/** The rule against its reference on n generated strings: the cases the reference accepts, and every disagreement. */
function fuzz(type: string, gen: () => string, n = N) {
  const [mine, theirs] = [rule(type), reference[type]!]
  const disagreements: { s: string; rule: string | undefined; reference: string | undefined }[] = []
  let accepted = 0
  for (let i = 0; i < n; i++) {
    const s = gen()
    const [a, b] = [mine(s), theirs(s)]
    if (b === undefined) accepted++
    if (a !== b) disagreements.push({ s, rule: a, reference: b })
  }
  console.log(`${type}: ${n} cases, ${accepted} accepted by the reference, ${disagreements.length} disagreements`)
  return disagreements
}

// ── the cases ────────────────────────────────────────────────

describe("@haus-fmt/net: the rules agree with references from the standards", () => {
  it("Ipv4, with node:net", () => {
    for (const s of ["1.2.3.4", "0.0.0.0", "255.255.255.255", "249.250.251.252"]) expect([s, rule("Ipv4")(s)]).toEqual([s, undefined])
    expect(fuzz("Ipv4", nearly(genIpv4, "0123456789.:a x"))).toEqual([])
  })

  it("Ipv6, with node:net (zone ids rejected)", () => {
    // RFC 4291 section 2.2's examples.
    for (const s of ["ABCD:EF01:2345:6789:ABCD:EF01:2345:6789", "2001:DB8:0:0:8:800:200C:417A", "2001:DB8::8:800:200C:417A", "FF01::101", "::1", "::", "0:0:0:0:0:0:13.1.68.3", "0:0:0:0:0:FFFF:129.144.52.38", "::13.1.68.3", "::FFFF:129.144.52.38"]) {
      expect([s, rule("Ipv6")(s)]).toEqual([s, undefined])
    }
    expect(fuzz("Ipv6", nearly(genIpv6, "0123456789abcdefgABCDEF:.% "))).toEqual([])
  })

  it("Ip, with node:net", () => {
    expect(fuzz("Ip", nearly(genIp, "0123456789abcdefABCDEF:.% "))).toEqual([])
  })

  it("Url, with RFC 3986 Appendix A", () => {
    // RFC 3986's own examples of URIs (sections 1.1.2 and 3).
    for (const s of ["ftp://ftp.is.co.za/rfc/rfc1808.txt", "http://www.ietf.org/rfc/rfc2396.txt", "ldap://[2001:db8::7]/c=GB?objectClass?one", "mailto:John.Doe@example.com", "news:comp.infosystems.www.servers.unix", "tel:+1-816-555-1212", "telnet://192.0.2.16:80/", "urn:oasis:names:specification:docbook:dtd:xml:4.1.2", "foo://example.com:8042/over/there?name=ferret#nose", "urn:example:animal:ferret:nose", "http:bla", "hTtP:"]) {
      expect([s, rule("Url")(s)]).toEqual([s, undefined])
    }
    expect(fuzz("Url", nearly(genUrl, "%:/?#[]@ ü\"<>\\^`{|}0aF"))).toEqual([])
  })

  it("HttpUrl, with RFC 9110 section 4.2 (non-empty host, no userinfo)", () => {
    for (const s of ["http://example.org", "https://example.org/a?b#c", "hTtP://example.org:8080/", "hTTpS://[2001:db8::1]/", "HTTP://[v1.fe80::a+en1]/"]) {
      expect([s, rule("HttpUrl")(s)]).toEqual([s, undefined])
    }
    for (const s of ["http:bla", "hTtP:", "hTTpS://", "https://", "http://:80/", "http://user:pass@example.org/", "http://user@example.org/", "mailto:jan@example.org", "javascript:alert(1)"]) {
      expect([s, rule("HttpUrl")(s)]).toEqual([s, "not an http or https URL (RFC 9110): \"http://\" or \"https://\", a host (no userinfo), then only URI characters"])
    }
    expect(fuzz("HttpUrl", nearly(genUrl, "%:/?#[]@ ü\"<>\\^`{|}0aF"))).toEqual([])
  })

  it("Email, with WHATWG HTML's expression (the local part a dot-atom) and RFC 5321's lengths", () => {
    const disagreements = fuzz("Email", nearly(genEmail, "@.-_ \"()[]ü\\a0"))
    expect(disagreements).toEqual([])
    // Where WHATWG's own expression differs: only dots it takes in the local part (leading, trailing, doubled), and lengths.
    const whatwg = { dots: 0, lengths: 0, other: [] as string[] }
    for (let i = 0; i < N; i++) {
      const s = nearly(genEmail, "@.-_ \"()[]ü\\a0")()
      const [mine, theirs] = [rule("Email")(s) === undefined, WHATWG.test(s)]
      if (mine === theirs) continue
      const local = s.slice(0, s.lastIndexOf("@"))
      if (!mine && theirs && /^\.|\.$|\.\./.test(local)) whatwg.dots++
      else if (!mine && theirs && (length(local) > 64 || length(s) > 254 || length(s.slice(local.length + 1)) > 253)) whatwg.lengths++
      else whatwg.other.push(s)
    }
    console.log(`Email against WHATWG's expression: ${whatwg.dots} rejected for dots in the local part, ${whatwg.lengths} for RFC 5321's lengths, ${whatwg.other.length} other`)
    expect(whatwg.other).toEqual([])
  })
})
